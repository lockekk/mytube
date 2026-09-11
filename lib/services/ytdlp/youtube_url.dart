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
    final host = uri.host.toLowerCase().replaceFirst(RegExp(r'^(www|m)\.'), '');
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

  /// A canonical `https://www.youtube.com/watch?v=<id>` when [url] is a
  /// recognisable YouTube link, otherwise [url] trimmed and unchanged.
  static String canonicalize(String url) {
    final id = videoIdOf(url);
    return id == null ? url.trim() : 'https://www.youtube.com/watch?v=$id';
  }
}
