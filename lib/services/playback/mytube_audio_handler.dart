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

  String? _lastItemId;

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

    // Re-publishing an unchanged MediaItem makes the notification flicker,
    // so only push it when the track actually changes.
    if (item != null && item.id != _lastItemId) {
      _lastItemId = item.id;
      mediaItem.add(MediaItem(
        id: item.id,
        title: item.title,
        duration: item.durationSeconds == null
            ? null
            : Duration(seconds: item.durationSeconds!),
        // Shown as the notification subtitle; tells the user at a glance
        // whether this entry kept its video.
        artist: item.mode == PlaybackMode.audio ? 'Audio' : 'Video',
      ));
    } else if (item == null && _lastItemId != null) {
      _lastItemId = null;
      mediaItem.add(null);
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
