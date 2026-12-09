import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/models/queue_item.dart';
import 'package:mytube/services/share/file_share.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('mytube_share'));
  tearDown(() => dir.deleteSync(recursive: true));

  String make(String name) =>
      (File('${dir.path}/$name')..writeAsStringSync('x')).path;

  QueueItem item({
    ItemState state = ItemState.ready,
    String? filePath,
    String? audioPath,
  }) =>
      QueueItem(
        id: 'id1',
        url: 'https://youtu.be/aaaaaaaaaaa',
        title: 'song',
        addedAt: DateTime(2026),
        state: state,
        filePath: filePath,
        audioPath: audioPath,
      );

  test('a finished download with its file can be shared', () {
    expect(FileShare.canShare(item(filePath: make('x.mp4'))), isTrue);
  });

  test('nothing to share until the download is finished', () {
    final path = make('x.mp4');
    expect(FileShare.canShare(item(state: ItemState.queued, filePath: path)),
        isFalse);
    expect(FileShare.canShare(item()), isFalse);
  });

  test('a file that is gone is not offered', () {
    final path = make('x.mp4');
    File(path).deleteSync();
    expect(FileShare.canShare(item(filePath: path)), isFalse);
  });

  test('a video still in two files is not shared: it would be silent', () {
    final two = item(filePath: make('v.mp4'), audioPath: make('a.m4a'));
    expect(FileShare.canShare(two), isFalse);
  });

  test('the type follows the extension', () {
    expect(FileShare.mimeOf('/a/b.MP4'), 'video/mp4');
    expect(FileShare.mimeOf('/a/b.m4a'), 'audio/mp4');
    expect(FileShare.mimeOf('/a/b.xyz'), 'application/octet-stream');
  });
}
