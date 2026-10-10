import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';

import '../../models/queue_item.dart';
import '../core/debug_logger.dart';
import 'player_service.dart';

/// Bridges [PlayerService] to the Android media session.
///
/// This is what keeps audio running once the screen goes off: audio_service
/// puts the app in a foreground service for as long as the session reports
/// itself active, which stops Android from freezing the process. It also
/// supplies the notification, lock-screen and headset controls.
///
/// The handler owns no playback state of its own — it forwards commands to
/// [PlayerService] and mirrors that service's state back out.
class MyTubeAudioHandler extends BaseAudioHandler with SeekHandler {
  MyTubeAudioHandler(this._player) {
    _sub = _player.stateChanges.listen((_) => _publish());
    _publish();
  }

  static const _tag = 'MediaSession';

  final PlayerService _player;
  late final StreamSubscription<void> _sub;

  /// Says a command arrived from outside the app -- the notification, the
  /// lock screen, a headset button. Every inbound callback logs through
  /// here so a dead control can be told apart from a command that landed
  /// and was then swallowed by the player.
  void _arrived(String command) {
    DebugLogger.log(_tag,
        '$command from the session (playing=${_player.playing}, '
        'item=${_player.current?.title})');
  }

  /// Everything the notification actually shows, so a change to any of
  /// it is re-published and nothing else is.
  String? _lastDescription;

  /// What the session is told when there is nothing to show.
  ///
  /// On Android an empty item, not null. audio_service drops a null on
  /// the floor, and Android keeps a session's metadata after its
  /// notification has gone, so the last title stayed on offer to
  /// anything that reads the session rather than the shade -- a car
  /// stereo, connecting the morning after. An empty one overwrites it.
  /// iOS needs nothing: stopping the service clears Now Playing there,
  /// and an empty item landing after that would bring back a blank one.
  static final MediaItem? _nothing =
      Platform.isAndroid ? const MediaItem(id: '', title: '') : null;

  @override
  Future<void> play() {
    _arrived('play');
    return _player.play(fromSession: true);
  }

  @override
  Future<void> pause() {
    _arrived('pause');
    return _player.pause(fromSession: true);
  }

  @override
  Future<void> click([MediaButton button = MediaButton.media]) {
    _arrived('click(${button.name})');
    return super.click(button);
  }

  @override
  Future<void> seek(Duration position) {
    _arrived('seek(${position.inSeconds}s)');
    return _player.seek(position);
  }

  @override
  Future<void> stop() async {
    _arrived('stop');
    await _player.stop();
    await super.stop();
  }

  @override
  Future<void> skipToNext() {
    _arrived('skipToNext');
    return _player.skipToNext();
  }

  @override
  Future<void> skipToPrevious() {
    _arrived('skipToPrevious');
    return _player.skipToPrevious();
  }

  @override
  Future<void> setSpeed(double speed) {
    _arrived('setSpeed($speed)');
    return _player.setRate(speed);
  }

  void _publish() {
    // An ended item is still loaded, but not something to offer: see
    // [PlayerService.ended].
    final item = _player.ended ? null : _player.current;

    // Re-publishing an unchanged MediaItem makes the notification
    // flicker, so push only when something shown in it differs. Keying
    // on the id alone was not enough: switching an item between video
    // and audio keeps the same id, and a duration usually arrives after
    // playback has already started, so the notification was left
    // describing the item as it was when it opened.
    final description = item == null
        ? null
        : '${item.id}|${item.mode.name}|${item.durationSeconds}|${item.title}';
    if (description != _lastDescription) {
      _lastDescription = description;
      mediaItem.add(item == null
          ? _nothing
          : MediaItem(
              id: item.id,
              title: item.title,
              duration: item.durationSeconds == null
                  ? null
                  : Duration(seconds: item.durationSeconds!),
              // Shown as the notification subtitle; tells the user at a
              // glance whether this entry kept its video.
              artist: item.mode == PlaybackMode.audio ? 'Audio' : 'Video',
            ));
    }

    playbackState.add(PlaybackState(
      controls: [
        MediaControl.skipToPrevious,
        if (_player.playing) MediaControl.pause else MediaControl.play,
        MediaControl.skipToNext,
        MediaControl.stop,
      ],
      systemActions: const {
        MediaAction.seek,
        MediaAction.seekForward,
        MediaAction.seekBackward,
      },
      // Play/pause is the one control that must survive the notification
      // collapsing to a single row.
      androidCompactActionIndices: const [1],
      processingState: _processingState,
      playing: _player.playing,
      updatePosition: _player.position,
      bufferedPosition: _player.position,
      speed: _player.rate,
    ));
  }

  AudioProcessingState get _processingState {
    // Idle is what stops the service: audio_service takes the
    // notification down and lets the session go inactive.
    if (_player.current == null || _player.ended) {
      return AudioProcessingState.idle;
    }
    if (_player.buffering) return AudioProcessingState.buffering;
    return AudioProcessingState.ready;
  }

  Future<void> dispose() async {
    await _sub.cancel();
  }
}
