import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../models/queue_item.dart';
import '../core/debug_logger.dart';
import '../queue/download_manager.dart';

/// Playback for the queue: one media_kit [Player] shared by every item,
/// on every platform.
///
/// Keeping a single player avoids the gap and the audio-focus churn that
/// tearing one down and building another between tracks would cause.
class PlayerService extends ChangeNotifier {
  static const _tag = 'Player';

  PlayerService(this._queue) {
    _wire();
  }

  final DownloadManager _queue;

  final Player player = Player();
  late final VideoController videoController = VideoController(player);

  final _subs = <StreamSubscription<dynamic>>[];

  QueueItem? _current;
  bool _playing = false;
  bool _buffering = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  double _rate = 1.0;

  /// Mirrors the current item's mode, but is also flipped on its own when
  /// the user hides video for a ready item without re-fetching it.
  bool _videoVisible = true;

  /// User preference: hold the screen awake while a video plays.
  bool keepScreenOnForVideo = true;

  /// User preference: roll on to the next ready item when one finishes.
  bool autoPlayNext = true;

  /// Asked as each item finishes: stop here instead of advancing?
  /// Wired to the sleep timer's end-of-file mode.
  bool Function()? stopAtItemEnd;

  /// Called once playback has actually ended, so a spent sleep timer can
  /// clear itself.
  void Function()? onPlaybackEnded;

  /// Emitted whenever the transport state changes, so the audio_service
  /// handler can mirror it into the media notification.
  final _stateChanges = StreamController<void>.broadcast();
  Stream<void> get stateChanges => _stateChanges.stream;

  QueueItem? get current => _current;
  bool get playing => _playing;
  bool get buffering => _buffering;
  Duration get position => _position;
  Duration get duration => _duration;
  double get rate => _rate;
  bool get hasMedia => _current != null;

  /// True when a video surface should be on screen: the file carries a
  /// video stream and the user has not chosen to listen only.
  bool get videoVisible =>
      _videoVisible && _current != null && !_current!.audioOnlyFile;

  void _wire() {
    _subs.add(player.stream.playing.listen((value) {
      _playing = value;
      _applyWakelock();
      _publish();
    }));
    _subs.add(player.stream.buffering.listen((value) {
      _buffering = value;
      _publish();
    }));
    _subs.add(player.stream.position.listen((value) {
      _position = value;
      final item = _current;
      if (item != null) _queue.rememberPosition(item.id, value.inSeconds);
      // Position ticks several times a second. Notifying listeners is
      // cheap enough, but pushing every tick into the media notification
      // is not, so those go out on the throttled path in _publish.
      notifyListeners();
    }));
    _subs.add(player.stream.duration.listen((value) {
      _duration = value;
      _publish();
    }));
    _subs.add(player.stream.completed.listen((done) {
      if (done) unawaited(_onCompleted());
    }));
    _subs.add(player.stream.error.listen((message) {
      DebugLogger.log(_tag, 'player error: $message');
    }));
  }

  DateTime _lastPublish = DateTime.fromMillisecondsSinceEpoch(0);

  void _publish() {
    notifyListeners();
    final now = DateTime.now();
    if (now.difference(_lastPublish) < const Duration(milliseconds: 250)) return;
    _lastPublish = now;
    if (!_stateChanges.isClosed) _stateChanges.add(null);
  }

  /// Loads [item] and starts playing from its remembered position.
  Future<void> playItem(QueueItem item, {bool resume = true}) async {
    final path = item.filePath;
    if (path == null || !await File(path).exists()) {
      DebugLogger.log(_tag, 'refusing to play ${item.title}: no file');
      return;
    }
    _current = item;
    _videoVisible = item.mode == PlaybackMode.video;
    _position = Duration.zero;
    _duration = Duration.zero;
    notifyListeners();

    await player.open(Media(path), play: false);
    await _applyVideoTrack();
    // A resume point within a couple of seconds of the end means the item
    // was finished, not interrupted; starting there would replay nothing.
    final start = item.positionSeconds;
    if (resume && start > 2) {
      await player.seek(Duration(seconds: start));
    }
    await player.play();
    _publish();
  }

  /// Turns the video stream on or off for the item already loaded.
  ///
  /// Decoding video nobody is looking at costs real battery on a phone,
  /// so listening-only genuinely stops the video decoder rather than just
  /// hiding the widget.
  Future<void> setVideoVisible(bool visible) async {
    if (_videoVisible == visible) return;
    _videoVisible = visible;
    await _applyVideoTrack();
    _applyWakelock();
    _publish();
  }

  Future<void> _applyVideoTrack() async {
    try {
      await player.setVideoTrack(
        videoVisible ? VideoTrack.auto() : VideoTrack.no(),
      );
    } catch (e) {
      DebugLogger.log(_tag, 'could not switch video track: $e');
    }
  }

  Future<void> togglePlayPause() async {
    if (_current == null) return;
    await player.playOrPause();
  }

  Future<void> play() => player.play();

  Future<void> pause() => player.pause();

  Future<void> seek(Duration to) async {
    final clamped = to < Duration.zero
        ? Duration.zero
        : (_duration > Duration.zero && to > _duration ? _duration : to);
    await player.seek(clamped);
  }

  Future<void> skip(Duration by) => seek(_position + by);

  Future<void> setRate(double rate) async {
    _rate = rate;
    await player.setRate(rate);
    _publish();
  }

  /// Stops playback and releases the screen lock, keeping the item loaded
  /// so the sleep timer's stop is resumable.
  Future<void> stop() async {
    await player.pause();
    await player.seek(Duration.zero);
    _releaseWakelock();
    _publish();
  }

  Future<void> skipToNext() async {
    final next = _neighbour(1);
    if (next != null) await playItem(next);
  }

  Future<void> skipToPrevious() async {
    // Matching every other player: part-way into a track, "previous"
    // restarts it rather than leaving.
    if (_position > const Duration(seconds: 3)) {
      await seek(Duration.zero);
      return;
    }
    final previous = _neighbour(-1);
    if (previous != null) await playItem(previous);
  }

  bool get hasNext => _neighbour(1) != null;
  bool get hasPrevious => _neighbour(-1) != null || _position > const Duration(seconds: 3);

  /// The nearest playable item [step] positions away in queue order.
  /// Items still downloading are skipped rather than stalling the run.
  QueueItem? _neighbour(int step) {
    final item = _current;
    if (item == null) return null;
    final items = _queue.items;
    final index = items.indexWhere((i) => i.id == item.id);
    if (index < 0) return null;
    for (var i = index + step; i >= 0 && i < items.length; i += step) {
      if (items[i].isPlayable) return items[i];
    }
    return null;
  }

  Future<void> _onCompleted() async {
    final item = _current;
    if (item != null) _queue.rememberPosition(item.id, 0);

    final sleepHere = stopAtItemEnd?.call() ?? false;
    final next = (autoPlayNext && !sleepHere) ? _neighbour(1) : null;
    if (next == null) {
      // Nothing more will play: let the screen sleep, and let a spent
      // sleep timer clear itself rather than catching the next thing
      // the user starts by hand.
      _releaseWakelock();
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
    final items = _queue.items;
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
        keepScreenOnForVideo && _playing && videoVisible,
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
    _current = null;
    await player.stop();
    _releaseWakelock();
    _publish();
  }

  @override
  void dispose() {
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    unawaited(_stateChanges.close());
    unawaited(WakelockPlus.disable().catchError((Object _) {}));
    unawaited(player.dispose());
    super.dispose();
  }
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
