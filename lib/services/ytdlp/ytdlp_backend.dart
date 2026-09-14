import '../../models/queue_item.dart';

/// How much to spend, in bytes, on a download.
///
/// Lives here rather than with the settings because it is part of what
/// a backend is asked for, and both backends have to agree on it.
enum DownloadQuality {
  /// Whatever YouTube serves at its best, merged. Large.
  best(label: 'Best', detail: 'Best available', cap: null),

  /// Enough for a phone screen at a fraction of the bytes.
  small(label: '720p', detail: 'Smaller — up to 720p', cap: 720),

  /// For talks and anything where the picture barely matters.
  smallest(label: '360p', detail: 'Smallest — up to 360p', cap: 360);

  const DownloadQuality({
    required this.label,
    required this.detail,
    required this.cap,
  });

  /// Short name for a segmented button.
  final String label;

  /// One line describing the choice, for the settings subtitle.
  final String detail;

  /// Preferred ceiling on picture height, or null for no ceiling.
  final int? cap;

  /// Stored in preferences, so the name is part of the file format.
  static DownloadQuality fromName(String? name) =>
      DownloadQuality.values.firstWhere(
        (q) => q.name == name,
        orElse: () => DownloadQuality.best,
      );

  /// yt-dlp's `-S` sort, which expresses this choice as a *preference*
  /// over the formats that actually exist.
  ///
  /// Deliberately not a `-f` filter: a hard `height<=720` fails outright
  /// on a video published only at 1080p, and "smaller, please" must
  /// never mean "refuse to download". Lives on the seam both backends
  /// share so the two platforms cannot drift into fetching different
  /// things.
  String sortSpec(PlaybackMode mode) {
    if (mode == PlaybackMode.audio) {
      // Audio carries no picture to shrink, so the cap does nothing
      // here. Anything but Best prefers the smaller file, and the
      // smallest tier also prefers a lower bitrate.
      return switch (this) {
        DownloadQuality.best => 'ext:m4a:mp4,acodec:m4a',
        DownloadQuality.small => '+size,ext:m4a:mp4,acodec:m4a',
        DownloadQuality.smallest => '+abr,+size,ext:m4a:mp4,acodec:m4a',
      };
    }
    final cap = this.cap;
    if (cap == null) return 'ext:mp4:m4a,acodec:m4a';
    return 'res:$cap,+size,ext:mp4:m4a,acodec:m4a';
  }
}

class YtdlpException implements Exception {
  final String message;

  /// True when the failure looks like a stale yt-dlp explains it — an
  /// option this app passes was removed, or a site extractor broke in a
  /// way newer releases routinely fix. Kept conservative: a private or
  /// region-locked video stays a plain failure.
  final bool upgradeSuggested;

  const YtdlpException(this.message, {this.upgradeSuggested = false});

  @override
  String toString() => 'YtdlpException: $message';
}

class YtdlpCancelled implements Exception {
  const YtdlpCancelled();
}

/// Progress for one running download.
class YtdlpProgress {
  /// 0..1 across the whole download, or null before yt-dlp reports a
  /// total size. A merged video download fetches two files; both
  /// backends fold those into this single figure, so the rest of the app
  /// never has to know how many streams a format took.
  final double? fraction;

  /// yt-dlp's own status line, shown verbatim under the tile.
  final String? line;

  const YtdlpProgress({this.fraction, this.line});
}

class YtdlpResult {
  final String filePath;
  final String? title;
  final String? videoId;
  final int? durationSeconds;
  final int? fileSizeBytes;

  const YtdlpResult({
    required this.filePath,
    this.title,
    this.videoId,
    this.durationSeconds,
    this.fileSizeBytes,
  });
}

/// A download in flight. [done] completes with the result, or throws
/// [YtdlpException] / [YtdlpCancelled].
class YtdlpDownload {
  final Future<YtdlpResult> done;
  final Future<void> Function() cancel;

  const YtdlpDownload({required this.done, required this.cancel});
}

/// One video inside a playlist, as `--flat-playlist` reports it.
///
/// Flat means yt-dlp lists the playlist without visiting each video, so
/// this is cheap but thin: a title and usually a duration, no formats and
/// no file size. Enough to fill a queue row; the real metadata arrives
/// when the item is actually downloaded.
class PlaylistEntry {
  final String url;
  final String title;
  final String? videoId;
  final int? durationSeconds;

  const PlaylistEntry({
    required this.url,
    required this.title,
    this.videoId,
    this.durationSeconds,
  });
}

/// A playlist or channel, expanded into the videos it holds.
class PlaylistInfo {
  /// The playlist's own name, for the confirmation prompt. Falls back to
  /// the URL when yt-dlp reports none.
  final String title;

  final List<PlaylistEntry> entries;

  /// True when the playlist holds more than [YtdlpBackend.maxPlaylistEntries]
  /// and [entries] is only the start of it. A channel's back catalogue can
  /// run to thousands, and neither the probe nor the queue should be made
  /// to carry that.
  final bool truncated;

  const PlaylistInfo({
    required this.title,
    required this.entries,
    this.truncated = false,
  });

  bool get isEmpty => entries.isEmpty;
}

/// What yt-dlp looks like to the rest of the app.
///
/// Two implementations exist because the two families of platform run
/// yt-dlp in fundamentally different ways: desktop spawns the real binary
/// as a child process, while Android calls an in-process Python runtime
/// over JNI (Android sandboxes forbid exec'ing a downloaded binary).
abstract class YtdlpBackend {
  /// The most entries [expand] will return. A hard stop rather than a
  /// preference: past a few hundred rows the queue file, the list view
  /// and the user's patience all degrade together, and a truncated list
  /// the user was told about beats a frozen app.
  static const maxPlaylistEntries = 200;

  /// True once a usable yt-dlp is present. Desktop may need to install one
  /// first; Android ships it inside the APK, so it is available at launch.
  Future<bool> isAvailable();

  /// Human-readable reason [isAvailable] is false, for the setup banner.
  Future<String?> unavailableReason();

  /// Fetches [url] into [directory] using [mode] to pick the streams.
  YtdlpDownload start({
    required String url,
    required String directory,
    required PlaybackMode mode,
    required DownloadQuality quality,
    void Function(YtdlpProgress)? onProgress,
  });

  /// Lists the videos behind a playlist or channel URL, without
  /// downloading any of them.
  ///
  /// Runs `--flat-playlist`, which asks the site for the list only. That
  /// still costs a network round trip — seconds on a long channel — so
  /// callers should show the user something while it runs, and should
  /// only call it for URLs [LinkKind] already says are worth expanding.
  ///
  /// Throws [YtdlpException] when the list cannot be read.
  Future<PlaylistInfo> expand(String url);

  /// The yt-dlp version currently in use, or null when none is usable.
  ///
  /// Both platforms can replace yt-dlp at runtime, independently of the
  /// app itself — desktop downloads a newer binary, Android fetches a
  /// newer Python package — so this is a live value, not a build-time
  /// constant.
  Future<String?> installedVersion();

  /// Pulls a newer yt-dlp. Returns a short status line for the UI.
  Future<String> update();
}
