import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/models/queue_item.dart';
import 'package:mytube/services/core/network_policy.dart';
import 'package:mytube/services/core/settings_service.dart';
import 'package:mytube/services/ytdlp/ytdlp_backend.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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

  group('the choice itself', () {
    test('only audio-only means no picture', () {
      expect(DownloadChoice.audioOnly.mode, PlaybackMode.audio);
      for (final choice in DownloadChoice.values) {
        if (choice.isAudioOnly) continue;
        expect(choice.mode, PlaybackMode.video, reason: '$choice');
      }
    });

    test('audio-only still names a tier for the backend', () {
      // The backend wants one whatever the mode — the tiers order audio
      // formats too — and audio-only has no picture to name one for.
      expect(DownloadChoice.audioOnly.quality, isNull);
      expect(DownloadChoice.audioOnly.effectiveQuality, DownloadQuality.best);
      for (final choice in DownloadChoice.values) {
        expect(choice.effectiveQuality, isNotNull);
      }
    });

    test('names survive a round trip, because they are stored', () {
      for (final choice in DownloadChoice.values) {
        expect(DownloadChoice.fromName(choice.name), choice);
      }
      expect(DownloadChoice.fromName('nonsense'), DownloadChoice.best);
      expect(DownloadChoice.fromName(null), DownloadChoice.best);
    });
  });

  group('a tier per connection', () {
    final settings = SettingsService.instance;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await settings.load();
    });

    test('Wi-Fi keeps the picture, mobile data does not', () async {
      // The whole point of the split: free bytes buy the best copy,
      // metered ones buy the sound and nothing else.
      expect(
        settings.downloadChoiceOn(DownloadNetwork.wifi),
        DownloadChoice.best,
      );
      expect(
        settings.downloadChoiceOn(DownloadNetwork.cellular),
        DownloadChoice.audioOnly,
      );
    });

    test('the two move independently', () async {
      await settings.setDownloadChoice(
          DownloadNetwork.cellular, DownloadChoice.p360);

      expect(
        settings.downloadChoiceOn(DownloadNetwork.cellular),
        DownloadChoice.p360,
      );
      expect(
        settings.downloadChoiceOn(DownloadNetwork.wifi),
        DownloadChoice.best,
        reason: 'choosing for one connection must not answer for the other',
      );
    });

    test('a pre-split choice is kept, and kept on Wi-Fi', () async {
      // Someone who had picked 720p when there was one setting for every
      // connection still has 720p — on the entry that setting used to
      // be. Inheriting it onto mobile data would hand an unasked-for
      // bill to exactly the people the split exists to protect.
      SharedPreferences.setMockInitialValues({
        'downloadQuality': DownloadQuality.small.name,
        'defaultMode': PlaybackMode.video.name,
      });
      await settings.load();

      expect(
        settings.downloadChoiceOn(DownloadNetwork.wifi),
        DownloadChoice.p720,
      );
      expect(
        settings.downloadChoiceOn(DownloadNetwork.cellular),
        DownloadChoice.audioOnly,
      );
    });

    test('a pre-split audio-only choice survives too', () async {
      SharedPreferences.setMockInitialValues({
        'downloadQuality': DownloadQuality.best.name,
        'defaultMode': PlaybackMode.audio.name,
      });
      await settings.load();

      expect(
        settings.downloadChoiceOn(DownloadNetwork.wifi),
        DownloadChoice.audioOnly,
      );
    });

    test('a stored pair outranks the retired keys', () async {
      // Once either new key exists the old ones are history, or every
      // launch would undo the choice made on the last one.
      SharedPreferences.setMockInitialValues({
        'downloadQuality': DownloadQuality.smallest.name,
        'defaultMode': PlaybackMode.video.name,
        'downloadChoiceWifi': DownloadChoice.best.name,
        'downloadChoiceCellular': DownloadChoice.p720.name,
      });
      await settings.load();

      expect(
        settings.downloadChoiceOn(DownloadNetwork.wifi),
        DownloadChoice.best,
      );
      expect(
        settings.downloadChoiceOn(DownloadNetwork.cellular),
        DownloadChoice.p720,
      );
    });
  });
}
