import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/services/ytdlp/ytdlp_backend.dart';
import 'package:mytube/services/ytdlp/ytdlp_errors.dart';

void main() {
  test("names YouTube's bot check rather than repeat its advice", () {
    // As it reached a snackbar on a Pixel, 2026-10-27.
    const raw = 'ERROR: [youtube] 4T9ClRYG7wQ: Sign in to confirm you’re not '
        'a bot. Use --cookies-from-browser or --cookies for the '
        'authentication. See  https://github.com/yt-dlp/yt-dlp/wiki/FAQ#how-do-i-pass-cookies-to-yt-dlp  '
        'for how to manually pass cookies.\n';
    expect(briefError(const YtdlpException(raw)),
        "YouTube's bot check stopped it.");
  });

  test('names a refusal before taking it for a lost connection', () {
    expect(
        briefError(const YtdlpException(
            'ERROR: [youtube] abc: Unable to download webpage: HTTP Error 403: Forbidden')),
        'The site refused it.');
    expect(
        briefError(const YtdlpException(
            'ERROR: [youtube] abc: Unable to download webpage: <urlopen error [Errno 7] No address associated with hostname>')),
        'No connection.');
  });

  test('cuts anything else to its first sentence, without the prefix', () {
    expect(
        briefError(const YtdlpException(
            'ERROR: [generic] xyz: Something odd happened here. More detail '
            'follows at https://example.com/help\nand another line')),
        'Something odd happened here.');
    expect(briefError(Exception('could not reach the release feed')),
        'Could not reach the release feed.');
    expect(briefError(''), 'Something went wrong.');
  });

  test('keeps a long line to one snackbar line', () {
    final brief = briefError(YtdlpException('x' * 300));
    expect(brief.length, lessThanOrEqualTo(82));
    expect(brief, endsWith('….'));
  });
}
