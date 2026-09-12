import 'dart:math' as math;

/// Folds yt-dlp's per-stream percentages into one bar.
///
/// Above 720p YouTube stores picture and sound as separate files, so a
/// best-quality video download is two fetches and a merge. yt-dlp counts
/// each fetch as its own 0-100%, which left alone shows the user two
/// downloads for one video.
///
/// This maps the first pass onto [_pictureShare] of the bar and the
/// second onto what is left. The split is an estimate, not a
/// measurement — picture is the overwhelming majority of the bytes, and
/// yt-dlp reports percentages rather than the two sizes that would be
/// needed to weigh the streams against each other.
class MergedProgress {
  MergedProgress({required this.passes});

  /// How many 0-100% passes to expect: two for a merged video download,
  /// one for audio-only and for a format that arrives pre-merged.
  final int passes;

  /// Where the picture stream is taken to end. Not 50%: sound is a small
  /// fraction of a video's bytes, and a bar that crawls to half and then
  /// sprints is worse than one that is slightly optimistic at the end.
  static const _pictureShare = 0.9;

  /// A percentage only falls this far when a new file started counting.
  /// Smaller dips happen within one file, because yt-dlp's total is an
  /// estimate until the last fragment lands.
  static const _restartDrop = 0.05;

  int _pass = 0;
  double _raw = 0;
  double? _value;

  /// Overall progress after [fraction] (0..1 within the current stream),
  /// or null while nothing has been reported yet.
  double? add(double? fraction) {
    // No percentage means yt-dlp has no total size yet. Holding the bar
    // where it is beats dropping it back to indeterminate mid-download.
    if (fraction == null) return _value;

    if (fraction < _raw - _restartDrop) {
      _pass = math.min(_pass + 1, passes - 1);
    }
    _raw = fraction;

    final last = _pass >= passes - 1;
    final start = _pass == 0 ? 0.0 : _pictureShare;
    final end = last ? 1.0 : _pictureShare;
    final mapped = start + (end - start) * fraction.clamp(0.0, 1.0);

    // The bar is the user's sense of how long is left, so it only ever
    // moves forward, whatever the underlying numbers do.
    _value = math.max(_value ?? 0, mapped);
    return _value;
  }
}
