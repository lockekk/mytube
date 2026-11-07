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

/// What the route the sound takes is allowed to do to playback.
///
/// Two rules live here, and they are two because one signal cannot
/// separate them. Headphones going away pauses, and *those* headphones
/// coming back picks up again. A device on the user's block list starts
/// nothing, for as long as it is connected.
///
/// The split between them is cause, not device: a car stereo and a pair
/// of earbuds both arrive as `bluetoothA2dp` and both send a play as
/// they connect, so no test of the device could tell them apart. What
/// differs is what the app was doing. A resume is the app's own play,
/// owed to a device it was already waiting for because that device's
/// departure is what paused it. The car's play is a command from
/// outside, on the back of a connection nothing was waiting for.
///
/// The one case cause cannot settle is a device that *was* owed a
/// resume and should still not get one — the car you were listening
/// through when you parked. Nothing observable distinguishes that from
/// headphones, so it is not guessed at: [isBlocked] answers it, from a
/// list the user ticks.
///
/// The block is about the device being connected, not about the moment
/// it connected, and the audio framework cannot be relied on for either.
/// Once Android has stopped the foreground service of a long-paused app
/// its device updates stop arriving: a car connecting then was reported
/// four minutes late, as it drove away, and its play had gone straight
/// through. Android's Bluetooth broadcast is what reaches an app in that
/// state, so that is what [noteBluetooth] listens to.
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
class AudioRoute {
  static const _tag = 'AudioRoute';

  AudioRoute({
    required this.onUnplugged,
    required this.onReplugged,
    required this.onBlockedPlay,
    required this.onBlockChanged,
    required this.isBlocked,
    required this.noteDevice,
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

  /// A blocked device got playback started anyway, because its play
  /// arrived before Android said it had connected. Undo it.
  final Future<void> Function() onBlockedPlay;

  /// [blockedDeviceHere] has changed.
  final void Function() onBlockChanged;

  /// Whether the user has said this device may not start playback.
  ///
  /// Asked by name, not by the key the rest of this class matches on.
  /// One headset is an A2DP sink and an SCO pair besides, and to the
  /// person ticking a box that is one pair of earbuds, not three
  /// devices — so a name blocked is blocked however it connects.
  final bool Function(String name) isBlocked;

  /// Remembers a device by name, so the settings list has something to
  /// offer even where the paired list cannot be read.
  final void Function(String name) noteDevice;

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

  /// The connections a device can be blocked over, which is the same
  /// as the ones that can press play at you.
  static const _bluetooth = <AudioDeviceType>{
    AudioDeviceType.bluetoothA2dp,
    AudioDeviceType.bluetoothSco,
    AudioDeviceType.bluetoothLe,
  };

  final _subs = <StreamSubscription<dynamic>>[];
  Future<void>? _watching;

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

  /// What is connected now, by the keys [_identify] builds, plus a
  /// `link:` key for each device [noteBluetooth] has reported.
  final _here = <String>{};

  /// When a media key last got a play through. Read on a blocked
  /// device's arrival, for the case where its play outran Android's own
  /// news that it had connected.
  DateTime? _keyPlayedAt;

  /// The listening devices a hold was taken on, those of them still
  /// connected, and what to call when it lets go. See [holdWhileConnected].
  Set<String>? _held;
  Set<String> _heldLeft = const {};
  void Function()? _onHoldReleased;

  /// Starts watching. Cheap to call again; the first call wins, and
  /// waiting on it waits for the first list of what is connected.
  Future<void> watch() => _watching ??= _watch();

  Future<void> _watch() async {
    try {
      final session = await AudioSession.instance;
      _subs.add(session.becomingNoisyEventStream.listen((_) => onNoisy()));
      _subs.add(session.devicesChangedEventStream.listen(onDevicesChanged));
      final devices = await _outputs();
      _noteArrivals(devices);
      noteConnected(devices);
    } catch (e) {
      DebugLogger.log(_tag, 'could not watch the audio route: $e');
      // Torn down rather than left half-built: the next play tries
      // again, and a surviving subscription would then be doubled up —
      // which is one pause too many for one unplug.
      _unsubscribe();
    }
  }

  /// Notes whatever is connected this moment.
  ///
  /// Devices that were already there when the app started send no
  /// change event, so without this the settings list would be empty
  /// for exactly the device someone opens it to block — the car they
  /// are sitting in.
  Future<void> refresh() async => _noteArrivals(await _outputs());

  Future<Set<AudioDevice>> _outputs() async {
    try {
      final session = await AudioSession.instance;
      return await session.getDevices(includeInputs: false);
    } catch (e) {
      DebugLogger.log(_tag, 'could not list the audio devices: $e');
      return const {};
    }
  }

  /// Whether a device the user has blocked is connected right now.
  bool get blockedDeviceHere => _here.any(_keyIsBlocked);

  void _changeHere(void Function() change) {
    final before = blockedDeviceHere;
    change();
    if (blockedDeviceHere != before) onBlockChanged();
  }

  /// Takes in what was already connected when the app started, which
  /// sends no change event. Startup only: a process that has just begun
  /// has a true list, and one that has been frozen may not.
  ///
  /// This is what catches a car whose key press started the app.
  @visibleForTesting
  void noteConnected(Set<AudioDevice> devices) =>
      _changeHere(() => _here.addAll(_headphonesIn(devices)));

  /// Android's Bluetooth broadcast: [name] has connected or gone.
  ///
  /// The one report that reaches an app Android has frozen, so it is
  /// believed over the audio framework. A departure clears every key of
  /// that name, including any the audio framework never took back. The
  /// reverse does not hold: a car can stop being the output while it
  /// stays connected, as it did when a speaker took over the audio.
  Future<void> noteBluetooth(String name, {required bool connected}) async {
    DebugLogger.log(_tag, 'bluetooth ${connected ? 'link up' : 'gone'}: $name');
    _changeHere(() {
      if (connected) {
        _here.add('link:$name');
      } else {
        _here.removeWhere((key) => nameIn(key) == name);
      }
    });
    if (connected) await _blockedArrivals({'link:$name'});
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
    _keyPlayedAt = null;
    if (!_owedResume && _left.isEmpty) return;
    DebugLogger.log(_tag, 'no longer waiting for the headphones');
    _settleTimer?.cancel();
    _settleTimer = null;
    _owedResume = false;
    _left = const {};
  }

  /// Calls [released] once the listening devices connected now -- a car,
  /// headphones -- have all gone, or once another one connects.
  ///
  /// For a finished item, which stays on offer to whatever the person is
  /// listening through, so a car's screen can play it again, and is let
  /// go when they leave. A device connecting afterwards lets go at once:
  /// it did not see the item finish, and a car that connects the next
  /// morning is exactly who should not be shown it.
  ///
  /// Returns whether any such device was connected. None means the sound
  /// was on the device's own speaker, where only an arrival lets go, and
  /// the caller decides how long to wait otherwise.
  Future<bool> holdWhileConnected(void Function() released) async =>
      holdFor(await _outputs(), released);

  @visibleForTesting
  bool holdFor(Set<AudioDevice> connected, void Function() released) {
    final held = _headphonesIn(connected);
    _held = held;
    _heldLeft = held;
    _onHoldReleased = released;
    if (held.isNotEmpty) {
      DebugLogger.log(_tag, 'holding on while ${held.join(', ')} stays');
    }
    return held.isNotEmpty;
  }

  /// Drops a hold without calling it: something else ended it first.
  void cancelHold() {
    _held = null;
    _heldLeft = const {};
    _onHoldReleased = null;
  }

  void _checkHold(Set<String> gone, Set<String> back) {
    final held = _held;
    if (held == null) return;
    final arrived = back.difference(held);
    _heldLeft = _heldLeft.difference(gone);
    final left = held.isNotEmpty && _heldLeft.isEmpty;
    if (arrived.isEmpty && !left) return;
    DebugLogger.log(_tag, arrived.isNotEmpty
        ? 'letting go: ${arrived.join(', ')} connected'
        : 'letting go: ${held.join(', ')} went away');
    final released = _onHoldReleased;
    cancelHold();
    released?.call();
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
    _checkHold(gone, back);
    _noteArrivals(event.devicesAdded);
    _changeHere(() => _here
      ..removeAll(gone)
      ..addAll(back));
    if (gone.isNotEmpty) await _unplugged(gone);
    if (back.isNotEmpty) _replugged(back);
    await _blockedArrivals(back);
  }

  /// Puts every Bluetooth output that turns up on the list the settings
  /// screen offers. Only Bluetooth: a wired pair has no name worth
  /// showing and cannot press play, and the phone's own speaker is not
  /// something anyone needs to block.
  void _noteArrivals(Set<AudioDevice> devices) {
    for (final device in devices) {
      if (!device.isOutput || !_bluetooth.contains(device.type)) continue;
      noteDevice(device.name);
    }
  }

  /// The device's own name out of the key [_identify] builds.
  static String nameIn(String key) {
    final split = key.indexOf(':');
    return split < 0 ? key : key.substring(split + 1);
  }

  bool _keyIsBlocked(String key) => isBlocked(nameIn(key));

  /// A device the user has blocked just connected. [blockedDeviceHere]
  /// says no to it from here on, which leaves any play that got in first.
  Future<void> _blockedArrivals(Set<String> back) async {
    final blocked = back.where(_keyIsBlocked).toList();
    if (blocked.isEmpty) return;
    DebugLogger.log(_tag, 'blocked device connected: ${blocked.join(', ')}');
    // The other order. The pause side of this class already knows that
    // a device's key press can outrun Android's news about the device
    // by seconds — that is why [noteSessionPause] exists — and there is
    // no reason a connection should behave differently. If a play got
    // through just before this arrival, it was this device's doing.
    final played = _keyPlayedAt;
    if (played == null) return;
    if (DateTime.now().difference(played) >= sessionPauseGrace) return;
    _keyPlayedAt = null;
    DebugLogger.log(_tag, 'it had already started playback: undoing that');
    await onBlockedPlay();
  }

  /// Whether a media key pressing play is to be obeyed.
  ///
  /// A key does not say whose it is, so with a blocked device connected
  /// every one is taken to be that device's: the play it sends on
  /// connecting, the one it sends once its radio has booted, and a finger
  /// on the dashboard all look the same. The app's own button, the
  /// notification and the lock screen are not keys and are not asked
  /// about, which is what leaves the user a way to start playback.
  ///
  /// Everything else is taken at its word: a headset's key is how a lot
  /// of playback starts, and refusing those on a guess would break far
  /// more than it fixed.
  bool allowsPlayFromKey() {
    if (blockedDeviceHere) {
      final devices = _here.where(_keyIsBlocked).map(nameIn).toSet();
      DebugLogger.log(_tag, 'refused a play from ${devices.join(', ')}');
      return false;
    }
    _keyPlayedAt = DateTime.now();
    return true;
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
    final matched = back.where(_left.contains).toList();
    if (matched.isNotEmpty && blockedDeviceHere) {
      DebugLogger.log(_tag, 'back, but blocked from resuming: $matched');
      _owedResume = false;
      _left = const {};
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
    _watching = null;
  }
}
