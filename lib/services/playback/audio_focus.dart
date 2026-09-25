import 'dart:async';

import 'package:audio_session/audio_session.dart';

import '../core/debug_logger.dart';

/// Audio focus: the handshake that makes two media apps take turns.
///
/// Nothing else in this app asks for it. Playback runs through mpv,
/// which writes straight to an OpenSL ES output and tells Android
/// nothing about what it is for — so without this, MyTube and YouTube
/// simply play over the top of each other, and Android 16's
/// background-audio hardening flags MyTube for muting because it is
/// making noise in the background while holding no focus.
///
/// Only Android and iOS have the concept; audio_session does nothing on
/// desktop, where two apps playing at once is the user's own business.
class AudioFocus {
  static const _tag = 'AudioFocus';

  AudioFocus({
    required this.onPause,
    required this.onResume,
    required this.onDuck,
  });

  /// Another app took over: stop making noise.
  final Future<void> Function() onPause;

  /// The interruption ended and the focus is ours again.
  final Future<void> Function() onResume;

  /// Something short — a navigation prompt, a notification — wants to be
  /// heard over us. True drops the volume, false puts it back.
  ///
  /// Called with false from every way out of an interruption, not only
  /// from a duck that ended cleanly. Android sends the end of a duck as
  /// a `gain` event, and there are ordinary paths where that event never
  /// arrives: the focus is lost outright while ducked, or this app hands
  /// it back. Leaving those to chance is what left the app permanently
  /// quiet. Implementations must tolerate being told to unduck when
  /// they are not ducked.
  final void Function(bool quiet) onDuck;

  AudioSession? _session;

  /// True while Android considers the focus ours. A transient loss keeps
  /// it: the request still stands and the system hands the focus back.
  bool _held = false;

  /// True when [onPause] was Android's idea and the resume is owed.
  bool _owedResume = false;

  Future<AudioSession> _open() async {
    final existing = _session;
    if (existing != null) return existing;
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.music());
    session.interruptionEventStream.listen(_onInterruption);
    _session = session;
    return session;
  }

  /// Claims the focus, which is what pauses whatever else is playing.
  ///
  /// Returns whether it was granted. Playback does not hang on the
  /// answer: a refusal is rare — a call in progress, mostly — and a
  /// play button that silently does nothing is worse than a moment of
  /// two apps overlapping.
  Future<bool> take() async {
    // Before the early return, not after: the focus can already be ours
    // while the volume is still down, which is exactly the state a duck
    // that lost its end event leaves behind.
    onDuck(false);
    if (_held) return true;
    try {
      final session = await _open();
      _held = await session.setActive(true);
      _owedResume = false;
      if (!_held) DebugLogger.log(_tag, 'focus refused');
      return _held;
    } catch (e) {
      DebugLogger.log(_tag, 'could not take focus: $e');
      return false;
    }
  }

  /// Gives the focus back, so the app that had it before can resume.
  /// Called when playback stops for good, not on an ordinary pause —
  /// holding it across a pause is what lets the notification's play
  /// button pick straight up again.
  Future<void> release() async {
    // Unconditional, and before the early return. Giving the focus back
    // is the clearest case of a duck that will never be ended by the
    // system: nothing is going to send a gain event to an app that no
    // longer holds anything.
    onDuck(false);
    if (!_held) return;
    _held = false;
    _owedResume = false;
    try {
      await _session?.setActive(false);
    } catch (e) {
      DebugLogger.log(_tag, 'could not release focus: $e');
    }
  }

  void _onInterruption(AudioInterruptionEvent event) {
    if (event.begin) {
      switch (event.type) {
        case AudioInterruptionType.duck:
          onDuck(true);
        case AudioInterruptionType.pause:
          // Transient: the focus comes back, and so should playback.
          // Any duck in force is over — this supersedes it, and its own
          // end event is not coming.
          onDuck(false);
          _owedResume = true;
          unawaited(onPause());
        case AudioInterruptionType.unknown:
          // Someone took the focus for good. Nothing will hand it back,
          // so the next play has to ask for it again.
          onDuck(false);
          _held = false;
          _owedResume = false;
          unawaited(onPause());
      }
      return;
    }
    switch (event.type) {
      case AudioInterruptionType.duck:
        onDuck(false);
      case AudioInterruptionType.pause:
        if (!_owedResume) return;
        _owedResume = false;
        unawaited(onResume());
      case AudioInterruptionType.unknown:
        _owedResume = false;
    }
  }
}
