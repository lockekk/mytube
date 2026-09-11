import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/queue_item.dart';

/// User preferences, persisted as they change.
class SettingsService extends ChangeNotifier {
  SettingsService._();
  static final instance = SettingsService._();

  static const _kKeepScreenOn = 'keepScreenOnForVideo';
  static const _kDefaultMode = 'defaultMode';
  static const _kSleepMinutes = 'sleepTimerMinutes';
  static const _kAutoPlayNext = 'autoPlayNext';
  static const _kAutoUpdateYtdlp = 'autoUpdateYtdlp';

  SharedPreferences? _prefs;

  bool _keepScreenOnForVideo = true;
  PlaybackMode _defaultMode = PlaybackMode.video;
  int _sleepTimerMinutes = 30;
  bool _autoPlayNext = true;
  bool _autoUpdateYtdlp = true;

  /// Hold the screen awake while a video is playing.
  bool get keepScreenOnForVideo => _keepScreenOnForVideo;

  /// Mode applied to anything arriving from the share sheet.
  PlaybackMode get defaultMode => _defaultMode;

  /// Last duration chosen in the sleep-timer sheet.
  int get sleepTimerMinutes => _sleepTimerMinutes;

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
