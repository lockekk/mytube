import 'package:flutter/widgets.dart';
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
}
