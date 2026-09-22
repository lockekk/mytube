import 'dart:convert';

import '../../models/queue_item.dart';
import 'ytdlp_backend.dart';

/// The "give me something playable right now" probe, shared by both
/// backends.
///
/// Like [PlaylistProbe], the question and the answer are identical on
/// desktop and Android, so the template and the parser live here once
/// rather than twice.
class StreamProbe {
  StreamProbe._();

  /// Marks the URL line as ours. yt-dlp prints the odd unrelated notice
  /// even under `--no-warnings`, and handing one of those to the player
  /// as a media URL would fail in a confusing place.
  static const urlPrefix = 'MYTUBE_URL:';

  /// Marks the header line. Separate from the URL rather than tab-joined
  /// with it because a signed media URL is long and full of punctuation,
  /// and keeping the two apart means neither has to be escaped.
  static const headerPrefix = 'MYTUBE_HDR:';

  /// Marks the title line, so a queued row can stop showing its URL as
  /// soon as the preview resolves rather than when the download lands.
  static const titlePrefix = 'MYTUBE_TTL:';

  /// Headers worth passing to the player.
  ///
  /// Not the whole set yt-dlp reports: `Accept-Encoding` in particular
  /// makes mpv ask for a compressed body it then has to undo, for no
  /// gain on media that is already compressed. These four are the ones
  /// the site actually checks.
  static const _wanted = {
    'user-agent',
    'referer',
    'cookie',
    'origin',
  };

  /// Everything the probe asks yt-dlp to print, in order.
  ///
  /// One list rather than one per platform: desktop expands it into an
  /// argument list here, Android sends it over the channel for Kotlin to
  /// pass on, and both parse the result with [parse]. Spelling the
  /// templates out on each side let them drift once already — Android
  /// asked for only the first header line, which is exactly the one a
  /// pair reports as `NA`, so every paired preview there resolved
  /// without the headers desktop got.
  static const prints = <String>[
    '$urlPrefix%(urls)s',
    '$headerPrefix%(http_headers)j',
    // A pair reports `NA` for its own headers, because the merged
    // result is not something that was fetched. The first of the two
    // formats has the real ones, and both are signed for the same
    // client, so either line answers whichever case came back. The
    // parser keeps the first that is not empty.
    '$headerPrefix%(requested_formats.0.http_headers)j',
    '$titlePrefix%(title)s',
  ];

  /// The probe's argument list.
  ///
  /// `--print` implies `--simulate`, so this resolves a URL and fetches
  /// no media at all — about a second, against the minutes the download
  /// itself takes.
  static List<String> args({
    required String url,
    required PlaybackMode mode,
  }) =>
      <String>[
        '--no-playlist',
        '--no-warnings',
        '-f', YtdlpBackend.previewFormat(mode),
        for (final template in prints) ...['--print', template],
        '--',
        url.trim(),
      ];

  /// Reads the probe's stdout into a [StreamSource], or null when it
  /// resolved nothing usable.
  ///
  /// A null here is not an error to show anyone: it means this item
  /// cannot be previewed and will simply play when its download lands.
  static StreamSource? parse(String stdout) {
    final urls = <String>[];
    var headers = const <String, String>{};
    String? title;
    // `%(urls)s` is a single field holding one URL per line, so only its
    // first line carries the prefix and the rest arrive bare. Reading
    // only prefixed lines silently dropped the sound of every pair and
    // played the picture in silence.
    var inUrls = false;

    for (final raw in stdout.split('\n')) {
      final line = raw.trim();
      if (line.startsWith(urlPrefix)) {
        inUrls = true;
        final value = line.substring(urlPrefix.length).trim();
        if (value.startsWith('http')) urls.add(value);
      } else if (line.startsWith(titlePrefix)) {
        inUrls = false;
        final value = line.substring(titlePrefix.length).trim();
        if (value.isNotEmpty && value != 'NA') title ??= value;
      } else if (line.startsWith(headerPrefix)) {
        inUrls = false;
        // Two of these are asked for and the first is `NA` for a pair,
        // which parses to nothing — so keep looking until one sticks.
        if (headers.isEmpty) {
          headers = _headers(line.substring(headerPrefix.length));
        }
      } else if (inUrls && line.startsWith('http')) {
        urls.add(line);
      }
    }

    // `%(urls)s` prints one line per file in the chosen format: one for
    // a single playable file, two when the selector resolved a
    // video+audio pair. yt-dlp orders a pair as it names it — `136+251`
    // is video then audio — and anything beyond two is a shape this
    // does not understand and will not guess at.
    return switch (urls.length) {
      1 => StreamSource(url: urls.first, title: title, headers: headers),
      2 => StreamSource(
          url: urls.first,
          audioUrl: urls.last,
          title: title,
          headers: headers,
        ),
      _ => null,
    };
  }

  /// Parses the `%(http_headers)j` line, keeping only [_wanted].
  static Map<String, String> _headers(String json) {
    try {
      final decoded = jsonDecode(json.trim());
      if (decoded is! Map) return const {};
      final out = <String, String>{};
      decoded.forEach((key, value) {
        if (key is! String || value is! String) return;
        if (!_wanted.contains(key.toLowerCase())) return;
        out[key] = value;
      });
      return out;
    } catch (_) {
      // Headers are a nicety; a stream URL without them still plays far
      // more often than not.
      return const {};
    }
  }
}
