import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/services/ytdlp/ytdlp_release.dart';

void main() {
  group('isOutdated', () {
    test('detects the months-stale case that causes HTTP 403', () {
      // The exact pair that failed: March's build 403s partway through a
      // download that August's completes.
      expect(
        YtdlpRelease.isOutdated(installed: '2026.03.17', latest: '2026.08.19'),
        isTrue,
      );
    });

    test('is false when current or ahead', () {
      expect(
        YtdlpRelease.isOutdated(installed: '2026.08.19', latest: '2026.08.19'),
        isFalse,
      );
      expect(
        YtdlpRelease.isOutdated(installed: '2026.09.01', latest: '2026.08.19'),
        isFalse,
      );
    });

    test('orders by component, not lexically', () {
      // '2026.9.1' sorts after '2026.10.1' as text, but is earlier.
      expect(
        YtdlpRelease.isOutdated(installed: '2026.9.1', latest: '2026.10.1'),
        isTrue,
      );
    });

    test('handles the same-day re-release suffix', () {
      expect(
        YtdlpRelease.isOutdated(installed: '2026.08.19', latest: '2026.08.19.1'),
        isTrue,
      );
      expect(
        YtdlpRelease.isOutdated(installed: '2026.08.19.1', latest: '2026.08.19'),
        isFalse,
      );
    });

    test('tolerates a leading v', () {
      expect(
        YtdlpRelease.isOutdated(installed: '2026.03.17', latest: 'v2026.08.19'),
        isTrue,
      );
    });

    test('never claims outdated on unknown or unparseable versions', () {
      // Nagging about a version this code cannot read would be worse
      // than staying quiet.
      expect(YtdlpRelease.isOutdated(installed: null, latest: '2026.08.19'), isFalse);
      expect(YtdlpRelease.isOutdated(installed: '2026.03.17', latest: null), isFalse);
      expect(
        YtdlpRelease.isOutdated(installed: 'nightly-abc', latest: '2026.08.19'),
        isFalse,
      );
    });
  });
}
