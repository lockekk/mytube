import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/services/ytdlp/youtube_url.dart';

void main() {
  group('videoIdOf', () {
    test('reads the id from every share shape YouTube produces', () {
      const cases = {
        'https://www.youtube.com/watch?v=jNQXAC9IVRw': 'jNQXAC9IVRw',
        'https://youtu.be/jNQXAC9IVRw': 'jNQXAC9IVRw',
        'https://m.youtube.com/watch?v=jNQXAC9IVRw': 'jNQXAC9IVRw',
        'https://www.youtube.com/shorts/jNQXAC9IVRw': 'jNQXAC9IVRw',
        'https://www.youtube.com/live/jNQXAC9IVRw': 'jNQXAC9IVRw',
        'https://music.youtube.com/watch?v=jNQXAC9IVRw': 'jNQXAC9IVRw',
      };
      cases.forEach((url, id) {
        expect(YoutubeUrl.videoIdOf(url), id, reason: url);
      });
    });

    test('ignores the tracking parameters a real share carries', () {
      expect(
        YoutubeUrl.videoIdOf('https://youtu.be/jNQXAC9IVRw?si=AbCdEfG&t=42'),
        'jNQXAC9IVRw',
      );
    });

    test('returns null for non-YouTube and malformed links', () {
      expect(YoutubeUrl.videoIdOf('https://vimeo.com/22439234'), isNull);
      expect(YoutubeUrl.videoIdOf('https://www.youtube.com/'), isNull);
      expect(YoutubeUrl.videoIdOf('not a url'), isNull);
      // Eleven characters is the id shape; anything else is not an id.
      expect(YoutubeUrl.videoIdOf('https://youtu.be/tooshort'), isNull);
    });
  });

  group('canonicalize', () {
    test('collapses the share spellings onto one watch URL', () {
      const canonical = 'https://www.youtube.com/watch?v=jNQXAC9IVRw';
      expect(
        YoutubeUrl.canonicalize('https://youtu.be/jNQXAC9IVRw?si=xyz'),
        canonical,
      );
      expect(
        YoutubeUrl.canonicalize('https://m.youtube.com/watch?v=jNQXAC9IVRw'),
        canonical,
      );
    });

    test('leaves a non-YouTube link alone so yt-dlp can still take it', () {
      expect(
        YoutubeUrl.canonicalize('  https://vimeo.com/22439234  '),
        'https://vimeo.com/22439234',
      );
    });
  });

  group('firstUrlIn', () {
    test('pulls the link out of the caption YouTube shares with it', () {
      expect(
        YoutubeUrl.firstUrlIn(
          'Watch "Me at the zoo" on YouTube https://youtu.be/jNQXAC9IVRw',
        ),
        'https://youtu.be/jNQXAC9IVRw',
      );
    });

    test('returns null when the payload holds no link', () {
      expect(YoutubeUrl.firstUrlIn('just some text'), isNull);
    });
  });
}
