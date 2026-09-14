import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/services/ytdlp/playlist_probe.dart';

/// Builds a probe line in the order [PlaylistProbe.template] prints.
String line({
  String id = 'jNQXAC9IVRw',
  String duration = '19.0',
  String playlist = 'Sunday Mix',
  String url = 'https://www.youtube.com/watch?v=jNQXAC9IVRw',
  String title = 'Me at the zoo',
}) =>
    '${PlaylistProbe.linePrefix}$id\t$duration\t$playlist\t$url\t$title';

void main() {
  group('parse', () {
    test('reads a flat-playlist listing', () {
      final info = PlaylistProbe.parse(
        [line(), line(id: 'abcdefghijk', title: 'Second', duration: '212.0')]
            .join('\n'),
        fallbackTitle: 'unused',
        limit: 200,
      );

      expect(info.title, 'Sunday Mix');
      expect(info.truncated, isFalse);
      expect(info.entries, hasLength(2));
      expect(info.entries.first.videoId, 'jNQXAC9IVRw');
      expect(info.entries.first.title, 'Me at the zoo');
      expect(info.entries.first.durationSeconds, 19);
      expect(info.entries[1].durationSeconds, 212);
    });

    test('a tab inside a title does not shift the other fields', () {
      // Why the title is printed last: everything before it is
      // positional, so only the title can absorb a stray separator.
      final info = PlaylistProbe.parse(
        line(title: 'Part one\tPart two'),
        fallbackTitle: 'unused',
        limit: 200,
      );
      expect(info.entries.single.title, 'Part one\tPart two');
      expect(info.entries.single.durationSeconds, 19);
    });

    test('treats NA as the missing value yt-dlp means by it', () {
      final info = PlaylistProbe.parse(
        line(duration: 'NA', playlist: 'NA'),
        fallbackTitle: 'the playlist URL',
        limit: 200,
      );
      expect(info.entries.single.durationSeconds, isNull);
      expect(info.title, 'the playlist URL');
    });

    test('rebuilds a missing URL from a YouTube id', () {
      final info = PlaylistProbe.parse(
        line(url: 'NA'),
        fallbackTitle: 'unused',
        limit: 200,
      );
      expect(
        info.entries.single.url,
        'https://www.youtube.com/watch?v=jNQXAC9IVRw',
      );
    });

    test('drops an entry that leaves nothing to download', () {
      // No URL, and an id that is not a YouTube one — guessing a link
      // from it would queue a row that can only ever fail.
      final info = PlaylistProbe.parse(
        line(id: '12345', url: 'NA'),
        fallbackTitle: 'unused',
        limit: 200,
      );
      expect(info.entries, isEmpty);
    });

    test('ignores anything that is not one of our lines', () {
      final info = PlaylistProbe.parse(
        ['[youtube:tab] Extracting URL: …', line(), 'WARNING: something']
            .join('\n'),
        fallbackTitle: 'unused',
        limit: 200,
      );
      expect(info.entries, hasLength(1));
    });

    test('reports truncation using the one entry past the cap', () {
      final info = PlaylistProbe.parse(
        [line(id: 'aaaaaaaaaaa'), line(id: 'bbbbbbbbbbb'), line(id: 'ccccccccccc')]
            .join('\n'),
        fallbackTitle: 'unused',
        limit: 2,
      );
      expect(info.truncated, isTrue);
      expect(info.entries, hasLength(2));
      expect(info.entries.last.videoId, 'bbbbbbbbbbb');
    });

    test('a list exactly at the cap is not truncated', () {
      final info = PlaylistProbe.parse(
        [line(id: 'aaaaaaaaaaa'), line(id: 'bbbbbbbbbbb')].join('\n'),
        fallbackTitle: 'unused',
        limit: 2,
      );
      expect(info.truncated, isFalse);
      expect(info.entries, hasLength(2));
    });

    test('empty output is an empty playlist, not a crash', () {
      final info =
          PlaylistProbe.parse('', fallbackTitle: 'x', limit: 200);
      expect(info.isEmpty, isTrue);
    });
  });
}
