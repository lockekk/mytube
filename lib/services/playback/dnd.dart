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
class Dnd {
  Dnd._();

  static const _tag = 'Dnd';
  static const _channel = MethodChannel('mytube/dnd');

  /// Whether this phone can do it at all. The button is not shown where
  /// it cannot.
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

  /// Whether the app's mode is on now.
  static Future<bool> active() async => await _ask('active') ?? false;

  /// Turns the app's mode on or off. True when it is now as asked.
  static Future<bool> setActive(bool on) async =>
      await _ask('setActive', on) ?? false;

  static Future<bool?> _ask(String method, [Object? argument]) async {
    try {
      return await _channel.invokeMethod<bool>(method, argument);
    } catch (e) {
      DebugLogger.log(_tag, '$method failed: $e');
      return null;
    }
  }
}

/// What the Do Not Disturb button on the main screen shows and does.
///
/// Knows nothing of the platform: it is handed the calls to make, which
/// is also what lets it be tested.
class DndSwitch extends ChangeNotifier {
  DndSwitch({
    required this.supported,
    required this.active,
    required this.ensureAccess,
    required this.setActive,
  });

  /// The platform's own [Dnd], for the app.
  DndSwitch.platform()
      : this(
          supported: Dnd.supported,
          active: Dnd.active,
          ensureAccess: Dnd.ensureAccess,
          setActive: Dnd.setActive,
        );

  final Future<bool> Function() supported;
  final Future<bool> Function() active;
  final Future<bool> Function() ensureAccess;
  final Future<bool> Function(bool on) setActive;

  bool _supported = false;
  bool _on = false;
  bool _busy = false;

  /// Whether to show the button at all. False until the platform has
  /// answered, so it never flashes up and vanishes.
  bool get isSupported => _supported;

  /// Whether the app's mode is on.
  bool get isOn => _on;

  /// Asks the platform again. The user can end the mode from system
  /// settings without the app hearing of it, and the native side can
  /// come up after this one, when a car's key rather than the launcher
  /// started the app; so this is called whenever the app comes to the
  /// front.
  Future<void> refresh() async {
    if (_busy) return;
    final supported = await this.supported();
    final on = supported && await active();
    if (supported == _supported && on == _on) return;
    _supported = supported;
    _on = on;
    notifyListeners();
  }

  /// Turns the mode the other way. Turning it on sends the user to give
  /// the access first if that is still needed; false when they come back
  /// without it, and the button stays off: one that says on and does
  /// nothing is worse than one that will not move.
  Future<bool> toggle() async {
    if (_busy) return true;
    _busy = true;
    try {
      final want = !_on;
      if (want && !await ensureAccess()) return false;
      if (await setActive(want)) {
        _on = want;
        notifyListeners();
      }
      return true;
    } finally {
      _busy = false;
    }
  }
}
