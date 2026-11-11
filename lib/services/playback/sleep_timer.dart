import 'dart:async';

import 'package:flutter/foundation.dart';

/// What ends playback.
enum SleepMode {
  off,

  /// A wall-clock countdown.
  duration,

  /// Stop when the item now playing finishes, instead of advancing.
  endOfFile,

  /// Play the rest of the queue, then stop.
  endOfQueue,
}

/// Decides when playback should stop so the user can fall asleep.
///
/// Two different kinds of condition live here. A [SleepMode.duration] is
/// a wall-clock deadline this class owns and counts down itself. The
/// other two are *boundaries* in the playback itself — they cannot be
/// timed, because a track's remaining time changes when the user seeks
/// or the queue is reordered. Those are resolved by the player asking
/// [stopAtItemEnd] as each item finishes.
class SleepTimer extends ChangeNotifier {
  SleepTimer(this._onFire);

  /// Stops playback. Only used by [SleepMode.duration]; the boundary
  /// modes stop simply by not advancing.
  final Future<void> Function() _onFire;

  /// Called whenever a timer starts, of whatever kind. The app hangs
  /// the switch to the dark theme off this; the timer itself knows
  /// nothing about themes.
  void Function()? onStarted;

  /// Told how loud a countdown wants the sound, from 1 (untouched) down
  /// to 0 (silent), as its last [fadeOut] runs away. A share of whatever
  /// the volume was, not a volume of its own. Told 1 again once the fade
  /// is over: after the stop, so whatever plays next is as loud as
  /// before the fade began, or at once when the timer is cancelled or
  /// pushed back out of the fade.
  void Function(double level)? onFade;

  /// Told in plain words whenever the timer is set, changed, called off
  /// or used up. The app keeps these in the sleep log, because nothing
  /// else outlives the process to say what was set last night.
  void Function(String event)? onEvent;

  /// Called when a timer has done what it was set for and playback has
  /// stopped because of it. Not when it is cancelled or replaced.
  void Function()? onSpent;

  /// How long before a countdown runs out the sound starts to fall away.
  /// A cut from playing to nothing is exactly the kind of change
  /// that wakes someone who has only just dropped off.
  static const fadeOut = Duration(seconds: 10);

  static const _tick = Duration(seconds: 1);

  /// How often the volume steps down during the fade: fine enough that
  /// no one step is heard as a step.
  static const _fadeStep = Duration(milliseconds: 100);

  SleepMode _mode = SleepMode.off;
  Timer? _ticker;
  Timer? _fader;
  DateTime? _deadline;
  double _level = 1.0;

  SleepMode get mode => _mode;
  bool get isRunning => _mode != SleepMode.off;

  /// Time left on a [SleepMode.duration] timer. Null in every other
  /// mode — the boundary modes have no deadline of their own, and their
  /// estimates come from the player.
  Duration? get remaining {
    final deadline = _deadline;
    if (deadline == null) return null;
    final left = deadline.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }

  /// How loud a countdown wants the sound now: 1 until its last
  /// [fadeOut], then falling in a straight line to 0 at the deadline.
  /// A straight line in mpv's volume, which is cubic, is already the
  /// curve that sounds even. Always 1 in the boundary modes: those stop
  /// where the item itself ends, not part-way through a sentence.
  double get fadeLevel {
    final left = remaining;
    if (left == null || left >= fadeOut) return 1.0;
    return left.inMicroseconds / fadeOut.inMicroseconds;
  }

  bool get _expired {
    final deadline = _deadline;
    return deadline != null && !DateTime.now().isBefore(deadline);
  }

  void startDuration(Duration duration) {
    _reset();
    if (duration <= Duration.zero) return;
    _mode = SleepMode.duration;
    onEvent?.call('timer set: ${duration.inMinutes} min');
    _deadline = DateTime.now().add(duration);
    // The tick only drives the label and starts the fade. Firing is
    // decided against the deadline, so a coalesced tick cannot overshoot
    // unnoticed.
    onStarted?.call();
    _ticker = Timer.periodic(_tick, (_) {
      if (_expired) {
        unawaited(_fire());
        return;
      }
      _watchFade();
      notifyListeners();
    });
    _watchFade();
    notifyListeners();
  }

  /// Runs the fade's own, finer clock while the fade is on: started a
  /// tick early, so the first step down is not up to a second late, and
  /// stopped again — with the sound put back — if [extend] pushes the
  /// deadline out of reach.
  void _watchFade() {
    final left = remaining;
    if (left != null && left < fadeOut + _tick) {
      _fader ??= Timer.periodic(_fadeStep, (_) {
        if (_expired) {
          unawaited(_fire());
          return;
        }
        _setLevel(fadeLevel);
      });
    } else {
      _fader?.cancel();
      _fader = null;
    }
    _setLevel(fadeLevel);
  }

  /// The countdown has run out: silence, stop, and only then the volume
  /// back up, where nobody hears it come back.
  Future<void> _fire() async {
    onEvent?.call('timer ran out');
    _clear();
    notifyListeners();
    onSpent?.call();
    _setLevel(0);
    try {
      await _onFire();
    } finally {
      _setLevel(1.0);
    }
  }

  void _setLevel(double level) {
    if (level == _level) return;
    _level = level;
    onFade?.call(level);
  }

  void startEndOfFile() {
    _reset();
    _mode = SleepMode.endOfFile;
    onEvent?.call('timer set: end of this item');
    onStarted?.call();
    notifyListeners();
  }

  void startEndOfQueue() {
    _reset();
    _mode = SleepMode.endOfQueue;
    onEvent?.call('timer set: end of the queue');
    onStarted?.call();
    notifyListeners();
  }

  /// Pushes a running countdown out by [extra]. Only meaningful for
  /// [SleepMode.duration].
  void extend(Duration extra) {
    if (_mode != SleepMode.duration) return;
    final deadline = _deadline;
    if (deadline == null) return;
    _deadline = deadline.add(extra);
    onEvent?.call('timer extended: ${extra.inMinutes} min');
    // Out of the fade, the sound comes straight back up.
    _watchFade();
    notifyListeners();
  }

  /// Asked by the player as each item finishes: should it stop here
  /// rather than move to the next one?
  bool get stopAtItemEnd => _mode == SleepMode.endOfFile;

  /// Told by the player once playback has actually ended, so a spent
  /// timer does not linger in the UI or catch the next thing played.
  void onPlaybackEnded() {
    if (_mode == SleepMode.off) return;
    onEvent?.call('timer used up');
    _reset();
    onSpent?.call();
  }

  void cancel() {
    if (_mode != SleepMode.off) onEvent?.call('timer cancelled');
    _reset();
  }

  /// Back to off, without saying so: starting a new timer lands here
  /// too, and that is a change of mind rather than a cancellation.
  void _reset() {
    _clear();
    // A fade called off part-way does not leave the sound down.
    _setLevel(1.0);
    notifyListeners();
  }

  void _clear() {
    _ticker?.cancel();
    _ticker = null;
    _fader?.cancel();
    _fader = null;
    _deadline = null;
    _mode = SleepMode.off;
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _fader?.cancel();
    super.dispose();
  }
}
