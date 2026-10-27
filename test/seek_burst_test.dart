import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/ui/player/seek_burst.dart';

void main() {
  late SeekBurst burst;

  setUp(() => burst = SeekBurst(window: const Duration(milliseconds: 40)));

  tearDown(() => burst.dispose());

  /// Long enough past [SeekBurst.window] for the run to have ended.
  Future<void> pause() => Future.delayed(const Duration(milliseconds: 120));

  test('starts with no run going', () {
    expect(burst.active, isFalse);
    expect(burst.total, Duration.zero);
  });

  test('every tap steps once, and quick taps add up', () {
    expect(burst.tap(forward: true), const Duration(seconds: 10));
    expect(burst.tap(forward: true), const Duration(seconds: 10));
    expect(burst.tap(forward: true), const Duration(seconds: 10));
    expect(burst.active, isTrue);
    expect(burst.forward, isTrue);
    expect(burst.total, const Duration(seconds: 30));
  });

  test('a back tap steps backwards', () {
    expect(burst.tap(forward: false), const Duration(seconds: -10));
    expect(burst.forward, isFalse);
    expect(burst.total, const Duration(seconds: 10));
  });

  test('a tap the other way starts a fresh run in that direction', () {
    burst.tap(forward: true);
    burst.tap(forward: true);
    burst.tap(forward: false);
    expect(burst.forward, isFalse);
    expect(burst.total, const Duration(seconds: 10));
  });

  test('the run ends once the taps stop, and the next starts over',
      () async {
    burst.tap(forward: true);
    burst.tap(forward: true);
    await pause();
    expect(burst.active, isFalse);
    expect(burst.total, Duration.zero);

    burst.tap(forward: true);
    expect(burst.total, const Duration(seconds: 10));
  });

  test('each tap holds the run open for another window', () async {
    for (var i = 0; i < 4; i++) {
      burst.tap(forward: true);
      await Future.delayed(const Duration(milliseconds: 25));
    }
    // A hundred milliseconds in, well past one window, but never a whole
    // window between taps.
    expect(burst.active, isTrue);
    expect(burst.total, const Duration(seconds: 40));
  });

  test('tells listeners when a run starts, grows and ends', () async {
    final seen = <bool>[];
    burst.addListener(() => seen.add(burst.active));
    burst.tap(forward: true);
    burst.tap(forward: true);
    await pause();
    expect(seen, [true, true, false]);
  });
}
