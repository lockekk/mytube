import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/models/queue_item.dart';
import 'package:mytube/services/queue/download_manager.dart';
import 'package:mytube/services/ytdlp/ytdlp_backend.dart';

/// A backend that only answers [expand]. The manager is never loaded in
/// these tests, so its pump is inert and nothing is ever downloaded.
class _FakeBackend implements YtdlpBackend {
  _FakeBackend({this.info, this.failure});

  final PlaylistInfo? info;
  final String? failure;
  var expandCalls = 0;

  @override
  Future<PlaylistInfo> expand(String url) async {
    expandCalls++;
    final reason = failure;
    if (reason != null) throw YtdlpException(reason);
    return info!;
  }

  @override
  Future<bool> isAvailable() async => false;

  @override
  Future<String?> unavailableReason() async => 'fake';

  @override
  Future<String?> installedVersion() async => null;

  @override
  Future<String> update() async => '';

  @override
  Future<Map<Resolution, String>> resolutions(String url) async => {};

  @override
  Future<StreamSource> resolveStream(String url, PlaybackMode mode) async =>
      throw UnimplementedError();

  @override
  YtdlpDownload start({
    required String url,
    required String directory,
    required PlaybackMode mode,
    required DownloadQuality quality,
    bool preferH264 = false,
    String? format,
    void Function(YtdlpProgress)? onProgress,
  }) =>
      throw UnimplementedError();
}

PlaylistEntry entry(String id, {String? title, int? seconds}) => PlaylistEntry(
      url: 'https://www.youtube.com/watch?v=$id',
      title: title ?? 'Video $id',
      videoId: id,
      durationSeconds: seconds,
    );

PlaylistInfo playlist(List<PlaylistEntry> entries, {bool truncated = false}) =>
    PlaylistInfo(
      title: 'Sunday Mix',
      entries: entries,
      truncated: truncated,
    );

const _videoUrl = 'https://www.youtube.com/watch?v=jNQXAC9IVRw';
const _playlistUrl = 'https://www.youtube.com/playlist?list=PLbpi6ZahtOH4Ln';

void main() {
  // The queue saves itself on a debounce, and that reaches path_provider.
  // Pointing it at a temp directory keeps the save real but harmless;
  // without it every test prints a binding failure that would hide a
  // genuine one.
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory support;

  setUp(() async {
    support = await Directory.systemTemp.createTemp('mytube_queue_test');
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

  group('add', () {
    test('a plain video is queued without a probe', () async {
      final backend = _FakeBackend();
      final queue = DownloadManager(backend);
      addTearDown(queue.dispose);

      final result = await queue.add(_videoUrl);

      expect(result.outcome, AddOutcome.added);
      expect(backend.expandCalls, 0, reason: 'a video needs no round trip');
      expect(queue.items, hasLength(1));
    });

    test('a shared start time is where the new item starts', () async {
      final queue = DownloadManager(_FakeBackend());
      addTearDown(queue.dispose);

      final result = await queue.add(
          'Watch this https://youtu.be/jNQXAC9IVRw?si=abc&t=30');

      expect(result.outcome, AddOutcome.added);
      expect(result.startSeconds, 30);
      expect(result.item!.url, _videoUrl);
      expect(result.item!.resumeSeconds, 30);
    });

    test('shared again from a point, a queued item moves there', () async {
      final queue = DownloadManager(_FakeBackend());
      addTearDown(queue.dispose);
      final first = await queue.add(_videoUrl);
      queue.rememberPosition(first.item!.id, 5);

      final again = await queue.add('$_videoUrl&t=1m');

      expect(again.outcome, AddOutcome.duplicate);
      expect(again.startSeconds, 60);
      expect(queue.items.single.positionSeconds, 60);
    });

    test('shared again without one, it stays where it was left', () async {
      final queue = DownloadManager(_FakeBackend());
      addTearDown(queue.dispose);
      final first = await queue.add(_videoUrl);
      queue.rememberPosition(first.item!.id, 5);

      final again = await queue.add(_videoUrl);

      expect(again.startSeconds, isNull);
      expect(queue.items.single.positionSeconds, 5);
    });

    test('a playlist is expanded but nothing is queued yet', () async {
      final backend = _FakeBackend(
        info: playlist([entry('aaaaaaaaaaa'), entry('bbbbbbbbbbb')]),
      );
      final queue = DownloadManager(backend);
      addTearDown(queue.dispose);

      final result = await queue.add(_playlistUrl);

      expect(result.outcome, AddOutcome.playlist);
      expect(result.playlist?.entries, hasLength(2));
      // The whole point of the confirmation: the user has not said yes.
      expect(queue.items, isEmpty);
    });

    test('a channel is expanded the same way a playlist is', () async {
      final backend = _FakeBackend(info: playlist([entry('aaaaaaaaaaa'), entry('bbbbbbbbbbb')]));
      final queue = DownloadManager(backend);
      addTearDown(queue.dispose);

      final result = await queue.add('https://www.youtube.com/@veritasium');

      expect(result.outcome, AddOutcome.playlist);
      expect(backend.expandCalls, 1);
    });

    test('a playlist holding one video skips the question', () async {
      final backend = _FakeBackend(
        info: playlist([entry('jNQXAC9IVRw', title: 'Me at the zoo')]),
      );
      final queue = DownloadManager(backend);
      addTearDown(queue.dispose);

      final result = await queue.add(_playlistUrl);

      expect(result.outcome, AddOutcome.added);
      expect(queue.items.single.title, 'Me at the zoo');
    });

    test('expand: false takes a playlist link at face value', () async {
      final backend = _FakeBackend();
      final queue = DownloadManager(backend);
      addTearDown(queue.dispose);

      final result = await queue.add(_playlistUrl, expand: false);

      expect(result.outcome, AddOutcome.added);
      expect(backend.expandCalls, 0);
    });

    test('a probe failure is reported, not thrown', () async {
      final backend = _FakeBackend(failure: 'This playlist is private');
      final queue = DownloadManager(backend);
      addTearDown(queue.dispose);

      final result = await queue.add(_playlistUrl);

      expect(result.outcome, AddOutcome.failed);
      expect(result.message, 'This playlist is private.');
      expect(queue.items, isEmpty);
    });
  });

  group('addAll', () {
    test('keeps the playlist order rather than reversing it', () async {
      final queue = DownloadManager(_FakeBackend());
      addTearDown(queue.dispose);

      final result = await queue.addAll([
        entry('aaaaaaaaaaa'),
        entry('bbbbbbbbbbb'),
        entry('ccccccccccc'),
      ]);

      expect(result.added, hasLength(3));
      expect(
        queue.items.map((i) => i.videoId),
        ['aaaaaaaaaaa', 'bbbbbbbbbbb', 'ccccccccccc'],
      );
    });

    test('lands after the playhead, in order, without moving it', () async {
      final queue = DownloadManager(_FakeBackend());
      addTearDown(queue.dispose);

      final playing = (await queue.add(_videoUrl)).item!;
      queue.nowPlayingId = playing.id;

      await queue.addAll([entry('aaaaaaaaaaa'), entry('bbbbbbbbbbb')]);

      expect(queue.items.first.id, playing.id);
      expect(
        queue.items.skip(1).map((i) => i.videoId),
        ['aaaaaaaaaaa', 'bbbbbbbbbbb'],
      );
    });

    test('skips what the queue already holds', () async {
      final queue = DownloadManager(_FakeBackend());
      addTearDown(queue.dispose);
      await queue.add(_videoUrl);

      final result = await queue.addAll([
        entry('jNQXAC9IVRw'),
        entry('aaaaaaaaaaa'),
      ]);

      expect(result.added, hasLength(1));
      expect(result.duplicates, 1);
      expect(queue.items, hasLength(2));
    });

    test('a playlist listing the same video twice adds it once', () async {
      final queue = DownloadManager(_FakeBackend());
      addTearDown(queue.dispose);

      final result = await queue.addAll([
        entry('aaaaaaaaaaa'),
        entry('aaaaaaaaaaa'),
      ]);

      expect(result.added, hasLength(1));
      expect(result.duplicates, 1);
    });

    test('carries the listing metadata onto the rows', () async {
      final queue = DownloadManager(_FakeBackend());
      addTearDown(queue.dispose);

      await queue.addAll(
        [entry('aaaaaaaaaaa', title: 'Episode one', seconds: 212)],
        mode: PlaybackMode.audio,
      );

      final item = queue.items.single;
      expect(item.title, 'Episode one');
      expect(item.durationSeconds, 212);
      expect(item.mode, PlaybackMode.audio);
      // Not the bare URL: the row has to read as the video while it waits.
      expect(item.title, isNot(item.url));
    });
  });

  /// Where a batch lands. A playlist has only ever wanted one answer, but
  /// a queue scanned off another device can mean any of these.
  group('addAll placement', () {
    /// A queue holding one playing item and one after it.
    Future<DownloadManager> seeded() async {
      final queue = DownloadManager(_FakeBackend());
      final playing = (await queue.add(_videoUrl)).item!;
      queue.nowPlayingId = playing.id;
      await queue.addAll([entry('zzzzzzzzzzz')]);
      return queue;
    }

    test('head puts the run above everything, playhead included', () async {
      final queue = await seeded();
      addTearDown(queue.dispose);

      await queue.addAll(
        [entry('aaaaaaaaaaa'), entry('bbbbbbbbbbb')],
        placement: QueuePlacement.head,
      );

      expect(
        queue.items.map((i) => i.videoId),
        ['aaaaaaaaaaa', 'bbbbbbbbbbb', 'jNQXAC9IVRw', 'zzzzzzzzzzz'],
      );
    });

    test('end puts the run below everything', () async {
      final queue = await seeded();
      addTearDown(queue.dispose);

      await queue.addAll(
        [entry('aaaaaaaaaaa'), entry('bbbbbbbbbbb')],
        placement: QueuePlacement.end,
      );

      expect(
        queue.items.map((i) => i.videoId),
        ['jNQXAC9IVRw', 'zzzzzzzzzzz', 'aaaaaaaaaaa', 'bbbbbbbbbbb'],
      );
    });

    test('replace leaves the run as the whole queue', () async {
      final queue = await seeded();
      addTearDown(queue.dispose);

      await queue.addAll(
        [entry('aaaaaaaaaaa'), entry('bbbbbbbbbbb')],
        placement: QueuePlacement.replace,
      );

      expect(
        queue.items.map((i) => i.videoId),
        ['aaaaaaaaaaa', 'bbbbbbbbbbb'],
      );
    });

    test('replacing with an overlapping queue is not read as a duplicate',
        () async {
      // The case that made the clear have to happen before the duplicate
      // check: handing a device back its own queue, plus one. Checked
      // against the old list, every row would be a duplicate and the
      // replace would empty the queue and put nothing in it.
      final queue = await seeded();
      addTearDown(queue.dispose);

      final result = await queue.addAll(
        [entry('jNQXAC9IVRw'), entry('aaaaaaaaaaa')],
        placement: QueuePlacement.replace,
      );

      expect(result.added, hasLength(2));
      expect(result.duplicates, 0);
      expect(queue.items.map((i) => i.videoId),
          ['jNQXAC9IVRw', 'aaaaaaaaaaa']);
    });

    test('the default is still where a share goes', () async {
      final queue = await seeded();
      addTearDown(queue.dispose);

      await queue.addAll([entry('aaaaaaaaaaa')]);

      expect(
        queue.items.map((i) => i.videoId),
        ['jNQXAC9IVRw', 'aaaaaaaaaaa', 'zzzzzzzzzzz'],
      );
    });
  });
}
