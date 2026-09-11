import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';

import '../../models/queue_item.dart';
import '../playback/mytube_audio_handler.dart';
import '../playback/player_service.dart';
import '../playback/sleep_timer.dart';
import '../queue/download_manager.dart';
import '../share/share_intake.dart';
import '../ytdlp/ytdlp_android_backend.dart';
import '../ytdlp/ytdlp_backend.dart';
import '../ytdlp/ytdlp_process_backend.dart';
import '../ytdlp/ytdlp_status.dart';
import 'debug_logger.dart';
import 'settings_service.dart';

/// The app's long-lived services, built once at startup and handed down
/// the widget tree by [ServicesScope].
class AppServices {
  AppServices._({
    required this.backend,
    required this.queue,
    required this.player,
    required this.sleepTimer,
    required this.settings,
    required this.ytdlp,
  });

  final YtdlpBackend backend;

  /// Live view of which yt-dlp is in use and whether it is current.
  final YtdlpStatusService ytdlp;
  final DownloadManager queue;
  final PlayerService player;
  final SleepTimer sleepTimer;
  final SettingsService settings;

  MyTubeAudioHandler? _audioHandler;
  ShareIntake? _shareIntake;

  static Future<AppServices> boot() async {
    final settings = SettingsService.instance;
    await settings.load();

    // The two backends are not interchangeable implementations of the
    // same trick: desktop spawns the yt-dlp binary, Android drives a
    // Python runtime bundled in the APK because the platform forbids
    // exec'ing a downloaded binary.
    final YtdlpBackend backend =
        Platform.isAndroid ? YtdlpAndroidBackend() : YtdlpProcessBackend();

    final queue = DownloadManager(backend);
    final player = PlayerService(queue)
      ..keepScreenOnForVideo = settings.keepScreenOnForVideo
      ..autoPlayNext = settings.autoPlayNext;

    final services = AppServices._(
      backend: backend,
      queue: queue,
      player: player,
      // Firing the timer pauses rather than tears down, so the item is
      // still loaded in the morning and resumes where it stopped.
      sleepTimer: SleepTimer(player.stop),
      settings: settings,
      ytdlp: YtdlpStatusService(backend),
    );

    // The sleep timer's boundary modes are resolved by the player as
    // each item ends; the player in turn tells the timer once playback
    // has actually stopped.
    player
      ..stopAtItemEnd = (() => services.sleepTimer.stopAtItemEnd)
      ..onPlaybackEnded = services.sleepTimer.onPlaybackEnded;

    settings.addListener(() {
      player.keepScreenOnForVideo = settings.keepScreenOnForVideo;
      player.autoPlayNext = settings.autoPlayNext;
    });

    await services._startAudioService();

    // Deliberately not awaited. Checking the newest release is a network
    // round trip, and installing one is a download — neither should hold
    // the first frame. The queue runs on whatever yt-dlp is present now,
    // and picks up the newer one on the next item.
    unawaited(services.ytdlp.refreshAndMaybeUpdate(
      autoUpdate: settings.autoUpdateYtdlp,
    ));

    await queue.load();
    await services._startShareIntake();
    return services;
  }

  /// Android only: registers the media session that keeps playback alive
  /// with the screen off. Desktop has no equivalent and needs none — the
  /// process is not frozen when its window loses focus.
  Future<void> _startAudioService() async {
    if (!Platform.isAndroid) return;
    try {
      _audioHandler = await AudioService.init<MyTubeAudioHandler>(
        builder: () => MyTubeAudioHandler(player),
        config: const AudioServiceConfig(
          androidNotificationChannelId: 'com.mytube.app.playback',
          androidNotificationChannelName: 'Playback',
          // Keeps the service in the foreground while playing, which is
          // what stops Android freezing the process on screen-off.
          androidNotificationOngoing: true,
          androidStopForegroundOnPause: true,
        ),
      );
    } catch (e, s) {
      // A missing media session costs background playback, not the app.
      DebugLogger.error('AppServices', e, s);
    }
  }

  Future<void> _startShareIntake() async {
    if (!ShareIntake.supported) return;
    final intake = ShareIntake(_acceptSharedUrl);
    _shareIntake = intake;
    await intake.start();
  }

  /// Handles a link arriving from another app's share sheet.
  Future<void> _acceptSharedUrl(String payload) async {
    final result = await queue.add(payload);
    final item = result.item;
    if (result.outcome == AddOutcome.added && item != null) {
      // A share carries no mode of its own, so it takes the default the
      // user set in Settings.
      item.mode = settings.defaultMode;
      shareFeedback.value = 'Queued: ${item.title}';
    } else if (result.outcome == AddOutcome.duplicate) {
      shareFeedback.value = 'Already in the queue.';
    } else {
      shareFeedback.value = 'That share had no link in it.';
    }
  }

  /// Last message from a share, for the home page to surface. Held here
  /// rather than passed through a callback because a share can land
  /// before any page is mounted.
  final shareFeedback = ValueNotifier<String?>(null);

  /// Adds a URL typed or pasted in the app, applying the default mode.
  Future<AddResult> addUrl(String url, {PlaybackMode? mode}) async {
    final result = await queue.add(url);
    final item = result.item;
    if (result.outcome == AddOutcome.added && item != null) {
      item.mode = mode ?? settings.defaultMode;
    }
    return result;
  }

  Future<void> dispose() async {
    ytdlp.dispose();
    await _shareIntake?.dispose();
    await _audioHandler?.dispose();
    player.dispose();
    sleepTimer.dispose();
    queue.dispose();
    shareFeedback.dispose();
  }
}

/// Makes [AppServices] reachable from any widget.
class ServicesScope extends InheritedWidget {
  const ServicesScope({
    super.key,
    required this.services,
    required super.child,
  });

  final AppServices services;

  static AppServices of(BuildContext context) {
    final scope =
        context.dependOnInheritedWidgetOfExactType<ServicesScope>();
    assert(scope != null, 'No ServicesScope above this widget');
    return scope!.services;
  }

  @override
  bool updateShouldNotify(ServicesScope oldWidget) =>
      services != oldWidget.services;
}
