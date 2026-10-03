import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/debug_logger.dart';

/// Where downloaded media and the queue file live, and how to measure and
/// reclaim that space.
///
/// Media goes in the application *support* directory rather than the cache
/// directory: Android is free to delete cache contents under storage
/// pressure, and a queue whose files vanish underneath it is worse than
/// one the user prunes deliberately.
class StorageService {
  static const _tag = 'Storage';

  StorageService._();
  static final instance = StorageService._();

  Directory? _root;

  Future<Directory> root() async {
    final cached = _root;
    if (cached != null) return cached;
    final support = await getApplicationSupportDirectory();
    final dir = Directory(p.join(support.path, 'media'));
    await dir.create(recursive: true);
    if (Platform.isIOS) await _excludeFromBackup(dir);
    _root = dir;
    return dir;
  }

  /// iOS backs Application Support up to iCloud unless told not to, and
  /// video that can be fetched again has no business filling someone's
  /// iCloud quota. Re-asserted on every launch: it is one cheap call,
  /// and it costs nothing to be sure.
  static Future<void> _excludeFromBackup(Directory dir) async {
    try {
      await const MethodChannel('mytube/storage')
          .invokeMethod<bool>('excludeFromBackup', dir.path);
    } catch (e) {
      DebugLogger.log(_tag, 'could not exclude ${dir.path} from backup: $e');
    }
  }

  /// The JSON file holding the queue.
  Future<File> queueFile() async {
    final support = await getApplicationSupportDirectory();
    return File(p.join(support.path, 'queue.json'));
  }

  /// Total bytes of everything under the media directory.
  Future<int> mediaBytes() async {
    final dir = await root();
    return _dirBytes(dir);
  }

  /// Bytes held by files no queue entry points at — interrupted
  /// downloads, and leftovers from entries removed while their file was
  /// still being written.
  Future<int> orphanBytes(Set<String> keepPaths) async {
    final files = await orphans(keepPaths);
    var total = 0;
    for (final f in files) {
      total += await _sizeOf(f);
    }
    return total;
  }

  /// Files under the media directory that [keepPaths] does not claim.
  Future<List<File>> orphans(Set<String> keepPaths) async {
    final dir = await root();
    final result = <File>[];
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      if (keepPaths.contains(entity.path)) continue;
      result.add(entity);
    }
    return result;
  }

  /// Deletes every file [keepPaths] does not claim. Returns bytes freed.
  Future<int> deleteOrphans(Set<String> keepPaths) async {
    var freed = 0;
    for (final file in await orphans(keepPaths)) {
      freed += await _deleteQuietly(file);
    }
    return freed;
  }

  /// Empties the media directory outright. Returns bytes freed.
  ///
  /// Queue entries survive this — they go back to "queued" and can be
  /// fetched again — so the list the user curated is not lost with the
  /// bytes.
  Future<int> deleteAllMedia() async {
    final dir = await root();
    var freed = 0;
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is File) {
        freed += await _deleteQuietly(entity);
      } else if (entity is Directory) {
        freed += await _dirBytes(entity);
        try {
          await entity.delete(recursive: true);
        } catch (e) {
          DebugLogger.log(_tag, 'could not remove ${entity.path}: $e');
        }
      }
    }
    return freed;
  }

  /// Where [path] is now, or null when it is nowhere.
  ///
  /// Usually [path] itself. On iOS an app update moves the app's whole
  /// container, so a stored absolute path keeps the old container's name;
  /// the part below the media directory still names the file, and is
  /// looked for under the media directory as it is today.
  Future<String?> locate(String path) async {
    if (await File(path).exists()) return path;
    final dir = await root();
    final marker = '${p.separator}${p.basename(dir.path)}${p.separator}';
    final at = path.lastIndexOf(marker);
    if (at < 0) return null;
    final moved = p.join(dir.path, path.substring(at + marker.length));
    return await File(moved).exists() ? moved : null;
  }

  /// Deletes one media file, tolerating a path that is already gone.
  Future<int> deleteFile(String? path) async {
    if (path == null) return 0;
    return _deleteQuietly(File(path));
  }

  Future<int> _deleteQuietly(File file) async {
    try {
      if (!await file.exists()) return 0;
      final size = await file.length();
      await file.delete();
      return size;
    } catch (e) {
      DebugLogger.log(_tag, 'could not remove ${file.path}: $e');
      return 0;
    }
  }

  Future<int> _dirBytes(Directory dir) async {
    var total = 0;
    try {
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is File) total += await _sizeOf(entity);
      }
    } catch (e) {
      DebugLogger.log(_tag, 'could not size ${dir.path}: $e');
    }
    return total;
  }

  Future<int> _sizeOf(File file) async {
    try {
      return await file.length();
    } catch (_) {
      return 0;
    }
  }

  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    const units = ['B', 'KB', 'MB', 'GB', 'TB'];
    var value = bytes.toDouble();
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    return '${value.toStringAsFixed(unit == 0 ? 0 : 1)} ${units[unit]}';
  }
}
