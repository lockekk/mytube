import 'package:flutter/services.dart';

import '../core/debug_logger.dart';

/// Joins a picture file and a sound file into one .mp4: iOS only, where
/// the download comes as two files because there is no ffmpeg. The work
/// is MediaMergePlugin.swift, which copies the streams across without
/// re-encoding.
class MediaMerge {
  MediaMerge._();

  static const _channel = MethodChannel('mytube/media_merge');

  /// True when [out] now holds both. [seconds] is how long the video is,
  /// when known, which bounds the result. False when the files cannot be
  /// joined (a codec the container refuses, no space left): nothing is
  /// left at [out], and the two files stay as they were.
  static Future<bool> merge(String video, String audio, String out,
      [int? seconds]) async {
    try {
      final said = await _channel.invokeMethod<String>(
          'merge', {
        'video': video,
        'audio': audio,
        'out': out,
        if (seconds != null && seconds > 0) 'seconds': '$seconds',
      });
      DebugLogger.log('MediaMerge', 'ranges ${said?.split('|').last}');
      return true;
    } on PlatformException catch (e) {
      DebugLogger.log('MediaMerge', 'failed: ${e.message}');
      return false;
    }
  }
}
