import 'dart:async';

import 'package:flutter/services.dart';

import '../../l10n/l10n.dart';
import '../../models/queue_item.dart';
import '../core/debug_logger.dart';
import 'growing_picture.dart';
import 'merged_progress.dart';
import 'playlist_probe.dart';
import 'resolution_probe.dart';
import 'stream_probe.dart';
import 'ytdlp_backend.dart';

/// Android yt-dlp, running in-process.
///
/// Android will not let an app exec a downloaded binary, so there is no
/// child process to spawn as on desktop. Instead the APK ships a Python
/// runtime with yt-dlp inside it (youtubedl-android), and the Kotlin side
/// calls it over JNI on a background thread. This class is the Dart half
/// of that channel; see `android/app/src/main/kotlin/.../YtdlpPlugin.kt`.
class YtdlpAndroidBackend implements YtdlpBackend {
  static const _tag = 'YtdlpAndroid';

  static const _method = MethodChannel('mytube/ytdlp');
  static const _events = EventChannel('mytube/ytdlp/events');

  /// One broadcast stream shared by every download; each event carries the
  /// request id it belongs to.
  Stream<Map<Object?, Object?>>? _eventStream;

  Stream<Map<Object?, Object?>> get _events$ => _eventStream ??= _events
      .receiveBroadcastStream()
      .map((e) => (e as Map).cast<Object?, Object?>())
      .asBroadcastStream();

  var _nextId = 0;

  @override
  Future<bool> isAvailable() async {
    try {
      return await _method.invokeMethod<bool>('isAvailable') ?? false;
    } on PlatformException catch (e) {
      DebugLogger.log(_tag, 'isAvailable failed: ${e.message}');
      return false;
    }
  }

  @override
  Future<String?> unavailableReason() async {
    if (await isAvailable()) return null;
    return L10n.current.ytdlpFailedToStart;
  }

  @override
  Future<String?> installedVersion() async {
    try {
      return await _method.invokeMethod<String>('version');
    } on PlatformException catch (e) {
      DebugLogger.log(_tag, 'version failed: ${e.message}');
      return null;
    }
  }

  @override
  Future<String> update() async {
    final status = await _method.invokeMethod<String>('update');
    return status ?? 'Update finished.';
  }

  @override
  Future<StreamSource> resolveStream(String url, PlaybackMode mode) async {
    try {
      // Kotlin runs yt-dlp; the templates and the parse stay here, so
      // both platforms resolve a preview the same way. The probe runs on
      // its own executor over there — it must not queue behind the
      // download it is trying to get ahead of.
      final out = await _method.invokeMethod<String>('streamUrl', {
        'url': url,
        'format': YtdlpBackend.previewFormat(mode),
        'prints': StreamProbe.prints,
      });
      final source = StreamProbe.parse(out ?? '');
      if (source == null) {
        throw const YtdlpException('Nothing to stream for that link.');
      }
      return source;
    } on PlatformException catch (e) {
      throw YtdlpException(
        e.message ?? 'Could not resolve a stream for that link.',
        upgradeSuggested: e.code == 'upgrade_suggested',
      );
    }
  }

  @override
  Future<Map<Resolution, String>> resolutions(String url) async =>
      ResolutionProbe.best(await _playable(url));

  /// The picture formats [url] is offered in that this phone decodes in
  /// hardware, worst first.
  ///
  /// Anything else falls to the CPU, which plays 4K as a slideshow and
  /// spends the battery and the data on it all the same. HDR is left out
  /// too: the same size always comes in SDR as well.
  Future<List<OfferedFormat>> _playable(String url) async {
    try {
      // The preview's own call, which runs whatever it is handed, on the
      // executor that does not queue behind a download.
      final out = await _method.invokeMethod<String>('streamUrl', {
        'url': url,
        'format': ResolutionProbe.format,
        'prints': ResolutionProbe.prints,
      });
      final formats = ResolutionProbe.parse(out ?? '');
      if (formats == null) {
        throw const YtdlpException('Could not read the qualities on offer.');
      }
      final asked = [
        for (final f in formats)
          if (f.mime != null && !f.hdr) f,
      ];
      final decodes = await _method.invokeListMethod<bool>('decodable', {
            'formats': [
              for (final f in asked)
                {
                  'mime': f.mime,
                  'width': f.width,
                  'height': f.height,
                  'fps': f.fps ?? 30,
                },
            ],
          }) ??
          const <bool>[];
      final playable = [
        for (var i = 0; i < asked.length && i < decodes.length; i++)
          if (decodes[i]) asked[i],
      ];
      final refused = asked.where((f) => !playable.contains(f));
      if (refused.isNotEmpty) {
        DebugLogger.log(
            _tag,
            'no decoder for '
            '${refused.map((f) => '${f.vcodec} ${f.width}x${f.height}@${f.fps}').join(', ')}');
      }
      return playable;
    } on PlatformException catch (e) {
      throw YtdlpException(
        e.message ?? 'Could not read the qualities on offer.',
        upgradeSuggested: e.code == 'upgrade_suggested',
      );
    }
  }

  @override
  Future<PlaylistInfo> expand(String url) async {
    const limit = YtdlpBackend.maxPlaylistEntries;
    try {
      final out = await _method.invokeMethod<String>('expand', {
        'url': url,
        // Kotlin runs yt-dlp; this side keeps the template and the parse,
        // so both platforms read a playlist entry the same way.
        'template': PlaylistProbe.template,
        'limit': limit,
      });
      final info = PlaylistProbe.parse(
        out ?? '',
        fallbackTitle: url,
        limit: limit,
      );
      if (info.isEmpty) {
        throw const YtdlpException('Nothing in that playlist.');
      }
      DebugLogger.log(_tag,
          'expand: ${info.entries.length} entries, truncated=${info.truncated}');
      return info;
    } on PlatformException catch (e) {
      throw YtdlpException(
        e.message ?? 'Could not read that playlist.',
        upgradeSuggested: e.code == 'upgrade_suggested',
      );
    }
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
    final requestId = 'dl-${_nextId++}';
    final completer = Completer<YtdlpResult>();

    // Video asks for `bestvideo+bestaudio`, so two files are counted.
    // The `/best` fallback yt-dlp takes when no such pair exists is one
    // file, and its bar stops at the picture share until the download
    // lands — the rarer case, and it only ever reads as fast.
    final merged =
        MergedProgress(passes: mode == PlaybackMode.audio ? 1 : 2);
    final picture = PictureWatch();

    final sub = _events$
        .where((e) => e['id'] == requestId)
        .listen((e) {
      final pct = (e['progress'] as num?)?.toDouble();
      // The native side reports -1 before a total size is known, and for
      // every line that is not a percentage.
      final fraction = (pct == null || pct < 0) ? null : pct / 100;
      final line = e['line'] as String?;
      if (line != null) picture.line(line);
      picture.progress(fraction);
      onProgress?.call(YtdlpProgress(
        fraction: merged.add(fraction),
        line: line,
        picture: picture.current,
      ));
    });

    var cancelled = false;

    Future<void> run() async {
      try {
        // A picture comes only in a format this phone plays, found the
        // way the quality menu finds its sizes. A size picked there
        // names its format already, and sound has no picture to play.
        var choice = format;
        Map<Resolution, String>? found;
        if (choice == null && mode == PlaybackMode.video) {
          try {
            final playable = await _playable(url);
            choice = ResolutionProbe.selector(playable);
            found = ResolutionProbe.best(playable);
          } on YtdlpException catch (e) {
            // The download is the better judge of a page it cannot read.
            DebugLogger.log(_tag, 'fetching without the check: ${e.message}');
          }
          // Called off while the check ran, before there was a process
          // for the cancel to stop.
          if (cancelled) {
            completer.completeError(const YtdlpCancelled());
            return;
          }
        }
        final raw = await _method.invokeMethod<Map<Object?, Object?>>(
          'download',
          {
            'id': requestId,
            'url': url.trim(),
            'directory': directory,
            'audioOnly': mode == PlaybackMode.audio,
            // Built here rather than in Kotlin so both platforms sort
            // formats by the same spec and cannot drift apart.
            'sort': quality.sortSpec(mode, preferH264: preferH264),
            'format': ?choice,
          },
        );
        if (raw == null) {
          throw const YtdlpException('yt-dlp returned no result');
        }
        final map = raw.cast<Object?, Object?>();
        completer.complete(YtdlpResult(
          filePath: map['filePath'] as String,
          title: map['title'] as String?,
          videoId: map['videoId'] as String?,
          durationSeconds: (map['durationSeconds'] as num?)?.toInt(),
          fileSizeBytes: (map['fileSizeBytes'] as num?)?.toInt(),
          webpageUrl: map['webpageUrl'] as String?,
          resolutions: found,
        ));
      } on PlatformException catch (e) {
        if (e.code == 'cancelled') {
          completer.completeError(const YtdlpCancelled());
        } else {
          completer.completeError(YtdlpException(
            e.message ?? 'yt-dlp failed',
            upgradeSuggested: e.code == 'upgrade_suggested',
          ));
        }
      } catch (e) {
        completer.completeError(YtdlpException('$e'));
      } finally {
        await sub.cancel();
      }
    }

    unawaited(run());

    return YtdlpDownload(
      done: completer.future,
      cancel: () async {
        cancelled = true;
        try {
          await _method.invokeMethod('cancel', {'id': requestId});
        } on PlatformException catch (e) {
          DebugLogger.log(_tag, 'cancel failed: ${e.message}');
        }
      },
    );
  }
}
