import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/models/queue_item.dart';
import 'package:mytube/services/core/settings_service.dart';
import 'package:mytube/services/queue/download_manager.dart';
import 'package:mytube/services/ytdlp/resolution_probe.dart';
import 'package:mytube/services/ytdlp/ytdlp_backend.dart';
import 'package:path/path.dart' as path;

/// A backend whose queue downloads land at once, and whose switches of
/// resolution wait for the test to land or fail them.
class _FakeBackend implements YtdlpBackend {
  final switches = <({String directory, String format})>[];
  var cancels = 0;

  Completer<YtdlpResult>? _switch;
  String? _switchFile;

  void landSwitch() {
    File(_switchFile!).createSync(recursive: true);
    _switch!.complete(
        YtdlpResult(filePath: _switchFile!, title: 'Video', fileSizeBytes: 9));
  }

  void failSwitch(String message) =>
      _switch!.completeError(YtdlpException(message));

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

  /// What a queue download says it found on the way, if anything.
  Map<Resolution, String>? foundOnTheWay;

  /// What the probe answers, and how often it has been asked.
  var offered = <Resolution, String>{Resolution.fhd: '137'};
  var asked = 0;
  var probeFails = false;

  @override
  Future<Map<Resolution, String>> resolutions(String url) async {
    asked++;
    if (probeFails) throw const YtdlpException('HTTP Error 403');
    return offered;
  }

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
    if (format == null) {
      final file = path.join(directory,
          mode == PlaybackMode.audio ? 'Video [id].m4a' : 'Video [id].mp4');
      File(file).writeAsStringSync('first');
      return YtdlpDownload(
        done: Future.value(YtdlpResult(
          filePath: file,
          title: 'Video',
          fileSizeBytes: 5,
          resolutions: foundOnTheWay,
        )),
        cancel: () async {},
      );
    }
    switches.add((directory: directory, format: format));
    final done = _switch = Completer<YtdlpResult>();
    _switchFile = path.join(directory, 'Video [id].mp4');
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

Future<void> _until(bool Function() ready) async {
  for (var i = 0; i < 500; i++) {
    if (ready()) return;
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Resolution', () {
    test('names a picture by its short side, either way up', () {
      expect(Resolution.uhd.contains(2160), isTrue);
      // A film cut wide is still 4K.
      expect(Resolution.uhd.contains(1600), isTrue);
      expect(Resolution.qhd.contains(1440), isTrue);
      expect(Resolution.fhd.contains(1080), isTrue);
      expect(Resolution.fhd.contains(720), isFalse);
      expect(Resolution.values.where((r) => r.contains(720)), isEmpty);
    });
  });

  test('QueueItem keeps "not checked" apart from "none offered"', () {
    QueueItem roundTrip(Map<Resolution, String>? resolutions) =>
        QueueItem.fromJson(jsonDecode(jsonEncode((QueueItem.fresh(_url)
                  ..resolutions = resolutions)
                .toJson())) as Map<String, dynamic>);

    expect(roundTrip(null).resolutions, isNull);
    expect(roundTrip({}).resolutions, isEmpty);
    expect(
        roundTrip({Resolution.uhd: '313', Resolution.fhd: '137'}).resolutions,
        {Resolution.uhd: '313', Resolution.fhd: '137'});
  });

  group('ResolutionProbe', () {
    String line(List<Map<String, Object?>> formats) =>
        'MYTUBE_RES:${jsonEncode(formats)}\n';

    test('reads the picture formats only', () {
      final found = ResolutionProbe.parse(line([
        // A storyboard: a size, and no picture codec.
        {'format_id': 'sb0', 'width': 3840, 'height': 2160, 'vcodec': 'none'},
        {'format_id': '140', 'vcodec': 'none'},
        {'format_id': '136', 'width': 1280, 'height': 720, 'vcodec': 'avc1'},
        {
          'format_id': '248',
          'width': 1920,
          'height': 1080,
          'vcodec': 'vp09.00.40.08',
          'fps': 30,
          'dynamic_range': 'SDR',
        },
        {
          'format_id': '337',
          'width': 3840,
          'height': 2160,
          'vcodec': 'vp09.02.51.10',
          'dynamic_range': 'HDR10',
        },
      ]))!;
      expect(found.map((f) => f.id), ['136', '248', '337']);
      expect(found[1].fps, 30);
      expect(found[1].mime, 'video/x-vnd.on2.vp9');
      expect(found[1].hdr, isFalse);
      expect(found[2].hdr, isTrue);
    });

    test('picks the best format in each band, measured on the short side',
        () {
      final found = ResolutionProbe.parse(line([
        {'format_id': '136', 'width': 1280, 'height': 720, 'vcodec': 'avc1'},
        // A Short, standing up: 1080p.
        {'format_id': '137', 'width': 1080, 'height': 1920, 'vcodec': 'avc1'},
        {'format_id': '399', 'width': 1080, 'height': 1920, 'vcodec': 'av01'},
        {'format_id': '313', 'width': 3840, 'height': 2160, 'vcodec': 'vp9'},
      ]))!;
      expect(ResolutionProbe.best(found),
          {Resolution.fhd: '399', Resolution.uhd: '313'});
      expect(
          ResolutionProbe.best(found.where((f) => f.mime == 'video/avc')),
          {Resolution.fhd: '137'},
          reason: 'only what the device plays is offered');
    });

    test('narrows a download to what plays, and the sort picks among it',
        () {
      expect(ResolutionProbe.selector(const []), isNull,
          reason: 'nothing to go on: the download is not narrowed');
      const f = OfferedFormat(
          id: '137', width: 1920, height: 1080, vcodec: 'avc1.640028');
      const g = OfferedFormat(id: '18', width: 640, height: 360, vcodec: 'avc1');
      expect(ResolutionProbe.selector(const [g, f]),
          "bv[format_id~='^(18|137)\$']+ba/b[format_id~='^(18|137)\$']");
    });

    test('names each codec the way Android does', () {
      String? mime(String vcodec) => OfferedFormat(
              id: '1', width: 1920, height: 1080, vcodec: vcodec)
          .mime;
      expect(mime('avc1.640028'), 'video/avc');
      expect(mime('vp9'), 'video/x-vnd.on2.vp9');
      expect(mime('av01.0.12M.08'), 'video/av01');
      expect(mime('hev1.1.6.L120.90'), 'video/hevc');
      expect(mime('vp8'), isNull);
    });

    test('says nothing rather than guess from output it cannot read', () {
      expect(ResolutionProbe.parse(''), isNull);
      expect(ResolutionProbe.parse('MYTUBE_RES:not json'), isNull);
    });
  });

  group('switchResolution', () {
    late Directory support;

    setUpAll(() async {
      support = await Directory.systemTemp.createTemp('mytube_switch_test');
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

    /// A queue holding one downloaded item, on Wi-Fi unless [onWifi]
    /// says otherwise, offered at [offered].
    Future<(DownloadManager, QueueItem)> readyQueue(
      _FakeBackend backend, {
      PlaybackMode mode = PlaybackMode.video,
      bool Function()? onWifi,
      Map<Resolution, String>? offered = const {
        Resolution.uhd: '313',
        Resolution.fhd: '137',
      },
    }) async {
      final queue = DownloadManager(
        backend,
        retryDelay: (_) => null,
        reachable: (_) async => true,
      )
        ..previewAllowed = (() => false)
        ..switchAllowed = onWifi ?? () => true;
      addTearDown(queue.dispose);
      await queue.applyDownloadChoice(DownloadChoice.best);
      await queue.load();
      await queue.addAll(
        const [PlaylistEntry(url: _url, title: 'Video')],
        mode: mode,
      );
      final item = queue.items.single;
      await _until(() => item.state == ItemState.ready);
      item.resolutions = offered == null ? null : {...offered};
      return (queue, item);
    }

    test('keeps the old file until the new one lands, then replaces it',
        () async {
      final backend = _FakeBackend();
      final (queue, item) = await readyQueue(backend);
      final first = item.filePath!;
      QueueItem? handedOver;
      queue.onFileReplaced = (i) async => handedOver = i;

      final switching = queue.switchResolution(item.id, Resolution.uhd);
      await _until(() => backend.switches.isNotEmpty);

      expect(backend.switches.single.format, '313+ba',
          reason: 'the one format found to play here, and nothing else');
      expect(path.dirname(backend.switches.single.directory),
          path.dirname(first),
          reason: 'a folder of its own, beside the media root');
      expect(backend.switches.single.directory, isNot(path.dirname(first)),
          reason: 'yt-dlp would take a copy under the same name for this one');
      expect(queue.switchingTo(item.id), Resolution.uhd);
      expect(item.filePath, first, reason: 'it plays on meanwhile');

      backend.landSwitch();
      await switching;

      expect(item.filePath, isNot(first));
      expect(File(item.filePath!).existsSync(), isTrue);
      expect(File(first).existsSync(), isFalse);
      expect(handedOver, same(item));
      expect(queue.switchingTo(item.id), isNull);
    });

    test('turns a sound-only file into a video', () async {
      final backend = _FakeBackend();
      final (queue, item) =
          await readyQueue(backend, mode: PlaybackMode.audio);
      expect(item.audioOnlyFile, isTrue);

      final switching = queue.switchResolution(item.id, Resolution.fhd);
      await _until(() => backend.switches.isNotEmpty);
      backend.landSwitch();
      await switching;

      expect(item.audioOnlyFile, isFalse);
      expect(item.mode, PlaybackMode.video);
    });

    test('a format YouTube has dropped leaves the file, and is forgotten',
        () async {
      final backend = _FakeBackend();
      final (queue, item) = await readyQueue(backend);
      final first = item.filePath!;

      final switching = queue.switchResolution(item.id, Resolution.uhd);
      await _until(() => backend.switches.isNotEmpty);
      backend.failSwitch('ERROR: Requested format is not available');

      await expectLater(switching, throwsA(isA<YtdlpException>()));
      expect(item.filePath, first);
      expect(File(first).existsSync(), isTrue);
      expect(queue.switchingTo(item.id), isNull);
      expect(item.resolutions, isNull, reason: 'asked again next time');
    });

    test('a size not found to play here is never downloaded', () async {
      final backend = _FakeBackend();
      final (queue, item) = await readyQueue(backend);

      await expectLater(queue.switchResolution(item.id, Resolution.qhd),
          throwsA(isA<YtdlpException>()));
      expect(backend.switches, isEmpty);
    });

    test('nothing is checked or downloaded on mobile data', () async {
      final backend = _FakeBackend();
      final (queue, item) =
          await readyQueue(backend, onWifi: () => false, offered: null);

      queue.prefetchResolutions(item.id);
      await expectLater(queue.checkResolutions(item.id),
          throwsA(isA<YtdlpException>()));
      expect(backend.asked, 0);

      item.resolutions = {Resolution.uhd: '313'};
      await expectLater(queue.switchResolution(item.id, Resolution.uhd),
          throwsA(isA<YtdlpException>()));
      expect(backend.switches, isEmpty);
    });

    test('losing Wi-Fi stops a size on its way', () async {
      final backend = _FakeBackend();
      final (queue, item) = await readyQueue(backend);

      final switching = expectLater(
        queue.switchResolution(item.id, Resolution.uhd),
        throwsA(isA<YtdlpCancelled>()),
      );
      await _until(() => backend.switches.isNotEmpty);
      await queue.cancelSwitches();

      await switching;
      expect(backend.cancels, 1);
      expect(queue.switchingTo(item.id), isNull);
    });

    test('a later pick calls off the earlier one', () async {
      final backend = _FakeBackend();
      final (queue, item) = await readyQueue(backend);

      final first = expectLater(
        queue.switchResolution(item.id, Resolution.uhd),
        throwsA(isA<YtdlpCancelled>()),
      );
      await _until(() => backend.switches.length == 1);
      final second = queue.switchResolution(item.id, Resolution.fhd);

      await first;
      await _until(() => backend.switches.length == 2);
      expect(backend.cancels, 1);
      expect(queue.switchingTo(item.id), Resolution.fhd);

      backend.landSwitch();
      await second;
      expect(path.basename(path.dirname(item.filePath!)), Resolution.fhd.name);
    });

    test('asks YouTube once per item, and again after a failure', () async {
      final backend = _FakeBackend()..probeFails = true;
      final (queue, item) = await readyQueue(backend, offered: null);

      await expectLater(queue.checkResolutions(item.id),
          throwsA(isA<YtdlpException>()));
      expect(item.resolutions, isNull);

      backend.probeFails = false;
      expect(await queue.checkResolutions(item.id), {Resolution.fhd: '137'});
      expect(await queue.checkResolutions(item.id), {Resolution.fhd: '137'});
      queue.prefetchResolutions(item.id);
      expect(backend.asked, 2, reason: 'the answer is kept, not asked again');
      expect(item.resolutions, {Resolution.fhd: '137'});
    });

    test('sizes a download found on the way need no check of their own',
        () async {
      final backend = _FakeBackend()
        ..foundOnTheWay = {Resolution.uhd: '313', Resolution.fhd: '399'};
      final queue = DownloadManager(
        backend,
        retryDelay: (_) => null,
        reachable: (_) async => true,
      )
        ..previewAllowed = (() => false)
        ..switchAllowed = (() => true);
      addTearDown(queue.dispose);
      await queue.applyDownloadChoice(DownloadChoice.best);
      await queue.load();
      await queue.addAll(const [PlaylistEntry(url: _url, title: 'Video')]);
      final item = queue.items.single;
      await _until(() => item.state == ItemState.ready);

      expect(item.resolutions, {Resolution.uhd: '313', Resolution.fhd: '399'});
      queue.prefetchResolutions(item.id);
      expect(backend.asked, 0);
    });

    test('a check in the background is saved on disk', () async {
      final backend = _FakeBackend();
      final (queue, item) = await readyQueue(backend, offered: null);

      queue.prefetchResolutions(item.id);
      await _until(() => item.resolutions != null);
      await queue.flush();

      final reopened = DownloadManager(backend);
      addTearDown(reopened.dispose);
      await reopened.load();
      expect(reopened.byId(item.id)?.resolutions, {Resolution.fhd: '137'});
    });

    test('removing the item calls it off', () async {
      final backend = _FakeBackend();
      final (queue, item) = await readyQueue(backend);

      final switching = expectLater(
        queue.switchResolution(item.id, Resolution.uhd),
        throwsA(isA<YtdlpCancelled>()),
      );
      await _until(() => backend.switches.isNotEmpty);
      await queue.remove(item.id);

      await switching;
      expect(backend.cancels, 1);
    });
  });
}
