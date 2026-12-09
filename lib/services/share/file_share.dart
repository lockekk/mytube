import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';

import '../../models/queue_item.dart';
import '../core/debug_logger.dart';

/// Sends a finished download to another app through the system share
/// sheet: the file itself, not the link.
///
/// Android shares the file where it is, through a FileProvider, so a
/// large video is not copied first. The other platforms go through
/// share_plus. A video is always one file by now: on iOS the picture and
/// sound are merged when the download lands (see
/// [DownloadManager.mergeSplitFiles]).
class FileShare {
  FileShare._();

  static const _tag = 'FileShare';
  static const _android = MethodChannel('mytube/file_share');

  /// Whether [item] has a file that can be sent. Not while the picture
  /// and sound are still two files, which would send a silent video.
  static bool canShare(QueueItem item) =>
      item.isPlayable &&
      item.audioPath == null &&
      File(item.filePath!).existsSync();

  /// Opens the share sheet. [origin] is where it anchors on iPad and Mac:
  /// the button that was pressed. False when there was nothing to send.
  static Future<bool> share(QueueItem item, {Rect? origin}) async {
    if (!canShare(item)) return false;
    final path = item.filePath!;
    final mime = mimeOf(path);
    DebugLogger.log(_tag, 'sharing ${item.title}');
    if (Platform.isAndroid) {
      await _android.invokeMethod<bool>('share', {'path': path, 'mime': mime});
    } else {
      // No file name override: share_plus copies a file it renames, and a
      // video can be over a gigabyte.
      await SharePlus.instance.share(ShareParams(
        files: [XFile(path, mimeType: mime)],
        sharePositionOrigin: origin,
      ));
    }
    return true;
  }

  static String mimeOf(String path) => switch (
          p.extension(path).toLowerCase()) {
        '.mp4' || '.m4v' => 'video/mp4',
        '.mkv' => 'video/x-matroska',
        '.webm' => 'video/webm',
        '.mov' => 'video/quicktime',
        '.m4a' => 'audio/mp4',
        '.mp3' => 'audio/mpeg',
        '.opus' || '.ogg' => 'audio/ogg',
        '.wav' => 'audio/wav',
        _ => 'application/octet-stream',
      };
}
