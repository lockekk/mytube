import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../core/debug_logger.dart';

/// Looks up the newest published yt-dlp release.
///
/// YouTube breaks extractors often enough that a months-old yt-dlp is
/// the single most likely cause of a download failing, so the app checks
/// rather than waiting for the user to work it out from an HTTP 403.
///
/// The answer is cached: the version is checked at most once a day, and
/// a network failure falls back to the last known value instead of
/// nagging about connectivity.
class YtdlpRelease {
  static const _tag = 'YtdlpRelease';

  static const _kTag = 'ytdlpLatestTag';
  static const _kCheckedAt = 'ytdlpLatestCheckedAt';

  static const _endpoint =
      'https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest';

  YtdlpRelease._();

  /// The newest release version (yt-dlp tags are dates, e.g. 2026.08.19),
  /// or null when it has never been determined.
  ///
  /// Pass [force] to bypass the once-a-day throttle, for an explicit
  /// "check now" from the UI.
  static Future<String?> latest({
    bool force = false,
    Duration maxAge = const Duration(days: 1),
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final cached = prefs.getString(_kTag);
    final checkedAtMs = prefs.getInt(_kCheckedAt) ?? 0;
    final age = DateTime.now().millisecondsSinceEpoch - checkedAtMs;

    if (!force && cached != null && age < maxAge.inMilliseconds) {
      return cached;
    }

    try {
      final response = await http
          .get(Uri.parse(_endpoint), headers: {'Accept': 'application/vnd.github+json'})
          .timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) {
        DebugLogger.log(_tag, 'check failed: HTTP ${response.statusCode}');
        return cached;
      }
      final body = jsonDecode(response.body);
      final tag = (body is Map ? body['tag_name'] : null) as String?;
      if (tag == null || tag.isEmpty) return cached;

      await prefs.setString(_kTag, tag);
      await prefs.setInt(_kCheckedAt, DateTime.now().millisecondsSinceEpoch);
      DebugLogger.log(_tag, 'latest is $tag');
      return tag;
    } catch (e) {
      // Offline is normal and not worth surfacing; the cached answer
      // stays good enough to decide whether an update is worth offering.
      DebugLogger.log(_tag, 'check failed: $e');
      return cached;
    }
  }

  /// True when [installed] is older than [latest].
  ///
  /// yt-dlp versions are `YYYY.MM.DD`, sometimes with a `.N` suffix for
  /// a same-day re-release, so comparing the numeric components in order
  /// is both correct and cheap. Anything unparseable is treated as "not
  /// outdated" — guessing would mean nagging about a version this code
  /// simply does not understand.
  static bool isOutdated({required String? installed, required String? latest}) {
    if (installed == null || latest == null) return false;
    final a = _parts(installed);
    final b = _parts(latest);
    if (a.isEmpty || b.isEmpty) return false;
    for (var i = 0; i < a.length && i < b.length; i++) {
      if (a[i] != b[i]) return a[i] < b[i];
    }
    return a.length < b.length;
  }

  static List<int> _parts(String version) {
    final cleaned = version.trim().replaceFirst(RegExp(r'^v'), '');
    final parts = cleaned.split('.');
    final numbers = <int>[];
    for (final part in parts) {
      final n = int.tryParse(part);
      if (n == null) return const [];
      numbers.add(n);
    }
    return numbers;
  }
}
