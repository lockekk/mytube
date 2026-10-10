import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/queue_item.dart';
import '../../services/queue/retry_policy.dart';
import '../../services/share/youtube_app.dart';
import '../../services/storage/storage_service.dart';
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
                    _Subtitle(item: item, isStreaming: isStreaming),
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
                  tooltip: 'Retry',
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

    switch (item.state) {
      case ItemState.failed:
        // No upgrade nudge here: most failures are a transient glitch a
        // retry clears, and pointing every one of them at yt-dlp sends
        // people updating for no reason.
        return Text(
          _firstLine(item.error ?? 'Download failed'),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: style?.copyWith(color: scheme.error),
        );
      case ItemState.retrying:
        // Says both that it failed and that nobody needs to act. The
        // count matters: "1 of 3" is a process, an unqualified
        // "Retrying…" could be a loop.
        return Text(
          'Retrying… (${item.retries} of ${RetryPolicy.maxRetries})',
          style: style?.copyWith(color: scheme.tertiary),
        );
      case ItemState.downloading:
        return Text(
          _downloadingDetail(item, isStreaming),
          style: style?.copyWith(color: scheme.primary),
        );
      case ItemState.queued:
        // The row the player is already streaming has started — asking
        // for a tap to start it would contradict the transport right
        // above it. What is still queued is the download, so say that.
        if (isStreaming) {
          return Text(
            'Streaming · download queued',
            style: style?.copyWith(color: scheme.primary),
          );
        }
        return Text(
          // A queued row that can be streamed is not really waiting —
          // it is playable now, and saying so is what makes the feature
          // discoverable at all.
          item.canPreview ? 'Queued · tap to start now' : 'Queued',
          style: style?.copyWith(
            color: item.canPreview ? scheme.tertiary : scheme.outline,
          ),
        );
      case ItemState.ready:
        return Text(
          _readyDetail(item),
          style: style?.copyWith(color: scheme.onSurfaceVariant),
        );
    }
  }

  /// Streaming earns a word of its own: it explains why something is
  /// playing that the row says is still downloading.
  static String _downloadingDetail(QueueItem item, bool isStreaming) {
    final progress = item.progress > 0
        ? 'Downloading ${(item.progress * 100).toStringAsFixed(0)}%'
        : 'Starting…';
    return isStreaming ? 'Streaming · $progress' : progress;
  }

  static String _readyDetail(QueueItem item) {
    final parts = <String>[
      item.mode == PlaybackMode.audio ? 'Audio' : 'Video',
      if (item.durationSeconds != null) _duration(item.durationSeconds!),
      if (item.fileSizeBytes != null)
        StorageService.formatBytes(item.fileSizeBytes!),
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

  static String _firstLine(String text) {
    final line = text
        .split('\n')
        .map((l) => l.trim())
        .firstWhere((l) => l.isNotEmpty, orElse: () => text.trim());
    return line.length > 140 ? '${line.substring(0, 140)}…' : line;
  }
}

enum _MenuAction { play, mode, copyLink, youtube, details, restart, remove }

class _Menu extends StatelessWidget {
  const _Menu({
    required this.item,
    required this.canStream,
    required this.onRemove,
    required this.onPlay,
    required this.onRestart,
    required this.onSelectMode,
  });

  final QueueItem item;
  final bool canStream;
  final void Function(PlaybackMode) onSelectMode;
  final VoidCallback onRemove;
  final VoidCallback onPlay;
  final VoidCallback onRestart;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<_MenuAction>(
      tooltip: 'More',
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
          case _MenuAction.youtube:
            unawaited(_openInYoutube(context, item));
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
              title: const Text('Play'),
              // The distinction is worth drawing here, where there is
              // room for it: one plays the file, the other starts a
              // stream while the file is still on its way.
              subtitle: item.isPlayable ? null : const Text('Streams now'),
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
              item.mode == PlaybackMode.video ? 'Listen only' : 'Play as video',
            ),
            subtitle: item.needsRefetchFor(item.mode == PlaybackMode.video
                    ? PlaybackMode.audio
                    : PlaybackMode.video)
                // The video stream was never fetched for an audio-only
                // file, so going back means downloading it again.
                ? const Text('Downloads again')
                : null,
          ),
        ),
        // [QueueItem.shareUrl], which is a link to *this video* rather
        // than to whatever was pasted in — the tracking cruft a share
        // carries is stripped on the way in, and a link that named a
        // playlist is resolved to the one video actually fetched.
        const PopupMenuItem(
          value: _MenuAction.copyLink,
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(LucideIcons.link, size: 16),
            title: Text('Copy link'),
          ),
        ),
        // Where this one is a YouTube video: the same video in the
        // YouTube app, from where it has got to here.
        if (item.youtubeResumeUrl != null)
          const PopupMenuItem(
            value: _MenuAction.youtube,
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(LucideIcons.externalLink, size: 16),
              title: Text('YouTube'),
            ),
          ),
        // Retry lives on the row itself; the menu keeps the full error,
        // which the one line under the title can only hint at.
        if (item.state == ItemState.failed)
          const PopupMenuItem(
            value: _MenuAction.details,
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(LucideIcons.alertCircle, size: 16),
              title: Text('Show error'),
            ),
          ),
        // Below the error, above remove: it is the heavier answer to a
        // row that is misbehaving rather than merely failed — a download
        // that will not move, a stream that plays nothing, a file that
        // came down wrong — and the only one of these that deletes
        // something, so it sits with the other destructive entry.
        if (item.canRestart)
          const PopupMenuItem(
            value: _MenuAction.restart,
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(LucideIcons.refreshCw, size: 16),
              title: Text('Restart'),
            ),
          ),
        const PopupMenuItem(
          value: _MenuAction.remove,
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(LucideIcons.trash2, size: 16),
            title: Text('Remove'),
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
  await Clipboard.setData(ClipboardData(text: item.shareUrl));
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(const SnackBar(content: Text('Link copied')));
}

/// Opens the item in the YouTube app, at the point it has reached here.
///
/// Nothing is paused first. YouTube takes the audio focus as it starts
/// playing, and losing it pauses this app as any other app would.
Future<void> _openInYoutube(BuildContext context, QueueItem item) async {
  final url = item.youtubeResumeUrl;
  if (url == null) return;
  final messenger = ScaffoldMessenger.of(context);
  if (await YoutubeApp.open(url)) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(const SnackBar(content: Text('Could not open YouTube')));
}

/// The whole failure text, which the row can only ever show one line of.
void _showError(BuildContext context, QueueItem item) {
  showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Download failed'),
      content: SingleChildScrollView(
        child: SelectableText(
          item.error ?? 'No detail was reported.',
          style: const TextStyle(fontSize: 12, height: 1.4),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
      ],
    ),
  );
}
