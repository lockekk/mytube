import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../core/debug_logger.dart';

/// The gain YouTube applies that this app otherwise would not.
///
/// YouTube never serves a normalized stream. Every client it has —
/// browser, phone app, TV — is handed the raw master and a number
/// saying how far off a common target it sits, and each one applies
/// that gain itself. yt-dlp fetches the master and drops the number on
/// the floor, so an app built on it plays every video at whatever level
/// it happened to be uploaded at.
///
/// That is inaudible on modern music, which is mastered within a dB or
/// two of the target anyway, and glaring on anything older or quieter:
/// a talk at -24 LUFS plays ten decibels below the same talk on
/// youtube.com. Ten decibels is not a subtle difference. It is the
/// difference between "fine" and "turn it up".
///
/// Two ways to recover the number, because neither covers everything:
/// [forVideoId] asks YouTube, which is instant and works before a byte
/// of media has been fetched; [measureFile] works it out from the file,
/// which needs ffmpeg and a finished download but holds for any site.
/// They agree — measured against YouTube's own figure on three videos,
/// the two were within 0.1 dB.
class Loudness {
  static const _tag = 'Loudness';

  Loudness._();

  /// LUFS. YouTube's own target, and the reason this class exists: it
  /// is the level everything on youtube.com is played back at.
  static const targetLufs = -14.0;

  /// A ceiling on the boost, in dB.
  ///
  /// Nothing legitimate needs more. A file this far under the target is
  /// usually broken rather than quiet — a near-silent track, a stream
  /// that captured the wrong thing — and amplifying it by the twenty-odd
  /// decibels the arithmetic asks for would turn a fault into a fright.
  static const maxBoostDb = 12.0;

  /// Attenuation is left alone. The loud end is bounded by the format
  /// itself, and cutting a boost is safe where cutting a reduction is
  /// not — that would leave the thing playing *too loud* on purpose.
  static double _clamp(double gain) => gain > maxBoostDb ? maxBoostDb : gain;

  /// Asks YouTube what it would do with this video.
  ///
  /// The endpoint is the one the phone app uses, and it is not a
  /// documented API — hence the narrow read and the silent failure. The
  /// Android client context specifically: the web client answers
  /// `UNPLAYABLE` without a proof-of-origin token, and its reply then
  /// carries no `playerConfig` at all.
  ///
  /// Returns null whenever the answer is not plainly there, which the
  /// caller treats as "no normalization" rather than as an error.
  static Future<double?> forVideoId(String videoId, {Duration? timeout}) async {
    try {
      final response = await http
          .post(
            Uri.parse('https://www.youtube.com/youtubei/v1/player'),
            headers: const {
              'Content-Type': 'application/json',
              'User-Agent': 'com.google.android.youtube/20.10.38 (Linux; U; '
                  'Android 15) gzip',
            },
            body: jsonEncode({
              'videoId': videoId,
              'context': {
                'client': {
                  'clientName': 'ANDROID',
                  'clientVersion': '20.10.38',
                  'androidSdkVersion': 35,
                  'hl': 'en',
                },
              },
            }),
          )
          .timeout(timeout ?? const Duration(seconds: 6));
      if (response.statusCode != 200) {
        DebugLogger.log(_tag, 'player asked for $videoId: '
            'HTTP ${response.statusCode}');
        return null;
      }
      final gain = gainFromAudioConfig(
        (jsonDecode(response.body) as Map<String, dynamic>)['playerConfig'],
      );
      DebugLogger.log(_tag, gain == null
          ? 'no loudness for $videoId'
          : 'youtube would apply ${gain.toStringAsFixed(2)}dB to $videoId');
      return gain;
    } catch (e) {
      DebugLogger.log(_tag, 'could not ask youtube about $videoId: $e');
      return null;
    }
  }

  /// Digs the gain out of a decoded `playerConfig`.
  ///
  /// Split out from the request so it can be tested without one, and
  /// tolerant because the shape is not ours: `loudnessDb` is the
  /// ready-made answer and is already negated, while the pair of LKFS
  /// figures is the same thing spelled out. Either will do; the app has
  /// been served both.
  static double? gainFromAudioConfig(Object? playerConfig) {
    if (playerConfig is! Map) return null;
    final audio = playerConfig['audioConfig'];
    if (audio is! Map) return null;

    final direct = _toDouble(audio['loudnessDb']);
    if (direct != null) return _clamp(-direct);

    final track = _toDouble(audio['trackAbsoluteLoudnessLkfs']);
    final target = _toDouble(audio['loudnessTargetLkfs']);
    if (track == null || target == null) return null;
    return _clamp(target - track);
  }

  /// Measures [path] with ffmpeg and returns the gain that would bring
  /// it to [targetLufs].
  ///
  /// Decodes the whole audio stream, so it costs real time on a long
  /// file — seconds for an hour of audio, and more when the file has a
  /// video track to skip past. Callers run it in the background, after
  /// the download has landed and the item is already playable.
  ///
  /// Null when ffmpeg is missing, fails, or says something unparseable.
  static Future<double?> measureFile(String path, String? ffmpeg) async {
    if (ffmpeg == null) return null;
    try {
      final clock = Stopwatch()..start();
      final result = await Process.run(ffmpeg, [
        '-hide_banner',
        '-nostats',
        '-i', path,
        // `-vn -af` rather than `-filter_complex`: the picture is not
        // worth decoding to measure the sound, and an unlabelled
        // filter_complex pad cannot be fed a `-map`ped stream — that
        // spelling fails outright with "Cannot find an unused audio
        // input stream", on every file, with nothing measured.
        '-vn',
        '-af', 'ebur128',
        '-f', 'null',
        '-',
      ]);
      // ebur128 writes its summary to stderr, which is also where
      // ffmpeg writes everything else.
      final gain = gainFromEbur128(result.stderr.toString());
      DebugLogger.log(_tag, gain == null
          ? 'could not measure $path'
          : 'measured $path in ${clock.elapsedMilliseconds}ms: '
              '${gain.toStringAsFixed(2)}dB');
      return gain;
    } catch (e) {
      DebugLogger.log(_tag, 'could not run ffmpeg on $path: $e');
      return null;
    }
  }

  /// Reads the integrated loudness out of an `ebur128` summary.
  ///
  /// Anchored on the summary block rather than on the `I:` label, which
  /// the filter also prints for every frame as it goes. Reading the
  /// last `I:` anywhere in the output looks equivalent and is not: when
  /// the summary figure is one this cannot parse, that spelling
  /// silently falls back to whatever a moment mid-file happened to
  /// measure, and reports it as the loudness of the whole thing.
  static double? gainFromEbur128(String stderr) {
    final summary = stderr.lastIndexOf('Integrated loudness:');
    if (summary < 0) return null;
    final match = RegExp(r'I:\s+(\S+)\s+LUFS')
        .firstMatch(stderr.substring(summary));
    if (match == null) return null;
    final measured = double.tryParse(match.group(1)!);
    if (measured == null || !measured.isFinite) return null;
    // ffmpeg floors the measurement at -70, which is what a silent
    // stream reports. There is nothing to normalize, and boosting it
    // would only raise the noise floor.
    if (measured <= silenceFloorLufs) return null;
    return _clamp(targetLufs - measured);
  }

  /// The reading ffmpeg gives a silent stream, in LUFS. Not a real
  /// measurement — the filter clamps here rather than reporting -inf.
  static const silenceFloorLufs = -70.0;

  static double? _toDouble(Object? value) {
    if (value is num) {
      final d = value.toDouble();
      return d.isFinite ? d : null;
    }
    return null;
  }
}
