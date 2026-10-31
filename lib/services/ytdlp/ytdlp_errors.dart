import '../../l10n/l10n.dart';
import 'ytdlp_backend.dart';

/// A failure in one short sentence, for a snackbar or a queue row.
///
/// yt-dlp explains itself at length: the extractor, the video id, a
/// paragraph of advice and a link or two. That belongs in the log, which
/// still gets all of it. A person gets what went wrong in a few words.
String briefError(Object error) {
  final text = (error is YtdlpException ? error.message : '$error').trim();
  final lower = text.toLowerCase();
  final l10n = L10n.current;
  for (final (needles, brief) in _known) {
    if (needles.any(lower.contains)) return brief(l10n);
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
  if (line.isEmpty) return l10n.errSomethingWrong;
  if (line.length > 80) line = '${line.substring(0, 79).trimRight()}…';
  return '${line[0].toUpperCase()}${line.substring(1)}.';
}

/// What yt-dlp says, and what that means. First match wins, so a
/// refusal that arrives as "unable to download webpage" is named for the
/// refusal rather than taken for a dropped connection.
final _known = <(List<String>, String Function(AppLocalizations))>[
  (['not a bot', 'sign in to confirm'], (l) => l.errBotCheck),
  (['http error 429', 'too many requests'], (l) => l.errTooManyRequests),
  (['http error 403'], (l) => l.errRefused),
  (['private video'], (l) => l.errPrivate),
  (['members-only', 'join this channel'], (l) => l.errMembersOnly),
  (['confirm your age', 'age-restricted'], (l) => l.errAgeRestricted),
  (['video unavailable', 'not available in your country'],
      (l) => l.errUnavailable),
  (['no space left'], (l) => l.errStorageFull),
  ([
    'timed out',
    'failed to resolve',
    'name or service not known',
    'no address associated',
    'network is unreachable',
    'connection refused',
    'connection reset',
    'unable to download webpage',
  ], (l) => l.errNoConnection),
  // The app's own refusals. Thrown in English, which is what the log
  // wants, and put in the reader's language here.
  (['sizes are on wi-fi only'], (l) => l.errSizesWifiOnly),
  (['this device can play'], (l) => l.errNotPlayableHere),
  (['nothing in that playlist'], (l) => l.errEmptyPlaylist),
  (['could not read that playlist'], (l) => l.errPlaylistUnreadable),
  (['nothing to stream for that link'], (l) => l.errNothingToStream),
  (['could not read the qualities'], (l) => l.errQualitiesUnreadable),
];
