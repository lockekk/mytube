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
class SplitView extends StatelessWidget {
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
      final total = space.height - _dividerExtent;
      if (total <= 0) return null;
      return (space.width / aspect) / total;
    }
    final total = space.width - _dividerExtent;
    if (total <= 0) return null;
    return (space.height * aspect) / total;
  }

  /// The divider itself: what is drawn, and what a mouse can grab.
  static const _dividerExtent = 20.0;

  /// Finger-sized grab strip over the divider — Apple's 44pt minimum.
  static const _grabExtent = 44.0;

  @override
  Widget build(BuildContext context) {
    final vertical = axis == Axis.vertical;

    return LayoutBuilder(
      builder: (context, constraints) {
        final total = vertical ? constraints.maxHeight : constraints.maxWidth;

        // Unbounded or absurdly small: stack them and let the second
        // pane take what is left, as if there were no split at all.
        if (!total.isFinite || total < _dividerExtent * 4) {
          return _lay([first, Expanded(child: second)]);
        }

        final clamped = ratio.clamp(minFirst, 1 - minSecond);
        final firstExtent = (total - _dividerExtent) * clamped;

        void dragBy(double delta) {
          final next = (clamped + delta / (total - _dividerExtent))
              .clamp(minFirst, 1 - minSecond);
          onRatioChanged(next);
        }

        final panes = _lay([
          SizedBox(
            height: vertical ? firstExtent : null,
            width: vertical ? null : firstExtent,
            child: first,
          ),
          _Divider(
            axis: axis,
            extent: _dividerExtent,
            onDragBy: dragBy,
            onDragEnd: onDragEnd,
            onReset: onReset,
          ),
          Expanded(child: second),
        ]);

        final touch = switch (Theme.of(context).platform) {
          TargetPlatform.iOS || TargetPlatform.android => true,
          _ => false,
        };
        if (!touch) return panes;

        // Centre the grab strip on the divider.
        final start = firstExtent + _dividerExtent / 2 - _grabExtent / 2;
        return Stack(
          children: [
            panes,
            Positioned(
              top: vertical ? start : 0,
              bottom: vertical ? null : 0,
              left: vertical ? 0 : start,
              right: vertical ? 0 : null,
              height: vertical ? _grabExtent : null,
              width: vertical ? null : _grabExtent,
              child: GestureDetector(
                // Opaque, not translucent. The pane below is a scrolling
                // list, and a translucent strip lets that list into the
                // gesture arena for the same vertical drag — which it
                // wins, leaving the handle looking stuck. Claiming the
                // pointer outright costs a ~12px band either side of the
                // divider, which is the handle anyway.
                behavior: HitTestBehavior.opaque,
                onVerticalDragUpdate:
                    vertical ? (d) => dragBy(d.delta.dy) : null,
                onVerticalDragEnd: vertical ? (_) => onDragEnd?.call() : null,
                onHorizontalDragUpdate:
                    vertical ? null : (d) => dragBy(d.delta.dx),
                onHorizontalDragEnd:
                    vertical ? null : (_) => onDragEnd?.call(),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _lay(List<Widget> children) => axis == Axis.vertical
      ? Column(
          crossAxisAlignment: CrossAxisAlignment.stretch, children: children)
      : Row(
          crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
}

class _Divider extends StatelessWidget {
  const _Divider({
    required this.axis,
    required this.extent,
    required this.onDragBy,
    this.onDragEnd,
    this.onReset,
  });

  final Axis axis;
  final double extent;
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
        onVerticalDragUpdate: vertical ? (d) => onDragBy(d.delta.dy) : null,
        onVerticalDragEnd: vertical ? (_) => onDragEnd?.call() : null,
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
