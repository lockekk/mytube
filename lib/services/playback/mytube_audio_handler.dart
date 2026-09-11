import 'dart:async';

import 'package:audio_service/audio_service.dart';

import '../../models/queue_item.dart';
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

  final PlayerService _player;
  late final StreamSubscription<void> _sub;

  /// Everything the notification actually shows, so a change to any of
  /// it is re-published and nothing else is.
  String? _lastDescription;

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> stop() async {
    await _player.stop();
    await super.stop();
  }

  @override
  Future<void> skipToNext() => _player.skipToNext();

  @override
  Future<void> skipToPrevious() => _player.skipToPrevious();

  @override
  Future<void> setSpeed(double speed) => _player.setRate(speed);

  void _publish() {
    final item = _player.current;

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
          ? null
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
    if (_player.current == null) return AudioProcessingState.idle;
    if (_player.buffering) return AudioProcessingState.buffering;
    return AudioProcessingState.ready;
  }

  Future<void> dispose() async {
    await _sub.cancel();
  }
}
