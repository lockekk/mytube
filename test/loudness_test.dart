import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/models/queue_item.dart';
import 'package:mytube/services/playback/loudness.dart';

/// YouTube hands every client the raw master plus a number saying how
/// far off its target the master sits, and each client applies that gain
/// itself. This app is built on yt-dlp, which fetches the master and
/// drops the number — so a video mastered quietly played well below the
/// same video on youtube.com until [Loudness] recovered it.
///
/// The figures here are real ones, read off the player endpoint and
/// measured off the downloaded files.
void main() {
  group('the gain YouTube would apply', () {
    test('is the negation of loudnessDb', () {
      // "Me at the zoo": -23.67 LUFS against a -14 target. The phone
      // app boosts it by nearly ten decibels, and that gap is what was
      // audible.
      expect(
        Loudness.gainFromAudioConfig({
          'audioConfig': {
            'loudnessDb': -9.67,
            'perceptualLoudnessDb': -23.67,
            'trackAbsoluteLoudnessLkfs': -23.67,
            'loudnessTargetLkfs': -14,
          },
        }),
        closeTo(9.67, 0.001),
      );
    });

    test('cuts a master louder than the target', () {
      // Despacito, at -8.29 LUFS. Normalization is not only a boost:
      // modern music is mastered above the target and YouTube turns it
      // down, which is why loud videos never sounded wrong here.
      expect(
        Loudness.gainFromAudioConfig({
          'audioConfig': {'loudnessDb': 5.71},
        }),
        closeTo(-5.71, 0.001),
      );
    });

    test('is worked out from the LKFS pair when loudnessDb is absent', () {
      // The iOS client's reply carries the spelled-out figures and no
      // ready-made `loudnessDb`. Same answer, different shape.
      expect(
        Loudness.gainFromAudioConfig({
          'audioConfig': {
            'trackAbsoluteLoudnessLkfs': -18.71,
            'loudnessTargetLkfs': -14,
          },
        }),
        closeTo(4.71, 0.001),
      );
    });

    test('is capped, so a broken file cannot become a fright', () {
      expect(
        Loudness.gainFromAudioConfig({
          'audioConfig': {'loudnessDb': -40.0},
        }),
        Loudness.maxBoostDb,
      );
    });

    test('is not capped downwards', () {
      // Only the boost is bounded. Clamping a reduction would leave
      // something playing too loud on purpose.
      expect(
        Loudness.gainFromAudioConfig({
          'audioConfig': {'loudnessDb': 40.0},
        }),
        closeTo(-40.0, 0.001),
      );
    });

    test('is null when the reply says nothing about loudness', () {
      // What the web client returns without a proof-of-origin token:
      // no playerConfig at all. The item then plays unnormalized, which
      // is the old behaviour rather than a failure.
      expect(Loudness.gainFromAudioConfig(null), isNull);
      expect(Loudness.gainFromAudioConfig({}), isNull);
      expect(Loudness.gainFromAudioConfig({'audioConfig': {}}), isNull);
      expect(
        Loudness.gainFromAudioConfig({
          'audioConfig': {'trackAbsoluteLoudnessLkfs': -18.71},
        }),
        isNull,
      );
    });
  });

  group('the gain measured from a file', () {
    /// Real ffmpeg output, trimmed. It prints a running `I:` for every
    /// frame before the summary block prints the one that counts, and
    /// the two are deliberately different here.
    String summary(String integrated) => '''
[Parsed_ebur128_0 @ 0x55a] t: 1.3  M: -21.4 S: -20.9 I: -19.2 LUFS
[Parsed_ebur128_0 @ 0x55a] t: 2.1  M: -22.7 S: -21.8 I: -21.0 LUFS
[Parsed_ebur128_0 @ 0x55a] Summary:

  Integrated loudness:
    I:         $integrated LUFS
    Threshold: -34.2 LUFS

  Loudness range:
    LRA:         6.4 LU
''';

    test('reads the summary rather than a moment of the file', () {
      // -23.7 is what ffmpeg measured on the real download of "Me at
      // the zoo", and it agreed with YouTube's own -23.67 to within a
      // tenth of a decibel.
      expect(
        Loudness.gainFromEbur128(summary('-23.7')),
        closeTo(9.7, 0.001),
      );
    });

    test('is capped like YouTube\'s own', () {
      expect(Loudness.gainFromEbur128(summary('-40.0')), Loudness.maxBoostDb);
    });

    test('is null for silence', () {
      // -70.0 is not a measurement, it is where ffmpeg floors one: it
      // is exactly what a silent stream reports. Boosting that by the
      // 56 dB the arithmetic asks for would raise a noise floor to a
      // roar.
      expect(Loudness.gainFromEbur128(summary('-70.0')), isNull);
      expect(Loudness.gainFromEbur128(summary('-71.2')), isNull);
    });

    test('never falls back to a frame when the summary is unreadable', () {
      // The regression this group exists for. Scanning the whole output
      // for the last `I:` reads a summary of `-inf` as whatever the
      // final frame measured — here -21.0 LUFS, a plausible-looking
      // number describing two seconds of the file rather than all of
      // it, and no error anywhere to say so.
      expect(Loudness.gainFromEbur128(summary('-inf')), isNull);
      expect(Loudness.gainFromEbur128(summary('nan')), isNull);
    });

    test('is null when ffmpeg said something else entirely', () {
      expect(Loudness.gainFromEbur128(''), isNull);
      expect(
        Loudness.gainFromEbur128('No such file or directory'),
        isNull,
      );
      // Frames but no summary: the run died part-way and nothing it
      // printed describes the file.
      expect(
        Loudness.gainFromEbur128(
            '[Parsed_ebur128_0 @ 0x55a] t: 1.3  M: -21.4 S: -20.9 '
            'I: -19.2 LUFS'),
        isNull,
      );
    });
  });

  group('the gain on an item', () {
    test('survives a relaunch', () {
      // Unlike a preview URL, it describes the media and does not go
      // stale — and re-deriving it costs a request or an ffmpeg pass
      // per item, which is not a thing to repeat every launch.
      final item = QueueItem.fresh('https://youtu.be/jNQXAC9IVRw')
        ..loudnessGainDb = 9.67;
      expect(
        QueueItem.fromJson(item.toJson()).loudnessGainDb,
        closeTo(9.67, 0.001),
      );
    });

    test('is absent on an item that predates it', () {
      // A queue file written by an older build has no such key, and
      // must load rather than throw.
      final old = QueueItem.fresh('https://youtu.be/jNQXAC9IVRw').toJson()
        ..remove('loudnessGainDb');
      expect(QueueItem.fromJson(old).loudnessGainDb, isNull);
    });
  });
}
