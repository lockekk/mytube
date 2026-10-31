import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../l10n/l10n.dart';
import '../../models/queue_item.dart';
import '../core/debug_logger.dart';
import 'download_manager.dart';

/// What the download notification says.
@immutable
class DownloadNotice {
  const DownloadNotice({
    required this.title,
    required this.text,
    this.progress,
  });

  final String title;
  final String text;

  /// 0..1, or null for a bar that only says "working".
  final double? progress;

  /// What to show for [items], or null when there is nothing to fetch.
  ///
  /// Busy is anything queued, downloading or waiting to retry: between
  /// two downloads the queue is still busy, and a service let go in that
  /// gap could not be started again with the screen off.
  static DownloadNotice? of(
    List<QueueItem> items,
    String? downloadingId,
    AppLocalizations l10n,
  ) {
    final busy = items.where((i) => switch (i.state) {
          ItemState.queued ||
          ItemState.downloading ||
          ItemState.retrying =>
            true,
          ItemState.ready || ItemState.failed => false,
        });
    if (busy.isEmpty) return null;

    final current = busy.firstWhere(
      (i) => i.id == downloadingId,
      orElse: () => busy.firstWhere(
        (i) => i.state == ItemState.retrying,
        orElse: () => busy.first,
      ),
    );
    final downloading = current.state == ItemState.downloading;
    final percent = (current.progress * 100).round();
    final status = switch (current.state) {
      ItemState.downloading => current.progress > 0
          ? l10n.statusDownloadingPercent(percent)
          : l10n.statusDownloading,
      ItemState.retrying => l10n.statusRetrying,
      _ => l10n.statusQueued,
    };
    final others = busy.length - 1;
    return DownloadNotice(
      title: current.hasTitle ? current.title : 'MyTube',
      text: others > 0 ? '$status · ${l10n.downloadsMoreQueued(others)}' : status,
      // Whole percents: the notification cannot show finer, and an
      // update that changes nothing visible is still an update.
      progress: downloading && current.progress > 0 ? percent / 100 : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is DownloadNotice &&
      other.title == title &&
      other.text == text &&
      other.progress == progress;

  @override
  int get hashCode => Object.hash(title, text, progress);
}

/// Keeps a download going with the screen off, on Android.
///
/// The media service keeps the app alive only while something plays, and
/// lets the CPU sleep on a pause. A link shared in and left to download
/// with nothing playing stopped as soon as the screen went dark. While
/// the queue is busy this keeps DownloadService running, which holds the
/// app in the foreground and the CPU awake, and shows what is being
/// fetched (android/.../DownloadService.kt).
class DownloadKeepAlive {
  DownloadKeepAlive(this._queue);

  static const _tag = 'DownloadKeepAlive';
  static const _channel = MethodChannel('com.mytube.app/downloads');

  /// Only Android freezes an app off screen that is still working. iOS
  /// suspends it whatever it is doing, and desktops do neither.
  static bool get supported => Platform.isAndroid;

  /// How often the notification may change while a download runs.
  static const _minInterval = Duration(seconds: 1);

  final DownloadManager _queue;

  DownloadNotice? _shown;
  DateTime _sentAt = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _pending;

  void start() {
    _queue.addListener(_onQueue);
    _onQueue();
  }

  void dispose() {
    _queue.removeListener(_onQueue);
    _pending?.cancel();
  }

  DownloadNotice? _notice() =>
      DownloadNotice.of(_queue.items, _queue.downloadingId, L10n.current);

  void _onQueue() {
    final notice = _notice();
    if (notice == _shown) return;
    // Starting and stopping go at once. Starting has to happen while the
    // app is still on screen, which is when the link arrives; Android
    // refuses it from the background.
    if (notice == null || _shown == null) {
      _pending?.cancel();
      _pending = null;
      unawaited(_send(notice));
      return;
    }
    if (_pending != null) return;
    final wait = _minInterval - DateTime.now().difference(_sentAt);
    _pending = Timer(wait.isNegative ? Duration.zero : wait, () {
      _pending = null;
      final latest = _notice();
      if (latest != _shown) unawaited(_send(latest));
    });
  }

  Future<void> _send(DownloadNotice? notice) async {
    _shown = notice;
    _sentAt = DateTime.now();
    try {
      if (notice == null) {
        await _channel.invokeMethod<void>('stop');
        return;
      }
      final started = await _channel.invokeMethod<bool>('show', {
        'title': notice.title,
        'text': notice.text,
        'progress': notice.progress,
      });
      if (started == false) {
        DebugLogger.log(_tag, 'Android would not start the download service');
      }
    } catch (e) {
      // The download goes on regardless; it only loses its cover once
      // the screen is off.
      DebugLogger.log(_tag, 'download service call failed: $e');
    }
  }
}
