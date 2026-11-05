import 'package:flutter/material.dart';

/// Where the progress line can be dragged while the controls are away.
///
/// Paints nothing and takes no taps. Neither is an accident: a tap on the
/// picture has to keep meaning what it means everywhere else on it, so
/// the strip only ever claims a finger that moves sideways, and the
/// picture underneath still sees the rest.
class ScrubStrip extends StatelessWidget {
  const ScrubStrip({super.key, required this.onDrag, required this.onRelease});

  /// The finger's place along the strip, 0 to 1, from the moment it
  /// starts to move.
  final ValueChanged<double> onDrag;

  final VoidCallback onRelease;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        double at(Offset local) =>
            width <= 0 ? 0 : (local.dx / width).clamp(0.0, 1.0);
        return GestureDetector(
          // Translucent with no child, so a hit here does not stop the
          // picture below being hit too. The two then settle it between
          // them: a finger that moves is a drag, one that lifts is a tap.
          behavior: HitTestBehavior.translucent,
          onHorizontalDragStart: (d) => onDrag(at(d.localPosition)),
          onHorizontalDragUpdate: (d) => onDrag(at(d.localPosition)),
          onHorizontalDragEnd: (_) => onRelease(),
        );
      },
    );
  }
}
