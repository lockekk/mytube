import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../models/queue_item.dart';
import '../core/debug_logger.dart';
import '../core/settings_service.dart';
import '../queue/download_manager.dart';
import '../queue/queue_order.dart';
import '../ytdlp/growing_picture.dart';
import 'audio_focus.dart';
import 'audio_route.dart';
import 'loudness.dart';
import 'paired_devices.dart';
import 'traced_player.dart';

/// Playback for the queue: one media_kit [Player] shared by every item,
/// on every platform.
///
/// Keeping a single player avoids the gap and the audio-focus churn that
/// tearing one down and building another between tracks would cause.
class PlayerService extends ChangeNotifier {
  static const _tag = 'Player';

  PlayerService(this._queue) {
    _wire();
    // At startup, not on the first play. The unplug half of this could
    // afford to wait — nothing is playing, so nothing can be
    // interrupted — but the block half cannot: a car stereo connecting
    // to an app that has played nothing yet is exactly the case it
    // exists for, and a watcher that has not started sees no device to
    // refuse the play from.
    PairedDevices.watchLinks((name, connected) =>
        unawaited(_route.noteBluetooth(name, connected: connected)));
    unawaited(_route.watch());
  }

  /// mpv's prefix for a file that is still being written, used for the
  /// picture of a download in progress — see [offerGrowingPicture].
  /// Reading into the fragment yt-dlp is part-way through writing, mpv
  /// waits for the rest of it rather than taking half a frame.
  static const _growing = 'appending://';

  final DownloadManager _queue;

  final TracedPlayer player = TracedPlayer(
    configuration: PlayerConfiguration(
      // mpv's own log, and only when the app is already being traced:
      // the parts of a swap that take the longest happen inside mpv,
      // after open() has returned, and nothing on this side can see
      // them.
      logLevel: DebugLogger.verbose ? MPVLogLevel.v : MPVLogLevel.error,
    ),
  );

  /// Built on first use, and that must not be before the first frame.
  ///
  /// Creating it marks the player as having a video controller attached,
  /// and from then on `open()` waits for that controller to be ready —
  /// which waits for a frame. Touch this during startup, before runApp,
  /// and the restore deadlocks against a frame that cannot be drawn
  /// until startup finishes. The UI is the only thing that should reach
  /// for it.
  late final VideoController videoController = VideoController(player);

  late final AudioFocus _focus = AudioFocus(
    onPause: _pauseForInterruption,
    onResume: _resumeAfterInterruption,
    onDuck: _duck,
  );

  /// The other half of "something else is happening to the sound": not
  /// another app wanting it, but a change in where it was going — the
  /// headphones taken away, or a car stereo arriving and helping itself
  /// to the play button.
  late final AudioRoute _route = AudioRoute(
    onUnplugged: _pauseForUnplug,
    onReplugged: _resumeAfterUnplug,
    onBlockedPlay: _pauseForBlockedDevice,
    onBlockChanged: blockChanged,
    // Read through on every call, never torn off: the set is replaced
    // when the user ticks a box, and a tear-off would hold the one that
    // existed the first time anything played.
    isBlocked: (key) =>
        SettingsService.instance.audioDevicesBlocked.contains(key),
    noteDevice: (key) =>
        unawaited(SettingsService.instance.noteAudioDevice(key)),
  );

  /// Lists what is connected now, so the settings screen can offer the
  /// device someone is sitting in front of rather than an empty list.
  Future<void> refreshAudioDevices() => _route.refresh();

  /// True while a device the user has blocked is connected. Its keys
  /// start nothing then, however long it has been there.
  bool get blockedDeviceHere => _route.blockedDeviceHere;

  /// True while the media session says nothing about what is loaded: a
  /// blocked device is connected and the user has not started anything
  /// since it came. Once they have, it shows what they chose to play. A
  /// car's screen reads that session and there is only the one, so the
  /// notification and the lock screen go blank with it.
  bool get hiddenFromDevice => blockedDeviceHere && !_startedWithDevice;

  /// True when there is no session at all for the device to see: hidden,
  /// and nothing playing.
  ///
  /// Not simply "not playing". Between one item and the next nothing is
  /// playing for as long as the next one takes to find, and leaving then
  /// would drop the foreground service in the middle of a drive, with no
  /// way back to it from the background.
  bool get withdrawnFromDevice => hiddenFromDevice && !playing;

  /// Whether playback has been started since the blocked device came, or
  /// was already running when it did.
  bool _startedWithDevice = false;

  /// A blocked device came or went, or the user changed the list.
  void blockChanged() {
    _startedWithDevice = _playing;
    _publish();
  }

  /// True while a duck is in force, so the restore can be made
  /// idempotent and can be driven from more than one place.
  bool _ducked = false;

  /// mpv's volume, full and ducked.
  ///
  /// 68, not 30. mpv's `volume` property is cubic — the gain it applies
  /// is `(volume / 100)³` — so the 30 this used to pass was not the 70%
  /// cut it reads as but a 31 dB one, which is inaudible rather than
  /// quiet. 68 cubes to 0.31, the ~10 dB duck actually wanted: still
  /// there underneath a navigation prompt, well out of its way.
  static const _fullVolume = 100.0;
  static const _duckedVolume = 68.0;

  /// Drops under an interruption, or comes back after one.
  ///
  /// Safe to call when nothing has changed, which is what lets every
  /// path out of an interruption call it rather than only the one that
  /// is supposed to: a duck whose matching end never arrives — because
  /// the focus was lost outright, or handed back — would otherwise
  /// leave the app quiet for the rest of its life, with nothing in the
  /// UI to explain it and nothing short of a restart to clear it.
  void _duck(bool quiet) {
    if (_ducked == quiet) return;
    _ducked = quiet;
    unawaited(_applyVolume());
  }

  /// How far the sleep timer has faded the sound: 1 untouched, 0 silent.
  /// Scales whatever the duck leaves rather than replacing it.
  double _fade = 1.0;

  /// The sleep timer's fade, from 1 down to 0 as its countdown runs out,
  /// and back to 1 once playback has stopped — which puts the volume
  /// back where it was before the fade, duck and all, rather than at
  /// full. Android's own media volume is never touched.
  void setSleepFade(double level) {
    final clamped = level.clamp(0.0, 1.0);
    if (_fade == clamped) return;
    _fade = clamped;
    unawaited(_applyVolume());
  }

  bool _volumeBusy = false;
  bool _volumeDirty = false;

  /// Sends mpv the volume the duck and the fade come to.
  ///
  /// One write at a time, and always the newest. The fade asks ten times
  /// a second, and media_kit runs every call through one lock: queued as
  /// they came, its writes would line up ahead of the pause the timer
  /// ends with, and behind a call stuck in mpv they would pile up
  /// without end.
  Future<void> _applyVolume() async {
    _volumeDirty = true;
    if (_volumeBusy) return;
    _volumeBusy = true;
    while (_volumeDirty) {
      _volumeDirty = false;
      final volume = (_ducked ? _duckedVolume : _fullVolume) * _fade;
      try {
        await player.setVolume(volume);
      } catch (e) {
        DebugLogger.log(_tag, 'could not set the volume to $volume: $e');
      }
    }
    _volumeBusy = false;
  }

  /// Runs from a swap until playback visibly resumes, so the log can
  /// say how long the screen was black. Null when no swap is pending.
  Stopwatch? _swapClock;
  Duration _swapFrom = Duration.zero;

  /// True while a file is being opened and seeked into place.
  ///
  /// mpv reports position 0 for a freshly opened file, before the seek
  /// that puts it where the user left off. Those zeroes must not reach
  /// the queue: written back as the item's resume point, they erase the
  /// very thing the open is about to restore.
  bool _opening = false;

  /// Where the last seek was sent, until a position report shows the
  /// player has got there. Null when no seek is outstanding.
  ///
  /// mpv seeks asynchronously and goes on reporting the old place until
  /// it lands. Taking those reports at face value undid the seek as far
  /// as anyone could tell: two quick taps on forward each added ten
  /// seconds to the same stale position and went ten between them, not
  /// twenty, and the scrubber jumped back for a tick before going on.
  Duration? _seekTarget;
  DateTime _seekSentAt = DateTime(0);

  /// How close a report has to come to [_seekTarget] to count as the
  /// player having arrived.
  static const _seekArrived = Duration(seconds: 1);

  /// How long to wait for that before believing the reports anyway: a
  /// seek that mpv dropped, or one clamped onto the end, never arrives.
  static const _seekPatience = Duration(seconds: 2);

  /// What [playing] answers while an open is in flight, or null when
  /// none is.
  ///
  /// Opening a media stops mpv for a few hundred milliseconds, and mpv
  /// reports that as `playing = false`. Letting that reach the media
  /// session is not cosmetic. audio_service turns any `playing: false`
  /// into stopForeground(), and Android will not hand a backgrounded app
  /// its foreground service back: the process drops to cached, is frozen
  /// a minute later, and the sound stops for good — while the
  /// notification, detached rather than removed, goes on claiming to
  /// play. So an open reports the state it is opening *into*, which is
  /// the only state a listener was ever in.
  bool? _openingInto;

  /// True when the pause was Android's idea rather than the user's.
  /// Only such a pause is picked back up when the interruption ends; a
  /// deliberate one stays put however the focus moves afterwards.
  bool _pausedByInterruption = false;

  final _subs = <StreamSubscription<dynamic>>[];

  QueueItem? _current;
  int? _videoWidth;
  int? _videoHeight;
  bool _playing = false;
  bool _buffering = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  double _rate = 1.0;

  /// Mirrors the current item's mode, but is also flipped on its own when
  /// the user hides video for a ready item without re-fetching it.
  bool _videoVisible = true;

  /// What the player currently holds for [_current].
  ///
  /// Three states rather than a streaming/not bool, because there is a
  /// third case that matters: a stream was opened and came to nothing.
  /// Telling that apart from "already on the file" is what lets the
  /// download be adopted anyway instead of the item sitting dead.
  _Source _source = _Source.none;

  /// True when the item is playing before its download has finished:
  /// streamed, or its picture read off the download in progress with the
  /// sound still streamed. Shown in the UI as a quiet marker, not as a
  /// warning: it is the feature working, not a degraded state.
  bool get isStreaming =>
      _source == _Source.stream || _source == _Source.partial;

  /// How long a stream gets to produce its first frame before it is
  /// written off.
  ///
  /// The whole promise of this feature is *sooner*. A stream that opens
  /// and then hangs — a signed URL the site refuses, a dead CDN edge —
  /// breaks that promise in the worst way, because the file would have
  /// played and the user is left watching nothing instead. So it gets a
  /// generous few seconds and then the app stops waiting on it.
  static const _streamGrace = Duration(seconds: 8);

  Timer? _streamWatchdog;

  /// User preference: hold the screen awake while a video plays.
  bool keepScreenOnForVideo = true;

  /// False once the app has left the screen. The wakelock reads it, and
  /// so does the timer that stops the picture after a long absence.
  ///
  /// It once decided the video track directly — detached on the way
  /// out, reattached on the way back — on the theory that Android
  /// taking the video surface would otherwise stop mpv with it. That
  /// was a misreading: what stopped playback was media_kit's `Video`
  /// widget, which pauses the player on its own when the app
  /// backgrounds unless told not to, and it is now told not to. The
  /// track switch was never what kept the sound alive; done on every
  /// trip out, it only made each one cost a second of silence. See
  /// [_offScreenGrace] for what replaced it.
  bool _foreground = true;

  /// How long the app stays off screen before the picture stops being
  /// decoded.
  ///
  /// What it saves is most of a CPU core. Off screen, media_kit takes
  /// mpv's video output away and the decoder carries on regardless, at
  /// full frame rate with nowhere to send the picture. Measured on a
  /// Pixel 9: about 1.5 cores for the whole app with the picture
  /// decoding, under a tenth of one without it. Stopping it is silent.
  ///
  /// Bringing it back is not. mpv treats selecting a video track as a
  /// restart of playback and holds the sound until the picture has
  /// caught up: 1.1 to 2 seconds of silence, measured. Done on every
  /// return to the app, that was what took this away the first time.
  /// So coming back does not bring the picture with it while the sound
  /// is playing. It returns at a moment that interrupts the sound
  /// anyway — a pause, a seek, the next item — or when the user taps
  /// for it, knowing what a tap costs. See [pictureParked].
  ///
  /// A minute, so a glance at another app — a message answered, a link
  /// copied — comes back to a picture that never went anywhere.
  static const _offScreenGrace = Duration(seconds: 60);
  Timer? _offScreenTimer;

  /// True once the app has been off screen for [_offScreenGrace], and the
  /// picture has stopped being decoded because nobody could see it.
  ///
  /// The app's decision, not the user's: [_videoVisible] is not touched.
  /// Cleared by [_unpark].
  bool _pictureParked = false;

  /// Whether the picture is stopped to save the battery and the user is
  /// to be offered it back: the pane says so, and a tap calls
  /// [showPicture].
  bool get pictureParked => _pictureParked && _canPark && videoVisible;

  /// Whether the picture of what is loaded can stop without the sound
  /// stopping with it. Only a file that carries its own sound. A
  /// stream's sound is a second URL attached to the picture, and mpv
  /// left with that picture deselected sat at position zero for ever
  /// (see [playItem]), so a stream keeps its picture.
  bool get _canPark =>
      _source == _Source.file && _current?.audioPath == null;

  /// User preference: roll on to the next ready item when one finishes.
  bool autoPlayNext = true;

  /// A link added with nothing playing, waiting for a stream or a file
  /// to start from. See [startWhenReady].
  QueueItem? get waiting => _waiting;

  /// Whether the app is on screen.
  bool get onScreen => _foreground;
  QueueItem? _waiting;
  bool _startingWaiting = false;

  /// The waiting link is held back: the user went to another app before
  /// it started, so it loads paused and waits for a tap. See [holdAutoPlay].
  bool get waitHeld => _waiting != null && _waitHeld;
  bool _waitHeld = false;

  /// What is playing started by itself and the user has not touched it
  /// since. Pausing, stopping or opening anything clears it.
  bool _autoStarted = false;

  /// Asks whether the screen is still on as the app leaves it, which
  /// tells another app coming in front from the screen going off. Null
  /// where nothing can tell, and nothing is then held. See [holdAutoPlay].
  Future<bool?> Function()? screenOn;
  /// Marks [item] as about to play, before there is anything to open.
  ///
  /// The media session shows it as loading, which is playing as far as
  /// Android is concerned, and that is the point. The app takes its
  /// foreground service now, while it is on screen to be allowed it,
  /// and keeps it until the item starts. Without that, removing the
  /// paused item put the session to idle, the service went, and the
  /// item arriving after the screen went off could not get it back:
  /// Android refuses a foreground service to an app in the background.
  ///
  /// [held] starts it already held back: see [holdAutoPlay].
  void startWhenReady(QueueItem item, {bool held = false}) {
    // The user's own start, even with a blocked device about.
    if (blockedDeviceHere) _startedWithDevice = true;
    _waiting = item;
    _waitHeld = held;
    DebugLogger.log(_tag,
        '${held ? 'holding' : 'waiting to start'} ${item.title}');
    _publish();
  }

  /// Drops the wait: the item went, failed, or something else started.
  void stopWaiting() {
    final item = _waiting;
    if (item == null) return;
    _waiting = null;
    _waitHeld = false;
    DebugLogger.log(_tag, 'no longer waiting to start ${item.title}');
    _publish();
  }

  /// Starts the waiting item. Once only, however many queue changes ask
  /// while it opens.
  Future<void> startWaiting() async {
    final item = _waiting;
    if (item == null || _startingWaiting) return;
    _startingWaiting = true;
    final held = _waitHeld;
    try {
      // [playItem] clears the wait in the same step as it makes the item
      // current, so the session never sees a moment with neither.
      // Held, it loads ready to play and the user's tap starts it.
      await playItem(item, autoPlay: !held);
      if (_current?.id == item.id) _autoStarted = !held;
    } finally {
      _startingWaiting = false;
      // Still waiting means it refused: nothing to open after all.
      if (identical(_waiting, item)) stopWaiting();
    }
  }

  /// Asked as each item finishes: stop here instead of advancing?
  /// Wired to the sleep timer's end-of-file mode.
  bool Function()? stopAtItemEnd;

  /// Called once playback has actually ended, so a spent sleep timer can
  /// clear itself.
  void Function()? onPlaybackEnded;

  /// Told in plain words what became of each item as it finished, and
  /// whether the sleep timer had a say. Kept in the sleep log.
  void Function(String event)? onItemEnded;

  /// True once a finished item is no longer offered to the outside
  /// world, until something is started.
  ///
  /// The item stays loaded, so the app can still show it and play it
  /// again, but the media session stops carrying it. Leaving it there is
  /// what put last night's title on a car stereo that connected the next
  /// morning: Android hides a paused media card after a while, but the
  /// session behind it lives as long as the process, and the car reads
  /// the session. A play arriving from outside is refused for the same
  /// reason -- the car sends one as it connects, and honouring it would
  /// put the title straight back.
  ///
  /// Not at the moment the item finishes, though. Until then it is
  /// offered like a paused one, so a car's screen or the lock screen can
  /// play it again -- see [_offerFinished].
  bool get ended => _finish == _Finish.ended;
  _Finish _finish = _Finish.none;

  /// Told when the item starts or stops being finished, so that outlives
  /// the process: the offer does not survive a restart, so an item
  /// restored finished comes back [ended]. Set by the owner.
  void Function(bool finished)? onFinishedChanged;

  /// How long a finished item is offered when it finished on the
  /// device's own speaker, with nothing to wait for the departure of.
  static const _offerOnSpeaker = Duration(minutes: 10);

  /// Wall-clock time the speaker's offer began, and the check that ends
  /// it. See [_offerFinished] for why it is not a plain timer.
  DateTime? _offeredAt;
  Timer? _offerCheck;

  void _setFinish(_Finish value) {
    if (_finish == value) return;
    final wasFinished = _finish != _Finish.none;
    _finish = value;
    if (value != _Finish.offered) _stopOffering();
    final finished = value != _Finish.none;
    if (finished != wasFinished) onFinishedChanged?.call(finished);
  }

  /// Keeps the item that just finished on offer for as long as someone
  /// may still want to play it again from outside the app.
  ///
  /// Through a car or headphones, that is until they disconnect: the
  /// car's screen offers it for the rest of the drive, and leaving lets
  /// it go. On the device's own speaker it is [_offerOnSpeaker]. A device
  /// that connects in the meantime ends it either way -- see
  /// [AudioRoute.holdWhileConnected].
  ///
  /// The speaker's limit is checked against the wall clock rather than
  /// run as a timer. A Dart timer counts only the time the CPU is awake,
  /// and nothing holds it awake once playback stops: a ten-minute timer
  /// started at bedtime could still be running in the morning, with the
  /// notification still up. A check every half minute of awake time
  /// catches the first moment the phone is up again.
  Future<void> _offerFinished() async {
    final heldByDevice = await _route.holdWhileConnected(_withdrawFinished);
    if (_finish != _Finish.offered) {
      // Something started while the devices were being listed.
      _route.cancelHold();
      return;
    }
    if (heldByDevice) return;
    _offeredAt = DateTime.now();
    _offerCheck = Timer.periodic(
        const Duration(seconds: 30), (_) => _checkSpeakerOffer());
  }

  void _checkSpeakerOffer() {
    final at = _offeredAt;
    if (at == null || DateTime.now().difference(at) < _offerOnSpeaker) {
      return;
    }
    _withdrawFinished();
  }

  void _withdrawFinished() {
    if (_finish != _Finish.offered) return;
    DebugLogger.log(_tag, 'no longer offering ${_current?.title}');
    _setFinish(_Finish.ended);
    _publish();
  }

  void _stopOffering() {
    _offerCheck?.cancel();
    _offerCheck = null;
    _offeredAt = null;
    _route.cancelHold();
  }

  /// Emitted whenever the transport state changes, so the audio_service
  /// handler can mirror it into the media notification.
  final _stateChanges = StreamController<void>.broadcast();
  Stream<void> get stateChanges => _stateChanges.stream;

  QueueItem? get current => _current;

  /// How far through the current item playback is, 0..1, or null before
  /// a duration is known.
  ///
  /// For the thin line on the queue row: with the transport controls
  /// hidden it is the only thing on screen saying how far in the user
  /// is, so it has to be readable at a glance rather than exact.
  double? get progress {
    if (_duration <= Duration.zero) return null;
    final value = _position.inMilliseconds / _duration.inMilliseconds;
    return value.clamp(0.0, 1.0);
  }

  bool get playing => _openingInto ?? _playing;
  bool get buffering => _buffering;
  Duration get position => _position;
  Duration get duration => _duration;
  double get rate => _rate;
  bool get hasMedia => _current != null;

  /// The picture's width over its height, or null before any picture
  /// has been decoded at all.
  ///
  /// The last shape reported, which is not always the shape of what is
  /// open this instant: reopening blanks mpv's numbers for a moment,
  /// and this deliberately holds the previous answer across that gap
  /// rather than reporting "nothing to measure" to a pane sized from
  /// it. Stream and file are two copies of one video, so the held
  /// answer is also the right one.
  ///
  /// What it is for is the split: the pane holding the video should be
  /// exactly the size that video needs, and only the file can say what
  /// that is.
  ///
  /// Deliberately mpv's own numbers for the file, and not the video
  /// controller's rect: that rect is the size of the output surface,
  /// which media_kit keeps in step with the widget it is drawn into. Ask
  /// it how big the picture is and it answers with the size of the box
  /// you are trying to work out — a loop that settles wherever the
  /// clamp stops it, with black around the video to show for it.
  double? get videoAspect {
    final width = _videoWidth;
    final height = _videoHeight;
    if (width == null || height == null || width <= 0 || height <= 0) {
      return null;
    }
    return width / height;
  }

  /// The size of the picture decoded from what is open now, by its short
  /// side: 1080 for 1920x1080, and for a Short at 1080x1920. Null until
  /// a frame of it has been decoded.
  ///
  /// Unlike [videoAspect], nothing is held over from what was open
  /// before. That answer is right for the shape of two copies of one
  /// video, and wrong for the size of the one now open.
  int? get resolution {
    final width = _pictureWidth;
    final height = _pictureHeight;
    if (width == null || height == null) return null;
    return min(width, height);
  }

  int? _pictureWidth;
  int? _pictureHeight;

  /// True when a video surface should be on screen: the file carries a
  /// video stream and the user has not chosen to listen only.
  bool get videoVisible =>
      _videoVisible && _current != null && !_current!.audioOnlyFile;

  void _wire() {
    if (DebugLogger.verbose) {
      _subs.add(player.stream.log.listen((event) {
        final swap = _swapClock;
        if (swap == null) return;
        DebugLogger.log(
            'mpv', '${swap.elapsedMilliseconds}ms ${event.prefix}: ${event.text.trim()}');
      }));
    }
    _subs.add(player.stream.playing.listen((value) {
      _playing = value;
      _applyWakelock();
      _publish();
      // A pause has already stopped the sound, so a picture stopped to
      // save the battery comes back for nothing — if anyone is there to
      // see it. An open's own momentary stop is not one: the open
      // decides the track itself.
      if (!value && _foreground && !_opening) unawaited(_unpark());
    }));
    _subs.add(player.stream.buffering.listen((value) {
      _buffering = value;
      final swap = _swapClock;
      if (swap != null) {
        DebugLogger.log(_tag,
            'buffering=$value at ${swap.elapsedMilliseconds}ms into the swap');
      }
      _publish();
    }));
    _subs.add(player.stream.position.listen((value) {
      final swap = _swapClock;
      if (swap != null && value > _swapFrom) {
        DebugLogger.log(_tag,
            'picture back ${swap.elapsedMilliseconds}ms after the swap');
        _swapClock = null;
      }
      // The stream is working; it no longer needs watching.
      if (value > Duration.zero) _cancelStreamWatchdog();
      if (_behindSeek(value)) return;
      _position = value;
      _watchPictureEdge(value);
      final item = _current;
      if (item != null && !_opening) {
        _queue.rememberPosition(item.id, value.inSeconds);
      }
      // Deliberately not _publish(). The media session extrapolates
      // position from the last update, its timestamp and the speed, so
      // a steady tick tells it nothing it cannot work out — and every
      // publish makes audio_service re-post the notification. At four
      // a second Android rate-limits those, which leaves the
      // notification stuck on an older frame than the session: its
      // buttons then send the state that is already true (pause while
      // paused), so nothing happens and the controls look dead.
      // Position reaches the session on the state changes below, and
      // after a seek, which are the only times it actually jumps.
      notifyListeners();
    }));
    // A null is not news, and taking it as such is what made the split
    // jump. media_kit's open() resets width and height to null and only
    // fills them in again once the new file has decoded, so a reopen
    // published "no picture to measure" for as long as that took. The
    // pane is sized from this, so it collapsed to the fixed fallback
    // and sprang back — twice over for a streamed item, which opens
    // once for the stream and again for the file it swaps to. Keeping
    // the last shape until a real one replaces it means a swap between
    // two copies of the same video does not move the pane at all.
    _subs.add(player.stream.width.listen((value) {
      if (value == null || value <= 0) return;
      final fresh = _pictureWidth == null;
      _pictureWidth = value;
      if (value == _videoWidth && !fresh) return;
      _videoWidth = value;
      notifyListeners();
    }));
    _subs.add(player.stream.height.listen((value) {
      if (value == null || value <= 0) return;
      final fresh = _pictureHeight == null;
      _pictureHeight = value;
      if (value == _videoHeight && !fresh) return;
      _videoHeight = value;
      notifyListeners();
    }));
    _subs.add(player.stream.duration.listen((value) {
      _duration = value;
      _publish();
    }));
    _subs.add(player.stream.buffer.listen((value) => _readTo = value));
    _subs.add(player.stream.completed.listen((done) {
      if (done) unawaited(_onCompleted());
    }));
    _subs.add(player.stream.error.listen((message) {
      DebugLogger.log(_tag, 'player error: $message');
      if (_source != _Source.stream) return;
      // A stream that will not play is worse than none: the row would go
      // on offering it, and every tap would fail the same way. Dropping
      // it puts the item back to plain "waiting for its download", which
      // is the truth.
      final item = _current;
      if (item != null) {
        item.preview = null;
        DebugLogger.log(_tag, 'dropped the stream for ${item.title}');
      }
      // Not [_Source.file]: nothing was opened from disk. This is the
      // state that lets [adoptDownloadedFile] rescue the item when its
      // download lands.
      _source = _Source.none;
      _cancelStreamWatchdog();
    }));
  }

  /// How often state may be pushed to the media session. The in-app UI
  /// is notified every time regardless; only the notification is paced.
  static const _publishWindow = Duration(milliseconds: 250);

  DateTime _lastPublish = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _publishTimer;

  /// Tells listeners immediately, and the media session at most four
  /// times a second.
  ///
  /// The throttle *defers* the extra events rather than dropping them,
  /// which matters more than it looks: opening an item makes
  /// `buffering`, `duration` and `playing` all fire within a few
  /// milliseconds. Dropping everything after the first discarded
  /// `playing` — exactly the one the notification needs — so the
  /// session kept a stale paused state. Its play button then called
  /// play() on an already-playing player, which changes nothing and
  /// emits nothing, leaving the notification and headset keys dead with
  /// no way to recover.
  void _publish() {
    notifyListeners();
    if (_stateChanges.isClosed) return;

    final now = DateTime.now();
    final since = now.difference(_lastPublish);
    if (since < _publishWindow) {
      // Already one queued: it will carry whatever the latest state is
      // when it fires, so a second timer would add nothing.
      _publishTimer ??= Timer(_publishWindow - since, () {
        _publishTimer = null;
        if (_stateChanges.isClosed) return;
        _lastPublish = DateTime.now();
        _stateChanges.add(null);
      });
      return;
    }

    _publishTimer?.cancel();
    _publishTimer = null;
    _lastPublish = now;
    _stateChanges.add(null);
  }

  /// Told which item is loaded, or null when none is, so the app can
  /// remember what to come back to. Set by the owner.
  void Function(String? id)? onCurrentChanged;

  /// How long an item may hold up its own start waiting to learn what
  /// gain it should play at.
  ///
  /// One round trip to YouTube is around half a second, so a second is
  /// enough for the answer to arrive and short enough that a slow one
  /// does not read as the app failing to start. Past it the item plays
  /// unnormalized, which is what it did before any of this existed.
  static const _loudnessGrace = Duration(seconds: 1);

  /// Set by the first open, and shared by every one after it.
  Future<void>? _audioOutput;

  /// Moves mpv's sound on Android off OpenSL ES and onto an AudioTrack.
  ///
  /// media_kit picks OpenSL ES, and an OpenSL ES player that does not
  /// name a performance mode gets `LATENCY`, which Android defines as
  /// "no HW or software pre/post processing". The track is routed to the
  /// FAST|RAW output, the one built for games and instruments, and that
  /// path skips the phone's own speaker processing — the tuning every
  /// other media app plays through. On a Pixel 9, at the same media
  /// volume (-29 dB for both), YouTube went to the deep-buffer output and
  /// this app went to raw, and it sounded far quieter -- a gap no gain
  /// applied here could close, since that gain was already being applied.
  ///
  /// mpv's AudioTrack output asks for an ordinary media track, so it
  /// lands where YouTube's does. OpenSL ES stays in the list behind it,
  /// for a device where the AudioTrack cannot be made at all. Anything
  /// other than OpenSL ES is left alone: media_kit chooses `null` on old
  /// emulators whose OpenSL ES is broken, and that is not ours to undo.
  ///
  /// Before the first open, because mpv only builds its output when
  /// there is sound to play; once, because it then stays put.
  Future<void> _chooseAudioOutput() => _audioOutput ??= () async {
        if (!Platform.isAndroid) return;
        final native = player.platform;
        if (native is! NativePlayer) return;
        try {
          final chosen = await native.getProperty('ao');
          if (chosen != 'opensles') {
            DebugLogger.log(_tag, 'leaving the audio output at "$chosen"');
            return;
          }
          await native.setProperty('ao', 'audiotrack,opensles');
          DebugLogger.log(_tag, 'audio output: audiotrack, not opensles');
        } catch (e) {
          // OpenSL ES still plays, only quieter.
          DebugLogger.log(_tag, 'could not change the audio output: $e');
        }
      }();

  /// Loads [item] and starts playing from its remembered position.
  ///
  /// [autoPlay] false loads and seeks without starting. That is how a
  /// restored session comes back: the item is ready where it was left,
  /// but reopening the app does not start making noise by itself.
  ///
  /// [finished] is for that restore too: an item that had played out
  /// when the app was last closed comes back loaded but [ended].
  Future<void> playItem(
    QueueItem item, {
    bool resume = true,
    bool autoPlay = true,
    bool finished = false,
  }) async {
    // The file wins whenever there is one: it is the better copy, it
    // cannot expire, and it costs nothing to read.
    final path = item.filePath;
    final localPath =
        path != null && await File(path).exists() ? path : null;
    final preview = localPath == null ? item.preview : null;

    if (localPath == null && !(preview?.isFresh ?? false)) {
      DebugLogger.log(_tag, 'refusing to play ${item.title}: nothing to open');
      return;
    }
    _step++;
    _cancelStreamWatchdog();
    // A new item is a fresh start; whatever the last one was waiting
    // for, it is not waiting any more.
    _route.forget();
    _source = localPath == null ? _Source.stream : _Source.file;
    DebugLogger.log(
        _tag, 'opening ${item.title} from ${_source.name}');
    // With the item, not after the open: the session publishes as soon
    // as the item is current, and must not offer an ended one even once.
    _setFinish(finished ? _Finish.ended : _Finish.none);
    // What a download said about its picture belongs to that item.
    if (_current?.id != item.id) _forgetPicture();
    _current = item;
    // Whatever was waiting to start, this is what starts instead. Not a
    // restore loading the last item paused: that runs on a cold start,
    // just after the share that launched the app has begun its wait.
    if (autoPlay || _waiting?.id == item.id) {
      _waiting = null;
      _waitHeld = false;
    }
    // Set again by [startWaiting] when that is what opened it.
    _autoStarted = false;
    _videoVisible = item.mode == PlaybackMode.video;
    _position = Duration.zero;
    // A seek into the last item is not one this item will ever reach.
    _seekTarget = null;
    _duration = Duration.zero;
    _pictureWidth = null;
    _pictureHeight = null;
    onCurrentChanged?.call(item.id);
    notifyListeners();

    // Read before the open, not after: opening starts the position
    // stream at zero, and the listener writes what it reports straight
    // into the item — so by the time open() returns, the resume point
    // this line is after can already have been overwritten with zero.
    // An item that had played through starts again from the beginning.
    final start = item.resumeSeconds;

    final resumeAt = resume && start > 0 ? Duration(seconds: start) : null;

    _opening = true;
    _openingInto = autoPlay;
    // A fresh media is a fresh track selection, whatever the last one
    // was. Forgetting it here is what stops [_applyVideoTrack] skipping
    // the one call that has to happen: the open below is already a
    // restart, so there is no playback for it to interrupt.
    _videoTrackOn = null;
    // For the same reason, a picture stopped to save the battery comes
    // back with it, if the app is on screen to show it.
    if (_foreground) _pictureParked = false;
    try {
      // Before the open, not after: mpv resolves the gain as it loads a
      // file, so a value set afterwards would not reach the one just
      // opened. See [_applyLoudness].
      await _chooseAudioOutput();
      await _awaitLoudness(item);
      await _applyLoudness(item);
      // Opened *at* the resume point rather than seeked to it afterwards.
      // A seek issued straight after open() is dropped on the floor --
      // mpv has not finished loading the file and has nowhere to seek in
      // yet -- so playback began at zero while the scrubber, set by hand
      // below, claimed otherwise. Media.start is mpv's own --start, which
      // it applies as it loads and cannot race.
      await player.open(
        localPath != null
            ? Media(localPath, start: resumeAt)
            // The headers are not optional. A signed media URL is issued
            // to the client that asked for it, and mpv fetching one under
            // its own User-Agent is a reliable way to earn a 403.
            : Media(
                preview!.url,
                start: resumeAt,
                httpHeaders: preview.headers,
              ),
        play: false,
      );
      // Before the audio track, and that order is not cosmetic. A
      // media_kit player opens with `vid=no`, so a video-only stream has
      // no enabled track at all until this runs. Attaching the external
      // audio first left mpv with a picture it had been told to ignore
      // and a sound it had just been handed: it reported `playing`, knew
      // the duration, and sat at position zero for ever. Enabling the
      // video afterwards did not recover it.
      await _applyVideoTrack();
      // A streamed picture arrives with no sound of its own — YouTube
      // has no format carrying both — so the second URL is attached as
      // an extra track once the first is open. An iOS download is the
      // same pair on disk (see [QueueItem.audioPath]).
      final audioUrl = localPath != null ? item.audioPath : preview?.audioUrl;
      if (audioUrl != null) await _addAudioTrack(audioUrl);
      if (resumeAt != null) {
        // open() reports zero until it has decoded, and a restored item
        // never plays, so nothing else would correct the scrubber.
        _position = resumeAt;
      }
    } finally {
      // Only now is the player where the item says it is, so position
      // reports mean something again.
      _opening = false;
    }
    try {
      if (autoPlay) await play();
    } finally {
      // Cleared only once play() has told mpv, so not even the instant
      // between the two can read as a pause.
      _openingInto = null;
    }
    // Only a stream is put on notice. A file that will not open fails
    // loudly and immediately; a stream can hang indefinitely.
    if (_source == _Source.stream && autoPlay) _armStreamWatchdog(item);
    _publish();
  }

  /// Gives the stream [_streamGrace] to actually produce something, and
  /// writes it off if it does not.
  ///
  /// Writing it off is the point. The item stays loaded and [_source]
  /// becomes [_Source.none], which is what tells [adoptDownloadedFile]
  /// to take over the moment the download lands — so a stream that
  /// silently fails costs the user nothing beyond the wait they would
  /// have had without this feature at all.
  /// Tells mpv how far [item] sits from the level YouTube plays it at.
  ///
  /// Uses mpv's replaygain machinery rather than its `volume`: volume is
  /// the duck's, it is cubic and awkward to express a decibel figure in,
  /// and it would be wiped by the next duck. `replaygain-fallback` is
  /// exactly this — a gain in dB for a file carrying no gain tags of its
  /// own, which is every file here — and it is applied per file, on top
  /// of the volume rather than instead of it.
  ///
  /// Always sets both properties, including the zero. They persist on
  /// the player between files, so an item with no gain has to actively
  /// clear the last one rather than silently inherit it.
  Future<void> _applyLoudness(QueueItem item) async {
    final native = player.platform;
    if (native is! NativePlayer) return;
    // Always matched to YouTube: it normalizes for every one of its own
    // clients, so an app that did not would be the one playing loud.
    final gain = item.loudnessGainDb ?? 0;
    try {
      await native.setProperty('replaygain', 'track');
      await native.setProperty(
          'replaygain-fallback', gain.toStringAsFixed(2));
      if (gain != 0) {
        DebugLogger.log(_tag,
            'playing ${item.title} at ${gain > 0 ? '+' : ''}'
            '${gain.toStringAsFixed(1)}dB '
            '(youtube plays it at ${Loudness.targetLufs.toInt()} LUFS)');
      }
    } catch (e) {
      // Not fatal, and not worth refusing to play over: the item plays
      // at the level it was uploaded at, which is what every item did
      // before this existed.
      DebugLogger.log(_tag, 'could not set the loudness gain: $e');
    }
  }

  /// Waits, briefly, for [item] to learn what gain it should play at.
  ///
  /// The gain is resolved off a network round trip that the queue fires
  /// the moment an item becomes playable — and becoming playable is
  /// also what starts it. Both the preview and the finished download
  /// notify their listeners in the same synchronous breath as they ask
  /// for the gain, so without this the item is already open and playing
  /// when the answer lands, half a second too late for the file mpv has
  /// just loaded. A stream lost that race every single time: it plays
  /// flat while the downloaded copy of the same video, whose gain was
  /// resolved long before anyone pressed play, comes out as much as ten
  /// decibels louder.
  ///
  /// Bounded by [_loudnessGrace] and never fatal. The lookup is shared
  /// rather than restarted, so giving up on it here does not cancel it:
  /// the answer still reaches the item, in time for the download to be
  /// adopted at the right level even when it missed the stream.
  Future<void> _awaitLoudness(QueueItem item) async {
    if (item.loudnessGainDb != null) return;
    try {
      await _queue.ensureLoudness(item.id).timeout(_loudnessGrace);
    } catch (e) {
      DebugLogger.log(_tag,
          'starting ${item.title} without waiting for its loudness: $e');
    }
  }

  /// Attaches [url] to the open media as its sound.
  ///
  /// mpv's `audio-add` command rather than its `audio-files` property:
  /// the property is a list whose separator is a colon, and a signed
  /// media URL is full of them. A command argument needs no escaping.
  ///
  /// Failure is logged and swallowed. The picture is already playing by
  /// now, and taking it away again to report silence would be worse
  /// than the silence.
  Future<void> _addAudioTrack(String url) async {
    final native = player.platform;
    if (native is! NativePlayer) return;
    try {
      await player.traced(
          'audio-add', () => native.command(['audio-add', url, 'select']));
    } catch (e) {
      DebugLogger.log(_tag, 'could not attach the stream audio: $e');
    }
  }

  void _armStreamWatchdog(QueueItem item) {
    _cancelStreamWatchdog();
    _streamWatchdog = Timer(_streamGrace, () {
      _streamWatchdog = null;
      if (_source != _Source.stream || _current?.id != item.id) return;
      // Position moving is the only honest proof a stream is working.
      // `playing` goes true the moment mpv is asked, buffering and all.
      if (_position > Duration.zero) return;

      DebugLogger.log(_tag,
          'stream gave nothing in ${_streamGrace.inSeconds}s; waiting for the file');
      item.preview = null;
      _source = _Source.none;
      // Stop it hammering a URL that is not going to work. The item
      // stays loaded, so the download can still be adopted into it.
      unawaited(player.stop().catchError(
          (Object e) => DebugLogger.log(_tag, 'could not stop the stream: $e')));
      _publish();
    });
  }

  void _cancelStreamWatchdog() {
    _streamWatchdog?.cancel();
    _streamWatchdog = null;
  }

  /// Swaps a stream this player is part-way through for the file that
  /// has just finished downloading.
  ///
  /// Called by the queue the moment an item turns ready. Three things
  /// make it worth the half-second gap it costs: the file is the full
  /// quality the stream never was, the signed URL behind the stream
  /// expires, and going on streaming would keep paying for bytes
  /// already on disk.
  ///
  /// Playing carries across, and so does the position — which is the
  /// whole point. A paused preview stays paused.
  ///
  /// [replacing] moves from a file too: the one a switch of resolution
  /// has just put in place of the file open now.
  Future<void> adoptDownloadedFile(
    QueueItem item, {
    bool replacing = false,
  }) async {
    // Deliberately not "only while streaming": a stream that opened and
    // came to nothing leaves the item loaded and silent, and that is
    // exactly the case that most needs the file.
    if (_current?.id != item.id) return;
    if (_source == _Source.file && !replacing) return;
    final path = item.filePath;
    if (path == null || !await File(path).exists()) return;

    await _swapTo(
      item,
      uri: path,
      source: _Source.file,
      audio: item.audioPath,
    );
  }

  /// Moves the item already loaded onto another copy of itself: the
  /// file, the picture of the download in progress, or back to the
  /// stream. Reports whether it got there.
  ///
  /// [uri] opens at [at], by default where playback is, and [audio] is
  /// attached as its sound when the picture carries none of its own.
  /// Whether it plays carries across, unless [play] says otherwise.
  Future<bool> _swapTo(
    QueueItem item, {
    required String uri,
    required _Source source,
    Map<String, String>? headers,
    String? audio,
    Duration? at,
    bool? play,
  }) async {
    _cancelStreamWatchdog();
    // Wherever a seek in flight was heading, by default: the media it
    // was sent to is going away.
    final from = at ?? _position;
    _seekTarget = null;
    // A stream that never played still wants the file started: the user
    // asked for this item and has been staring at nothing since.
    final wasPlaying = play ?? (_playing || _source == _Source.none);
    DebugLogger.log(
        _tag, 'swapping to the ${source.name} at ${from.inSeconds}s');

    _opening = true;
    _openingInto = wasPlaying;
    // As in [playItem]: the media about to be opened carries its own
    // tracks, so what the last one was told means nothing to it.
    _videoTrackOn = null;
    if (_foreground) _pictureParked = false;
    _pictureWidth = null;
    _pictureHeight = null;
    _swapFrom = from;
    _swapClock = Stopwatch()..start();
    final clock = _swapClock!;
    var stopped = 0;
    var opened = 0;
    var tracked = 0;
    var letGo = false;
    try {
      // Let go of the stream before opening the file, rather than
      // leaving open() to do it as its first act. Functionally the
      // same — open() stops whatever is loaded either way — but it
      // separates tearing down two live HTTP connections from loading
      // a file off disk, and those are slow for entirely different
      // reasons.
      await player.stop();
      letGo = true;
      stopped = clock.elapsedMilliseconds;
      // A different media, so it needs the gain set again before it
      // loads — and by now the item may have one it did not have when
      // the stream was opened.
      await _applyLoudness(item);
      await player.open(Media(uri, start: from, httpHeaders: headers),
          play: false);
      opened = clock.elapsedMilliseconds;
      // The item only learns it is audio-only when the download lands,
      // so the track state that was right for the stream can be wrong
      // for the file. Re-applied against the item as it is now.
      _videoVisible = item.mode == PlaybackMode.video;
      await _applyVideoTrack();
      if (audio != null) await _addAudioTrack(audio);
      tracked = clock.elapsedMilliseconds;
      _position = from;
      _source = source;
      // The track above was chosen before [_source] said what this is.
      // A file can let its picture go, and while the app is off screen
      // should — before the play below, so it costs nothing.
      if (_pictureParked) await _applyVideoTrack();
    } catch (e) {
      DebugLogger.log(_tag, 'could not swap to the ${source.name}: $e');
      _swapClock = null;
      _openingInto = null;
      // Past the stop, nothing is playing any more. Saying so is what
      // lets the file still be adopted when it lands.
      if (letGo) _source = _Source.none;
      return false;
    } finally {
      _opening = false;
    }

    try {
      if (wasPlaying) await this.play();
    } finally {
      // As in [playItem]: a swap must never read as a pause.
      _openingInto = null;
    }
    _jumpedAt = DateTime.now();
    // The picture is black from the open() above until mpv has decoded
    // a frame of the new media, so every millisecond here is one the
    // user spends looking at nothing. Logged in its parts because they
    // are fixed by different things.
    DebugLogger.log(
        _tag,
        'swapped in ${clock.elapsedMilliseconds}ms '
        '(stop ${stopped}ms, open ${opened - stopped}ms, '
        'track ${tracked - opened}ms, '
        'play ${clock.elapsedMilliseconds - tracked}ms)');
    _publish();
    return true;
  }

  /// The latest word on the picture the current item's download is
  /// writing, or null when there has been none since it was opened.
  GrowingPicture? _picture;

  /// The first word on [_picture] that the download's speed is measured
  /// from. Restarted whenever the measurement stops meaning anything.
  ({DateTime at, double fraction})? _pictureSince;

  void _forgetPicture() {
    _picture = null;
    _pictureSince = null;
  }

  /// How far into the item the picture on disk reaches.
  Duration get _pictureReach {
    final picture = _picture;
    if (picture == null) return Duration.zero;
    return picture.complete ? _duration : _duration * picture.fraction;
  }

  /// How long the download has to be watched before its speed is
  /// believed.
  static const _pictureSampling = Duration(seconds: 3);

  /// How far ahead of playback the picture on disk must reach for
  /// playback to move onto it.
  static const _pictureLead = Duration(seconds: 30);

  /// How much faster than playback the picture must be arriving. Any
  /// slower and playback catches up with the download and waits on it,
  /// which is worse than the stream it left.
  static const _pictureOutrun = 1.5;

  /// The least time the merged file must still be away for moving onto
  /// the picture to be worth it. Moving costs a moment of black, and
  /// the file landing costs another; for the last few seconds of a
  /// download the stream may as well stay.
  static const _pictureWorth = Duration(seconds: 20);

  /// How long the picture gets to show anything before it is given up
  /// for the stream again.
  static const _pictureGrace = Duration(seconds: 6);

  /// How far into the item mpv has read the file it has open: its
  /// `demuxer-cache-time`, which counts that file alone and not the
  /// sound attached to it. On the picture of a download it stops at the
  /// end of what was on disk when mpv opened it.
  Duration _readTo = Duration.zero;

  /// When playback last jumped — a swap or a seek — before which
  /// [_readTo] may still describe where it was.
  DateTime _jumpedAt = DateTime(0);

  /// How long after a jump [_readTo] is not believed.
  static const _readToSettle = Duration(seconds: 3);

  /// How close playback may come to the end of the picture mpv has
  /// before it is opened again further along.
  static const _pictureEdge = Duration(seconds: 3);

  /// Opens the picture of the download again, further along, as playback
  /// comes to the end of what mpv has of it — or goes back to the stream
  /// when the download has not got far enough ahead.
  ///
  /// mpv cannot follow a growing MP4 by itself. FFmpeg indexes the
  /// fragments that exist as it opens the file and takes the last of
  /// them for the end. Told to skip the index it does follow the file,
  /// but can no longer seek in it: opening 3 minutes in took 2 seconds
  /// of reading from the start, and 40 minutes into a long video would
  /// take far longer. Opened afresh it takes 60 milliseconds anywhere. So
  /// the picture is opened again, each time with the download further
  /// ahead: at three times playback speed, 30 seconds of picture
  /// becomes 90, then 270.
  ///
  /// Not left to run out, either. The sound is a file of its own and
  /// plays on past the end of the picture with the last frame frozen
  /// over it, to the end of the item: measured, a download stopped at
  /// 202s of 281s played 79 seconds of a still picture and then counted
  /// as finished.
  void _watchPictureEdge(Duration position) {
    if (_source != _Source.partial || _opening) return;
    final now = DateTime.now();
    if (now.difference(_jumpedAt) < _readToSettle ||
        now.difference(_seekSentAt) < _readToSettle) {
      return;
    }
    if (_readTo - position > _pictureEdge) return;
    // The end of the item, not of the picture.
    if (_duration - _readTo <= _endSlack) return;
    final item = _current;
    if (item == null) return;
    // Marked at once, so the reports that arrive while the next media
    // opens do not ask again.
    _jumpedAt = now;
    unawaited(_movePictureOn(item, position,
        why: 'the picture mpv has ends at ${_readTo.inSeconds}s'));
  }

  /// Opens the picture again at [at] if the download has enough of it
  /// past there, and otherwise goes back to the stream.
  Future<void> _movePictureOn(
    QueueItem item,
    Duration at, {
    required String why,
  }) async {
    final picture = _picture;
    final preview = item.preview;
    if (picture != null &&
        (picture.complete || _pictureReach - at >= _pictureLead) &&
        preview != null &&
        preview.isFresh &&
        File(picture.path).existsSync()) {
      DebugLogger.log(_tag,
          '$why; opening the picture again, on disk to ${_pictureReach.inSeconds}s');
      await _adoptGrowingPicture(item, picture, at: at);
      return;
    }
    await _backToStream(item, at, why: why);
  }

  /// Told by the queue how the picture of [item]'s download is coming
  /// along, on every progress report.
  ///
  /// The stream is a low-resolution stopgap — 360p, as YouTube serves
  /// it — while the download is the real picture, most of it on disk
  /// long before the merged file is ready: the sound still has to be
  /// fetched and the two put together. So while the user is watching a
  /// stream, playback moves onto the picture as it downloads, keeping
  /// the stream's sound, once the picture is far enough ahead to stay
  /// ahead. The merged file still replaces it when it lands, as it
  /// replaces a stream.
  void offerGrowingPicture(QueueItem item, GrowingPicture picture) {
    if (_current?.id != item.id) return;
    final now = DateTime.now();
    final last = _picture;
    if (_pictureSince == null ||
        last == null ||
        picture.fraction < last.fraction) {
      _pictureSince = (at: now, fraction: picture.fraction);
    }
    _picture = picture;
    if (!_pictureWorthOpening(item, picture, now)) return;
    unawaited(_adoptGrowingPicture(item, picture));
  }

  bool _pictureWorthOpening(
    QueueItem item,
    GrowingPicture picture,
    DateTime now,
  ) {
    // A file mpv holds open cannot be renamed on Windows, and yt-dlp
    // renames the picture when it finishes: the download would fail.
    if (Platform.isWindows) return false;
    if (_source != _Source.stream || _opening || !_playing) return false;
    // Only for someone watching. Moving costs the sound a moment too,
    // and a picture nobody can see is not worth it.
    if (!_foreground || !videoVisible) return false;
    if (picture.complete || _duration <= Duration.zero) return false;
    final preview = item.preview;
    if (preview == null || !preview.isFresh) return false;

    final since = _pictureSince;
    if (since == null) return false;
    final waited = now.difference(since.at);
    if (waited < _pictureSampling) return false;
    // Of the picture's bytes, per second.
    final rate = (picture.fraction - since.fraction) /
        (waited.inMilliseconds / 1000);
    if (rate <= 0) return false;
    // Seconds of picture arriving per second of playback.
    final speed = rate * _duration.inMilliseconds / 1000;
    final lead = _pictureReach - _position;
    final left = Duration(
        milliseconds: ((1 - picture.fraction) / rate * 1000).round());
    if (speed < _pictureOutrun || lead < _pictureLead || left < _pictureWorth) {
      return false;
    }
    if (!File(picture.path).existsSync()) return false;
    DebugLogger.log(
        _tag,
        'picture on disk to ${_pictureReach.inSeconds}s of '
        '${_duration.inSeconds}s, arriving at ${speed.toStringAsFixed(1)}x, '
        'done in about ${left.inSeconds}s');
    return true;
  }

  /// Moves playback onto [picture] at [at], from the stream or from an
  /// earlier opening of the same picture, keeping the stream's sound:
  /// the URL that carries it, which is the stream itself when that is
  /// one file with both.
  Future<void> _adoptGrowingPicture(
    QueueItem item,
    GrowingPicture picture, {
    Duration? at,
  }) async {
    final preview = item.preview!;
    final moved = await _swapTo(
      item,
      // A finished picture is a file like any other, with an end to it.
      uri: picture.complete ? picture.path : '$_growing${picture.path}',
      source: _Source.partial,
      at: at,
      // Not for the file: they are what media_kit sets for whatever it
      // fetches next, which is the sound attached below.
      headers: preview.headers,
      audio: preview.audioUrl ?? preview.url,
    );
    if (!moved) {
      // Unless it failed before the stream was let go, which leaves the
      // stream playing on.
      if (_source != _Source.stream) {
        await _backToStream(item, _position,
            why: 'the picture would not open');
      }
      return;
    }
    // Nothing from it in time means it is not going to play. Reusing the
    // stream's timer means the first position report stands it down.
    _streamWatchdog = Timer(_pictureGrace, () {
      _streamWatchdog = null;
      if (_source != _Source.partial || _current?.id != item.id) return;
      unawaited(_backToStream(item, _position,
          why: 'the picture showed nothing in ${_pictureGrace.inSeconds}s'));
    });
  }

  /// Leaves the picture of the download for the stream again, at [at]:
  /// a seek past the end of the picture on disk, or the end reached.
  ///
  /// With no stream to go to, the item waits for its file, as one whose
  /// stream came to nothing does.
  Future<void> _backToStream(
    QueueItem item,
    Duration at, {
    required String why,
    bool? play,
  }) async {
    // The speed that brought playback onto the picture is not to be
    // trusted with bringing it back.
    _pictureSince = null;
    final preview = item.preview;
    if (preview == null || !preview.isFresh) {
      DebugLogger.log(_tag, '$why; waiting for the file');
      _source = _Source.none;
      _publish();
      return;
    }
    DebugLogger.log(_tag, '$why; back to the stream at ${at.inSeconds}s');
    final resume = play ?? (_playing || _source == _Source.none);
    final moved = await _swapTo(
      item,
      uri: preview.url,
      source: _Source.stream,
      headers: preview.headers,
      audio: preview.audioUrl,
      at: at,
      play: resume,
    );
    if (moved && resume) _armStreamWatchdog(item);
  }

  /// Turns the video stream on or off for the item already loaded.
  ///
  /// Decoding video nobody is looking at costs real battery on a phone,
  /// so listening-only genuinely stops the video decoder rather than just
  /// hiding the widget.
  Future<void> setVideoVisible(bool visible) async {
    if (_videoVisible == visible) return;
    _videoVisible = visible;
    // Asking for the video is asking for the picture, parked or not.
    if (visible) _pictureParked = false;
    await _applyVideoTrack();
    _applyWakelock();
    _publish();
  }

  /// Tells the player whether the app is on screen.
  ///
  /// Leaving does not touch the video track straight away. mpv treats
  /// selecting a video track as a restart of playback, so dropping it
  /// on every trip out cost over a second of silence on every trip back.
  /// It goes only once the app has been away for [_offScreenGrace].
  Future<void> setForeground(bool value) async {
    if (_foreground == value) return;
    var wasPlaying = _playing;
    _foreground = value;
    DebugLogger.log(_tag, value ? 'on screen' : 'off screen');
    _applyWakelock();
    _offScreenTimer?.cancel();
    _offScreenTimer = null;
    if (!value) {
      _offScreenTimer = Timer(_offScreenGrace, _parkPicture);
    } else if (_pictureParked) {
      // Paused, there is no sound for the picture to interrupt, so it
      // comes straight back. Playing, it waits to be asked for: see
      // [_offScreenGrace].
      if (_playing) {
        DebugLogger.log(_tag, 'back on screen, picture still stopped');
        notifyListeners();
      } else {
        unawaited(_unpark());
      }
    }
    // A safety net rather than the fix it used to be: nothing seen on a
    // Pixel 9 stops mpv when the activity does, now that the `Video`
    // widget has been told to leave playback alone. It stays because
    // background audio is the app's whole job and a spare play() costs
    // nothing — mpv is already unpaused, so the write changes nothing.
    // Only when it was actually playing: a deliberate pause before the
    // screen went off must stay paused.
    if (!value && await holdAutoPlay()) wasPlaying = false;
    if (!value && wasPlaying) {
      try {
        await play();
      } catch (e) {
        DebugLogger.log(_tag, 'could not keep playing in background: $e');
      }
    }
    _publish();
  }

  /// The app has left the screen for another app with a link about to
  /// start by itself, or just started by itself and not touched: the
  /// user shared it and went back to YouTube, say. Starting over the app
  /// they are now in is not what they asked for, so the link waits, or
  /// pauses, for them to press play.
  ///
  /// Only for another app. The screen going off with a link on its way
  /// is someone settling down to listen, and the link still starts.
  ///
  /// True when this paused what was playing.
  Future<bool> holdAutoPlay() async {
    bool holdable() =>
        _waiting != null ? !_waitHeld : _autoStarted && _playing;
    if (!holdable()) return false;
    final on = await screenOn?.call();
    // Back on screen while asking, or the screen went off: nothing to hold.
    if (on != true || _foreground || !holdable()) return false;
    final waiting = _waiting;
    if (waiting != null) {
      _waitHeld = true;
      DebugLogger.log(_tag, 'another app in front, holding ${waiting.title}');
      _publish();
      return false;
    }
    DebugLogger.log(
        _tag, 'another app in front, pausing ${_current?.title}');
    await pause();
    return true;
  }

  void _parkPicture() {
    _offScreenTimer = null;
    if (_foreground || _pictureParked) return;
    _pictureParked = true;
    DebugLogger.log(_tag,
        'off screen for ${_offScreenGrace.inSeconds}s: stopping the picture');
    unawaited(_applyVideoTrack());
  }

  /// The user tapped for the picture while the sound plays on. Costs the
  /// second or two of silence [_offScreenGrace] describes, which is why
  /// nothing but a tap asks for it then.
  Future<void> showPicture() => _unpark();

  /// Decodes the picture again, if it was stopped.
  ///
  /// Free when nothing is playing, and free as part of a restart already
  /// under way — a seek, or an open — since those interrupt the sound
  /// anyway.
  Future<void> _unpark() async {
    if (!_pictureParked) return;
    _pictureParked = false;
    DebugLogger.log(_tag, 'decoding the picture again');
    _applyWakelock();
    notifyListeners();
    await _applyVideoTrack();
  }

  /// Whatever video-track change is still in flight.
  ///
  /// The lifecycle callbacks fire and forget, so a quick hide/show sends
  /// two of these off at once. Without a chain the two awaits can land
  /// in either order, and `no` arriving last leaves the player decoding
  /// no video while the flag — and the surface on screen — say it should
  /// be. That is silent: audio carries on, the picture never returns,
  /// and toggling video off and on cannot mend it because
  /// [setVideoVisible] sees the mode it already has and returns.
  Future<void>? _trackWork;

  /// Whether the player was last told to decode the picture, or null
  /// when nothing has been opened since it was last asked.
  ///
  /// The guard this gives is not tidiness. Selecting a video track is
  /// not a cheap property write to mpv: it re-opens the decoder, seeks
  /// the demuxer back to where playback is, and then holds the *audio*
  /// back until the picture has caught up. On a phone that is upwards
  /// of a second with no sound coming out — which is why the one caller
  /// that used to fire on every hide and show was so audible. Sending a
  /// track the player already has is free; sending it again is not.
  bool? _videoTrackOn;

  /// Brings the decoded video track into line with what the user asked
  /// for. Safe to call when nothing has changed.
  Future<void> _applyVideoTrack() {
    // The wanted state is read when the work runs, not when it is
    // queued, so whichever call is last to be scheduled decides — and
    // the earlier ones cannot overwrite it on their way out.
    final work = (_trackWork ?? Future<void>.value()).then((_) async {
      final want = videoVisible && !pictureParked;
      if (_videoTrackOn == want) return;
      try {
        await player.setVideoTrack(
          want ? VideoTrack.auto() : VideoTrack.no(),
        );
        _videoTrackOn = want;
      } catch (e) {
        DebugLogger.log(_tag, 'could not switch video track: $e');
      }
    });
    _trackWork = work;
    return work;
  }

  Future<void> togglePlayPause() async {
    if (_current == null) return;
    // The button in the app, and only that one: this is the user taking
    // charge, so a pause waiting for its headphones to come back stops
    // waiting. Playback is now wherever they have just put it.
    //
    // The media session's own play and pause deliberately do not do
    // this. A notification, a lock screen or a headset button is not
    // the app's play button, and a Bluetooth headset dropping off is
    // exactly the moment stray media keys turn up.
    _route.forget();
    // Routed through this class's own play/pause rather than the
    // player's toggle, so starting always claims the audio focus first.
    if (_playing) {
      await pause();
    } else {
      await play();
    }
  }

  /// Starts playing, taking the audio focus first so whatever else is
  /// making noise — YouTube, a podcast — stops rather than plays over
  /// the top of this.
  /// [fromSession] says the command came from outside the app, and
  /// [fromKey] that it came as a media key rather than from the
  /// notification or the lock screen. While a device the user has blocked
  /// is connected a key is refused: a car stereo pressing play is the
  /// device asking, not the person.
  Future<void> play({bool fromSession = false, bool fromKey = false}) async {
    // The speaker's offer may have run out while the CPU slept, with
    // nothing awake to notice. This play is the first to ask.
    if (fromSession) _checkSpeakerOffer();
    if (fromSession && ended) {
      DebugLogger.log(_tag, 'refused a play from outside: '
          '${_current?.title} has finished');
      return;
    }
    if (fromKey) {
      // Waited for: when the car's own key started the app, this is the
      // first thing to run, ahead of the list of what is connected.
      await _route.watch();
      if (!_route.allowsPlayFromKey()) {
        DebugLogger.log(_tag, 'refused a play from a blocked device');
        return;
      }
    }
    if (_waiting != null) {
      if (fromSession) {
        // Held, the session shows the link paused, and its play button
        // is the tap it was waiting for: it starts once it can.
        if (_waitHeld) {
          _waitHeld = false;
          DebugLogger.log(_tag, 'play pressed, starting ${_waiting!.title}'
              ' once it can');
          _publish();
        }
        // Otherwise the session already shows the waiting link as
        // starting, so a play from outside (a car connecting, a headset)
        // asks for that.
        return;
      }
      // In the app, playing what is loaded is choosing it over the wait.
      _waiting = null;
    }
    if (blockedDeviceHere) _startedWithDevice = true;
    _setFinish(_Finish.none);
    _pausedByInterruption = false;
    await _focus.take();
    // A no-op once the watch from the constructor has taken. It is
    // here for the case where that one failed, so a route watcher is
    // never missing for the whole life of the app because of one bad
    // moment at startup.
    await _route.watch();
    await player.play();
  }

  /// [fromSession] says the command came from outside the app: the
  /// notification, the lock screen, or a headset's own media key.
  /// Earbuds send one of those as they disconnect, which is why the
  /// unplug watcher is told about it — see [AudioRoute.noteSessionPause].
  Future<void> pause({bool fromSession = false}) async {
    // A pause of the user's own keeps the focus: they are expected back,
    // and the notification's play button should not have to fight for it
    // again. It is released when playback stops for good.
    _step++;
    _pausedByInterruption = false;
    // Paused once, whatever plays next is the user's own.
    _autoStarted = false;
    if (fromSession) _route.noteSessionPause();
    // Pause on a session showing a link about to start: not that, then.
    if (_waiting != null) {
      stopWaiting();
      return;
    }
    await player.pause();
  }

  Future<void> _pauseForInterruption() async {
    _step++;
    if (!_playing) return;
    _pausedByInterruption = true;
    await player.pause();
  }

  Future<void> _resumeAfterInterruption() async {
    if (!_pausedByInterruption) return;
    _pausedByInterruption = false;
    // A blocked device that came during the call did not see this start.
    if (withdrawnFromDevice) return;
    await player.play();
  }

  /// The headphones went away. Reports whether there was anything to
  /// pause, which is what decides whether plugging them back in owes a
  /// resume.
  ///
  /// Deliberately not [_pausedByInterruption]: that flag belongs to the
  /// audio focus, and nothing about an unplug moves the focus anywhere.
  /// Holding on to it is also what makes the resume instant.
  Future<bool> _pauseForUnplug() async {
    _step++;
    if (!_playing) return false;
    await player.pause();
    return true;
  }

  /// A blocked device started playback before Android admitted it had
  /// connected. Put it back, without arming anything: this device is
  /// owed nothing.
  Future<void> _pauseForBlockedDevice() async {
    // The device's doing, not the user's, whatever was noted when it came.
    _startedWithDevice = false;
    if (!_playing) return;
    await player.pause();
  }

  Future<void> _resumeAfterUnplug() async {
    if (_current == null || _playing || blockedDeviceHere) return;
    // Through [play] rather than the player directly, so the focus is
    // asked for again: it may well have gone to another app during the
    // silence.
    await play();
  }

  Future<void> seek(Duration to) async {
    final clamped = to < Duration.zero
        ? Duration.zero
        : (_duration > Duration.zero && to > _duration ? _duration : to);
    // Past what mpv has of the picture of a download, it has nothing to
    // seek to: the picture is opened again there, or the stream takes
    // over if the download has not got that far.
    final item = _current;
    if (item != null && _source == _Source.partial && clamped > _readTo) {
      _position = clamped;
      _jumpedAt = DateTime.now();
      notifyListeners();
      await _movePictureOn(item, clamped,
          why: 'seek to ${clamped.inSeconds}s, past what mpv has of the '
              'picture (${_readTo.inSeconds}s)');
      return;
    }
    // Taken as done before the player has caught up, so a skip straight
    // after this one adds to it rather than repeating it, and the
    // scrubber moves on the tap rather than when mpv gets there.
    _position = clamped;
    _seekTarget = clamped;
    _seekSentAt = DateTime.now();
    notifyListeners();
    // A seek interrupts the sound anyway, so a stopped picture rides
    // along with it, if the app is on screen to show it.
    if (_foreground) await _unpark();
    await player.seek(clamped);
    // The one place position moves in a way the session cannot predict,
    // so tell it rather than leave the notification counting on from
    // where the track used to be.
    _publish();
  }

  /// Whether [reported] is the player still on its way to a seek, and
  /// so not where playback is any more.
  bool _behindSeek(Duration reported) {
    final target = _seekTarget;
    if (target == null) return false;
    if ((reported - target).abs() <= _seekArrived ||
        DateTime.now().difference(_seekSentAt) > _seekPatience) {
      _seekTarget = null;
      return false;
    }
    return true;
  }

  Future<void> skip(Duration by) => seek(_position + by);

  Future<void> setRate(double rate) async {
    _rate = rate;
    await player.setRate(rate);
    _publish();
  }

  /// Stops playback and releases the screen lock, keeping the item
  /// loaded — and keeping its place.
  ///
  /// Deliberately does not rewind. A seek to zero is reported like any
  /// other position, so the listener wrote that zero back as the item's
  /// resume point: the sleep timer firing at 2am lost where the user
  /// fell asleep, and so did anything else that stops playback,
  /// including audio_service tearing its own service down when the app
  /// is replaced. Stopping is not the same as starting again.
  Future<void> stop() async {
    _step++;
    _pausedByInterruption = false;
    _waiting = null;
    _waitHeld = false;
    _autoStarted = false;
    _route.forget();
    await player.pause();
    await _focus.release();
    _releaseWakelock();
    _publish();
  }

  /// Stops playback and lets go of the file behind it.
  ///
  /// [stop] only pauses, which leaves mpv holding the media open. On a
  /// POSIX filesystem an unlinked file survives as long as someone holds
  /// a handle to it, so deleting the downloads while an item was loaded
  /// reported space it had not actually released -- and left the player
  /// playing an item that was no longer in the queue or on disk.
  ///
  /// Anything that removes the file under the player wants this, not
  /// [stop].
  Future<void> unload() async {
    await stop();
    await player.stop();
    _current = null;
    _setFinish(_Finish.none);
    _source = _Source.none;
    _forgetPicture();
    _cancelStreamWatchdog();
    _videoVisible = true;
    _videoTrackOn = null;
    // Nothing is loaded, so there is no shape to hold on to. Letting go
    // here is what keeps the sticky width and height above from
    // outliving the player they describe.
    _videoWidth = null;
    _videoHeight = null;
    _pictureWidth = null;
    _pictureHeight = null;
    _position = Duration.zero;
    _seekTarget = null;
    _duration = Duration.zero;
    onCurrentChanged?.call(null);
    _publish();
  }

  /// The rows of the queue the item playing is in, which is the queue
  /// next, previous and the end of an item all move through: not the one
  /// on screen, which the user may be looking through while something
  /// else plays. A queue that runs out stops, rather than carrying on
  /// into another.
  List<QueueItem> get _rows {
    final queueId = _queue.queueIdOf(_current?.id);
    return queueId == null ? const [] : _queue.itemsOf(queueId);
  }

  /// The queue the item playing is in, or null when nothing is loaded.
  String? get currentQueueId => _queue.queueIdOf(_current?.id);

  /// Goes to the row below, or to the first row from the last one.
  Future<void> skipToNext() async {
    final step = ++_step;
    final next = await _firstPlayable(
      QueueOrder.rowsAfter(_rows, _current?.id, wrap: true),
    );
    if (next == null || step != _step || _queue.byId(next.id) == null) return;
    // Round to the item already playing, as a queue of one does. Resuming
    // it would reopen it exactly where it is, which looks like the press
    // did nothing.
    await playItem(next, resume: next.id != _current?.id);
  }

  Future<void> skipToPrevious() async {
    // Matching every other player: part-way into a track, "previous"
    // restarts it rather than leaving.
    if (_position > const Duration(seconds: 3)) {
      await seek(Duration.zero);
      return;
    }
    final step = ++_step;
    final previous = await _firstPlayable(
      QueueOrder.rowsBefore(_rows, _current?.id),
    );
    if (previous != null &&
        step == _step &&
        _queue.byId(previous.id) != null) {
      await playItem(previous);
    }
  }

  bool get hasNext =>
      QueueOrder.rowsAfter(_rows, _current?.id, wrap: true).isNotEmpty;
  bool get hasPrevious =>
      QueueOrder.rowsBefore(_rows, _current?.id).isNotEmpty ||
      _position > const Duration(seconds: 3);

  /// How long moving to another row may wait for a stream, across every
  /// row it tries.
  ///
  /// Generous on purpose, because giving up plays the wrong row. A stream
  /// takes about 11 seconds to resolve on a phone alone, but 38 was seen
  /// with a download and a second probe running beside it, and 25 here
  /// jumped the very row this exists to reach. The limit is only for one
  /// that keeps failing, which would otherwise hold playback through a
  /// download's whole set of retries; a row that has given up is marked
  /// failed and is not waited for at all.
  static const _stepWait = Duration(seconds: 60);

  /// Moves on whenever something else decides what plays. Waiting for a
  /// stream takes long enough for a tap, a second press or the headphones
  /// going away to land in the middle of it, and whichever came last wins:
  /// a step that was overtaken must not start anything when it returns.
  int _step = 0;

  /// The first of [rows] to play, in order. See [QueueOrder.firstStartable].
  Future<QueueItem?> _firstPlayable(List<QueueItem> rows) {
    final waited = Stopwatch()..start();
    return QueueOrder.firstStartable(rows, (row) async {
      final left = _stepWait - waited.elapsed;
      if (left > Duration.zero) {
        await _queue.ensurePreview(row.id).timeout(left, onTimeout: () {});
      }
      if (!row.canStartNow) {
        DebugLogger.log(_tag, 'passing over ${row.title}: no file, no stream');
      }
    });
  }

  /// How far from the end playback may stop and still have finished.
  static const _endSlack = Duration(seconds: 5);

  Future<void> _onCompleted() async {
    final item = _current;
    // The end of the picture on disk, not of the item: the download fell
    // behind, or stopped. Played on from the stream rather than taken
    // for the end, which would have moved on to the next item.
    if (item != null &&
        _source == _Source.partial &&
        !(_picture?.complete ?? false) &&
        _duration - _position > _endSlack) {
      await _backToStream(item, _position,
          why: 'the picture on disk ran out at ${_position.inSeconds}s',
          play: true);
      return;
    }
    if (item != null) {
      _queue.rememberPosition(item.id, 0);
      _queue.markPlayed(item.id);
    }

    final sleepHere = stopAtItemEnd?.call() ?? false;
    final step = ++_step;
    var next = (autoPlayNext && !sleepHere)
        ? await _firstPlayable(QueueOrder.rowsAfter(_rows, item?.id))
        : null;
    if (step != _step) return;
    // Removed while its stream was being waited for: the row is gone,
    // and playing it would play something no queue holds.
    if (next != null && _queue.byId(next.id) == null) next = null;
    final outcome = sleepHere
        ? 'stopping for the sleep timer'
        : next == null
            ? 'stopping, nothing next'
            : 'next: ${next.title}';
    onItemEnded?.call('ended: ${item?.title} -> $outcome');
    if (next == null) {
      // Nothing more will play: let the screen sleep, give the focus
      // back to whatever was playing before, and let a spent sleep timer
      // clear itself rather than catching the next thing the user
      // starts by hand.
      _releaseWakelock();
      unawaited(_focus.release());
      _setFinish(_Finish.offered);
      unawaited(_offerFinished());
      onPlaybackEnded?.call();
      _publish();
      return;
    }
    await playItem(next);
  }

  /// Time left in the item now playing, or null when nothing is loaded
  /// or the duration is not yet known.
  Duration? get currentRemaining {
    if (_current == null || _duration <= Duration.zero) return null;
    final left = _duration - _position;
    return left.isNegative ? Duration.zero : left;
  }

  /// Time left in the whole queue from this point: the rest of the
  /// current item plus every item after it.
  ///
  /// [QueueRemaining.partial] means at least one of those has no known
  /// duration — yt-dlp only reports it once an item has downloaded — so
  /// the real total is larger than the figure given.
  QueueRemaining get queueRemaining {
    var total = currentRemaining ?? Duration.zero;
    var partial = _current != null && currentRemaining == null;

    final item = _current;
    final items = _rows;
    final index =
        item == null ? -1 : items.indexWhere((i) => i.id == item.id);
    if (index >= 0) {
      for (final later in items.skip(index + 1)) {
        final seconds = later.durationSeconds;
        if (seconds == null) {
          // Queued and still-downloading items land here: they will play
          // but their length is not known yet.
          partial = true;
          continue;
        }
        total += Duration(seconds: seconds);
      }
    }
    return QueueRemaining(total: total, partial: partial);
  }

  /// Holds the screen awake only while a video is actually on screen and
  /// playing. Audio-only playback deliberately lets the screen sleep —
  /// that is the whole point of listening with the phone in a pocket.
  void _applyWakelock() => _holdWakelock(
        keepScreenOnForVideo &&
            _playing &&
            videoVisible &&
            !pictureParked &&
            _foreground,
      );

  /// Releases the screen lock without consulting [_playing].
  ///
  /// Terminal paths must not infer "stopped" from the player's state:
  /// `completed` and `pause()` both land before the `playing` stream has
  /// necessarily emitted false, so reading it here would leave the lock
  /// held — and on the end-of-queue path, held forever, with the screen
  /// never sleeping again.
  void _releaseWakelock() => _holdWakelock(false);

  void _holdWakelock(bool hold) {
    unawaited(
      WakelockPlus.toggle(enable: hold).catchError((Object e) {
        DebugLogger.log(_tag, 'wakelock toggle failed: $e');
      }),
    );
  }

  /// Called when the item being played is removed from the queue.
  Future<void> forget(String id) async {
    if (_current?.id != id) return;
    // A step to the next row may be waiting on its stream, and that row
    // may be going too: whatever it finds is no longer wanted.
    ++_step;
    _current = null;
    _setFinish(_Finish.none);
    _source = _Source.none;
    _forgetPicture();
    _cancelStreamWatchdog();
    _videoTrackOn = null;
    onCurrentChanged?.call(null);
    await player.stop();
    await _focus.release();
    _releaseWakelock();
    _publish();
  }

  @override
  void dispose() {
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    _cancelStreamWatchdog();
    _offerCheck?.cancel();
    _offScreenTimer?.cancel();
    _publishTimer?.cancel();
    unawaited(_stateChanges.close());
    _route.dispose();
    unawaited(_focus.release());
    unawaited(WakelockPlus.disable().catchError((Object _) {}));
    unawaited(player.dispose());
    super.dispose();
  }
}

/// Where the loaded item stands on having finished. See
/// [PlayerService.ended].
enum _Finish {
  /// Not finished, or started again since.
  none,

  /// Played to its end with nothing after it, and still offered to the
  /// outside world for playing again.
  offered,

  /// Finished, and no longer offered.
  ended,
}

/// What the player has open for the current item.
enum _Source {
  /// Nothing, or a stream that came to nothing. Both mean the same thing
  /// to the code that cares: there is no media playing, and the file is
  /// welcome the moment it exists.
  none,

  /// The downloaded file.
  file,

  /// A network stream, because the file was not there yet.
  stream,

  /// The picture of the download still in progress, read as it grows,
  /// with the stream's sound. See [PlayerService.offerGrowingPicture].
  partial,
}

/// How much of the queue is left to play, and whether that figure is
/// complete.
@immutable
class QueueRemaining {
  final Duration total;

  /// True when an item's length was unknown, so [total] is a floor.
  final bool partial;

  const QueueRemaining({required this.total, required this.partial});
}
