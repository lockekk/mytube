import 'dart:ui';

import 'package:flutter/widgets.dart';

import '../models/media_queue.dart';
import 'generated/app_localizations.dart';

export 'generated/app_localizations.dart';

extension QueueNames on AppLocalizations {
  /// What [queue] is called on screen: its own name, or for the default
  /// queue until it is renamed, the word for "default" in this language.
  /// Any other queue without one was recovered from a lost names file.
  String queueName(MediaQueue queue) {
    final name = queue.name;
    if (name != null && name.isNotEmpty) return name;
    return queue.isDefault ? defaultQueueName : untitledQueue;
  }
}

extension L10nContext on BuildContext {
  /// This screen's strings, in the language the app is showing.
  AppLocalizations get l10n => AppLocalizations.of(this);
}

/// The app's languages, as picked in Settings.
enum AppLanguage {
  system(null),
  english(Locale('en')),
  chinese(Locale('zh'));

  const AppLanguage(this.locale);

  /// Null follows the phone.
  final Locale? locale;

  static AppLanguage fromName(String? name) => AppLanguage.values
      .firstWhere((l) => l.name == name, orElse: () => AppLanguage.system);
}

/// Strings for code with no [BuildContext] to ask: a toast raised by a
/// share that landed before any screen existed, the download
/// notification, the label on a setting's enum.
abstract final class L10n {
  /// Kept in step with Settings by [SettingsService].
  static AppLanguage language = AppLanguage.system;

  /// The locale the app is showing: the one picked, or the closest the
  /// app has to the phone's.
  static Locale get locale =>
      language.locale ??
      basicLocaleListResolution(
        PlatformDispatcher.instance.locales,
        AppLocalizations.supportedLocales,
      );

  static AppLocalizations get current => lookupAppLocalizations(locale);
}
