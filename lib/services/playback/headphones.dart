// audio_session marks AudioDeviceType experimental, and there is no
// other way to ask what kind of thing the sound was going to. The whole
// feature rests on telling headphones from a speaker, so the warning is
// taken here rather than in the project's lint settings: if a future
// version changes the enum, this is the file to fix.
// ignore_for_file: experimental_member_use

import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../core/debug_logger.dart';

/// Pausing when the headphones go away, and picking up again when
/// *those* headphones come back.
///
/// This is not an interruption in the audio-focus sense, which is why
/// it does not live in [AudioFocus]: nothing else wants to be heard, so
/// Android leaves the focus exactly where it is and mpv plays happily
/// on — out loud, into whatever room the user happens to be standing
/// in. Only the route changed, and only this class is watching it.
///
/// Android says it twice over and both halves are used. The
/// becoming-noisy broadcast is the prompt one, sent as the route falls
/// back to the speaker, but it says nothing about what left. The device
/// callback names the device and arrives on its own schedule. So the
/// pause hangs off whichever arrives first, and the name is taken from
/// the device callback whenever it turns up.
///
/// Only Android and iOS report any of this. On desktop audio_session
/// has no platform behind it and these streams never fire, which is
/// the right answer there: a desktop's speakers are not a surprise.
class Headphones {
  static const _tag = 'Headphones';

  Headphones({
    required this.onUnplugged,
    required this.onReplugged,
    this.settle = const Duration(milliseconds: 600),
    this.sessionPauseGrace = const Duration(seconds: 8),
  });

  /// The headphones are gone: stop making noise.
  ///
  /// Returns whether that actually paused anything. False means nothing
  /// was playing, and so nothing is owed when they come back — plugging
  /// headphones into an idle app must not start it playing.
  final Future<bool> Function() onUnplugged;

  /// The same headphones are back and the pause was ours to undo.
  final Future<void> Function() onReplugged;

  /// How long after a pause from the media session an unplug still
  /// counts as part of the same event.
  ///
  /// Generous, because it is bridging two independent signals: on a
  /// Pixel 9 the earbuds' key press landed 3.4 seconds before Android
  /// admitted the device had gone. A pause from the notification
  /// followed by a deliberate unplug does fall inside it, and then the
  /// headphones coming back resumes — which is close enough to what
  /// that user wanted anyway.
  final Duration sessionPauseGrace;

  /// How long the route is given to actually move before sound resumes.
  ///
  /// Android reports the device as its profile connects, which is a beat
  /// before the audio is routed to it. Resuming on that instant plays
  /// the first moment out of the speaker — precisely what this class
  /// exists to prevent.
  final Duration settle;

  /// Outputs whose loss drops the sound into the room. Everything here
  /// is something a person is listening through, or has stepped away
  /// from, rather than the device's own speaker.
  static const _personal = <AudioDeviceType>{
    AudioDeviceType.wiredHeadset,
    AudioDeviceType.wiredHeadphones,
    AudioDeviceType.bluetoothA2dp,
    AudioDeviceType.bluetoothSco,
    AudioDeviceType.bluetoothLe,
    AudioDeviceType.hearingAid,
    AudioDeviceType.usbAudio,
    AudioDeviceType.carAudio,
    AudioDeviceType.airPlay,
  };

  final _subs = <StreamSubscription<dynamic>>[];
  bool _watching = false;

  /// The devices that left, by the identity that survives a reconnect.
  ///
  /// A set, not one device: a single headset arrives as several entries
  /// — a Bluetooth one is an A2DP sink and an SCO pair besides — and
  /// leaves as all of them. Any one of them coming back is the headset
  /// coming back.
  Set<String> _left = const {};

  /// True when the pause was this class's doing, so a resume is owed.
  bool _owedResume = false;

  Timer? _settleTimer;

  /// When a pause last came in from the media session.
  DateTime? _sessionPausedAt;

  /// Starts watching. Cheap to call again; the first call wins.
  ///
  /// Called when playback starts rather than at startup, because until
  /// something is playing there is nothing for an unplug to interrupt.
  Future<void> watch() async {
    if (_watching) return;
    _watching = true;
    try {
      final session = await AudioSession.instance;
      _subs.add(session.becomingNoisyEventStream.listen((_) => onNoisy()));
      _subs.add(session.devicesChangedEventStream.listen(onDevicesChanged));
    } catch (e) {
      DebugLogger.log(_tag, 'could not watch the audio route: $e');
      // Torn down rather than left half-built: the next play tries
      // again, and a surviving subscription would then be doubled up —
      // which is one pause too many for one unplug.
      _unsubscribe();
    }
  }

  /// A pause arrived from the media session — a notification, a lock
  /// screen, or a headset's own media key.
  ///
  /// That last one is why this exists. Earbuds announce their own
  /// departure: they send a media-key pause as they disconnect, and it
  /// arrives seconds before Android reports the device as gone. So by
  /// the time the unplug is visible there is nothing left to pause,
  /// [onUnplugged] says so, and without this the resume would never be
  /// armed — the headphones would pause it and never pick it up again,
  /// which is the whole feature missing its own event.
  void noteSessionPause() => _sessionPausedAt = DateTime.now();

  /// The user has taken charge, so this class is owed nothing: playback
  /// stays wherever they just put it, whatever the headphones do next.
  void forget() {
    _sessionPausedAt = null;
    if (!_owedResume && _left.isEmpty) return;
    DebugLogger.log(_tag, 'no longer waiting for the headphones');
    _settleTimer?.cancel();
    _settleTimer = null;
    _owedResume = false;
    _left = const {};
  }

  /// The route just fell back to the speaker. Which device left comes
  /// separately, if it comes at all.
  @visibleForTesting
  void onNoisy() => unawaited(_unplugged(const {}));

  @visibleForTesting
  Future<void> onDevicesChanged(AudioDevicesChangedEvent event) async {
    final gone = _headphonesIn(event.devicesRemoved);
    final back = _headphonesIn(event.devicesAdded);
    DebugLogger.log(
        _tag,
        'devices changed: gone=${_describe(event.devicesRemoved)} '
        'back=${_describe(event.devicesAdded)}');
    // A device reported as leaving and arriving in the same breath never
    // really went: that is Android reshuffling a route it is keeping.
    gone.removeAll(back);
    if (gone.isNotEmpty) await _unplugged(gone);
    if (back.isNotEmpty) _replugged(back);
  }

  Future<void> _unplugged(Set<String> gone) async {
    // Before the early return, so that a name arriving after the noise
    // still lands: the two signals are independent and either order is
    // ordinary.
    if (gone.isNotEmpty) _left = {..._left, ...gone};
    if (_owedResume) return;
    if (!await onUnplugged()) {
      if (!_pausedItselfOnTheWayOut()) {
        // Nothing was playing, so nothing is owed. Keep no memory of
        // it, or plugging these back in would start the app up by
        // itself.
        _left = const {};
        return;
      }
      DebugLogger.log(_tag, 'the headset paused it on its way out');
    }
    _sessionPausedAt = null;
    _owedResume = true;
    DebugLogger.log(_tag,
        'paused: ${_left.isEmpty ? 'the output' : _left.join(', ')} went away');
  }

  /// True when playback stopped a moment ago at the media session's
  /// asking, close enough to this unplug to be the same departure.
  bool _pausedItselfOnTheWayOut() {
    final at = _sessionPausedAt;
    if (at == null) return false;
    return DateTime.now().difference(at) < sessionPauseGrace;
  }

  void _replugged(Set<String> back) {
    if (!_owedResume) return;
    if (_left.isEmpty) {
      // The pause came from the becoming-noisy broadcast alone, which
      // never said what left. With nothing to compare against, staying
      // paused is the honest answer: the play button is right there.
      DebugLogger.log(_tag, 'headphones back, but it is not known which left');
      return;
    }
    if (!back.any(_left.contains)) {
      DebugLogger.log(_tag,
          'different headphones: ${back.join(', ')} is not ${_left.join(', ')}');
      return;
    }
    DebugLogger.log(_tag, 'the same headphones are back');
    _owedResume = false;
    _left = const {};
    _settleTimer?.cancel();
    _settleTimer = Timer(settle, () {
      _settleTimer = null;
      unawaited(onReplugged());
    });
  }

  /// Every device in an event, headphones or not, for the log. What
  /// Android actually reports on either side of a disconnect is the one
  /// thing that cannot be worked out from this machine.
  static String _describe(Set<AudioDevice> devices) => devices.isEmpty
      ? '-'
      : devices
          .map((d) => '${d.type.name}:${d.name}'
              '(${d.isOutput ? 'out' : ''}${d.isInput ? 'in' : ''})')
          .join(', ');

  Set<String> _headphonesIn(Set<AudioDevice> devices) => devices
      .where((device) => device.isOutput && _personal.contains(device.type))
      .map(_identify)
      .toSet();

  /// What makes two appearances of a device the same device.
  ///
  /// Deliberately not its id. Android hands those out per connection,
  /// so the very act of unplugging and plugging back in changes the id
  /// — matching on it would mean never recognising anything. The
  /// product name and the kind of connection are what survive.
  static String _identify(AudioDevice device) =>
      '${device.type.name}:${device.name}';

  void dispose() {
    _settleTimer?.cancel();
    _settleTimer = null;
    _unsubscribe();
  }

  void _unsubscribe() {
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    _subs.clear();
    _watching = false;
  }
}
