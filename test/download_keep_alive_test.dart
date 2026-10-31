import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/l10n/l10n.dart';
import 'package:mytube/models/queue_item.dart';
import 'package:mytube/services/queue/download_keep_alive.dart';
import 'package:mytube/services/queue/download_manager.dart';
import 'package:mytube/services/ytdlp/ytdlp_backend.dart';

QueueItem _item(String id, ItemState state, {double progress = 0}) => QueueItem(
      id: id,
      url: 'https://www.youtube.com/watch?v=$id',
      title: 'Video $id',
      addedAt: DateTime(2026),
      state: state,
      progress: progress,
    );

/// A backend whose download never finishes on its own. The test moves it
/// along through [tick], or leaves it hanging.
class _HangingBackend implements YtdlpBackend {
  void Function(YtdlpProgress)? _onProgress;

  void tick(double fraction) =>
      _onProgress?.call(YtdlpProgress(fraction: fraction));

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
      throw const YtdlpException('no preview in this test');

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
    _onProgress = onProgress;
    return YtdlpDownload(
      done: Completer<YtdlpResult>().future,
      cancel: () async {},
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final l10n = lookupAppLocalizations(const Locale('en'));

  test('nothing to fetch lets the service go', () {
    final items = [_item('a', ItemState.ready), _item('b', ItemState.failed)];
    expect(DownloadNotice.of(items, null, l10n), isNull);
  });

  test('a queued link keeps the service, before any download starts', () {
    // The share is the moment the app is on screen, which is the only
    // moment Android lets the service start. It cannot wait for the
    // download to report in.
    final notice = DownloadNotice.of([_item('a', ItemState.queued)], null, l10n);
    expect(notice, isNotNull);
    expect(notice!.title, 'Video a');
    expect(notice.text, 'Queued');
    expect(notice.progress, isNull);
  });

  test('names the download in flight and counts the rest', () {
    final items = [
      _item('a', ItemState.queued),
      _item('b', ItemState.downloading, progress: 0.426),
      _item('c', ItemState.queued),
      _item('d', ItemState.ready),
    ];
    final notice = DownloadNotice.of(items, 'b', l10n)!;
    expect(notice.title, 'Video b');
    expect(notice.text, 'Downloading 43% · 2 more queued');
    expect(notice.progress, 0.43);
  });

  test('a retry waiting its turn still holds the service', () {
    // Let go here, and the retry would fire with the screen off into an
    // app Android has frozen.
    final notice =
        DownloadNotice.of([_item('a', ItemState.retrying)], null, l10n)!;
    expect(notice.text, 'Retrying…');
  });

  test('small progress steps do not change what is shown', () {
    // Whole percents, so a tick that moves nothing on screen is not sent.
    final a = DownloadNotice.of(
        [_item('a', ItemState.downloading, progress: 0.4201)], 'a', l10n);
    final b = DownloadNotice.of(
        [_item('a', ItemState.downloading, progress: 0.4203)], 'a', l10n);
    expect(a, b);
  });

  group('a download that stops moving', () {
    late Directory support;
    late _HangingBackend backend;
    late DownloadManager queue;
    late DownloadKeepAlive keepAlive;
    late DateTime now;
    late List<String> calls;

    setUp(() async {
      support = await Directory.systemTemp.createTemp('mytube_keepalive');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => support.path,
      );
      backend = _HangingBackend();
      queue = DownloadManager(backend, reachable: (_) async => true);
      await queue.load();
      now = DateTime(2026, 11, 1, 23);
      calls = [];
      keepAlive = DownloadKeepAlive(
        queue,
        call: (method, [_]) async {
          calls.add(method);
          return true;
        },
        clock: () => now,
        // The throttle runs on real timers; the clock here is not real.
        minInterval: Duration.zero,
      )..start();
      await queue.add('https://www.youtube.com/watch?v=jNQXAC9IVRw');
      await pumpEventQueue();
    });

    tearDown(() async {
      keepAlive.dispose();
      queue.dispose();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      );
      if (support.existsSync()) await support.delete(recursive: true);
    });

    test('lets the phone go after three quiet minutes', () async {
      expect(calls, everyElement('show'));

      now = now.add(const Duration(minutes: 2, seconds: 59));
      keepAlive.checkForStall();
      await pumpEventQueue();
      expect(calls, isNot(contains('stop')), reason: 'not yet three minutes');

      now = now.add(const Duration(seconds: 1));
      keepAlive.checkForStall();
      await pumpEventQueue();
      expect(calls.last, 'stop');
    });

    test('asks again when the download comes back to life', () async {
      now = now.add(DownloadKeepAlive.stallLimit);
      keepAlive.checkForStall();
      await pumpEventQueue();
      expect(calls.last, 'stop');

      backend.tick(0.5);
      await pumpEventQueue();
      expect(calls.last, 'show');
    });

    test('a download that keeps moving is never let go', () async {
      // Ten minutes of the same percentage: nothing new to show, but
      // the ticks are signs of life, and the service hears of them once
      // a minute so its wake lock does not lapse.
      for (var i = 0; i < 20; i++) {
        now = now.add(const Duration(seconds: 30));
        backend.tick(0.5);
        keepAlive.checkForStall();
        await pumpEventQueue();
      }
      expect(calls, isNot(contains('stop')));
      expect(calls.where((c) => c == 'show').length, inInclusiveRange(10, 12));
    });
  });
}
