import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import '../services/core/app_services.dart';
import 'home/home_page.dart';
import 'theme/app_theme.dart';

class MyTubeApp extends StatelessWidget {
  const MyTubeApp({super.key, required this.services});

  final AppServices services;

  @override
  Widget build(BuildContext context) {
    return ServicesScope(
      services: services,
      // Rebuilt on a settings change so switching the theme takes hold
      // at once, rather than at the next restart.
      child: ListenableBuilder(
        listenable: services.settings,
        builder: (context, _) => MaterialApp(
          title: 'MyTube',
          debugShowCheckedModeBanner: false,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: services.settings.language.locale,
          theme: AppTheme.light(),
          darkTheme: AppTheme.dark(),
          themeMode: services.settings.themeMode,
          home: const HomePage(),
        ),
      ),
    );
  }
}
