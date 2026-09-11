import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import 'services/core/app_services.dart';
import 'services/core/debug_logger.dart';
import 'ui/app.dart';
import 'ui/startup_failure.dart';

Future<void> main() async {
  // Anything thrown before runApp would otherwise kill the process with
  // no UI at all — the app just disappears, which tells the user
  // nothing and leaves no trace without a cable and logcat. Every
  // startup failure is caught and shown on screen instead.
  runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();

    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      DebugLogger.error('flutter', details.exception, details.stack);
    };

    _initMediaKit();

    try {
      final services = await AppServices.boot();
      runApp(MyTubeApp(services: services));
    } catch (e, s) {
      DebugLogger.error('startup', e, s);
      runApp(StartupFailureApp(error: e, stack: s));
    }
  }, (error, stack) {
    DebugLogger.error('uncaught', error, stack);
  });
}

/// Loads libmpv. Must run before any Player is constructed.
///
/// A failure here costs playback, not the app: the queue and downloader
/// still work, so it is logged rather than allowed to abort startup.
void _initMediaKit() {
  try {
    MediaKit.ensureInitialized(libmpv: _macosLibmpvPath());
  } catch (e, s) {
    DebugLogger.error('startup', e, s);
  }
}

/// On macOS, the canonicalized absolute path to the bundled libmpv.
///
/// Every dlopen must hit dyld with the *same* path string. The default
/// `Mpv.framework/Mpv` lookup does not dedupe against the @rpath-loaded
/// image from media_kit_video.framework, which surfaces as "Class X is
/// implemented in both …" warnings and then an assertion inside libmpv
/// the second time a Player is created.
///
/// Null everywhere else, where media_kit's own lookup is correct.
String? _macosLibmpvPath() {
  if (!Platform.isMacOS) return null;
  final exeDir = File(Platform.resolvedExecutable).parent.path;
  final raw = '$exeDir/../Frameworks/Mpv.framework/Versions/A/Mpv';
  try {
    return File(raw).resolveSymbolicLinksSync();
  } catch (_) {
    // Not fatal: media_kit falls back to its own resolution.
    return raw;
  }
}
