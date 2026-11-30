import 'package:http/http.dart' as http;

/// Recognises Douyin links and finds the video each one names.
///
/// The Douyin app shares a caption with a short link in it ("7.64 复制打开
/// 抖音，看看【…】… https://v.douyin.com/k27Qy_oxhrg/ …"). The short link
/// names no video by itself: it redirects to a page whose path carries
/// the video's id, the number everything else here is keyed on.
class DouyinUrl {
  DouyinUrl._();

  static const _shortHosts = {'v.douyin.com', 'v.iesdouyin.com'};
  static const _pageHosts = {'douyin.com', 'iesdouyin.com'};

  /// A Douyin video id: a long decimal number.
  static final _idShape = RegExp(r'^\d{15,22}$');

  /// Whether [url] is a Douyin link of any shape. A pure string read.
  static bool matches(String url) {
    final host = _hostOf(url);
    return host != null &&
        (_shortHosts.contains(host) || _pageHosts.contains(host));
  }

  /// The page a video lives on, which is the queue's lasting name for it.
  static String pageOf(String id) => 'https://www.douyin.com/video/$id';

  /// The share page phones are sent to, where the video's details come
  /// without the desktop site's signed requests.
  static String sharePageOf(String id) => 'https://m.douyin.com/share/video/$id/';

  /// The video id [url] names in its own text, or null when it names
  /// none — a short link, which only the redirect can answer for.
  ///
  /// Knows the page shapes a redirect or a copied address bar give:
  /// `/video/<id>`, `iesdouyin.com/share/video/<id>/`, and the feed's
  /// `?modal_id=<id>`.
  static String? idOf(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || !_pageHosts.contains(_hostOf(url))) return null;
    final modal = uri.queryParameters['modal_id'];
    if (modal != null && _idShape.hasMatch(modal)) return modal;
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    final at = segments.indexOf('video');
    if (at >= 0 && at + 1 < segments.length && _idShape.hasMatch(segments[at + 1])) {
      return segments[at + 1];
    }
    return null;
  }

  /// The video id behind [url], following a short link's redirect when
  /// the link does not carry the id itself.
  ///
  /// One request, no body read: the short link answers with a 302 whose
  /// Location is the share page. Throws [DouyinUrlException] when the
  /// link leads nowhere recognisable, which a photo post (`/note/`) or
  /// an expired link does.
  static Future<String> resolveId(String url, {http.Client? client}) async {
    final direct = idOf(url);
    if (direct != null) return direct;
    if (!_shortHosts.contains(_hostOf(url))) {
      throw DouyinUrlException('Not a Douyin video link: $url');
    }
    final own = client == null;
    final c = client ?? http.Client();
    try {
      var next = Uri.parse(url.trim());
      // The short link has always been one hop, but a second costs
      // nothing to allow for.
      for (var hop = 0; hop < 3; hop++) {
        final request = http.Request('GET', next)
          ..followRedirects = false
          ..headers['User-Agent'] = _mobileUserAgent;
        final response = await c.send(request).timeout(const Duration(seconds: 15));
        await response.stream.drain<void>();
        final location = response.headers['location'];
        if (response.isRedirect && location != null) {
          next = next.resolve(location);
          final id = idOf(next.toString());
          if (id != null) return id;
          if (next.path.contains('/note/')) {
            throw const DouyinUrlException('Photo posts are not supported yet.');
          }
          continue;
        }
        break;
      }
      throw DouyinUrlException('The link does not lead to a video: $url');
    } finally {
      if (own) c.close();
    }
  }

  /// What the short link is asked with: the app's own share target is a
  /// phone browser, and that is the client it redirects most plainly.
  static const _mobileUserAgent =
      'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) '
      'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1';

  static String? _hostOf(String url) {
    final host = Uri.tryParse(url.trim())?.host.toLowerCase();
    if (host == null || host.isEmpty) return null;
    return host.startsWith('www.') ? host.substring(4) : host;
  }
}

class DouyinUrlException implements Exception {
  final String message;
  const DouyinUrlException(this.message);

  @override
  String toString() => message;
}
