import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/l10n/l10n.dart';
import 'package:mytube/models/queue_item.dart';
import 'package:mytube/services/core/settings_service.dart';
import 'package:mytube/services/queue/download_manager.dart';
import 'package:mytube/services/ytdlp/ytdlp_backend.dart';
import 'package:mytube/ui/home/queue_tile.dart';

/// A backend whose downloads finish only when the test says so, so a
/// restart can be aimed at a run that is genuinely still going.
class _FakeBackend implements YtdlpBackend {
  var downloadCalls = 0;

  /// What each download was asked for, in order.
  final modes = <PlaybackMode>[];
  final qualities = <DownloadQuality>[];
  var previewCalls = 0;
  var cancels = 0;

  /// Completed by the test to let the download in flight finish.
  final pending = <void Function()>[];

  /// When true, every download fails instead of hanging.
  bool failing = false;

  /// When true, cancelling reports a real failure rather than a clean
  /// cancellation — which is what a process that dies mid-request
  /// actually looks like.
  bool failOnCancel = false;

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
    return StreamSource(
      url: 'https://cdn.example.com/preview-$previewCalls.mp4',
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
    modes.add(mode);
    qualities.add(quality);
    if (failing) {
      return YtdlpDownload(
        done: Future.error(const YtdlpException('network blipped')),
        cancel: () async => cancels++,
      );
    }
    final call = downloadCalls;
    final path = '$directory/done-$call.mp4';
    final done = Completer<YtdlpResult>();
    pending.add(() async {
      if (done.isCompleted) return;
      await File(path).writeAsString('media');
      done.complete(YtdlpResult(filePath: path, title: 'Done $call', fileSizeBytes: 5));
    });
    return YtdlpDownload(
      done: done.future,
      cancel: () async {
        cancels++;
        if (done.isCompleted) return;
        done.completeError(failOnCancel
            ? const YtdlpException('died on the way out')
            : const YtdlpCancelled());
      },
    );
  }
}

const _url = 'https://www.youtube.com/watch?v=jNQXAC9IVRw';

/// Lets every pending microtask and short timer run.
Future<void> _tick([int rounds = 20]) async {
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
  // recreated: [StorageService] caches the media root it first resolved,
  // so a per-test temp directory would leave the cache pointing at a
  // path the previous test deleted.
  setUpAll(() async {
    support = await Directory.systemTemp.createTemp('mytube_restart_test');
  });

  tearDownAll(() async {
    if (support.existsSync()) await support.delete(recursive: true);
  });

  setUp(() async {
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

  Future<DownloadManager> queueWith(
    _FakeBackend backend, {
    Duration? Function(int)? retryDelay,
  }) async {
    final queue = DownloadManager(
      backend,
      retryDelay: retryDelay ?? (r) => r < 3 ? Duration.zero : null,
      reachable: (_) async => true,
    )..previewAllowed = (() => true);
    addTearDown(queue.dispose);
    await queue.load();
    return queue;
  }

  group('restart', () {
    test('stops the download in flight and starts a fresh one', () async {
      final backend = _FakeBackend();
      final queue = await queueWith(backend);

      await queue.add(_url);
      await _until(() => queue.items.single.state == ItemState.downloading);
      expect(backend.downloadCalls, 1);

      await queue.restart(queue.items.single.id);

      expect(backend.cancels, 1, reason: 'the running process is stopped');
      await _until(() => backend.downloadCalls == 2);
      expect(backend.downloadCalls, 2, reason: 'and a clean one takes over');
      expect(queue.items.single.state, ItemState.downloading);
    });

    test('a finished item goes back to queued and loses its file', () async {
      final backend = _FakeBackend();
      final queue = await queueWith(backend);

      await queue.add(_url);
      await _until(() => backend.pending.isNotEmpty);
      backend.pending.first();
      await _until(() => queue.items.single.state == ItemState.ready);

      final item = queue.items.single;
      final file = File(item.filePath!);
      expect(file.existsSync(), isTrue);
      item.positionSeconds = 90;

      await queue.restart(item.id);

      expect(item.state, ItemState.queued);
      expect(item.filePath, isNull);
      expect(item.fileSizeBytes, isNull);
      expect(item.positionSeconds, 0, reason: 'a restart is not a resume');
      expect(file.existsSync(), isFalse, reason: 'the old file is deleted');
    });

    test('fetches at the tier for the connection in use now', () async {
      final backend = _FakeBackend();
      final queue = await queueWith(backend);
      // On mobile data, set to audio only, as the app would arm it.
      await queue.applyDownloadChoice(DownloadChoice.audioOnly);

      await queue.add(_url);
      final item = queue.items.single..mode = PlaybackMode.audio;
      await _until(() => backend.pending.isNotEmpty);
      backend.pending.first();
      await _until(() => item.state == ItemState.ready);

      // Back on Wi-Fi. A finished file is kept, whatever the tier says.
      await queue.applyDownloadChoice(DownloadChoice.p720);
      expect(item.mode, PlaybackMode.audio);

      await queue.restart(item.id);
      await _until(() => backend.downloadCalls == 2);

      expect(item.mode, PlaybackMode.video);
      expect(backend.modes.last, PlaybackMode.video);
      expect(backend.qualities.last, DownloadQuality.small);
    });

    test('drops a mode set by hand, since the row starts over', () async {
      final backend = _FakeBackend();
      final queue = await queueWith(backend);
      await queue.applyDownloadChoice(DownloadChoice.best);

      await queue.add(_url);
      final item = queue.items.single;
      await queue.setMode(item.id, PlaybackMode.audio);
      expect(item.modePinned, isTrue);

      await queue.restart(item.id);

      expect(item.modePinned, isFalse);
      expect(item.mode, PlaybackMode.video);
    });

    test('cancels the wait between automatic retries', () async {
      final backend = _FakeBackend()..failing = true;
      // Long enough that the wait is still on when the restart lands.
      final queue = await queueWith(backend,
          retryDelay: (_) => const Duration(minutes: 5));

      await queue.add(_url);
      await _until(() => queue.items.single.state == ItemState.retrying);
      final item = queue.items.single;
      expect(item.retries, 1);

      backend.failing = false;
      await queue.restart(item.id);

      expect(item.state, isNot(ItemState.retrying));
      expect(item.retries, 0, reason: 'the counter starts over too');
      expect(item.error, isNull);
      // It would sit in the five-minute wait for ever if the timer had
      // survived; instead the queue picks it straight back up.
      await _until(() => item.state == ItemState.downloading);
      expect(item.state, ItemState.downloading);
    });

    test('a failure reported on the way out does not schedule a retry',
        () async {
      // A cancelled process can still report a real error as it dies,
      // and a retry scheduled for it would drag the row straight back
      // out of the queue the restart just put it in.
      final backend = _FakeBackend()..failOnCancel = true;
      final queue = await queueWith(backend,
          retryDelay: (_) => const Duration(minutes: 5));

      await queue.add(_url);
      await _until(() => queue.items.single.state == ItemState.downloading);

      // Paused first, so nothing new starts and what the row shows
      // afterwards is entirely the old run's doing.
      queue.setPaused(true);
      final item = queue.items.single;
      await queue.restart(item.id);
      await _tick();

      expect(item.state, ItemState.queued);
      expect(item.retries, 0);
      expect(item.error, isNull);
    });

    test('drops the stream resolved for the old attempt', () async {
      final backend = _FakeBackend();
      final queue = await queueWith(backend);

      await queue.add(_url);
      await _until(() => queue.items.single.preview != null);
      final item = queue.items.single;
      final stale = item.preview!.url;

      await queue.restart(item.id);
      expect(item.preview, isNull, reason: 'the old stream goes with it');

      await _until(() => item.preview != null);
      expect(item.preview!.url, isNot(stale),
          reason: 'the new attempt resolves its own');
    });

    test('an untouched queued row has nothing to restart', () async {
      // Nothing fetched, nothing resolved: the option is not offered,
      // because the row is already where a restart would leave it.
      final item = QueueItem.fresh(_url);
      expect(item.canRestart, isFalse);

      item.state = ItemState.failed;
      expect(item.canRestart, isTrue);
    });
  });

  Future<void> showMenu(WidgetTester tester, QueueItem item,
      {VoidCallback? onRestart}) async {
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: Scaffold(
        body: ReorderableListView(
          onReorderItem: (_, _) {},
          children: [
            QueueTile(
              key: const ValueKey('tile'),
              item: item,
              index: 0,
              isCurrent: false,
              onPlay: () {},
              onRemove: () {},
              onRetry: () {},
              onRestart: onRestart ?? () {},
              onSelectMode: (_) {},
            ),
          ],
        ),
      ),
    ));
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
  }

  QueueItem row(ItemState state, {String? filePath}) => QueueItem(
        id: 'a',
        url: _url,
        title: 'Me at the zoo',
        addedAt: DateTime(2026),
        state: state,
        filePath: filePath,
      );

  group('the restart entry', () {
    testWidgets('reaches the caller', (tester) async {
      var restarted = false;
      // A failed row rather than a downloading one: the progress line on
      // a download animates for ever, and nothing here settles while it
      // does.
      await showMenu(tester, row(ItemState.failed),
          onRestart: () => restarted = true);

      await tester.tap(find.text('Restart'));
      await tester.pumpAndSettle();

      expect(restarted, isTrue);
    });

    testWidgets('is a plain entry on a finished row', (tester) async {
      await showMenu(tester, row(ItemState.ready, filePath: '/tmp/a.mp4'));

      final entry = tester.widget<ListTile>(find.ancestor(
          of: find.text('Restart'), matching: find.byType(ListTile)));
      expect(entry.subtitle, isNull);
    });

    testWidgets('stays out of the way of a row with nothing to discard',
        (tester) async {
      await showMenu(tester, row(ItemState.queued));

      expect(find.text('Restart'), findsNothing);
      // The rest of the menu is untouched by its absence.
      expect(find.text('Remove'), findsOneWidget);
    });
  });

  group('the YouTube entry', () {
    testWidgets('is there for a YouTube video only', (tester) async {
      // In the menu, not the row's own source tag, which says YouTube too.
      final inMenu = find.descendant(
          of: find.byType(ListTile), matching: find.text('YouTube'));
      await showMenu(tester, row(ItemState.failed));
      expect(inMenu, findsOneWidget);

      await tester.tapAt(Offset.zero);
      await tester.pumpAndSettle();

      await showMenu(
          tester,
          QueueItem(
            id: 'b',
            url: 'https://www.tiktok.com/@someone/video/7300000000000000000',
            title: 'A TikTok',
            addedAt: DateTime(2026),
            state: ItemState.failed,
          ));
      expect(inMenu, findsNothing);
      expect(find.text('Copy link'), findsOneWidget);
    });
  });
}
