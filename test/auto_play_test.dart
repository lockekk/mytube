import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/services/core/app_services.dart';

void main() {
  group('wantsAutoPlay', () {
    test('a shared link starts when nothing is playing', () {
      expect(
        AppServices.wantsAutoPlay(enabled: true, playing: false),
        isTrue,
      );
    });

    test('it never interrupts something already playing', () {
      expect(
        AppServices.wantsAutoPlay(enabled: true, playing: true),
        isFalse,
      );
    });

    test('a restored-but-paused item does not count as busy', () {
      // The regression this exists for. Restoring the last session
      // loads an item and leaves it paused, so the player holds a
      // `current` from the first frame of every launch after the very
      // first. Gating on "something is loaded" therefore disabled
      // auto-play permanently, and silently — no error, no log, the
      // item simply downloaded like any other.
      expect(
        AppServices.wantsAutoPlay(enabled: true, playing: false),
        isTrue,
        reason: 'loaded and paused is not listening',
      );
    });

    test('the setting still wins', () {
      expect(
        AppServices.wantsAutoPlay(enabled: false, playing: false),
        isFalse,
      );
    });
  });
}
