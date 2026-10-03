import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/ui/home/split_view.dart';

void main() {
  group('fitRatio stacked', () {
    test('gives the video exactly the height it needs at full width', () {
      // 16:9 across a 400-wide phone is 225 tall, in 780 of usable
      // space once the divider's 20 is out of it.
      final ratio = SplitView.fitRatio(
        axis: Axis.vertical,
        space: const Size(400, 800),
        aspect: 16 / 9,
      );
      expect(ratio, closeTo(225 / 780, 1e-9));
    });

    test('a taller video asks for more of the screen', () {
      final wide = SplitView.fitRatio(
        axis: Axis.vertical,
        space: const Size(400, 800),
        aspect: 16 / 9,
      )!;
      final square = SplitView.fitRatio(
        axis: Axis.vertical,
        space: const Size(400, 800),
        aspect: 1,
      )!;
      expect(square, greaterThan(wide));
      // A portrait video asks for more than the clamp will give it,
      // which is the point of the clamp rather than a failure here.
      expect(square, closeTo(400 / 780, 1e-9));
    });
  });

  group('fitRatio side by side', () {
    test('gives the video the width it needs at full height', () {
      // 16:9 at 600 tall is 1066.67 wide, in 1180 of usable width.
      final ratio = SplitView.fitRatio(
        axis: Axis.horizontal,
        space: const Size(1200, 600),
        aspect: 16 / 9,
      );
      expect(ratio, closeTo((600 * 16 / 9) / 1180, 1e-9));
    });
  });

  group('fitRatio has nothing to say', () {
    test('without an aspect', () {
      expect(
        SplitView.fitRatio(
          axis: Axis.vertical,
          space: const Size(400, 800),
          aspect: null,
        ),
        isNull,
      );
    });

    test('with an unbounded pane', () {
      expect(
        SplitView.fitRatio(
          axis: Axis.vertical,
          space: const Size(400, double.infinity),
          aspect: 16 / 9,
        ),
        isNull,
      );
    });

    test('with no room left once the divider is taken out', () {
      expect(
        SplitView.fitRatio(
          axis: Axis.vertical,
          space: const Size(400, 12),
          aspect: 16 / 9,
        ),
        isNull,
      );
    });
  });

  group('a split that changes on its own', () {
    // 420 tall less the 20 the divider takes leaves 400 for the panes,
    // so a ratio reads straight off as pixels.
    const paneSpace = 400.0;

    double playerHeight(WidgetTester tester) =>
        tester.getSize(find.byKey(const Key('player'))).height;

    Widget harness(double ratio) => MaterialApp(
          home: Center(
            child: SizedBox(
              height: paneSpace + 20,
              width: 360,
              child: SplitView(
                axis: Axis.vertical,
                ratio: ratio,
                onRatioChanged: (_) {},
                first: const ColoredBox(
                    key: Key('player'), color: Color(0xFF000000)),
                second: const ColoredBox(color: Color(0xFFFFFFFF)),
              ),
            ),
          ),
        );

    testWidgets('appears at its size rather than growing into it',
        (tester) async {
      // Nothing to animate from on the first frame: a player pane that
      // unfolded into place every time one started would be a second
      // piece of movement, not a smoother first one.
      await tester.pumpWidget(harness(0.5));
      expect(playerHeight(tester), closeTo(paneSpace * 0.5, 0.5));
    });

    testWidgets('glides to a new ratio instead of snapping', (tester) async {
      // The jumping the user reported is fixed in the player, which no
      // longer reports "no picture to measure" while it reopens. This
      // covers what legitimately remains — a video with a shape of its
      // own, a rotation — which should glide rather than cut.
      await tester.pumpWidget(harness(0.3));
      final before = playerHeight(tester);

      await tester.pumpWidget(harness(0.6));
      await tester.pump(const Duration(milliseconds: 80));
      final midway = playerHeight(tester);
      expect(midway, greaterThan(before));
      expect(midway, lessThan(paneSpace * 0.6),
          reason: 'part way through it should still be on its way');

      await tester.pumpAndSettle();
      expect(playerHeight(tester), closeTo(paneSpace * 0.6, 0.5));
    });
  });

  group('axisFor', () {
    test('a phone turned landscape goes side by side', () {
      expect(SplitView.axisFor(const Size(844, 390)), Axis.horizontal);
    });

    test('a phone held upright stacks', () {
      expect(SplitView.axisFor(const Size(390, 844)), Axis.vertical);
    });

    test('an upright tablet stacks, though it is wide enough', () {
      // iPad Air 11" in portrait, as the user saw it split in two.
      expect(SplitView.axisFor(const Size(820, 1180)), Axis.vertical);
    });

    test('the same tablet turned landscape goes side by side', () {
      expect(SplitView.axisFor(const Size(1180, 820)), Axis.horizontal);
    });

    test('a landscape window too narrow for two columns stacks', () {
      expect(SplitView.axisFor(const Size(640, 480)), Axis.vertical);
    });
  });
}
