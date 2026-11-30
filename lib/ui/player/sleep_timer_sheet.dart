import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../l10n/l10n.dart';
import '../../services/core/app_services.dart';
import '../../services/queue/download_manager.dart';
import '../../services/core/settings_service.dart';
import '../../services/playback/player_service.dart';
import '../../services/playback/sleep_timer.dart';
import '../theme/app_theme.dart';

/// Whether to offer a sleep timer at all.
///
/// Phones only. On desktop the machine is not going to bed with the
/// user, and the OS already has its own idle handling, so the control
/// would be clutter.
bool get sleepTimerSupported => Platform.isAndroid || Platform.isIOS;

/// `mm:ss`, or `h:mm:ss` once there is an hour left.
String formatRemaining(Duration d) {
  final h = d.inHours;
  final m = d.inMinutes.remainder(60);
  final s = d.inSeconds.remainder(60);
  final mm = m.toString().padLeft(h > 0 ? 2 : 1, '0');
  final ss = s.toString().padLeft(2, '0');
  return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
}

/// Coarser form for an estimate, where seconds are noise: `1h 42m`.
String formatApprox(Duration d) {
  final l10n = L10n.current;
  if (d.inMinutes < 1) return l10n.underAMinute;
  final h = d.inHours;
  final m = d.inMinutes.remainder(60);
  return h > 0 ? l10n.approxHoursMinutes(h, m) : l10n.approxMinutes(m);
}

/// What the app bar shows for the running timer, or null when none is.
///
/// The boundary modes have no countdown of their own, so their label
/// comes from what is actually left to play. They also say which one is
/// set: "the time left" reads the same for both, and the difference is
/// whether the next video starts in the night.
String? sleepTimerLabel(SleepTimer timer, PlayerService player) {
  switch (timer.mode) {
    case SleepMode.off:
      return null;
    case SleepMode.duration:
      final remaining = timer.remaining;
      return remaining == null ? null : formatRemaining(remaining);
    case SleepMode.endOfFile:
      final word = L10n.current.sleepLabelFile;
      final remaining = player.currentRemaining;
      return remaining == null ? word : '$word ${formatRemaining(remaining)}';
    case SleepMode.endOfQueue:
      final word = L10n.current.sleepLabelQueue;
      final remaining = player.queueRemaining;
      if (remaining.total == Duration.zero) return word;
      final approx = formatApprox(remaining.total);
      return '$word $approx${remaining.partial ? '+' : ''}';
  }
}

Future<void> showSleepTimerSheet(BuildContext context) {
  // It may have been switched from the quick settings tile while the
  // app stayed in front.
  unawaited(ServicesScope.of(context).dnd?.refresh());
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    // Grows past the default nine-sixteenths of the screen when it has
    // to, and scrolls when even that is not enough.
    isScrollControlled: true,
    builder: (_) => const SingleChildScrollView(child: _SleepTimerSheet()),
  );
}

class _SleepTimerSheet extends StatelessWidget {
  const _SleepTimerSheet();

  @override
  Widget build(BuildContext context) {
    final services = ServicesScope.of(context);
    final timer = services.sleepTimer;
    final player = services.player;
    final dnd = services.dnd;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
            AppTheme.gutter, 0, AppTheme.gutter, AppTheme.gutter),
        // Listens to the player too: the two boundary options show how
        // long they would actually run for, and that moves as it plays.
        child: ListenableBuilder(
          listenable: Listenable.merge([timer, player, dnd]),
          builder: (context, _) {
            final theme = Theme.of(context);
            final scheme = theme.colorScheme;
            final l10n = context.l10n;

            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(LucideIcons.moon, size: 18),
                    const SizedBox(width: 10),
                    Text(l10n.sleepTimer, style: theme.textTheme.titleMedium),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  _status(l10n, timer, player),
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
                const SizedBox(height: 16),

                Row(
                  children: [
                    Text(l10n.afterAWhile,
                        style: theme.textTheme.labelMedium
                            ?.copyWith(color: scheme.onSurfaceVariant)),
                    const SizedBox(width: 6),
                    Text(l10n.holdToChange,
                        style: theme.textTheme.labelSmall
                            ?.copyWith(color: scheme.onSurfaceVariant)),
                  ],
                ),
                const SizedBox(height: 8),
                // Rebuilt when a preset is edited, which the timer and
                // player notifiers above know nothing about.
                ListenableBuilder(
                  listenable: services.settings,
                  builder: (context, _) {
                    final presets = services.settings.sleepTimerPresets;
                    return Row(
                      children: [
                        for (var i = 0; i < presets.length; i++) ...[
                          if (i > 0) const SizedBox(width: 8),
                          Expanded(
                            child: _PresetBlock(
                              minutes: presets[i],
                              onTap: () {
                                timer.startDuration(
                                    Duration(minutes: presets[i]));
                                services.settings
                                    .setSleepTimerMinutes(presets[i]);
                                Navigator.of(context).pop();
                              },
                              onLongPress: () => _editPreset(
                                context,
                                index: i,
                                current: presets[i],
                              ),
                            ),
                          ),
                        ],
                      ],
                    );
                  },
                ),
                const SizedBox(height: 16),

                Text(l10n.atAStoppingPoint,
                    style: theme.textTheme.labelMedium
                        ?.copyWith(color: scheme.onSurfaceVariant)),
                const SizedBox(height: 4),
                _BoundaryOption(
                  icon: LucideIcons.fileAudio,
                  title: l10n.endOfThisItem,
                  detail: _fileDetail(l10n, player),
                  selected: timer.mode == SleepMode.endOfFile,
                  enabled: player.hasMedia,
                  onTap: () {
                    timer.startEndOfFile();
                    Navigator.of(context).pop();
                  },
                ),
                // Apart, so a thumb in the dark cannot land on the one
                // while meaning the other.
                const SizedBox(height: 8),
                _BoundaryOption(
                  icon: LucideIcons.listMusic,
                  title: l10n.endOfTheQueue,
                  detail: _queueDetail(l10n, player, services.queue),
                  selected: timer.mode == SleepMode.endOfQueue,
                  enabled: player.hasMedia,
                  onTap: () {
                    timer.startEndOfQueue();
                    Navigator.of(context).pop();
                  },
                ),
                const SizedBox(height: 16),

                // The phone's own switch, not one of the app's: it is
                // only shown here, and changed in system settings.
                if (dnd != null) ...[
                  _DndRow(
                    on: dnd.isOn,
                    onTap: () => unawaited(dnd.openSettings()),
                  ),
                  const SizedBox(height: 16),
                ],

                Row(
                  children: [
                    if (timer.mode == SleepMode.duration) ...[
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () =>
                              timer.extend(const Duration(minutes: 10)),
                          icon: const Icon(LucideIcons.plus, size: 16),
                          label: Text(l10n.minutesCount(10)),
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    Expanded(
                      child: timer.isRunning
                          ? FilledButton.tonalIcon(
                              onPressed: () {
                                timer.cancel();
                                Navigator.of(context).pop();
                              },
                              icon: const Icon(LucideIcons.x, size: 16),
                              label: Text(l10n.cancelTimer),
                            )
                          : OutlinedButton(
                              onPressed: () => Navigator.of(context).pop(),
                              child: Text(l10n.close),
                            ),
                    ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// Long-press editor for one preset. Keeps the sheet open: changing a
  /// preset is housekeeping, not a decision to go to sleep.
  static Future<void> _editPreset(
    BuildContext context, {
    required int index,
    required int current,
  }) async {
    final settings = ServicesScope.of(context).settings;
    final chosen = await showDialog<int>(
      context: context,
      builder: (_) => _PresetEditor(minutes: current),
    );
    if (chosen != null) await settings.setSleepTimerPreset(index, chosen);
  }

  static String _status(
    AppLocalizations l10n,
    SleepTimer timer,
    PlayerService player,
  ) {
    switch (timer.mode) {
      case SleepMode.off:
        return l10n.sleepStatusOff;
      case SleepMode.duration:
        final remaining = timer.remaining;
        return remaining == null
            ? l10n.sleepStatusCounting
            : l10n.sleepStatusStoppingIn(formatRemaining(remaining));
      case SleepMode.endOfFile:
        return l10n.sleepStatusEndOfItem;
      case SleepMode.endOfQueue:
        return l10n.sleepStatusEndOfQueue;
    }
  }

  static String _fileDetail(AppLocalizations l10n, PlayerService player) {
    if (!player.hasMedia) return l10n.nothingPlaying;
    final remaining = player.currentRemaining;
    return remaining == null
        ? l10n.lengthUnknown
        : l10n.timeLeft(formatRemaining(remaining));
  }

  /// With more than one queue, led by the name of the one playing: the
  /// timer stops at the end of that one, which need not be the one on
  /// screen, and playback never runs on into another.
  static String _queueDetail(
    AppLocalizations l10n,
    PlayerService player,
    DownloadManager queues,
  ) {
    if (!player.hasMedia) return l10n.nothingPlaying;
    final remaining = player.queueRemaining;
    final playing = queues.queues.length > 1
        ? queues.queueById(player.currentQueueId)
        : null;
    final String left;
    if (remaining.total == Duration.zero) {
      left = l10n.nothingLeftToPlay;
    } else {
      final approx = formatApprox(remaining.total);
      // A "+" would be too subtle for something that can be badly off:
      // an item that has not downloaded yet has no length to count.
      left = remaining.partial
          ? l10n.atLeastLeft(approx)
          : l10n.timeLeft(approx);
    }
    return playing == null ? left : '${l10n.queueName(playing)} · $left';
  }
}

class _BoundaryOption extends StatelessWidget {
  const _BoundaryOption({
    required this.icon,
    required this.title,
    required this.detail,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String detail;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 14),
        enabled: enabled,
        leading: Icon(icon, size: 18, color: selected ? scheme.primary : null),
        title: Text(
          title,
          style: TextStyle(
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? scheme.primary : null,
          ),
        ),
        subtitle: Text(detail),
        trailing: selected
            ? Icon(LucideIcons.check, size: 18, color: scheme.primary)
            : null,
        onTap: enabled ? onTap : null,
      ),
    );
  }
}

/// The phone's Do Not Disturb. A tap opens the system page that
/// switches it; the sheet stays open behind, and the row catches up
/// when the user comes back.
class _DndRow extends StatelessWidget {
  const _DndRow({required this.on, required this.onTap});

  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = context.l10n;
    return Material(
      color: scheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 14),
        leading: Icon(
          on ? LucideIcons.bellOff : LucideIcons.bell,
          size: 18,
          color: on ? scheme.primary : null,
        ),
        title: Text(
          l10n.doNotDisturb,
          style: TextStyle(
            fontWeight: FontWeight.w500,
            color: on ? scheme.primary : null,
          ),
        ),
        subtitle: Text(on ? l10n.dndOnInSystem : l10n.dndOffInSystem),
        trailing: const Icon(LucideIcons.externalLink, size: 16),
        onTap: onTap,
      ),
    );
  }
}

/// One tappable duration. Tap starts it; a long press edits it.
class _PresetBlock extends StatelessWidget {
  const _PresetBlock({
    required this.minutes,
    required this.onTap,
    required this.onLongPress,
  });

  final int minutes;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      color: scheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '$minutes',
                style: theme.textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
              Text(
                context.l10n.minutesShort,
                style: theme.textTheme.labelSmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Picks a new duration for one preset, in five-minute steps.
///
/// A slider rather than a text field: every value it can produce is
/// valid, so there is nothing to reject and no keyboard to dismiss.
class _PresetEditor extends StatefulWidget {
  const _PresetEditor({required this.minutes});

  final int minutes;

  @override
  State<_PresetEditor> createState() => _PresetEditorState();
}

class _PresetEditorState extends State<_PresetEditor> {
  static const _min = SettingsService.minSleepPreset;
  static const _max = SettingsService.maxSleepPreset;

  late int _minutes = widget.minutes;

  void _nudge(int by) =>
      setState(() => _minutes = (_minutes + by).clamp(_min, _max));

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;

    return AlertDialog(
      title: Text(l10n.editDuration),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            l10n.minutesCount(_minutes),
            style: theme.textTheme.headlineSmall
                ?.copyWith(fontWeight: FontWeight.w700),
          ),
          // The slider steps a minute at a time over an eighty-nine
          // minute range, which is a few pixels a step — fine for
          // getting close, hopeless for landing on one exact minute.
          // The buttons are how you land on it.
          Row(
            children: [
              IconButton(
                tooltip: l10n.oneMinuteLess,
                onPressed: _minutes > _min ? () => _nudge(-1) : null,
                icon: const Icon(LucideIcons.minus, size: 18),
              ),
              Expanded(
                child: Slider(
                  value: _minutes.toDouble(),
                  min: _min.toDouble(),
                  max: _max.toDouble(),
                  divisions: _max - _min,
                  label: l10n.minutesCount(_minutes),
                  onChanged: (value) =>
                      setState(() => _minutes = value.round()),
                ),
              ),
              IconButton(
                tooltip: l10n.oneMinuteMore,
                onPressed: _minutes < _max ? () => _nudge(1) : null,
                icon: const Icon(LucideIcons.plus, size: 18),
              ),
            ],
          ),
          Text(
            l10n.minutesRange(_min, _max),
            style: theme.textTheme.bodySmall
                ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_minutes),
          child: Text(l10n.save),
        ),
      ],
    );
  }
}
