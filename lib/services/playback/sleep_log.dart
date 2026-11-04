import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/debug_logger.dart';

/// A short record of what the sleep timer was told and what became of
/// each item that finished.
///
/// The timer lives only in memory and a release build logs nothing, so
/// when a night goes wrong the morning has no way to say which option
/// was set, or whether one was at all. This is that answer, and nothing
/// more: a few lines a day, cut back to the newest half at [limit].
///
/// On Android it sits in the app's folder on shared storage, which adb
/// can read without the app being debuggable:
/// `adb shell cat /sdcard/Android/data/com.mytube.app/files/sleep.log`
class SleepLog {
  SleepLog(this._file, {this.limit = 64 * 1024});

  static const _tag = 'SleepLog';

  final File _file;

  /// Size in bytes past which the older half is dropped.
  final int limit;

  /// Null where there is no sleep timer, or nowhere to write. Never
  /// worth stopping the app for.
  static Future<SleepLog?> open() async {
    try {
      final dir = Platform.isAndroid
          ? await getExternalStorageDirectory()
          : Platform.isIOS
          ? await getApplicationSupportDirectory()
          : null;
      return dir == null ? null : SleepLog(File(p.join(dir.path, 'sleep.log')));
    } catch (e) {
      DebugLogger.log(_tag, 'no sleep log: $e');
      return null;
    }
  }

  /// Written at once and synchronously: these are rare, and the moment
  /// worth recording can be the last before the process goes.
  void add(String event) {
    try {
      final stamp = DateTime.now().toString().substring(0, 19);
      _file.writeAsStringSync('$stamp $event\n', mode: FileMode.append);
      if (_file.lengthSync() > limit) _trim();
    } catch (e) {
      DebugLogger.log(_tag, 'could not write: $e');
    }
  }

  /// Keeps the newest half, from the start of a line.
  void _trim() {
    final text = _file.readAsStringSync();
    final from = text.indexOf('\n', text.length ~/ 2);
    _file.writeAsStringSync(text.substring(from + 1));
  }
}
