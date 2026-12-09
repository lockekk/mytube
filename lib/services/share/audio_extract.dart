import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../models/queue_item.dart';
import '../core/debug_logger.dart';
import '../ytdlp/desktop_tools.dart';

/// Pulls the sound out of a downloaded file so it can be shared on its
/// own, for an item the user listens to rather than watches.
///
/// An .mp3 everywhere there is an ffmpeg: the desktop's, and the one that
/// ships inside the Android app. iOS has none, so it exports an .m4a with
/// AVFoundation instead (MediaMergePlugin.swift): AAC, the sound as it
/// was, and every app that takes an .mp3 takes that too.
class AudioExtract {
  AudioExtract._();

  static const _tag = 'AudioExtract';
  static const _android = MethodChannel('mytube/file_share');
  static const _ios = MethodChannel('mytube/media_merge');

  /// What [source] needs to become to be shared as audio: itself when it
  /// already is the wanted kind, null when it must be converted.
  static bool isReady(String source) {
    final ext = p.extension(source).toLowerCase();
    if (ext == '.mp3') return true;
    // iOS shares the AAC it has.
    return Platform.isIOS && (ext == '.m4a' || ext == '.aac');
  }

  /// A path to share as [item]'s audio: [source] itself when it is
  /// already the right kind, otherwise a converted copy in the temp
  /// folder, named after the title. Null when the conversion failed.
  static Future<String?> prepare(QueueItem item, String source) async {
    if (isReady(source)) return source;
    final ext = Platform.isIOS ? 'm4a' : 'mp3';
    final dir = Directory(
        p.join((await getTemporaryDirectory()).path, 'share_audio'));
    final out = p.join(dir.path, '${_safeName(item.title, item.id)}.$ext');
    // Last time's copies are of no use any more, except this one if it is
    // still newer than the file it came from.
    if (dir.existsSync()) {
      for (final f in dir.listSync()) {
        if (f.path != out) {
          try {
            f.deleteSync(recursive: true);
          } catch (_) {}
        }
      }
    }
    final made = File(out);
    if (made.existsSync() &&
        made.lengthSync() > 0 &&
        !made.lastModifiedSync().isBefore(File(source).lastModifiedSync())) {
      return out;
    }
    await dir.create(recursive: true);
    final tmp = '$out.part.$ext';
    try {
      final ok = await _convert(source, tmp);
      if (!ok || !File(tmp).existsSync() || File(tmp).lengthSync() == 0) {
        return null;
      }
      await File(tmp).rename(out);
      return out;
    } catch (e) {
      DebugLogger.log(_tag, 'extract failed: $e');
      return null;
    } finally {
      try {
        File(tmp).deleteSync();
      } catch (_) {}
    }
  }

  static Future<bool> _convert(String source, String out) async {
    if (Platform.isAndroid) {
      await _android
          .invokeMethod<bool>('extractAudio', {'src': source, 'out': out});
      return true;
    }
    if (Platform.isIOS) {
      await _ios.invokeMethod<String>('extractAudio', {'src': source, 'out': out});
      return true;
    }
    await DesktopTools.instance.resolve(withFfmpeg: true);
    final ffmpeg = DesktopTools.instance.ffmpegPath;
    if (ffmpeg == null) {
      DebugLogger.log(_tag, 'no ffmpeg');
      return false;
    }
    final r = await Process.run(ffmpeg, [
      '-y', '-nostdin', '-loglevel', 'error',
      '-i', source,
      '-vn', '-map', '0:a:0',
      '-c:a', 'libmp3lame', '-q:a', '2',
      '-map_metadata', '0', '-id3v2_version', '3',
      '-f', 'mp3',
      out,
    ]);
    if (r.exitCode != 0) {
      DebugLogger.log(_tag, 'ffmpeg exit ${r.exitCode}: ${r.stderr}');
      return false;
    }
    return true;
  }

  /// The title as a file name that every file system takes.
  static String _safeName(String title, String id) {
    var name = title
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (name.length > 80) name = name.substring(0, 80).trim();
    return name.isEmpty ? 'audio-$id' : name;
  }
}
