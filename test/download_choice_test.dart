import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/models/queue_item.dart';
import 'package:mytube/services/core/settings_service.dart';
import 'package:mytube/services/ytdlp/ytdlp_backend.dart';

void main() {
  group('DownloadChoice.from', () {
    test('a picture quality maps to its own entry', () {
      expect(
        DownloadChoice.from(DownloadQuality.best, PlaybackMode.video),
        DownloadChoice.best,
      );
      expect(
        DownloadChoice.from(DownloadQuality.small, PlaybackMode.video),
        DownloadChoice.p720,
      );
      expect(
        DownloadChoice.from(DownloadQuality.smallest, PlaybackMode.video),
        DownloadChoice.p360,
      );
    });

    test('audio mode wins over whatever quality is stored', () {
      // The quality is still on disk and comes back untouched if they
      // switch to a picture again — but while audio-only is chosen
      // there is no picture for it to describe.
      for (final quality in DownloadQuality.values) {
        expect(
          DownloadChoice.from(quality, PlaybackMode.audio),
          DownloadChoice.audioOnly,
          reason: 'stored quality $quality must not show through',
        );
      }
    });

    test('every quality is reachable, so the list is complete', () {
      // A quality with no entry would be unselectable and, worse, would
      // silently read back as "Best".
      for (final quality in DownloadQuality.values) {
        expect(
          DownloadChoice.values.where((c) => c.quality == quality),
          hasLength(1),
          reason: '$quality needs exactly one entry',
        );
      }
    });

    test('only audio-only has no picture', () {
      expect(
        DownloadChoice.values.where((c) => c.isAudioOnly),
        [DownloadChoice.audioOnly],
      );
    });
  });

  group('setDownloadChoice', () {
    final settings = SettingsService.instance;

    tearDown(() async {
      await settings.setDownloadChoice(DownloadChoice.best);
    });

    test('audio-only switches the mode, keeping the stored quality', () async {
      await settings.setDownloadChoice(DownloadChoice.p720);
      await settings.setDownloadChoice(DownloadChoice.audioOnly);

      expect(settings.defaultMode, PlaybackMode.audio);
      expect(settings.downloadChoice, DownloadChoice.audioOnly);
      // Untouched underneath, so going back to a picture returns to the
      // quality they last picked rather than to the default.
      expect(settings.downloadQuality, DownloadQuality.small);
    });

    test('picking a quality turns audio-only back off', () async {
      // The reason these are one list: chosen separately they could
      // disagree, and "360p" while audio-only was set meant no picture
      // however the screen read.
      await settings.setDownloadChoice(DownloadChoice.audioOnly);
      await settings.setDownloadChoice(DownloadChoice.p360);

      expect(settings.defaultMode, PlaybackMode.video);
      expect(settings.downloadQuality, DownloadQuality.smallest);
      expect(settings.downloadChoice, DownloadChoice.p360);
    });
  });
}
