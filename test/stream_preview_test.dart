import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/models/queue_item.dart';
import 'package:mytube/services/core/network_policy.dart';
import 'package:mytube/services/queue/download_manager.dart';
import 'package:mytube/services/ytdlp/ytdlp_backend.dart';

/// A backend that resolves previews and never finishes a download, so an
/// item stays in the state these tests are about.
class _FakeBackend implements YtdlpBackend {
  _FakeBackend({this.previewFails = false});

  bool previewFails;
  var previewCalls = 0;

  /// Held open so nothing completes while a test is looking at it.
  final _stuck = Completer<YtdlpResult>();

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<String?> unavailableReason() async => null;

  @override
  Future<String?> installedVersion() async => '2026.01.01';

  @override
  Future<String> update() async => '';

  @override
  Future<PlaylistInfo> expand(String url) async => throw UnimplementedError();

  @override
  Future<Map<Resolution, String>> resolutions(String url) async => {};

  @override
  Future<StreamSource> resolveStream(String url, PlaybackMode mode) async {
    previewCalls++;
    // A real probe is a network round trip; the gap is what makes the
    // de-duplication test meaningful.
    await Future<void>.delayed(const Duration(milliseconds: 5));
    if (previewFails) throw const YtdlpException('no playable format');
    return StreamSource(
      url: 'https://cdn.example.com/${mode.name}.mp4',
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
  }) =>
      YtdlpDownload(done: _stuck.future, cancel: () async {});
}

const _url = 'https://www.youtube.com/watch?v=jNQXAC9IVRw';

Duration? _noRetries(int _) => null;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory support;

  setUp(() async {
    support = await Directory.systemTemp.createTemp('mytube_preview_test');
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

  Future<DownloadManager> queueWith(
    _FakeBackend backend, {
    required bool allowed,
  }) async {
    final queue = DownloadManager(
      backend,
      retryDelay: _noRetries,
      reachable: (_) async => true,
    )..previewAllowed = (() => allowed);
    addTearDown(queue.dispose);
    addTearDown(queue.clearAll);
    await queue.load();
    return queue;
  }

  group('ensurePreview', () {
    test('resolves a stream the item can be started from', () async {
      final backend = _FakeBackend();
      final queue = await queueWith(backend, allowed: true);

      final result = await queue.add(_url);
      await queue.ensurePreview(result.item!.id);

      final item = queue.items.single;
      expect(item.canPreview, isTrue);
      expect(item.canStartNow, isTrue);
      expect(item.preview!.headers['User-Agent'], 'test');
    });

    test('spends nothing when the setting or the connection says no',
        () async {
      // The gate has to stop the round trip, not just the playback: a
      // probe on mobile data is still data.
      final backend = _FakeBackend();
      final queue = await queueWith(backend, allowed: false);

      final result = await queue.add(_url);
      await queue.ensurePreview(result.item!.id);

      expect(backend.previewCalls, 0);
      expect(queue.items.single.canPreview, isFalse);
    });

    test('two callers asking at once share one round trip', () async {
      final backend = _FakeBackend();
      final queue = await queueWith(backend, allowed: true);
      final result = await queue.add(_url);
      final id = result.item!.id;
      // The pump resolves one for the item it starts downloading, so
      // count from here rather than from zero.
      final before = backend.previewCalls;

      await Future.wait([queue.ensurePreview(id), queue.ensurePreview(id)]);

      expect(backend.previewCalls - before, lessThanOrEqualTo(1));
    });

    test('a resolved preview is not resolved again', () async {
      final backend = _FakeBackend();
      final queue = await queueWith(backend, allowed: true);
      final result = await queue.add(_url);
      final id = result.item!.id;

      await queue.ensurePreview(id);
      final after = backend.previewCalls;
      await queue.ensurePreview(id);

      expect(backend.previewCalls, after);
    });

    test('a failed probe costs the preview and nothing else', () async {
      // Failing to preview is not an error anyone needs to see: the
      // download behind it is still the real answer.
      final backend = _FakeBackend(previewFails: true);
      final queue = await queueWith(backend, allowed: true);

      final result = await queue.add(_url);
      await queue.ensurePreview(result.item!.id);

      final item = queue.items.single;
      expect(item.canPreview, isFalse);
      expect(item.error, isNull);
      expect(item.state, isNot(ItemState.failed));
    });

    test('switching mode throws the preview away', () async {
      // It was resolved against the streams the old mode asked for, so
      // it is the wrong media now — an audio preview for an item the
      // user just asked to see.
      final backend = _FakeBackend();
      final queue = await queueWith(backend, allowed: true);
      final result = await queue.add(_url);
      final id = result.item!.id;
      await queue.ensurePreview(id);
      expect(queue.items.single.canPreview, isTrue);

      await queue.setMode(id, PlaybackMode.audio);

      expect(queue.items.single.canPreview, isFalse);
    });
  });

  group('a stream the CDN will not serve', () {
    test('is still offered — the watchdog, not a pre-flight, is the guard',
        () async {
      // A pre-flight fetch used to gate this, and it was removed. It sat
      // on the critical path, and a false negative — an edge that
      // refuses a bare range request but serves the player perfectly
      // well — turned the whole feature off silently. Offering it costs
      // at worst the wait the user would have had anyway, because the
      // player writes off a silent stream and takes the file instead.
      final backend = _FakeBackend();
      final queue = DownloadManager(
        backend,
        retryDelay: _noRetries,
        reachable: (_) async => false,
      )..previewAllowed = (() => true);
      addTearDown(queue.dispose);
      addTearDown(queue.clearAll);
      await queue.load();

      final result = await queue.add(_url);
      await queue.ensurePreview(result.item!.id);

      final item = queue.items.single;
      expect(backend.previewCalls, greaterThan(0), reason: 'it did probe');
      expect(item.canPreview, isTrue, reason: 'and offered what it found');
      expect(item.canStartNow, isTrue);
      // Never the user's problem either way: the download carries on.
      expect(item.error, isNull);
    });
  });

  group('canPreview', () {
    test('a stale URL is not offered — signed links expire', () {
      final item = QueueItem(
        id: 'a',
        url: _url,
        title: 'a',
        addedAt: DateTime(2026),
      )..preview = StreamPreview(
          url: 'https://cdn.example.com/old.mp4',
          headers: const {},
          at: DateTime.now().subtract(const Duration(hours: 9)),
        );

      expect(item.canPreview, isFalse);
      expect(item.canStartNow, isFalse);
    });

    test('the file always wins over a stream', () {
      final item = QueueItem(
        id: 'a',
        url: _url,
        title: 'a',
        addedAt: DateTime(2026),
        state: ItemState.ready,
        filePath: '/tmp/a.mp4',
      )..preview = StreamPreview(
          url: 'https://cdn.example.com/a.mp4',
          headers: const {},
        );

      expect(item.canPreview, isFalse);
      expect(item.isPlayable, isTrue);
    });
  });

  group('the streaming gate', () {
    test('off never streams, always always does', () {
      for (final unmetered in [true, false]) {
        expect(NetworkStatus.permits(StreamPolicy.off, unmetered: unmetered),
            isFalse);
        expect(NetworkStatus.permits(StreamPolicy.always, unmetered: unmetered),
            isTrue);
      }
    });

    test('Wi-Fi only follows the connection', () {
      expect(NetworkStatus.permits(StreamPolicy.wifiOnly, unmetered: true),
          isTrue);
      expect(NetworkStatus.permits(StreamPolicy.wifiOnly, unmetered: false),
          isFalse);
    });

    test('only a mobile-only connection counts as metered', () {
      expect(NetworkStatus.unmeteredFrom([ConnectivityResult.mobile]), isFalse);
      expect(NetworkStatus.unmeteredFrom([ConnectivityResult.wifi]), isTrue);
      // A phone reports both while handing over; treating that as metered
      // would cut a stream off mid-handover for no reason.
      expect(
        NetworkStatus.unmeteredFrom(
            [ConnectivityResult.wifi, ConnectivityResult.mobile]),
        isTrue,
      );
      // A platform with nothing to say must not disable the feature.
      expect(NetworkStatus.unmeteredFrom([]), isTrue);
    });

    test('Wi-Fi only is the shipped default', () {
      // Unknown or absent preference: the trade nobody can be surprised by.
      expect(StreamPolicy.fromName(null), StreamPolicy.wifiOnly);
      expect(StreamPolicy.fromName('nonsense'), StreamPolicy.wifiOnly);
      // The stored name is part of the file format.
      expect(StreamPolicy.fromName('always'), StreamPolicy.always);
    });
  });
}
