import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/models/queue_item.dart';
import 'package:mytube/services/ytdlp/ytdlp_android_backend.dart';
import 'package:mytube/services/ytdlp/ytdlp_backend.dart';

const _method = MethodChannel('mytube/ytdlp');
const _events = EventChannel('mytube/ytdlp/events');
const _url = 'https://www.youtube.com/watch?v=jNQXAC9IVRw';

/// What YouTube offers, worst first, as yt-dlp lists it.
const _formats = [
  {'format_id': '18', 'width': 640, 'height': 360, 'vcodec': 'avc1.42001E'},
  {'format_id': '137', 'width': 1920, 'height': 1080, 'vcodec': 'avc1.640028'},
  {'format_id': '399', 'width': 1920, 'height': 1080, 'vcodec': 'av01.0.08M.08'},
  {'format_id': '313', 'width': 3840, 'height': 2160, 'vcodec': 'vp9'},
  {'format_id': '401', 'width': 3840, 'height': 2160, 'vcodec': 'av01.0.12M.08'},
  {
    'format_id': '337',
    'width': 3840,
    'height': 2160,
    'vcodec': 'vp09.02.51.10',
    'dynamic_range': 'HDR10',
  },
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late List<MethodCall> calls;
  late String probeOut;

  /// Held open by a test that cancels while the check runs.
  Completer<void>? checking;

  MethodCall? call(String method) =>
      calls.where((c) => c.method == method).firstOrNull;

  setUp(() {
    calls = [];
    probeOut = 'MYTUBE_RES:${jsonEncode(_formats)}\n';
    checking = null;
    messenger.setMockStreamHandler(
        _events, MockStreamHandler.inline(onListen: (_, _) {}));
    messenger.setMockMethodCallHandler(_method, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'streamUrl':
          await checking?.future;
          return probeOut;
        case 'decodable':
          final formats = (call.arguments as Map)['formats'] as List;
          // A phone that decodes AV1, but not at 4K.
          return [
            for (final f in formats.cast<Map>())
              !(f['mime'] == 'video/av01' && (f['height'] as int) > 1440),
          ];
        case 'download':
          return {'filePath': '/media/Video [id].mp4', 'title': 'Video'};
        case 'cancel':
          return false;
      }
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_method, null);
    messenger.setMockStreamHandler(_events, null);
  });

  YtdlpDownload start({PlaybackMode mode = PlaybackMode.video, String? format}) =>
      YtdlpAndroidBackend().start(
        url: _url,
        directory: '/media',
        mode: mode,
        quality: DownloadQuality.best,
        format: format,
      );

  test('fetches a picture only in a format this phone plays', () async {
    final result = await start().done;

    const only = "[format_id~='^(18|137|399|313)\$']";
    expect((call('download')!.arguments as Map)['format'],
        'bv$only+ba/b$only',
        reason: 'no 4K AV1 the phone cannot decode, and no HDR');
    expect(result.resolutions,
        {Resolution.fhd: '399', Resolution.uhd: '313'},
        reason: 'what the quality menu will offer, found on the way');
  });

  test('asks nothing first for sound, or for a size picked by name',
      () async {
    await start(mode: PlaybackMode.audio).done;
    await start(format: '313+ba').done;

    expect(call('streamUrl'), isNull);
    final downloads = calls.where((c) => c.method == 'download').toList();
    expect((downloads[0].arguments as Map)['format'], isNull);
    expect((downloads[1].arguments as Map)['format'], '313+ba');
  });

  test('leaves a page it cannot read to the download', () async {
    probeOut = '';
    final result = await start().done;

    expect((call('download')!.arguments as Map)['format'], isNull);
    expect(result.resolutions, isNull);
  });

  test('a cancel while the check runs starts nothing', () async {
    checking = Completer<void>();
    final download = start();
    final done = expectLater(download.done, throwsA(isA<YtdlpCancelled>()));
    await pumpEventQueue();
    expect(call('streamUrl'), isNotNull);

    await download.cancel();
    checking!.complete();

    await done;
    expect(call('download'), isNull);
  });
}
