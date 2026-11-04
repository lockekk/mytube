import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/services/playback/sleep_log.dart';

void main() {
  late Directory dir;
  late File file;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('sleep_log');
    file = File('${dir.path}/sleep.log');
  });

  tearDown(() => dir.deleteSync(recursive: true));

  test('adds a dated line for each event, oldest first', () {
    SleepLog(file)
      ..add('timer set: end of this item')
      ..add('ended: 視頻 -> stopping for the sleep timer');
    final lines = file.readAsLinesSync();
    expect(lines, hasLength(2));
    expect(
      lines[0],
      matches(r'^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d timer set: end of this item$'),
    );
    expect(lines[1], endsWith('ended: 視頻 -> stopping for the sleep timer'));
  });

  test('carries on from what is already there', () {
    SleepLog(file).add('first');
    SleepLog(file).add('second');
    expect(file.readAsLinesSync(), hasLength(2));
  });

  test('stays under its limit, keeping the newest whole lines', () {
    final log = SleepLog(file, limit: 400);
    for (var i = 0; i < 100; i++) {
      log.add('event $i');
    }
    expect(file.lengthSync(), lessThanOrEqualTo(400));
    final lines = file.readAsLinesSync();
    expect(lines.last, endsWith('event 99'));
    for (final line in lines) {
      expect(line, matches(r'^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d event \d+$'));
    }
  });

  test('a place it cannot write to is not the caller\'s problem', () {
    final log = SleepLog(File('${dir.path}/missing/sleep.log'));
    expect(() => log.add('anything'), returnsNormally);
  });
}
