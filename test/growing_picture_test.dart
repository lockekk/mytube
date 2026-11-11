import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/services/ytdlp/growing_picture.dart';

void main() {
  group('PictureWatch', () {
    const picture = '/d/Some title [abc].f137.mp4';
    const sound = '/d/Some title [abc].f140.m4a';

    test('follows the picture of a merged download as it is written', () {
      final watch = PictureWatch();
      expect(watch.current, isNull);

      watch.line('[download] Destination: $picture');
      expect(watch.current!.path, '$picture.part');
      expect(watch.current!.fraction, 0);

      watch.progress(0.42);
      expect(watch.current!.path, '$picture.part');
      expect(watch.current!.fraction, 0.42);
      expect(watch.current!.complete, isFalse);
    });

    test('the sound starting means the picture is finished, and renamed', () {
      final watch = PictureWatch()
        ..line('[download] Destination: $picture')
        ..progress(1)
        ..line('[download] Destination: $sound')
        // The sound's own percentage, which is not the picture's.
        ..progress(0.1);
      expect(watch.current!.path, picture);
      expect(watch.current!.complete, isTrue);
    });

    test('a single file with its sound inside has no picture of its own', () {
      // The `/best` fallback, and every audio-only download.
      final watch = PictureWatch()
        ..line('[download] Destination: /d/Some title [abc].mp4')
        ..progress(0.5);
      expect(watch.current, isNull);

      final audio = PictureWatch()
        ..line('[download] Destination: /d/Some title [abc].m4a')
        ..progress(0.5);
      expect(audio.current, isNull);
    });

    test('only an MP4 picture is offered', () {
      final watch = PictureWatch()
        ..line('[download] Destination: /d/Some title [abc].f248.webm')
        ..progress(0.5);
      expect(watch.current, isNull);
    });

    test('a percentage before any file is announced is ignored', () {
      final watch = PictureWatch()
        ..progress(0.7)
        ..line('[download] Destination: $picture');
      expect(watch.current!.fraction, 0);
    });

    test('other lines change nothing', () {
      final watch = PictureWatch()
        ..line('[youtube] abc: Downloading webpage')
        ..line('[info] abc: Downloading 1 format(s): 137+140');
      expect(watch.current, isNull);
    });
  });
}
