import 'dart:io';

import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/debug_logger.dart';

/// Hands a video over to the YouTube app.
class YoutubeApp {
  YoutubeApp._();

  static const _channel = MethodChannel('com.mytube.app/youtube');

  /// Opens [url], a youtube.com watch link, in the YouTube app -- or in
  /// the browser on a desktop, which has no such app.
  ///
  /// False when there is nothing to open it in, which on a phone means
  /// YouTube is not installed.
  static Future<bool> open(String url) async {
    try {
      if (Platform.isAndroid) {
        // In Kotlin, by package: this app claims youtube.com links
        // itself, so a plain link can come straight back here. See
        // YoutubeAppPlugin.kt.
        return await _channel.invokeMethod<bool>('open', {'url': url}) ??
            false;
      }
      final uri = Uri.parse(url);
      if (Platform.isIOS) {
        // A universal link, which iOS gives to YouTube when it is
        // installed and refuses rather than opening Safari when not.
        return await launchUrl(uri,
            mode: LaunchMode.externalNonBrowserApplication);
      }
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (e) {
      DebugLogger.log('YoutubeApp', 'could not open $url: $e');
      return false;
    }
  }
}
