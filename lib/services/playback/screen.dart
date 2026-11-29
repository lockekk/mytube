import 'dart:io';

import 'package:flutter/services.dart';

import '../core/debug_logger.dart';

/// The phone's screen. Android only.
class Screen {
  Screen._();

  static const _channel = MethodChannel('mytube/screen');

  /// Whether the screen is on: true when the app has just left it for
  /// another app, false when it went off. Null where that cannot be told.
  static Future<bool?> isOn() async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<bool>('isOn');
    } catch (e) {
      DebugLogger.log('Screen', 'isOn failed: $e');
      return null;
    }
  }
}
