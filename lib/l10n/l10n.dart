import 'dart:ui';

import 'package:flutter/widgets.dart';

import 'generated/app_localizations.dart';

export 'generated/app_localizations.dart';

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
