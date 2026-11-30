import '../services/douyin/douyin_url.dart';
import '../services/ytdlp/youtube_url.dart';

/// The site a queued link came from, for the small tag on its row.
enum VideoSource {
  youtube,
  douyin,
  bilibili,
  tiktok,

  /// Any other site yt-dlp takes. Its tag is the site's own address.
  other;

  static VideoSource of(String url) {
    if (YoutubeUrl.isYoutube(url)) return youtube;
    if (DouyinUrl.matches(url)) return douyin;
    final host = hostOf(url);
    if (host == null) return other;
    if (host == 'b23.tv' || _within(host, 'bilibili.com')) return bilibili;
    if (_within(host, 'tiktok.com')) return tiktok;
    return other;
  }

  /// [url]'s host without a leading `www.` or `m.`, or null when it has
  /// none.
  static String? hostOf(String url) {
    final host = Uri.tryParse(url.trim())?.host.toLowerCase();
    if (host == null || host.isEmpty) return null;
    return host.replaceFirst(RegExp(r'^(www|m)\.'), '');
  }

  static bool _within(String host, String site) =>
      host == site || host.endsWith('.$site');
}
