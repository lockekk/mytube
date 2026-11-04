import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/services/playback/sleep_timer.dart';

void main() {
  late int fired;
  late SleepTimer timer;
  late List<double> levels;

  /// The volume asked for at the moment the stop was made.
  double? levelAtFire;

  setUp(() {
    fired = 0;
    levels = [];
    levelAtFire = null;
    timer = SleepTimer(() async {
      levelAtFire = levels.isEmpty ? 1.0 : levels.last;
      fired++;
    })..onFade = levels.add;
  });

  tearDown(() => timer.dispose());

  test('starts off', () {
    expect(timer.mode, SleepMode.off);
    expect(timer.isRunning, isFalse);
    expect(timer.remaining, isNull);
    expect(timer.stopAtItemEnd, isFalse);
  });

  test('a duration timer counts down and is the only mode with remaining', () {
    timer.startDuration(const Duration(minutes: 30));
    expect(timer.mode, SleepMode.duration);
    expect(timer.isRunning, isTrue);
    expect(timer.remaining, isNotNull);
    expect(timer.remaining!.inMinutes, closeTo(29, 1));
    // A wall-clock timer must not also stop at an item boundary.
    expect(timer.stopAtItemEnd, isFalse);
  });

  test('a zero or negative duration does not start a timer', () {
    timer.startDuration(Duration.zero);
    expect(timer.mode, SleepMode.off);
    timer.startDuration(const Duration(seconds: -5));
    expect(timer.mode, SleepMode.off);
  });

  test('end-of-file stops at the boundary, with no countdown', () {
    timer.startEndOfFile();
    expect(timer.mode, SleepMode.endOfFile);
    expect(timer.isRunning, isTrue);
    // The estimate comes from the player, not from here.
    expect(timer.remaining, isNull);
    expect(timer.stopAtItemEnd, isTrue);
  });

  test('end-of-queue lets items advance', () {
    timer.startEndOfQueue();
    expect(timer.mode, SleepMode.endOfQueue);
    expect(timer.remaining, isNull);
    // Advancing must continue, or it would stop after one item.
    expect(timer.stopAtItemEnd, isFalse);
  });

  test('modes replace each other rather than stacking', () {
    timer.startDuration(const Duration(minutes: 30));
    timer.startEndOfFile();
    expect(timer.mode, SleepMode.endOfFile);
    expect(timer.remaining, isNull);

    timer.startDuration(const Duration(minutes: 15));
    expect(timer.mode, SleepMode.duration);
    expect(timer.stopAtItemEnd, isFalse);
  });

  test('extend only applies to a countdown', () {
    timer.startDuration(const Duration(minutes: 10));
    final before = timer.remaining!;
    timer.extend(const Duration(minutes: 10));
    expect(timer.remaining!.inSeconds, greaterThan(before.inSeconds + 500));

    timer.startEndOfFile();
    timer.extend(const Duration(minutes: 10));
    expect(timer.mode, SleepMode.endOfFile);
    expect(timer.remaining, isNull);
  });

  test('playback ending clears a spent timer', () {
    // Otherwise it would still be armed for whatever the user plays next.
    timer.startEndOfQueue();
    timer.onPlaybackEnded();
    expect(timer.mode, SleepMode.off);
    expect(timer.isRunning, isFalse);
  });

  test('playback ending while nothing is set changes nothing', () {
    timer.onPlaybackEnded();
    expect(timer.mode, SleepMode.off);
  });

  test('cancel returns to off', () {
    timer.startDuration(const Duration(minutes: 30));
    timer.cancel();
    expect(timer.mode, SleepMode.off);
    expect(timer.remaining, isNull);
    expect(fired, 0);
  });

  group('says what happened', () {
    late List<String> events;

    setUp(() {
      events = [];
      timer.onEvent = events.add;
    });

    test('each way of setting it', () {
      timer.startEndOfFile();
      timer.startEndOfQueue();
      timer.startDuration(const Duration(minutes: 30));
      timer.extend(const Duration(minutes: 10));
      expect(events, [
        'timer set: end of this item',
        'timer set: end of the queue',
        'timer set: 30 min',
        'timer extended: 10 min',
      ]);
    });

    test('a change of mind is not a cancellation', () {
      timer.startEndOfFile();
      timer.startEndOfQueue();
      expect(events, isNot(contains('timer cancelled')));
    });

    test('cancelled and used up read differently', () {
      timer.startEndOfFile();
      timer.cancel();
      timer.startEndOfFile();
      timer.onPlaybackEnded();
      expect(events, [
        'timer set: end of this item',
        'timer cancelled',
        'timer set: end of this item',
        'timer used up',
      ]);
    });

    test('nothing to say when no timer was running', () {
      timer.cancel();
      timer.onPlaybackEnded();
      expect(events, isEmpty);
    });
  });

  test('a long countdown leaves the volume alone', () {
    timer.startDuration(const Duration(minutes: 30));
    expect(timer.fadeLevel, 1.0);
    expect(levels, isEmpty);
  });

  test('the last seconds of a countdown fade the sound', () {
    timer.startDuration(SleepTimer.fadeOut ~/ 2);
    expect(timer.fadeLevel, closeTo(0.5, 0.05));
    expect(levels.single, closeTo(0.5, 0.05));
  });

  test('the boundary modes never fade', () {
    timer.startEndOfFile();
    expect(timer.fadeLevel, 1.0);
    timer.startEndOfQueue();
    expect(timer.fadeLevel, 1.0);
    expect(levels, isEmpty);
  });

  test('cancelling part-way through the fade puts the sound back', () {
    timer.startDuration(const Duration(seconds: 5));
    timer.cancel();
    expect(levels.last, 1.0);
    expect(fired, 0);
  });

  test('switching mode part-way through the fade puts the sound back', () {
    timer.startDuration(const Duration(seconds: 5));
    timer.startEndOfFile();
    expect(levels.last, 1.0);
  });

  test('extending out of the fade puts the sound back', () {
    timer.startDuration(const Duration(seconds: 5));
    timer.extend(const Duration(minutes: 10));
    expect(timer.fadeLevel, 1.0);
    expect(levels.last, 1.0);
    expect(timer.mode, SleepMode.duration);
  });

  test('runs out silent, then comes back up for the next play', () async {
    timer.startDuration(const Duration(milliseconds: 400));
    await Future<void>.delayed(const Duration(milliseconds: 800));
    expect(fired, 1);
    expect(timer.mode, SleepMode.off);
    // Stepped down on the way, not dropped in one go.
    expect(levels.where((l) => l > 0 && l < 1).length, greaterThan(1));
    expect(levelAtFire, 0.0);
    expect(levels.last, 1.0);
  });
}
