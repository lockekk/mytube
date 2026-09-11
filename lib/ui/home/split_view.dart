import 'package:flutter/material.dart';

/// Two panes with a divider between them the user can drag.
///
/// Works the same stacked or side by side — [axis] picks which. The
/// position is held as a ratio rather than a pixel count so a rotation
/// or a resized window keeps the split the user chose instead of
/// squashing a pane, and it is clamped on every layout so neither pane
/// can be driven below [minRatio].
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

  /// Share of the space [first] gets, clamped to [minRatio]..1-[minRatio].
  final double ratio;

  final ValueChanged<double> onRatioChanged;

  /// Called once the drag finishes, for persisting the settled value
  /// rather than every frame of the drag.
  final VoidCallback? onDragEnd;

  /// Double-tapping the divider, conventionally a reset.
  final VoidCallback? onReset;

  final Widget first;
  final Widget second;

  /// Neither pane may take less than a third of the screen. Below that
  /// the player has no room for its controls and the queue shows one
  /// clipped row, so there is nothing to be gained by allowing it.
  static const minRatio = 1 / 3;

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

        final clamped = ratio.clamp(minRatio, 1 - minRatio);
        final firstExtent = (total - _dividerExtent) * clamped;

        void dragBy(double delta) {
          final next = (clamped + delta / (total - _dividerExtent))
              .clamp(minRatio, 1 - minRatio);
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
