import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/models/queue_item.dart';
import 'package:mytube/services/core/settings_service.dart';
import 'package:mytube/services/queue/download_manager.dart';
import 'package:mytube/services/ytdlp/ytdlp_backend.dart';
import 'package:path/path.dart' as path;

/// A backend whose downloads hang until the test lets them finish, so a
/// connection change can be aimed at a run that is genuinely still
/// going, and which records what each run was asked to fetch.
class _FakeBackend implements YtdlpBackend {
  final calls = <({PlaybackMode mode, DownloadQuality quality})>[];
  var cancels = 0;

  /// Lets whatever is in flight land, as a completed download would.
  final _pending = <void Function()>[];

  void finishInFlight() {
    for (final finish in List.of(_pending)) {
      finish();
    }
    _pending.clear();
  }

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
  Future<StreamSource> resolveStream(String url, PlaybackMode mode) async =>
      throw const YtdlpException('no previews in this test');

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
    calls.add((mode: mode, quality: quality));
    final call = calls.length;
    final file = '$directory/done-$call.mp4';
    final done = Completer<YtdlpResult>();
    _pending.add(() {
      if (done.isCompleted) return;
      File(file).writeAsStringSync('media');
      done.complete(
          YtdlpResult(filePath: file, title: 'Done $call', fileSizeBytes: 5));
    });
    return YtdlpDownload(
      done: done.future,
      cancel: () async {
        cancels++;
        if (!done.isCompleted) done.completeError(const YtdlpCancelled());
      },
    );
  }
}

const _url = 'https://www.youtube.com/watch?v=jNQXAC9IVRw';
const _other = 'https://www.youtube.com/watch?v=dQw4w9WgXcQ';

/// Lets every pending microtask and zero-length timer run, so "nothing
/// happened" can be asserted rather than merely not observed yet.
Future<void> _settle([int rounds = 40]) async {
  for (var i = 0; i < rounds; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// Spins until [ready] holds, or gives up so the failure reads as the
/// assertion that follows rather than as a timeout.
Future<void> _until(bool Function() ready) async {
  for (var i = 0; i < 500; i++) {
    if (ready()) return;
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory support;

  // One directory for the whole file, emptied between tests rather than
  // recreated: [StorageService] caches the media root it first resolved.
  setUpAll(() async {
    support = await Directory.systemTemp.createTemp('mytube_handover_test');
  });

  tearDownAll(() async {
    if (support.existsSync()) await support.delete(recursive: true);
  });

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => support.path,
    );
    final queueFile = File(path.join(support.path, 'queue.json'));
    if (queueFile.existsSync()) queueFile.deleteSync();
    final media = Directory(path.join(support.path, 'media'));
    if (media.existsSync()) {
      for (final entry in media.listSync()) {
        entry.deleteSync(recursive: true);
      }
    }
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
  });

  /// A loaded queue already armed with the Wi-Fi tier, which is what
  /// [AppServices] does before anything can be fetched.
  Future<DownloadManager> wifiQueue(_FakeBackend backend) async {
    final queue = DownloadManager(
      backend,
      retryDelay: (_) => null,
      reachable: (_) async => true,
    )..previewAllowed = (() => false);
    addTearDown(queue.dispose);
    await queue.applyDownloadChoice(DownloadChoice.best);
    await queue.load();
    return queue;
  }

  group('losing Wi-Fi mid-download', () {
    test('parks the run, then starts it again on the new tier', () async {
      final backend = _FakeBackend();
      final queue = await wifiQueue(backend);

      await queue.add(_url);
      await _until(() => queue.items.single.state == ItemState.downloading);
      expect(backend.calls.single.mode, PlaybackMode.video);
      expect(backend.calls.single.quality, DownloadQuality.best);

      // Wi-Fi drops. Mobile data is set to sound only.
      await queue.applyDownloadChoice(DownloadChoice.audioOnly);

      expect(backend.cancels, 1, reason: 'the run in flight is parked first');
      await _until(() => backend.calls.length == 2);
      expect(
        backend.calls.last.mode,
        PlaybackMode.audio,
        reason: 'the partial video is unusable, so it starts again as audio',
      );
      expect(queue.items.single.mode, PlaybackMode.audio);

      backend.finishInFlight();
      await _until(() => queue.items.single.state == ItemState.ready);
      expect(queue.items.single.audioOnlyFile, isTrue);
    });

    test('a file that already landed is kept, not fetched again', () async {
      // The one thing the handover must never do. A complete download is
      // paid for, and re-fetching it to honour a smaller tier spends more
      // than the tier will ever save.
      final backend = _FakeBackend();
      final queue = await wifiQueue(backend);

      await queue.add(_url);
      await _until(() => queue.items.single.state == ItemState.downloading);
      backend.finishInFlight();
      await _until(() => queue.items.single.state == ItemState.ready);
      final landed = queue.items.single.filePath;

      await queue.applyDownloadChoice(DownloadChoice.audioOnly);
      await _settle();

      expect(backend.calls, hasLength(1), reason: 'nothing is fetched again');
      expect(queue.items.single.filePath, landed);
      expect(queue.items.single.mode, PlaybackMode.video);
      expect(File(landed!).existsSync(), isTrue);
    });

    test('everything still waiting switches too', () async {
      final backend = _FakeBackend();
      final queue = await wifiQueue(backend);

      await queue.add(_url);
      await queue.add(_other);
      await _until(() => queue.items.first.state == ItemState.downloading);

      await queue.applyDownloadChoice(DownloadChoice.audioOnly);

      expect(
        queue.items.map((i) => i.mode),
        everyElement(PlaybackMode.audio),
        reason: 'a queue of ten videos would otherwise come down at full '
            'size on the metered connection',
      );
    });

    test('a mode chosen by hand is left alone', () async {
      final backend = _FakeBackend();
      final queue = await wifiQueue(backend);

      await queue.add(_url);
      await queue.add(_other);
      await _until(() => queue.items.first.state == ItemState.downloading);

      // The user asks for the picture on this one row.
      final pinned = queue.items.last;
      await queue.setMode(pinned.id, PlaybackMode.audio);
      await queue.setMode(pinned.id, PlaybackMode.video);

      await queue.applyDownloadChoice(DownloadChoice.audioOnly);

      expect(queue.items.first.mode, PlaybackMode.audio);
      expect(
        queue.byId(pinned.id)!.mode,
        PlaybackMode.video,
        reason: 'they have answered this question for this item themselves',
      );
    });

    test('a tier change with the same mode still re-fetches', () async {
      // Best video and 360p video are different streams; the bytes
      // already pulled are for the wrong one either way.
      final backend = _FakeBackend();
      final queue = await wifiQueue(backend);

      await queue.add(_url);
      await _until(() => queue.items.single.state == ItemState.downloading);

      await queue.applyDownloadChoice(DownloadChoice.p360);

      expect(backend.cancels, 1);
      await _until(() => backend.calls.length == 2);
      expect(backend.calls.last.quality, DownloadQuality.smallest);
      expect(backend.calls.last.mode, PlaybackMode.video);
    });

    test('a paused queue stays paused through the handover', () async {
      final backend = _FakeBackend();
      final queue = await wifiQueue(backend);

      await queue.add(_url);
      await _until(() => queue.items.single.state == ItemState.downloading);
      queue.setPaused(true);

      await queue.applyDownloadChoice(DownloadChoice.audioOnly);
      await _settle();

      expect(queue.isPaused, isTrue);
      expect(backend.calls, hasLength(1), reason: 'nothing restarts yet');

      queue.setPaused(false);
      await _until(() => backend.calls.length == 2);
      expect(backend.calls.last.mode, PlaybackMode.audio);
    });

    test('a tier arriving before the queue is read keeps the queue', () async {
      // [NetworkStatus.start] is not awaited at boot, so its first answer
      // can land between the queue being built and the queue file being
      // read. A handover run against the empty list that manager holds
      // would write that emptiness over everything the user had queued.
      final backend = _FakeBackend();
      final first = await wifiQueue(backend);
      await first.add(_url);
      await first.flush();

      final early = DownloadManager(
        backend,
        retryDelay: (_) => null,
        reachable: (_) async => true,
      )..previewAllowed = (() => false);
      addTearDown(early.dispose);
      await early.applyDownloadChoice(DownloadChoice.best);
      // Wi-Fi drops before the file has been read.
      await early.applyDownloadChoice(DownloadChoice.audioOnly);
      await early.load();

      expect(early.items, hasLength(1), reason: 'the queue survived');
      expect(
        early.items.single.mode,
        PlaybackMode.audio,
        reason: 'and the tier that arrived early still applies',
      );
    });

    test('arming the tier at startup fetches nothing twice', () async {
      // The first call only records what the queue is working to. Parking
      // a download on it would mean every launch cancelled its own first
      // item.
      final backend = _FakeBackend();
      final queue = await wifiQueue(backend);

      await queue.add(_url);
      await _until(() => queue.items.single.state == ItemState.downloading);
      await queue.applyDownloadChoice(DownloadChoice.best);

      expect(backend.cancels, 0);
      expect(backend.calls, hasLength(1));
    });
  });

}
