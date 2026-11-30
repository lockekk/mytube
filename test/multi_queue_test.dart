import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/models/media_queue.dart';
import 'package:mytube/models/queue_item.dart';
import 'package:mytube/services/queue/download_manager.dart';
import 'package:mytube/services/ytdlp/ytdlp_backend.dart';

/// A backend that starts downloads that never finish, recording which
/// link each was for, or none at all when [available] is false.
class _FakeBackend implements YtdlpBackend {
  _FakeBackend({this.available = false});

  final bool available;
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

String _url(String id) => 'https://www.youtube.com/watch?v=$id';

List<String> _ids(List<QueueItem> items) =>
    [for (final i in items) i.url.substring(i.url.length - 3)];

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(done(), isTrue);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory support;

  setUp(() async {
    support = await Directory.systemTemp.createTemp('mytube_multi_queue');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => support.path,
    );
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    if (support.existsSync()) await support.delete(recursive: true);
  });

  Future<DownloadManager> loaded([_FakeBackend? backend]) async {
    final queue = DownloadManager(backend ?? _FakeBackend());
    addTearDown(queue.dispose);
    await queue.load();
    return queue;
  }

  test('starts with only the default queue, showing it', () async {
    final queue = await loaded();
    expect(queue.queues.map((q) => q.id), [MediaQueue.defaultId]);
    expect(queue.activeQueueId, MediaQueue.defaultId);
  });

  test('a link goes into the queue on screen, and only that one', () async {
    final queue = await loaded();
    await queue.add(_url('aaaaaaaaa01'));
    final music = queue.createQueue('Music');
    queue.selectQueue(music.id);
    await queue.add(_url('aaaaaaaaa02'));

    expect(_ids(queue.itemsOf(MediaQueue.defaultId)), ['a01']);
    expect(_ids(queue.itemsOf(music.id)), ['a02']);
    expect(_ids(queue.activeItems), ['a02']);
    expect(queue.items, hasLength(2), reason: 'items is every queue');
  });

  test('a link already in another queue is a duplicate, and says where',
      () async {
    final queue = await loaded();
    await queue.add(_url('aaaaaaaaa01'));
    final music = queue.createQueue('Music');
    queue.selectQueue(music.id);

    final again = await queue.add(_url('aaaaaaaaa01'));

    expect(again.outcome, AddOutcome.duplicate);
    expect(again.item?.queueId, MediaQueue.defaultId);
    expect(queue.itemsOf(music.id), isEmpty);
  });

  test('a link is put after the one playing only in the queue playing',
      () async {
    final queue = await loaded();
    await queue.add(_url('aaaaaaaaa01'));
    await queue.add(_url('aaaaaaaaa02'));
    // Newest first: a02, a01. Playing a02.
    queue.nowPlayingId = queue.itemsOf(MediaQueue.defaultId).first.id;
    final music = queue.createQueue('Music');
    await queue.add(_url('aaaaaaaaa03'), queueId: music.id);
    await queue.add(_url('aaaaaaaaa04'), queueId: music.id);
    await queue.add(_url('aaaaaaaaa05'));

    expect(_ids(queue.itemsOf(MediaQueue.defaultId)), ['a02', 'a05', 'a01']);
    // Nothing of Music's is playing, so each new one goes to its top.
    expect(_ids(queue.itemsOf(music.id)), ['a04', 'a03']);
  });

  test('moving a video carries it, and only it, to the other queue', () async {
    final queue = await loaded();
    for (final id in ['01', '02', '03']) {
      await queue.add(_url('aaaaaaaaa$id'));
    }
    final music = queue.createQueue('Music');
    await queue.add(_url('aaaaaaaaa04'), queueId: music.id);
    final moving = queue.itemsOf(MediaQueue.defaultId)[1]; // a02
    moving.positionSeconds = 42;

    expect(queue.moveItem(moving.id, music.id), isTrue);

    expect(_ids(queue.itemsOf(MediaQueue.defaultId)), ['a03', 'a01']);
    expect(_ids(queue.itemsOf(music.id)), ['a04', 'a02'],
        reason: 'a move goes to the end');
    expect(queue.byId(moving.id)?.positionSeconds, 42);
    expect(queue.moveItem(moving.id, music.id), isFalse,
        reason: 'already there');
    expect(queue.moveItem(moving.id, 'nowhere'), isFalse);
  });

  test('moving to where a share goes puts it after the one playing there',
      () async {
    final queue = await loaded();
    final music = queue.createQueue('Music');
    await queue.add(_url('aaaaaaaaa01'), queueId: music.id);
    await queue.add(_url('aaaaaaaaa02'), queueId: music.id);
    queue.nowPlayingId = queue.itemsOf(music.id).last.id; // a01
    await queue.add(_url('aaaaaaaaa03'));

    queue.moveItem(queue.itemsOf(MediaQueue.defaultId).single.id, music.id,
        placement: QueuePlacement.afterPlaying);

    expect(_ids(queue.itemsOf(music.id)), ['a02', 'a01', 'a03']);
  });

  test('reordering one queue leaves the others as they were', () async {
    final queue = await loaded();
    await queue.add(_url('aaaaaaaaa01'));
    final music = queue.createQueue('Music');
    for (final id in ['02', '03', '04']) {
      await queue.add(_url('aaaaaaaaa$id'), queueId: music.id);
    }
    await queue.add(_url('aaaaaaaaa05'));
    // Default: a05, a01. Music: a04, a03, a02.

    queue.reorder(0, 2, queueId: music.id);

    expect(_ids(queue.itemsOf(music.id)), ['a03', 'a02', 'a04']);
    expect(_ids(queue.itemsOf(MediaQueue.defaultId)), ['a05', 'a01']);

    queue.selectQueue(music.id);
    queue.reorder(2, 0);
    expect(_ids(queue.itemsOf(music.id)), ['a04', 'a03', 'a02'],
        reason: 'no queue named is the one on screen');
  });

  test('deleting a queue can keep its videos in the default one', () async {
    final queue = await loaded();
    await queue.add(_url('aaaaaaaaa01'));
    final music = queue.createQueue('Music');
    queue.selectQueue(music.id);
    await queue.add(_url('aaaaaaaaa02'));
    await queue.add(_url('aaaaaaaaa03'));

    await queue.deleteQueue(music.id, keepItems: true);

    expect(queue.queueById(music.id), isNull);
    expect(queue.activeQueueId, MediaQueue.defaultId,
        reason: 'the queue on screen went, so the default shows');
    expect(_ids(queue.itemsOf(MediaQueue.defaultId)), ['a01', 'a03', 'a02']);
  });

  test('deleting a queue with its videos removes them and their files',
      () async {
    final queue = await loaded();
    await queue.add(_url('aaaaaaaaa01'));
    final music = queue.createQueue('Music');
    await queue.add(_url('aaaaaaaaa02'), queueId: music.id);
    final file = File('${support.path}/a02.mp4')..writeAsStringSync('x');
    queue.itemsOf(music.id).single
      ..state = ItemState.ready
      ..filePath = file.path;

    await queue.deleteQueue(music.id, keepItems: false);

    expect(_ids(queue.items), ['a01']);
    expect(file.existsSync(), isFalse);
  });

  test('the default queue cannot be deleted', () async {
    final queue = await loaded();
    await queue.add(_url('aaaaaaaaa01'));
    await queue.deleteQueue(MediaQueue.defaultId, keepItems: false);
    expect(queue.queues, hasLength(1));
    expect(queue.items, hasLength(1));
  });

  test('replacing a queue from a scan empties only that queue', () async {
    final queue = await loaded();
    await queue.add(_url('aaaaaaaaa01'));
    final music = queue.createQueue('Music');
    await queue.add(_url('aaaaaaaaa02'), queueId: music.id);

    await queue.addAll(
      [PlaylistEntry(url: _url('aaaaaaaaa03'), title: '')],
      placement: QueuePlacement.replace,
      queueId: music.id,
    );

    expect(_ids(queue.itemsOf(music.id)), ['a03']);
    expect(_ids(queue.itemsOf(MediaQueue.defaultId)), ['a01']);
  });

  test('removeAll takes several at once and leaves the rest', () async {
    final queue = await loaded();
    for (final id in ['01', '02', '03']) {
      await queue.add(_url('aaaaaaaaa$id'));
    }
    final rows = queue.items;
    final removed = await queue.removeAll([rows[0].id, rows[2].id, 'gone']);
    expect(removed, 2);
    expect(_ids(queue.items), ['a02']);
  });

  test('queues, names, the one on screen and played marks survive a relaunch',
      () async {
    final first = await loaded();
    await first.add(_url('aaaaaaaaa01'));
    final music = first.createQueue('Music');
    first.renameQueue(MediaQueue.defaultId, 'Watch later');
    first.selectQueue(music.id);
    await first.add(_url('aaaaaaaaa02'));
    first.markPlayed(first.itemsOf(music.id).single.id);
    await first.flush();

    final second = await loaded();
    expect(second.queues.map((q) => q.name), ['Watch later', 'Music']);
    expect(second.activeQueueId, music.id);
    expect(_ids(second.itemsOf(music.id)), ['a02']);
    expect(second.itemsOf(music.id).single.played, isTrue);
    expect(_ids(second.itemsOf(MediaQueue.defaultId)), ['a01']);
  });

  test('a queue file from before there were queues reads as the default',
      () async {
    File('${support.path}/queue.json').writeAsStringSync(jsonEncode([
      {'id': 'x1', 'url': _url('aaaaaaaaa01'), 'title': 'One'},
      {'id': 'x2', 'url': _url('aaaaaaaaa02'), 'title': 'Two'},
    ]));

    final queue = await loaded();

    expect(queue.queues, hasLength(1));
    expect(_ids(queue.activeItems), ['a01', 'a02']);
  });

  test('a video naming a queue the names file lost gets that queue back',
      () async {
    // What a crash between the two writes, or a names file that will not
    // parse, leaves: videos naming queues nothing lists.
    File('${support.path}/queue.json').writeAsStringSync(jsonEncode([
      {'id': 'x1', 'url': _url('aaaaaaaaa01'), 'queueId': 'qlost'},
      {'id': 'x2', 'url': _url('aaaaaaaaa02'), 'queueId': 'default'},
    ]));
    File('${support.path}/queues.json').writeAsStringSync('{"act');

    final queue = await loaded();

    expect(queue.queues.map((q) => q.id), [MediaQueue.defaultId, 'qlost']);
    expect(queue.queueById('qlost')?.name, isNull);
    expect(_ids(queue.itemsOf('qlost')), ['a01']);
    expect(_ids(queue.itemsOf(MediaQueue.defaultId)), ['a02']);
  });

  test('saving leaves both files whole and no temp file behind', () async {
    final queue = await loaded();
    final music = queue.createQueue('Music');
    await queue.add(_url('aaaaaaaaa01'), queueId: music.id);
    // Two at once, as the debounce and a deliberate change can be.
    await Future.wait([queue.save(), queue.save()]);

    expect(
        jsonDecode(File('${support.path}/queues.json').readAsStringSync())
            ['queues'],
        hasLength(2));
    expect(support.listSync().where((f) => f.path.endsWith('.tmp')), isEmpty);
  });

  test('a link added while its queue is being deleted lands in another',
      () async {
    final backend = _FakeBackend(available: true);
    final queue = await loaded(backend);
    final music = queue.createQueue('Music');
    queue.selectQueue(music.id);
    await queue.add(_url('aaaaaaaaa01'));
    await _until(() => backend.started.isNotEmpty);

    // Deleting waits on the download being cancelled; a share lands then.
    final deleting = queue.deleteQueue(music.id, keepItems: false);
    final shared = await queue.add(_url('aaaaaaaaa02'));
    await deleting;

    expect(shared.outcome, AddOutcome.added);
    expect(queue.queueById(shared.item!.queueId), isNotNull,
        reason: 'in a queue that exists');
    expect(_ids(queue.itemsOf(MediaQueue.defaultId)), ['a02']);
  });

  test('a link queued for a queue deleted since goes to the one on screen',
      () async {
    final queue = await loaded();
    final music = queue.createQueue('Music');
    await queue.deleteQueue(music.id, keepItems: true);

    final result = await queue.add(_url('aaaaaaaaa01'), queueId: music.id);

    expect(result.item?.queueId, MediaQueue.defaultId);
  });

  test('replacing a queue brings over its videos from other queues',
      () async {
    final queue = await loaded();
    final music = queue.createQueue('Music');
    await queue.add(_url('aaaaaaaaa01'), queueId: music.id);
    await queue.add(_url('aaaaaaaaa02'));

    final result = await queue.addAll(
      [
        PlaylistEntry(url: _url('aaaaaaaaa01'), title: ''),
        PlaylistEntry(url: _url('aaaaaaaaa02'), title: ''),
      ],
      placement: QueuePlacement.replace,
      queueId: music.id,
    );

    expect(_ids(queue.itemsOf(music.id)), ['a01', 'a02']);
    expect(queue.itemsOf(MediaQueue.defaultId), isEmpty);
    expect(result.duplicates, 0);
  });

  test('the queue file stays a plain list an older build can read', () async {
    final queue = await loaded();
    final music = queue.createQueue('Music');
    await queue.add(_url('aaaaaaaaa01'), queueId: music.id);
    await queue.flush();

    final raw = jsonDecode(File('${support.path}/queue.json').readAsStringSync());
    expect(raw, isA<List<dynamic>>());
    expect((raw as List).single['queueId'], music.id);
  });

  test('downloads the queue playing first, then the one on screen', () async {
    final backend = _FakeBackend(available: true);
    final queue = DownloadManager(backend);
    addTearDown(queue.dispose);
    // Built before the load, so the pump has nothing to start early.
    File('${support.path}/queue.json').writeAsStringSync(jsonEncode([
      {'id': 'd1', 'url': _url('aaaaaaaaa01'), 'queueId': 'default'},
      {'id': 'm1', 'url': _url('aaaaaaaaa02'), 'queueId': 'qmusic'},
      {'id': 'l1', 'url': _url('aaaaaaaaa03'), 'queueId': 'qlater'},
    ]));
    File('${support.path}/queues.json').writeAsStringSync(jsonEncode({
      'active': 'qlater',
      'queues': [
        {'id': 'default'},
        {'id': 'qmusic', 'name': 'Music'},
        {'id': 'qlater', 'name': 'Later'},
      ],
    }));
    queue.nowPlayingId = 'm1';

    await queue.load();
    await _until(() => backend.started.isNotEmpty);
    expect(backend.started.single, _url('aaaaaaaaa02'),
        reason: 'the queue playing comes first');

    // The one in flight is taken away; next is the queue on screen.
    await queue.removeAll(['m1']);
    await _until(() => backend.started.length == 2);
    expect(backend.started.last, _url('aaaaaaaaa03'));
  });
}
