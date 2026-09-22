import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/models/queue_item.dart';
import 'package:mytube/services/ytdlp/youtube_url.dart';

QueueItem _item(String url, {String? videoId, String? webpageUrl}) => QueueItem(
      id: 'a',
      url: url,
      title: 'a',
      addedAt: DateTime(2026),
      videoId: videoId,
      webpageUrl: webpageUrl,
    );

void main() {
  group('shareUrl points at the video', () {
    test('a canonical watch link is already the answer', () {
      final item = _item('https://www.youtube.com/watch?v=jNQXAC9IVRw');
      expect(item.shareUrl, 'https://www.youtube.com/watch?v=jNQXAC9IVRw');
    });

    test("yt-dlp's own answer wins once the file is on disk", () {
      // The queued link named a playlist; `--no-playlist` fetched one
      // video out of it. Copying the playlist would hand somebody the
      // wrong thing.
      final item = _item(
        'https://www.youtube.com/playlist?list=PLbpi6ZahtOH4Ln',
        webpageUrl: 'https://www.youtube.com/watch?v=jNQXAC9IVRw',
      );
      expect(item.shareUrl, 'https://www.youtube.com/watch?v=jNQXAC9IVRw');
    });

    test('a YouTube collection resolves through the video id before then',
        () {
      // Same case, but the download has not finished, so all we have is
      // the id the flat-playlist probe reported.
      final item = _item(
        'https://www.youtube.com/playlist?list=PLbpi6ZahtOH4Ln',
        videoId: 'jNQXAC9IVRw',
      );
      expect(item.shareUrl, 'https://www.youtube.com/watch?v=jNQXAC9IVRw');
    });

    test('another site\'s id is never dressed up as a YouTube link', () {
      // yt-dlp reports an %(id)s for every site it supports. A numeric
      // Vimeo id in a watch URL would be a link to nothing.
      final item = _item('https://vimeo.com/showcase/123', videoId: '76979871');
      expect(item.shareUrl, 'https://vimeo.com/showcase/123');
    });

    test('a non-YouTube link is returned as it came', () {
      final item = _item('https://vimeo.com/76979871');
      expect(item.shareUrl, 'https://vimeo.com/76979871');
    });

    test('a non-YouTube item still gets the exact page once fetched', () {
      final item = _item(
        'https://vimeo.com/showcase/123',
        videoId: '76979871',
        webpageUrl: 'https://vimeo.com/76979871',
      );
      expect(item.shareUrl, 'https://vimeo.com/76979871');
    });

    test('junk in the stored field cannot produce a junk link', () {
      final item = _item(
        'https://www.youtube.com/watch?v=jNQXAC9IVRw',
        webpageUrl: 'NA',
      );
      expect(item.shareUrl, startsWith('https://'));
      expect(item.shareUrl, contains('jNQXAC9IVRw'));
    });

    test('survives a save and reload', () {
      final item = _item(
        'https://www.youtube.com/playlist?list=PLbpi6ZahtOH4Ln',
        webpageUrl: 'https://www.youtube.com/watch?v=jNQXAC9IVRw',
      );
      final restored = QueueItem.fromJson(item.toJson());
      expect(restored.shareUrl, 'https://www.youtube.com/watch?v=jNQXAC9IVRw');
    });
  });

  group('every shape a share arrives in resolves to one watch link', () {
    const id = 'jNQXAC9IVRw';
    const shapes = [
      'https://youtu.be/$id?si=trackingcruft',
      'https://www.youtube.com/watch?v=$id&feature=share',
      'https://m.youtube.com/watch?v=$id',
      'https://music.youtube.com/watch?v=$id',
      'https://www.youtube.com/shorts/$id',
      'https://www.youtube.com/live/$id',
      'https://www.youtube.com/embed/$id',
      // A watch link carrying a list is a video first.
      'https://www.youtube.com/watch?v=$id&list=PLbpi6ZahtOH4Ln',
    ];

    for (final shape in shapes) {
      test(shape, () {
        // What the queue stores is what gets copied, so the two have to
        // agree — this is the guarantee the copy action rests on.
        final stored = YoutubeUrl.canonicalize(shape);
        expect(stored, YoutubeUrl.watchUrl(id));
        expect(_item(stored).shareUrl, YoutubeUrl.watchUrl(id));
      });
    }
  });
}
