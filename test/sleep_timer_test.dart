import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/services/playback/sleep_timer.dart';

void main() {
  late int fired;
  late SleepTimer timer;

  setUp(() {
    fired = 0;
    timer = SleepTimer(() async => fired++);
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
}
