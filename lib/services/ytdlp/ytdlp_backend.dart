import '../../models/queue_item.dart';
import 'growing_picture.dart';

export 'growing_picture.dart' show GrowingPicture;

/// How much to spend, in bytes, on a download.
///
/// Lives here rather than with the settings because it is part of what
/// a backend is asked for, and both backends have to agree on it.
enum DownloadQuality {
  /// Whatever YouTube serves at its best, merged. Large.
  best(label: 'Best', cap: null),

  /// Enough for a phone screen at a fraction of the bytes.
  small(label: '720p', cap: 720),

  /// For talks and anything where the picture barely matters.
  smallest(label: '360p', cap: 360);

  const DownloadQuality({required this.label, required this.cap});

  /// Short name for a segmented button, and the only text Settings
  /// shows for it. A resolution names itself.
  final String label;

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
  ///
  /// Every spec leads with `lang`, which is how the video's own
  /// soundtrack is kept ahead of a dub of it. YouTube now ships AI
  /// dubs as ordinary extra audio formats — a Chinese video carrying an
  /// English one, say — and yt-dlp's default sort already puts the
  /// original first. But fields named in `-S` outrank that entire
  /// default, so `+size` on its own silently reversed it: a dub runs a
  /// few hundred bytes a second smaller than the track it was made
  /// from, so every tier below Best fetched the dub. Naming `lang` here
  /// puts it back above the size and resolution fields that follow.
  ///
  /// [preferH264] puts H.264 ahead of resolution. Phones decode it in
  /// hardware, where AV1 and VP9 — what YouTube serves above 1080p, and
  /// often below — fall to the CPU on all but the newest of them. The
  /// cost is the picture: YouTube's H.264 stops at 1080p.
  String sortSpec(PlaybackMode mode, {bool preferH264 = false}) {
    if (mode == PlaybackMode.audio) {
      // Audio carries no picture to shrink, so the cap does nothing
      // here. Anything but Best prefers the smaller file, and the
      // smallest tier also prefers a lower bitrate.
      return switch (this) {
        DownloadQuality.best => 'lang,ext:m4a:mp4,acodec:m4a',
        DownloadQuality.small => 'lang,+size,ext:m4a:mp4,acodec:m4a',
        DownloadQuality.smallest => 'lang,+abr,+size,ext:m4a:mp4,acodec:m4a',
      };
    }
    final codec = preferH264 ? 'vcodec:h264,' : '';
    final cap = this.cap;
    if (cap == null) return 'lang,${codec}ext:mp4:m4a,acodec:m4a';
    return 'lang,${codec}res:$cap,+size,ext:mp4:m4a,acodec:m4a';
  }
}

/// A picture size the player can switch a downloaded video to.
///
/// Asked for strictly, unlike [DownloadQuality]: by the id of the one
/// format [ResolutionProbe] found the video has at that size and the
/// device can play, never quietly something less.
///
/// Each is a band of sizes measured on the short side, the way YouTube
/// names them: a film cut at 3840x1600 is still 4K, and a Short at
/// 1080x1920 is 1080p.
enum Resolution {
  uhd(label: '4K', above: 1440),
  qhd(label: '2K', above: 1080, upTo: 1440),
  fhd(label: '1080p', above: 720, upTo: 1080);

  const Resolution({required this.label, required this.above, this.upTo});

  final String label;
  final int above;
  final int? upTo;

  /// Whether a picture whose short side is [lines] falls in this band.
  bool contains(int lines) => lines > above && (upTo == null || lines <= upTo!);
}

/// A playable URL for a video whose file is not on disk yet.
///
/// yt-dlp can resolve one of these in a second or so without fetching
/// any media, which is the whole trick behind starting playback before
/// the download finishes.
///
/// [headers] matters: the site hands out URLs bound to the client that
/// asked for them, and mpv fetching one with its own default User-Agent
/// is a reliable way to earn a 403.
class StreamSource {
  final String url;

  /// A second URL carrying the sound, when [url] is video with none of
  /// its own. YouTube serves this app no format with both streams in
  /// one file, so a preview that shows a picture is always two
  /// requests; the player is told to pull them together.
  final String? audioUrl;

  final Map<String, String> headers;

  const StreamSource({
    required this.url,
    this.audioUrl,
    this.title,
    this.headers = const {},
  });

  /// What the video is called, when the probe managed to read it.
  ///
  /// A queued link is titled with its own URL until the download
  /// reports the real name, which is a long time to look at a URL when
  /// the thing is already playing. The probe has the answer seconds
  /// earlier and may as well pass it on.
  final String? title;

  /// True when this is a picture that needs [audioUrl] alongside it.
  bool get isPair => audioUrl != null;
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

  /// The picture of a merged video download, while it is being written
  /// and after. Null for a download that has none of its own.
  final GrowingPicture? picture;

  const YtdlpProgress({this.fraction, this.line, this.picture});
}

class YtdlpResult {
  final String filePath;

  /// The sound, when it arrived as a file of its own. iOS only: see
  /// [QueueItem.audioPath].
  final String? audioPath;
  final String? title;
  final String? videoId;
  final int? durationSeconds;
  final int? fileSizeBytes;

  /// yt-dlp's `%(webpage_url)s`: the page this video actually lives on.
  ///
  /// Authoritative in a way the queued URL is not. A link can name a
  /// playlist, a channel tab, or a site whose URL scheme this app knows
  /// nothing about, and `--no-playlist` then downloads *one* video from
  /// it — this says which one.
  final String? webpageUrl;

  /// What [YtdlpBackend.resolutions] would have said, when the download
  /// found it out on the way: Android checks what the phone can play
  /// before it fetches a picture.
  final Map<Resolution, String>? resolutions;

  const YtdlpResult({
    required this.filePath,
    this.audioPath,
    this.title,
    this.videoId,
    this.durationSeconds,
    this.fileSizeBytes,
    this.webpageUrl,
    this.resolutions,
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

  /// Format selector for [resolveStream].
  ///
  /// `b*[protocol^=http]` is a single file delivered over plain HTTP:
  /// no DASH pair to mux and no HLS manifest to walk, which is what
  /// makes it openable by the player as-is.
  ///
  /// With a JavaScript runtime present, YouTube serves this app nothing
  /// progressive at all — every format is video-only or audio-only — so
  /// there is usually no single file carrying both. A bare `b` fallback
  /// cannot cover that (`b` means "best format with both streams in one
  /// file"), which is why the preview used to fail outright with
  /// "Requested format is not available" for every video.
  ///
  /// So video asks for a *pair* and lets the player pull the two
  /// together, falling back to sound alone if even that is unavailable.
  /// 720p h264 rather than the best on offer: this is a few seconds of
  /// stopgap while the real file downloads, and 1080p AV1 costs more to
  /// start and decode than it is worth here.
  static String previewFormat(PlaybackMode mode) =>
      mode == PlaybackMode.audio
          ? 'ba[protocol^=http]/ba/b'
          : 'b*[protocol^=http][vcodec!=none][acodec!=none]'
              '/bv*[protocol^=http][height<=720][vcodec^=avc1]+ba[protocol^=http]'
              '/bv*[protocol^=http][height<=720]+ba[protocol^=http]'
              '/ba[protocol^=http]/ba';

  /// True once a usable yt-dlp is present. Desktop may need to install one
  /// first; Android ships it inside the APK, so it is available at launch.
  Future<bool> isAvailable();

  /// Human-readable reason [isAvailable] is false, for the setup banner.
  Future<String?> unavailableReason();

  /// Fetches [url] into [directory] using [mode] to pick the streams.
  /// See [DownloadQuality.sortSpec] for [preferH264].
  ///
  /// [format] replaces the video selector, with no fallback: see
  /// [Resolution]. The sort still orders what it lets through.
  YtdlpDownload start({
    required String url,
    required String directory,
    required PlaybackMode mode,
    required DownloadQuality quality,
    bool preferH264 = false,
    String? format,
    void Function(YtdlpProgress)? onProgress,
  });

  /// Resolves a URL that can be played *now*, without downloading.
  ///
  /// Asks the site for a format that needs no muxing: audio mode takes
  /// the best audio stream, video mode takes the best *progressive*
  /// format -- one file carrying both tracks. That caps the picture
  /// well below what [start] will eventually fetch, and deliberately
  /// so. This is the copy the user watches for the first minute while
  /// the real one downloads behind it; a preview that plays is worth
  /// more than a better one that is not ready.
  ///
  /// Costs a network round trip of about a second. Throws
  /// [YtdlpException] when no such format can be resolved -- which
  /// callers should treat as "wait for the download", not as an error
  /// worth showing.
  Future<StreamSource> resolveStream(String url, PlaybackMode mode);

  /// The [Resolution]s [url] is offered at in a format this device can
  /// play, each with the id of the best such format, read from its page
  /// without fetching any media. See [ResolutionProbe].
  ///
  /// Throws [YtdlpException] when the page cannot be read.
  Future<Map<Resolution, String>> resolutions(String url);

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
