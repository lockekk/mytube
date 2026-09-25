import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../services/core/app_services.dart';
import '../../services/core/debug_logger.dart';
import '../../services/core/network_policy.dart';
import '../../services/core/settings_service.dart';
import '../../services/playback/paired_devices.dart';
import '../../services/storage/storage_service.dart';
import '../../services/ytdlp/ytdlp_status.dart';
import '../player/sleep_timer_sheet.dart';
import '../theme/app_theme.dart';

/// Segmented buttons default to a 48dp tap target with wide padding,
/// which turns a two-icon toggle into something the size of a button
/// bar. This trims it to sit inside a list row without dominating it.
const _segmentedStyle = ButtonStyle(
  visualDensity: VisualDensity.compact,
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 10)),
  minimumSize: WidgetStatePropertyAll(Size(0, 32)),
);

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
        title: const Text('Delete everything?'),
        content: const Text(
          'Every downloaded file is removed and the queue is emptied. '
          'This cannot be undone.',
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
      // Unload, not just stop: pausing keeps mpv's handle on the file, and
      // an unlinked file that something still holds open goes on taking up
      // the disk it was deleted to free.
      await _services.player.unload();
      await _services.queue.cancelCurrent();
      final freed = await StorageService.instance.deleteAllMedia();
      await _services.queue.clearAll();
      return 'Freed ${StorageService.formatBytes(freed)}.';
    });
  }

  /// What the row says without being opened.
  static String _blockedSummary(SettingsService settings) {
    final blocked = settings.audioDevicesBlocked;
    if (blocked.isEmpty) {
      return 'A car stereo presses play the moment it connects. Pick the '
          'ones that must not start playback on their own.';
    }
    return 'Not allowed to start playback: ${blocked.join(', ')}';
  }

  Future<void> _pickBlockedDevices() async {
    // Two sources, because neither is enough on its own. The paired list
    // is the only place a device that is switched off exists — the car
    // someone is deciding about while sitting at home — but it costs a
    // permission that can be refused. What the app has watched connect
    // costs nothing and covers the refusal.
    await _services.player.refreshAudioDevices();
    final paired = await PairedDevices.list();
    if (!mounted) return;
    final settings = _services.settings;
    await showDialog<void>(
      context: context,
      builder: (context) => ListenableBuilder(
        listenable: settings,
        builder: (context, _) {
          final devices = PairedDevices.merge(
            paired: paired,
            seen: settings.audioDevicesSeen,
            blocked: settings.audioDevicesBlocked,
          );
          return AlertDialog(
            title: const Text('Bluetooth devices'),
            content: SizedBox(
              width: double.maxFinite,
              child: devices.isEmpty
                  ? Text(_emptyMessage(paired))
                  : ListView(
                      shrinkWrap: true,
                      children: [
                        const Padding(
                          padding: EdgeInsets.fromLTRB(8, 0, 8, 8),
                          child: Text(
                            'A ticked device may not start playback when it '
                            'connects. It can still control what is already '
                            'playing.',
                          ),
                        ),
                        for (final device in devices)
                          CheckboxListTile(
                            dense: true,
                            value: settings.audioDevicesBlocked
                                .contains(device.name),
                            title: Text(device.name),
                            subtitle: Text(device.kind.label),
                            onChanged: (value) => settings
                                .setAudioDeviceBlocked(
                                    device.name, value ?? false),
                          ),
                      ],
                    ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Done'),
              ),
            ],
          );
        },
      ),
    );
  }

  static String _emptyMessage(List<PairedDevice>? paired) => paired == null
      ? 'MyTube could not read the paired list, so it can only offer '
          'devices it has seen. Connect the device once with MyTube '
          'running and it will appear here.'
      : 'No Bluetooth audio devices are paired with this phone.';

  /// The download tier for one connection.
  ///
  /// Full width under its heading rather than squeezed in as a trailing
  /// control: four choices do not fit beside a label, and the
  /// resolutions name themselves better than any icon can. Audio-only
  /// belongs on this list and not in a control of its own — it is the
  /// smallest option, and split out it was simply never found.
  ///
  /// The heading appears only where there is more than one connection to
  /// tell apart. A desktop has no cellular radio, and "On Wi-Fi" over
  /// the single control it does have reads like a setting that has been
  /// cut in half.
  List<Widget> _downloadTier(
    DownloadNetwork network,
    SettingsService settings,
  ) =>
      [
        if (NetworkStatus.hasCellular)
          Padding(
            padding: const EdgeInsets.fromLTRB(AppTheme.gutter, 4, 0, 6),
            child: Text(
              network.label,
              style: Theme.of(context).textTheme.labelLarge,
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
              AppTheme.gutter, 0, AppTheme.gutter, 8),
          child: SegmentedButton<DownloadChoice>(
            showSelectedIcon: false,
            style: _segmentedStyle,
            segments: [
              for (final choice in DownloadChoice.values)
                ButtonSegment(value: choice, label: Text(choice.label)),
            ],
            selected: {settings.downloadChoiceOn(network)},
            onSelectionChanged: (s) =>
                settings.setDownloadChoice(network, s.first),
          ),
        ),
      ];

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
            ListTile(
              title: const Text('Download'),
              subtitle: NetworkStatus.hasCellular
                  ? const Text(
                      'One answer per connection. Mobile data starts at '
                      'sound only — a picture is roughly ten times the '
                      'bytes — and either can be changed here.',
                    )
                  : null,
              isThreeLine: NetworkStatus.hasCellular,
            ),
            ..._downloadTier(DownloadNetwork.wifi, settings),
            if (NetworkStatus.hasCellular)
              ..._downloadTier(DownloadNetwork.cellular, settings),
            _SettingSwitch(
              value: settings.autoUpdateYtdlp,
              onChanged: settings.setAutoUpdateYtdlp,
              title: 'Keep yt-dlp up to date',
            ),

            const _SectionHeader('Playback'),
            const ListTile(
              title: Text('Stream while downloading'),
              subtitle: Text(
                'Start watching in a second or two instead of waiting for '
                'the download to finish. Uses extra data while it runs — '
                'the offline copy is still saved either way.',
              ),
              isThreeLine: true,
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  AppTheme.gutter, 0, AppTheme.gutter, 8),
              child: SegmentedButton<StreamPolicy>(
                showSelectedIcon: false,
                style: _segmentedStyle,
                segments: [
                  for (final policy in StreamPolicy.values)
                    ButtonSegment(value: policy, label: Text(policy.label)),
                ],
                selected: {settings.streamWhileDownloading},
                onSelectionChanged: (s) =>
                    settings.setStreamWhileDownloading(s.first),
              ),
            ),
            _SettingSwitch(
              value: settings.autoPlayOnAdd,
              onChanged: settings.setAutoPlayOnAdd,
              title: 'Play shared links right away',
              subtitle: 'With nothing playing, a link you add starts on its '
                  'own. If something is already playing, it just downloads '
                  'and waits its turn.',
            ),
            _SettingSwitch(
              value: settings.keepScreenOnForVideo,
              onChanged: settings.setKeepScreenOnForVideo,
              title: 'Keep the screen on for video',
            ),
            _SettingSwitch(
              value: settings.autoPlayNext,
              onChanged: settings.setAutoPlayNext,
              title: 'Play the next item automatically',
            ),
            _SettingSwitch(
              value: settings.resumeLastPlayed,
              onChanged: settings.setResumeLastPlayed,
              title: 'Remember playback position',
            ),
            _SettingSwitch(
              value: settings.normalizeLoudness,
              onChanged: settings.setNormalizeLoudness,
              title: 'Match YouTube\u2019s volume',
              subtitle: 'YouTube evens out how loud videos are and serves '
                  'the original file anyway, so quiet ones play well below '
                  'the site unless this does the same.',
            ),

            ListTile(
              title: const Text('Bluetooth devices'),
              subtitle: Text(_blockedSummary(settings)),
              isThreeLine: true,
              trailing: const Icon(LucideIcons.chevronRight, size: 18),
              onTap: _pickBlockedDevices,
            ),

            const _SectionHeader('Appearance'),
            const ListTile(title: Text('Theme')),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  AppTheme.gutter, 0, AppTheme.gutter, 8),
              child: SegmentedButton<ThemeMode>(
                showSelectedIcon: false,
                style: _segmentedStyle,
                segments: const [
                  ButtonSegment(
                    value: ThemeMode.system,
                    label: Text('System'),
                    icon: Icon(LucideIcons.smartphone, size: 15),
                  ),
                  ButtonSegment(
                    value: ThemeMode.light,
                    label: Text('Light'),
                    icon: Icon(LucideIcons.sun, size: 15),
                  ),
                  ButtonSegment(
                    value: ThemeMode.dark,
                    label: Text('Dark'),
                    icon: Icon(LucideIcons.moon, size: 15),
                  ),
                ],
                selected: {settings.themeMode},
                onSelectionChanged: (s) => settings.setThemeMode(s.first),
              ),
            ),
            if (sleepTimerSupported)
              _SettingSwitch(
                value: settings.darkOnSleepTimer,
                onChanged: settings.setDarkOnSleepTimer,
                title: 'Go dark when the sleep timer starts',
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
              subtitle: Text(_orphanBytes == null
                  ? '—'
                  : StorageService.formatBytes(_orphanBytes!)),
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
              title: const Text('Delete downloads and queue'),
              trailing: TextButton(
                onPressed: _busy ? null : _clearAll,
                child: Text(
                  'Delete',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ),

            const _SectionHeader('About'),
            const _AboutFooter(),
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


/// A settings row with a switch.
///
/// Material 3's Switch is a 52x32 track with a thumb to match, which
/// reads as heavy once several stack up in one list. Scaled down it
/// still looks like the platform control without dominating the row.
class _SettingSwitch extends StatelessWidget {
  const _SettingSwitch({
    required this.value,
    required this.onChanged,
    required this.title,
    this.subtitle,
  });

  final bool value;
  final ValueChanged<bool> onChanged;
  final String title;

  /// Optional line under the title, for a switch whose name cannot
  /// carry the whole rule on its own.
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      title: Text(title),
      subtitle: subtitle == null ? null : Text(subtitle!),
      isThreeLine: subtitle != null,
      // The whole row toggles, as SwitchListTile did.
      onTap: () => onChanged(!value),
      trailing: Transform.scale(
        scale: 0.8,
        child: Switch(
          value: value,
          onChanged: onChanged,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      ),
    );
  }
}

/// The app's own version and where it comes from.
///
/// The version is read from the installed package rather than written
/// down here: a constant in the source would be one more thing to
/// remember at release time, and would be wrong the first time anybody
/// forgot.
class _AboutFooter extends StatefulWidget {
  const _AboutFooter();

  @override
  State<_AboutFooter> createState() => _AboutFooterState();
}

class _AboutFooterState extends State<_AboutFooter> {
  static const _repo = 'https://github.com/lockekk/mytube';

  String? _version;

  @override
  void initState() {
    super.initState();
    unawaited(_readVersion());
  }

  Future<void> _readVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (!mounted) return;
      setState(() => _version = '${info.version} (${info.buildNumber})');
    } catch (e) {
      DebugLogger.log('Settings', 'could not read the app version: $e');
    }
  }

  Future<void> _openRepo() async {
    final opened = await launchUrl(
      Uri.parse(_repo),
      mode: LaunchMode.externalApplication,
    );
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open the browser.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(
          leading: const Icon(LucideIcons.info, size: 18),
          title: const Text('MyTube'),
          // Dash until it arrives, rather than a blank that reads as a
          // missing value: the lookup is a platform call and takes a
          // frame or two.
          subtitle: Text(_version == null ? '—' : 'Version $_version'),
        ),
        ListTile(
          leading: const Icon(LucideIcons.github, size: 18),
          title: const Text('Source code'),
          subtitle: const Text(_repo),
          trailing: const Icon(LucideIcons.externalLink, size: 16),
          onTap: _openRepo,
        ),
      ],
    );
  }
}
