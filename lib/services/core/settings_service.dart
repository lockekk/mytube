import 'dart:io';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../l10n/l10n.dart';
import '../../models/queue_item.dart';
import '../ytdlp/ytdlp_backend.dart';
import 'network_policy.dart';

/// How much of a video to fetch.
///
/// Underneath there are two things being said — a picture quality and a
/// playback mode — but that split is an implementation detail. To
/// someone choosing, "audio only" is simply the smallest option on the
/// same list, and offering it as a separate unlabelled control meant it
/// went unfound.
///
/// One of these is kept per [DownloadNetwork]: the right answer on Wi-Fi
/// and the right answer on a monthly allowance are rarely the same one.
enum DownloadChoice {
  best(quality: DownloadQuality.best),
  p720(quality: DownloadQuality.small),
  p360(quality: DownloadQuality.smallest),

  /// No picture at all, so no quality to pick for one.
  audioOnly(quality: null);

  const DownloadChoice({required this.quality});

  /// Short name for a segmented button.
  String get label => switch (this) {
        best => L10n.current.downloadBest,
        p720 => '720p',
        p360 => '360p',
        audioOnly => L10n.current.audioOnly,
      };

  /// The picture quality this implies, or null when there is no picture.
  final DownloadQuality? quality;

  /// True when this choice means sound alone.
  bool get isAudioOnly => quality == null;

  /// How an item fetched under this choice is played.
  PlaybackMode get mode =>
      isAudioOnly ? PlaybackMode.audio : PlaybackMode.video;

  /// The tier to hand the backend, which wants one whatever the mode.
  ///
  /// Audio-only names no quality — there is no picture for one to
  /// describe — but the tiers order audio formats too, so something has
  /// to be passed. Best: sound already runs at a tenth of what a picture
  /// costs, and shaving a further few megabytes off it is not the saving
  /// anyone picked "audio only" for.
  DownloadQuality get effectiveQuality => quality ?? DownloadQuality.best;

  /// Stored in preferences, so the name is part of the file format.
  static DownloadChoice fromName(String? name) => values.firstWhere(
        (c) => c.name == name,
        orElse: () => DownloadChoice.best,
      );

  /// Folds the pair of preferences an older version kept into the one
  /// choice this one stores. Read once, when those keys are retired.
  static DownloadChoice from(DownloadQuality quality, PlaybackMode mode) =>
      mode == PlaybackMode.audio
          ? DownloadChoice.audioOnly
          : values.firstWhere(
              (c) => c.quality == quality,
              orElse: () => DownloadChoice.best,
            );
}

/// User preferences, persisted as they change.
class SettingsService extends ChangeNotifier {
  SettingsService._();
  static final instance = SettingsService._();

  static const _kKeepScreenOn = 'keepScreenOnForVideo';
  // Retired. Between them these two held the one download choice that
  // applied to every connection; they are read once by [load] so a
  // choice already made is not lost, and never written again.
  static const _kDefaultMode = 'defaultMode';
  static const _kSleepMinutes = 'sleepTimerMinutes';
  static const _kSleepPresets = 'sleepTimerPresets';
  // Version-2 keys. The originals held a value for every user, written
  // whenever either divider was dragged, so nothing would ever have
  // fallen back to the video's own shape. Reading new keys retires those
  // once, and the next drag is remembered under these.
  static const _kSplitStacked = 'splitStacked2';
  static const _kSplitSideBySide = 'splitSideBySide2';
  static const _kResumeLast = 'resumeLastPlayed';
  static const _kDownloadQuality = 'downloadQuality';
  // One download choice per connection. See [downloadChoiceOn].
  static const _kDownloadWifi = 'downloadChoiceWifi';
  static const _kDownloadCellular = 'downloadChoiceCellular';
  static const _kLastPlayedId = 'lastPlayedId';
  static const _kLastPlayedFinished = 'lastPlayedFinished';
  static const _kAutoPlayNext = 'autoPlayNext';
  static const _kAutoUpdateYtdlp = 'autoUpdateYtdlp';
  static const _kThemeMode = 'themeMode';
  static const _kLanguage = 'language';
  static const _kDarkOnSleepTimer = 'darkOnSleepTimer';
  static const _kStreamWhileDownloading = 'streamWhileDownloading';
  static const _kAutoPlayOnAdd = 'autoPlayOnAdd';
  static const _kNormalizeLoudness = 'normalizeLoudness';
  static const _kPreferH264 = 'preferH264';
  // Version-2 keys. The originals held `kind:name`, which listed one
  // headset three times over — it is an A2DP sink and an SCO pair — and
  // meant blocking one connection of a device left the others free.
  // Names are what the person ticking the box is choosing between.
  static const _kDevicesSeen = 'audioDevicesSeen2';
  static const _kDevicesBlocked = 'audioDevicesBlocked2';

  SharedPreferences? _prefs;

  bool _keepScreenOnForVideo = true;
  int _sleepTimerMinutes = 30;
  List<int> _sleepTimerPresets = List.of(defaultSleepPresets);
  double? _splitStacked;
  double? _splitSideBySide;
  bool _resumeLastPlayed = true;
  DownloadChoice _downloadWifi = DownloadChoice.best;
  DownloadChoice _downloadCellular = DownloadChoice.audioOnly;
  String? _lastPlayedId;
  bool _lastPlayedFinished = false;
  bool _autoPlayNext = true;
  bool _autoUpdateYtdlp = true;
  ThemeMode _themeMode = ThemeMode.system;
  AppLanguage _language = AppLanguage.system;
  bool _darkOnSleepTimer = true;
  StreamPolicy _streamWhileDownloading = StreamPolicy.wifiOnly;
  bool _autoPlayOnAdd = true;
  bool _normalizeLoudness = true;
  bool _preferH264 = _preferH264ByDefault;
  List<String> _audioDevicesSeen = const [];
  Set<String> _audioDevicesBlocked = const {};

  /// Hold the screen awake while a video is playing.
  bool get keepScreenOnForVideo => _keepScreenOnForVideo;

  /// Last duration chosen in the sleep-timer sheet.
  int get sleepTimerMinutes => _sleepTimerMinutes;

  /// The four durations offered in the sleep-timer sheet, in minutes.
  ///
  /// Four because they sit in one row on a phone without wrapping, and
  /// editable because a good bedtime is personal — the useful spread
  /// for someone who falls asleep in 20 minutes is not the one for
  /// someone who wants a film to finish.
  List<int> get sleepTimerPresets => List.unmodifiable(_sleepTimerPresets);

  /// Shipped defaults, and what [resetSleepTimerPresets] returns to.
  static const defaultSleepPresets = [15, 30, 60, 90];

  /// Bounds for an edited preset.
  static const minSleepPreset = 1;
  static const maxSleepPreset = 90;

  /// Share of the screen the player gets when it sits *above* the
  /// queue, and when it sits *beside* it. Two values, because a split
  /// that reads well stacked in portrait is not the one that reads well
  /// as two columns.
  ///
  /// Null until the user drags a divider. Until then the split is the
  /// video's to decide — the pane is made the size the picture actually
  /// needs — and a fixed number here would only override that with a
  /// guess.
  double? get splitStacked => _splitStacked;
  double? get splitSideBySide => _splitSideBySide;

  /// How much to spend on a download over [network]: everything YouTube
  /// offers, or a smaller file, or no picture at all.
  ///
  /// Wi-Fi defaults to Best — the app exists to watch things offline,
  /// and quietly handing someone a worse copy than they asked for is the
  /// wrong default to pick on their behalf when the bytes are free.
  ///
  /// Mobile data defaults to audio only. The same reasoning points the
  /// other way there: a picture is roughly ten times the bytes of the
  /// sound it carries, and spending somebody's allowance on it without
  /// being asked is the one mistake here that costs real money. Anyone
  /// who wants the picture on the move can say so, once.
  DownloadChoice downloadChoiceOn(DownloadNetwork network) =>
      switch (network) {
        DownloadNetwork.wifi => _downloadWifi,
        DownloadNetwork.cellular => _downloadCellular,
      };

  /// Reopen on whatever was playing last, at the position it reached.
  ///
  /// On by default: the app exists to be closed and come back to, and a
  /// long talk is the normal case rather than the exception.
  bool get resumeLastPlayed => _resumeLastPlayed;

  /// Queue id of the last item played, or null if there is none. Kept
  /// even when [resumeLastPlayed] is off, so turning it back on does
  /// not need something to be played first.
  String? get lastPlayedId => _lastPlayedId;

  /// Whether [lastPlayedId] played to its end with nothing after it.
  /// See [PlayerService.ended].
  bool get lastPlayedFinished => _lastPlayedFinished;

  bool get autoPlayNext => _autoPlayNext;

  /// Install a newer yt-dlp at startup when one exists. On by
  /// default: a stale yt-dlp is the usual cause of a failed
  /// download, and it updates independently of the app.
  bool get autoUpdateYtdlp => _autoUpdateYtdlp;

  /// Light, dark, or whatever the phone is set to.
  ///
  /// The system by default: someone who keeps their phone on a schedule,
  /// or on dark all day, has already said what they want, and an app
  /// that ignores it is the odd one out. Either theme can still be
  /// pinned here for the app alone.
  ThemeMode get themeMode => _themeMode;

  /// The app's language: the phone's by default, or one picked here.
  AppLanguage get language => _language;

  /// Drop into the dark theme when a sleep timer starts.
  ///
  /// Setting a sleep timer says what the user is doing — settling down
  /// in the dark — better than any theme schedule could. It is a real
  /// theme change, kept like one: the app opens the way it was left
  /// rather than springing back to light at dawn, and the switch in
  /// Settings puts it back whenever they like.
  bool get darkOnSleepTimer => _darkOnSleepTimer;

  /// When an item may start playing before its download has landed.
  ///
  /// Wi-Fi only by default. Streaming and downloading run at once, so
  /// the bytes are paid for twice — a fine trade on Wi-Fi, and not one
  /// to make on somebody's behalf on a metered plan.
  StreamPolicy get streamWhileDownloading => _streamWhileDownloading;

  /// Start a newly added link on its own when nothing else is playing.
  ///
  /// On by default, and deliberately conditional: interrupting what is
  /// already playing to start whatever just arrived would be the wrong
  /// reading of a share every time. With the player idle there is
  /// nothing to interrupt, and "I just shared this" means "I want to
  /// watch this".
  ///
  /// Distinct from [autoPlayNext], which is about reaching the end of
  /// one item rather than about a new one arriving.
  bool get autoPlayOnAdd => _autoPlayOnAdd;

  /// Play everything at the level YouTube would play it at.
  ///
  /// On by default, because off is not a neutral choice: YouTube
  /// normalizes for every one of its own clients, so an app that does
  /// not is the one behaving unexpectedly. Someone who wants the file
  /// exactly as it was uploaded — to check a master, or because they
  /// would rather ride the volume key themselves — can say so here.
  bool get normalizeLoudness => _normalizeLoudness;

  /// Fetch H.264 video ahead of a higher resolution in AV1 or VP9.
  ///
  /// On by default on iOS only. An iPhone decodes H.264 in hardware and
  /// the newer codecs, on most models, on the CPU — which is heat and
  /// battery for a picture that, on a phone screen, is no better. The
  /// other platforms keep fetching the best picture there is unless
  /// told otherwise, which is what they have always done.
  bool get preferH264 => _preferH264;

  static bool get _preferH264ByDefault => Platform.isIOS;

  /// Names of Bluetooth outputs this app has seen, newest first.
  ///
  /// A fallback for the settings list, which prefers the paired list
  /// Android keeps. That list needs the Nearby-devices permission, and
  /// it can be refused; this one costs nothing and covers anything that
  /// has connected once while the app was running.
  List<String> get audioDevicesSeen => List.unmodifiable(_audioDevicesSeen);

  /// Devices that may not start playback: they are refused when they
  /// ask, and playback is never resumed for them. A car stereo that
  /// announces itself by pressing play is the case this is for.
  Set<String> get audioDevicesBlocked => _audioDevicesBlocked;

  /// How many devices are remembered. Long enough for a car, a desk
  /// speaker and a couple of headsets; short enough that a rental or a
  /// friend's stereo ages out instead of accumulating for ever.
  static const _maxDevicesSeen = 12;

  /// Records a device, newest first. Returns true when the list
  /// changed, so a caller can avoid a needless write.
  Future<bool> noteAudioDevice(String name) async {
    if (_audioDevicesSeen.isNotEmpty && _audioDevicesSeen.first == name) {
      return false;
    }
    final next = [name, ..._audioDevicesSeen.where((d) => d != name)];
    if (next.length > _maxDevicesSeen) {
      next.removeRange(_maxDevicesSeen, next.length);
    }
    _audioDevicesSeen = next;
    notifyListeners();
    await _prefs?.setStringList(_kDevicesSeen, next);
    return true;
  }

  Future<void> setAudioDeviceBlocked(String name, bool blocked) async {
    final next = Set<String>.of(_audioDevicesBlocked);
    if (blocked) {
      next.add(name);
    } else {
      next.remove(name);
    }
    _audioDevicesBlocked = next;
    notifyListeners();
    await _prefs?.setStringList(_kDevicesBlocked, next.toList());
  }

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _prefs = prefs;
    _keepScreenOnForVideo = prefs.getBool(_kKeepScreenOn) ?? true;
    _readDownloadChoices(prefs);
    _sleepTimerMinutes = prefs.getInt(_kSleepMinutes) ?? 30;
    _sleepTimerPresets = _readPresets(prefs);
    _splitStacked = _readSplit(prefs, _kSplitStacked);
    _splitSideBySide = _readSplit(prefs, _kSplitSideBySide);
    _resumeLastPlayed = prefs.getBool(_kResumeLast) ?? true;
    _lastPlayedId = prefs.getString(_kLastPlayedId);
    _lastPlayedFinished = prefs.getBool(_kLastPlayedFinished) ?? false;
    _autoPlayNext = prefs.getBool(_kAutoPlayNext) ?? true;
    _autoUpdateYtdlp = prefs.getBool(_kAutoUpdateYtdlp) ?? true;
    _darkOnSleepTimer = prefs.getBool(_kDarkOnSleepTimer) ?? true;
    _streamWhileDownloading =
        StreamPolicy.fromName(prefs.getString(_kStreamWhileDownloading));
    _autoPlayOnAdd = prefs.getBool(_kAutoPlayOnAdd) ?? true;
    _normalizeLoudness = prefs.getBool(_kNormalizeLoudness) ?? true;
    _preferH264 = prefs.getBool(_kPreferH264) ?? _preferH264ByDefault;
    _audioDevicesSeen = prefs.getStringList(_kDevicesSeen) ?? const [];
    _audioDevicesBlocked =
        (prefs.getStringList(_kDevicesBlocked) ?? const []).toSet();
    _themeMode = ThemeMode.values.firstWhere(
      (m) => m.name == prefs.getString(_kThemeMode),
      orElse: () => ThemeMode.system,
    );
    _language = AppLanguage.fromName(prefs.getString(_kLanguage));
    L10n.language = _language;
    notifyListeners();
  }

  Future<void> setKeepScreenOnForVideo(bool value) async {
    _keepScreenOnForVideo = value;
    notifyListeners();
    await _prefs?.setBool(_kKeepScreenOn, value);
  }

  Future<void> setSleepTimerMinutes(int minutes) async {
    _sleepTimerMinutes = minutes;
    notifyListeners();
    await _prefs?.setInt(_kSleepMinutes, minutes);
  }

  /// Replaces one preset. [minutes] is clamped to the supported range,
  /// so a caller cannot store a duration the sheet could not offer.
  Future<void> setSleepTimerPreset(int index, int minutes) async {
    if (index < 0 || index >= _sleepTimerPresets.length) return;
    final value = minutes.clamp(minSleepPreset, maxSleepPreset);
    if (_sleepTimerPresets[index] == value) return;
    _sleepTimerPresets = List.of(_sleepTimerPresets)..[index] = value;
    notifyListeners();
    await _writePresets();
  }

  Future<void> resetSleepTimerPresets() async {
    _sleepTimerPresets = List.of(defaultSleepPresets);
    notifyListeners();
    await _writePresets();
  }

  /// Sets what [network] is worth spending on a download.
  ///
  /// Applies to everything the queue has not finished fetching, not just
  /// to links added from here on — the queue re-reads this whenever it
  /// changes. Anything already on disk keeps what it was fetched at: a
  /// complete file is paid for, and re-fetching it to honour a smaller
  /// setting would spend more than the setting ever saves.
  Future<void> setDownloadChoice(
    DownloadNetwork network,
    DownloadChoice choice,
  ) async {
    if (downloadChoiceOn(network) == choice) return;
    switch (network) {
      case DownloadNetwork.wifi:
        _downloadWifi = choice;
      case DownloadNetwork.cellular:
        _downloadCellular = choice;
    }
    notifyListeners();
    await _prefs?.setString(_downloadKey(network), choice.name);
  }

  static String _downloadKey(DownloadNetwork network) => switch (network) {
        DownloadNetwork.wifi => _kDownloadWifi,
        DownloadNetwork.cellular => _kDownloadCellular,
      };

  /// Reads both tiers, retiring the single pre-split choice on the way.
  ///
  /// That choice was made on whatever connection the person happened to
  /// be on, but it is Wi-Fi it should survive as: it is the entry that
  /// used to apply everywhere, and inheriting "Best" onto mobile data
  /// would hand an unasked-for bill to exactly the people this split
  /// exists to protect. Mobile data starts at its own default instead.
  void _readDownloadChoices(SharedPreferences prefs) {
    _downloadWifi = prefs.containsKey(_kDownloadWifi)
        ? DownloadChoice.fromName(prefs.getString(_kDownloadWifi))
        : DownloadChoice.from(
            DownloadQuality.fromName(prefs.getString(_kDownloadQuality)),
            PlaybackMode.values.firstWhere(
              (m) => m.name == prefs.getString(_kDefaultMode),
              orElse: () => PlaybackMode.video,
            ),
          );
    _downloadCellular = prefs.containsKey(_kDownloadCellular)
        ? DownloadChoice.fromName(prefs.getString(_kDownloadCellular))
        : DownloadChoice.audioOnly;
  }

  Future<void> setResumeLastPlayed(bool value) async {
    _resumeLastPlayed = value;
    notifyListeners();
    await _prefs?.setBool(_kResumeLast, value);
  }

  /// Records what is playing. No [notifyListeners]: nothing on screen
  /// shows this, and playItem already tells its own listeners.
  Future<void> setLastPlayedId(String? id) async {
    if (_lastPlayedId == id) return;
    _lastPlayedId = id;
    if (id == null) {
      await _prefs?.remove(_kLastPlayedId);
    } else {
      await _prefs?.setString(_kLastPlayedId, id);
    }
  }

  Future<void> setLastPlayedFinished(bool value) async {
    if (_lastPlayedFinished == value) return;
    _lastPlayedFinished = value;
    await _prefs?.setBool(_kLastPlayedFinished, value);
  }

  /// Dragged constantly while the handle moves, so this notifies but
  /// only writes the settled value — see [commitSplit].
  void setSplitStacked(double value) {
    _splitStacked = value.clamp(0.05, 0.95);
    notifyListeners();
  }

  void setSplitSideBySide(double value) {
    _splitSideBySide = value.clamp(0.05, 0.95);
    notifyListeners();
  }

  /// Persists whichever splits the user has actually set. Called when a
  /// drag ends rather than on every frame of it: a drag emits dozens of
  /// updates and none of the intermediate ones are worth a write.
  ///
  /// An axis the user has never touched stays unwritten, so dragging in
  /// portrait does not quietly decide the landscape split too.
  Future<void> commitSplit() async {
    final stacked = _splitStacked;
    final sideBySide = _splitSideBySide;
    if (stacked != null) await _prefs?.setDouble(_kSplitStacked, stacked);
    if (sideBySide != null) {
      await _prefs?.setDouble(_kSplitSideBySide, sideBySide);
    }
  }

  Future<void> setDarkOnSleepTimer(bool value) async {
    _darkOnSleepTimer = value;
    notifyListeners();
    await _prefs?.setBool(_kDarkOnSleepTimer, value);
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    if (_themeMode == mode) return;
    _themeMode = mode;
    notifyListeners();
    await _prefs?.setString(_kThemeMode, mode.name);
  }

  Future<void> setLanguage(AppLanguage language) async {
    if (_language == language) return;
    _language = language;
    L10n.language = language;
    notifyListeners();
    await _prefs?.setString(_kLanguage, language.name);
  }

  /// Hands an axis back to the video, which is what the divider's
  /// double-tap reset now means.
  Future<void> clearSplit(Axis axis) async {
    if (axis == Axis.vertical) {
      _splitStacked = null;
      await _prefs?.remove(_kSplitStacked);
    } else {
      _splitSideBySide = null;
      await _prefs?.remove(_kSplitSideBySide);
    }
    notifyListeners();
  }

  static double? _readSplit(SharedPreferences prefs, String key) {
    final stored = prefs.getDouble(key);
    if (stored == null || !stored.isFinite) return null;
    return stored.clamp(0.05, 0.95);
  }

  Future<void> _writePresets() async {
    await _prefs?.setStringList(
      _kSleepPresets,
      _sleepTimerPresets.map((m) => '$m').toList(),
    );
  }

  /// Anything unreadable falls back to the defaults rather than leaving
  /// the sheet with missing or nonsensical buttons.
  static List<int> _readPresets(SharedPreferences prefs) {
    final stored = prefs.getStringList(_kSleepPresets);
    if (stored == null || stored.length != defaultSleepPresets.length) {
      return List.of(defaultSleepPresets);
    }
    final parsed = <int>[];
    for (final raw in stored) {
      final value = int.tryParse(raw);
      if (value == null) return List.of(defaultSleepPresets);
      parsed.add(value.clamp(minSleepPreset, maxSleepPreset));
    }
    return parsed;
  }

  Future<void> setAutoPlayNext(bool value) async {
    _autoPlayNext = value;
    notifyListeners();
    await _prefs?.setBool(_kAutoPlayNext, value);
  }

  /// Applies from the next item started. Anything already streaming is
  /// left alone: stopping playback the user is in the middle of would be
  /// a strange way to honour a preference about how it started.
  Future<void> setStreamWhileDownloading(StreamPolicy value) async {
    if (_streamWhileDownloading == value) return;
    _streamWhileDownloading = value;
    notifyListeners();
    await _prefs?.setString(_kStreamWhileDownloading, value.name);
  }

  Future<void> setAutoPlayOnAdd(bool value) async {
    _autoPlayOnAdd = value;
    notifyListeners();
    await _prefs?.setBool(_kAutoPlayOnAdd, value);
  }

  /// Applies from the next item opened. Nothing already playing is
  /// re-opened to apply it: mpv resolves the gain as it loads a file,
  /// so changing it mid-playback would mean a reload and a gap.
  Future<void> setNormalizeLoudness(bool value) async {
    if (_normalizeLoudness == value) return;
    _normalizeLoudness = value;
    notifyListeners();
    await _prefs?.setBool(_kNormalizeLoudness, value);
  }

  /// Applies from the next download. Files already fetched stay as they
  /// are; restarting an item fetches it again under the new choice.
  Future<void> setPreferH264(bool value) async {
    if (_preferH264 == value) return;
    _preferH264 = value;
    notifyListeners();
    await _prefs?.setBool(_kPreferH264, value);
  }

  Future<void> setAutoUpdateYtdlp(bool value) async {
    _autoUpdateYtdlp = value;
    notifyListeners();
    await _prefs?.setBool(_kAutoUpdateYtdlp, value);
  }
}
