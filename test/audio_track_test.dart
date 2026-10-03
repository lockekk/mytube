import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/models/queue_item.dart';
import 'package:mytube/services/ytdlp/stream_probe.dart';
import 'package:mytube/services/ytdlp/ytdlp_backend.dart';

/// YouTube now ships AI dubs as ordinary extra audio formats on the same
/// video — a Chinese one carrying an English track, say. Which of them
/// the app fetches is decided entirely by how yt-dlp is asked to sort
/// formats, and the answer has to be the soundtrack the video was
/// published with.
void main() {
  group('the original soundtrack', () {
    test('leads every download sort', () {
      // The regression: yt-dlp sorts by language ahead of everything
      // else, which is what keeps the original on top — but a field
      // named in `-S` outranks that entire default sort. A dub runs a
      // few hundred bytes a second smaller than the track it was made
      // from, so `+size` alone silently chose the dub, and only the
      // Best tier (which sorts by neither size nor bitrate) escaped it.
      for (final quality in DownloadQuality.values) {
        for (final mode in PlaybackMode.values) {
          expect(
            quality.sortSpec(mode),
            startsWith('lang,'),
            reason: '$quality in ${mode.name} must rank language above '
                'the size and resolution fields that follow it',
          );
        }
      }
    });

    test('still leads when H.264 is preferred', () {
      for (final quality in DownloadQuality.values) {
        for (final mode in PlaybackMode.values) {
          expect(quality.sortSpec(mode, preferH264: true), startsWith('lang,'));
        }
      }
    });

    test('is what the probe gets for free, having no sort of its own', () {
      // The preview asks only for a format and prints, so yt-dlp's
      // default sort applies untouched — and that already puts the
      // original first. Adding a sort here would need the same `lang`
      // in front of it, so this guards the reason none is passed.
      for (final mode in PlaybackMode.values) {
        final args = StreamProbe.args(url: 'https://youtu.be/abc', mode: mode);
        expect(args, isNot(contains('-S')));
        expect(args, isNot(contains('--format-sort')));
      }
    });
  });
}
