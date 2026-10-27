import 'dart:async';

import 'package:flutter/foundation.dart';

/// Quick taps on one seek control, added up.
///
/// Each tap steps [step], and a tap less than [window] after the last
/// one carries the run on rather than starting a new one, so [total]
/// says how far the whole run has gone: 10 seconds, 20, 30. That is how
/// YouTube does it, and it is what makes a long jump a matter of tapping
/// faster rather than of reading "10s" again on every tap. A tap the
/// other way starts a fresh run in that direction.
class SeekBurst extends ChangeNotifier {
  SeekBurst({
    this.step = const Duration(seconds: 10),
    this.window = const Duration(milliseconds: 700),
  });

  final Duration step;

  /// How long after a tap the next one still counts as the same run.
  final Duration window;

  int _taps = 0;
  bool _forward = true;
  Timer? _end;

  /// Whether a run is going, and the next tap would add to it.
  bool get active => _taps > 0;

  /// The direction of the run going, or of the last one.
  bool get forward => _forward;

  /// How far the run has moved playback so far; zero when none is going.
  Duration get total => step * _taps;

  /// Counts a tap, and returns how far this one should move playback.
  Duration tap({required bool forward}) {
    if (forward != _forward) _taps = 0;
    _forward = forward;
    _taps++;
    _end?.cancel();
    _end = Timer(window, () {
      _taps = 0;
      notifyListeners();
    });
    notifyListeners();
    return forward ? step : -step;
  }

  @override
  void dispose() {
    _end?.cancel();
    super.dispose();
  }
}
