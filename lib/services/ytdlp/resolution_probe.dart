import 'dart:convert';
import 'dart:math';

import 'ytdlp_backend.dart';

/// One picture format a video is offered in, as [ResolutionProbe] reads
/// it.
class OfferedFormat {
  const OfferedFormat({
    required this.id,
    required this.width,
    required this.height,
    required this.vcodec,
    this.fps,
    this.hdr = false,
  });

  /// yt-dlp's format id, which a download can ask for by name.
  final String id;
  final int width;
  final int height;
  final String vcodec;
  final double? fps;
  final bool hdr;

  /// The short side, which is what a [Resolution] is measured on.
  int get lines => min(width, height);

  /// Android's name for the codec, or null for one no phone is asked
  /// about.
  String? get mime {
    final codec = vcodec.toLowerCase();
    if (codec.startsWith('avc') || codec == 'h264') return 'video/avc';
    if (codec.startsWith('vp09') || codec == 'vp9') {
      return 'video/x-vnd.on2.vp9';
    }
    if (codec.startsWith('av01')) return 'video/av01';
    if (codec.startsWith('hev') || codec.startsWith('hvc')) {
      return 'video/hevc';
    }
    return null;
  }
}

/// Which [Resolution]s a video is offered at, shared by every backend.
///
/// Asked once as an item starts playing, so a size the video does not
/// have is greyed out in the quality menu rather than found out by a
/// download that fails. Reads the page and nothing of the media: a few
/// seconds, and no more data than opening the video's page would cost.
class ResolutionProbe {
  ResolutionProbe._();

  static const _prefix = 'MYTUBE_RES:';

  /// Any format at all. yt-dlp has to select one to print anything, and
  /// the answer is read off the list of every format, which the
  /// selection does not narrow.
  static const format = 'b*';

  static const prints = <String>[
    '$_prefix%(formats.:.{format_id,width,height,vcodec,fps,dynamic_range})j',
  ];

  /// The probe's argument list, for a backend that runs yt-dlp itself.
  static List<String> args(String url) => <String>[
        '--no-playlist',
        '--no-warnings',
        '-f', format,
        for (final template in prints) ...['--print', template],
        '--',
        url.trim(),
      ];

  /// The picture formats in the probe's stdout, worst first as yt-dlp
  /// lists them, or null when it printed nothing usable.
  static List<OfferedFormat>? parse(String stdout) {
    for (final raw in stdout.split('\n')) {
      final line = raw.trim();
      if (!line.startsWith(_prefix)) continue;
      try {
        final formats = jsonDecode(line.substring(_prefix.length));
        if (formats is! List) return null;
        return [
          for (final f in formats)
            if (f case {
                  'format_id': final String id,
                  'width': final int width,
                  'height': final int height,
                  'vcodec': final String vcodec,
                }
                // YouTube's storyboards have a size and no picture codec:
                // they are the thumbnails along the scrubber, not video.
                when vcodec != 'none')
              OfferedFormat(
                id: id,
                width: width,
                height: height,
                vcodec: vcodec,
                fps: (f['fps'] as num?)?.toDouble(),
                hdr: (f['dynamic_range'] as String? ?? 'SDR') != 'SDR',
              ),
        ];
      } on FormatException {
        return null;
      }
    }
    return null;
  }

  /// yt-dlp's `-f` for a picture among [playable] and the best sound to
  /// go with it, or null when there is nothing to go on and the download
  /// should not be narrowed at all.
  ///
  /// A filter rather than a list of ids, so the sort for the user's
  /// tier still picks among them: 720p on mobile data stays 720p.
  static String? selector(Iterable<OfferedFormat> playable) {
    final ids = [for (final f in playable) RegExp.escape(f.id)];
    if (ids.isEmpty) return null;
    final only = "[format_id~='^(${ids.join('|')})\$']";
    return 'bv$only+ba/b$only';
  }

  /// The best of [playable] in each [Resolution], by format id: the last
  /// in its band, since yt-dlp lists the best last.
  static Map<Resolution, String> best(Iterable<OfferedFormat> playable) => {
        for (final f in playable)
          for (final r in Resolution.values)
            if (r.contains(f.lines)) r: f.id,
      };
}
