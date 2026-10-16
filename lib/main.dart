import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:window_manager/window_manager.dart';

import 'services/core/app_services.dart';
import 'services/core/debug_logger.dart';
import 'ui/app.dart';
import 'ui/startup_failure.dart';

Future<void> main() async {
  // Anything thrown before runApp would otherwise kill the process with
  // no UI at all — the app just disappears, which tells the user
  // nothing and leaves no trace without a cable and logcat. Every
  // startup failure is caught and shown on screen instead.
  runZonedGuarded(
    () async {
      WidgetsFlutterBinding.ensureInitialized();

      FlutterError.onError = (details) {
        FlutterError.presentError(details);
        DebugLogger.error('flutter', details.exception, details.stack);
      };

      if (DebugLogger.verbose && Platform.isIOS) {
        final support = await getApplicationSupportDirectory();
        DebugLogger.logToFile(p.join(support.path, 'mytube.log'));
      } else if (DebugLogger.verbose && Platform.isAndroid) {
        // The app's own folder on shared storage, which adb can pull
        // from without the app being debuggable.
        final external = await getExternalStorageDirectory();
        if (external != null) {
          DebugLogger.logToFile(p.join(external.path, 'mytube.log'));
        }
      }

      _initMediaKit();
      await _initDesktopWindow();

      try {
        final services = await AppServices.boot();
        runApp(MyTubeApp(services: services));

        // After the first frame, not before it. Two things have to be true
        // for a restored item to come back with a picture, and boot() can
        // satisfy neither: the video controller must be attached, because a
        // media_kit Player opens with `vid=no` until it is, and attaching it
        // waits for a frame - which cannot be drawn until startup finishes.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          // Touching it builds it, which is what sets `vid=auto`.
          services.player.videoController;
          unawaited(services.restoreLastPlayed());
        });
      } catch (e, s) {
        DebugLogger.error('startup', e, s);
        runApp(StartupFailureApp(error: e, stack: s));
      }
    },
    (error, stack) {
      DebugLogger.error('uncaught', error, stack);
    },
  );
}

/// Sizes and shows the desktop window before the first Flutter frame.
///
/// The show/focus cycle is not cosmetic. Shown straight from the nib, the
/// macOS window never goes through the state transition media_kit's video
/// output waits on: its texture stays 0x0, mpv renders into nothing, and
/// the picture is black until the app is deactivated and reactivated by
/// hand. Showing it here is what gets the first frame on screen.
///
/// The shape keeps the picture at 16:9 and adds width for the queue beside
/// it: video 1024x576 + divider 20 + queue 380 = 1424 wide, and
/// video 576 + app bar 56 = 632 content, +32 title bar = 664. The
/// divider mirrors
/// SplitView._dividerExtent.
Future<void> _initDesktopWindow() async {
  if (!Platform.isLinux && !Platform.isMacOS && !Platform.isWindows) return;
  try {
    await windowManager.ensureInitialized();
    const options = WindowOptions(
      size: Size(1424, 664),
      minimumSize: Size(640, 420),
      center: true,
      titleBarStyle: TitleBarStyle.normal,
    );
    await windowManager.waitUntilReadyToShow(options, () async {
      await windowManager.show();
      await windowManager.focus();
    });
  } catch (e, s) {
    // Costs the window size, not the app.
    DebugLogger.error('startup', e, s);
  }
}

/// Loads libmpv. Must run before any Player is constructed.
///
/// A failure here costs playback, not the app: the queue and downloader
/// still work, so it is logged rather than allowed to abort startup.
void _initMediaKit() {
  try {
    MediaKit.ensureInitialized(
        libmpv: _macosLibmpvPath() ?? _linuxBundledLibmpvPath());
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

/// On Linux, the libmpv the AppImage and .deb bundle, when there is one.
///
/// media_kit tries `libmpv.so` first, which only exists where libmpv-dev
/// is installed — and there it would load the system copy alongside the
/// bundled one the video plugin already pulled in. The absolute path
/// dedupes against the plugin's copy instead.
///
/// Null for a `flutter run` build, which uses the system libmpv.
String? _linuxBundledLibmpvPath() {
  if (!Platform.isLinux) return null;
  final exeDir = File(Platform.resolvedExecutable).parent.path;
  for (final name in const ['libmpv.so.2', 'libmpv.so.1']) {
    final bundled = File('$exeDir/lib/$name');
    if (bundled.existsSync()) return bundled.path;
  }
  return null;
}
