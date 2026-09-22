import 'dart:io';

import 'package:flutter/foundation.dart';

/// Tagged console logging. Developer-facing only — never localized, and
/// compiled out of release builds unless [verbose] is set.
class DebugLogger {
  DebugLogger._();

  /// Release builds stay quiet; flip this from a debug console to trace a
  /// download that misbehaves on a real device.
  ///
  /// `MYTUBE_VERBOSE=1` turns it on without a debug build, which matters
  /// because the app is meant to be *run* released — a debug engine
  /// behaves differently around the yt-dlp bridge and playback, so
  /// "reproduce it in debug" is not always an option. Without this, the
  /// only builds that could be diagnosed were the ones that did not
  /// reproduce the problem.
  /// The dart-define is the one that works on a phone: Android gives an
  /// app no environment to set, so a release APK could not be traced on
  /// the device it was misbehaving on — which is most of them. Build
  /// with `--dart-define=MYTUBE_VERBOSE=true` and the same logs come out
  /// of logcat.
  static bool verbose = kDebugMode ||
      Platform.environment['MYTUBE_VERBOSE'] == '1' ||
      const bool.fromEnvironment('MYTUBE_VERBOSE');

  static void log(String tag, String message) {
    if (!verbose) return;
    debugPrint('[$tag] $message');
  }

  static void error(String tag, Object error, [StackTrace? stack]) {
    debugPrint('[$tag] ERROR: $error');
    if (stack != null) debugPrint('$stack');
  }
}
