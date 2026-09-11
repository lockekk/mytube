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
              const SizedBox(width: 8),
              _ModeSelector(item: item, onSelect: onSelectMode),
              const SizedBox(width: 4),
              _Menu(
                item: item,
                onRemove: onRemove,
                onRetry: onRetry,
                onPlay: onPlay,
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
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _firstLine(item.error ?? 'Download failed'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: style?.copyWith(color: scheme.error),
            ),
            if (item.upgradeSuggested)
              Text(
                'Updating yt-dlp may fix this.',
                style: style?.copyWith(color: scheme.onSurfaceVariant),
              ),
          ],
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
    // A part-watched item is worth calling out, since tapping resumes it.
    if (item.positionSeconds > 2 &&
        (item.durationSeconds == null ||
            item.positionSeconds < item.durationSeconds! - 5)) {
      parts.add('resume ${_duration(item.positionSeconds)}');
    }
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

/// Video and audio side by side, with the item's mode marked.
///
/// An earlier version showed one icon for the current mode and flipped
/// it on tap, which read as "this is video" and "make this audio" at the
/// same time. Two icons say which mode is active and what each tap does
/// without the reader having to guess which meaning is intended.
class _ModeSelector extends StatelessWidget {
  const _ModeSelector({required this.item, required this.onSelect});

  final QueueItem item;
  final void Function(PlaybackMode) onSelect;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
      ),
      padding: const EdgeInsets.all(3),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        // A gap, not a shared edge: two filled rectangles touching read
        // as one control rather than two choices.
        spacing: 4,
        children: [
          _ModeChip(
            icon: LucideIcons.video,
            label: 'video',
            selected: item.mode == PlaybackMode.video,
            // Going back to video on an audio-only file means fetching
            // the video stream that was never downloaded.
            warnsRefetch: item.needsRefetchFor(PlaybackMode.video),
            playable: item.isPlayable,
            onTap: () => onSelect(PlaybackMode.video),
          ),
          _ModeChip(
            icon: LucideIcons.music,
            label: 'audio',
            selected: item.mode == PlaybackMode.audio,
            warnsRefetch: false,
            playable: item.isPlayable,
            onTap: () => onSelect(PlaybackMode.audio),
          ),
        ],
      ),
    );
  }
}

class _ModeChip extends StatelessWidget {
  const _ModeChip({
    required this.icon,
    required this.label,
    required this.selected,
    required this.warnsRefetch,
    required this.playable,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final bool warnsRefetch;
  final bool playable;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: _tooltip(),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppTheme.radiusSmall - 2),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? scheme.primary : Colors.transparent,
            borderRadius: BorderRadius.circular(AppTheme.radiusSmall - 2),
          ),
          child: Icon(
            icon,
            size: 16,
            color: selected ? scheme.onPrimary : scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  String _tooltip() {
    if (warnsRefetch) return 'Switch to $label (re-downloads)';
    if (selected) return playable ? 'Play ($label)' : 'Will download as $label';
    return playable ? 'Play as $label' : 'Download as $label';
  }
}

enum _MenuAction { play, retry, details, remove }

class _Menu extends StatelessWidget {
  const _Menu({
    required this.item,
    required this.onRemove,
    required this.onRetry,
    required this.onPlay,
  });

  final QueueItem item;
  final VoidCallback onRemove;
  final VoidCallback onRetry;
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
          case _MenuAction.retry:
            onRetry();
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
        if (item.state == ItemState.failed) ...[
          const PopupMenuItem(
            value: _MenuAction.retry,
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(LucideIcons.rotateCcw, size: 16),
              title: Text('Retry'),
            ),
          ),
          const PopupMenuItem(
            value: _MenuAction.details,
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(LucideIcons.alertCircle, size: 16),
              title: Text('Show error'),
            ),
          ),
        ],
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
