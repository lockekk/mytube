import 'ytdlp_backend.dart';

/// A failure in one short sentence, for a snackbar or a queue row.
///
/// yt-dlp explains itself at length: the extractor, the video id, a
/// paragraph of advice and a link or two. That belongs in the log, which
/// still gets all of it. A person gets what went wrong in a few words.
String briefError(Object error) {
  final text = (error is YtdlpException ? error.message : '$error').trim();
  final lower = text.toLowerCase();
  for (final (needles, brief) in _known) {
    if (needles.any(lower.contains)) return brief;
  }
  // Anything else: the first sentence of the first line, without
  // "ERROR: [youtube] abc123:" in front of it or a link inside it.
  var line = text
      .split('\n')
      .map((l) => l.trim())
      .firstWhere((l) => l.isNotEmpty, orElse: () => '')
      .replaceFirst(
          RegExp(r'^(\w*(exception|error):\s*)+', caseSensitive: false), '')
      .replaceFirst(RegExp(r'^\[[^\]]+\]\s*([\w-]+:\s*)?'), '')
      .replaceAll(RegExp(r'\s*https?://\S+'), '')
      .trim();
  final stop = line.indexOf('. ');
  if (stop > 0) line = line.substring(0, stop);
  line = line.replaceFirst(RegExp(r'[.:;,\s]+$'), '');
  if (line.isEmpty) return 'Something went wrong.';
  if (line.length > 80) line = '${line.substring(0, 79).trimRight()}…';
  return '${line[0].toUpperCase()}${line.substring(1)}.';
}

/// What yt-dlp says, and what that means. First match wins, so a
/// refusal that arrives as "unable to download webpage" is named for the
/// refusal rather than taken for a dropped connection.
const _known = <(List<String>, String)>[
  (['not a bot', 'sign in to confirm'], "YouTube's bot check stopped it."),
  (['http error 429', 'too many requests'], 'Too many requests. Try later.'),
  (['http error 403'], 'The site refused it.'),
  (['private video'], 'The video is private.'),
  (['members-only', 'join this channel'], 'The video is for members only.'),
  (['confirm your age', 'age-restricted'], 'The video is age-restricted.'),
  (['video unavailable', 'not available in your country'],
      'The video is unavailable.'),
  (['no space left'], 'Storage is full.'),
  ([
    'timed out',
    'failed to resolve',
    'name or service not known',
    'no address associated',
    'network is unreachable',
    'connection refused',
    'connection reset',
    'unable to download webpage',
  ], 'No connection.'),
];
