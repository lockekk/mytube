import '../../models/queue_item.dart';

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
  /// 0..1, or null before yt-dlp reports a total size.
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

/// What yt-dlp looks like to the rest of the app.
///
/// Two implementations exist because the two families of platform run
/// yt-dlp in fundamentally different ways: desktop spawns the real binary
/// as a child process, while Android calls an in-process Python runtime
/// over JNI (Android sandboxes forbid exec'ing a downloaded binary).
abstract class YtdlpBackend {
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
    void Function(YtdlpProgress)? onProgress,
  });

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
