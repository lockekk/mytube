import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../models/queue_item.dart';
import '../core/debug_logger.dart';
import '../ytdlp/ytdlp_backend.dart';
import 'douyin_media.dart';
import 'douyin_page.dart';
import 'douyin_probe.dart';
import 'douyin_url.dart';

/// Downloads Douyin links itself and passes every other link on to
/// [inner].
///
/// A layer over yt-dlp rather than a backend of its own, so the queue,
/// the preview and the quality menu treat a Douyin video like any other
/// and none of them learn the site exists. yt-dlp cannot fetch Douyin
/// without fresh cookies; [DouyinPage] reads the video's encodings from
/// Douyin's own page instead, and each is a single MP4 holding picture
/// and sound that plain HTTP can fetch.
class DouyinBackend implements YtdlpBackend {
  DouyinBackend(this.inner);

  final YtdlpBackend inner;

  static const _tag = 'Douyin';

  /// How long a read of the page is reused. The addresses in it are
  /// signed and will not last for ever, but a preview and a download
  /// asked for in the same second should not open the page twice.
  static const _fresh = Duration(minutes: 10);

  final _media = <String, ({DateTime at, Future<DouyinMedia> media})>{};

  Future<DouyinMedia> _read(String url) {
    final now = DateTime.now();
    final had = _media[url];
    if (had != null && now.difference(had.at) < _fresh) return had.media;
    final media = () async {
      try {
        final id = await DouyinUrl.resolveId(url);
        return await DouyinProbe.measure(await DouyinPage.read(id));
      } on DouyinUrlException catch (e) {
        throw YtdlpException(e.message);
      } on DouyinPageException catch (e) {
        throw YtdlpException(e.message);
      } on SocketException catch (e) {
        throw YtdlpException('No connection to Douyin: ${e.message}');
      } on TimeoutException {
        throw const YtdlpException('Douyin did not answer in time.');
      }
    }();
    _media[url] = (at: now, media: media);
    // A failed read is not kept: the next ask tries the page again.
    unawaited(media.then((_) {}, onError: (Object _) {
      if (identical(_media[url]?.media, media)) _media.remove(url);
    }));
    return media;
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
    if (!DouyinUrl.matches(url)) {
      return inner.start(
        url: url,
        directory: directory,
        mode: mode,
        quality: quality,
        preferH264: preferH264,
        format: format,
        onProgress: onProgress,
      );
    }
    final job = _Fetch();
    final done = () async {
      onProgress?.call(const YtdlpProgress(line: 'Opening the Douyin page…'));
      final media = await _read(url);
      if (job.cancelled) throw const YtdlpCancelled();
      // A switch asks for a gear by name, the way yt-dlp is asked for a
      // format id; the `+ba` is yt-dlp's and means nothing here.
      final gear = format?.split('+').first;
      final variant = gear != null
          ? media.byGear(gear)
          : media.pick(mode, quality, preferH264: preferH264);
      if (variant == null) {
        throw YtdlpException(
            gear != null ? 'Requested format is not available' : 'Douyin gave no video to download.');
      }
      DebugLogger.log(
          _tag,
          'fetching ${variant.gearName} ${variant.width}x${variant.height}'
          '${variant.h265 ? ' H.265' : ''}: ${media.title}');
      await Directory(directory).create(recursive: true);
      final path = p.join(directory, _fileName(media));
      final size = await job.fetch(variant, path, onProgress);
      return YtdlpResult(
        filePath: path,
        title: _title(media),
        videoId: media.id,
        durationSeconds: media.durationSeconds,
        fileSizeBytes: size,
        webpageUrl: DouyinUrl.pageOf(media.id),
        resolutions: media.resolutions(preferH264: preferH264),
      );
    }();
    return YtdlpDownload(done: done, cancel: job.cancel);
  }

  @override
  Future<StreamSource> resolveStream(String url, PlaybackMode mode) async {
    if (!DouyinUrl.matches(url)) return inner.resolveStream(url, mode);
    final media = await _read(url);
    // A stopgap until the file lands, like YouTube's: modest and H.264,
    // which anything can start quickly.
    final variant =
        media.pick(mode, DownloadQuality.small, preferH264: true);
    if (variant == null) throw const YtdlpException('Douyin gave no video to play.');
    return StreamSource(url: variant.urls.first, title: _title(media));
  }

  @override
  Future<Map<Resolution, String>> resolutions(String url) async {
    if (!DouyinUrl.matches(url)) return inner.resolutions(url);
    return (await _read(url)).resolutions();
  }

  @override
  Future<PlaylistInfo> expand(String url) => inner.expand(url);

  @override
  Future<bool> isAvailable() => inner.isAvailable();

  @override
  Future<String?> unavailableReason() => inner.unavailableReason();

  @override
  Future<String?> installedVersion() => inner.installedVersion();

  @override
  Future<String> update() => inner.update();

  /// The caption, which is what a Douyin video is called: often a line
  /// of text and a run of hashtags, so the tags are left to the page.
  static String? _title(DouyinMedia media) {
    final desc = media.title;
    if (desc == null) return media.author;
    final plain = desc.replaceAll(RegExp(r'\s*#\S+'), '').trim();
    return plain.isEmpty ? desc : plain;
  }

  /// `<caption> [<id>].mp4`, the shape yt-dlp gives every other file.
  static String _fileName(DouyinMedia media) {
    var name = (_title(media) ?? 'douyin')
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    // File names are capped in bytes, not characters, and a Chinese
    // caption takes three a character: cut to 120 bytes, leaving room
    // for the id, the extension and a `.part`.
    final runes = name.runes.toList();
    while (runes.isNotEmpty && utf8.encode(String.fromCharCodes(runes)).length > 120) {
      runes.removeLast();
    }
    name = String.fromCharCodes(runes).trim();
    if (name.isEmpty) name = 'douyin';
    return '$name [${media.id}].mp4';
  }
}

/// One file coming down over plain HTTP.
class _Fetch {
  bool cancelled = false;
  http.Client? _client;

  Future<void> cancel() async {
    cancelled = true;
    _client?.close();
  }

  /// Writes [variant] to [path], trying each of its hosts in turn, and
  /// answers the size written.
  Future<int> fetch(
    DouyinVariant variant,
    String path,
    void Function(YtdlpProgress)? onProgress,
  ) async {
    final part = File('$path.part');
    Object? lastError;
    for (final url in variant.urls) {
      if (cancelled) break;
      final client = _client = http.Client();
      try {
        final request = http.Request('GET', Uri.parse(url));
        final response = await client.send(request).timeout(const Duration(seconds: 30));
        if (response.statusCode != 200) {
          lastError = 'HTTP ${response.statusCode}';
          await response.stream.drain<void>();
          continue;
        }
        final total = response.contentLength ?? variant.bytes;
        // Opened here, inside the try: a file that cannot be written
        // must fail this download, and an IOSink reports that only
        // later, outside anything waiting on it.
        final sink = await part.open(mode: FileMode.write);
        var got = 0;
        var lastTick = DateTime.fromMillisecondsSinceEpoch(0);
        try {
          await for (final chunk in response.stream.timeout(const Duration(seconds: 30))) {
            await sink.writeFrom(chunk);
            got += chunk.length;
            final now = DateTime.now();
            if (now.difference(lastTick) > const Duration(milliseconds: 250)) {
              lastTick = now;
              onProgress?.call(YtdlpProgress(
                fraction: total == null || total == 0 ? null : got / total,
                line: total == null ? _mib(got) : '${_mib(got)} of ${_mib(total)}',
              ));
            }
          }
        } finally {
          await sink.close();
        }
        if (total != null && got < total) {
          lastError = 'cut short at ${_mib(got)} of ${_mib(total)}';
          continue;
        }
        final file = await part.rename(path);
        onProgress?.call(YtdlpProgress(fraction: 1, line: _mib(got)));
        return await file.length();
      } catch (e) {
        if (cancelled) break;
        lastError = e;
      } finally {
        client.close();
      }
    }
    if (await part.exists()) await part.delete();
    if (cancelled) throw const YtdlpCancelled();
    throw YtdlpException('Douyin download failed: $lastError');
  }

  static String _mib(int bytes) => '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MiB';
}
