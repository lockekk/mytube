import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Links dragged onto the window from a browser, or from anywhere else
/// that hands over text: the desktop's answer to the share sheet.
///
/// Flutter takes no drops from other apps by itself, so each desktop
/// runner is the drop target and passes what was dropped across on this
/// channel: macos/Runner/MainFlutterWindow.swift and
/// linux/runner/my_application.cc. What arrives is the dropped text
/// whole. Picking the link out of it is [DownloadManager.add]'s job, the
/// same as for a paste.
class LinkDrop {
  static const _channel = MethodChannel('mytube/drop');

  LinkDrop(this._onDrop);

  /// Called with the dropped text.
  final void Function(String text) _onDrop;

  /// True while something that could be a link is held over the window,
  /// so the page can say what letting go will do.
  final hovering = ValueNotifier<bool>(false);

  static bool get supported => Platform.isMacOS || Platform.isLinux;

  void start() {
    if (!supported) return;
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'hover':
          hovering.value = call.arguments as bool;
        case 'drop':
          hovering.value = false;
          final text = (call.arguments as String?)?.trim();
          if (text != null && text.isNotEmpty) _onDrop(text);
      }
    });
  }

  /// The drag is over, whatever the runner last said. Any pointer event
  /// reaching Flutter means one has ended, since the system keeps them
  /// all while it lasts; this is the backstop for a leave that a window
  /// manager never sends, which would otherwise leave the page saying
  /// "drop here" for good.
  void settle() {
    if (hovering.value) hovering.value = false;
  }

  void dispose() {
    if (supported) _channel.setMethodCallHandler(null);
    hovering.dispose();
  }
}
