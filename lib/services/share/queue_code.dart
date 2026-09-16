import 'package:qr/qr.dart';

import '../ytdlp/youtube_url.dart';

/// Carries a queue from one device to another as QR codes.
///
/// Capacity is the constraint the whole design answers to. A QR code
/// holds 2,953 bytes at its absolute largest, and only with the error
/// correction turned down to the minimum. Spelling the queue out as
/// watch URLs costs 43 bytes a video, so about fifty videos is the point
/// at which a code will not encode at all — and long before that it is
/// so dense that a phone cannot read it off a screen.
///
/// Two things follow from that. A YouTube video travels as its bare
/// eleven-character id, a quarter the size of the URL it stands for and
/// the same id [YoutubeUrl.canonicalize] reduces every watch link to
/// anyway. And the list is split across as many codes as it takes, each
/// held to [maxVersion] rather than to the format's ceiling, so every
/// code stays comfortably scannable. A 200-video queue is three easy
/// codes instead of one unreadable one.
///
/// The wire format is one line of space-separated fields:
///
/// ```
/// mytube/q1 <fingerprint> <part>/<total> <token> <token> …
/// ```
///
/// A token is an eleven-character YouTube id, or a whole URL for
/// anything else — yt-dlp handles far more than YouTube, and those links
/// have no short form to reduce to. A space is the separator precisely
/// because a URL cannot contain one.
class QueueCode {
  QueueCode._();

  /// Marks a payload as ours and says which format it is in. A reader
  /// that meets `mytube/q2` one day will know it is out of date rather
  /// than misreading the fields.
  static const marker = 'mytube/q1';

  /// The largest QR version a single code may reach: 117×117 modules.
  ///
  /// Version 40 — the real ceiling, and 177 modules across — fits more
  /// but is a poor thing to point a camera at. Shown at the size a
  /// laptop gives it, each module lands on barely two pixels of the
  /// phone's sensor, which is where scanning goes from instant to
  /// fiddly to failing. Stopping at 25 costs an extra code or two on a
  /// long queue and buys back reliable scanning, which is the only
  /// measure that matters when the alternative is a code nobody can
  /// read.
  static const maxVersion = 25;

  /// Error correction level M — about 15% redundancy.
  ///
  /// Higher levels spend their extra bytes on damage the screen-to-camera
  /// path does not inflict: there is no crease, no ink, no fading, only
  /// glare and focus. Spending them on a lower version instead makes the
  /// modules physically larger, which is what actually helps here.
  static const _errorCorrection = QrErrorCorrectLevel.M;

  /// Ceiling on how many codes one queue may be split into, and so on
  /// the width of the `<part>/<total>` field while packing. Two digits
  /// is roughly eight thousand videos — far past the point where anyone
  /// would still be holding up a phone.
  static const maxParts = 99;

  /// The eleven-character YouTube id, as it travels on the wire.
  static final _idShape = RegExp(r'^[A-Za-z0-9_-]{11}$');

  static final _numbering = RegExp(r'^(\d+)/(\d+)$');

  /// Splits [urls] into the payloads of one or more QR codes, in order.
  ///
  /// Returns an empty list for an empty queue. A URL too long to fit in
  /// a code by itself is skipped rather than being allowed to stop the
  /// rest of the queue travelling — the caller can spot that by
  /// comparing what it passed in against what comes back out.
  static List<String> encode(List<String> urls) {
    final tokens = [for (final url in urls) _tokenFor(url)];
    if (tokens.isEmpty) return const [];

    final fingerprint = _fingerprint(tokens);

    // The header names the part and the total, and the total is not
    // known until the packing is finished. Packing against a header
    // wide enough for the largest total allowed settles the circularity:
    // the real header is never wider than that one, so a chunk that fit
    // while packing still fits once the true numbers are written in.
    final widest = _header(fingerprint, maxParts, maxParts);

    final chunks = <List<String>>[];
    var at = 0;
    while (at < tokens.length && chunks.length < maxParts) {
      final take = _largestFit(tokens, at, widest);
      if (take == 0) {
        // One token over the limit on its own, which takes a URL several
        // hundred characters long. Nothing here can shrink it, and
        // failing the whole hand-off over one oddity would be worse than
        // the rest of the queue arriving intact.
        at++;
        continue;
      }
      chunks.add(tokens.sublist(at, at + take));
      at += take;
    }

    return [
      for (var i = 0; i < chunks.length; i++)
        '${_header(fingerprint, i + 1, chunks.length)} ${chunks[i].join(' ')}',
    ];
  }

  /// Reads one scanned payload, or null when it is not one of ours.
  ///
  /// Null is the answer for every other QR code in the world, which the
  /// camera will happily read while it is being pointed at the right
  /// one, so it has to be an ordinary outcome rather than an error.
  static QueueCodePart? decode(String text) {
    final fields = text.trim().split(RegExp(r'\s+'));
    if (fields.length < 3 || fields.first != marker) return null;

    final numbering = _numbering.firstMatch(fields[2]);
    if (numbering == null) return null;
    final part = int.parse(numbering.group(1)!);
    final total = int.parse(numbering.group(2)!);
    if (part < 1 || total < 1 || part > total) return null;

    return QueueCodePart(
      fingerprint: fields[1],
      part: part,
      total: total,
      urls: [for (final token in fields.skip(3)) ?_urlFor(token)],
    );
  }

  static String _header(String fingerprint, int part, int total) =>
      '$marker $fingerprint $part/$total';

  /// How many of [tokens], starting at [from], fit in one code.
  ///
  /// Binary search rather than adding one at a time: each probe encodes
  /// the candidate payload to find the version it needs, and a long
  /// queue would otherwise pay for that hundreds of times per code.
  /// Adding a token can only ever push the version up, never down, so
  /// the search is sound.
  static int _largestFit(List<String> tokens, int from, String header) {
    var lo = 0;
    var hi = tokens.length - from;
    while (lo < hi) {
      final mid = (lo + hi + 1) ~/ 2;
      final body = tokens.sublist(from, from + mid).join(' ');
      if (_fits('$header $body')) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  /// Whether [payload] encodes within [maxVersion].
  static bool _fits(String payload) {
    try {
      return QrCode.fromData(
            data: payload,
            errorCorrectLevel: _errorCorrection,
          ).typeNumber <=
          maxVersion;
    } catch (_) {
      // Past version 40 the encoder throws instead of answering, which
      // is the same answer as far as this is concerned.
      return false;
    }
  }

  static String _tokenFor(String url) => YoutubeUrl.videoIdOf(url) ?? url.trim();

  static String? _urlFor(String token) {
    if (_idShape.hasMatch(token)) {
      return 'https://www.youtube.com/watch?v=$token';
    }
    // Anything else has to be a URL to be worth queueing. A whole URL is
    // never mistaken for an id: it is far longer than eleven characters
    // and carries a colon and slashes, none of which an id may hold.
    return token.startsWith('http') ? token : null;
  }

  /// A short fingerprint of the list, so parts of two different hand-offs
  /// are never assembled into one queue.
  ///
  /// Derived from the content rather than drawn at random, which means
  /// showing the same queue again produces the same codes: a scan
  /// interrupted half way through can be picked up where it left off
  /// instead of starting over. FNV-1a, folded to four base-36
  /// characters — it is telling two lists apart, not guarding anything.
  static String _fingerprint(List<String> tokens) {
    var hash = 0x811c9dc5;
    for (final unit in tokens.join(' ').codeUnits) {
      hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
    }
    // 36^4, the largest value four characters can spell.
    return (hash % 1679616).toRadixString(36).padLeft(4, '0');
  }
}

/// One scanned code: a slice of a queue, and where it sits in the set.
class QueueCodePart {
  const QueueCodePart({
    required this.fingerprint,
    required this.part,
    required this.total,
    required this.urls,
  });

  /// Identifies the queue this is a part of. See [QueueCode._fingerprint].
  final String fingerprint;

  /// 1-based, so it reads the way the screen says it: "2 of 3".
  final int part;
  final int total;

  final List<String> urls;
}

/// Collects the parts of one hand-off as they are scanned.
///
/// Parts may arrive in any order and the same one over and over — a
/// camera reads whatever is in front of it several times a second, so
/// re-reads are the normal case, not the exception.
class QueueCodeScan {
  final _parts = <int, List<String>>{};

  String? _fingerprint;
  int _total = 0;

  /// Files [part] away, and reports whether it was new.
  ///
  /// A part of a different queue starts the collection over rather than
  /// being refused: the user has gone back and shown a different queue,
  /// and what they are pointing the camera at now is what they mean.
  bool add(QueueCodePart part) {
    if (part.fingerprint != _fingerprint) {
      _parts.clear();
      _fingerprint = part.fingerprint;
      _total = part.total;
    }
    if (_parts.containsKey(part.part)) return false;
    _parts[part.part] = part.urls;
    return true;
  }

  bool get isEmpty => _parts.isEmpty;

  /// How many codes this queue was split into, or 0 before the first scan.
  int get total => _total;

  int get scanned => _parts.length;

  bool get isComplete => _parts.isNotEmpty && _parts.length == _total;

  /// The parts still to be shown, in the order they should be asked for.
  List<int> get missing => [
        for (var i = 1; i <= _total; i++)
          if (!_parts.containsKey(i)) i,
      ];

  /// Everything scanned so far, in queue order.
  ///
  /// Parts are joined by their numbering rather than by arrival, so a
  /// queue scanned back to front still comes out the right way round.
  List<String> get urls => [
        for (var i = 1; i <= _total; i++) ...?_parts[i],
      ];

  void reset() {
    _parts.clear();
    _fingerprint = null;
    _total = 0;
  }
}
