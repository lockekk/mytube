import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../l10n/l10n.dart';
import '../../models/media_queue.dart';
import '../../models/queue_item.dart';
import '../../services/core/app_services.dart';
import '../theme/app_theme.dart';

/// The row above the list: one chip per queue, the one on screen picked
/// out, and a menu for what can be done to that queue.
///
/// Shown with a single queue too. It is where a second one is made, and
/// a feature that only appears once it is in use is never found.
class QueueBar extends StatelessWidget {
  const QueueBar({super.key, required this.services});

  final AppServices services;

  @override
  Widget build(BuildContext context) {
    final queue = services.queue;
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final playingIn = services.player.currentQueueId;
    final active = queue.activeQueueId;

    return SizedBox(
      height: 44,
      child: Row(
        children: [
          Expanded(
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(AppTheme.gutter, 6, 4, 6),
              children: [
                for (final q in queue.queues)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      key: ValueKey('queue-${q.id}'),
                      selected: q.id == active,
                      showCheckmark: false,
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      // Where playback is, so the way back to it is plain
                      // while looking through another queue.
                      avatar: q.id == playingIn
                          ? Icon(LucideIcons.volume2,
                              size: 14, color: scheme.primary)
                          : null,
                      // A queue named after a playlist can be a whole
                      // sentence; the count after it is what must show.
                      label: Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.baseline,
                        textBaseline: TextBaseline.alphabetic,
                        children: [
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 160),
                            child: Text(
                              l10n.queueName(q),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 6),
                          _ChipCount(queue.itemsOf(q.id).length),
                        ],
                      ),
                      onSelected: (_) => queue.selectQueue(q.id),
                    ),
                  ),
                // Not a plus: the app bar's plus adds a link, and two of
                // them a thumb apart would read as the same thing.
                ActionChip(
                  tooltip: l10n.newQueue,
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  label: const Icon(LucideIcons.listPlus, size: 16),
                  onPressed: () => unawaited(createQueue(context, services)),
                ),
              ],
            ),
          ),
          _QueueMenu(services: services),
          const SizedBox(width: 4),
        ],
      ),
    );
  }
}

/// A queue chip's item count: smaller and fainter than the name, so a
/// name that ends in a number, or a playlist's title, is not read as
/// running on into it. Takes the chip's own label style, so it follows
/// the picked and unpicked colours.
class _ChipCount extends StatelessWidget {
  const _ChipCount(this.count);

  final int count;

  @override
  Widget build(BuildContext context) {
    final base = DefaultTextStyle.of(context).style;
    return Text(
      '$count',
      style: base.copyWith(
        fontSize: (base.fontSize ?? 14) * 0.8,
        color: base.color?.withValues(alpha: 0.6),
      ),
    );
  }
}

enum _QueueAction { create, rename, removeWatched, removeFailed, clear, delete }

class _QueueMenu extends StatelessWidget {
  const _QueueMenu({required this.services});

  final AppServices services;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final queue = services.queue;
    final current = queue.activeQueue;
    final rows = queue.activeItems;
    final watched = rows.where((i) => i.played).length;
    final failed = rows.where((i) => i.state == ItemState.failed).length;

    PopupMenuItem<_QueueAction> entry(
            _QueueAction value, IconData icon, String title) =>
        PopupMenuItem(
          value: value,
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(icon, size: 16),
            title: Text(title),
          ),
        );

    return PopupMenuButton<_QueueAction>(
      tooltip: l10n.queueOptions,
      icon: const Icon(Icons.more_vert, size: 18),
      onSelected: (action) {
        switch (action) {
          case _QueueAction.create:
            unawaited(createQueue(context, services));
          case _QueueAction.rename:
            unawaited(_rename(context, services, current));
          case _QueueAction.removeWatched:
            unawaited(_removeWatched(context, services));
          case _QueueAction.removeFailed:
            unawaited(_removeFailed(context, services));
          case _QueueAction.clear:
            unawaited(_clear(context, services, current));
          case _QueueAction.delete:
            unawaited(_delete(context, services, current));
        }
      },
      itemBuilder: (context) => [
        entry(_QueueAction.create, LucideIcons.listPlus, l10n.newQueue),
        entry(_QueueAction.rename, LucideIcons.pencil, l10n.renameQueue),
        // Each only when it would take something, so the menu never
        // offers a tap that does nothing.
        if (watched > 0)
          entry(_QueueAction.removeWatched, LucideIcons.listChecks,
              l10n.removeWatchedCount(watched)),
        if (failed > 0)
          entry(_QueueAction.removeFailed, LucideIcons.alertCircle,
              l10n.removeFailedCount(failed)),
        if (rows.isNotEmpty)
          entry(_QueueAction.clear, LucideIcons.listX, l10n.clearQueue),
        // The default queue is where the videos of a deleted one go, so it
        // cannot go itself.
        if (!current.isDefault)
          entry(_QueueAction.delete, LucideIcons.trash2, l10n.deleteQueue),
      ],
    );
  }
}

void _toast(BuildContext context, String message) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

/// Asks for a name and makes a queue of it, shown at once: someone who
/// has just made a queue is about to fill it. Returns it, or null when
/// the user backed out.
Future<MediaQueue?> createQueue(
  BuildContext context,
  AppServices services, {
  bool select = true,
}) async {
  final l10n = context.l10n;
  final name = await askQueueName(
    context,
    title: l10n.newQueue,
    action: l10n.create,
  );
  if (name == null) return null;
  final made = services.queue.createQueue(name);
  if (select) services.queue.selectQueue(made.id);
  return made;
}

Future<void> _rename(
  BuildContext context,
  AppServices services,
  MediaQueue queue,
) async {
  final l10n = context.l10n;
  final name = await askQueueName(
    context,
    title: l10n.renameQueueTitle,
    action: l10n.save,
    initial: l10n.queueName(queue),
  );
  if (name == null) return;
  services.queue.renameQueue(queue.id, name);
}

Future<void> _removeWatched(BuildContext context, AppServices services) async {
  final l10n = context.l10n;
  final watched = [
    for (final item in services.queue.activeItems)
      if (item.played) item.id,
  ];
  final ok = await _confirm(
    context,
    title: l10n.removeWatchedTitle,
    body: l10n.removeWatchedBody(watched.length),
    action: l10n.remove,
  );
  if (ok != true) return;
  final removed = await services.removeItems(watched);
  if (context.mounted) _toast(context, l10n.removedVideos(removed));
}

/// Unasked: a failed row has nothing downloaded to lose, and every one
/// of them is on screen with its error.
Future<void> _removeFailed(BuildContext context, AppServices services) async {
  final l10n = context.l10n;
  final removed = await services.removeItems([
    for (final item in services.queue.activeItems)
      if (item.state == ItemState.failed) item.id,
  ]);
  if (context.mounted) _toast(context, l10n.removedVideos(removed));
}

Future<void> _clear(
  BuildContext context,
  AppServices services,
  MediaQueue queue,
) async {
  final l10n = context.l10n;
  final rows = services.queue.itemsOf(queue.id);
  final ok = await _confirm(
    context,
    title: l10n.clearQueueTitle(l10n.queueName(queue)),
    body: l10n.clearQueueBody(rows.length),
    action: l10n.clearQueue,
  );
  if (ok != true) return;
  final removed = await services.removeItems(rows.map((i) => i.id));
  if (context.mounted) _toast(context, l10n.removedVideos(removed));
}

enum _DeleteChoice { keep, discard }

Future<void> _delete(
  BuildContext context,
  AppServices services,
  MediaQueue queue,
) async {
  final l10n = context.l10n;
  final count = services.queue.itemsOf(queue.id).length;
  final target = l10n.queueName(services.queue.queueById(MediaQueue.defaultId)!);
  final choice = await showDialog<_DeleteChoice>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(l10n.deleteQueueTitle(l10n.queueName(queue))),
      content: count == 0 ? null : Text(l10n.deleteQueueBody(count, target)),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        if (count == 0)
          FilledButton(
            onPressed: () => Navigator.of(context).pop(_DeleteChoice.keep),
            child: Text(l10n.delete),
          )
        else ...[
          // The destructive answer is the plain button; keeping them is
          // the one a tap in passing lands on.
          TextButton(
            onPressed: () => Navigator.of(context).pop(_DeleteChoice.discard),
            child: Text(l10n.deleteVideos),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(_DeleteChoice.keep),
            child: Text(l10n.moveVideosTo(target)),
          ),
        ],
      ],
    ),
  );
  if (choice == null) return;
  await services.deleteQueue(queue.id, keepItems: choice == _DeleteChoice.keep);
}

Future<bool?> _confirm(
  BuildContext context, {
  required String title,
  required String body,
  required String action,
}) =>
    showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(action),
          ),
        ],
      ),
    );

/// A one-field dialog for a queue's name. Null when cancelled or left
/// blank.
Future<String?> askQueueName(
  BuildContext context, {
  required String title,
  required String action,
  String? initial,
}) async {
  final name = await showDialog<String>(
    context: context,
    builder: (_) => _NameDialog(title: title, action: action, initial: initial),
  );
  final trimmed = name?.trim();
  return trimmed == null || trimmed.isEmpty ? null : trimmed;
}

class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.title, required this.action, this.initial});

  final String title;
  final String action;
  final String? initial;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _controller = TextEditingController(text: widget.initial)
    ..selection = TextSelection(
        baseOffset: 0, extentOffset: widget.initial?.length ?? 0);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() => Navigator.of(context).pop(_controller.text);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        textInputAction: TextInputAction.done,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(hintText: l10n.queueNameHint),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        ListenableBuilder(
          listenable: _controller,
          builder: (context, _) => FilledButton(
            onPressed: _controller.text.trim().isEmpty ? null : _submit,
            child: Text(widget.action),
          ),
        ),
      ],
    );
  }
}

/// Lists the queues for the user to pick one, with a last entry that
/// makes a new one. Returns the queue picked or made, or null when the
/// sheet was dismissed.
///
/// [selectedId] is ticked, as where the videos are now; [exclude] are
/// left out altogether, as where they cannot go.
Future<String?> pickQueue(
  BuildContext context,
  AppServices services, {
  required String title,
  String? selectedId,
  Set<String> exclude = const {},
  bool autoPickDefault = false,
}) async {
  final picked = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) {
      final l10n = context.l10n;
      final scheme = Theme.of(context).colorScheme;
      final queue = services.queue;
      return SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(
                    AppTheme.gutter, 0, AppTheme.gutter, 8),
                child: Text(title,
                    style: Theme.of(context).textTheme.titleMedium),
              ),
              for (final q in queue.queues)
                if (!exclude.contains(q.id))
                  ListTile(
                    key: ValueKey('pick-${q.id}'),
                    leading: Icon(
                      q.id == selectedId
                          ? LucideIcons.circleCheck
                          : LucideIcons.listMusic,
                      size: 18,
                      color: q.id == selectedId ? scheme.primary : null,
                    ),
                    title: autoPickDefault && q.isDefault
                        ? _DefaultQueueCountdown(name: l10n.queueName(q))
                        : Text(l10n.queueName(q)),
                    trailing: autoPickDefault && q.isDefault
                        ? null
                        : Text('${queue.itemsOf(q.id).length}'),
                    selected: q.id == selectedId,
                    onTap: () => Navigator.of(context).pop(q.id),
                  ),
              ListTile(
                key: const ValueKey('pick-new'),
                leading: const Icon(LucideIcons.listPlus, size: 18),
                title: Text(l10n.newQueue),
                onTap: () => Navigator.of(context).pop(_newQueue),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      );
    },
  );
  if (picked != _newQueue || !context.mounted) return picked;
  final made = await createQueue(context, services, select: false);
  return made?.id;
}

/// What [pickQueue]'s sheet returns for its "new queue" entry. Not a
/// queue id: those start with a `q`, or are `default`.
const _newQueue = '+new';

class _DefaultQueueCountdown extends StatefulWidget {
  const _DefaultQueueCountdown({required this.name});

  final String name;

  @override
  State<_DefaultQueueCountdown> createState() => _DefaultQueueCountdownState();
}

class _DefaultQueueCountdownState extends State<_DefaultQueueCountdown> {
  static const _durationSeconds = 3;
  int _remaining = _durationSeconds;
  late final Timer _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (timer.tick < _durationSeconds) {
        setState(() => _remaining = _durationSeconds - timer.tick);
        return;
      }
      timer.cancel();
      final route = ModalRoute.of(context);
      if (route == null || !route.isActive) return;
      if (route.isCurrent) {
        Navigator.of(context).pop(MediaQueue.defaultId);
      } else {
        // A second share can open a playlist prompt above this sheet.
        Navigator.of(context).removeRoute(route, MediaQueue.defaultId);
      }
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Text.rich(
    TextSpan(
      text: widget.name,
      children: [
        TextSpan(
          text: '($_remaining)',
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
      ],
    ),
  );
}
