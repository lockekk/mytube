import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:serious_python_platform_interface/serious_python_platform_interface.dart';

import '../../l10n/l10n.dart';
import '../../models/queue_item.dart';
import '../core/debug_logger.dart';
import 'merged_progress.dart';
import 'playlist_probe.dart';
import 'resolution_probe.dart';
import 'stream_probe.dart';
import 'ytdlp_backend.dart';

/// iOS yt-dlp, running inside the app on an embedded Python.
///
/// iOS lets an app run no other program, so there is neither the child
/// process desktop spawns nor the exec'able native library Android
/// leans on. serious_python embeds CPython in the app itself, and
/// `ios/python/main.py` runs yt-dlp on it; this class is the Dart half,
/// speaking JSON over a dart_bridge port.
///
/// The requests mirror the method channel Android's YtdlpPlugin.kt
/// answers, and the templates and parsers are the same shared ones, so
/// the two mobile platforms cannot drift on what they ask yt-dlp.
///
/// Two things differ from Android, both forced by iOS:
///  * there is no ffmpeg to run, so a video download comes back as a
///    picture file and a sound file ([YtdlpResult.audioPath]) that the
///    player plays together;
///  * YouTube's player challenge is solved by JavaScriptCore rather
///    than a JavaScript runtime process (`ios/python/jsc.py`).
class YtdlpPythonBackend implements YtdlpBackend {
  static const _tag = 'YtdlpPython';

  /// How long the interpreter may take to come up and import yt-dlp.
  /// A cold start on a phone is a few seconds; this only catches one
  /// that is never going to finish.
  static const _startTimeout = Duration(seconds: 60);

  final _rx = ReceivePort();
  final _events = StreamController<Map<String, Object?>>.broadcast();
  final _ready = Completer<void>();
  Future<void>? _starting;
  String? _startError;
  var _nextId = 0;

  /// Starts Python once, on first use. Every request waits on it.
  Future<void> _start() => _starting ??= _boot();

  Future<void> _boot() async {
    try {
      DartBridge.instance.initDartApiDL();
      _rx.listen(_onMessage);

      final platform = SeriousPythonPlatform.instance;
      final appDir = await platform.prepareApp();
      final support = await getApplicationSupportDirectory();
      final data = Directory(p.join(support.path, 'python'));
      await data.create(recursive: true);

      final error = await platform.run(
        p.join(appDir, 'main.py'),
        environmentVariables: {
          'MYTUBE_BRIDGE_PORT': '${_rx.sendPort.nativePort}',
          'MYTUBE_DATA_DIR': data.path,
          // Python on iOS cannot see the system trust store; certifi's
          // bundle, shipped alongside yt-dlp, is what it checks against.
          'SSL_CERT_FILE': p.join(p.dirname(appDir), 'site-packages',
              'certifi', 'cacert.pem'),
        },
      );
      if (error != null) throw YtdlpException(error);
      await _ready.future.timeout(_startTimeout);
    } catch (e, s) {
      DebugLogger.error(_tag, e, s);
      _startError = e is TimeoutException
          ? 'The embedded yt-dlp did not start.'
          : '$e';
      rethrow;
    }
  }

  void _onMessage(Object? message) {
    if (message is! List<int>) return;
    final Map<String, Object?> event;
    try {
      event = (jsonDecode(utf8.decode(message)) as Map).cast();
    } catch (e) {
      DebugLogger.log(_tag, 'unreadable message from Python: $e');
      return;
    }
    switch (event['event']) {
      case 'ready':
        DebugLogger.log(_tag,
            'Python ${event['python']}, yt-dlp ${event['version']}');
        if (!_ready.isCompleted) _ready.complete();
      case 'fatal':
        DebugLogger.log(_tag, 'Python failed to start:\n${event['message']}');
        if (!_ready.isCompleted) {
          _ready.completeError(YtdlpException('${event['message']}'));
        }
      case 'log':
        DebugLogger.log(_tag, '${event['message']}');
      default:
        _events.add(event);
    }
  }

  void _send(Map<String, Object?> request) {
    final bytes = utf8.encode(jsonEncode(request));
    final buf = malloc<Uint8>(bytes.isEmpty ? 1 : bytes.length);
    try {
      buf.asTypedList(bytes.length).setAll(0, bytes);
      final rc = DartBridge.instance
          .enqueueMessage(_rx.sendPort.nativePort, buf, bytes.length);
      if (rc != 0) {
        throw YtdlpException('yt-dlp is not running (bridge code $rc).');
      }
    } finally {
      malloc.free(buf);
    }
  }

  /// Sends one request and waits for its `result` or `error`.
  Future<Map<String, Object?>> _call(
    String op,
    Map<String, Object?> args, {
    String? id,
    void Function(Map<String, Object?>)? onProgress,
  }) async {
    await _start();
    final requestId = id ?? '$op-${_nextId++}';
    final done = Completer<Map<String, Object?>>();
    final sub = _events.stream
        .where((e) => e['id'] == requestId)
        .listen((e) {
      switch (e['event']) {
        case 'progress':
          onProgress?.call(e);
        case 'result':
          if (!done.isCompleted) done.complete(e);
        case 'error':
          if (done.isCompleted) return;
          final code = e['code'] as String?;
          final message = e['message'] as String? ?? 'yt-dlp failed';
          done.completeError(code == 'cancelled'
              ? const YtdlpCancelled()
              : YtdlpException(message,
                  upgradeSuggested: code == 'upgrade_suggested'));
      }
    });
    try {
      _send({'op': op, 'id': requestId, ...args});
      return await done.future;
    } finally {
      await sub.cancel();
    }
  }

  @override
  Future<bool> isAvailable() async {
    try {
      await _start();
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<String?> unavailableReason() async {
    if (await isAvailable()) return null;
    return _startError ?? L10n.current.ytdlpFailedToStart;
  }

  @override
  Future<String?> installedVersion() async {
    try {
      return (await _call('version', const {}))['version'] as String?;
    } catch (e) {
      DebugLogger.log(_tag, 'version failed: $e');
      return null;
    }
  }

  @override
  Future<String> update() async {
    final result = await _call('update', const {});
    return result['message'] as String? ?? 'Update finished.';
  }

  @override
  Future<StreamSource> resolveStream(String url, PlaybackMode mode) async {
    final result = await _call('streamUrl', {
      'url': url,
      'format': YtdlpBackend.previewFormat(mode),
      'prints': StreamProbe.prints,
    });
    final source = StreamProbe.parse(result['out'] as String? ?? '');
    if (source == null) {
      throw const YtdlpException('Nothing to stream for that link.');
    }
    return source;
  }

  @override
  Future<Map<Resolution, String>> resolutions(String url) async {
    final result = await _call('streamUrl', {
      'url': url,
      'format': ResolutionProbe.format,
      'prints': ResolutionProbe.prints,
    });
    final formats = ResolutionProbe.parse(result['out'] as String? ?? '');
    if (formats == null) {
      throw const YtdlpException('Could not read the qualities on offer.');
    }
    // Not asked of the device, unlike Android: every format counts.
    return ResolutionProbe.best(formats);
  }

  @override
  Future<PlaylistInfo> expand(String url) async {
    const limit = YtdlpBackend.maxPlaylistEntries;
    final result = await _call('expand', {
      'url': url,
      'template': PlaylistProbe.template,
      'limit': limit,
    });
    final info = PlaylistProbe.parse(
      result['out'] as String? ?? '',
      fallbackTitle: url,
      limit: limit,
    );
    if (info.isEmpty) {
      throw const YtdlpException('Nothing in that playlist.');
    }
    DebugLogger.log(_tag,
        'expand: ${info.entries.length} entries, truncated=${info.truncated}');
    return info;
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
    final id = 'dl-${_nextId++}';
    // Picture then sound for a video, as on Android; the difference is
    // only that the two stay separate files here.
    final merged = MergedProgress(passes: mode == PlaybackMode.audio ? 1 : 2);

    Future<YtdlpResult> run() async {
      final r = await _call(
        'download',
        {
          'url': url.trim(),
          'directory': directory,
          'audioOnly': mode == PlaybackMode.audio,
          'sort': quality.sortSpec(mode, preferH264: preferH264),
          'format': ?format,
        },
        id: id,
        onProgress: (e) {
          final pct = (e['progress'] as num?)?.toDouble();
          onProgress?.call(YtdlpProgress(
            // Python reports -1 before a total size is known.
            fraction: merged.add((pct == null || pct < 0) ? null : pct / 100),
            line: e['line'] as String?,
          ));
        },
      );
      return YtdlpResult(
        filePath: r['filePath'] as String,
        audioPath: r['audioPath'] as String?,
        title: r['title'] as String?,
        videoId: r['videoId'] as String?,
        durationSeconds: (r['durationSeconds'] as num?)?.toInt(),
        fileSizeBytes: (r['fileSizeBytes'] as num?)?.toInt(),
        webpageUrl: r['webpageUrl'] as String?,
      );
    }

    return YtdlpDownload(
      done: run(),
      cancel: () async {
        try {
          _send({'op': 'cancel', 'target': id});
        } catch (e) {
          DebugLogger.log(_tag, 'cancel failed: $e');
        }
      },
    );
  }
}
