/// The picture of a video download, readable while yt-dlp is still
/// writing it.
///
/// A best-quality video download is two fetches and a merge: the picture
/// first, then the sound, then ffmpeg putting the two in one file. The
/// picture alone is most of the bytes and most of the wait, and it is
/// written front to back into a file that mpv can play as it grows. That
/// lets the player leave a low-resolution stream for the real picture
/// long before the merged file exists. See
/// [PlayerService.offerGrowingPicture].
class GrowingPicture {
  const GrowingPicture({required this.path, required this.fraction});

  /// The picture on disk: yt-dlp's `.part` while it is being written,
  /// and the finished file once it has been renamed.
  final String path;

  /// How much of the picture is on disk, 0..1, by bytes.
  final double fraction;

  bool get complete => fraction >= 1;
}

/// Picks the picture out of a download's output, for [GrowingPicture].
///
/// Shared by both backends, which see the same yt-dlp lines: the desktop
/// one reads them off the process, the Android one gets them over the
/// channel.
class PictureWatch {
  static final _destination =
      RegExp(r'^\[download\]\s+Destination:\s+(.+)$');

  /// The name yt-dlp gives one half of a merged download:
  /// `<name>.f<format id>.<ext>`. A download that arrives as a single
  /// file has no `.f<id>` in its name, and has its sound inside it.
  ///
  /// MP4 only. It is what both platforms' sorts ask for, and the only
  /// container whose growing file has been played and seeked through
  /// here (YouTube's are fragmented, with the index at the front).
  static final _picture = RegExp(r'\.f[0-9A-Za-z_-]+\.mp4$');

  String? _path;
  double _fraction = 0;
  bool _complete = false;

  /// Takes one line of yt-dlp's output.
  ///
  /// yt-dlp fetches the formats of `bestvideo+bestaudio` in that order,
  /// so the first half it announces is the picture, and announcing the
  /// next one means the picture is finished.
  void line(String line) {
    final match = _destination.firstMatch(line.trim());
    if (match == null) return;
    final path = match.group(1)!.trim();
    if (_path == null) {
      if (_picture.hasMatch(path)) _path = path;
    } else {
      _complete = true;
    }
  }

  /// Takes a percentage for the file being fetched now, 0..1.
  void progress(double? fraction) {
    if (fraction == null || _path == null || _complete) return;
    _fraction = fraction.clamp(0.0, 1.0);
  }

  /// The picture as it stands, or null when this download has none of
  /// its own: sound only, or a single file with both inside.
  GrowingPicture? get current {
    final path = _path;
    if (path == null) return null;
    return _complete
        ? GrowingPicture(path: path, fraction: 1)
        : GrowingPicture(path: '$path.part', fraction: _fraction);
  }
}
