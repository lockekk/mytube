import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/models/queue_item.dart';
import 'package:mytube/services/ytdlp/stream_probe.dart';
import 'package:mytube/services/ytdlp/ytdlp_backend.dart';

/// yt-dlp's real output shape.
///
/// `%(urls)s` is a single field holding one URL per line, so only the
/// first line carries the prefix. Prefixing every URL — as this helper
/// used to — made the tests agree with a parser that silently dropped
/// the sound of every pair.
String _out({
  List<String> urls = const [],
  String? headers,
  String? perFormatHeaders,
  String? title,
}) =>
    [
      for (final (i, url) in urls.indexed)
        i == 0 ? '${StreamProbe.urlPrefix}$url' : url,
      if (headers != null) '${StreamProbe.headerPrefix}$headers',
      if (perFormatHeaders != null)
        '${StreamProbe.headerPrefix}$perFormatHeaders',
      if (title != null) '${StreamProbe.titlePrefix}$title',
    ].join('\n');

void main() {
  group('parse', () {
    test('a single URL and its headers come back together', () {
      final source = StreamProbe.parse(_out(
        urls: ['https://rr4.googlevideo.com/videoplayback?sig=abc'],
        headers: '{"User-Agent": "Mozilla/5.0", "Accept": "*/*"}',
      ));

      expect(source, isNotNull);
      expect(source!.url, startsWith('https://rr4.googlevideo.com'));
      expect(source.headers['User-Agent'], 'Mozilla/5.0');
    });

    test('only the headers the site actually checks are kept', () {
      // Passing Accept-Encoding on makes mpv ask for a compressed body it
      // then has to undo, for no gain on media that is already compressed.
      final source = StreamProbe.parse(_out(
        urls: ['https://example.com/a.mp4'],
        headers: '{"User-Agent": "x", "Accept-Encoding": "gzip"}',
      ));

      expect(source!.headers.containsKey('Accept-Encoding'), isFalse);
      expect(source.headers, hasLength(1));
    });

    test('two URLs are a video+audio pair, video first', () {
      // This used to be refused outright, on the grounds that the first
      // URL alone would play as a silent video. It would — so the
      // second is attached as a sound track rather than discarded.
      // Refusing the pair meant refusing every YouTube video, since
      // none are served with both streams in one file any more.
      final source = StreamProbe.parse(_out(urls: [
        'https://example.com/video.mp4',
        'https://example.com/audio.m4a',
      ]));

      expect(source, isNotNull);
      expect(source!.url, 'https://example.com/video.mp4');
      expect(source.audioUrl, 'https://example.com/audio.m4a');
      expect(source.isPair, isTrue);
    });

    test('one URL is a whole file, with no sound to attach', () {
      final source =
          StreamProbe.parse(_out(urls: ['https://example.com/both.mp4']));

      expect(source!.audioUrl, isNull);
      expect(source.isPair, isFalse);
    });

    test('three URLs are a shape this does not guess at', () {
      final source = StreamProbe.parse(_out(urls: [
        'https://example.com/a.mp4',
        'https://example.com/b.m4a',
        'https://example.com/c.vtt',
      ]));

      expect(source, isNull);
    });

    test('a pair keeps the per-format headers when its own are NA', () {
      // A merged selection was never fetched as one thing, so it reports
      // no headers of its own. The first of its two formats has them.
      final source = StreamProbe.parse(_out(
        urls: ['https://example.com/v.mp4', 'https://example.com/a.webm'],
        headers: 'NA',
        perFormatHeaders: '{"User-Agent": "Mozilla/5.0"}',
      ));

      expect(source!.audioUrl, 'https://example.com/a.webm');
      expect(source.headers['User-Agent'], 'Mozilla/5.0',
          reason: 'the NA line must not win over the real one');
    });

    test('the title comes back so a row need not show its URL', () {
      final source = StreamProbe.parse(_out(
        urls: ['https://example.com/a.mp4'],
        title: 'Some Video',
      ));

      expect(source!.title, 'Some Video');
    });

    test('an absent title is not the word NA', () {
      final source = StreamProbe.parse(_out(
        urls: ['https://example.com/a.mp4'],
        title: 'NA',
      ));

      expect(source!.title, isNull);
    });

    test('unrelated yt-dlp chatter is not mistaken for a stream', () {
      final source = StreamProbe.parse([
        '[youtube] Extracting URL: https://youtu.be/abc',
        'WARNING: something happened',
      ].join('\n'));

      expect(source, isNull);
    });

    test('nothing at all resolves to nothing, not a throw', () {
      expect(StreamProbe.parse(''), isNull);
    });

    test('unreadable headers cost the headers, not the stream', () {
      final source = StreamProbe.parse(_out(
        urls: ['https://example.com/a.mp4'],
        headers: 'not json at all',
      ));

      expect(source, isNotNull);
      expect(source!.headers, isEmpty);
    });
  });

  group('args', () {
    test('audio asks for one audio file, video for one muxed file', () {
      // Both selectors must resolve to a *single* file; a pair is what
      // parse() above refuses, and asking for one would waste the probe.
      expect(YtdlpBackend.previewFormat(PlaybackMode.audio), startsWith('ba'));
      expect(YtdlpBackend.previewFormat(PlaybackMode.video),
          contains('acodec!=none'));
    });

    test('video falls back to audio, never to a muxed-only selector', () {
      // The regression: the fallback used to be a bare `b`, which means
      // "best format carrying both streams in one file". YouTube now
      // offers this app no such format, so `b` failed on precisely the
      // videos the first selector had already failed on and the preview
      // died with "Requested format is not available" — no stream, ever,
      // for any video. Audio while the picture downloads is the feature.
      final video = YtdlpBackend.previewFormat(PlaybackMode.video);
      expect(video.split('/').last, startsWith('ba'),
          reason: 'the last resort has to be one that can actually match');
      expect(video.split('/'), isNot(contains('b')),
          reason: 'a bare `b` cannot match a video with no progressive format');
    });

    test('the probe downloads nothing', () {
      final args = StreamProbe.args(
        url: 'https://youtu.be/abc',
        mode: PlaybackMode.video,
      );
      // `--print` implies `--simulate`. Without it this would fetch the
      // whole video just to learn its URL.
      expect(args, contains('--print'));
      expect(args, isNot(contains('-o')));
    });

    test('the probe asks for both header templates', () {
      // A video+audio pair reports `NA` for `%(http_headers)j` — only
      // `requested_formats.0` carries the real ones. Asking for just the
      // first leaves every paired preview without a User-Agent, which is
      // what Android did while it spelled the templates out itself.
      final headers = StreamProbe.prints
          .where((t) => t.startsWith(StreamProbe.headerPrefix));
      expect(headers, hasLength(2));
      expect(headers.last, contains('requested_formats.0'));
    });

    test('both platforms ask for the same prints', () {
      // Android sends `StreamProbe.prints` over the channel verbatim, so
      // the desktop argument list has to be built from the same source —
      // otherwise the two can drift again.
      final args = StreamProbe.args(
        url: 'https://youtu.be/abc',
        mode: PlaybackMode.video,
      );
      for (final template in StreamProbe.prints) {
        expect(args, contains(template));
      }
      expect(
        args.where((a) => a == '--print'),
        hasLength(StreamProbe.prints.length),
      );
    });
  });
}
