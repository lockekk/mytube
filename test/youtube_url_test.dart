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

  group('kindOf', () {
    test('a video stays a video even when a playlist rides along', () {
      const urls = [
        'https://www.youtube.com/watch?v=jNQXAC9IVRw',
        'https://www.youtube.com/watch?v=jNQXAC9IVRw&list=PLbpi6ZahtOH4Ln',
        'https://youtu.be/jNQXAC9IVRw?list=PLbpi6ZahtOH4Ln&index=3',
        'https://www.youtube.com/shorts/jNQXAC9IVRw',
        'https://music.youtube.com/watch?v=jNQXAC9IVRw&list=RDAMVMjNQXAC',
      ];
      for (final url in urls) {
        expect(YoutubeUrl.kindOf(url), LinkKind.video, reason: url);
      }
    });

    test('names the link shapes that expand to many videos', () {
      const urls = [
        // No video is singled out, so `--no-playlist` has no tie to break
        // and yt-dlp would walk the whole list.
        'https://www.youtube.com/playlist?list=PLbpi6ZahtOH4Ln',
        'https://music.youtube.com/playlist?list=OLAK5uy_kLm',
        'https://www.youtube.com/watch?list=PLbpi6ZahtOH4Ln',
      ];
      for (final url in urls) {
        expect(YoutubeUrl.kindOf(url), LinkKind.playlist, reason: url);
      }
    });

    test('reads every channel spelling YouTube still serves', () {
      const urls = [
        'https://www.youtube.com/@veritasium',
        'https://www.youtube.com/@veritasium/videos',
        'https://www.youtube.com/c/Veritasium',
        'https://www.youtube.com/channel/UCHnyfMqiRRG1u-2MsSQLbXA',
        'https://www.youtube.com/user/1veritasium',
      ];
      for (final url in urls) {
        expect(YoutubeUrl.kindOf(url), LinkKind.channel, reason: url);
      }
    });

    test('a channel tab named like a video path is still a channel', () {
      // `/shorts/<id>` is a video; `/@name/shorts` is a tab full of them.
      expect(
        YoutubeUrl.kindOf('https://www.youtube.com/@veritasium/shorts'),
        LinkKind.channel,
      );
    });

    test('a TikTok profile expands, a TikTok post does not', () {
      // Queued as one item, a profile link would have yt-dlp fetch every
      // post into a single row: --no-playlist does not narrow a profile.
      expect(YoutubeUrl.kindOf('https://www.tiktok.com/@scout2015'),
          LinkKind.channel);
      expect(YoutubeUrl.kindOf('https://www.tiktok.com/@scout2015?lang=en'),
          LinkKind.channel);
      expect(YoutubeUrl.kindOf('https://m.tiktok.com/@scout2015/'),
          LinkKind.channel);
      expect(
        YoutubeUrl.kindOf(
            'https://www.tiktok.com/@scout2015/video/6718335390845095173'),
        LinkKind.video,
      );
    });

    test('a TikTok short share link is queued as it is', () {
      // What the TikTok app's share button hands over. It always names
      // one post, but only yt-dlp can say which.
      const urls = [
        'https://vm.tiktok.com/ZMabc123/',
        'https://vt.tiktok.com/ZSabc123/',
        'https://www.tiktok.com/t/ZTabc123/',
      ];
      for (final url in urls) {
        expect(YoutubeUrl.kindOf(url), LinkKind.unknown, reason: url);
      }
    });

    test('declines to guess at sites whose shapes it does not know', () {
      // yt-dlp takes hundreds of sites and any of these may well be one
      // track. Only a probe could say, so the shape read stays silent.
      const urls = [
        'https://vimeo.com/22439234',
        'https://soundcloud.com/artist/sets/an-album',
        'https://www.youtube.com/feed/subscriptions',
        'not a url',
      ];
      for (final url in urls) {
        expect(YoutubeUrl.kindOf(url), LinkKind.unknown, reason: url);
      }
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

    test('pulls the link out of the caption TikTok shares with it', () {
      expect(
        YoutubeUrl.firstUrlIn(
          "Check out scout2015's video! #TikTok https://vm.tiktok.com/ZMabc123/",
        ),
        'https://vm.tiktok.com/ZMabc123/',
      );
    });

    test('returns null when the payload holds no link', () {
      expect(YoutubeUrl.firstUrlIn('just some text'), isNull);
    });
  });

  group('startSecondsOf', () {
    test('reads every spelling of a start time', () {
      const cases = {
        'https://youtu.be/jNQXAC9IVRw?si=abc&t=30': 30,
        'https://youtu.be/jNQXAC9IVRw?t=30s': 30,
        'https://www.youtube.com/watch?v=jNQXAC9IVRw&t=1m30s': 90,
        'https://www.youtube.com/watch?v=jNQXAC9IVRw&t=1h2m3s': 3723,
        'https://www.youtube.com/watch?v=jNQXAC9IVRw&t=2m': 120,
        'https://www.youtube.com/embed/jNQXAC9IVRw?start=45': 45,
        'https://www.youtube.com/watch?v=jNQXAC9IVRw#t=12': 12,
        'https://m.youtube.com/watch?v=jNQXAC9IVRw&t=7': 7,
      };
      cases.forEach((url, seconds) {
        expect(YoutubeUrl.startSecondsOf(url), seconds, reason: url);
      });
    });

    test('null when there is none, or none worth having', () {
      for (final url in [
        'https://youtu.be/jNQXAC9IVRw',
        'https://youtu.be/jNQXAC9IVRw?t=0',
        'https://youtu.be/jNQXAC9IVRw?t=soon',
        // Not a video, so nothing to start partway into.
        'https://www.youtube.com/playlist?list=PL123&t=30',
        'https://vimeo.com/123?t=30',
      ]) {
        expect(YoutubeUrl.startSecondsOf(url), isNull, reason: url);
      }
    });

    test('the canonical link drops it, so a re-share is still one item', () {
      expect(
        YoutubeUrl.canonicalize('https://youtu.be/jNQXAC9IVRw?t=30'),
        YoutubeUrl.canonicalize('https://youtu.be/jNQXAC9IVRw'),
      );
    });
  });
}
