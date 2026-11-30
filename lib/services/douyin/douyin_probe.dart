import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../core/debug_logger.dart';
import 'douyin_media.dart';

/// What the start of an MP4 says about its picture.
typedef Mp4Head = ({int width, int height, bool h265});

/// Finds out what the share page's addresses really give.
///
/// The share page names no sizes: an address asks for one ("ratio=1080p")
/// and Douyin answers with whatever it has, which can be smaller — a
/// video with no 1080p in H.264 comes back at 576p — or the same file
/// another ratio gave. So each is asked for its first few kilobytes,
/// where Douyin's files keep their header: picture size and codec, and
/// the whole length from the range answer. Two that are one file count
/// once.
class DouyinProbe {
  DouyinProbe._();

  static const _tag = 'Douyin';

  /// The most read of any one file. The header is near the start; a
  /// file that has not shown it by here keeps it at the end.
  static const _limit = 512 * 1024;

  /// [media] with each unmeasured variant measured, or dropped when it
  /// could not be. Unchanged when none could be, so a probe that fails
  /// costs the sizes, not the download.
  static Future<DouyinMedia> measure(
    DouyinMedia media, {
    Future<(Mp4Head, int)?> Function(String url)? head,
  }) async {
    if (!media.variants.any((v) => v.lines == 0)) return media;
    final client = head == null ? http.Client() : null;
    final read = head ?? (String url) => _head(url, client!);
    try {
      final measured = await Future.wait(media.variants.map((v) async {
        if (v.lines != 0) return v;
        for (final url in v.urls) {
          try {
            final found = await read(url);
            if (found == null) continue;
            final (h, bytes) = found;
            return DouyinVariant(
              gearName: v.gearName,
              width: h.width,
              height: h.height,
              h265: h.h265,
              bytes: bytes,
              urls: v.urls,
            );
          } catch (_) {
            // The next host, then nothing.
          }
        }
        return null;
      }));
      final kept = <DouyinVariant>[];
      final seen = <int>{};
      for (final v in measured) {
        if (v == null) continue;
        if (v.bytes != null && !seen.add(v.bytes!)) continue;
        kept.add(v);
      }
      DebugLogger.log(_tag,
          'sizes: ${kept.map((v) => '${v.gearName} ${v.width}x${v.height}${v.h265 ? ' h265' : ''} ${v.bytes}').join(', ')}');
      if (kept.isEmpty) return media;
      return DouyinMedia(
        id: media.id,
        title: media.title,
        author: media.author,
        durationSeconds: media.durationSeconds,
        variants: kept,
      );
    } finally {
      client?.close();
    }
  }

  static Future<(Mp4Head, int)?> _head(String url, http.Client client) async {
    final request = http.Request('GET', Uri.parse(url))
        ..headers['Range'] = 'bytes=0-${_limit - 1}';
    final response = await client.send(request).timeout(const Duration(seconds: 10));
    final int? total;
    if (response.statusCode == 206) {
      final range = response.headers['content-range'] ?? '';
      total = int.tryParse(range.split('/').last);
    } else if (response.statusCode == 200) {
      total = response.contentLength;
    } else {
      unawaited(response.stream.drain<void>().catchError((_) {}));
      return null;
    }
    final bytes = BytesBuilder(copy: false);
    Mp4Head? head;
    await for (final chunk in response.stream.timeout(const Duration(seconds: 10))) {
      bytes.add(chunk);
      head = readMp4Head(bytes.toBytes());
      // Leaving the loop drops the rest of the file.
      if (head != null || bytes.length >= _limit) break;
    }
    if (head == null || total == null) return null;
    return (head, total);
  }
}

/// The picture's size and codec from the start of an MP4, or null when
/// [b] does not reach that far yet.
///
/// Walks `moov` to its first track with a picture: `tkhd` ends with the
/// width and height as 16.16 fixed point, and a sound track's are zero.
/// The codec is the sample entry under that track, `avc1` or `hvc1`.
Mp4Head? readMp4Head(Uint8List b) {
  var i = 0;
  while (i + 8 <= b.length) {
    final size = _u32(b, i);
    final type = _type(b, i + 4);
    if (type == 'moov') return _moov(b, i + 8, i + size);
    if (size < 8) return null;
    i += size;
  }
  return null;
}

Mp4Head? _moov(Uint8List b, int start, int end) {
  var j = start;
  while (j + 8 <= b.length && j < end) {
    final size = _u32(b, j);
    if (size < 8) return null;
    if (_type(b, j + 4) == 'trak') {
      final track = _trak(b, j + 8, j + size);
      if (track == null) return null;
      if (track.width > 0) return track;
    }
    j += size;
  }
  return null;
}

/// A track's head; zero-sized for a track with no picture, null when
/// [b] stops before what is needed.
Mp4Head? _trak(Uint8List b, int start, int end) {
  if (start + 8 > b.length) return null;
  final size = _u32(b, start);
  if (_type(b, start + 4) != 'tkhd' || size < 16) return null;
  if (start + size > b.length) return null;
  final width = _u32(b, start + size - 8) >> 16;
  final height = _u32(b, start + size - 4) >> 16;
  if (width == 0 || height == 0) return (width: 0, height: 0, h265: false);
  final seen = end < b.length ? end : b.length;
  final body = String.fromCharCodes(b.sublist(start, seen));
  final h265 = body.contains('hvc1') || body.contains('hev1');
  if (!h265 && !body.contains('avc1') && end > b.length) return null;
  return (width: width, height: height, h265: h265);
}

int _u32(Uint8List b, int i) =>
    (b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3];

String _type(Uint8List b, int i) => String.fromCharCodes(b.sublist(i, i + 4));
