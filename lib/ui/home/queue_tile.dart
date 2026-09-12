import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';

import '../../models/queue_item.dart';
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
    required this.onSelectMode,
  });

  final QueueItem item;
  final int index;

  /// True for the item the player currently holds.
  final bool isCurrent;

  final VoidCallback onPlay;
  final VoidCallback onRemove;
  final VoidCallback onRetry;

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
        onTap: item.isPlayable ? onPlay : null,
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
              _StateBadge(item: item, isCurrent: isCurrent),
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
                    _Subtitle(item: item),
                    if (item.state == ItemState.downloading) ...[
                      const SizedBox(height: 6),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(
                          // A download reports no percentage until the
                          // total size is known, and an indeterminate bar
                          // says "working" better than a stuck 0%.
                          value: item.progress > 0 ? item.progress : null,
                          minHeight: 3,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 4),
              // Retrying is the one thing a failed row is nearly always
              // for, so it gets its own button rather than hiding a tap
              // deep inside the menu.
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
                onRemove: onRemove,
                onPlay: onPlay,
                onSelectMode: onSelectMode,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StateBadge extends StatelessWidget {
  const _StateBadge({required this.item, required this.isCurrent});

  final QueueItem item;
  final bool isCurrent;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    late final IconData icon;
    late final Color color;
    switch (item.state) {
      case ItemState.queued:
        icon = LucideIcons.clock;
        color = scheme.outline;
      case ItemState.downloading:
        icon = LucideIcons.download;
        color = scheme.primary;
      case ItemState.ready:
        icon = isCurrent ? LucideIcons.play : LucideIcons.checkCircle;
        color = isCurrent ? scheme.primary : scheme.tertiary;
      case ItemState.failed:
        icon = LucideIcons.alertCircle;
        color = scheme.error;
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
  const _Subtitle({required this.item});

  final QueueItem item;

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
      case ItemState.downloading:
        return Text(
          item.progress > 0
              ? 'Downloading ${(item.progress * 100).toStringAsFixed(0)}%'
              : 'Starting…',
          style: style?.copyWith(color: scheme.primary),
        );
      case ItemState.queued:
        return Text('Queued', style: style?.copyWith(color: scheme.outline));
      case ItemState.ready:
        return Text(
          _readyDetail(item),
          style: style?.copyWith(color: scheme.onSurfaceVariant),
        );
    }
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

enum _MenuAction { play, mode, details, remove }

class _Menu extends StatelessWidget {
  const _Menu({
    required this.item,
    required this.onRemove,
    required this.onPlay,
    required this.onSelectMode,
  });

  final QueueItem item;
  final void Function(PlaybackMode) onSelectMode;
  final VoidCallback onRemove;
  final VoidCallback onPlay;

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
          case _MenuAction.details:
            _showError(context, item);
          case _MenuAction.remove:
            onRemove();
        }
      },
      itemBuilder: (context) => [
        if (item.isPlayable)
          const PopupMenuItem(
            value: _MenuAction.play,
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(LucideIcons.play, size: 16),
              title: Text('Play'),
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
