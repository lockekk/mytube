import 'dart:io';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import 'services/core/app_services.dart';
import 'services/core/debug_logger.dart';
import 'ui/app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  _initMediaKit();

  final services = await AppServices.boot();
  runApp(MyTubeApp(services: services));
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
