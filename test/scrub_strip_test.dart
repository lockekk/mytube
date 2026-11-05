import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/ui/player/scrub_strip.dart';

/// The strip as the player stacks it: over the picture, and under
/// controls that take no touches until they are up. Showing them on the
/// first move is what the player does, and it must not end the drag.
class _Harness extends StatefulWidget {
  const _Harness({required this.log});

  final List<String> log;

  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  bool _controlsUp = false;

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (_) => widget.log.add('picture tap'),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 24,
            child: ScrubStrip(
              onDrag: (fraction) {
                widget.log.add('drag ${fraction.toStringAsFixed(2)}');
                setState(() => _controlsUp = true);
              },
              onRelease: () => widget.log.add('release'),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 24,
            child: IgnorePointer(
              ignoring: !_controlsUp,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: (_) => widget.log.add('scrubber tap'),
                onHorizontalDragStart: (_) => widget.log.add('scrubber drag'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

void main() {
  // The test surface is 800 wide and 600 tall.
  const onStrip = Offset(200, 590);

  testWidgets('a drag on the line scrubs, with the controls away', (
    tester,
  ) async {
    final log = <String>[];
    await tester.pumpWidget(_Harness(log: log));

    final gesture = await tester.startGesture(onStrip);
    await gesture.moveBy(const Offset(100, 0));
    await tester.pump();
    await gesture.moveBy(const Offset(100, 0));
    await tester.pump();
    await gesture.up();
    await tester.pump();

    expect(log.first, startsWith('drag'));
    expect(log, contains('drag 0.50'));
    expect(log.last, 'release');
  });

  testWidgets('the drag survives the controls coming up under it', (
    tester,
  ) async {
    final log = <String>[];
    await tester.pumpWidget(_Harness(log: log));

    final gesture = await tester.startGesture(onStrip);
    await gesture.moveBy(const Offset(100, 0));
    await tester.pump();
    await gesture.moveBy(const Offset(200, 0));
    await tester.pump();
    await gesture.up();
    await tester.pump();

    expect(log, contains('drag 0.63'));
    expect(log.last, 'release');
    expect(log, isNot(contains('scrubber drag')));
  });

  testWidgets('a tap on the line still reaches the picture', (tester) async {
    final log = <String>[];
    await tester.pumpWidget(_Harness(log: log));

    await tester.tapAt(onStrip);
    await tester.pump();

    expect(log, ['picture tap']);
  });

  testWidgets('a drag above the line is not a scrub', (tester) async {
    final log = <String>[];
    await tester.pumpWidget(_Harness(log: log));

    await tester.dragFrom(const Offset(200, 300), const Offset(200, 0));
    await tester.pump();

    expect(log, isEmpty);
  });

  testWidgets('once the controls are up, the scrubber has the line', (
    tester,
  ) async {
    final log = <String>[];
    await tester.pumpWidget(_Harness(log: log));

    await tester.dragFrom(onStrip, const Offset(100, 0));
    await tester.pump();
    log.clear();

    await tester.dragFrom(onStrip, const Offset(100, 0));
    await tester.pump();

    expect(log, ['scrubber drag']);
  });
}
