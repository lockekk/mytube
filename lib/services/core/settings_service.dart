import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/queue_item.dart';
import '../ytdlp/ytdlp_backend.dart';

/// User preferences, persisted as they change.
class SettingsService extends ChangeNotifier {
  SettingsService._();
  static final instance = SettingsService._();

  static const _kKeepScreenOn = 'keepScreenOnForVideo';
  static const _kDefaultMode = 'defaultMode';
  static const _kSleepMinutes = 'sleepTimerMinutes';
  static const _kSleepPresets = 'sleepTimerPresets';
  static const _kSplitStacked = 'splitStacked';
  static const _kSplitSideBySide = 'splitSideBySide';
  static const _kResumeLast = 'resumeLastPlayed';
  static const _kDownloadQuality = 'downloadQuality';
  static const _kLastPlayedId = 'lastPlayedId';
  static const _kAutoPlayNext = 'autoPlayNext';
  static const _kAutoUpdateYtdlp = 'autoUpdateYtdlp';

  SharedPreferences? _prefs;

  bool _keepScreenOnForVideo = true;
  PlaybackMode _defaultMode = PlaybackMode.video;
  int _sleepTimerMinutes = 30;
  List<int> _sleepTimerPresets = List.of(defaultSleepPresets);
  double _splitStacked = 0.5;
  double _splitSideBySide = 0.6;
  bool _resumeLastPlayed = true;
  DownloadQuality _downloadQuality = DownloadQuality.best;
  String? _lastPlayedId;
  bool _autoPlayNext = true;
  bool _autoUpdateYtdlp = true;

  /// Hold the screen awake while a video is playing.
  bool get keepScreenOnForVideo => _keepScreenOnForVideo;

  /// Mode applied to anything arriving from the share sheet.
  PlaybackMode get defaultMode => _defaultMode;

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
  double get splitStacked => _splitStacked;
  double get splitSideBySide => _splitSideBySide;

  /// How much to spend on a download: everything YouTube offers, or
  /// a smaller file.
  ///
  /// Best by default — the app exists to watch things offline, and
  /// quietly handing someone a worse copy than they asked for is the
  /// wrong default to pick on their behalf.
  DownloadQuality get downloadQuality => _downloadQuality;

  /// Reopen on whatever was playing last, at the position it reached.
  ///
  /// On by default: the app exists to be closed and come back to, and a
  /// long talk is the normal case rather than the exception.
  bool get resumeLastPlayed => _resumeLastPlayed;

  /// Queue id of the last item played, or null if there is none. Kept
  /// even when [resumeLastPlayed] is off, so turning it back on does
  /// not need something to be played first.
  String? get lastPlayedId => _lastPlayedId;

  bool get autoPlayNext => _autoPlayNext;

  /// Install a newer yt-dlp at startup when one exists. On by
  /// default: a stale yt-dlp is the usual cause of a failed
  /// download, and it updates independently of the app.
  bool get autoUpdateYtdlp => _autoUpdateYtdlp;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _prefs = prefs;
    _keepScreenOnForVideo = prefs.getBool(_kKeepScreenOn) ?? true;
    _defaultMode = PlaybackMode.values.firstWhere(
      (m) => m.name == prefs.getString(_kDefaultMode),
      orElse: () => PlaybackMode.video,
    );
    _sleepTimerMinutes = prefs.getInt(_kSleepMinutes) ?? 30;
    _sleepTimerPresets = _readPresets(prefs);
    _splitStacked = _readSplit(prefs, _kSplitStacked, 0.5);
    _splitSideBySide = _readSplit(prefs, _kSplitSideBySide, 0.6);
    _resumeLastPlayed = prefs.getBool(_kResumeLast) ?? true;
    _downloadQuality =
        DownloadQuality.fromName(prefs.getString(_kDownloadQuality));
    _lastPlayedId = prefs.getString(_kLastPlayedId);
    _autoPlayNext = prefs.getBool(_kAutoPlayNext) ?? true;
    _autoUpdateYtdlp = prefs.getBool(_kAutoUpdateYtdlp) ?? true;
    notifyListeners();
  }

  Future<void> setKeepScreenOnForVideo(bool value) async {
    _keepScreenOnForVideo = value;
    notifyListeners();
    await _prefs?.setBool(_kKeepScreenOn, value);
  }

  Future<void> setDefaultMode(PlaybackMode mode) async {
    _defaultMode = mode;
    notifyListeners();
    await _prefs?.setString(_kDefaultMode, mode.name);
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

  /// Applies to downloads that have not started yet. Anything already
  /// on disk keeps whatever it was fetched at.
  Future<void> setDownloadQuality(DownloadQuality value) async {
    _downloadQuality = value;
    notifyListeners();
    await _prefs?.setString(_kDownloadQuality, value.name);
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

  /// Persists both splits. Called when a drag ends rather than on every
  /// frame of it: a drag emits dozens of updates and none of the
  /// intermediate ones are worth a write.
  Future<void> commitSplit() async {
    await _prefs?.setDouble(_kSplitStacked, _splitStacked);
    await _prefs?.setDouble(_kSplitSideBySide, _splitSideBySide);
  }

  static double _readSplit(SharedPreferences prefs, String key, double fallback) {
    final stored = prefs.getDouble(key);
    if (stored == null || !stored.isFinite) return fallback;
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

  Future<void> setAutoUpdateYtdlp(bool value) async {
    _autoUpdateYtdlp = value;
    notifyListeners();
    await _prefs?.setBool(_kAutoUpdateYtdlp, value);
  }
}
