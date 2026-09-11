import 'package:flutter/material.dart';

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
      child: MaterialApp(
        title: 'MyTube',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        themeMode: ThemeMode.dark,
        home: const HomePage(),
      ),
    );
  }
}
