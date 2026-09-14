import 'ytdlp_backend.dart';
import 'youtube_url.dart';

/// The `--flat-playlist` probe, shared by both backends.
///
/// Desktop spawns yt-dlp and Android calls it over JNI, but the question
/// is identical and so is the answer, so the output template and the
/// parser for it live here rather than being written twice and drifting.
class PlaylistProbe {
  PlaylistProbe._();

  /// Marks a line as one of ours. yt-dlp still prints the odd unrelated
  /// notice even under `--no-warnings`, and a probe that mistook one for
  /// a video would queue a row pointing at nothing.
  static const linePrefix = 'MYTUBE_ENTRY:';

  /// Fields in a fixed order, with the title last.
  ///
  /// The order is not cosmetic: the separator is a tab, and a video title
  /// is the one field that can plausibly contain one. Putting it last
  /// means everything before it is positional and the remainder is the
  /// title, however many tabs it holds.
  static const template = '$linePrefix%(id)s\t%(duration)s\t'
      '%(playlist_title,playlist)s\t%(url,webpage_url)s\t%(title)s';

  /// yt-dlp's own "this field is missing" rendering.
  static const _absent = 'NA';

  /// The probe's argument list.
  ///
  /// `--print` implies `--simulate`, so nothing is downloaded. One past
  /// [limit] is requested deliberately: getting that extra entry back is
  /// what tells [parse] the list was longer than the cap, which it could
  /// not otherwise know without counting the whole thing.
  static List<String> args({required String url, required int limit}) =>
      <String>[
        '--flat-playlist',
        '--no-warnings',
        // One dead or private entry in a long playlist must not cost the
        // user the other 199.
        '--ignore-errors',
        '--playlist-end', '${limit + 1}',
        '--print', template,
        '--',
        url.trim(),
      ];

  /// Reads the probe's stdout into a playlist.
  ///
  /// [fallbackTitle] names the playlist when yt-dlp reported none, which
  /// happens on some sites and on channel tabs.
  static PlaylistInfo parse(
    String stdout, {
    required String fallbackTitle,
    required int limit,
  }) {
    final entries = <PlaylistEntry>[];
    String? playlistTitle;

    for (final raw in stdout.split('\n')) {
      final line = raw.trimRight();
      if (!line.startsWith(linePrefix)) continue;
      final parts = line.substring(linePrefix.length).split('\t');
      if (parts.length < 5) continue;

      final id = _orNull(parts[0]);
      final url = _orNull(parts[3]) ?? _watchUrlFor(id);
      // Without a URL there is nothing to hand yt-dlp later, so the row
      // would be permanently unplayable. Dropping it is kinder than
      // queueing a failure.
      if (url == null) continue;

      playlistTitle ??= _orNull(parts[2]);
      final title = parts.sublist(4).join('\t').trim();

      entries.add(PlaylistEntry(
        url: url,
        title: title.isEmpty || title == _absent ? url : title,
        videoId: id,
        durationSeconds: _seconds(parts[1]),
      ));
    }

    final truncated = entries.length > limit;
    return PlaylistInfo(
      title: playlistTitle ?? fallbackTitle,
      entries: truncated ? entries.sublist(0, limit) : entries,
      truncated: truncated,
    );
  }

  static String? _orNull(String field) {
    final value = field.trim();
    return value.isEmpty || value == _absent ? null : value;
  }

  /// A flat-playlist entry sometimes carries an id but no URL. For
  /// YouTube the id is enough to rebuild the watch URL; elsewhere it is
  /// site-specific and guessing would produce a broken link.
  static String? _watchUrlFor(String? id) {
    if (id == null) return null;
    final url = 'https://www.youtube.com/watch?v=$id';
    return YoutubeUrl.videoIdOf(url) == null ? null : url;
  }

  /// yt-dlp prints durations as seconds, but as a float ("212.0") and
  /// only when the site reported one.
  static int? _seconds(String field) {
    final value = _orNull(field);
    if (value == null) return null;
    final parsed = double.tryParse(value);
    return parsed == null || parsed <= 0 ? null : parsed.round();
  }
}
