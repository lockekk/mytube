import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/models/queue_item.dart';
import 'package:mytube/services/ytdlp/ytdlp_backend.dart';

void main() {
  group('preferring H.264', () {
    test('puts the codec ahead of resolution and size', () {
      // Ahead of `res`, or a 4K AV1 stream would still outrank a 1080p
      // H.264 one at Best — which is exactly the trade it exists to stop.
      expect(DownloadQuality.best.sortSpec(PlaybackMode.video, preferH264: true),
          'lang,vcodec:h264,ext:mp4:m4a,acodec:m4a');
      expect(DownloadQuality.small.sortSpec(PlaybackMode.video, preferH264: true),
          'lang,vcodec:h264,res:720,+size,ext:mp4:m4a,acodec:m4a');
    });

    test('leaves the sort alone when off, so other platforms are unchanged', () {
      for (final quality in DownloadQuality.values) {
        expect(quality.sortSpec(PlaybackMode.video, preferH264: false),
            quality.sortSpec(PlaybackMode.video));
      }
    });

    test('means nothing for audio, which has no picture to choose', () {
      for (final quality in DownloadQuality.values) {
        expect(quality.sortSpec(PlaybackMode.audio, preferH264: true),
            quality.sortSpec(PlaybackMode.audio));
      }
    });
  });
}
