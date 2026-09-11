import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/services/ytdlp/ytdlp_status.dart';

void main() {
  group('needsUpdate', () {
    test('an unknown version with a known release is worth installing', () {
      // Android reports no version for the yt-dlp bundled in the APK.
      // Reading that as "current" is what stopped the app ever updating.
      const status = YtdlpStatus(installed: null, latest: '2026.08.19');
      expect(status.versionUnknown, isTrue);
      expect(status.outdated, isFalse);
      expect(status.needsUpdate, isTrue);
    });

    test('an older version is still worth updating', () {
      const status = YtdlpStatus(installed: '2026.03.17', latest: '2026.08.19');
      expect(status.needsUpdate, isTrue);
    });

    test('the newest version needs nothing', () {
      const status = YtdlpStatus(installed: '2026.08.19', latest: '2026.08.19');
      expect(status.versionUnknown, isFalse);
      expect(status.needsUpdate, isFalse);
    });

    test('nothing to install when the release lookup failed', () {
      // Offline. Without a known release there is nothing to fetch, so
      // an unknown version must not spin on a download that cannot work.
      const status = YtdlpStatus(installed: null, latest: null);
      expect(status.versionUnknown, isTrue);
      expect(status.needsUpdate, isFalse);
    });

    test('an unusable yt-dlp is a problem to report, not a version', () {
      const status = YtdlpStatus(problem: 'not installed', latest: '2026.08.19');
      expect(status.available, isFalse);
      expect(status.versionUnknown, isFalse);
      expect(status.needsUpdate, isFalse);
    });
  });
}
