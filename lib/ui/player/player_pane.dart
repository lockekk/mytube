import 'dart:async';
import 'dart:math';

import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../l10n/l10n.dart';
import '../../models/queue_item.dart';
import '../../services/core/app_services.dart';
import '../../services/ytdlp/ytdlp_backend.dart';
import '../../services/ytdlp/ytdlp_errors.dart';
import '../theme/app_theme.dart';
import 'scrub_strip.dart';
import 'seek_burst.dart';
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

  static const _fade = Duration(milliseconds: 180);

  bool _controlsVisible = true;
  Timer? _hideTimer;

  /// The scrubber, for a drag that starts on the line left behind when
  /// the controls are away: one thumb and one time readout, whichever
  /// the finger came down on.
  final _bottomBar = GlobalKey<_BottomBarState>();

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
    // Listening, there is no picture at all to keep clear.
    if (playing && !parked && video) {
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

  /// Brings the controls up if they are not, and restarts the countdown.
  void _keepVisible() {
    if (!_controlsVisible) setState(() => _controlsVisible = true);
    _scheduleHide();
  }

  /// A finger on the controls holds them up until it lifts, so they do
  /// not fade out from under a scrubber drag that outlasts the countdown.
  void _hold() {
    _hideTimer?.cancel();
    if (!_controlsVisible) setState(() => _controlsVisible = true);
  }

  void _toggleControls() {
    // Listening, the controls cover nothing, and putting them away would
    // only leave an empty box. A tap brings them back if a run of seeks
    // took them away, and otherwise leaves them be.
    if (!_services!.player.videoVisible) {
      _keepVisible();
      return;
    }
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) _scheduleHide();
  }

  /// A double tap on the player puts the controls away, as YouTube does.
  /// The marker on the side is what answers the taps, and every tap after
  /// the first two has to reach the picture rather than whichever button
  /// it lands on.
  void _onSeekStart() {
    _hideTimer?.cancel();
    if (_controlsVisible) setState(() => _controlsVisible = false);
  }

  /// The least height the controls are given, whatever the picture's:
  /// room for the top row, the transport and the bottom row without
  /// them running into each other.
  static const _minControlsHeight = 180.0;

  /// Where in the pane the controls go: across its full width, and
  /// from the top of the picture to the bottom of it.
  ///
  /// A pane dragged taller than its video letterboxes it, and pinned to
  /// the pane's own edges the scrubber sat in the black under the
  /// picture rather than along the bottom of it, which is where YouTube
  /// keeps it. YouTube's player box is always the video's own shape, so
  /// its edges and the picture's are the same thing; here they are not.
  /// Across, a tall video's pillarbox is room the transport can use, as
  /// it is on YouTube, so only the height follows the picture.
  ///
  /// Listening takes the same band, over the ground standing where the
  /// picture would be. Spread over the whole pane instead, every control
  /// jumped up or down on the switch between the two, which looked like
  /// the split itself moving.
  static Rect _controlsBand(Size pane, double aspect) {
    // The picture is fitted whole and centred, which is how media_kit's
    // Video draws it.
    final picture = min(pane.height, pane.width / aspect);
    final height = min(pane.height, max(picture, _minControlsHeight));
    return Rect.fromLTWH(0, (pane.height - height) / 2, pane.width, height);
  }

  /// Paused, the controls come back once the taps stop, as they would for
  /// any pause: there is a still frame to look at and nothing to keep
  /// clear. Listening, they come back regardless.
  void _onSeekEnd() {
    final player = _services?.player;
    if (player == null || (player.playing && player.videoVisible)) return;
    if (!_controlsVisible) setState(() => _controlsVisible = true);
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

    final video = player.videoVisible;

    // Laid out the way YouTube lays its player out, over the picture
    // rather than under it: the frame dims, what is playing and how sits
    // along the top, the transport across the middle where a thumb
    // already rests, and the time and the scrubber along the bottom.
    //
    // Listening is the same player with a dark ground where the picture
    // would be, not a layout of its own: switching to it and back moves
    // nothing under the user's thumb.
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
            _Surface(
              services: services,
              expand: widget.expand,
              onTap: _toggleControls,
              onSeekStart: _onSeekStart,
              onSeekEnd: _onSeekEnd,
            ),
            if (video)
              Positioned.fill(
                child: IgnorePointer(
                  child: AnimatedOpacity(
                    opacity: _controlsVisible ? 1 : 0,
                    duration: _fade,
                    curve: Curves.easeOut,
                    child: const ColoredBox(color: _dim),
                  ),
                ),
              ),
            Positioned.fill(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final pane = constraints.biggest;
                  final band = _controlsBand(
                    pane,
                    player.videoAspect ?? 16 / 9,
                  );
                  return Stack(
                    children: [
                      // With the controls away, a hairline along the
                      // bottom of the picture is all that is left saying
                      // how far in the video is. Not in fullscreen,
                      // where YouTube leaves the picture alone.
                      if (video && !widget.fullscreen)
                        Positioned(
                          left: 0,
                          right: 0,
                          top: band.bottom - 2,
                          height: 2,
                          child: IgnorePointer(
                            child: AnimatedOpacity(
                              opacity: _controlsVisible ? 0 : 1,
                              duration: _fade,
                              child: CustomPaint(
                                painter: _BarPainter(
                                  fraction: player.progress ?? 0,
                                  inset: 0,
                                  trackY: 1,
                                  thickness: 2,
                                  thumb: 0,
                                ),
                              ),
                            ),
                          ),
                        ),
                      // The line above only paints, so this is what
                      // answers a finger on it. Under the controls, not
                      // in them: they take no touches while they are
                      // away, and once they are up the scrubber lies
                      // over this and has the same strip to itself. It
                      // has to stay mounted through that, or showing
                      // them would end the drag that asked for them, and
                      // through a change of item too: a recogniser taken
                      // away mid-drag never reports the release, and the
                      // thumb would stay wherever it was left.
                      if (!widget.fullscreen)
                        Positioned(
                          left: 0,
                          right: 0,
                          top: band.bottom - _BottomBarState._barHeight,
                          height: _BottomBarState._barHeight,
                          child: ScrubStrip(
                            onDrag: (fraction) {
                              if (player.duration <= Duration.zero) return;
                              _hold();
                              _bottomBar.currentState?._dragTo(fraction);
                            },
                            onRelease: () {
                              _bottomBar.currentState?._release();
                              _scheduleHide();
                            },
                          ),
                        ),
                      Positioned.fromRect(
                        rect: band,
                        child: IgnorePointer(
                          ignoring: !_controlsVisible,
                          child: AnimatedOpacity(
                            opacity: _controlsVisible ? 1 : 0,
                            duration: _fade,
                            curve: Curves.easeOut,
                            // Translucent, and nothing in the controls
                            // paints a ground of its own: a tap between
                            // the buttons falls through to the picture,
                            // so it puts the controls away and a double
                            // tap there seeks.
                            child: Listener(
                              behavior: HitTestBehavior.translucent,
                              onPointerDown: (_) => _hold(),
                              onPointerUp: (_) => _scheduleHide(),
                              onPointerCancel: (_) => _scheduleHide(),
                              // Only against an edge of the screen does
                              // the band need keeping clear of the
                              // system bars and the camera cutout. Beside
                              // the queue that is a no-op anyway: the
                              // page's own SafeArea has taken the insets.
                              child: SafeArea(
                                top: band.top <= 0,
                                bottom: band.bottom >= pane.height,
                                child: _PlayerControls(
                                  bottomBar: _bottomBar,
                                  services: services,
                                  fullscreen: widget.fullscreen,
                                  onToggleFullscreen:
                                      widget.onToggleFullscreen,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// How far the picture darkens under the controls.
///
/// Drawn on the video, the theme's own colours have no surface left:
/// over a bright frame they simply disappear. So the whole frame dims,
/// as YouTube's does, and everything on it is drawn in white.
const _dim = Color(0x73000000);

/// Behind each button in the middle, so they still read on a frame the
/// dimming has not darkened enough.
const _buttonGround = Color(0x4D000000);

/// The played part of the scrubber.
const _played = AppTheme.seed;

const _rates = [0.75, 1.0, 1.25, 1.5, 2.0];

/// The picture, or the ground standing in for it while listening, and
/// the gestures on it.
///
/// Follows what YouTube does: a single tap summons the controls or
/// dismisses them, and a double tap on the left or right half steps back
/// or forward. Each tap after that, while they keep coming quickly, steps
/// again, so three quick taps more go forty seconds, not ten. Play and
/// pause is the button under the finger once the controls are up —
/// tapping the picture for it, as this used to, leaves no gesture to
/// bring them back with.
class _Surface extends StatefulWidget {
  const _Surface({
    required this.services,
    required this.expand,
    required this.onTap,
    required this.onSeekStart,
    required this.onSeekEnd,
  });

  final AppServices services;
  final bool expand;

  /// Shows the controls, or puts them away again.
  final VoidCallback onTap;

  /// A run of taps seeking has begun, or has stopped.
  final VoidCallback onSeekStart;
  final VoidCallback onSeekEnd;

  @override
  State<_Surface> createState() => _SurfaceState();
}

class _SurfaceState extends State<_Surface> {
  final _burst = SeekBurst();
  bool _seeking = false;

  /// The first tap of what may be a double tap, waiting out the window
  /// for a second one before it is taken as a single tap.
  ///
  /// Done by hand rather than with a double-tap recognizer, which only
  /// ever pairs taps up: the third tap of a run would start a new pair
  /// and be held back the whole window, so a run of quick taps came out
  /// as a seek on every second one, late.
  Timer? _pendingTap;

  @override
  void initState() {
    super.initState();
    _burst.addListener(_onBurst);
  }

  @override
  void dispose() {
    _pendingTap?.cancel();
    _burst.dispose();
    super.dispose();
  }

  void _onBurst() {
    if (_burst.active == _seeking) return;
    _seeking = _burst.active;
    _seeking ? widget.onSeekStart() : widget.onSeekEnd();
  }

  void _handleTapUp(TapUpDetails details, double width) {
    final forward = details.localPosition.dx >= width / 2;
    final second = _pendingTap?.isActive ?? false;
    if (_burst.active || second) {
      _pendingTap?.cancel();
      unawaited(widget.services.player.skip(_burst.tap(forward: forward)));
      return;
    }
    _pendingTap = Timer(kDoubleTapTimeout, _handleSingleTap);
  }

  void _handleSingleTap() {
    final player = widget.services.player;
    // While the picture is stopped, the tap is for the picture: the
    // hint over it says so, and the controls are already up.
    if (player.pictureParked) {
      unawaited(player.showPicture());
    } else {
      widget.onTap();
    }
  }

  @override
  Widget build(BuildContext context) {
    final player = widget.services.player;
    final picture = !player.videoVisible
        ? _AudioGround(aspect: player.videoAspect ?? 16 / 9)
        : Video(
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

    return LayoutBuilder(
      builder: (context, constraints) => GestureDetector(
        // Opaque so the letterboxing either side of the picture takes
        // taps too, rather than only the picture itself.
        behavior: HitTestBehavior.opaque,
        onTapUp: (details) => _handleTapUp(details, constraints.maxWidth),
        child: Container(
          color: Colors.black,
          width: double.infinity,
          child: Stack(
            alignment: Alignment.center,
            children: [
              if (widget.expand)
                picture
              else
                // Stacked above a queue: a fixed 16:9 box, capped so a
                // tall window cannot push the queue out of sight.
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 320),
                  child: AspectRatio(aspectRatio: 16 / 9, child: picture),
                ),
              Positioned.fill(
                child: IgnorePointer(child: _SeekRipple(burst: _burst)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Where the picture would be, while listening.
///
/// Exactly where: the picture's own shape, fitted and centred the way
/// media_kit draws it, with the same black around it. Switching between
/// listening and watching then changes the picture and nothing else.
/// Dark like the ground under a video, so the white controls over it
/// read the same.
class _AudioGround extends StatelessWidget {
  const _AudioGround({required this.aspect});

  final double aspect;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: AspectRatio(
        aspectRatio: aspect,
        child: const DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              radius: 1.2,
              colors: [Color(0xFF2A2A30), Color(0xFF0E0E10)],
            ),
          ),
        ),
      ),
    );
  }
}

/// The band that lights up on the side being tapped, counting the run:
/// "10 seconds", "20 seconds". Double-tapping a quiet or still moment
/// otherwise looks like nothing happened.
class _SeekRipple extends StatefulWidget {
  const _SeekRipple({required this.burst});

  final SeekBurst burst;

  @override
  State<_SeekRipple> createState() => _SeekRippleState();
}

class _SeekRippleState extends State<_SeekRipple>
    with SingleTickerProviderStateMixin {
  late final _arrows = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  /// What the run said last. Held after it ends, so the band can fade
  /// out with its words still in it rather than go blank first.
  bool _forward = true;
  int _seconds = 0;

  @override
  void initState() {
    super.initState();
    widget.burst.addListener(_onBurst);
  }

  @override
  void dispose() {
    widget.burst.removeListener(_onBurst);
    _arrows.dispose();
    super.dispose();
  }

  void _onBurst() {
    final burst = widget.burst;
    setState(() {
      if (burst.active) {
        _forward = burst.forward;
        _seconds = burst.total.inSeconds;
      }
    });
    if (!burst.active) {
      _arrows.stop();
    } else if (!_arrows.isAnimating) {
      _arrows.repeat();
    }
  }

  /// The three arrows light one after another, in the direction of the
  /// seek.
  double _arrowOpacity(int i) {
    final phase = (_arrows.value - i / 3) % 1.0;
    return phase < 1 / 3 ? 1.0 : 0.35;
  }

  @override
  Widget build(BuildContext context) {
    const shadow = [Shadow(color: Colors.black54, blurRadius: 4)];
    return AnimatedOpacity(
      opacity: widget.burst.active ? 1 : 0,
      duration: const Duration(milliseconds: 250),
      child: _seconds == 0
          ? null
          : ClipPath(
              clipper: _BandClipper(forward: _forward),
              child: ColoredBox(
                color: const Color(0x33FFFFFF),
                child: Align(
                  // The middle of the band: it runs from the 0.6 mark
                  // to the edge.
                  alignment: Alignment(_forward ? 0.6 : -0.6, 0),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Transform.flip(
                        flipX: !_forward,
                        child: AnimatedBuilder(
                          animation: _arrows,
                          builder: (context, _) => Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (var i = 0; i < 3; i++)
                                Opacity(
                                  opacity: _arrowOpacity(i),
                                  // The glyph has room either side of
                                  // it; narrowed, the three close up
                                  // into one mark.
                                  child: const Align(
                                    widthFactor: 0.55,
                                    child: Icon(
                                      Icons.play_arrow_rounded,
                                      size: 20,
                                      color: Colors.white,
                                      shadows: shadow,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        context.l10n.secondsCount(_seconds),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          shadows: shadow,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}

/// The shape of [_SeekRipple]: an oval a whole picture wide, standing
/// mostly off the edge, so what is left on screen is a band whose inner
/// side bows toward the middle.
class _BandClipper extends CustomClipper<Path> {
  const _BandClipper({required this.forward});

  final bool forward;

  @override
  Path getClip(Size size) {
    final left = forward ? size.width * 0.6 : -size.width * 0.6;
    return Path()
      ..addOval(
        Rect.fromLTWH(left, -size.height * 0.25, size.width, size.height * 1.5),
      );
  }

  @override
  bool shouldReclip(_BandClipper oldClipper) => oldClipper.forward != forward;
}

/// Everything drawn over the picture while the controls are up.
class _PlayerControls extends StatelessWidget {
  const _PlayerControls({
    required this.bottomBar,
    required this.services,
    required this.fullscreen,
    required this.onToggleFullscreen,
  });

  final Key bottomBar;
  final AppServices services;
  final bool fullscreen;
  final VoidCallback onToggleFullscreen;

  @override
  Widget build(BuildContext context) {
    final player = services.player;
    final item = player.current;
    // The app bar names the video everywhere but fullscreen, which has
    // no app bar; there the name moves onto the picture, as YouTube's
    // does.
    final title =
        fullscreen && item != null && item.hasTitle ? item.title : null;

    return Stack(
      children: [
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 4, 0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (title != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      if (player.pictureParked)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: _PictureStopped(
                            onTap: () => unawaited(player.showPicture()),
                          ),
                        ),
                    ],
                  ),
                ),
                // Quality, sound only among them, and speed are both how
                // it plays, so they sit together. Both are the same
                // square and centred on one line; a row aligned to the
                // top put the shorter one's middle higher.
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _QualityMenu(services: services),
                    _SpeedMenu(services: services),
                  ],
                ),
              ],
            ),
          ),
        ),
        Center(child: _CenterTransport(services: services)),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: _BottomBar(
            key: bottomBar,
            services: services,
            fullscreen: fullscreen,
            onToggleFullscreen: onToggleFullscreen,
          ),
        ),
      ],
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
  const _PictureStopped({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black.withValues(alpha: 0.6),
      borderRadius: BorderRadius.circular(AppTheme.radius),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppTheme.radius),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(LucideIcons.video, size: 18, color: Colors.white),
              const SizedBox(width: 10),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      context.l10n.tapToShowPicture,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      context.l10n.pictureStoppedAway,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white70, fontSize: 11),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// What an entry of [_QualityMenu] asks for, besides a [Resolution].
enum _Keep {
  /// The picture already open, at whatever size it is.
  picture,

  /// Sound alone.
  sound,
}

/// The resolution playing, and the others to switch to: "1080p" while
/// there is a picture, headphones while there is only sound.
///
/// Where the listen-only button was, and it does that job too: sound
/// only is the last entry, and costs nothing. Which of the sizes on it
/// the video has, in a format this device can play, is asked once as it
/// starts playing on Wi-Fi (see [DownloadManager.prefetchResolutions]),
/// and the rest are greyed out; on mobile data they all are. A size the
/// file does not have is fetched in the background
/// while this one plays on, and takes over where playback has got to
/// once it lands; a line along the bottom of the badge says how far it
/// has got.
class _QualityMenu extends StatelessWidget {
  const _QualityMenu({required this.services});

  final AppServices services;

  /// Long enough to read a line, and gone without being dismissed.
  static const _snack = Duration(seconds: 3);

  @override
  Widget build(BuildContext context) {
    // The pane rebuilds with the player; the progress of a switch is
    // the queue's.
    return ListenableBuilder(
      listenable: services.queue,
      builder: (context, _) => _build(context),
    );
  }

  Widget _build(BuildContext context) {
    final state = _QualityState.of(services);
    if (state.item == null) return const SizedBox.shrink();
    final video = state.video;
    final band = state.band;
    final lines = state.lines;
    final target = state.target;
    // Read as the menu opens, and fixed while it is: it names the picture
    // the user is choosing to keep.
    final here = state.here;

    return PopupMenuButton<Object>(
      tooltip: context.l10n.quality,
      onOpened: () => _check(context),
      onSelected: (value) => _pick(context, value),
      constraints: _MenuRow.menuWidth,
      menuPadding: _MenuRow.menuPadding,
      itemBuilder: (context) => [
        for (final r in Resolution.values)
          _QualityItem(services: services, value: r, label: r.label),
        if (here != null)
          _QualityItem(services: services, value: _Keep.picture, label: here),
        _QualityItem(
          services: services,
          value: _Keep.sound,
          label: context.l10n.audioOnly,
        ),
      ],
      // The same square as the speed beside it, wide enough for "1080p"
      // so the badge keeps its place whatever it says.
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 56, minHeight: 48),
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              border: Border.all(color: Colors.white, width: 1.5),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                SizedBox(
                  height: 16,
                  child: Center(
                    widthFactor: 1,
                    child: !video
                        ? const Icon(LucideIcons.headphones,
                            size: 14, color: Colors.white)
                        : band != null || lines != null
                            ? Text(
                                band?.label ?? '${lines}p',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  height: 1.2,
                                ),
                              )
                            : const Icon(LucideIcons.video,
                                size: 14, color: Colors.white),
                  ),
                ),
                if (target != null)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: -1,
                    child: LinearProgressIndicator(
                      value: state.progress,
                      minHeight: 2,
                      color: _played,
                      backgroundColor: Colors.white24,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static void _say(ScaffoldMessengerState messenger, String message) =>
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message), duration: _snack));

  /// Asks YouTube what the video has, when the check made as it started
  /// playing did not get an answer.
  void _check(BuildContext context) {
    final item = services.player.current;
    final queue = services.queue;
    if (item == null || item.resolutions != null) return;
    // Nothing on it could be fetched on mobile data, so nothing is asked.
    if (!services.network.isUnmetered) return;
    final messenger = ScaffoldMessenger.of(context);
    final l10n = context.l10n;
    unawaited(queue.checkResolutions(item.id).catchError((Object e) {
      _say(messenger, l10n.couldNotCheckSizes(briefError(e)));
      return const <Resolution, String>{};
    }));
  }

  void _pick(BuildContext context, Object value) {
    final state = _QualityState.of(services);
    final item = state.item;
    if (item == null) return;
    final player = services.player;
    final queue = services.queue;
    // Picking what is already there calls off a switch on its way: the
    // user has changed their mind.
    switch (value) {
      case _Keep.sound:
        unawaited(queue.cancelSwitch(item.id));
        unawaited(player.setVideoVisible(false));
      case _Keep.picture:
        unawaited(queue.cancelSwitch(item.id));
        unawaited(player.setVideoVisible(true));
      case final Resolution r when state.has(r):
        unawaited(queue.cancelSwitch(item.id));
        unawaited(player.setVideoVisible(true));
      case final Resolution r:
        if (queue.switchingTo(item.id) == r) return;
        unawaited(_switch(context, item, r));
    }
  }

  Future<void> _switch(
    BuildContext context,
    QueueItem item,
    Resolution resolution,
  ) async {
    // Taken now: the pane can be rebuilt away, by a turn to fullscreen,
    // long before the download has an answer.
    final messenger = ScaffoldMessenger.of(context);
    final l10n = context.l10n;
    final label = resolution.label;
    _say(messenger, l10n.gettingQuality(label));
    try {
      await services.queue.switchResolution(item.id, resolution);
    } on YtdlpCancelled {
      // A later pick, or the item going away; nothing to tell.
    } on YtdlpException catch (e) {
      // YouTube said it had this size when it was checked, so this is
      // rare; the queue forgets the answer, and asks again next time.
      _say(
          messenger,
          e.message.toLowerCase().contains('requested format is not available')
              ? l10n.qualityGone(label)
              : l10n.couldNotGetQuality(label, briefError(e)));
    }
  }
}

/// What [_QualityMenu] shows, read afresh on every change.
class _QualityState {
  _QualityState._({
    required this.item,
    required this.video,
    required this.lines,
    required this.target,
    required this.progress,
    required this.offered,
    required this.onWifi,
  });

  factory _QualityState.of(AppServices services) {
    final item = services.player.current;
    final queue = services.queue;
    return _QualityState._(
      item: item,
      video: services.player.videoVisible,
      lines: services.player.resolution,
      target: item == null ? null : queue.switchingTo(item.id),
      progress: item == null ? null : queue.switchProgress(item.id),
      offered: item?.resolutions?.keys.toSet(),
      onWifi: services.network.isUnmetered,
    );
  }

  final QueueItem? item;
  final bool video;

  /// The short side of the picture open now. See [PlayerService.resolution].
  final int? lines;

  /// The resolution being fetched to take over, and how far it has got.
  final Resolution? target;
  final double? progress;

  /// What YouTube said the video has in a format this device plays,
  /// once it has said.
  final Set<Resolution>? offered;

  /// Sizes are fetched on Wi-Fi only. See [DownloadManager.switchAllowed].
  final bool onWifi;

  bool get hasPicture => item != null && !item!.audioOnlyFile;

  Resolution? get band {
    final lines = this.lines;
    if (lines == null) return null;
    return Resolution.values.where((r) => r.contains(lines)).firstOrNull;
  }

  /// True when [r] is the picture open now, so picking it costs nothing.
  bool has(Resolution r) => hasPicture && band == r;

  /// The picture open now, when it is in none of the bands. It still
  /// needs an entry, or sound only would be a door with no way back but
  /// a download.
  String? get here => hasPicture && band == null
      ? (lines == null ? L10n.current.modeVideo : '${lines}p')
      : null;

  bool checks(Object value) => switch (value) {
        _Keep.sound => !video,
        _Keep.picture => video && band == null,
        final Resolution r => video && band == r,
        _ => false,
      };

  /// Whether [value] can be picked: anything already here, and on
  /// Wi-Fi a size the video has in a format this device plays, once its
  /// file is on disk.
  bool enables(Object value) => switch (value) {
        final Resolution r => has(r) ||
            target == r ||
            (onWifi &&
                (item?.isPlayable ?? false) &&
                (offered?.contains(r) ?? false)),
        _ => true,
      };
}

/// One line of [_QualityMenu], kept up to date while the menu is open.
///
/// A popup's entries are built once, as it opens, and the answer from
/// YouTube and a switch both move on under them: built the plain way,
/// the menu went on saying 720p over a 1080p that had landed minutes
/// before, and a size could not be greyed out once its answer came in.
/// So this is laid out as a menu item is, and decides afresh on every
/// change whether it can be picked.
class _QualityItem extends PopupMenuEntry<Object> {
  const _QualityItem({
    required this.services,
    required this.value,
    required this.label,
  });

  final AppServices services;
  final Object value;
  final String label;

  @override
  double get height => _MenuRow.height;

  @override
  bool represents(Object? value) => false;

  @override
  State<_QualityItem> createState() => _QualityItemState();
}

class _QualityItemState extends State<_QualityItem> {
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final services = widget.services;
    final value = widget.value;
    return ListenableBuilder(
      listenable: Listenable.merge(
          [services.player, services.queue, services.network]),
      builder: (context, _) {
        final state = _QualityState.of(services);
        final enabled = state.enables(value);
        final muted = scheme.onSurfaceVariant;
        Widget? trailing;
        if (value case final Resolution r) {
          if (state.target == r) {
            final progress = state.progress;
            trailing = Text(
              progress == null ? '…' : '${(progress * 100).round()}%',
              style: TextStyle(color: muted, fontSize: 11),
            );
          } else if (enabled && !state.has(r)) {
            trailing = Icon(LucideIcons.download, size: 14, color: muted);
          }
        }
        return _MenuRow(
          label: widget.label,
          checked: state.checks(value),
          enabled: enabled,
          trailing: trailing,
          onTap: () => Navigator.pop<Object>(context, value),
        );
      },
    );
  }
}

/// A line of the player's menus: a tick for what is in force, the
/// label, and room after it for a note. Narrow and short, so a menu of
/// them sits over a corner of the picture rather than across it.
class _MenuRow extends StatelessWidget {
  const _MenuRow({
    required this.label,
    this.checked = false,
    this.enabled = true,
    this.trailing,
    this.onTap,
  });

  static const height = 40.0;

  /// Room for the longest label, "Audio only". Set, rather than rounded
  /// up to the next 56 the way a menu is by default.
  static const menuWidth = BoxConstraints.tightFor(width: 120);
  static const menuPadding = EdgeInsets.symmetric(vertical: 4);

  final String label;
  final bool checked;
  final bool enabled;
  final Widget? trailing;

  /// Null when the menu item around it takes the tap.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final trailing = this.trailing;
    final row = Container(
      constraints: const BoxConstraints(minHeight: height),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      alignment: AlignmentDirectional.centerStart,
      child: DefaultTextStyle(
        style: theme.textTheme.labelLarge!.copyWith(
          color: enabled
              ? scheme.onSurface
              : scheme.onSurface.withValues(alpha: 0.38),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 16,
              child: checked ? const Icon(Icons.done, size: 16) : null,
            ),
            const SizedBox(width: 8),
            Expanded(child: Text(label)),
            if (trailing != null) ...[const SizedBox(width: 6), trailing],
          ],
        ),
      ),
    );
    if (onTap == null) return row;
    return InkWell(onTap: enabled ? onTap : null, child: row);
  }
}

/// The speed, as the rate itself: "1x", "1.5x".
///
/// Not behind a gear, as YouTube keeps it. The app bar right above
/// already has a gear, for the app's settings, and a second one on the
/// picture read as the same thing twice. The rate is also worth seeing
/// at all times: a video playing fast with nothing on screen saying so
/// is easy to mistake for a fault.
class _SpeedMenu extends StatelessWidget {
  const _SpeedMenu({required this.services});

  final AppServices services;

  @override
  Widget build(BuildContext context) {
    final player = services.player;
    final rate = player.rate;
    return PopupMenuButton<double>(
      tooltip: context.l10n.playbackSpeed,
      onSelected: player.setRate,
      // The quality menu's rows, so the two menus side by side match.
      constraints: _MenuRow.menuWidth,
      menuPadding: _MenuRow.menuPadding,
      itemBuilder: (context) => [
        for (final value in _rates)
          PopupMenuItem(
            value: value,
            height: _MenuRow.height,
            padding: EdgeInsets.zero,
            child: _MenuRow(
              label: value == 1.0 ? context.l10n.speedNormal : _rateLabel(value),
              checked: value == rate,
            ),
          ),
      ],
      // The same 48 square as the quality beside it, so the two share a
      // centre line.
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              border: Border.all(color: Colors.white, width: 1.5),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(
              _rateLabel(rate),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w700,
                height: 1.2,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// "1x" and "2x" rather than "1.0x" and "2.0x".
  static String _rateLabel(double rate) => rate == rate.roundToDouble()
      ? '${rate.toInt()}x'
      : '${rate}x';
}

/// Previous, back, play, forward, next, across the middle of the picture.
///
/// YouTube's own middle row is only previous, play and next, with the
/// steps left to the double tap. The step buttons stay here as well: on a
/// desktop a double click is no gesture anyone looks for, and the buttons
/// count a run of quick taps the same way the double tap does.
class _CenterTransport extends StatelessWidget {
  const _CenterTransport({required this.services});

  final AppServices services;

  static ButtonStyle _round(double size) => IconButton.styleFrom(
        fixedSize: Size.square(size),
        minimumSize: Size.square(size),
        padding: EdgeInsets.zero,
        backgroundColor: _buttonGround,
        disabledBackgroundColor: _buttonGround,
        foregroundColor: Colors.white,
        disabledForegroundColor: Colors.white38,
      );

  @override
  Widget build(BuildContext context) {
    final player = services.player;
    final side = _round(48);
    // Scaled down rather than wrapped or clipped when the pane is
    // dragged narrower than the row.
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: context.l10n.previous,
            style: side,
            onPressed: player.hasPrevious ? player.skipToPrevious : null,
            icon: const Icon(Icons.skip_previous_rounded, size: 30),
          ),
          const SizedBox(width: 12),
          _SeekButton(
            services: services,
            forward: false,
            size: 28,
            style: side,
          ),
          const SizedBox(width: 16),
          IconButton(
            tooltip: player.playing ? context.l10n.pause : context.l10n.play,
            style: _round(68),
            onPressed: player.togglePlayPause,
            icon: Icon(
              player.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              size: 44,
            ),
          ),
          const SizedBox(width: 16),
          _SeekButton(
            services: services,
            forward: true,
            size: 28,
            style: side,
          ),
          const SizedBox(width: 12),
          IconButton(
            tooltip: context.l10n.next,
            style: side,
            onPressed: player.hasNext ? player.skipToNext : null,
            icon: const Icon(Icons.skip_next_rounded, size: 30),
          ),
        ],
      ),
    );
  }
}

/// Back or forward ten seconds, and ten more for each quick tap after.
/// The number in the arrow counts the run up as it goes, the way the
/// double tap's band does.
class _SeekButton extends StatefulWidget {
  const _SeekButton({
    required this.services,
    required this.forward,
    required this.size,
    this.style,
  });

  final AppServices services;
  final bool forward;
  final double size;
  final ButtonStyle? style;

  @override
  State<_SeekButton> createState() => _SeekButtonState();
}

class _SeekButtonState extends State<_SeekButton> {
  final _burst = SeekBurst();

  @override
  void dispose() {
    _burst.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final step = _burst.step.inSeconds;
    return ListenableBuilder(
      listenable: _burst,
      builder: (context, _) => IconButton(
        tooltip: widget.forward
            ? context.l10n.forwardSeconds(step)
            : context.l10n.backSeconds(step),
        style: widget.style,
        onPressed: () => unawaited(
          widget.services.player.skip(_burst.tap(forward: widget.forward)),
        ),
        icon: _SeekGlyph(
          forward: widget.forward,
          seconds: _burst.active ? _burst.total.inSeconds : step,
          size: widget.size,
        ),
      ),
    );
  }
}

/// A round arrow with a number of seconds inside it, like Material's
/// `replay_10`, except that the number can change.
class _SeekGlyph extends StatelessWidget {
  const _SeekGlyph({
    required this.forward,
    required this.seconds,
    required this.size,
  });

  final bool forward;
  final int seconds;
  final double size;

  @override
  Widget build(BuildContext context) {
    final color = IconTheme.of(context).color;
    return SizedBox.square(
      dimension: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Transform.flip(
            flipX: forward,
            child: Icon(Icons.replay_rounded, size: size),
          ),
          Padding(
            // The ring of the arrow sits a little below the middle of
            // its box.
            padding: EdgeInsets.only(top: size * 0.1),
            child: Text(
              '$seconds',
              style: TextStyle(
                color: color,
                fontSize: size * (seconds < 100 ? 0.3 : 0.24),
                fontWeight: FontWeight.w700,
                height: 1,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The time, fullscreen, and the scrubber under them, along the bottom of
/// the picture.
class _BottomBar extends StatefulWidget {
  const _BottomBar({
    super.key,
    required this.services,
    required this.fullscreen,
    required this.onToggleFullscreen,
  });

  final AppServices services;
  final bool fullscreen;
  final VoidCallback onToggleFullscreen;

  @override
  State<_BottomBar> createState() => _BottomBarState();
}

class _BottomBarState extends State<_BottomBar> {
  /// The height the scrubber takes up, far more than it draws, so it can
  /// be caught with a thumb rather than a fingernail.
  static const _barHeight = 24.0;

  /// Where the finger is along the bar, 0 to 1, while it is down.
  ///
  /// Non-null means the user owns the thumb and the position stream must
  /// not move it; see [_ScrubberState._dragMs].
  double? _drag;

  void _dragTo(double fraction) => setState(() => _drag = fraction);

  void _release() {
    final drag = _drag;
    if (drag == null) return;
    final player = widget.services.player;
    // One seek, on release. Seeking every tick of the drag made the
    // player chase the finger and never catch up.
    unawaited(player.seek(player.duration * drag));
    // The player takes the target as its position straight away, so the
    // thumb can be handed back now without snapping to where it was.
    setState(() => _drag = null);
  }

  @override
  Widget build(BuildContext context) {
    final player = widget.services.player;
    final total = player.duration;
    final enabled = total > Duration.zero;
    final fraction = _drag ?? player.progress ?? 0;
    // Follows the thumb, so a drag reads out where it is heading rather
    // than where playback still is.
    final shown = _drag == null ? player.position : total * fraction;
    final fullscreen = widget.fullscreen;
    // YouTube runs the bar edge to edge under a picture in the page, and
    // in from the edges in fullscreen, where it no longer meets anything.
    final inset = fullscreen ? 16.0 : 0.0;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: EdgeInsets.only(left: fullscreen ? 16 : 12, right: 4),
          child: Row(
            children: [
              Text.rich(
                TextSpan(
                  text: formatRemaining(shown),
                  children: [
                    TextSpan(
                      text: '  /  ${formatRemaining(total)}',
                      style: const TextStyle(color: Colors.white70),
                    ),
                  ],
                ),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              const Spacer(),
              IconButton(
                tooltip: fullscreen
                    ? context.l10n.leaveFullscreen
                    : context.l10n.fullscreen,
                color: Colors.white,
                onPressed: widget.onToggleFullscreen,
                icon: Icon(
                  fullscreen ? LucideIcons.minimize : LucideIcons.maximize,
                  size: 18,
                ),
              ),
            ],
          ),
        ),
        LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth - 2 * inset;
            double at(Offset local) =>
                width <= 0 ? 0 : ((local.dx - inset) / width).clamp(0.0, 1.0);
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragStart:
                  enabled ? (d) => _dragTo(at(d.localPosition)) : null,
              onHorizontalDragUpdate:
                  enabled ? (d) => _dragTo(at(d.localPosition)) : null,
              onHorizontalDragEnd: enabled ? (_) => _release() : null,
              onHorizontalDragCancel:
                  enabled ? () => setState(() => _drag = null) : null,
              onTapUp: enabled
                  ? (d) {
                      _dragTo(at(d.localPosition));
                      _release();
                    }
                  : null,
              child: SizedBox(
                height: _barHeight,
                width: double.infinity,
                child: CustomPaint(
                  painter: _BarPainter(
                    fraction: fraction,
                    inset: inset,
                    // Low in its strip under a picture in the page, so
                    // the bar sits near the edge the way YouTube's does,
                    // with the thumb still clear of it.
                    trackY: fullscreen ? _barHeight / 2 : _barHeight - 8,
                    thickness: _drag == null ? 3 : 4,
                    thumb: _drag == null ? 6 : 8,
                  ),
                ),
              ),
            );
          },
        ),
        if (fullscreen) const SizedBox(height: 12),
      ],
    );
  }
}

/// A progress bar: the played part in red, the rest faint, and a thumb
/// at the join when [thumb] is above zero.
class _BarPainter extends CustomPainter {
  const _BarPainter({
    required this.fraction,
    required this.inset,
    required this.trackY,
    required this.thickness,
    required this.thumb,
  });

  final double fraction;
  final double inset;

  /// The middle of the track, from the top of the painted area.
  final double trackY;
  final double thickness;

  /// The thumb's radius.
  final double thumb;

  @override
  void paint(Canvas canvas, Size size) {
    final left = inset;
    final right = size.width - inset;
    final x = left + (right - left) * fraction.clamp(0.0, 1.0);
    final top = trackY - thickness / 2;
    final bottom = trackY + thickness / 2;
    final played = Paint()..color = _played;
    canvas.drawRect(
      Rect.fromLTRB(left, top, right, bottom),
      Paint()..color = const Color(0x4DFFFFFF),
    );
    canvas.drawRect(Rect.fromLTRB(left, top, x, bottom), played);
    if (thumb > 0) canvas.drawCircle(Offset(x, trackY), thumb, played);
  }

  @override
  bool shouldRepaint(_BarPainter oldDelegate) =>
      oldDelegate.fraction != fraction ||
      oldDelegate.inset != inset ||
      oldDelegate.trackY != trackY ||
      oldDelegate.thickness != thickness ||
      oldDelegate.thumb != thumb;
}
