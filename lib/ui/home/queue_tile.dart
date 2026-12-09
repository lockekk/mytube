import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../l10n/l10n.dart';
import '../../models/queue_item.dart';
import '../../models/video_source.dart';
import '../../services/core/debug_logger.dart';
import '../../services/queue/retry_policy.dart';
import '../../services/share/file_share.dart';
import '../../services/share/youtube_app.dart';
import '../../services/storage/storage_service.dart';
import '../../services/ytdlp/ytdlp_errors.dart';
import '../theme/app_theme.dart';

/// One row of the queue.
class QueueTile extends StatelessWidget {
  const QueueTile({
    super.key,
    required this.item,
    required this.index,
    required this.isCurrent,
    required this.onPlay,
    required this.onRemove,
    required this.onRetry,
    required this.onRestart,
    required this.onSelectMode,
    this.onMove,
    this.playProgress,
    this.isStreaming = false,
    this.canStream = false,
  });

  final QueueItem item;
  final int index;

  /// True for the item the player currently holds.
  final bool isCurrent;

  /// How far through this item playback is, 0..1, or null when it is not
  /// the one playing or no duration is known yet.
  ///
  /// The reason this exists: the transport controls hide themselves, and
  /// with them the only other place the position is shown. A line on the
  /// row means the user can see how far in they are without tapping
  /// anything first.
  final double? playProgress;

  /// True when this item is playing from the network because its
  /// download has not landed yet.
  final bool isStreaming;

  /// True when the setting and the connection between them allow
  /// streaming, so a row with no file and no preview yet is still worth
  /// a tap — [onPlay] resolves one first.
  final bool canStream;

  final VoidCallback onPlay;
  final VoidCallback onRemove;
  final VoidCallback onRetry;

  /// Throws away what has been fetched for this item and starts it
  /// over. Unlike [onRetry], which resumes the same attempt, this one
  /// discards the file and the resolved stream first.
  final VoidCallback onRestart;

  /// Asks for this item in the given mode: play it that way when it is
  /// ready, otherwise fetch it that way.
  final void Function(PlaybackMode) onSelectMode;

  /// Offers the other queues to move this row to. Null leaves the entry
  /// out of the menu.
  final VoidCallback? onMove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTheme.radius),
        // Not just [isPlayable]: an item with a stream resolved can be
        // started now, which is the whole point of resolving one — and
        // one that has not been probed yet can still be, on the tap.
        onTap: item.canStartNow || (canStream && item.state != ItemState.failed)
            ? onPlay
            : null,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 8, 8, 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              ReorderableDragStartListener(
                index: index,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Icon(
                    LucideIcons.gripVertical,
                    size: 18,
                    color: scheme.outline,
                  ),
                ),
              ),
              _StateBadge(
                item: item,
                isCurrent: isCurrent,
                isStreaming: isStreaming,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight:
                            isCurrent ? FontWeight.w700 : FontWeight.w500,
                        color: isCurrent ? scheme.primary : scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        _SourceBadge(url: item.url),
                        const SizedBox(width: 6),
                        Flexible(
                          child: _Subtitle(item: item, isStreaming: isStreaming),
                        ),
                      ],
                    ),
                    if (_showsLine) ...[
                      const SizedBox(height: 6),
                      _ProgressLine(
                        play: playProgress,
                        download: item.state == ItemState.downloading
                            ? item.progress
                            : null,
                        indeterminate: item.state == ItemState.downloading &&
                            item.progress <= 0,
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 4),
              // Retrying is the one thing a failed row is nearly always
              // for, so it gets its own button rather than hiding a tap
              // deep inside the menu. Not offered while the app is still
              // retrying by itself: the button would be asking the user
              // to do something already in hand.
              if (item.state == ItemState.failed)
                IconButton(
                  onPressed: onRetry,
                  tooltip: context.l10n.retry,
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    LucideIcons.rotateCcw,
                    size: 18,
                    color: scheme.error,
                  ),
                ),
              _Menu(
                item: item,
                canStream: canStream,
                onRemove: onRemove,
                onPlay: onPlay,
                onRestart: onRestart,
                onSelectMode: onSelectMode,
                onMove: onMove,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// A line is worth the two pixels whenever it would say something:
  /// how far playback has got, or how far the download has.
  bool get _showsLine =>
      playProgress != null || item.state == ItemState.downloading;
}

/// The thin line under a queue row.
///
/// Carries up to two things at once, because an item can be playing
/// from the network while its file is still arriving: the download fills
/// a faint track behind, and playback draws a solid line in front. Seen
/// together they say "you are here, and it has fetched this far", which
/// is exactly what someone glancing at a row with the controls hidden
/// wants to know.
class _ProgressLine extends StatelessWidget {
  const _ProgressLine({
    required this.play,
    required this.download,
    required this.indeterminate,
  });

  final double? play;
  final double? download;

  /// A download reports no percentage until the total size is known, and
  /// a moving bar says "working" better than a stuck 0%.
  final bool indeterminate;

  static const _height = 3.0;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    if (indeterminate && play == null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(_height),
        child: const LinearProgressIndicator(minHeight: _height),
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(_height),
      child: SizedBox(
        height: _height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: scheme.surfaceContainerHighest),
            if (download != null)
              FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: download!.clamp(0.0, 1.0),
                // Behind the playhead and deliberately quiet: how much
                // has been fetched is context, not the headline.
                child: ColoredBox(
                  color: scheme.primary.withValues(alpha: 0.28),
                ),
              ),
            if (play != null)
              FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: play!.clamp(0.0, 1.0),
                child: ColoredBox(color: scheme.primary),
              ),
          ],
        ),
      ),
    );
  }
}

class _StateBadge extends StatelessWidget {
  const _StateBadge({
    required this.item,
    required this.isCurrent,
    required this.isStreaming,
  });

  final QueueItem item;
  final bool isCurrent;

  /// Playing from the network while the file is still coming.
  final bool isStreaming;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    late final IconData icon;
    late final Color color;
    switch (item.state) {
      case ItemState.queued:
        // A clock on the row the player is streaming would say it is
        // waiting its turn when it is the thing you are listening to.
        icon = isStreaming ? LucideIcons.play : LucideIcons.clock;
        color = isStreaming ? scheme.primary : scheme.outline;
      case ItemState.downloading:
        icon = LucideIcons.download;
        color = scheme.primary;
      case ItemState.ready:
        icon = isCurrent ? LucideIcons.play : LucideIcons.checkCircle;
        color = isCurrent ? scheme.primary : scheme.tertiary;
      case ItemState.failed:
        icon = LucideIcons.alertCircle;
        color = scheme.error;
      case ItemState.retrying:
        // Deliberately not the error colour: the app is handling this,
        // and a red row would ask the user to do something about a
        // failure that is already being dealt with.
        icon = LucideIcons.rotateCcw;
        color = scheme.tertiary;
    }

    return Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
      ),
      child: Icon(icon, size: 17, color: color),
    );
  }
}

/// Which site the row's link is from, as a small tag before its status:
/// a queue can mix YouTube with Douyin and others, and the title alone
/// does not always say which.
class _SourceBadge extends StatelessWidget {
  const _SourceBadge({required this.url});

  final String url;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    final source = VideoSource.of(url);
    final (label, color) = switch (source) {
      VideoSource.youtube => ('YouTube', const Color(0xFFE62117)),
      VideoSource.douyin => (l10n.sourceDouyin, const Color(0xFFFE2C55)),
      VideoSource.bilibili => (l10n.sourceBilibili, const Color(0xFF00A1D6)),
      VideoSource.tiktok => ('TikTok', const Color(0xFF25A8B8)),
      VideoSource.other => (VideoSource.hostOf(url) ?? '?', scheme.outline),
    };
    return Container(
      // A site's address can be long; the status beside it matters more.
      constraints: const BoxConstraints(maxWidth: 120),
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.labelSmall?.copyWith(
          fontSize: 10,
          height: 1.3,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

class _Subtitle extends StatelessWidget {
  const _Subtitle({required this.item, this.isStreaming = false});

  final QueueItem item;

  /// Playing from the network while the file is still coming.
  final bool isStreaming;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final style = theme.textTheme.bodySmall;
    final l10n = context.l10n;

    switch (item.state) {
      case ItemState.failed:
        // No upgrade nudge here: most failures are a transient glitch a
        // retry clears, and pointing every one of them at yt-dlp sends
        // people updating for no reason.
        return Text(
          // The whole of it is under Details.
          briefError(item.error ?? l10n.downloadFailed),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: style?.copyWith(color: scheme.error),
        );
      case ItemState.retrying:
        // Says both that it failed and that nobody needs to act. The
        // count matters: "1 of 3" is a process, an unqualified
        // "Retrying…" could be a loop.
        return Text(
          l10n.retryingCount(item.retries, RetryPolicy.maxRetries),
          style: style?.copyWith(color: scheme.tertiary),
        );
      case ItemState.downloading:
        return Text(
          _downloadingDetail(l10n, item, isStreaming),
          style: style?.copyWith(color: scheme.primary),
        );
      case ItemState.queued:
        // The row the player is already streaming has started — asking
        // for a tap to start it would contradict the transport right
        // above it.
        if (isStreaming) {
          return Text(
            l10n.statusStreaming,
            style: style?.copyWith(color: scheme.primary),
          );
        }
        return Text(
          // A queued row that can be streamed is not really waiting —
          // it is playable now, and saying so is what makes the feature
          // discoverable at all.
          item.canPreview ? l10n.statusQueuedTapToStart : l10n.statusQueued,
          style: style?.copyWith(
            color: item.canPreview ? scheme.tertiary : scheme.outline,
          ),
        );
      case ItemState.ready:
        return Text(
          _readyDetail(l10n, item),
          style: style?.copyWith(color: scheme.onSurfaceVariant),
        );
    }
  }

  /// One word for what the user is getting from the row: playing it off
  /// the network, or fetching it in the background. Both at once read as
  /// two states — "Streaming · Starting…" left people wondering which one
  /// was true — and the line under the title already shows how far the
  /// file behind a stream has got.
  static String _downloadingDetail(
    AppLocalizations l10n,
    QueueItem item,
    bool isStreaming,
  ) {
    if (isStreaming) return l10n.statusStreaming;
    return item.progress > 0
        ? l10n.statusDownloadingPercent((item.progress * 100).round())
        : l10n.statusDownloading;
  }

  static String _readyDetail(AppLocalizations l10n, QueueItem item) {
    final parts = <String>[
      item.mode == PlaybackMode.audio ? l10n.modeAudio : l10n.modeVideo,
      if (item.durationSeconds != null) _duration(item.durationSeconds!),
      if (item.fileSizeBytes != null)
        StorageService.formatBytes(item.fileSizeBytes!),
      // What "remove watched" in the queue's menu goes by, shown so that
      // what it takes is no surprise.
      if (item.played) l10n.statusWatched,
    ];
    return parts.join(' · ');
  }

  static String _duration(int seconds) {
    final d = Duration(seconds: seconds);
    final h = d.inHours;
    final m = d.inMinutes.remainder(60);
    final s = d.inSeconds.remainder(60);
    final mm = m.toString().padLeft(h > 0 ? 2 : 1, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }
}

enum _MenuAction {
  play,
  mode,
  copyLink,
  shareFile,
  youtube,
  move,
  details,
  restart,
  remove,
}

class _Menu extends StatelessWidget {
  const _Menu({
    required this.item,
    required this.canStream,
    required this.onRemove,
    required this.onPlay,
    required this.onRestart,
    required this.onSelectMode,
    this.onMove,
  });

  final QueueItem item;
  final bool canStream;
  final VoidCallback? onMove;
  final void Function(PlaybackMode) onSelectMode;
  final VoidCallback onRemove;
  final VoidCallback onPlay;
  final VoidCallback onRestart;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return PopupMenuButton<_MenuAction>(
      tooltip: l10n.more,
      icon: const Icon(Icons.more_vert, size: 18),
      onSelected: (action) {
        switch (action) {
          case _MenuAction.play:
            onPlay();
          case _MenuAction.mode:
            onSelectMode(item.mode == PlaybackMode.video
                ? PlaybackMode.audio
                : PlaybackMode.video);
          case _MenuAction.copyLink:
            unawaited(_copyLink(context, item));
          case _MenuAction.shareFile:
            unawaited(_shareFile(context, item));
          case _MenuAction.youtube:
            unawaited(_openInYoutube(context, item));
          case _MenuAction.move:
            onMove?.call();
          case _MenuAction.details:
            _showError(context, item);
          case _MenuAction.restart:
            onRestart();
          case _MenuAction.remove:
            onRemove();
        }
      },
      itemBuilder: (context) => [
        if (item.canStartNow || canStream)
          PopupMenuItem(
            value: _MenuAction.play,
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(LucideIcons.play, size: 16),
              title: Text(l10n.play),
              // The distinction is worth drawing here, where there is
              // room for it: one plays the file, the other starts a
              // stream while the file is still on its way.
              subtitle: item.isPlayable ? null : Text(l10n.streamsNow),
            ),
          ),
        // The transport's own button only reaches whatever is playing;
        // this sets the mode of any row, which is what decides the
        // streams a download that has not started yet will fetch.
        PopupMenuItem(
          value: _MenuAction.mode,
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              item.mode == PlaybackMode.video
                  ? LucideIcons.music
                  : LucideIcons.video,
              size: 16,
            ),
            title: Text(
              item.mode == PlaybackMode.video ? l10n.listenOnly : l10n.playAsVideo,
            ),
            subtitle: item.needsRefetchFor(item.mode == PlaybackMode.video
                    ? PlaybackMode.audio
                    : PlaybackMode.video)
                // The video stream was never fetched for an audio-only
                // file, so going back means downloading it again.
                ? Text(l10n.downloadsAgain)
                : null,
          ),
        ),
        // [QueueItem.shareUrl], which is a link to *this video* rather
        // than to whatever was pasted in — the tracking cruft a share
        // carries is stripped on the way in, and a link that named a
        // playlist is resolved to the one video actually fetched.
        PopupMenuItem(
          value: _MenuAction.copyLink,
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(LucideIcons.link, size: 16),
            title: Text(l10n.copyLink),
          ),
        ),
        // The downloaded file itself, for another app to take: only once
        // there is a file.
        if (FileShare.canShare(item))
          PopupMenuItem(
            value: _MenuAction.shareFile,
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(LucideIcons.share2, size: 16),
              title: Text(l10n.shareFile),
            ),
          ),
        // Where this one is a YouTube video: the same video in the
        // YouTube app, from where it has got to here.
        if (item.youtubeResumeUrl != null)
          PopupMenuItem(
            value: _MenuAction.youtube,
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(LucideIcons.externalLink, size: 16),
              title: Text(l10n.openInYoutube),
            ),
          ),
        // With the other harmless ones, above the error and the two that
        // throw something away.
        if (onMove != null)
          PopupMenuItem(
            value: _MenuAction.move,
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(LucideIcons.folderInput, size: 16),
              title: Text(l10n.moveTo),
            ),
          ),
        // Retry lives on the row itself; the menu keeps the full error,
        // which the one line under the title can only hint at.
        if (item.state == ItemState.failed)
          PopupMenuItem(
            value: _MenuAction.details,
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(LucideIcons.alertCircle, size: 16),
              title: Text(l10n.showError),
            ),
          ),
        // Below the error, above remove: it is the heavier answer to a
        // row that is misbehaving rather than merely failed — a download
        // that will not move, a stream that plays nothing, a file that
        // came down wrong — and the only one of these that deletes
        // something, so it sits with the other destructive entry.
        if (item.canRestart)
          PopupMenuItem(
            value: _MenuAction.restart,
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(LucideIcons.refreshCw, size: 16),
              title: Text(l10n.restart),
            ),
          ),
        PopupMenuItem(
          value: _MenuAction.remove,
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(LucideIcons.trash2, size: 16),
            title: Text(l10n.remove),
          ),
        ),
      ],
    );
  }
}

/// Puts the item's link on the clipboard.
///
/// Worth confirming: a copy leaves nothing on screen to show it worked,
/// and the difference between "copied" and "the tap missed" is otherwise
/// invisible until the user pastes somewhere and finds out.
Future<void> _copyLink(BuildContext context, QueueItem item) async {
  final messenger = ScaffoldMessenger.of(context);
  final copied = context.l10n.linkCopied;
  await Clipboard.setData(ClipboardData(text: item.shareUrl));
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(copied)));
}

/// Hands the downloaded file to the system share sheet, anchored on the
/// button for the iPad and the Mac, whose sheets are popovers.
Future<void> _shareFile(BuildContext context, QueueItem item) async {
  final box = context.findRenderObject() as RenderBox?;
  final origin =
      box == null ? null : box.localToGlobal(Offset.zero) & box.size;
  final messenger = ScaffoldMessenger.of(context);
  final failed = context.l10n.couldNotShareFile;
  final preparing = context.l10n.preparingAudio;
  try {
    if (await FileShare.share(item, origin: origin, onPreparing: () {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(preparing)));
    })) {
      messenger.hideCurrentSnackBar();
      return;
    }
  } catch (e) {
    DebugLogger.log('QueueTile', 'share failed: $e');
  }
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(failed)));
}

/// Opens the item in the YouTube app, at the point it has reached here.
///
/// Nothing is paused first. YouTube takes the audio focus as it starts
/// playing, and losing it pauses this app as any other app would.
Future<void> _openInYoutube(BuildContext context, QueueItem item) async {
  final url = item.youtubeResumeUrl;
  if (url == null) return;
  final messenger = ScaffoldMessenger.of(context);
  final failed = context.l10n.couldNotOpenYoutube;
  if (await YoutubeApp.open(url)) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(failed)));
}

/// The whole failure text, which the row can only ever show one line of.
void _showError(BuildContext context, QueueItem item) {
  showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(context.l10n.downloadFailed),
      content: SingleChildScrollView(
        child: SelectableText(
          item.error ?? context.l10n.noErrorDetail,
          style: const TextStyle(fontSize: 12, height: 1.4),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.l10n.close),
        ),
      ],
    ),
  );
}
