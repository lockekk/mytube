import 'dart:io';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../services/core/app_services.dart';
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
  if (d.inMinutes < 1) return 'under a minute';
  final h = d.inHours;
  final m = d.inMinutes.remainder(60);
  return h > 0 ? '${h}h ${m}m' : '${m}m';
}

/// What the app bar shows for the running timer, or null when none is.
///
/// The boundary modes have no countdown of their own, so their label
/// comes from what is actually left to play.
String? sleepTimerLabel(SleepTimer timer, PlayerService player) {
  switch (timer.mode) {
    case SleepMode.off:
      return null;
    case SleepMode.duration:
      final remaining = timer.remaining;
      return remaining == null ? null : formatRemaining(remaining);
    case SleepMode.endOfFile:
      final remaining = player.currentRemaining;
      return remaining == null ? 'File' : formatRemaining(remaining);
    case SleepMode.endOfQueue:
      final remaining = player.queueRemaining;
      if (remaining.total == Duration.zero) return 'Queue';
      return '${formatApprox(remaining.total)}${remaining.partial ? '+' : ''}';
  }
}

Future<void> showSleepTimerSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (_) => const _SleepTimerSheet(),
  );
}

class _SleepTimerSheet extends StatelessWidget {
  const _SleepTimerSheet();

  @override
  Widget build(BuildContext context) {
    final services = ServicesScope.of(context);
    final timer = services.sleepTimer;
    final player = services.player;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
            AppTheme.gutter, 0, AppTheme.gutter, AppTheme.gutter),
        // Listens to the player too: the two boundary options show how
        // long they would actually run for, and that moves as it plays.
        child: ListenableBuilder(
          listenable: Listenable.merge([timer, player]),
          builder: (context, _) {
            final theme = Theme.of(context);
            final scheme = theme.colorScheme;

            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(LucideIcons.moon, size: 18),
                    const SizedBox(width: 10),
                    Text('Sleep timer', style: theme.textTheme.titleMedium),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  _status(timer, player),
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
                const SizedBox(height: 16),

                Row(
                  children: [
                    Text('After a while',
                        style: theme.textTheme.labelMedium
                            ?.copyWith(color: scheme.onSurfaceVariant)),
                    const SizedBox(width: 6),
                    Text('· hold to change',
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

                Text('At a stopping point',
                    style: theme.textTheme.labelMedium
                        ?.copyWith(color: scheme.onSurfaceVariant)),
                const SizedBox(height: 4),
                _BoundaryOption(
                  icon: LucideIcons.fileAudio,
                  title: 'End of this item',
                  detail: _fileDetail(player),
                  selected: timer.mode == SleepMode.endOfFile,
                  enabled: player.hasMedia,
                  onTap: () {
                    timer.startEndOfFile();
                    Navigator.of(context).pop();
                  },
                ),
                _BoundaryOption(
                  icon: LucideIcons.listMusic,
                  title: 'End of the queue',
                  detail: _queueDetail(player),
                  selected: timer.mode == SleepMode.endOfQueue,
                  enabled: player.hasMedia,
                  onTap: () {
                    timer.startEndOfQueue();
                    Navigator.of(context).pop();
                  },
                ),
                const SizedBox(height: 16),

                Row(
                  children: [
                    if (timer.mode == SleepMode.duration) ...[
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () =>
                              timer.extend(const Duration(minutes: 10)),
                          icon: const Icon(LucideIcons.plus, size: 16),
                          label: const Text('10 min'),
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
                              label: const Text('Cancel timer'),
                            )
                          : OutlinedButton(
                              onPressed: () => Navigator.of(context).pop(),
                              child: const Text('Close'),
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

  static String _status(SleepTimer timer, PlayerService player) {
    switch (timer.mode) {
      case SleepMode.off:
        return 'Playback fades out and stops when the timer runs out.';
      case SleepMode.duration:
        final remaining = timer.remaining;
        return remaining == null
            ? 'Counting down.'
            : 'Stopping in ${formatRemaining(remaining)}.';
      case SleepMode.endOfFile:
        return 'Stopping when this item finishes.';
      case SleepMode.endOfQueue:
        return 'Stopping when the queue finishes.';
    }
  }

  static String _fileDetail(PlayerService player) {
    if (!player.hasMedia) return 'Nothing is playing';
    final remaining = player.currentRemaining;
    return remaining == null
        ? 'Length not known yet'
        : '${formatRemaining(remaining)} left';
  }

  static String _queueDetail(PlayerService player) {
    if (!player.hasMedia) return 'Nothing is playing';
    final remaining = player.queueRemaining;
    if (remaining.total == Duration.zero) return 'Nothing left to play';
    final approx = formatApprox(remaining.total);
    // A "+" would be too subtle for something that can be badly off:
    // an item that has not downloaded yet has no length to count.
    return remaining.partial
        ? 'At least $approx left — some lengths not known yet'
        : '$approx left';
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
    return ListTile(
      contentPadding: EdgeInsets.zero,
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
                'min',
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

    return AlertDialog(
      title: const Text('Edit this duration'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$_minutes min',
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
                tooltip: 'One minute less',
                onPressed: _minutes > _min ? () => _nudge(-1) : null,
                icon: const Icon(LucideIcons.minus, size: 18),
              ),
              Expanded(
                child: Slider(
                  value: _minutes.toDouble(),
                  min: _min.toDouble(),
                  max: _max.toDouble(),
                  divisions: _max - _min,
                  label: '$_minutes min',
                  onChanged: (value) =>
                      setState(() => _minutes = value.round()),
                ),
              ),
              IconButton(
                tooltip: 'One minute more',
                onPressed: _minutes < _max ? () => _nudge(1) : null,
                icon: const Icon(LucideIcons.plus, size: 18),
              ),
            ],
          ),
          Text(
            '$_min to $_max minutes',
            style: theme.textTheme.bodySmall
                ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_minutes),
          child: const Text('Save'),
        ),
      ],
    );
  }
}
