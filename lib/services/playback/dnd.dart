import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../core/debug_logger.dart';

/// The phone's Do Not Disturb, as far as this app may touch it.
///
/// Android only, and Android 10 at that: iOS lets an app read Focus but
/// never set it, and a desktop has nothing of the kind. The mode turned
/// on is the app's own — it sits beside the user's in system settings
/// and ending it leaves theirs alone — and it lets alarms, media and
/// repeat callers through.
///
/// This side only says whether quiet is wanted. When it starts and ends
/// is decided natively, off the screen and the lock, because those have
/// to be seen with the app in the background.
class Dnd {
  Dnd._();

  static const _tag = 'Dnd';
  static const _channel = MethodChannel('mytube/dnd');

  /// Whether this phone can do it at all. The settings are not shown
  /// where it cannot.
  static Future<bool> supported() async {
    if (!Platform.isAndroid) return false;
    return await _ask('supported') ?? false;
  }

  /// Whether the user has given Do Not Disturb access.
  static Future<bool> granted() async => await _ask('granted') ?? false;

  /// Has the access, or sends the user to the system page that gives it
  /// and answers once they are back.
  ///
  /// It is not a permission a dialog can grant, so the app has to be
  /// left for it; coming back to the foreground is the only news there
  /// is that they are done.
  static Future<bool> ensureAccess() async {
    if (await granted()) return true;
    final back = Completer<void>();
    final listener = AppLifecycleListener(
      onResume: () {
        if (!back.isCompleted) back.complete();
      },
    );
    try {
      // False means there was no page to open, and so no return to
      // wait for.
      if (await _ask('requestAccess') != true) return false;
      await back.future;
      return await granted();
    } finally {
      listener.dispose();
    }
  }

  /// Quiet is wanted from the next time the screen goes off — now, if
  /// it is off already — or no longer wanted. Taking it back does not
  /// end a quiet already begun: only unlocking the phone does.
  static Future<void> arm(bool wanted) => _tell('arm', wanted);

  /// Quiet is wanted once, at the next screen-off, whatever is or is
  /// not playing by then.
  static Future<void> armOnce() => _tell('armOnce');

  static Future<bool?> _ask(String method) async {
    try {
      return await _channel.invokeMethod<bool>(method);
    } catch (e) {
      DebugLogger.log(_tag, '$method failed: $e');
      return null;
    }
  }

  static Future<void> _tell(String method, [Object? argument]) async {
    try {
      await _channel.invokeMethod<void>(method, argument);
    } catch (e) {
      DebugLogger.log(_tag, '$method failed: $e');
    }
  }
}

/// Decides when the phone should be quiet, from the two settings and
/// what the player and the sleep timer are doing.
///
/// Knows nothing of the platform: it is handed the two calls to make,
/// which is also what lets it be tested.
class DndGuard {
  DndGuard({
    required this.onSleepTimer,
    required this.onScreenOffPlayback,
    required this.timerRunning,
    required this.playing,
    required this.arm,
    required this.armOnce,
  });

  /// The two settings, read each time.
  final bool Function() onSleepTimer;
  final bool Function() onScreenOffPlayback;

  final bool Function() timerRunning;
  final bool Function() playing;

  final void Function(bool wanted) arm;
  final void Function() armOnce;

  bool? _armed;

  bool get _wanted =>
      (onSleepTimer() && timerRunning()) ||
      (onScreenOffPlayback() && playing());

  /// Call whenever a setting, the timer or the player may have changed.
  /// Says something only when the answer has. [force] says it again
  /// regardless: the native side can come up after this one, when a
  /// car's key rather than the launcher started the app, and what was
  /// said before then went nowhere.
  void sync({bool force = false}) {
    final wanted = _wanted;
    if (wanted == _armed && !force) return;
    _armed = wanted;
    arm(wanted);
  }

  /// The sleep timer has done its work and stopped playback.
  ///
  /// With a video the screen is still on at that point — the app was
  /// holding it awake — and goes off a little later, with no timer left
  /// to say anyone is asleep. That screen-off is owed its quiet all the
  /// same. Said before [sync] takes the timer's own claim away.
  void timerSpent() {
    if (onSleepTimer()) armOnce();
    sync();
  }
}
