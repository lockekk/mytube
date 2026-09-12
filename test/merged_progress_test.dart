import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/services/ytdlp/merged_progress.dart';

void main() {
  group('MergedProgress', () {
    test('a single stream fills the whole bar', () {
      final merged = MergedProgress(passes: 1);
      expect(merged.add(0), 0);
      expect(merged.add(0.5), 0.5);
      expect(merged.add(1), 1);
    });

    test('two streams read as one download', () {
      // What the user was seeing: the picture stream counts to 100%,
      // then the sound stream starts over from zero.
      final merged = MergedProgress(passes: 2);
      expect(merged.add(0.5), closeTo(0.45, 1e-9));
      expect(merged.add(1), closeTo(0.9, 1e-9));
      expect(merged.add(0), closeTo(0.9, 1e-9));
      expect(merged.add(0.5), closeTo(0.95, 1e-9));
      expect(merged.add(1), 1);
    });

    test('an estimated total wobbling does not start a new stream', () {
      // yt-dlp's total is a guess until the last fragment, so the
      // percentage can dip a little inside one file.
      final merged = MergedProgress(passes: 2);
      merged.add(0.40);
      expect(merged.add(0.38), closeTo(0.36, 1e-9));
      expect(merged.add(0.50), closeTo(0.45, 1e-9));
    });

    test('the bar never moves backwards', () {
      final merged = MergedProgress(passes: 1);
      expect(merged.add(0.6), 0.6);
      expect(merged.add(0.55), 0.6);
    });

    test('no percentage holds the bar where it is', () {
      final merged = MergedProgress(passes: 2);
      expect(merged.add(null), isNull);
      merged.add(0.5);
      expect(merged.add(null), closeTo(0.45, 1e-9));
    });

    test('an unexpected third stream stays in the last band', () {
      final merged = MergedProgress(passes: 2);
      merged.add(1);
      merged.add(0.5);
      expect(merged.add(0), closeTo(0.95, 1e-9));
      expect(merged.add(1), 1);
    });
  });
}
