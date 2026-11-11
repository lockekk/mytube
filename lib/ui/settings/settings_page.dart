import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../l10n/l10n.dart';
import '../../services/core/app_services.dart';
import '../../services/core/debug_logger.dart';
import '../../services/core/network_policy.dart';
import '../../services/core/settings_service.dart';
import '../../services/playback/dnd.dart';
import '../../services/playback/paired_devices.dart';
import '../../services/storage/storage_service.dart';
import '../../services/ytdlp/ytdlp_errors.dart';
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
  bool _busy = false;

  /// Whether this phone can be put into Do Not Disturb by the app.
  /// False until the platform has answered, so the rows never flash up
  /// and vanish.
  bool _dndSupported = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
    unawaited(Dnd.supported().then((supported) {
      if (mounted && supported) setState(() => _dndSupported = true);
    }));
  }

  /// Switches one of the Do Not Disturb settings, sending the user to
  /// give the access first if turning it on needs that. Left off when
  /// they come back without having given it: a switch that says on and
  /// does nothing is worse than one that will not move.
  Future<void> _setDnd(Future<void> Function(bool) set, bool value) async {
    if (value && !await Dnd.ensureAccess()) {
      _toast(L10n.current.dndAccessRefused);
      return;
    }
    await set(value);
  }

  AppServices get _services => ServicesScope.of(context);

  Future<void> _refresh() async {
    final media = await StorageService.instance.mediaBytes();
    if (!mounted) return;
    setState(() => _mediaBytes = media);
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
      _toast(briefError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
      await _refresh();
    }
  }

  /// Says what is installed now when the update changed it, or that it is
  /// up to date. Anything else passes on the backend's own line, in
  /// English, since only it knows why nothing changed: no build for this
  /// platform, or an update held back until the running download ends.
  Future<void> _updateYtdlp() {
    final l10n = context.l10n;
    return _runBusy(() async {
      final before = _services.ytdlp.value.installed;
      final message = await _services.ytdlp.update();
      final status = _services.ytdlp.value;
      final installed = status.installed;
      if (!status.available) return status.problem ?? l10n.ytdlpUnavailable;
      if (installed == null) return message;
      if (installed != before) return l10n.ytdlpInstalledVersion(installed);
      return status.needsUpdate ? message : l10n.ytdlpUpToDate;
    });
  }

  /// Explicit "check now": bypasses the once-a-day release throttle.
  Future<void> _checkYtdlp() {
    final l10n = context.l10n;
    return _runBusy(() async {
      await _services.ytdlp.refresh(force: true);
      final status = _services.ytdlp.value;
      if (!status.available) return status.problem ?? l10n.ytdlpUnavailable;
      return status.needsUpdate
          ? l10n.ytdlpUpdateAvailable('${status.latest}')
          : l10n.ytdlpUpToDate;
    });
  }

  Future<void> _clearAll() async {
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.deleteEverythingTitle),
        content: Text(l10n.deleteEverythingBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.delete),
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
      // The queue before the files: emptied, it has nothing left to start
      // downloading into the folder being wiped.
      await _services.queue.clearAll();
      final freed = await StorageService.instance.deleteAllMedia();
      return l10n.freedBytes(StorageService.formatBytes(freed));
    });
  }

  /// What the row says without being opened.
  static String _blockedSummary(
    AppLocalizations l10n,
    SettingsService settings,
  ) {
    final blocked = settings.audioDevicesBlocked;
    if (blocked.isEmpty) return l10n.noneBlocked;
    return l10n.blockedDevices(blocked.join(', '));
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
          final l10n = context.l10n;
          return AlertDialog(
            title: Text(l10n.bluetoothDevices),
            content: SizedBox(
              width: double.maxFinite,
              child: devices.isEmpty
                  ? Text(_emptyMessage(l10n, paired))
                  : ListView(
                      shrinkWrap: true,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                          child: Text(l10n.bluetoothExplainer),
                        ),
                        for (final device in devices)
                          CheckboxListTile(
                            dense: true,
                            value: settings.audioDevicesBlocked
                                .contains(device.name),
                            title: Text(device.name),
                            subtitle: Text(device.kind.label),
                            onChanged: (value) async {
                              await settings.setAudioDeviceBlocked(
                                  device.name, value ?? false);
                              _services.player.blockChanged();
                            },
                          ),
                      ],
                    ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(l10n.done),
              ),
            ],
          );
        },
      ),
    );
  }

  static String _emptyMessage(
    AppLocalizations l10n,
    List<PairedDevice>? paired,
  ) =>
      paired == null ? l10n.bluetoothListUnreadable : l10n.bluetoothNonePaired;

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
    final l10n = context.l10n;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.settings),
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
            _SectionHeader(l10n.sectionDownloader),
            ValueListenableBuilder<YtdlpStatus>(
              valueListenable: services.ytdlp,
              builder: (context, status, _) => _YtdlpTile(
                status: status,
                busy: _busy,
                onUpdate: _updateYtdlp,
                onCheck: _checkYtdlp,
              ),
            ),
            ListTile(title: Text(l10n.download)),
            ..._downloadTier(DownloadNetwork.wifi, settings),
            if (NetworkStatus.hasCellular)
              ..._downloadTier(DownloadNetwork.cellular, settings),
            _SettingSwitch(
              value: settings.autoUpdateYtdlp,
              onChanged: settings.setAutoUpdateYtdlp,
              title: l10n.keepYtdlpUpdated,
            ),

            _SectionHeader(l10n.sectionPlayback),
            ListTile(title: Text(l10n.streamWhileDownloading)),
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
              title: l10n.playSharedRightAway,
            ),
            _SettingSwitch(
              value: settings.keepScreenOnForVideo,
              onChanged: settings.setKeepScreenOnForVideo,
              title: l10n.keepScreenOn,
            ),
            _SettingSwitch(
              value: settings.autoPlayNext,
              onChanged: settings.setAutoPlayNext,
              title: l10n.playNextAutomatically,
            ),
            _SettingSwitch(
              value: settings.resumeLastPlayed,
              onChanged: settings.setResumeLastPlayed,
              title: l10n.rememberPosition,
            ),

            ListTile(
              title: Text(l10n.bluetoothDevices),
              subtitle: Text(_blockedSummary(l10n, settings)),
              trailing: const Icon(LucideIcons.chevronRight, size: 18),
              onTap: _pickBlockedDevices,
            ),

            if (_dndSupported) ...[
              _SectionHeader(l10n.sectionDoNotDisturb),
              _SettingSwitch(
                value: settings.dndOnSleepTimer,
                onChanged: (v) => _setDnd(settings.setDndOnSleepTimer, v),
                title: l10n.dndOnSleepTimer,
              ),
              _SettingSwitch(
                value: settings.dndOnScreenOffPlayback,
                onChanged: (v) =>
                    _setDnd(settings.setDndOnScreenOffPlayback, v),
                title: l10n.dndOnScreenOffPlayback,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                    AppTheme.gutter, 0, AppTheme.gutter, 8),
                child: Text(
                  l10n.dndExplained,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                ),
              ),
            ],

            _SectionHeader(l10n.sectionAppearance),
            ListTile(title: Text(l10n.theme)),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  AppTheme.gutter, 0, AppTheme.gutter, 8),
              child: SegmentedButton<ThemeMode>(
                showSelectedIcon: false,
                style: _segmentedStyle,
                segments: [
                  ButtonSegment(
                    value: ThemeMode.system,
                    label: Text(l10n.followSystem),
                    icon: const Icon(LucideIcons.smartphone, size: 15),
                  ),
                  ButtonSegment(
                    value: ThemeMode.light,
                    label: Text(l10n.themeLight),
                    icon: const Icon(LucideIcons.sun, size: 15),
                  ),
                  ButtonSegment(
                    value: ThemeMode.dark,
                    label: Text(l10n.themeDark),
                    icon: const Icon(LucideIcons.moon, size: 15),
                  ),
                ],
                selected: {settings.themeMode},
                onSelectionChanged: (s) => settings.setThemeMode(s.first),
              ),
            ),
            ListTile(title: Text(l10n.language)),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  AppTheme.gutter, 0, AppTheme.gutter, 8),
              child: SegmentedButton<AppLanguage>(
                showSelectedIcon: false,
                style: _segmentedStyle,
                // Each language in its own words, so it can be found by
                // someone who cannot read the one showing.
                segments: [
                  ButtonSegment(
                    value: AppLanguage.system,
                    label: Text(l10n.followSystem),
                  ),
                  const ButtonSegment(
                    value: AppLanguage.english,
                    label: Text('English'),
                  ),
                  const ButtonSegment(
                    value: AppLanguage.chinese,
                    label: Text('中文'),
                  ),
                ],
                selected: {settings.language},
                onSelectionChanged: (s) => settings.setLanguage(s.first),
              ),
            ),
            if (sleepTimerSupported)
              _SettingSwitch(
                value: settings.darkOnSleepTimer,
                onChanged: settings.setDarkOnSleepTimer,
                title: l10n.darkOnSleepTimer,
              ),

            _SectionHeader(l10n.sectionStorage),
            // One way to get the space back, and it takes everything. A
            // separate sweep for leftovers and a recalculate button asked
            // people to understand the difference; what they want is the
            // number, and a way to make it zero.
            ListTile(
              leading: const Icon(LucideIcons.hardDrive, size: 18),
              title: Text(l10n.downloadedMedia),
              subtitle: Text(
                _mediaBytes == null
                    ? l10n.measuring
                    : StorageService.formatBytes(_mediaBytes!),
              ),
              trailing: TextButton(
                onPressed: _busy ? null : _clearAll,
                child: Text(
                  l10n.deleteAll,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ),

            _SectionHeader(l10n.sectionAbout),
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
    final l10n = context.l10n;

    final (IconData icon, Color colour) = switch (status) {
      YtdlpStatus(available: false) => (LucideIcons.alertCircle, scheme.error),
      YtdlpStatus(needsUpdate: true) => (LucideIcons.download, scheme.tertiary),
      _ => (LucideIcons.checkCircle, scheme.tertiary),
    };

    return ListTile(
      leading: Icon(icon, size: 18, color: colour),
      title: const Text('yt-dlp'),
      subtitle: Text(_detail(l10n)),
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
                  child: Text(status.available ? l10n.update : l10n.install),
                )
              : TextButton(onPressed: onCheck, child: Text(l10n.check)),
    );
  }

  String _detail(AppLocalizations l10n) {
    if (!status.available) {
      return status.problem ?? l10n.notAvailable;
    }
    final installed = status.installed ?? l10n.unknownVersion;
    final latest = status.latest;
    if (status.outdated) {
      return l10n.ytdlpOutdated(installed, '$latest');
    }
    // Never pair an unknown version with "up to date": the app has not
    // checked anything, it simply has nothing to compare.
    if (status.versionUnknown) {
      return latest == null
          ? installed
          : l10n.ytdlpInstallable(installed, latest);
    }
    return latest == null ? installed : l10n.ytdlpCurrent(installed);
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
  });

  final bool value;
  final ValueChanged<bool> onChanged;
  final String title;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      title: Text(title),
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
  static const _support = 'https://ko-fi.com/lockekk';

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

  Future<void> _open(String url) async {
    final opened = await launchUrl(
      Uri.parse(url),
      mode: LaunchMode.externalApplication,
    );
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.couldNotOpenBrowser)),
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
          subtitle: Text(
            _version == null ? '—' : context.l10n.versionLabel(_version!),
          ),
        ),
        ListTile(
          leading: const Icon(LucideIcons.codeXml, size: 18),
          title: Text(context.l10n.sourceCode),
          subtitle: const Text(_repo),
          trailing: const Icon(LucideIcons.externalLink, size: 16),
          onTap: () => _open(_repo),
        ),
        ListTile(
          leading: const Icon(LucideIcons.coffee, size: 18),
          title: Text(context.l10n.supportMyTube),
          subtitle: const Text('ko-fi.com/lockekk'),
          trailing: const Icon(LucideIcons.externalLink, size: 16),
          onTap: () => _open(_support),
        ),
      ],
    );
  }
}
