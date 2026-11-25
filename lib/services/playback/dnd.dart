import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/debug_logger.dart';

/// The phone's own Do Not Disturb, as far as this app may touch it:
/// read it, and open the system page that switches it.
///
/// Android only. The app never switches it itself: from Android 15 an
/// app that tries gets a Do Not Disturb mode of its own instead of the
/// system's, which is not what anyone asked for.
class Dnd {
  Dnd._();

  static const _tag = 'Dnd';
  static const _channel = MethodChannel('mytube/dnd');

  /// Whether the phone is quiet now, by any of its modes.
  static Future<bool> active() async => await _ask('active') ?? false;

  /// Opens the system's Do Not Disturb page. False when there was none
  /// to open.
  static Future<bool> openSettings() async =>
      await _ask('openSettings') ?? false;

  static Future<bool?> _ask(String method) async {
    try {
      return await _channel.invokeMethod<bool>(method);
    } catch (e) {
      DebugLogger.log(_tag, '$method failed: $e');
      return null;
    }
  }
}

/// What the sleep timer sheet shows of Do Not Disturb.
///
/// Knows nothing of the platform: it is handed the call to make, which
/// is also what lets it be tested.
class DndStatus extends ChangeNotifier {
  DndStatus({required this.active, required this.openSettings});

  /// The platform's own [Dnd], for the app.
  DndStatus.platform()
      : this(active: Dnd.active, openSettings: Dnd.openSettings);

  final Future<bool> Function() active;
  final Future<bool> Function() openSettings;

  bool _on = false;

  /// Whether the phone is quiet.
  bool get isOn => _on;

  /// Asks the platform again. It is switched outside the app, so this is
  /// called whenever the app comes back to the front.
  Future<void> refresh() async {
    final on = await active();
    if (on == _on) return;
    _on = on;
    notifyListeners();
  }
}
