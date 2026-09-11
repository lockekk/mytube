import 'package:flutter/foundation.dart';

/// Tagged console logging. Developer-facing only — never localized, and
/// compiled out of release builds unless [verbose] is set.
class DebugLogger {
  DebugLogger._();

  /// Release builds stay quiet; flip this from a debug console to trace a
  /// download that misbehaves on a real device.
  static bool verbose = kDebugMode;

  static void log(String tag, String message) {
    if (!verbose) return;
    debugPrint('[$tag] $message');
  }

  static void error(String tag, Object error, [StackTrace? stack]) {
    debugPrint('[$tag] ERROR: $error');
    if (stack != null) debugPrint('$stack');
  }
}
