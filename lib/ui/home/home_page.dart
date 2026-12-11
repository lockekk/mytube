import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../l10n/l10n.dart';
import '../../models/queue_item.dart';
import '../../services/core/app_services.dart';
import '../../services/queue/download_manager.dart';
import '../../services/share/link_drop.dart';
import '../../services/ytdlp/ytdlp_backend.dart';
import '../player/player_pane.dart';
import '../player/sleep_timer_sheet.dart';
import '../settings/settings_page.dart';
import '../theme/app_theme.dart';
import '../transfer/queue_qr_dialog.dart';
import '../transfer/queue_scan_page.dart';
import 'queue_bar.dart';
import 'queue_tile.dart';
import 'split_view.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _urlController = TextEditingController();

  /// Player fills the window; the queue is hidden.
  bool _fullscreen = false;

  /// The fullscreen was put on by turning the phone on its side, so
  /// turning it upright again takes it off. One asked for with the
  /// button is the user's to leave.
  bool _fullscreenFromTurn = false;

  /// Which way the screen stood last time, so a turn can be told apart
  /// from everything else that changes the media query.
  Orientation? _orientation;

  /// Controls ignore input, so a pocket or a sleeve cannot seek or skip.
  /// Only the unlock button stays live.
  bool _locked = false;

  /// True while the link field is open. It stays shut by default:
  /// sharing from YouTube is how videos normally arrive, so a field
  /// that is always on screen costs a row of the queue every session
  /// and catches the keyboard on a stray tap.
  bool _adding = false;

  /// True while a link is being expanded. Reading a playlist is a
  /// network round trip, so the bar has to say something is happening or
  /// the user taps Add again and again.
  bool _busy = false;

  /// The share-feedback notifier, kept so [dispose] can detach without
  /// touching the widget tree.
  ValueNotifier<String?>? _feedback;

  /// Same, for playlists shared in from another app.
  ValueNotifier<PlaylistInfo?>? _playlistPrompt;

  /// Same, for shared links to offer another queue for.
  ValueNotifier<List<QueueItem>?>? _queuePrompt;

  /// True while that offer is on screen, so a second share arriving
  /// under it waits for it to close rather than stacking another.
  bool _choosingQueue = false;

  /// Links dragged onto the window, on the desktop.
  late final LinkDrop _drop = LinkDrop(_addDropped);

  /// Null while the backend check is in flight, so the setup banner does
  /// not flash on every launch before yt-dlp has been located.
  String? _backendProblem;
  bool _checkedBackend = false;

  @override
  void initState() {
    super.initState();
    _drop.start();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkBackend();
      // Drain before listening: a share that *launched* the app is
      // handled during boot, before this page exists, so the message is
      // already sitting there and no change notification is coming.
      _drainShareFeedback();
      // Held directly: dispose() may not look up an InheritedWidget, so
      // the notifier has to be reachable without the context by then.
      _feedback = _services.shareFeedback
        ..addListener(_onShareFeedback);
      _drainPendingPlaylist();
      _playlistPrompt = _services.pendingPlaylist
        ..addListener(_onPendingPlaylist);
      _drainQueueChoice();
      _queuePrompt = _services.pendingQueueChoice
        ..addListener(_onQueueChoice);
    });
  }

  @override
  void dispose() {
    _feedback?.removeListener(_onShareFeedback);
    _playlistPrompt?.removeListener(_onPendingPlaylist);
    _queuePrompt?.removeListener(_onQueueChoice);
    _drop.dispose();
    _urlController.dispose();
    if (Platform.isAndroid || Platform.isIOS) {
      // Otherwise the device is left immersive, or stuck in whatever
      // orientation the lock pinned.
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    }
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _followTurn();
  }

  AppServices get _services => ServicesScope.of(context);

  Future<void> _checkBackend() async {
    final reason = await _services.backend.unavailableReason();
    if (!mounted) return;
    setState(() {
      _backendProblem = reason;
      _checkedBackend = true;
    });
  }

  void _onShareFeedback() {
    // Clearing the notifier from inside its own callback would re-enter
    // the dispatch it is running in, so the drain waits for the frame.
    WidgetsBinding.instance.addPostFrameCallback((_) => _drainShareFeedback());
  }

  void _drainShareFeedback() {
    if (!mounted) return;
    final message = _services.shareFeedback.value;
    if (message == null) return;
    _services.shareFeedback.value = null;
    _toast(message);
  }

  void _onPendingPlaylist() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _drainPendingPlaylist());
  }

  Future<void> _drainPendingPlaylist() async {
    if (!mounted) return;
    final info = _services.pendingPlaylist.value;
    if (info == null) return;
    _services.pendingPlaylist.value = null;
    await _resolvePlaylist(info);
  }

  void _onQueueChoice() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _drainQueueChoice());
  }

  /// Offers the queues for links just shared in. They are in the queue on
  /// screen already. The picker moves them to the chosen queue or, on
  /// timeout, to the default queue. Dismissing it keeps them where they are.
  Future<void> _drainQueueChoice() async {
    if (!mounted || _choosingQueue) return;
    final queue = _services.queue;
    final shared = [
      for (final item in _services.pendingQueueChoice.value ?? <QueueItem>[])
        if (queue.byId(item.id) != null) item,
    ];
    _services.pendingQueueChoice.value = null;
    if (shared.isEmpty) return;
    final l10n = context.l10n;
    final from = shared.first.queueId;
    _choosingQueue = true;
    final String? picked;
    try {
      picked = await pickQueue(
        context,
        _services,
        title: l10n.chooseQueueTitle(shared.length),
        selectedId: from,
        autoPickDefault: true,
      );
    } finally {
      _choosingQueue = false;
    }
    if (!mounted) return;
    final target = queue.queueById(picked) ?? queue.queueById(from);
    if (target != null) {
      // All of them, not only those in [from]'s queue: a batch can have
      // landed in two, with the queue on screen changed between shares.
      // Any already in [target] stay where they are.
      if (picked != null) _services.moveShared(shared, target.id);
      _toast(l10n.addedToNamedQueue(l10n.queueName(target)));
    }
    // Another share may have come in while this one was being asked about.
    _drainQueueChoice();
  }

  /// Offers the other queues for [item], and moves it to the one picked,
  /// at its end.
  Future<void> _move(QueueItem item) async {
    final l10n = context.l10n;
    final queue = _services.queue;
    final picked = await pickQueue(
      context,
      _services,
      title: l10n.moveTo,
      exclude: {item.queueId},
    );
    final target = queue.queueById(picked);
    if (target == null || !mounted) return;
    if (queue.moveItem(item.id, target.id)) {
      _toast(l10n.movedTo(l10n.queueName(target)));
    }
  }

  /// "Added", naming the queue once there is more than one to mean.
  String _addedTo(AppLocalizations l10n) {
    final queue = _services.queue;
    return queue.queues.length > 1
        ? l10n.addedToNamedQueue(l10n.queueName(queue.activeQueue))
        : l10n.addedToQueue;
  }

  void _toggleAdding() {
    setState(() => _adding = !_adding);
    if (!_adding) FocusManager.instance.primaryFocus?.unfocus();
  }

  void _closeAdding() {
    if (!_adding) return;
    setState(() => _adding = false);
    FocusManager.instance.primaryFocus?.unfocus();
  }

  void _toggleFullscreen() {
    setState(() {
      _fullscreen = !_fullscreen;
      _fullscreenFromTurn = false;
    });
    _applySystemUi();
  }

  /// Mobile only: turning the device on its side with something loaded
  /// goes fullscreen, as YouTube does. Leaving fullscreen leaves the
  /// device as it is, the player beside the queue, and only the next turn
  /// goes fullscreen again. Turning back upright undoes a fullscreen the
  /// turn put on.
  ///
  /// Not on a desktop, where a window dragged wider is no turn at all.
  /// Not under another page either, whose system bars would vanish.
  ///
  /// Assigns rather than calling setState: this runs from
  /// [didChangeDependencies], and the build it needs follows anyway.
  void _followTurn() {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    final orientation = MediaQuery.orientationOf(context);
    final previous = _orientation;
    _orientation = orientation;
    if (previous == null || previous == orientation) return;

    if (orientation == Orientation.landscape) {
      if (_fullscreen || _services.player.current == null) return;
      if (!(ModalRoute.isCurrentOf(context) ?? true)) return;
      _fullscreen = true;
      _fullscreenFromTurn = true;
    } else {
      if (!_fullscreenFromTurn) return;
      _fullscreen = false;
      _fullscreenFromTurn = false;
    }
    _applySystemUi();
  }

  void _toggleLock() {
    setState(() => _locked = !_locked);
    _applySystemUi();
  }

  /// Mobile only: fullscreen hides the system bars, and locking pins the
  /// current orientation so the picture cannot flip while the controls
  /// are unreachable.
  void _applySystemUi() {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    SystemChrome.setEnabledSystemUIMode(
      _fullscreen ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
    );
    if (_locked) {
      final orientation = MediaQuery.of(context).orientation;
      SystemChrome.setPreferredOrientations(
        orientation == Orientation.landscape
            ? const [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]
            : const [DeviceOrientation.portraitUp, DeviceOrientation.portraitDown],
      );
    } else {
      SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    }
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _addFromField() async {
    final text = _urlController.text.trim();
    // A playlist link can take seconds to read. Without this guard a
    // second Enter starts a second probe of the same URL.
    if (text.isEmpty || _busy) return;
    setState(() => _busy = true);
    final result = await _services.addUrl(text);
    if (!mounted) return;
    setState(() => _busy = false);
    switch (result.outcome) {
      case AddOutcome.added:
        _urlController.clear();
        _closeAdding();
        _toast(_addedTo(context.l10n));
      case AddOutcome.duplicate:
        _urlController.clear();
        _closeAdding();
        _toast(_services.duplicateMessage(result));
      case AddOutcome.playlist:
        // Expanded but not queued. Clear the field first: whatever the
        // user decides, the link has been dealt with.
        _urlController.clear();
        _closeAdding();
        final info = result.playlist;
        if (info != null) await _resolvePlaylist(info);
      case AddOutcome.failed:
        // Left as typed, like a rejection: a playlist that could not be
        // read is often a private or region-locked one, and the link is
        // still the thing worth keeping.
        _toast(result.message ?? context.l10n.couldNotReadLink);
      case AddOutcome.rejected:
        // Left open, and left as typed: the text is nearly always a
        // link with something wrong with it, and clearing it would
        // throw away the part worth correcting.
        _toast(context.l10n.notALink);
    }
  }

  /// Puts an expanded playlist to the user, then queues what they chose.
  Future<void> _resolvePlaylist(PlaylistInfo info) async {
    final picked = await showDialog<(_PlaylistChoice, String?)>(
      context: context,
      builder: (context) => _PlaylistDialog(info: info),
    );
    if (picked == null || !mounted) return;
    final (choice, newQueueName) = picked;

    switch (choice) {
      case _PlaylistChoice.first:
        final result = await _services.addUrl(info.entries.first.url);
        if (!mounted) return;
        _toast(result.outcome == AddOutcome.duplicate
            ? _services.duplicateMessage(result)
            : _addedTo(context.l10n));
      case _PlaylistChoice.all:
        final result = await _services.addPlaylist(
          info.entries,
          newQueueName: newQueueName,
        );
        if (!mounted) return;
        _toast(_addedMessage(context.l10n, result));
    }
  }

  static String _addedMessage(AppLocalizations l10n, AddAllResult result) {
    final added = result.added.length;
    final skipped = result.duplicates;
    if (added == 0) return l10n.alreadyInQueue;
    return skipped == 0
        ? l10n.addedVideos(added)
        : l10n.addedVideosSkipped(added, skipped);
  }

  Future<void> _pasteAndAdd() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    final text = data?.text?.trim();
    if (text == null || text.isEmpty) {
      _toast(context.l10n.clipboardEmpty);
      return;
    }
    _urlController.text = text;
    await _addFromField();
  }

  /// A link dragged onto the window, taken exactly as a paste is: into
  /// the field, which opens so the busy state of a long playlist has
  /// somewhere to show, and a link that will not take is left there to
  /// correct. A plain video is added before the field is ever drawn.
  Future<void> _addDropped(String text) async {
    // Swapping the field's text mid-probe would show one link while
    // another is being read.
    if (_busy) {
      _toast(context.l10n.stillReadingLink);
      return;
    }
    _urlController.text = text;
    if (!_adding) setState(() => _adding = true);
    await _addFromField();
  }

  /// Reads a queue off another device's screen and takes it on.
  Future<void> _scanQueue() async {
    final scanned = await scanQueue(context);
    if (scanned == null || !mounted) return;
    final result = await _services.addScannedQueue(
      scanned.urls,
      placement: scanned.placement,
    );
    if (!mounted) return;
    _toast(_addedMessage(context.l10n, result));
  }

  /// Starts [item]. No navigation: the player pane sits at the top of
  /// this screen, so playing something is visible where the user
  /// already is.
  ///
  /// An item whose download has not landed is started from a stream
  /// instead, resolving one first if the tap got here before the probe
  /// did. That costs a second or so and is why the row stays tappable
  /// while it is still downloading.
  Future<void> _play(QueueItem item) async {
    final player = _services.player;
    if (item.canStartNow) return player.playItem(item);

    await _services.queue.ensurePreview(item.id);
    // Still nothing: the probe failed, or the setting and the connection
    // between them said no. Either way the item plays when it lands.
    if (!item.canStartNow) {
      if (mounted) _toast(context.l10n.notReadyYet);
      return;
    }
    await player.playItem(item);
  }

  Future<void> _remove(QueueItem item) async {
    await _services.player.forget(item.id);
    await _services.queue.remove(item.id);
  }

  /// Throws away what has been fetched for [item] and starts it again.
  ///
  /// The player lets go first. mpv holds the file open while it is
  /// loaded, so deleting it underneath would leave the app playing media
  /// nothing is fetching any more — the same reason [_remove] does this.
  ///
  /// The row that was playing is then started again rather than left
  /// silent: restarting the thing you are watching is a request to watch
  /// it, and the stream resolves well before the file lands.
  Future<void> _restart(QueueItem item) async {
    final wasPlaying = _services.player.current?.id == item.id;
    await _services.player.forget(item.id);
    await _services.queue.restart(item.id);
    if (!mounted) return;
    if (!wasPlaying) {
      _toast(context.l10n.startingOver);
      return;
    }
    await _play(item);
  }

  /// Asks for [item] in [mode]: play it that way if it is ready,
  /// otherwise fetch it that way.
  Future<void> _selectMode(QueueItem item, PlaybackMode mode) async {
    final refetches = item.needsRefetchFor(mode);
    if (item.mode != mode) {
      await _services.queue.setMode(item.id, mode);
      if (refetches) {
        // The file was discarded and the item re-queued, so there is
        // nothing to play until the download finishes.
        if (mounted) _toast(context.l10n.redownloadingAsVideo);
        return;
      }
    }
    if (!item.isPlayable) return;

    final player = _services.player;
    if (player.current?.id == item.id) {
      // Already loaded: turn the video surface on or off in place. A
      // reload would restart the decoder and re-seek for no reason.
      await player.setVideoVisible(mode == PlaybackMode.video);
      return;
    }
    await _play(item);
  }

  @override
  Widget build(BuildContext context) {
    final services = ServicesScope.of(context);

    return PopScope(
      // Back leaves fullscreen or unlocks before it leaves the app.
      canPop: !_fullscreen && !_locked && !_adding,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_adding) {
          _closeAdding();
          return;
        }
        setState(() {
          if (_locked) {
            _locked = false;
          } else {
            _fullscreen = false;
            _fullscreenFromTurn = false;
          }
        });
        _applySystemUi();
      },
      // Any pointer event at all means a drag held over the window has
      // ended: the system keeps them for itself while one lasts.
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerHover: (_) => _drop.settle(),
        onPointerDown: (_) => _drop.settle(),
        child: Stack(
          children: [
            _buildScaffold(services),
            Positioned.fill(
              child: ValueListenableBuilder(
                valueListenable: _drop.hovering,
                builder: (context, hovering, _) =>
                    _DropHint(visible: hovering),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildScaffold(AppServices services) {
    return Scaffold(
      // Fullscreen means the player owns the window: no app bar, no
      // queue, nothing but the picture and its controls.
      appBar: _fullscreen
          ? null
          : AppBar(
              // What is playing, by name. The app's own name says
              // nothing the system does not already show around the
              // window, so it is only the fallback.
              title: ListenableBuilder(
                // The queue too: an item can start playing under its URL
                // and learn its name a moment later.
                listenable:
                    Listenable.merge([services.player, services.queue]),
                builder: (context, _) {
                  final current = services.player.current;
                  return Text(
                    current != null && current.hasTitle
                        ? current.title
                        : 'MyTube',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  );
                },
              ),
              actions: [
                IconButton(
                  tooltip: _adding ? context.l10n.close : context.l10n.addLink,
                  onPressed: _toggleAdding,
                  icon: Icon(
                    _adding ? LucideIcons.x : LucideIcons.plus,
                    size: 19,
                    color: _adding
                        ? Theme.of(context).colorScheme.primary
                        : null,
                  ),
                ),
                if (queueCodeSupported)
                  ListenableBuilder(
                    listenable: services.queue,
                    builder: (context, _) {
                      // Nothing queued is nothing to hand over, and a
                      // code of an empty list would be a code that adds
                      // nothing.
                      if (services.queue.activeItems.isEmpty) {
                        return const SizedBox.shrink();
                      }
                      return IconButton(
                        tooltip: context.l10n.sendQueueToPhone,
                        onPressed: () => showQueueQrDialog(context),
                        icon: const Icon(LucideIcons.qrCode, size: 18),
                      );
                    },
                  ),
                if (queueScanSupported)
                  IconButton(
                    tooltip: context.l10n.scanQueue,
                    onPressed: _scanQueue,
                    icon: const Icon(LucideIcons.scanLine, size: 19),
                  ),
                if (sleepTimerSupported)
                  ListenableBuilder(
                    // The boundary modes take their countdown from the
                    // player, so the label has to follow both.
                    listenable: Listenable.merge(
                        [services.sleepTimer, services.player]),
                    builder: (context, _) {
                      final label =
                          sleepTimerLabel(services.sleepTimer, services.player);
                      // Idle, the moon says everything the word did, so
                      // it goes alone. Running, the countdown stays —
                      // how long is left is the one thing the icon
                      // cannot tell you.
                      if (label == null) {
                        return IconButton(
                          tooltip: context.l10n.sleepTimer,
                          onPressed: () => showSleepTimerSheet(context),
                          icon: const Icon(LucideIcons.moon, size: 17),
                        );
                      }
                      return TextButton.icon(
                        onPressed: () => showSleepTimerSheet(context),
                        icon: Icon(
                          LucideIcons.moon,
                          size: 17,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                        label: Text(label),
                      );
                    },
                  ),
                ListenableBuilder(
                  listenable: services.player,
                  builder: (context, _) {
                    // Locking with nothing playing would do nothing.
                    if (services.player.current == null) {
                      return const SizedBox.shrink();
                    }
                    return IconButton(
                      tooltip: _locked
                          ? context.l10n.unlock
                          : context.l10n.lockControls,
                      onPressed: _toggleLock,
                      icon: Icon(
                        _locked ? LucideIcons.lock : LucideIcons.unlock,
                        size: 17,
                        color: _locked
                            ? Theme.of(context).colorScheme.primary
                            : null,
                      ),
                    );
                  },
                ),
                IconButton(
                  tooltip: context.l10n.settings,
                  icon: const Icon(LucideIcons.settings, size: 19),
                  onPressed: () async {
                    await Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => const SettingsPage()),
                    );
                    if (mounted) await _checkBackend();
                  },
                ),
              ],
            ),
      body: SafeArea(
        // Fullscreen deliberately draws under the system bars.
        top: !_fullscreen,
        bottom: !_fullscreen,
        child: Stack(
          children: [
            // Locking ignores the whole body — the queue included, since
            // a stray touch reordering the queue is no better than one
            // seeking the video.
            IgnorePointer(
              ignoring: _locked,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  // Side by side for a landscape screen or window,
                  // stacked for a portrait one.
                  final wide = SplitView.axisFor(constraints.biggest) ==
                      Axis.horizontal;
                  return _fullscreen
                      ? _buildPlayer(expand: true)
                      : wide
                          ? _buildWide(services, constraints.biggest)
                          : _buildNarrow(services, constraints.biggest);
                },
              ),
            ),
            // In fullscreen there is no app bar to unlock from, so the
            // one live control has to float over the picture.
            if (_locked && _fullscreen)
              Positioned(
                right: 12,
                bottom: 12,
                child: _UnlockButton(onPressed: _toggleLock),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildPlayer({required bool expand}) => PlayerPane(
        expand: expand,
        fullscreen: _fullscreen,
        onToggleFullscreen: _toggleFullscreen,
      );

  /// Player left, queue right.
  Widget _buildWide(AppServices services, Size space) => _buildSplit(
        services,
        axis: Axis.horizontal,
        space: space,
        ratio: () => services.settings.splitSideBySide,
        onRatio: services.settings.setSplitSideBySide,
        reset: () => services.settings.clearSplit(Axis.horizontal),
        // Only ever used for an item with no picture to measure.
        fallback: 0.6,
      );

  /// Player on top, queue underneath.
  Widget _buildNarrow(AppServices services, Size space) => _buildSplit(
        services,
        axis: Axis.vertical,
        space: space,
        ratio: () => services.settings.splitStacked,
        onRatio: services.settings.setSplitStacked,
        reset: () => services.settings.clearSplit(Axis.vertical),
        fallback: 0.5,
      );

  /// The two panes and the handle between them.
  ///
  /// Watches the player as well as the settings: with nothing playing
  /// there is no player pane, and a divider above an empty box would be
  /// a handle for resizing nothing — so the queue takes the lot until
  /// something plays.
  /// [ratio] is a getter, not a value: read as a value here it would be
  /// captured before the [ListenableBuilder] below ever runs, so the
  /// rebuild that a drag triggers would keep re-rendering the old split
  /// and the handle would look stuck.
  Widget _buildSplit(
    AppServices services, {
    required Axis axis,
    required Size space,
    required double? Function() ratio,
    required ValueChanged<double> onRatio,
    required VoidCallback reset,
    required double fallback,
  }) {
    return ListenableBuilder(
      listenable: Listenable.merge([services.player, services.settings]),
      builder: (context, _) {
        final queue = _buildQueueColumn(services);
        final player = services.player;
        if (player.current == null) return queue;

        // The user's own split wins wherever they have set one. Failing
        // that the picture decides: the pane is made the size the video
        // actually needs, so nothing is scaled down and no black is
        // added around it. The fixed number is the last resort, for an
        // item with no picture to measure.
        //
        // 16:9 stands in until the picture reports its own shape, which
        // takes as long as the first frame does to decode. The stand-in
        // is right for most of what gets played here, and where it is
        // wrong it is a far better guess than a flat half the screen —
        // that gap is one of the moves the pane used to make on its way
        // to the size it was always going to settle at.
        //
        // Listening keeps the same box. It is the same player with the
        // picture switched off, and the pane jumping to another size on
        // the switch moved every control out from under the thumb.
        final fit = SplitView.fitRatio(
          axis: axis,
          space: space,
          aspect: player.videoAspect ?? 16 / 9,
        );

        return SplitView(
          axis: axis,
          ratio: ratio() ?? fit ?? fallback,
          onRatioChanged: onRatio,
          onDragEnd: services.settings.commitSplit,
          onReset: () {
            reset();
            services.settings.commitSplit();
          },
          first: _buildPlayer(expand: true),
          second: queue,
        );
      },
    );
  }

  Widget _buildQueueColumn(AppServices services) {
    return Column(
      children: [
        if (_checkedBackend && _backendProblem != null)
          _SetupBanner(
            message: _backendProblem!,
            onOpenSettings: () async {
              await Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
              );
              if (mounted) await _checkBackend();
            },
          ),
        // Grows and shrinks in place rather than appearing whole, so
        // the queue below is visibly pushed down instead of jumping.
        AnimatedSize(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          alignment: Alignment.topCenter,
          child: _adding
              ? _AddUrlBar(
                  controller: _urlController,
                  onSubmit: _addFromField,
                  onPaste: _pasteAndAdd,
                  busy: _busy,
                )
              : const SizedBox(width: double.infinity),
        ),
        ListenableBuilder(
          // The player too: the chip of the queue playing is marked.
          listenable: Listenable.merge([services.queue, services.player]),
          builder: (context, _) => QueueBar(services: services),
        ),
        Expanded(
          child: ListenableBuilder(
            // Both: the rows come from the queue, but which row is
            // marked as playing comes from the player.
            listenable: Listenable.merge([services.queue, services.player]),
            builder: (context, _) => _QueueList(
              services: services,
              onPlay: _play,
              onRemove: _remove,
              onRetry: (item) => services.queue.retry(item.id),
              onRestart: _restart,
              onSelectMode: _selectMode,
              onMove: _move,
            ),
          ),
        ),
      ],
    );
  }
}

class _QueueList extends StatelessWidget {
  const _QueueList({
    required this.services,
    required this.onPlay,
    required this.onRemove,
    required this.onRetry,
    required this.onRestart,
    required this.onSelectMode,
    required this.onMove,
  });

  final AppServices services;
  final void Function(QueueItem) onPlay;
  final void Function(QueueItem) onRemove;
  final void Function(QueueItem) onRetry;
  final void Function(QueueItem) onRestart;
  final void Function(QueueItem, PlaybackMode) onSelectMode;
  final void Function(QueueItem) onMove;

  @override
  Widget build(BuildContext context) {
    final queue = services.queue;
    final items = queue.activeItems;
    if (items.isEmpty) return const _EmptyState();

    final player = services.player;
    final currentId = player.current?.id;

    return ReorderableListView.builder(
      // One list per queue. Switching rebuilds it, which ends a drag that
      // was under way -- its indices belong to the queue it started in --
      // and starts the next queue at its own top rather than scrolled to
      // wherever the last one was.
      key: ValueKey('queue-list-${items.first.queueId}'),
      padding: const EdgeInsets.fromLTRB(
          AppTheme.gutter, 4, AppTheme.gutter, AppTheme.gutter),
      itemCount: items.length,
      onReorderItem: (from, to) =>
          queue.reorder(from, to, queueId: items.first.queueId),
      // The tiles carry their own drag handle, so the platform one would
      // be a second affordance for the same gesture.
      buildDefaultDragHandles: false,
      proxyDecorator: (child, index, animation) => Material(
        color: Colors.transparent,
        elevation: 6,
        borderRadius: BorderRadius.circular(AppTheme.radius),
        child: child,
      ),
      itemBuilder: (context, index) {
        final item = items[index];
        return Padding(
          key: ValueKey(item.id),
          padding: const EdgeInsets.only(bottom: 8),
          child: QueueTile(
            item: item,
            index: index,
            isCurrent: item.id == currentId,
            // Only the playing row carries a playback line; on every
            // other row the number would be the last position it was
            // left at, which is not what a line reads as.
            playProgress: item.id == currentId ? player.progress : null,
            isStreaming: item.id == currentId && player.isStreaming,
            // Keeps a row that has not been previewed yet tappable, so
            // "start this one now" is not limited to whichever item the
            // queue happened to probe.
            canStream: services.canStreamNow(),
            onPlay: () => onPlay(item),
            onRemove: () => onRemove(item),
            onRetry: () => onRetry(item),
            onRestart: () => onRestart(item),
            onSelectMode: (mode) => onSelectMode(item, mode),
            onMove: () => onMove(item),
          ),
        );
      },
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(LucideIcons.listMusic, size: 40, color: scheme.outline),
            const SizedBox(height: 14),
            Text(
              context.l10n.nothingQueued,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            Text(
              context.l10n.emptyHint,
              textAlign: TextAlign.center,
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

/// What the user chose to do with an expanded playlist.
enum _PlaylistChoice { all, first }

/// Asks before a playlist becomes a queue full of rows.
///
/// The count is the point of the dialog: "add this playlist" reads the
/// same whether it holds three videos or three hundred, and only one of
/// those is something a user would agree to without being told.
class _PlaylistDialog extends StatefulWidget {
  const _PlaylistDialog({required this.info});

  final PlaylistInfo info;

  @override
  State<_PlaylistDialog> createState() => _PlaylistDialogState();
}

class _PlaylistDialogState extends State<_PlaylistDialog> {
  /// Put the whole list in a queue of its own. Off by default: adding to
  /// the queue on screen is what this always did.
  bool _newQueue = false;

  /// The new queue's name, filled in with the playlist's own: it is what
  /// the user picked it for. Shown the moment the box is ticked, so the
  /// name is seen and can be changed before the queue exists.
  late final _name = TextEditingController(text: info.title);

  PlaylistInfo get info => widget.info;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _addAll() {
    // Emptied by the user: the playlist's name is still a better name
    // than none.
    final typed = _name.text.trim();
    Navigator.of(context).pop((
      _PlaylistChoice.all,
      _newQueue ? (typed.isEmpty ? info.title : typed) : null,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final count = info.entries.length;
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(info.title, maxLines: 2, overflow: TextOverflow.ellipsis),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l10n.videoCount(count)),
          if (info.truncated) ...[
            const SizedBox(height: 8),
            Text(
              l10n.playlistTruncated(count),
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
          const SizedBox(height: 4),
          CheckboxListTile(
            value: _newQueue,
            onChanged: (on) => setState(() => _newQueue = on ?? false),
            title: Text(l10n.inNewQueue),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            dense: true,
          ),
          if (_newQueue)
            TextField(
              controller: _name,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _addAll(),
              decoration: InputDecoration(
                labelText: l10n.queueNameHint,
                isDense: true,
              ),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        TextButton(
          onPressed: () =>
              Navigator.of(context).pop((_PlaylistChoice.first, null)),
          child: Text(l10n.justTheFirst),
        ),
        FilledButton(
          onPressed: _addAll,
          child: Text(l10n.addAllCount(count)),
        ),
      ],
    );
  }
}

class _AddUrlBar extends StatelessWidget {
  const _AddUrlBar({
    required this.controller,
    required this.onSubmit,
    required this.onPaste,
    this.busy = false,
  });

  final TextEditingController controller;
  final VoidCallback onSubmit;
  final VoidCallback onPaste;

  /// True while a link is being expanded.
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          AppTheme.gutter, 8, AppTheme.gutter, 4),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: controller,
              // Opened by a deliberate tap, so the keyboard is what the
              // user came for; making them tap the field as well would
              // be a second tap for nothing.
              autofocus: true,
              enabled: !busy,
              onSubmitted: (_) => onSubmit(),
              textInputAction: TextInputAction.done,
              autocorrect: false,
              decoration: InputDecoration(
                hintText: busy
                    ? context.l10n.readingPlaylist
                    : context.l10n.pasteLinkHint,
                prefixIcon: const Icon(LucideIcons.link, size: 17),
              ),
            ),
          ),
          const SizedBox(width: 8),
          // Same footprint either way, so the row does not jump when a
          // playlist link turns the button into a spinner.
          SizedBox.square(
            dimension: 40,
            child: busy
                ? const Center(
                    child: SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                : IconButton.filledTonal(
                    tooltip: context.l10n.pasteAndAdd,
                    onPressed: onPaste,
                    icon: const Icon(Icons.content_paste, size: 18),
                  ),
          ),
        ],
      ),
    );
  }
}

class _SetupBanner extends StatelessWidget {
  const _SetupBanner({required this.message, required this.onOpenSettings});

  final String message;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      color: scheme.errorContainer,
      padding: const EdgeInsets.fromLTRB(AppTheme.gutter, 10, 8, 10),
      child: Row(
        children: [
          Icon(LucideIcons.alertCircle, size: 17, color: scheme.onErrorContainer),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: scheme.onErrorContainer),
            ),
          ),
          TextButton(onPressed: onOpenSettings, child: Text(context.l10n.fix)),
        ],
      ),
    );
  }
}

/// Covers the window while a link is held over it, so letting go is not
/// a guess. Never takes a pointer: a stale one must not block the app.
class _DropHint extends StatelessWidget {
  const _DropHint({required this.visible});

  final bool visible;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return IgnorePointer(
      child: AnimatedOpacity(
        opacity: visible ? 1 : 0,
        duration: const Duration(milliseconds: 120),
        child: ColoredBox(
          color: scheme.surface.withValues(alpha: 0.88),
          child: Padding(
            padding: const EdgeInsets.all(AppTheme.gutter),
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(color: scheme.primary, width: 2),
                borderRadius: BorderRadius.circular(AppTheme.radius),
              ),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(LucideIcons.listPlus, size: 36, color: scheme.primary),
                    const SizedBox(height: 12),
                    Text(context.l10n.dropToAdd,
                        style: theme.textTheme.titleMedium),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The one control that stays live while the screen is locked.
class _UnlockButton extends StatelessWidget {
  const _UnlockButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black54,
      shape: const CircleBorder(),
      child: IconButton(
        tooltip: context.l10n.unlock,
        onPressed: onPressed,
        icon: const Icon(LucideIcons.lock, size: 18, color: Colors.white),
      ),
    );
  }
}
