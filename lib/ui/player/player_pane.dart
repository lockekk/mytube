import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../models/queue_item.dart';
import '../../services/core/app_services.dart';
import '../theme/app_theme.dart';
import 'sleep_timer_sheet.dart';

/// The player. Sits beside the queue on a wide screen, above it on a
/// narrow one, and fills the window in fullscreen.
///
/// Subscribes to the player itself rather than relying on the caller to
/// wrap it: as a const widget it can be handed an unchanged identity,
/// and a parent's rebuild would then skip it entirely.
class PlayerPane extends StatefulWidget {
  const PlayerPane({
    super.key,
    required this.expand,
    required this.fullscreen,
    required this.onToggleFullscreen,
  });

  /// Let the video grow to fill the space it is given, rather than
  /// holding a 16:9 box. True beside a queue or in fullscreen; false
  /// stacked above a queue, where unbounded growth would push the queue
  /// off the screen.
  final bool expand;

  final bool fullscreen;
  final VoidCallback onToggleFullscreen;

  @override
  State<PlayerPane> createState() => _PlayerPaneState();
}

class _PlayerPaneState extends State<PlayerPane> {
  /// How long the controls stay up after the last touch. Long enough to
  /// reach for a second one, short enough that the picture is not
  /// half-covered for the rest of the video.
  static const _linger = Duration(seconds: 3);

  bool _controlsVisible = true;
  Timer? _hideTimer;

  /// The transitions worth reacting to. The player notifies on every
  /// position tick, several times a second, so the handler compares
  /// against these rather than acting on each one — restarting the
  /// countdown that often would mean it never fires.
  bool _wasPlaying = false;
  bool _wasVideo = false;
  bool _wasParked = false;

  AppServices? _services;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final services = ServicesScope.of(context);
    if (identical(services, _services)) return;
    _services?.player.removeListener(_onPlayerChanged);
    _services = services;
    services.player.addListener(_onPlayerChanged);
    _wasPlaying = services.player.playing;
    _wasVideo = services.player.videoVisible;
    _wasParked = services.player.pictureParked;
    if (_wasPlaying) _scheduleHide();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _services?.player.removeListener(_onPlayerChanged);
    super.dispose();
  }

  void _onPlayerChanged() {
    final player = _services!.player;
    final playing = player.playing;
    final video = player.videoVisible;
    final parked = player.pictureParked;
    if (playing == _wasPlaying && video == _wasVideo && parked == _wasParked) {
      return;
    }
    _wasPlaying = playing;
    _wasVideo = video;
    _wasParked = parked;

    // Pausing is the moment the user wants the controls, and a still
    // frame is not worth keeping clear of them. Playing starts the
    // countdown again. A stopped picture is not worth keeping clear of
    // either, and its pause and seek are the free ways to have it back.
    if (playing && !parked) {
      _scheduleHide();
    } else {
      _hideTimer?.cancel();
      if (!_controlsVisible) setState(() => _controlsVisible = true);
    }
  }

  /// Starts the countdown, if there is anything to uncover. Nothing to
  /// hide for while paused: the user is looking at a still frame, and
  /// controls that vanished from it would only have to be summoned back.
  void _scheduleHide() {
    _hideTimer?.cancel();
    final player = _services?.player;
    if (player == null ||
        !player.videoVisible ||
        !player.playing ||
        player.pictureParked) {
      return;
    }
    _hideTimer = Timer(_linger, () {
      if (mounted) setState(() => _controlsVisible = false);
    });
  }

  /// A touch on the controls means they are in use, so the countdown
  /// starts over rather than hiding them under the user's finger.
  void _keepVisible() {
    if (!_controlsVisible) setState(() => _controlsVisible = true);
    _scheduleHide();
  }

  void _toggleControls() {
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) _scheduleHide();
  }

  /// Pointer movement summons the controls and restarts the countdown.
  ///
  /// Tapping the picture is the phone gesture; on a desktop the pointer is
  /// already the thing being moved, and a player whose controls can only be
  /// recovered by clicking the video reads as broken. Cheap to call on every
  /// move: [_keepVisible] only rebuilds when the controls were actually
  /// hidden.
  void _onHover() {
    if (_controlsVisible && _hideTimer != null && _hideTimer!.isActive) {
      // Already up with a live countdown - just push the deadline out.
      _scheduleHide();
      return;
    }
    _keepVisible();
  }

  @override
  Widget build(BuildContext context) {
    final services = ServicesScope.of(context);
    return ListenableBuilder(
      listenable: services.player,
      builder: (context, _) => _build(context, services),
    );
  }

  Widget _build(BuildContext context, AppServices services) {
    final player = services.player;
    final item = player.current;
    if (item == null) return const SizedBox.shrink();

    final scheme = Theme.of(context).colorScheme;

    final controls = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _Scrubber(services: services),
        _Transport(
          services: services,
          fullscreen: widget.fullscreen,
          onToggleFullscreen: widget.onToggleFullscreen,
        ),
      ],
    );

    if (!player.videoVisible) {
      // Listening: nothing to uncover, and controls that faded out would
      // leave an empty panel behind them. They stay where they are, in
      // their own row under the header.
      final surface = _AudioHeader(item: item, expand: widget.expand);
      return Container(
        color: widget.fullscreen ? Colors.black : scheme.surfaceContainerLow,
        child: Column(
          mainAxisSize: widget.expand ? MainAxisSize.max : MainAxisSize.min,
          children: [
            if (widget.expand) Expanded(child: surface) else surface,
            controls,
          ],
        ),
      );
    }

    // Over the picture, not under it: a strip of controls below the
    // video is a strip of video the user does not get, which is what
    // stopped fullscreen from being full.
    return Container(
      color: Colors.black,
      child: MouseRegion(
        onEnter: (_) => _onHover(),
        onHover: (_) => _onHover(),
        // Leaving the picture hands the countdown back to playback: it
        // resumes hiding while playing, and stays put while paused.
        onExit: (_) => _scheduleHide(),
        child: Stack(
          fit: widget.expand ? StackFit.expand : StackFit.loose,
          children: [
            _VideoSurface(
              services: services,
              expand: widget.expand,
              onTap: _toggleControls,
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: IgnorePointer(
                ignoring: !_controlsVisible,
                child: AnimatedOpacity(
                  opacity: _controlsVisible ? 1 : 0,
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOut,
                  child: Listener(
                    behavior: HitTestBehavior.translucent,
                    onPointerDown: (_) => _keepVisible(),
                    child: _ControlScrim(child: controls),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Ground for the controls to stand on once they are over the picture.
///
/// Drawn on the video, the theme's on-surface colours have no surface
/// left: over a bright frame they simply disappear. The wash darkens
/// just enough to read against without blacking out the bottom of the
/// video, and the colours inside it are forced to white.
class _ControlScrim extends StatelessWidget {
  const _ControlScrim({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x00000000), Color(0xB3000000)],
        ),
      ),
      child: Padding(
        // Room for the gradient to come up out of nothing, so the
        // controls do not sit on a visible edge.
        padding: const EdgeInsets.only(top: 32),
        child: Theme(
          data: theme.copyWith(
            colorScheme: theme.colorScheme.copyWith(
              onSurface: Colors.white,
              onSurfaceVariant: Colors.white,
            ),
            iconTheme: const IconThemeData(color: Colors.white),
          ),
          child: child,
        ),
      ),
    );
  }
}

/// The picture, and the gestures on it.
///
/// Follows what every video app on the phone already does: a single tap
/// summons the controls or dismisses them, a double tap on the left or
/// right half steps back or forward. Play and pause is the button under
/// the finger once the controls are up — tapping the picture for it, as
/// this used to, leaves no gesture to bring them back with.
class _VideoSurface extends StatefulWidget {
  const _VideoSurface({
    required this.services,
    required this.expand,
    required this.onTap,
  });

  final AppServices services;
  final bool expand;

  /// Shows the controls, or puts them away again.
  final VoidCallback onTap;

  @override
  State<_VideoSurface> createState() => _VideoSurfaceState();
}

class _VideoSurfaceState extends State<_VideoSurface> {
  /// How far a double tap moves, matching the transport's own buttons.
  static const _step = Duration(seconds: 10);

  /// Where the double tap landed. Only `onDoubleTapDown` carries a
  /// position, so it is held for `onDoubleTap` to read.
  Offset? _tapAt;

  /// Which side to flash, and the timer that clears it. Double-tapping
  /// a quiet or still moment otherwise looks like nothing happened.
  bool? _flashForward;
  Timer? _flashTimer;

  @override
  void dispose() {
    _flashTimer?.cancel();
    super.dispose();
  }

  void _handleDoubleTap(double width) {
    final at = _tapAt;
    if (at == null) return;
    final forward = at.dx >= width / 2;
    widget.services.player.skip(forward ? _step : -_step);

    setState(() => _flashForward = forward);
    _flashTimer?.cancel();
    _flashTimer = Timer(const Duration(milliseconds: 450), () {
      if (mounted) setState(() => _flashForward = null);
    });
  }

  @override
  Widget build(BuildContext context) {
    final video = Video(
      controller: widget.services.player.videoController,
      controls: NoVideoControls,
      // media_kit's own default is true, and it means this widget
      // quietly pauses the player whenever the app leaves the screen —
      // which is the one thing this app must never do. Playing on in
      // the background is the whole point of the media session and the
      // foreground service behind it.
      //
      // It was not silent, either: [PlayerService.setForeground] played
      // again straight afterwards, so every trip to another app went
      // pause-then-play within a tenth of a second, with the audio
      // output torn down and rebuilt in between. That is audible.
      // Leaving playback alone here is what makes it stop.
      pauseUponEnteringBackgroundMode: false,
    );

    final player = widget.services.player;
    final parked = player.pictureParked;

    return LayoutBuilder(
      builder: (context, constraints) => GestureDetector(
        // Opaque so the letterboxing either side of the picture takes
        // taps too, rather than only the picture itself.
        behavior: HitTestBehavior.opaque,
        // While the picture is stopped, the tap is for the picture: the
        // hint over it says so, and the controls are one more tap away.
        onTap: parked ? () => unawaited(player.showPicture()) : widget.onTap,
        onDoubleTapDown: (details) => _tapAt = details.localPosition,
        onDoubleTap: () => _handleDoubleTap(constraints.maxWidth),
        child: Container(
          color: Colors.black,
          width: double.infinity,
          child: Stack(
            alignment: Alignment.center,
            children: [
              if (widget.expand)
                video
              else
                // Stacked above a queue: a fixed 16:9 box, capped so a
                // tall window cannot push the queue out of sight.
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 320),
                  child: AspectRatio(aspectRatio: 16 / 9, child: video),
                ),
              if (parked)
                // Above centre: the controls stay up over a stopped
                // picture, and at the centre the scrubber ran through it.
                const Positioned.fill(
                  child: IgnorePointer(
                    child: Align(
                      alignment: Alignment(0, -0.5),
                      child: _PictureStopped(),
                    ),
                  ),
                ),
              if (_flashForward != null)
                Positioned.fill(
                  child: IgnorePointer(
                    child: Align(
                      alignment: _flashForward!
                          ? Alignment.centerRight
                          : Alignment.centerLeft,
                      child: _SeekFlash(forward: _flashForward!, step: _step),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Over a picture stopped to save the battery, saying why it is still
/// and how to have it back.
///
/// Without it, coming back to the app after a while shows a frozen
/// frame over sound that is plainly still playing, which reads as the
/// video having hung.
class _PictureStopped extends StatelessWidget {
  const _PictureStopped();

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(12),
      ),
      child: const Padding(
        padding: EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(LucideIcons.video, size: 22, color: Colors.white),
            SizedBox(height: 6),
            Text(
              'Tap to show the picture',
              style: TextStyle(
                color: Colors.white,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
            SizedBox(height: 2),
            Text(
              'Stopped while you were away, to save battery',
              style: TextStyle(color: Colors.white70, fontSize: 11),
            ),
          ],
        ),
      ),
    );
  }
}

/// The marker that appears on the side a double tap landed on.
class _SeekFlash extends StatelessWidget {
  const _SeekFlash({required this.forward, required this.step});

  final bool forward;
  final Duration step;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 28),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.55),
          shape: BoxShape.circle,
        ),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                forward ? LucideIcons.chevronsRight : LucideIcons.chevronsLeft,
                size: 22,
                color: Colors.white,
              ),
              Text(
                '${step.inSeconds}s',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The stand-in for the video surface while listening.
class _AudioHeader extends StatelessWidget {
  const _AudioHeader({required this.item, required this.expand});

  final QueueItem item;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    // Given room, show it large; stacked above a queue, stay compact —
    // that space belongs to the queue.
    if (expand) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(LucideIcons.music, size: 48, color: scheme.primary),
              const SizedBox(height: 16),
              Text(
                item.title,
                textAlign: TextAlign.center,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 6),
              Text(
                'Audio only',
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppTheme.gutter,
        12,
        AppTheme.gutter,
        2,
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
            ),
            child: Icon(LucideIcons.music, size: 18, color: scheme.primary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  item.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(
                    context,
                  ).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
                Text(
                  'Audio only',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Scrubber extends StatefulWidget {
  const _Scrubber({required this.services});

  final AppServices services;

  @override
  State<_Scrubber> createState() => _ScrubberState();
}

class _ScrubberState extends State<_Scrubber> {
  /// Where the finger is, while it is down.
  ///
  /// Non-null means the user owns the thumb and the position stream must
  /// not move it. Without this the thumb showed whatever the player last
  /// reported, which lags the finger and keeps advancing as playback
  /// continues — so it wandered during the drag and carried on after
  /// release, while every tick fired another seek.
  double? _dragMs;

  @override
  Widget build(BuildContext context) {
    final player = widget.services.player;
    final max = player.duration.inMilliseconds.toDouble();
    final live = player.position.inMilliseconds.clamp(
      0,
      player.duration.inMilliseconds,
    );
    final value = _dragMs ?? live.toDouble();
    final shown = Duration(milliseconds: value.round());
    final scheme = Theme.of(context).colorScheme;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 3,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
          ),
          child: Slider(
            // A zero-length media has nothing to drag, and Slider
            // rejects max == min.
            value: max <= 0 ? 0 : value.clamp(0, max),
            max: max <= 0 ? 1 : max,
            onChangeStart: max <= 0 ? null : (v) => setState(() => _dragMs = v),
            onChanged: max <= 0 ? null : (v) => setState(() => _dragMs = v),
            // One seek, on release. Seeking every tick of the drag made
            // the player chase the finger and never catch up.
            onChangeEnd: max <= 0
                ? null
                : (v) async {
                    await player.seek(Duration(milliseconds: v.round()));
                    // Only now: releasing the thumb before the seek has
                    // landed would snap it back to the old position for
                    // a frame.
                    if (mounted) setState(() => _dragMs = null);
                  },
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppTheme.gutter + 4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              // Follows the thumb, so a drag reads out where it is
              // heading rather than where playback still is.
              Text(
                formatRemaining(shown),
                style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
              ),
              Text(
                formatRemaining(player.duration),
                style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Transport extends StatelessWidget {
  const _Transport({
    required this.services,
    required this.fullscreen,
    required this.onToggleFullscreen,
  });

  final AppServices services;
  final bool fullscreen;
  final VoidCallback onToggleFullscreen;

  static const _rates = [0.75, 1.0, 1.25, 1.5, 2.0];

  /// Width reserved on each side of the transport. Both flanks get it
  /// whether or not they have anything in them, which is what keeps the
  /// play button on the centre line.
  static const _flank = 74.0;

  @override
  Widget build(BuildContext context) {
    final player = services.player;
    final item = player.current;
    final scheme = Theme.of(context).colorScheme;
    final canShowVideo = item != null && !item.audioOnlyFile;

    // Equal spacers only centre the transport when what flanks it is
    // the same width, and it was not: one button on the left against
    // fullscreen plus the speed menu on the right, which pushed play
    // left of centre. Both flanks are now pinned to the same width, so
    // the play button lands on the true middle of the pane — and it
    // stays a single Row, so nothing can overlap the way a Stack did
    // at phone width.
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 2, 4, 6),
      child: Row(
        children: [
          // Parking the app for listening with the screen off is a
          // transport-level action, so it sits with the transport.
          SizedBox(
            width: _flank,
            child: canShowVideo
                ? Align(
                    alignment: Alignment.centerLeft,
                    child: IconButton(
                      tooltip: player.videoVisible
                          ? 'Listen only'
                          : 'Show video',
                      visualDensity: VisualDensity.compact,
                      onPressed: () =>
                          player.setVideoVisible(!player.videoVisible),
                      icon: Icon(
                        player.videoVisible
                            ? LucideIcons.music
                            : LucideIcons.video,
                        size: 17,
                      ),
                    ),
                  )
                : null,
          ),
          const Spacer(),
          IconButton(
            tooltip: 'Previous',
            visualDensity: VisualDensity.compact,
            onPressed: player.hasPrevious ? player.skipToPrevious : null,
            icon: const Icon(LucideIcons.skipBack, size: 18),
          ),
          IconButton(
            tooltip: 'Back 10s',
            visualDensity: VisualDensity.compact,
            onPressed: () => player.skip(const Duration(seconds: -10)),
            icon: const Icon(Icons.replay_10, size: 22),
          ),
          IconButton.filled(
            tooltip: player.playing ? 'Pause' : 'Play',
            iconSize: 22,
            onPressed: player.togglePlayPause,
            icon: Icon(player.playing ? LucideIcons.pause : LucideIcons.play),
          ),
          IconButton(
            tooltip: 'Forward 10s',
            visualDensity: VisualDensity.compact,
            // Matches the back step. The podcast convention pairs a
            // short step back with a long one forward to clear ad
            // breaks; there are none here, so the two are the same
            // size and the control behaves the same in both hands.
            onPressed: () => player.skip(const Duration(seconds: 10)),
            icon: const Icon(Icons.forward_10, size: 22),
          ),
          IconButton(
            tooltip: 'Next',
            visualDensity: VisualDensity.compact,
            onPressed: player.hasNext ? player.skipToNext : null,
            icon: const Icon(LucideIcons.skipForward, size: 18),
          ),
          const Spacer(),
          SizedBox(
            width: _flank,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                IconButton(
                  tooltip: fullscreen ? 'Leave fullscreen' : 'Fullscreen',
                  visualDensity: VisualDensity.compact,
                  onPressed: onToggleFullscreen,
                  icon: Icon(
                    fullscreen ? LucideIcons.minimize : LucideIcons.maximize,
                    size: 16,
                  ),
                ),
                PopupMenuButton<double>(
                  tooltip: 'Playback speed',
                  initialValue: player.rate,
                  onSelected: player.setRate,
                  itemBuilder: (context) => [
                    for (final rate in _rates)
                      PopupMenuItem(value: rate, child: Text('${rate}x')),
                  ],
                  child: SizedBox(
                    width: 34,
                    child: Text(
                      '${player.rate}x',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
