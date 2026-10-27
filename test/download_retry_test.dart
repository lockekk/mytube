import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/models/queue_item.dart';
import 'package:mytube/services/queue/download_manager.dart';
import 'package:mytube/services/ytdlp/ytdlp_backend.dart';

/// A backend whose downloads fail a set number of times before working.
class _FakeBackend implements YtdlpBackend {
  _FakeBackend({this.failures = 999});

  /// How many download attempts fail before one succeeds.
  int failures;

  var downloadCalls = 0;
  var previewCalls = 0;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<String?> unavailableReason() async => null;

  @override
  Future<String?> installedVersion() async => '2026.01.01';

  @override
  Future<String> update() async => '';

  @override
  Future<PlaylistInfo> expand(String url) async =>
      throw UnimplementedError();

  @override
  Future<Map<Resolution, String>> resolutions(String url) async => {};

  @override
  Future<StreamSource> resolveStream(String url, PlaybackMode mode) async {
    previewCalls++;
    return StreamSource(
      url: 'https://cdn.example.com/preview.mp4',
      headers: const {'User-Agent': 'test'},
    );
  }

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
    downloadCalls++;
    if (downloadCalls <= failures) {
      return YtdlpDownload(
        done: Future.error(const YtdlpException('network blipped')),
        cancel: () async {},
      );
    }
    final path = '$directory/done.mp4';
    return YtdlpDownload(
      done: Future(() async {
        await File(path).writeAsString('media');
        return YtdlpResult(filePath: path, title: 'Done', fileSizeBytes: 5);
      }),
      cancel: () async {},
    );
  }
}

/// Instant retries, so a schedule measured in seconds can be exercised
/// in a test. The *shape* is what matters here — three attempts and then
/// the user's turn — and that is unchanged.
Duration? _fast(int retriesSoFar) =>
    retriesSoFar < 3 ? Duration.zero : null;

const _url = 'https://www.youtube.com/watch?v=jNQXAC9IVRw';

/// Waits until every row has reached a state it will not leave on its
/// own — ready, or failed with its retries spent.
///
/// Deliberately not "nothing is downloading": between a retry firing and
/// the next attempt starting, an item sits queued for a moment, and a
/// check that read that as finished would pass this file for the wrong
/// reason.
Future<void> _settle(DownloadManager queue) async {
  for (var i = 0; i < 500; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 1));
    final settled = queue.items.every((it) =>
        it.state == ItemState.ready || it.state == ItemState.failed);
    if (settled) return;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory support;

  setUp(() async {
    support = await Directory.systemTemp.createTemp('mytube_retry_test');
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

  Future<DownloadManager> queueWith(_FakeBackend backend) async {
    final queue = DownloadManager(
      backend,
      retryDelay: _fast,
      reachable: (_) async => true,
    )..previewAllowed = (() => true);
    addTearDown(queue.dispose);
    await queue.load();
    return queue;
  }

  group('automatic retry', () {
    test('a transient failure is retried without troubling the user',
        () async {
      // Fails once, then works: the user should never see a failed row.
      final backend = _FakeBackend(failures: 1);
      final queue = await queueWith(backend);

      await queue.add(_url);
      await _settle(queue);

      expect(queue.items.single.state, ItemState.ready);
      expect(backend.downloadCalls, 2);
    });

    test('three retries are spent before the failure becomes the user\'s',
        () async {
      final backend = _FakeBackend();
      final queue = await queueWith(backend);

      await queue.add(_url);
      await _settle(queue);

      final item = queue.items.single;
      expect(item.state, ItemState.failed);
      expect(item.error, contains('network blipped'));
      // The first attempt plus three retries.
      expect(backend.downloadCalls, 4);
    });

    test('a retrying row is not a failed one', () async {
      // Between attempts the row must not look like it needs a tap: that
      // is the difference between the app working and the app stuck.
      final backend = _FakeBackend();
      // Never fires, so the item is caught mid-wait.
      final queue = DownloadManager(
        backend,
        retryDelay: (_) => const Duration(minutes: 5),
        reachable: (_) async => true,
      )..previewAllowed = (() => true);
      addTearDown(queue.dispose);
      addTearDown(queue.clearAll);
      await queue.load();

      await queue.add(_url);
      for (var i = 0; i < 50; i++) {
        await Future<void>.delayed(Duration.zero);
        if (queue.items.single.state == ItemState.retrying) break;
      }

      final item = queue.items.single;
      expect(item.state, ItemState.retrying);
      expect(item.retries, 1);
    });

    test('a manual retry buys another full round', () async {
      // Otherwise the button would land on an exhausted counter and fail
      // again immediately, which is a button that does nothing.
      final backend = _FakeBackend();
      final queue = await queueWith(backend);

      await queue.add(_url);
      await _settle(queue);
      expect(queue.items.single.state, ItemState.failed);
      expect(backend.downloadCalls, 4);

      await queue.retry(queue.items.single.id);
      await _settle(queue);

      expect(backend.downloadCalls, 8, reason: 'one attempt plus three more');
      expect(queue.items.single.state, ItemState.failed);
    });

    test('switching mode on a retrying row does not strand it', () async {
      // The wait belongs to the old mode's download, so it is cancelled —
      // and the row has to be put back in the queue, or it would sit in
      // "Retrying…" with no timer left to move it on.
      final backend = _FakeBackend();
      final queue = DownloadManager(
        backend,
        retryDelay: (_) => const Duration(minutes: 5),
        reachable: (_) async => true,
      )..previewAllowed = (() => true);
      addTearDown(queue.dispose);
      addTearDown(queue.clearAll);
      await queue.load();

      await queue.add(_url);
      for (var i = 0; i < 50; i++) {
        await Future<void>.delayed(Duration.zero);
        if (queue.items.single.state == ItemState.retrying) break;
      }
      expect(queue.items.single.state, ItemState.retrying);

      await queue.setMode(queue.items.single.id, PlaybackMode.audio);

      expect(queue.items.single.state, isNot(ItemState.retrying));
      expect(queue.items.single.retries, 0);
    });

    test('a pending retry dies with the item it belongs to', () async {
      final backend = _FakeBackend();
      final queue = DownloadManager(
        backend,
        retryDelay: (_) => const Duration(milliseconds: 30),
        reachable: (_) async => true,
      )..previewAllowed = (() => true);
      addTearDown(queue.dispose);
      await queue.load();

      await queue.add(_url);
      for (var i = 0; i < 50; i++) {
        await Future<void>.delayed(Duration.zero);
        if (queue.items.single.state == ItemState.retrying) break;
      }
      final id = queue.items.single.id;
      await queue.remove(id);

      // Long enough for the timer to have fired had it survived.
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(queue.items, isEmpty, reason: 'a stale timer must not re-queue');
    });
  });

  group('a retrying item on disk', () {
    test('is written as queued, not as a wait nobody is watching', () {
      final item = QueueItem(
        id: 'a',
        url: _url,
        title: 'a',
        addedAt: DateTime(2026),
        state: ItemState.retrying,
        retries: 2,
      );

      final restored = QueueItem.fromJson(item.toJson());
      expect(restored.state, ItemState.queued);
      // A fresh launch is a fresh chance; carrying the count across would
      // deny the first failure of the session its automatic attempts.
      expect(restored.retries, 0);
    });
  });
}
