import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/services/playback/dnd.dart';
import 'package:mytube/services/playback/sleep_timer.dart';

void main() {
  late bool onSleepTimer;
  late bool onScreenOffPlayback;
  late bool timerRunning;
  late bool playing;

  /// Everything said to the platform, in order.
  late List<String> said;
  late DndGuard guard;

  setUp(() {
    onSleepTimer = false;
    onScreenOffPlayback = false;
    timerRunning = false;
    playing = false;
    said = [];
    guard = DndGuard(
      onSleepTimer: () => onSleepTimer,
      onScreenOffPlayback: () => onScreenOffPlayback,
      timerRunning: () => timerRunning,
      playing: () => playing,
      arm: (wanted) => said.add('arm $wanted'),
      armOnce: () => said.add('armOnce'),
    );
  });

  test('with both settings off nothing is ever wanted', () {
    timerRunning = true;
    playing = true;
    guard.sync();
    expect(said, ['arm false']);
    guard.timerSpent();
    expect(said, ['arm false']);
  });

  test('a sleep timer arms it only with its own setting on', () {
    onSleepTimer = true;
    guard.sync();
    expect(said, ['arm false']);
    timerRunning = true;
    guard.sync();
    expect(said.last, 'arm true');
    // Playing or not makes no difference to this one.
    playing = true;
    guard.sync();
    expect(said, ['arm false', 'arm true']);
  });

  test('playback arms it only with its own setting on', () {
    onScreenOffPlayback = true;
    playing = true;
    guard.sync();
    expect(said, ['arm true']);
    playing = false;
    guard.sync();
    expect(said, ['arm true', 'arm false']);
  });

  test('says nothing twice unless forced to', () {
    onScreenOffPlayback = true;
    playing = true;
    guard
      ..sync()
      ..sync()
      ..sync();
    expect(said, ['arm true']);
    guard.sync(force: true);
    expect(said, ['arm true', 'arm true']);
  });

  test('a spent timer is owed one more screen-off', () {
    // The video case: the timer stops playback with the screen still
    // on, so nothing is armed by the time the screen goes off.
    onSleepTimer = true;
    timerRunning = true;
    guard.sync();
    timerRunning = false;
    guard.timerSpent();
    expect(said, ['arm true', 'armOnce', 'arm false']);
  });

  test('a timer tells of being spent, and not of being cancelled', () {
    var spent = 0;
    final timer = SleepTimer(() async {})..onSpent = () => spent++;
    addTearDown(timer.dispose);

    timer.startEndOfFile();
    timer.cancel();
    expect(spent, 0);

    timer.startEndOfFile();
    timer.startEndOfQueue();
    expect(spent, 0);

    timer.onPlaybackEnded();
    expect(spent, 1);
    // Nothing left to be spent.
    timer.onPlaybackEnded();
    expect(spent, 1);
  });
}
