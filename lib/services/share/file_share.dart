import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';

import '../../models/queue_item.dart';
import '../core/debug_logger.dart';
import 'audio_extract.dart';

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

  /// The file that holds what the user would hear from [item]: its sound
  /// file when the sound is kept apart from the picture (iOS), otherwise
  /// its one file. Null when nothing can be sent yet.
  static String? _source(QueueItem item) {
    if (!item.isPlayable) return null;
    final path = item.audioPath != null && item.mode == PlaybackMode.audio
        ? item.audioPath!
        // A picture file with its sound apart is a silent video.
        : item.audioPath == null
            ? item.filePath!
            : null;
    return path != null && File(path).existsSync() ? path : null;
  }

  /// Whether [item] has a file that can be sent. Not while the picture
  /// and sound are still two files and the item is a video, which would
  /// send a silent one.
  static bool canShare(QueueItem item) => _source(item) != null;

  /// Opens the share sheet. An item set to audio sends its sound alone,
  /// pulled out of the video file when that is what is on disk (an .mp3,
  /// or an .m4a on iOS); [onPreparing] is called first when that takes a
  /// moment. [origin] is where the sheet anchors on iPad and Mac: the
  /// button that was pressed. False when there was nothing to send.
  static Future<bool> share(QueueItem item,
      {Rect? origin, void Function()? onPreparing}) async {
    var path = _source(item);
    if (path == null) return false;
    if (item.mode == PlaybackMode.audio && !AudioExtract.isReady(path)) {
      onPreparing?.call();
      path = await AudioExtract.prepare(item, path);
      if (path == null) return false;
    }
    final mime = mimeOf(path);
    DebugLogger.log(_tag, 'sharing ${item.title} as ${p.basename(path)}');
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
