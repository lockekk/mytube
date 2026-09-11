import 'package:flutter/foundation.dart';

import '../core/debug_logger.dart';
import 'ytdlp_backend.dart';
import 'ytdlp_release.dart';

/// What the app knows about the yt-dlp it is using.
@immutable
class YtdlpStatus {
  /// Version in use, or null when yt-dlp is unusable.
  final String? installed;

  /// Newest published release, or null when never determined.
  final String? latest;

  /// Why yt-dlp is unusable, when it is.
  final String? problem;

  /// True while a check or an update is running.
  final bool busy;

  const YtdlpStatus({
    this.installed,
    this.latest,
    this.problem,
    this.busy = false,
  });

  bool get available => problem == null;

  bool get outdated =>
      YtdlpRelease.isOutdated(installed: installed, latest: latest);

  /// True when yt-dlp runs but the app has never installed a copy of
  /// its own, so there is no version to compare.
  ///
  /// Android is where this happens: youtubedl-android reports a version
  /// only after it has installed an update itself, so the copy bundled
  /// in the APK reads back as null.
  bool get versionUnknown => available && installed == null;

  /// True when installing the newest release is worth doing.
  ///
  /// An unknown version counts, which is the whole point: [outdated] is
  /// a version comparison and cannot call null old, so treating unknown
  /// as current is self-perpetuating — no update ever runs, so no
  /// version is ever recorded, so it stays unknown, and the app quietly
  /// stops keeping up with YouTube. Downloads then start failing with
  /// 403s that an update would have prevented.
  bool get needsUpdate => outdated || (versionUnknown && latest != null);

  YtdlpStatus copyWith({
    String? installed,
    String? latest,
    String? problem,
    bool clearProblem = false,
    bool? busy,
  }) =>
      YtdlpStatus(
        installed: installed ?? this.installed,
        latest: latest ?? this.latest,
        problem: clearProblem ? null : (problem ?? this.problem),
        busy: busy ?? this.busy,
      );
}

/// Keeps [YtdlpStatus] current and performs updates.
///
/// A stale yt-dlp is the most common reason a download fails — YouTube
/// changes often, and a months-old extractor 403s partway through — so
/// the check runs at startup rather than waiting for a failure.
class YtdlpStatusService extends ValueNotifier<YtdlpStatus> {
  static const _tag = 'YtdlpStatus';

  YtdlpStatusService(this._backend) : super(const YtdlpStatus());

  final YtdlpBackend _backend;

  /// Re-reads the installed version and looks up the newest release.
  /// [force] bypasses the once-a-day throttle on the release lookup.
  Future<void> refresh({bool force = false}) async {
    value = value.copyWith(busy: true);
    try {
      final problem = await _backend.unavailableReason();
      final installed =
          problem == null ? await _backend.installedVersion() : null;
      final latest = await YtdlpRelease.latest(force: force);
      value = YtdlpStatus(
        installed: installed,
        latest: latest,
        problem: problem,
        busy: false,
      );
      DebugLogger.log(
        _tag,
        'installed=$installed latest=$latest outdated=${value.outdated}',
      );
    } catch (e, s) {
      DebugLogger.error(_tag, e, s);
      value = value.copyWith(busy: false);
    }
  }

  /// Installs the newest yt-dlp. Returns a status line for the UI.
  Future<String> update() async {
    value = value.copyWith(busy: true);
    try {
      final message = await _backend.update();
      await refresh(force: true);
      return message;
    } catch (e) {
      value = value.copyWith(busy: false);
      rethrow;
    }
  }

  /// Startup path: always checks, and updates on its own when the user
  /// has left auto-update on.
  ///
  /// Failures are swallowed — a missed update must not stop the app
  /// starting, and the queue still runs with whatever yt-dlp is present.
  Future<void> refreshAndMaybeUpdate({required bool autoUpdate}) async {
    await refresh();
    if (!autoUpdate || !value.available || !value.needsUpdate) return;
    DebugLogger.log(_tag, 'auto-updating ${value.installed} -> ${value.latest}');
    try {
      await update();
    } catch (e) {
      DebugLogger.log(_tag, 'auto-update failed: $e');
    }
  }
}
