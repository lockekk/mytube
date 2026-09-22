import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/services/queue/retry_policy.dart';

void main() {
  group('delayAfter', () {
    test('the first retry is soon enough to feel like the app trying', () {
      // The whole point of the automatic round: it should land inside the
      // few seconds a person would have waited before tapping retry
      // themselves.
      expect(RetryPolicy.delayAfter(0), const Duration(seconds: 3));
    });

    test('each wait is longer than the last', () {
      final waits = [
        for (var i = 0; i < RetryPolicy.maxRetries; i++)
          RetryPolicy.delayAfter(i)!,
      ];
      for (var i = 1; i < waits.length; i++) {
        expect(waits[i], greaterThan(waits[i - 1]),
            reason: 'a site that is rate-limiting needs more room, not less');
      }
    });

    test('the attempts run out, and say so with null', () {
      expect(RetryPolicy.delayAfter(RetryPolicy.maxRetries), isNull);
      expect(RetryPolicy.hasAttemptLeft(RetryPolicy.maxRetries), isFalse);
    });

    test('a nonsense count is out of attempts rather than an error', () {
      // Nothing should be able to make the retry loop throw; running out
      // is always a safe answer.
      expect(RetryPolicy.delayAfter(-1), isNull);
      expect(RetryPolicy.delayAfter(99), isNull);
    });

    test('the whole round reaches a human in well under a minute', () {
      // If this grows past about half a minute the automatic retries stop
      // being help and start being a row that looks stuck.
      expect(RetryPolicy.totalWindow, lessThan(const Duration(seconds: 45)));
    });
  });
}
