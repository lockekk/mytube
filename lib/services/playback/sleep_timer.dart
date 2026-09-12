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

  SleepMode _mode = SleepMode.off;
  Timer? _ticker;
  DateTime? _deadline;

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

  void startDuration(Duration duration) {
    cancel();
    if (duration <= Duration.zero) return;
    _mode = SleepMode.duration;
    _deadline = DateTime.now().add(duration);
    // The tick only drives the label. Firing is decided against the
    // deadline, so a coalesced tick cannot overshoot unnoticed.
    onStarted?.call();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      final deadline = _deadline;
      if (deadline == null) return;
      if (DateTime.now().isBefore(deadline)) {
        notifyListeners();
        return;
      }
      cancel();
      unawaited(_onFire());
    });
    notifyListeners();
  }

  void startEndOfFile() {
    cancel();
    _mode = SleepMode.endOfFile;
    onStarted?.call();
    notifyListeners();
  }

  void startEndOfQueue() {
    cancel();
    _mode = SleepMode.endOfQueue;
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
    notifyListeners();
  }

  /// Asked by the player as each item finishes: should it stop here
  /// rather than move to the next one?
  bool get stopAtItemEnd => _mode == SleepMode.endOfFile;

  /// Told by the player once playback has actually ended, so a spent
  /// timer does not linger in the UI or catch the next thing played.
  void onPlaybackEnded() {
    if (_mode == SleepMode.off) return;
    cancel();
  }

  void cancel() {
    _ticker?.cancel();
    _ticker = null;
    _deadline = null;
    _mode = SleepMode.off;
    notifyListeners();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }
}
