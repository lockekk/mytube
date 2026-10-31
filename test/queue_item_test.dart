import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/models/queue_item.dart';

void main() {
  QueueItem ready({required PlaybackMode mode, required bool audioOnlyFile}) =>
      QueueItem(
        id: 'a',
        url: 'https://www.youtube.com/watch?v=jNQXAC9IVRw',
        title: 'Me at the zoo',
        addedAt: DateTime(2026),
        mode: mode,
        state: ItemState.ready,
        filePath: '/tmp/a.mp4',
        audioOnlyFile: audioOnlyFile,
      );

  group('needsRefetchFor', () {
    test('a video file can be listened to without re-downloading', () {
      final item = ready(mode: PlaybackMode.video, audioOnlyFile: false);
      expect(item.needsRefetchFor(PlaybackMode.audio), isFalse);
    });

    test('an audio-only file has no video stream to show', () {
      final item = ready(mode: PlaybackMode.audio, audioOnlyFile: true);
      expect(item.needsRefetchFor(PlaybackMode.video), isTrue);
    });

    test('nothing is re-fetched before the first download finishes', () {
      final item = QueueItem.fresh('https://youtu.be/jNQXAC9IVRw')
        ..mode = PlaybackMode.audio;
      expect(item.needsRefetchFor(PlaybackMode.video), isFalse);
    });
  });

  group('hasTitle', () {
    test('a fresh item is named by its URL, which is no title', () {
      expect(
          QueueItem.fresh('https://youtu.be/jNQXAC9IVRw').hasTitle, isFalse);
    });

    test('the name from the metadata is one', () {
      final item = QueueItem.fresh('https://youtu.be/jNQXAC9IVRw')
        ..title = 'Me at the zoo';
      expect(item.hasTitle, isTrue);
    });

    test('a blank name is not', () {
      final item = QueueItem.fresh('https://youtu.be/jNQXAC9IVRw')
        ..title = '  ';
      expect(item.hasTitle, isFalse);
    });
  });

  group('serialization', () {
    test('round-trips every field', () {
      final item = ready(mode: PlaybackMode.audio, audioOnlyFile: true)
        ..durationSeconds = 19
        ..fileSizeBytes = 1234
        ..positionSeconds = 7
        ..videoId = 'jNQXAC9IVRw';

      final restored = QueueItem.fromJson(item.toJson());

      expect(restored.id, item.id);
      expect(restored.url, item.url);
      expect(restored.title, item.title);
      expect(restored.videoId, 'jNQXAC9IVRw');
      expect(restored.mode, PlaybackMode.audio);
      expect(restored.state, ItemState.ready);
      expect(restored.audioOnlyFile, isTrue);
      expect(restored.durationSeconds, 19);
      expect(restored.fileSizeBytes, 1234);
      expect(restored.positionSeconds, 7);
    });

    test('keeps the separate sound file an iOS download has', () {
      final item = ready(mode: PlaybackMode.video, audioOnlyFile: false)
        ..filePath = '/media/a [id].f137.mp4'
        ..audioPath = '/media/a [id].f140.m4a';
      final restored = QueueItem.fromJson(item.toJson());
      expect(restored.filePath, '/media/a [id].f137.mp4');
      expect(restored.audioPath, '/media/a [id].f140.m4a');
    });

    test('an interrupted download comes back queued, not downloading', () {
      // The partial file is swept on startup, so "downloading" could
      // never be resumed as-is.
      final item = QueueItem.fresh('https://youtu.be/jNQXAC9IVRw')
        ..state = ItemState.downloading;
      expect(QueueItem.fromJson(item.toJson()).state, ItemState.queued);
    });

    test('survives a queue file missing newer fields', () {
      final restored = QueueItem.fromJson({
        'id': 'x',
        'url': 'https://youtu.be/jNQXAC9IVRw',
        'title': 'Old entry',
      });
      expect(restored.mode, PlaybackMode.video);
      expect(restored.state, ItemState.queued);
      expect(restored.audioOnlyFile, isFalse);
      expect(restored.audioPath, isNull);
      expect(restored.positionSeconds, 0);
    });
  });

  group('youtubeResumeUrl', () {
    QueueItem at(String url, {int seconds = 0}) => QueueItem(
          id: 'a',
          url: url,
          title: 'A video',
          addedAt: DateTime(2026),
          positionSeconds: seconds,
        );

    test('starts from the beginning when nothing has played', () {
      expect(at('https://www.youtube.com/watch?v=jNQXAC9IVRw').youtubeResumeUrl,
          'https://www.youtube.com/watch?v=jNQXAC9IVRw');
    });

    test('carries on from where playback has reached', () {
      expect(
          at('https://youtu.be/jNQXAC9IVRw?si=tracking', seconds: 95)
              .youtubeResumeUrl,
          'https://www.youtube.com/watch?v=jNQXAC9IVRw&t=95s');
    });

    test('is null for a video from another site', () {
      expect(
          at('https://www.tiktok.com/@someone/video/7300000000000000000')
              .youtubeResumeUrl,
          isNull);
    });

    test('starts a video that had played through from the beginning', () {
      expect(
          (at('https://www.youtube.com/watch?v=jNQXAC9IVRw', seconds: 18)
                ..durationSeconds = 19)
              .youtubeResumeUrl,
          'https://www.youtube.com/watch?v=jNQXAC9IVRw');
    });
  });

  group('resumeSeconds', () {
    QueueItem at(int seconds, {int? length = 3491}) => QueueItem(
          id: 'a',
          url: 'https://www.youtube.com/watch?v=jNQXAC9IVRw',
          title: 'A long episode',
          addedAt: DateTime(2026),
          positionSeconds: seconds,
          durationSeconds: length,
        );

    test('a part-played item carries on where it was', () {
      expect(at(846).resumeSeconds, 846);
      expect(at(3485).resumeSeconds, 3485, reason: 'six seconds still to go');
    });

    test('a finished item starts again', () {
      expect(at(3490).resumeSeconds, 0);
      expect(at(3486).resumeSeconds, 0);
      expect(at(3491).resumeSeconds, 0);
    });

    test('the first couple of seconds are not worth resuming', () {
      expect(at(2).resumeSeconds, 0);
      expect(at(3).resumeSeconds, 3);
    });

    test('without a known length, any point is a resume point', () {
      expect(at(3490, length: null).resumeSeconds, 3490);
    });
  });
}
