import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../models/queue_item.dart';
import '../playback/dnd.dart';
import '../playback/mytube_audio_handler.dart';
import '../playback/player_service.dart';
import '../playback/screen.dart';
import '../playback/sleep_log.dart';
import '../playback/sleep_timer.dart';
import '../queue/download_keep_alive.dart';
import '../queue/download_manager.dart';
import '../douyin/douyin_backend.dart';
import '../share/share_intake.dart';
import '../ytdlp/ytdlp_android_backend.dart';
import '../ytdlp/ytdlp_backend.dart';
import '../ytdlp/ytdlp_process_backend.dart';
import '../ytdlp/ytdlp_python_backend.dart';
import '../ytdlp/ytdlp_status.dart';
import 'debug_logger.dart';
import 'network_policy.dart';
import 'settings_service.dart';

/// The app's long-lived services, built once at startup and handed down
/// the widget tree by [ServicesScope].
class AppServices {
  AppServices._({
    required this.backend,
    required this.queue,
    required this.player,
    required this.sleepTimer,
    required this.settings,
    required this.ytdlp,
    required this.network,
  });

  final YtdlpBackend backend;

  /// Live view of which yt-dlp is in use and whether it is current.
  final YtdlpStatusService ytdlp;
  final DownloadManager queue;
  final PlayerService player;
  final SleepTimer sleepTimer;
  final SettingsService settings;

  /// Whether the connection in use is one to stream over. Only ever
  /// consulted through [canStreamNow].
  final NetworkStatus network;

  MyTubeAudioHandler? _audioHandler;
  ShareIntake? _shareIntake;
  DownloadKeepAlive? _keepAlive;
  DndStatus? _dnd;

  /// The phone's Do Not Disturb, for the sleep timer sheet. Android
  /// only; null elsewhere.
  DndStatus? get dnd => _dnd;

  /// Writes anything still owed whenever the app leaves the foreground.
  ///
  /// This is the only reliable moment to do it on Android: a
  /// backgrounded process is killed without further warning, and a
  /// debounced save that has not fired by then is simply lost.
  ///
  /// Not held in a field — the listener registers itself with the
  /// binding, which keeps it alive for as long as the app runs, and
  /// these services are never torn down before it.
  void _watchLifecycle() {
    AppLifecycleListener(
      onInactive: () => unawaited(queue.flush()),
      onPause: () => unawaited(queue.flush()),
      onDetach: () => unawaited(queue.flush()),
      // hide/show, not inactive/resume: these are the activity actually
      // stopping and starting. `inactive` also fires for a pulled-down
      // notification shade, and treating that as leaving the screen
      // would let the screen lock go out from under a video the user is
      // still watching.
      onHide: () => unawaited(player.setForeground(false)),
      onShow: () {
        unawaited(player.setForeground(true));
        // The user may be back from switching Do Not Disturb in system
        // settings, or from the quick settings tile.
        unawaited(_dnd?.refresh());
      },
      // Belt and braces. onShow is the transition that should report
      // the app back on screen, but the framework walks a state machine
      // to work these out and a jump in what the platform reports can
      // skip one. setForeground returns at once when the flag has not
      // moved, so arriving here a second time costs nothing.
      onResume: () => unawaited(player.setForeground(true)),
    );
  }

  static Future<AppServices> boot() async {
    final settings = SettingsService.instance;
    await settings.load();

    // Not interchangeable implementations of the same trick: desktop
    // spawns the yt-dlp binary, Android drives a Python runtime bundled
    // in the APK because the platform forbids exec'ing a downloaded
    // binary, and iOS, which forbids running any other program at all,
    // runs yt-dlp on a Python embedded in the app itself.
    final YtdlpBackend ytdlp = Platform.isAndroid
        ? YtdlpAndroidBackend()
        : Platform.isIOS
            ? YtdlpPythonBackend()
            : YtdlpProcessBackend();
    // Douyin needs a browser page, which only these have; elsewhere its
    // links go to yt-dlp like any other site's.
    final YtdlpBackend backend =
        Platform.isAndroid || Platform.isIOS || Platform.isMacOS
            ? DouyinBackend(ytdlp)
            : ytdlp;

    final queue = DownloadManager(backend);
    final player = PlayerService(queue)
      ..keepScreenOnForVideo = settings.keepScreenOnForVideo
      ..autoPlayNext = settings.autoPlayNext;

    final services = AppServices._(
      backend: backend,
      queue: queue,
      player: player,
      // Firing the timer pauses rather than tears down, so the item is
      // still loaded in the morning and resumes where it stopped. The
      // last seconds before it fade the sound out.
      sleepTimer: SleepTimer(player.stop)..onFade = player.setSleepFade,
      settings: settings,
      ytdlp: YtdlpStatusService(backend),
      network: NetworkStatus(),
    );

    // A restart is worth a line of its own: the timer does not survive
    // one, so it explains a timer that has gone quiet.
    final sleepLog = await SleepLog.open();
    sleepLog?.add('app started');
    services.sleepTimer.onEvent = sleepLog?.add;

    // The sleep timer's boundary modes are resolved by the player as
    // each item ends; the player in turn tells the timer once playback
    // has actually stopped.
    player
      ..screenOn = Screen.isOn
      ..stopAtItemEnd = (() => services.sleepTimer.stopAtItemEnd)
      ..onPlaybackEnded = services.sleepTimer.onPlaybackEnded
      ..onItemEnded = sleepLog?.add
      ..onFinishedChanged = ((finished) =>
          unawaited(settings.setLastPlayedFinished(finished)))
      ..onCurrentChanged = ((id) {
        // The queue orders itself around the playhead: a shared link is
        // inserted after this item, and downloads run from it outwards.
        queue.nowPlayingId = id;
        unawaited(settings.setLastPlayedId(id));
        if (id != null) sleepLog?.add('current: ${queue.byId(id)?.title}');
        // What the quality menu will offer, asked once per video while
        // it starts; the answer is saved on the item.
        if (id != null) queue.prefetchResolutions(id);
      });

    // Setting a sleep timer is someone saying they are going to sleep,
    // which is a better signal than any clock: the app goes dark for it,
    // and stays that way until they say otherwise.
    services.sleepTimer.onStarted = () {
      if (!settings.darkOnSleepTimer) return;
      if (settings.themeMode == ThemeMode.dark) return;
      unawaited(settings.setThemeMode(ThemeMode.dark));
    };

    // The phone's Do Not Disturb, shown in the sleep timer sheet.
    // Android only: iOS lets an app neither read Focus nor open its page.
    if (Platform.isAndroid) {
      services._dnd = DndStatus.platform();
      unawaited(services._dnd!.refresh());
    }

    settings.addListener(() {
      player.keepScreenOnForVideo = settings.keepScreenOnForVideo;
      player.autoPlayNext = settings.autoPlayNext;
      services._applyDownloadChoice();
    });

    queue
      // The queue asks before spending a round trip on a preview; the
      // answer is the user's setting crossed with the connection they
      // are on, which is knowledge neither the queue nor the settings
      // has on its own.
      ..previewAllowed = services.canStreamNow
      // The quality menu's sizes are hundreds of megabytes: Wi-Fi only.
      ..switchAllowed = (() => services.network.isUnmetered)
      // A download landing for the item being streamed is the moment to
      // swap to the real file.
      ..onReady = player.adoptDownloadedFile
      // And a copy at another resolution landing, for the item playing.
      ..onFileReplaced =
          ((item) => player.adoptDownloadedFile(item, replacing: true))
      // And before either, the picture of a download in progress, for the
      // item being streamed: the real resolution, long before the file.
      ..onPicture = player.offerGrowingPicture;

    // Arms the queue with the tier for the connection it is starting on,
    // before [queue.load] can fetch anything. Every later change —
    // Wi-Fi dropping to mobile data, or the user moving either tier in
    // Settings — comes through the same call.
    services._applyDownloadChoice();
    services.network.addListener(services._applyDownloadChoice);
    services.network.addListener(services._stopSwitchesOffWifi);

    // Plays a newly added item once there is something to play it from,
    // by either route. See [_autoPlay].
    queue.addListener(services._maybeStartPending);

    // Not awaited: the first share must not wait on a connectivity
    // probe, and until it answers the connection counts as unmetered.
    unawaited(services.network.start());

    await services._startAudioService();

    // Before the queue loads: a download it resumes is work like any
    // other, and the app is on screen now, which is when Android allows
    // the service to start.
    if (DownloadKeepAlive.supported) {
      services._keepAlive = DownloadKeepAlive(queue)..start();
    }

    // Deliberately not awaited. Checking the newest release is a network
    // round trip, and installing one is a download — neither should hold
    // the first frame. The queue runs on whatever yt-dlp is present now,
    // and picks up the newer one on the next item.
    unawaited(
      services.ytdlp.refreshAndMaybeUpdate(
        autoUpdate: settings.autoUpdateYtdlp,
      ),
    );

    // Known now, not when the item comes back after the first frame. A
    // link shared while the app was closed is delivered a few lines down,
    // and with no playhead it went to the top: above the item playback
    // then carried on from, so the row below that was not the new one.
    if (settings.resumeLastPlayed) queue.nowPlayingId = settings.lastPlayedId;
    await queue.load();
    // Restore is NOT done here. It has to happen after the first frame,
    // with the video controller attached - see [restoreLastPlayed].
    await services._startShareIntake();
    services._watchLifecycle();
    return services;
  }

  /// Puts back whatever was playing when the app was last closed,
  /// loaded and seeked but paused.
  ///
  /// Call this after the first frame, and only once the player's
  /// [PlayerService.videoController] has been touched. A media_kit
  /// [Player] opens with `vid=no` and it is attaching a VideoController
  /// that sets `vid=auto`; a file opened before that attachment is
  /// decoded without a video track at all. The audio plays and the
  /// position advances, but mpv reports no video dimensions, so the
  /// texture is never sized and the picture stays black for the whole
  /// item. Restoring from boot() - before runApp, before any UI, and so
  /// before the lazily built controller exists - did exactly that.
  ///
  /// Runs after [queue.load] because the item has to exist to be found,
  /// and failures are swallowed: not restoring costs the user a tap,
  /// while throwing here would cost them the app.
  Future<void> restoreLastPlayed() async {
    if (!settings.resumeLastPlayed) return;
    final id = settings.lastPlayedId;
    if (id == null) return;
    try {
      final item = queue.items.firstWhere(
        (i) => i.id == id && i.isPlayable,
        orElse: () => throw StateError('gone'),
      );
      await player.playItem(
        item,
        autoPlay: false,
        finished: settings.lastPlayedFinished,
      );
    } catch (e) {
      // Removed since, or its file was cleared from storage.
      DebugLogger.log('AppServices', 'nothing to restore for $id: $e');
    }
  }

  /// How much to fetch right now: the user's tier for the connection in
  /// use. Two questions folded into one, the same shape as
  /// [canStreamNow] — what the user asked for, and what they are on.
  DownloadChoice get downloadChoice =>
      settings.downloadChoiceOn(network.downloadNetwork);

  /// Mode for a link that arrives without one of its own, which is every
  /// share: it is the tier for the connection it arrived on.
  PlaybackMode get defaultMode => downloadChoice.mode;

  /// Hands the current tier to the queue, which parks and re-points
  /// whatever it is fetching if that tier has moved. See
  /// [DownloadManager.applyDownloadChoice].
  void _applyDownloadChoice() =>
      unawaited(queue.applyDownloadChoice(downloadChoice));

  /// A size the quality menu is fetching stops when Wi-Fi is lost,
  /// rather than finishing on mobile data.
  void _stopSwitchesOffWifi() {
    if (!network.isUnmetered) unawaited(queue.cancelSwitches());
  }

  /// Whether an item may be streamed before its download finishes.
  ///
  /// Two questions folded into one: what the user asked for, and what
  /// the connection in use makes of it.
  bool canStreamNow() => network.allows(settings.streamWhileDownloading);

  /// Marks [item] as the thing to start once it can be started.
  ///
  /// Only ever called with the player idle. Nothing is interrupted, and
  /// if the user starts something else in the meantime the intention is
  /// quietly dropped — they have answered the question themselves.
  /// Whether a link that has just arrived should start by itself.
  ///
  /// [playing] is whether audio is actually running, *not* whether an
  /// item is loaded. A restored session leaves the last item loaded but
  /// paused, so reading "loaded" as "busy" turned this off on every
  /// launch after the first: nothing was ever interrupted because
  /// nothing was ever started. Someone paused is not someone listening,
  /// and the link they just shared is the more recent thing they asked
  /// for.
  static bool wantsAutoPlay({required bool enabled, required bool playing}) =>
      enabled && !playing;

  Future<void> _autoPlay(QueueItem item) async {
    if (!wantsAutoPlay(
      enabled: settings.autoPlayOnAdd,
      playing: player.playing,
    )) {
      return;
    }
    // A newly added link has neither a file nor a stream for a few
    // seconds, so auto-play cannot be a single call. It is a standing
    // intention, held by the player so the media session can show it,
    // that [_maybeStartPending] discharges as soon as either arrives.
    //
    // Shared from another app with this one already gone again, and the
    // screen still on: the user is back in that app, so the link waits
    // for their tap. See [PlayerService.holdAutoPlay].
    final held = !player.onScreen && await Screen.isOn() == true;
    // Asked while something else may have started.
    if (player.playing) return;
    player.startWhenReady(item, held: held);
    // The stream is what makes this feel immediate rather than eventual.
    // Without one the item still starts — just when its download lands.
    unawaited(queue.ensurePreview(item.id));
  }

  /// Runs on every queue change, and starts the pending item the moment
  /// it has a file or a stream behind it.
  void _maybeStartPending() {
    final waiting = player.waiting;
    if (waiting == null) return;

    // Something else is playing now, so the moment has passed: starting
    // would interrupt a choice the user made more recently than this one.
    // Again playing, not loaded: see [_autoPlay].
    if (player.playing && player.current?.id != waiting.id) {
      player.stopWaiting();
      return;
    }

    final item = queue.byId(waiting.id);
    // Gone, or given up on: nothing will ever arrive to start from, and
    // the session must not go on saying it is about to play.
    if (item == null || item.state == ItemState.failed) {
      player.stopWaiting();
      return;
    }
    if (!item.canStartNow) return;

    DebugLogger.log('AppServices', 'auto-playing ${item.title}');
    unawaited(player.startWaiting());
  }

  /// Phones only: registers the media session that keeps playback alive
  /// with the screen off — Android's foreground service, and on iOS the
  /// lock-screen and Control Center controls (the `audio` background
  /// mode in Info.plist is what keeps the app running). Desktop has no
  /// equivalent and needs none — the process is not frozen when its
  /// window loses focus.
  Future<void> _startAudioService() async {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    try {
      _audioHandler = await AudioService.init<MyTubeAudioHandler>(
        builder: () => MyTubeAudioHandler(player),
        config: const AudioServiceConfig(
          androidNotificationChannelId: 'com.mytube.app.playback',
          androidNotificationChannelName: 'Playback',
          // Not the launcher icon, which is audio_service's default:
          // Android keeps only a small icon's alpha, and the launcher
          // icon is a solid square, so the shade drew a blank block.
          androidNotificationIcon: 'drawable/ic_stat_mytube',
          // Both deliberately false, and the pair is what keeps
          // background playback alive.
          //
          // Dropping the foreground service on a pause is a one-way
          // door on Android 14+: taking it back needs
          // startForegroundService(), which a backgrounded app is
          // refused ("Background started FGS: Disallowed"). The service
          // is then merely bound, the process falls to cached, Android
          // freezes it about a minute later, and playback dies mid-item
          // — leaving the notification, which stopForeground() detaches
          // rather than removes, still showing the last state it saw.
          // So the service holds the foreground through a pause, and
          // only Stop tears it down.
          //
          // androidNotificationOngoing then has nothing left to do — a
          // foreground service's notification is already ongoing — and
          // audio_service asserts the two cannot be mixed.
          androidNotificationOngoing: false,
          androidStopForegroundOnPause: false,
        ),
      );
    } catch (e, s) {
      // A missing media session costs background playback, not the app.
      DebugLogger.error('AppServices', e, s);
    }
  }

  Future<void> _startShareIntake() async {
    if (!ShareIntake.supported) return;
    final intake = ShareIntake(_acceptSharedUrl);
    _shareIntake = intake;
    await intake.start();
  }

  /// Handles a link arriving from another app's share sheet.
  Future<void> _acceptSharedUrl(String payload) async {
    final result = await queue.add(payload);
    final item = result.item;
    _seekIfLoaded(result);
    switch (result.outcome) {
      case AddOutcome.added:
        if (item != null) {
          // A share carries no mode of its own, so it takes the default
          // the user set in Settings. Set before the auto-play below,
          // which resolves a stream for whichever mode this is.
          item.mode = defaultMode;
          // With more than one queue, the share is put to the user: it
          // is already in the queue on screen, and the home page offers
          // to move it. A link is never left waiting on the answer --
          // the user is often back in the other app before they give it.
          if (queue.queues.length > 1) {
            pendingQueueChoice.value = [
              ...?pendingQueueChoice.value,
              item,
            ];
          } else {
            shareFeedback.value = L10n.current.queuedTitle(item.title);
          }
          unawaited(_autoPlay(item));
        }
      case AddOutcome.duplicate:
        shareFeedback.value = duplicateMessage(result);
      case AddOutcome.playlist:
        // Nothing is queued yet — a shared playlist still has to be put
        // to the user. It waits here rather than in a callback for the
        // same reason the feedback above does: a share can land before
        // any page exists to ask.
        pendingPlaylist.value = result.playlist;
      case AddOutcome.failed:
        shareFeedback.value = result.message ?? L10n.current.couldNotReadLink;
      case AddOutcome.rejected:
        shareFeedback.value = L10n.current.shareHadNoLink;
    }
  }

  /// A link to something already queued, carrying a start time, moves
  /// it there. The queue has the new resume point; the player needs
  /// telling only when it holds the item, and would otherwise write its
  /// own position back over it on the next tick.
  void _seekIfLoaded(AddResult result) {
    final start = result.startSeconds;
    if (result.outcome != AddOutcome.duplicate || start == null) return;
    if (player.current?.id != result.item?.id) return;
    unawaited(player.seek(Duration(seconds: start)));
  }

  /// What to tell the user about a link that was already queued.
  ///
  /// Names the queue when it is not the one on screen: "already in the
  /// queue", read while looking at a queue without it, sounds wrong.
  String duplicateMessage(AddResult result) {
    final l10n = L10n.current;
    final start = result.startSeconds;
    final found = queue.queueById(result.item?.queueId);
    final elsewhere = found != null && found.id != queue.activeQueueId
        ? l10n.queueName(found)
        : null;
    if (start == null) {
      return elsewhere == null
          ? l10n.alreadyInQueue
          : l10n.alreadyInNamedQueue(elsewhere);
    }
    final m = start ~/ 60;
    final s = (start % 60).toString().padLeft(2, '0');
    final h = m ~/ 60;
    final clock = h > 0
        ? '$h:${(m % 60).toString().padLeft(2, '0')}:$s'
        : '$m:$s';
    return elsewhere == null
        ? l10n.alreadyInQueueMovedTo(clock)
        : l10n.alreadyInNamedQueueMovedTo(elsewhere, clock);
  }

  /// Last message from a share, for the home page to surface. Held here
  /// rather than passed through a callback because a share can land
  /// before any page is mounted.
  final shareFeedback = ValueNotifier<String?>(null);

  /// A shared playlist waiting on the user's yes. The home page clears it
  /// once it has asked.
  final pendingPlaylist = ValueNotifier<PlaylistInfo?>(null);

  /// Shared links just put in the queue on screen, for the home page to
  /// offer moving to another. Only set while there is more than one
  /// queue. Cleared by the home page once it has asked.
  final pendingQueueChoice = ValueNotifier<List<QueueItem>?>(null);

  /// Moves the links [items] into queue [queueId] after a share put them
  /// in another, where a share goes: after whatever is playing there, or
  /// at its top.
  ///
  /// Putting a link in a queue other than the one on screen is saying
  /// "not now", so one still waiting to start by itself is let go of.
  /// One already playing goes on playing: stopping it would be a change
  /// nobody asked for.
  void moveShared(List<QueueItem> items, String queueId) {
    for (final item in items) {
      queue.moveItem(item.id, queueId,
          placement: QueuePlacement.afterPlaying);
      if (queueId != queue.activeQueueId && player.waiting?.id == item.id) {
        player.stopWaiting();
      }
    }
  }

  /// Removes [ids] from whichever queues hold them, with their files,
  /// letting the player go first if it holds one: mpv keeps the file it
  /// has open, and the row it shows would be one the queue no longer has.
  Future<int> removeItems(Iterable<String> ids) async {
    final going = ids.toSet();
    final current = player.current?.id;
    if (current != null && going.contains(current)) {
      await player.forget(current);
    }
    return queue.removeAll(going);
  }

  /// Deletes queue [id], keeping its videos in the default queue or
  /// removing them. See [DownloadManager.deleteQueue].
  Future<void> deleteQueue(String id, {required bool keepItems}) async {
    if (!keepItems) {
      final current = player.current?.id;
      if (current != null && queue.queueIdOf(current) == id) {
        await player.forget(current);
      }
    }
    await queue.deleteQueue(id, keepItems: keepItems);
  }

  /// Adds a URL typed or pasted in the app, applying the default mode.
  ///
  /// A playlist link comes back as [AddOutcome.playlist] with nothing
  /// queued; the caller confirms it and then calls [addPlaylist].
  Future<AddResult> addUrl(String url, {PlaybackMode? mode}) async {
    final result = await queue.add(url, queueId: queue.activeQueueId);
    final item = result.item;
    _seekIfLoaded(result);
    if (result.outcome == AddOutcome.added && item != null) {
      item.mode = mode ?? defaultMode;
      // Typed, pasted or shared, it is the same request: this is the
      // thing the user wants to watch.
      unawaited(_autoPlay(item));
    }
    return result;
  }

  /// Queues the entries of a playlist the user has accepted.
  ///
  /// With nothing playing, the first entry starts — the same rule a
  /// single share follows. Deliberately the first and not the whole
  /// run: the rest download in order behind it.
  ///
  /// [newQueueName] puts them in a new queue of that name instead of the
  /// one on screen, and shows it.
  Future<AddAllResult> addPlaylist(
    List<PlaylistEntry> entries, {
    PlaybackMode? mode,
    String? newQueueName,
  }) async {
    String? target;
    if (newQueueName != null && newQueueName.trim().isNotEmpty) {
      target = queue.createQueue(newQueueName).id;
    }
    final result = await queue.addAll(entries,
        mode: mode ?? defaultMode, queueId: target);
    if (target != null) {
      // Shown only once there is something in it. A playlist whose every
      // video is queued somewhere already would leave an empty queue on
      // screen that nobody asked for, so that one goes again.
      if (result.added.isEmpty) {
        await queue.deleteQueue(target, keepItems: false);
      } else {
        queue.selectQueue(target);
      }
    }
    if (result.added.isNotEmpty) unawaited(_autoPlay(result.added.first));
    return result;
  }

  /// Takes on a queue scanned from another device's QR codes.
  ///
  /// The codes carry links and nothing else — no titles, no modes. Both
  /// are things this device answers for itself: the title arrives with
  /// the download, and the mode is whatever this user set as their
  /// default, exactly as it would be for a share.
  Future<AddAllResult> addScannedQueue(
    List<String> urls, {
    required QueuePlacement placement,
  }) async {
    // The player is holding an item that is about to stop existing, and
    // pausing is not enough: it would keep the file open and go on
    // showing a row the queue no longer has. Only the queue on screen is
    // replaced, so only a video in that one is let go of.
    if (placement == QueuePlacement.replace &&
        player.currentQueueId == queue.activeQueueId) {
      await player.unload();
    }

    return queue.addAll(
      [for (final url in urls) PlaylistEntry(url: url, title: '')],
      mode: defaultMode,
      placement: placement,
      queueId: queue.activeQueueId,
    );
  }

  Future<void> dispose() async {
    queue.removeListener(_maybeStartPending);
    network.removeListener(_applyDownloadChoice);
    network.removeListener(_stopSwitchesOffWifi);
    network.dispose();
    ytdlp.dispose();
    _keepAlive?.dispose();
    await _shareIntake?.dispose();
    await _audioHandler?.dispose();
    player.dispose();
    sleepTimer.dispose();
    queue.dispose();
    shareFeedback.dispose();
    pendingPlaylist.dispose();
    pendingQueueChoice.dispose();
  }
}

/// Makes [AppServices] reachable from any widget.
class ServicesScope extends InheritedWidget {
  const ServicesScope({
    super.key,
    required this.services,
    required super.child,
  });

  final AppServices services;

  static AppServices of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<ServicesScope>();
    assert(scope != null, 'No ServicesScope above this widget');
    return scope!.services;
  }

  @override
  bool updateShouldNotify(ServicesScope oldWidget) =>
      services != oldWidget.services;
}
