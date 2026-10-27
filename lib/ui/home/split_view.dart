import 'package:flutter/material.dart';

/// Two panes with a divider between them the user can drag.
///
/// Works the same stacked or side by side — [axis] picks which. The
/// position is held as a ratio rather than a pixel count so a rotation
/// or a resized window keeps the split the user chose instead of
/// squashing a pane, and it is clamped on every layout so neither pane
/// can be driven below its minimum.
///
/// The shape here follows `score-cut`'s `RowSplit`, including the one
/// thing that is easy to get wrong: on a touch screen the visible
/// divider is far below finger precision, so a near-miss drag lands in
/// a pane and the split appears stuck. A finger-sized invisible strip
/// sits over the divider to catch those.
class SplitView extends StatefulWidget {
  const SplitView({
    super.key,
    required this.axis,
    required this.ratio,
    required this.onRatioChanged,
    required this.first,
    required this.second,
    this.onDragEnd,
    this.onReset,
  });

  /// [Axis.vertical] stacks [first] above [second]; [Axis.horizontal]
  /// puts them side by side.
  final Axis axis;

  /// Share of the space [first] gets, clamped to
  /// [minFirst]..1-[minSecond].
  final double ratio;

  final ValueChanged<double> onRatioChanged;

  /// Called once the drag finishes, for persisting the settled value
  /// rather than every frame of the drag.
  final VoidCallback? onDragEnd;

  /// Double-tapping the divider, conventionally a reset.
  final VoidCallback? onReset;

  final Widget first;
  final Widget second;

  @override
  State<SplitView> createState() => _SplitViewState();

  /// The queue may not be driven below a third of the space: less than
  /// that is one clipped row, which is no use to anybody.
  static const minSecond = 1 / 3;

  /// The player may go well below that. It no longer needs a row of its
  /// own for the controls — they float over the picture — so its floor
  /// is set by what a wide video actually needs: a 21:9 film at the full
  /// width of a phone held upright is about a fifth of the screen, and
  /// pinning it any higher would put black bars around the very videos
  /// this is meant to fit.
  static const minFirst = 0.2;

  /// Which way to divide [space]: side by side once it is both wider
  /// than it is tall and has room for two columns, stacked otherwise.
  ///
  /// Width alone is not enough. A tablet held upright is wider than a
  /// phone turned landscape — an iPad Air is 820 across — yet its room
  /// is all in the height, and a queue beside the video there leaves a
  /// narrow picture over a long empty strip.
  static Axis axisFor(Size space) =>
      space.width >= sideBySideWidth && space.width > space.height
          ? Axis.horizontal
          : Axis.vertical;

  /// The narrowest [space] that is split side by side. A phone in
  /// landscape clears it; a small desktop window does not.
  static const sideBySideWidth = 720.0;

  /// The share [first] needs to show a picture of [aspect] at its
  /// natural size — as wide as the pane when stacked, as tall as the
  /// pane when side by side — within [space].
  ///
  /// Returns the raw figure; the clamp above still applies, so a portrait
  /// video that would swallow the queue is held back. Null when there is
  /// nothing to measure, which is the caller's cue to fall back to a
  /// fixed default.
  static double? fitRatio({
    required Axis axis,
    required Size space,
    required double? aspect,
  }) {
    if (aspect == null || aspect <= 0) return null;
    if (!space.width.isFinite || !space.height.isFinite) return null;

    if (axis == Axis.vertical) {
      final total = space.height - _between;
      if (total <= 0) return null;
      return (space.width / aspect) / total;
    }
    final total = space.width - _between;
    if (total <= 0) return null;
    return (space.height * aspect) / total;
  }

  /// The divider itself: what is drawn, and what a mouse can grab.
  static const _dividerExtent = 20.0;

  /// Finger-sized grab strip over the divider — Apple's 44pt minimum.
  static const _grabExtent = 44.0;

  /// Clear space between [first] and the divider: as far as the grab
  /// strip reaches past the divider on that side.
  ///
  /// The strip claims every touch it covers, and the edge of the player
  /// it covered is where the scrubber runs, so a drag along the bottom
  /// of the video moved the divider instead of the playback position.
  /// Kept clear, it is also the bit of air under the picture that stops
  /// the handle crowding it.
  static const _gap = (_grabExtent - _dividerExtent) / 2;

  /// Everything between the two panes.
  static const _between = _gap + _dividerExtent;

  /// How long the panes take to settle when the split changes from
  /// outside — a new video reporting a shape of its own, or a rotation.
  ///
  /// Only ever applied to changes the user did not make with their
  /// finger: a drag is followed exactly, since a divider that lags
  /// behind the thumb pushing it feels broken rather than smooth.
  static const _settle = Duration(milliseconds: 200);
}

class _SplitViewState extends State<SplitView> {
  /// How far a drag must travel before it counts as one.
  ///
  /// Taps and stray movement land inside this and change nothing, so the
  /// split is not quietly pinned by a thumb on its way past.
  static const _slop = 8.0;

  /// Movement so far in a gesture that has not yet cleared [_slop].
  double _slack = 0;

  /// True once this gesture has cleared the slop and is really a drag.
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    // The first build takes the ratio as given — a tween with only an
    // end animates from nothing — so the panes appear at the right size
    // rather than growing into it. Later changes glide.
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: widget.ratio),
      duration: _dragging ? Duration.zero : SplitView._settle,
      curve: Curves.easeOut,
      builder: (context, ratio, _) => _build(context, ratio),
    );
  }

  Widget _build(BuildContext context, double ratio) {
    final vertical = widget.axis == Axis.vertical;

    return LayoutBuilder(
      builder: (context, constraints) {
        final total = vertical ? constraints.maxHeight : constraints.maxWidth;

        // Unbounded or absurdly small: stack them and let the second
        // pane take what is left, as if there were no split at all.
        if (!total.isFinite || total < SplitView._dividerExtent * 4) {
          return _lay([widget.first, Expanded(child: widget.second)]);
        }

        final clamped = ratio.clamp(SplitView.minFirst, 1 - SplitView.minSecond);
        final firstExtent = (total - SplitView._between) * clamped;

        // Slop first: the grab strip is a finger wide and lies over the
        // top of the queue, so a scroll that starts near the divider used
        // to nudge the split. Any nudge at all was permanent — a stored
        // split is the user's word, and it overrides the size the video
        // asks for — so a thumb passing through would quietly retire the
        // fit for good. Below the threshold nothing is written at all.
        void dragBy(double delta) {
          if (!_dragging) {
            _slack += delta;
            if (_slack.abs() < _slop) return;
            _dragging = true;
            // Whatever is left over after the slop still counts, so the
            // divider does not lurch when it finally takes hold.
            delta = _slack.sign * (_slack.abs() - _slop);
          }
          final next = (clamped + delta / (total - SplitView._between))
              .clamp(SplitView.minFirst, 1 - SplitView.minSecond);
          widget.onRatioChanged(next);
        }

        void dragStart() {
          _slack = 0;
          _dragging = false;
        }

        // Nothing moved, so there is nothing to remember.
        void dragEnd() {
          if (!_dragging) return;
          _dragging = false;
          widget.onDragEnd?.call();
        }

        final panes = _lay([
          SizedBox(
            height: vertical ? firstExtent : null,
            width: vertical ? null : firstExtent,
            child: widget.first,
          ),
          SizedBox(
            height: vertical ? SplitView._gap : null,
            width: vertical ? null : SplitView._gap,
          ),
          _Divider(
            axis: widget.axis,
            extent: SplitView._dividerExtent,
            onDragStart: dragStart,
            onDragBy: dragBy,
            onDragEnd: dragEnd,
            onReset: widget.onReset,
          ),
          Expanded(child: widget.second),
        ]);

        final touch = switch (Theme.of(context).platform) {
          TargetPlatform.iOS || TargetPlatform.android => true,
          _ => false,
        };
        if (!touch) return panes;

        // Centre the grab strip on the divider. With the gap before it,
        // that starts it exactly where the first pane ends.
        final start = firstExtent +
            SplitView._gap +
            SplitView._dividerExtent / 2 -
            SplitView._grabExtent / 2;
        return Stack(
          children: [
            panes,
            Positioned(
              top: vertical ? start : 0,
              bottom: vertical ? null : 0,
              left: vertical ? 0 : start,
              right: vertical ? 0 : null,
              height: vertical ? SplitView._grabExtent : null,
              width: vertical ? null : SplitView._grabExtent,
              child: GestureDetector(
                // Opaque, not translucent. The pane below is a scrolling
                // list, and a translucent strip lets that list into the
                // gesture arena for the same vertical drag — which it
                // wins, leaving the handle looking stuck. Claiming the
                // pointer outright costs a ~12px band either side of the
                // divider, which is the handle anyway.
                behavior: HitTestBehavior.opaque,
                onVerticalDragStart: vertical ? (_) => dragStart() : null,
                onVerticalDragUpdate:
                    vertical ? (d) => dragBy(d.delta.dy) : null,
                onVerticalDragEnd: vertical ? (_) => dragEnd() : null,
                onHorizontalDragStart: vertical ? null : (_) => dragStart(),
                onHorizontalDragUpdate:
                    vertical ? null : (d) => dragBy(d.delta.dx),
                onHorizontalDragEnd: vertical ? null : (_) => dragEnd(),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _lay(List<Widget> children) => widget.axis == Axis.vertical
      ? Column(
          crossAxisAlignment: CrossAxisAlignment.stretch, children: children)
      : Row(
          crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
}

class _Divider extends StatelessWidget {
  const _Divider({
    required this.axis,
    required this.extent,
    required this.onDragStart,
    required this.onDragBy,
    this.onDragEnd,
    this.onReset,
  });

  final Axis axis;
  final double extent;
  final VoidCallback onDragStart;
  final ValueChanged<double> onDragBy;
  final VoidCallback? onDragEnd;
  final VoidCallback? onReset;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final vertical = axis == Axis.vertical;

    return MouseRegion(
      cursor: vertical
          ? SystemMouseCursors.resizeRow
          : SystemMouseCursors.resizeColumn,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragStart: vertical ? (_) => onDragStart() : null,
        onVerticalDragUpdate: vertical ? (d) => onDragBy(d.delta.dy) : null,
        onVerticalDragEnd: vertical ? (_) => onDragEnd?.call() : null,
        onHorizontalDragStart: vertical ? null : (_) => onDragStart(),
        onHorizontalDragUpdate: vertical ? null : (d) => onDragBy(d.delta.dx),
        onHorizontalDragEnd: vertical ? null : (_) => onDragEnd?.call(),
        onDoubleTap: onReset,
        child: Container(
          height: vertical ? extent : null,
          width: vertical ? null : extent,
          alignment: Alignment.center,
          color: scheme.surfaceContainerLow,
          child: Container(
            width: vertical ? 36 : 4,
            height: vertical ? 4 : 36,
            decoration: BoxDecoration(
              color: scheme.onSurfaceVariant,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
      ),
    );
  }
}
