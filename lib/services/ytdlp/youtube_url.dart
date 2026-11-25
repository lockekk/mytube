/// What a link points at, judged from its shape alone.
///
/// The distinction that matters to the queue is one-video versus
/// many-videos: an item holds a single file, so a link that expands to a
/// whole playlist or channel needs handling of its own rather than being
/// queued as though it were a video.
enum LinkKind {
  /// Exactly one video. A `list=` alongside it is context, not content —
  /// [YoutubeUrl.canonicalize] drops it, and yt-dlp's `--no-playlist`
  /// would ignore it regardless.
  video,

  /// A playlist, mix or radio: many videos, none of them singled out.
  playlist,

  /// A channel, or one of its tabs. Also many videos.
  channel,

  /// Not recognisably YouTube, so the shape says nothing. See
  /// [YoutubeUrl.kindOf] for why that is an answer rather than a refusal.
  unknown,
}

/// Normalises the URLs the YouTube share sheet hands over.
///
/// A share carries tracking cruft (`?si=`, `&feature=share`) and one of
/// several host/path shapes. Reducing them to a canonical watch URL keeps
/// the queue from holding the same video twice under two spellings.
class YoutubeUrl {
  YoutubeUrl._();

  static final _urlInText = RegExp(r'https?://\S+');

  /// The 11-character YouTube id: letters, digits, dash, underscore.
  static final _idShape = RegExp(r'^[A-Za-z0-9_-]{11}$');

  /// First path segment of a channel page. `/@handle` is the modern
  /// spelling; these are the older ones YouTube still serves.
  static const _channelRoots = {'c', 'channel', 'user'};

  /// Pulls the first http(s) URL out of shared text. YouTube shares a
  /// caption plus the link ("Watch this video ... https://youtu.be/xyz"),
  /// so the whole payload is rarely a bare URL.
  static String? firstUrlIn(String text) => _urlInText.firstMatch(text)?.group(0);

  /// The video id when [url] is recognisably YouTube, else null. Non-YouTube
  /// URLs are still queueable — yt-dlp supports far more sites — they just
  /// don't get a canonical form here.
  static String? videoIdOf(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return null;
    final host = _hostOf(uri);
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();

    if (host == 'youtu.be') {
      return segments.isNotEmpty && _idShape.hasMatch(segments.first)
          ? segments.first
          : null;
    }
    if (host != 'youtube.com' && host != 'music.youtube.com') return null;

    final queryId = uri.queryParameters['v'];
    if (queryId != null && _idShape.hasMatch(queryId)) return queryId;

    // /shorts/<id>, /live/<id>, /embed/<id>
    if (segments.length >= 2 &&
        const {'shorts', 'live', 'embed', 'v'}.contains(segments.first) &&
        _idShape.hasMatch(segments[1])) {
      return segments[1];
    }
    return null;
  }

  /// What [url] points at, as far as its shape can say.
  ///
  /// A pure string read — no network — so it is cheap enough to run on
  /// every share. It is decisive for YouTube, which is the traffic this
  /// app actually sees.
  ///
  /// The one exception is a TikTok profile, whose shape is as plain as a
  /// YouTube channel's and which would otherwise be queued as one item.
  ///
  /// Every other site answers [LinkKind.unknown] rather than a guess: a
  /// Vimeo or SoundCloud link is as likely to be one track as a set, and
  /// only asking yt-dlp (`--flat-playlist`) could settle it. Callers
  /// should read unknown as "queue it and see", which is what the app did
  /// before this existed.
  static LinkKind kindOf(String url) {
    // A watch URL that also carries `list=` is a video first: the id names
    // one video, and that is the one the user shared.
    if (videoIdOf(url) != null) return LinkKind.video;

    final uri = Uri.tryParse(url.trim());
    if (uri == null) return LinkKind.unknown;
    final host = _hostOf(uri);
    if (host == 'tiktok.com') return _tiktokKindOf(uri);
    if (host != 'youtube.com' &&
        host != 'music.youtube.com' &&
        host != 'youtu.be') {
      return LinkKind.unknown;
    }

    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    final first = segments.isEmpty ? '' : segments.first;

    if (first == 'playlist') return LinkKind.playlist;
    // `watch?list=…` with no `v=`, or a `youtu.be` link whose id was
    // unusable: YouTube opens both at whatever the list starts with, and
    // yt-dlp walks the whole list because `--no-playlist` only breaks the
    // tie on URLs that name a video too.
    if (uri.queryParameters['list'] != null) return LinkKind.playlist;
    if (first.startsWith('@') || _channelRoots.contains(first)) {
      return LinkKind.channel;
    }
    return LinkKind.unknown;
  }

  /// `tiktok.com/@user` is the profile, many videos; `@user/video/<id>`
  /// is one of them. Short share links (`vm.tiktok.com`, `tiktok.com/t/`)
  /// always point at a single post, so they stay unknown and are queued
  /// as they are.
  static LinkKind _tiktokKindOf(Uri uri) {
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty || !segments.first.startsWith('@')) {
      return LinkKind.unknown;
    }
    return segments.length == 1 ? LinkKind.channel : LinkKind.video;
  }

  /// The start time a YouTube link carries, in seconds, or null when it
  /// carries none.
  ///
  /// YouTube's share sheet adds `t=30` when "Start at" is ticked, and
  /// links seen elsewhere spell it `t=1m30s`, `t=1h2m3s`, `start=90`
  /// (embeds) or `#t=30`. [canonicalize] drops all of them, so this has
  /// to be read from the link as it arrived.
  static int? startSecondsOf(String url) {
    if (videoIdOf(url) == null) return null;
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return null;
    Map<String, String> fragment;
    try {
      fragment = Uri.splitQueryString(uri.fragment);
    } catch (_) {
      fragment = const {};
    }
    final raw = uri.queryParameters['t'] ??
        uri.queryParameters['start'] ??
        fragment['t'];
    if (raw == null) return null;
    final parts = _timeShape.firstMatch(raw.trim().toLowerCase());
    if (parts == null) return null;
    int part(int i) => int.tryParse(parts.group(i) ?? '') ?? 0;
    final seconds = part(1) * 3600 + part(2) * 60 + part(3);
    return seconds > 0 ? seconds : null;
  }

  /// `90`, `90s`, `1m30s`, `1h2m3s`, and any of those parts alone.
  static final _timeShape = RegExp(r'^(?:(\d+)h)?(?:(\d+)m)?(?:(\d+)s?)?$');

  /// A canonical `https://www.youtube.com/watch?v=<id>` when [url] is a
  /// recognisable YouTube link, otherwise [url] trimmed and unchanged.
  static String canonicalize(String url) {
    final id = videoIdOf(url);
    return id == null ? url.trim() : watchUrl(id);
  }

  /// The canonical watch URL for a known-good video [id].
  static String watchUrl(String id) => 'https://www.youtube.com/watch?v=$id';

  /// The watch URL for [id] when it has the shape of a YouTube video id,
  /// else null.
  ///
  /// The shape check is the whole point: yt-dlp reports an `%(id)s` for
  /// every site it supports, and a numeric Vimeo id dropped into a
  /// YouTube watch URL would be a link to nothing.
  static String? watchUrlIfVideoId(String? id) =>
      id != null && _idShape.hasMatch(id) ? watchUrl(id) : null;

  /// True when [url] is on a YouTube host, whatever it points at —
  /// a video, a playlist, a channel tab.
  static bool isYoutube(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return false;
    final host = _hostOf(uri);
    return host == 'youtube.com' ||
        host == 'music.youtube.com' ||
        host == 'youtu.be';
  }

  static String _hostOf(Uri uri) =>
      uri.host.toLowerCase().replaceFirst(RegExp(r'^(www|m)\.'), '');
}
