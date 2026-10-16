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

  /// Where a verbose build also writes, when it has somewhere to.
  ///
  /// iOS is the reason. A release build there prints to no console a
  /// developer can attach to, so without a file the verbose build would
  /// trace into nothing. The file is in the app's own storage, readable
  /// from the Mac with `devicectl device copy from`.
  ///
  /// Android writes one too, beside logcat rather than instead of it.
  /// Logcat is a ring buffer the whole phone shares, and a fault that
  /// turns up once an afternoon has scrolled out of it by the time
  /// anyone looks. Pulled
  /// with `adb pull /sdcard/Android/data/com.mytube.app/files/mytube.log`.
  static IOSink? _file;

  static void logToFile(String path) {
    _file ??= File(path).openWrite(mode: FileMode.append);
    _file!.writeln('--- ${DateTime.now().toIso8601String()} started');
  }

  static void _write(String line) {
    debugPrint(line);
    _file?.writeln('${DateTime.now().toIso8601String()} $line');
  }

  static void log(String tag, String message) {
    if (!verbose) return;
    _write('[$tag] $message');
  }

  static void error(String tag, Object error, [StackTrace? stack]) {
    _write('[$tag] ERROR: $error');
    if (stack != null) _write('$stack');
  }
}
