import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/models/queue_item.dart';
import 'package:mytube/services/queue/download_manager.dart';
import 'package:mytube/services/storage/storage_service.dart';
import 'package:mytube/services/ytdlp/ytdlp_backend.dart';

/// A backend that starts downloads that never finish, recording which
/// link each was for, or none at all when [available] is false.
class _FakeBackend implements YtdlpBackend {
  _FakeBackend();

  final bool available = false;
  final started = <String>[];

  @override
  Future<PlaylistInfo> expand(String url) async => throw UnimplementedError();

  @override
  Future<bool> isAvailable() async => available;

  @override
  Future<String?> unavailableReason() async => null;

  @override
  Future<String?> installedVersion() async => null;

  @override
  Future<String> update() async => '';

  @override
  Future<Map<Resolution, String>> resolutions(String url) async => {};

  @override
  Future<StreamSource> resolveStream(String url, PlaybackMode mode) async =>
      throw const YtdlpException('no streams here');

  @override
  YtdlpDownload start({
    required String url,
    required String directory,
    required PlaybackMode mode,
    required DownloadQuality quality,
    bool preferH264 = false,
    String? format,
    void Function(YtdlpProgress)? onProgress,
  }) {
    started.add(url);
    final done = Completer<YtdlpResult>();
    return YtdlpDownload(
      done: done.future,
      cancel: () async {
        if (!done.isCompleted) done.completeError(const YtdlpCancelled());
      },
    );
  }
}


Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 400 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(done(), isTrue);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory support;
  late String video;
  late String audio;

  setUp(() async {
    support = await Directory.systemTemp.createTemp('mytube_merge');
    StorageService.instance.forgetRoot();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => support.path,
    );
    final media = Directory('${support.path}/media')..createSync();
    video = (File('${media.path}/v.mp4')..writeAsStringSync('picture')).path;
    audio = (File('${media.path}/a.m4a')..writeAsStringSync('sound')).path;
    File('${support.path}/queue.json').writeAsStringSync(jsonEncode([
      {
        'id': 'x1',
        'url': 'https://www.youtube.com/watch?v=aaaaaaaaa01',
        'title': 'song',
        'state': 'ready',
        'filePath': video,
        'audioPath': audio,
        'durationSeconds': 19,
      },
    ]));
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    if (support.existsSync()) await support.delete(recursive: true);
  });

  Future<DownloadManager> loaded(
      Future<bool> Function(String, String, String, [int?])? merge) async {
    final queue = DownloadManager(_FakeBackend())..mergeFiles = merge;
    addTearDown(queue.dispose);
    await queue.load();
    return queue;
  }

  test('two files become one, and only the one is left', () async {
    final replaced = <String?>[];
    final asked = <int?>[];
    final queue = DownloadManager(_FakeBackend())
      ..mergeFiles = (v, a, out, [seconds]) async {
        asked.add(seconds);
        File(out).writeAsStringSync('picture+sound');
        return true;
      }
      ..onFileReplaced = (item) async => replaced.add(item.filePath);
    addTearDown(queue.dispose);
    await queue.load();

    final item = queue.items.single;
    await _until(() => item.audioPath == null && !File(video).existsSync());

    expect(item.filePath, endsWith('x1.merged.mp4'));
    expect(File(item.filePath!).readAsStringSync(), 'picture+sound');
    expect(item.fileSizeBytes, 'picture+sound'.length);
    expect(File(video).existsSync(), isFalse);
    expect(File(audio).existsSync(), isFalse);
    expect(replaced, [item.filePath], reason: 'the player moves onto it');
    expect(asked, [19], reason: 'the known length bounds the result');
    expect(Directory('${support.path}/media').listSync(), hasLength(1));
  });

  test('the player is told through onMerged when there is one', () async {
    final merged = <String?>[];
    final replaced = <String?>[];
    final queue = DownloadManager(_FakeBackend())
      ..mergeFiles = (v, a, out, [seconds]) async {
        File(out).writeAsStringSync('picture+sound');
        return true;
      }
      ..onFileReplaced = (item) async {
        replaced.add(item.filePath);
      }
      ..onMerged = (item) async {
        merged.add(item.filePath);
      };
    addTearDown(queue.dispose);
    await queue.load();
    final item = queue.items.single;
    await _until(() => item.audioPath == null && !File(video).existsSync());
    expect(merged, [item.filePath]);
    expect(replaced, isEmpty);
  });

  test('a merge that fails leaves the two files, and nothing else', () async {
    final queue = await loaded((v, a, out, [seconds]) async {
      File(out).writeAsStringSync('half');
      return false;
    });
    final item = queue.items.single;
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(item.filePath, video);
    expect(item.audioPath, audio);
    expect(File(video).existsSync(), isTrue);
    expect(File(audio).existsSync(), isTrue);
    expect(Directory('${support.path}/media').listSync(), hasLength(2));
  });

  test('an item removed while it merges leaves no file behind', () async {
    final started = Completer<void>();
    final finish = Completer<void>();
    final queue = await loaded((v, a, out, [seconds]) async {
      started.complete();
      await finish.future;
      File(out).writeAsStringSync('picture+sound');
      return true;
    });
    await started.future;
    await queue.remove('x1');
    finish.complete();
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(Directory('${support.path}/media').listSync(), isEmpty);
  });

  test('a half-written merge from a closed app is cleared on launch',
      () async {
    final stale = File('${support.path}/media/x1.merging.mp4')
      ..writeAsStringSync('half');
    await loaded(null);
    expect(stale.existsSync(), isFalse);
    expect(File(video).existsSync(), isTrue);
  });

  test('where nothing merges, two files are left alone', () async {
    final queue = await loaded(null);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(queue.items.single.audioPath, audio);
  });
}
