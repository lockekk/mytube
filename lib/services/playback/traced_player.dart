import 'dart:async';
import 'dart:collection';

import 'package:media_kit/media_kit.dart';

import '../core/debug_logger.dart';

/// A [Player] that, in a verbose build, logs every call going in and
/// coming back out, and says so when one does not come back.
///
/// media_kit runs every call through a single lock, and a call that
/// never returns holds that lock for good. Every play and pause after it
/// queues behind it — the app's own button, the notification and a
/// headset alike — while mpv plays on, deaf to all of them. Caught on a
/// Pixel 9 with nothing in the log to say which call it was. With this,
/// the oldest call still open is the one holding the lock, and the
/// watchdog names it, along with where it was called from and what mpv
/// was saying just before.
///
/// A plain pass-through when the build is not verbose.
class TracedPlayer extends Player {
  TracedPlayer({super.configuration}) {
    if (DebugLogger.verbose) stream.log.listen(_remember);
  }

  static const _tag = 'mpv-call';

  /// How long a call may be out before it is reported. mpv answers a
  /// property write in milliseconds and opens a file in well under a
  /// second; a stream can take a couple. Five is past all of them.
  static const _overdue = Duration(seconds: 5);

  /// How much of mpv's own log is held for the report.
  static const _keep = 150;

  int _next = 0;

  /// Calls that have not returned, oldest first.
  final _open = <int, String>{};

  final _recent = ListQueue<String>();

  void _remember(PlayerLog event) {
    if (_recent.length == _keep) _recent.removeFirst();
    final at = DateTime.now().toIso8601String().substring(11, 23);
    _recent.add('$at ${event.level} ${event.prefix}: ${event.text.trim()}');
  }

  /// Runs [call] under the trace.
  ///
  /// Public for the calls that go to mpv without passing through this
  /// class, such as a raw command on the platform player.
  Future<T> traced<T>(String what, Future<T> Function() call) async {
    if (!DebugLogger.verbose) return call();
    final id = ++_next;
    final behind = _open.isEmpty ? '' : ' (behind ${_describeOpen()})';
    _open[id] = what;
    final caller = StackTrace.current;
    final clock = Stopwatch()..start();
    DebugLogger.log(_tag, '#$id $what -> from ${_callers(caller)}$behind');
    final watchdog = Timer(_overdue, () => _report(id, what, caller));
    try {
      final result = await call();
      DebugLogger.log(_tag, '#$id $what <- ${clock.elapsedMilliseconds}ms');
      return result;
    } catch (e) {
      DebugLogger.log(
          _tag, '#$id $what failed after ${clock.elapsedMilliseconds}ms: $e');
      rethrow;
    } finally {
      watchdog.cancel();
      _open.remove(id);
    }
  }

  String _describeOpen() =>
      _open.entries.map((e) => '#${e.key} ${e.value}').join(', ');

  static final _frame = RegExp(r'^#\d+\s+(\S+) \(package:mytube/');

  /// The app's own frames nearest the call, innermost first: enough to
  /// tell a play the user pressed from one the lifecycle sent.
  static String _callers(StackTrace trace) => trace
      .toString()
      .split('\n')
      .where((line) => !line.contains('traced_player.dart'))
      .map((line) => _frame.firstMatch(line)?.group(1))
      .nonNulls
      .take(3)
      .join(' < ');

  void _report(int id, String what, StackTrace caller) {
    DebugLogger.log(_tag,
        '#$id $what STILL OUT after ${_overdue.inSeconds}s; open: ${_describeOpen()}');
    // The rest only for the oldest: it is the one holding the lock, and
    // the others are queued behind it.
    if (_open.keys.first != id) return;
    final frames = caller
        .toString()
        .split('\n')
        .where((line) => line.contains('package:mytube/'))
        .take(8)
        .join('\n');
    DebugLogger.log(_tag, '#$id was called from:\n$frames');
    DebugLogger.log(_tag, 'mpv, its last ${_recent.length} lines:');
    for (final line in _recent) {
      DebugLogger.log(_tag, '  $line');
    }
  }

  // URLs are left out, of the open and of an added audio track alike: a
  // signed one is a credential, and the log is meant to be pulled off the
  // phone and passed around.
  @override
  Future<void> open(Playable playable, {bool play = true}) => traced(
      play ? 'open' : 'open (paused)',
      () => super.open(playable, play: play));

  @override
  Future<void> stop() => traced('stop', () => super.stop());

  @override
  Future<void> play() => traced('play', () => super.play());

  @override
  Future<void> pause() => traced('pause', () => super.pause());

  @override
  Future<void> playOrPause() =>
      traced('playOrPause', () => super.playOrPause());

  @override
  Future<void> seek(Duration duration) => traced(
      'seek ${duration.inMilliseconds}ms', () => super.seek(duration));

  @override
  Future<void> setVolume(double volume) =>
      traced('setVolume $volume', () => super.setVolume(volume));

  @override
  Future<void> setRate(double rate) =>
      traced('setRate $rate', () => super.setRate(rate));

  @override
  Future<void> setVideoTrack(VideoTrack track) =>
      traced('setVideoTrack ${track.id}', () => super.setVideoTrack(track));

  @override
  Future<void> setAudioTrack(AudioTrack track) =>
      traced('setAudioTrack', () => super.setAudioTrack(track));

  @override
  Future<void> dispose() => traced('dispose', () => super.dispose());
}
