import '../../models/queue_item.dart';
import '../ytdlp/ytdlp_backend.dart';

/// One encoding of a Douyin video: a single MP4 carrying both picture
/// and sound, at one size and codec.
class DouyinVariant {
  /// Douyin's own name for it, such as `normal_720_0` or
  /// `adapt_lowest_1440_1`. Stable within one video, so it doubles as
  /// the format id the quality menu asks for.
  final String gearName;
  final int width;
  final int height;
  final bool h265;
  final int? bytes;

  /// Where it can be fetched. Several hosts serving the same file; the
  /// first that answers wins.
  final List<String> urls;

  const DouyinVariant({
    required this.gearName,
    required this.width,
    required this.height,
    required this.h265,
    required this.urls,
    this.bytes,
  });

  /// The short side, which is how resolutions are named: a portrait
  /// 1080x1920 is 1080p.
  int get lines => width < height ? width : height;
}

/// What the Douyin player was given for one video.
///
/// Read from the page as `awemeInfo`, the object douyin-dl-user-js
/// takes its downloads from too. Only the fields this app uses.
class DouyinMedia {
  final String id;
  final String? title;
  final String? author;
  final int? durationSeconds;
  final List<DouyinVariant> variants;

  const DouyinMedia({
    required this.id,
    required this.variants,
    this.title,
    this.author,
    this.durationSeconds,
  });

  /// Reads the JSON the page script hands back. See [DouyinPage].
  factory DouyinMedia.fromJson(Map<String, dynamic> json) {
    final video = (json['video'] as Map?)?.cast<String, dynamic>() ?? const {};
    final variants = <DouyinVariant>[];
    for (final raw in (video['bitRateList'] as List?) ?? const []) {
      if (raw is! Map) continue;
      final b = raw.cast<String, dynamic>();
      // DASH entries are a picture with no sound beside a manifest;
      // everything else is a whole file.
      if ((b['format'] as String?)?.toLowerCase() == 'dash') continue;
      final urls = <String>[
        if (b['playApi'] is String) b['playApi'] as String,
        for (final a in (b['playAddr'] as List?) ?? const [])
          if (a is Map && a['src'] is String) a['src'] as String,
      ].map(_absolute).where((u) => u.isNotEmpty).toSet().toList();
      if (urls.isEmpty) continue;
      final gear = (b['gearName'] as String?) ?? '';
      variants.add(DouyinVariant(
        gearName: gear,
        width: (b['width'] as num?)?.toInt() ?? 0,
        height: (b['height'] as num?)?.toInt() ?? 0,
        h265: b['isH265'] == 1 ||
            gear.toLowerCase().contains('h265') ||
            ((b['format'] as String?) ?? '').toLowerCase().contains('h265'),
        bytes: (b['dataSize'] as num?)?.toInt(),
        urls: urls,
      ));
    }
    // The share page has no list, only the video's id on Douyin's
    // servers. Every size is asked for by it; `playwm` is the
    // watermarked one, so it is never among them. See [DouyinProbe].
    final uri = video['playUri'];
    if (variants.isEmpty && uri is String && uri.isNotEmpty) {
      variants.addAll(_bySize(uri));
    }
    // A video with no list still plays from its default address.
    if (variants.isEmpty) {
      final urls = <String>[
        if (video['playApi'] is String) video['playApi'] as String,
        for (final a in (video['playAddr'] as List?) ?? const [])
          if (a is Map && a['src'] is String) a['src'] as String,
      ].map(_absolute).where((u) => u.isNotEmpty).toSet().toList();
      if (urls.isNotEmpty) {
        variants.add(DouyinVariant(
          gearName: 'default',
          width: (video['width'] as num?)?.toInt() ?? 0,
          height: (video['height'] as num?)?.toInt() ?? 0,
          h265: false,
          urls: urls,
        ));
      }
    }
    final ms = (video['duration'] as num?)?.toInt();
    final desc = (json['desc'] as String?)?.trim();
    return DouyinMedia(
      id: '${json['awemeId']}',
      title: desc == null || desc.isEmpty ? null : desc,
      author: ((json['authorInfo'] as Map?)?['nickname'] as String?)?.trim(),
      durationSeconds: ms == null ? null : (ms / 1000).round(),
      variants: variants,
    );
  }

  /// The variant to download for [mode] at [quality].
  ///
  /// The same rules as yt-dlp's sort for YouTube, so a Douyin link obeys
  /// the setting it is fetched under: as large as the cap allows (the
  /// smallest there is, when everything is above it), H.264 first when
  /// [preferH264] says so, then the bigger file. Sound has no picture to
  /// shrink, so it takes the smallest file whatever the tier.
  DouyinVariant? pick(
    PlaybackMode mode,
    DownloadQuality quality, {
    bool preferH264 = false,
  }) {
    if (variants.isEmpty) return null;
    if (mode == PlaybackMode.audio) {
      // By size where it is known, else by picture, smallest first.
      final sorted = [...variants]
        ..sort((a, b) {
          final byBytes = (a.bytes ?? 0).compareTo(b.bytes ?? 0);
          return byBytes != 0 ? byBytes : a.lines.compareTo(b.lines);
        });
      return sorted.first;
    }
    final cap = quality.cap;
    var pool = cap == null
        ? variants
        : variants.where((v) => v.lines <= cap).toList();
    if (pool.isEmpty) {
      final least = variants.map((v) => v.lines).reduce((a, b) => a < b ? a : b);
      pool = variants.where((v) => v.lines == least).toList();
    }
    if (preferH264 && pool.any((v) => !v.h265)) {
      pool = pool.where((v) => !v.h265).toList();
    }
    final sorted = [...pool]
      ..sort((a, b) {
        final byLines = b.lines.compareTo(a.lines);
        if (byLines != 0) return byLines;
        return (b.bytes ?? 0).compareTo(a.bytes ?? 0);
      });
    return sorted.first;
  }

  /// The best variant in each [Resolution] band, by gear name, for the
  /// quality menu. H.264 only when [preferH264].
  Map<Resolution, String> resolutions({bool preferH264 = false}) {
    final found = <Resolution, DouyinVariant>{};
    for (final v in variants) {
      if (preferH264 && v.h265) continue;
      for (final r in Resolution.values) {
        if (!r.contains(v.lines)) continue;
        final had = found[r];
        if (had == null || (v.bytes ?? 0) > (had.bytes ?? 0)) found[r] = v;
      }
    }
    return {for (final e in found.entries) e.key: e.value.gearName};
  }

  DouyinVariant? byGear(String gearName) {
    for (final v in variants) {
      if (v.gearName == gearName) return v;
    }
    return null;
  }

  /// The sizes Douyin's play address is asked for [uri] by, one per
  /// `ratio`. What each gives is not known until [DouyinProbe] reads
  /// it: the ratio is a request, not a promise. Until then they have no
  /// size, which is how the probe knows them.
  static List<DouyinVariant> _bySize(String uri) {
    final id = Uri.encodeQueryComponent(uri);
    return [
      for (final ratio in const ['1080p', '720p', '540p'])
        DouyinVariant(
          gearName: ratio,
          width: 0,
          height: 0,
          h265: false,
          urls: [
            for (final host in const ['www.iesdouyin.com', 'aweme.snssdk.com'])
              'https://$host/aweme/v1/play/?video_id=$id&ratio=$ratio&line=0',
          ],
        ),
    ];
  }

  /// The page writes some addresses protocol-relative (`//v3-…`).
  static String _absolute(String url) =>
      url.startsWith('//') ? 'https:$url' : url;
}
