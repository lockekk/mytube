import 'dart:io';

import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';

import '../../models/queue_item.dart';
import '../../services/core/app_services.dart';
import '../../services/storage/storage_service.dart';
import '../../services/ytdlp/ytdlp_status.dart';
import '../theme/app_theme.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  int? _mediaBytes;
  int? _orphanBytes;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  AppServices get _services => ServicesScope.of(context);

  Future<void> _refresh() async {
    final claimed = _services.queue.claimedPaths;
    final media = await StorageService.instance.mediaBytes();
    final orphans = await StorageService.instance.orphanBytes(claimed);
    if (!mounted) return;
    setState(() {
      _mediaBytes = media;
      _orphanBytes = orphans;
    });
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _runBusy(Future<String> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      _toast(await action());
    } catch (e) {
      _toast('$e');
    } finally {
      if (mounted) setState(() => _busy = false);
      await _refresh();
    }
  }

  Future<void> _updateYtdlp() => _runBusy(() async => _services.ytdlp.update());

  /// Explicit "check now": bypasses the once-a-day release throttle.
  Future<void> _checkYtdlp() => _runBusy(() async {
        await _services.ytdlp.refresh(force: true);
        final status = _services.ytdlp.value;
        if (!status.available) return status.problem ?? 'yt-dlp is unavailable.';
        return status.needsUpdate
            ? 'Update available: ${status.latest}.'
            : 'yt-dlp is up to date.';
      });

  Future<void> _clearOrphans() => _runBusy(() async {
        final freed = await StorageService.instance
            .deleteOrphans(_services.queue.claimedPaths);
        return freed == 0
            ? 'Nothing to reclaim.'
            : 'Reclaimed ${StorageService.formatBytes(freed)}.';
      });

  Future<void> _clearAll() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete all downloads?'),
        content: const Text(
          'Every downloaded file is removed. The queue itself is kept, '
          'and its entries go back to waiting so they can be fetched '
          'again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    await _runBusy(() async {
      // Stop first: deleting the file underneath a playing item leaves
      // the player holding a handle to something that no longer exists.
      await _services.player.stop();
      await _services.queue.cancelCurrent();
      final freed = await StorageService.instance.deleteAllMedia();
      await _services.queue.markAllUnfetched();
      return 'Freed ${StorageService.formatBytes(freed)}.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final services = ServicesScope.of(context);
    final settings = services.settings;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
        bottom: _busy
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(minHeight: 2),
              )
            : null,
      ),
      body: ListenableBuilder(
        listenable: settings,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            const _SectionHeader('Downloader'),
            ValueListenableBuilder<YtdlpStatus>(
              valueListenable: services.ytdlp,
              builder: (context, status, _) => _YtdlpTile(
                status: status,
                busy: _busy,
                onUpdate: _updateYtdlp,
                onCheck: _checkYtdlp,
              ),
            ),
            SwitchListTile(
              value: settings.autoUpdateYtdlp,
              onChanged: settings.setAutoUpdateYtdlp,
              title: const Text('Keep yt-dlp up to date'),
              subtitle: const Text(
                'Checks at startup and installs a newer yt-dlp when one '
                'exists. YouTube changes often, and a stale yt-dlp is the '
                'usual reason a download fails.',
              ),
            ),
            if (!Platform.isAndroid)
              const Padding(
                padding: EdgeInsets.fromLTRB(AppTheme.gutter, 0, AppTheme.gutter, 12),
                child: Text(
                  'Merging the best video and audio streams needs ffmpeg '
                  'on PATH. Without it, downloads fall back to the best '
                  'single pre-merged file.',
                  style: TextStyle(fontSize: 12),
                ),
              ),

            const _SectionHeader('Playback'),
            SwitchListTile(
              value: settings.keepScreenOnForVideo,
              onChanged: settings.setKeepScreenOnForVideo,
              title: const Text('Keep the screen on for video'),
              subtitle: const Text(
                'Audio-only playback always lets the screen sleep.',
              ),
            ),
            SwitchListTile(
              value: settings.autoPlayNext,
              onChanged: settings.setAutoPlayNext,
              title: const Text('Play the next item automatically'),
            ),
            SwitchListTile(
              value: settings.resumeLastPlayed,
              onChanged: (value) => settings.setResumeLastPlayed(value),
              title: const Text('Pick up where you left off'),
              subtitle: const Text(
                'Reopens on the last item you played, at the position it '
                'reached. It waits for you rather than starting itself.',
              ),
            ),
            ListTile(
              title: const Text('Default mode for shared links'),
              subtitle: Text(
                settings.defaultMode == PlaybackMode.audio
                    ? 'Audio only — smaller downloads'
                    : 'Video',
              ),
              trailing: SegmentedButton<PlaybackMode>(
                showSelectedIcon: false,
                style: const ButtonStyle(visualDensity: VisualDensity.compact),
                segments: const [
                  ButtonSegment(
                    value: PlaybackMode.video,
                    icon: Icon(LucideIcons.video, size: 16),
                  ),
                  ButtonSegment(
                    value: PlaybackMode.audio,
                    icon: Icon(LucideIcons.music, size: 16),
                  ),
                ],
                selected: {settings.defaultMode},
                onSelectionChanged: (s) => settings.setDefaultMode(s.first),
              ),
            ),

            const _SectionHeader('Storage'),
            ListTile(
              leading: const Icon(LucideIcons.hardDrive, size: 18),
              title: const Text('Downloaded media'),
              subtitle: Text(
                _mediaBytes == null
                    ? 'Measuring…'
                    : StorageService.formatBytes(_mediaBytes!),
              ),
              trailing: IconButton(
                tooltip: 'Recalculate',
                onPressed: _refresh,
                icon: const Icon(LucideIcons.refreshCw, size: 16),
              ),
            ),
            ListTile(
              leading: const Icon(LucideIcons.folderOpen, size: 18),
              title: const Text('Clear leftovers'),
              subtitle: Text(
                _orphanBytes == null
                    ? '—'
                    : '${StorageService.formatBytes(_orphanBytes!)} in files '
                        'no queue entry points at',
              ),
              trailing: TextButton(
                onPressed: _busy ? null : _clearOrphans,
                child: const Text('Clear'),
              ),
            ),
            ListTile(
              leading: Icon(
                LucideIcons.trash2,
                size: 18,
                color: Theme.of(context).colorScheme.error,
              ),
              title: const Text('Delete all downloads'),
              subtitle: const Text('Keeps the queue; re-downloads on demand.'),
              trailing: TextButton(
                onPressed: _busy ? null : _clearAll,
                child: Text(
                  'Delete',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

}

/// yt-dlp's version, whether it is current, and the one-tap update.
class _YtdlpTile extends StatelessWidget {
  const _YtdlpTile({
    required this.status,
    required this.busy,
    required this.onUpdate,
    required this.onCheck,
  });

  final YtdlpStatus status;
  final bool busy;
  final VoidCallback onUpdate;
  final VoidCallback onCheck;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    final (IconData icon, Color colour) = switch (status) {
      YtdlpStatus(available: false) => (LucideIcons.alertCircle, scheme.error),
      YtdlpStatus(needsUpdate: true) => (LucideIcons.download, scheme.tertiary),
      _ => (LucideIcons.checkCircle, scheme.tertiary),
    };

    return ListTile(
      leading: Icon(icon, size: 18, color: colour),
      title: const Text('yt-dlp'),
      subtitle: Text(_detail()),
      trailing: busy
          ? const SizedBox(
              width: 18, height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          // Updating is the useful action when there is something newer,
          // or when yt-dlp is missing entirely. Otherwise the only thing
          // left to offer is re-checking.
          : (status.needsUpdate || !status.available)
              ? FilledButton(
                  onPressed: onUpdate,
                  child: Text(status.available ? 'Update' : 'Install'),
                )
              : TextButton(onPressed: onCheck, child: const Text('Check')),
    );
  }

  String _detail() {
    if (!status.available) {
      return status.problem ?? 'Not available';
    }
    final installed = status.installed ?? 'unknown version';
    if (status.outdated) {
      return '$installed — ${status.latest} is available';
    }
    // Never pair an unknown version with "up to date": the app has not
    // checked anything, it simply has nothing to compare.
    if (status.versionUnknown) {
      return status.latest == null
          ? installed
          : '$installed — ${status.latest} can be installed';
    }
    return status.latest == null ? installed : '$installed (up to date)';
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(AppTheme.gutter, 20, AppTheme.gutter, 6),
      child: Text(
        title.toUpperCase(),
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              letterSpacing: 1.0,
              fontWeight: FontWeight.w700,
              color: Theme.of(context).colorScheme.primary,
            ),
      ),
    );
  }
}
