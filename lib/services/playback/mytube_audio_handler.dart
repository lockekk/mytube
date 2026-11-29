import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';

import '../../l10n/l10n.dart';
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
  ///
  /// Cleared when the session may have been emptied behind the app's
  /// back, since nothing reports that it has — see [_publish].
  String? _lastDescription;

  /// Whether the state last published said playback was running. Only
  /// the rising edge is wanted: see [_publish].
  bool _lastPlaying = false;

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

  /// True for the moment [click] is handing a key press to [play].
  ///
  /// How a car's play is told from a tap on the notification or the lock
  /// screen, which reach [play] without passing through [click].
  bool _keyPress = false;

  @override
  Future<void> play() {
    _arrived('play');
    return _player.play(fromSession: true, fromKey: _keyPress);
  }

  @override
  Future<void> pause() {
    _arrived('pause');
    return _player.pause(fromSession: true);
  }

  @override
  Future<void> click([MediaButton button = MediaButton.media]) {
    _arrived('click(${button.name})');
    // super.click reaches play() before its first await, so the flag is
    // only up for that long and cannot land on another command.
    _keyPress = true;
    final handled = super.click(button);
    _keyPress = false;
    return handled;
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
    if (_refusesSkip) return Future<void>.value();
    return _player.skipToNext();
  }

  @override
  Future<void> skipToPrevious() {
    _arrived('skipToPrevious');
    if (_refusesSkip) return Future<void>.value();
    return _player.skipToPrevious();
  }

  /// A skip opens the item it lands on and starts it, so from a paused
  /// player it is one more way for a blocked device to start playback.
  /// While something is playing it only moves what the user started.
  bool get _refusesSkip {
    if (!_player.blockedDeviceHere || _player.playing) return false;
    DebugLogger.log(_tag, 'refused a skip while a blocked device is here');
    return true;
  }

  @override
  Future<void> setSpeed(double speed) {
    _arrived('setSpeed($speed)');
    return _player.setRate(speed);
  }

  void _publish() {
    // An ended item is still loaded, but not something to offer: see
    // [PlayerService.ended].
    // Nor is anything, to a device the user has blocked, until the user
    // starts something themselves.
    final hidden = _player.hiddenFromDevice;
    // A link about to start is what the session is about, ahead of the
    // paused item it is taking over from. See [PlayerService.startWhenReady].
    final waiting = _player.waiting;
    final item = hidden
        ? null
        : waiting ?? (_player.ended ? null : _player.current);

    // Starting playback says what is loaded again, changed or not.
    //
    // Nothing tells Dart that the media session has been rebuilt, and a
    // new one carries no metadata: the Stop control — the notification,
    // the lock screen, or a car sending AVRCP STOP as it shuts down —
    // takes the service down, and a stopped service is destroyed the
    // moment the activity unbinds. What binds one in its place is the
    // app being opened again, and it comes up empty.
    //
    // [playbackState] below is pushed every time, so it puts itself
    // right on the first state change after that. The item was pushed
    // only when it differed from the last one *sent*, which the new
    // session never received — so a car got an active session with
    // working controls and no title at all. Playing is the edge
    // audio_service itself takes the foreground and reactivates the
    // session on, which makes it both the moment the loss is repaired
    // and the only moment it matters.
    //
    // Deliberately the edge and not every publish while playing: that
    // would re-post the notification on every buffering change and
    // duration arriving, which is the flicker the key below exists to
    // stop. On the edge it costs one extra post of a notification that
    // audio_service rebuilds there anyway.
    // Loading counts as playing: it is the edge audio_service takes the
    // foreground on, and the wait exists to take it while on screen.
    // Held back is a link waiting for the user's tap: paused, not loading.
    final loading = waiting != null && !_player.waitHeld;
    final playing = _player.playing || loading;
    if (playing && !_lastPlaying) _lastDescription = null;
    _lastPlaying = playing;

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
              artist: item.mode == PlaybackMode.audio
                  ? L10n.current.modeAudio
                  : L10n.current.modeVideo,
            ));
    }

    // Nothing running to count from: hidden, or not opened yet.
    final still = hidden || waiting != null;
    playbackState.add(PlaybackState(
      controls: [
        MediaControl.skipToPrevious,
        if (playing) MediaControl.pause else MediaControl.play,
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
      playing: playing,
      // Stopped at zero rather than left out: a car counts the clock up
      // from these by itself.
      updatePosition: still ? Duration.zero : _player.position,
      bufferedPosition: still ? Duration.zero : _player.position,
      speed: still ? 0 : _player.rate,
    ));
  }

  AudioProcessingState get _processingState {
    if (_player.waiting != null) {
      return _player.waitHeld
          ? AudioProcessingState.ready
          : AudioProcessingState.buffering;
    }
    // Idle is what stops the service: audio_service takes the
    // notification down and lets the session go inactive.
    if (_player.current == null ||
        _player.ended ||
        _player.withdrawnFromDevice) {
      return AudioProcessingState.idle;
    }
    if (_player.buffering) return AudioProcessingState.buffering;
    return AudioProcessingState.ready;
  }

  Future<void> dispose() async {
    await _sub.cancel();
  }
}
