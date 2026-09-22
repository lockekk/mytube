/// How hard, and how fast, to try again after something fails.
///
/// A download or a stream probe fails for transient reasons far more
/// often than permanent ones -- a dropped radio, a 403 that a second
/// request does not get, a site hiccup -- and the user's answer to all
/// of those is the same: tap retry. This does that for them, at roughly
/// the pace a person would, and then gets out of the way.
///
/// Pure and tiny on purpose: the timing is the whole policy, and it is
/// worth being able to test it without a backend or a clock.
class RetryPolicy {
  RetryPolicy._();

  /// Automatic attempts after the first failure. Three because that
  /// covers the transient case comfortably while still reaching a
  /// human in well under a minute when the failure is real.
  static const maxRetries = 3;

  /// Waits before each automatic retry. Short enough to feel like the
  /// app is trying rather than sulking, doubling so a site that is
  /// genuinely rate-limiting gets a little room.
  static const _delays = <Duration>[
    Duration(seconds: 3),
    Duration(seconds: 6),
    Duration(seconds: 12),
  ];

  /// How long to wait before the next automatic attempt, given how many
  /// have already been spent, or null once they are exhausted and the
  /// failure belongs to the user.
  static Duration? delayAfter(int retriesSoFar) {
    if (retriesSoFar < 0 || retriesSoFar >= _delays.length) return null;
    return _delays[retriesSoFar];
  }

  /// True while [retriesSoFar] still has an attempt left in it.
  static bool hasAttemptLeft(int retriesSoFar) =>
      delayAfter(retriesSoFar) != null;

  /// Total time the automatic attempts span, for anyone wondering how
  /// long a row sits retrying before it asks for help. 21 seconds.
  static Duration get totalWindow =>
      _delays.fold(Duration.zero, (sum, d) => sum + d);
}
