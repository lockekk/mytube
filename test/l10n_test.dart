import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/l10n/l10n.dart';
import 'package:mytube/models/queue_item.dart';
import 'package:mytube/ui/home/queue_tile.dart';

Map<String, dynamic> _arb(String name) =>
    jsonDecode(File('lib/l10n/$name').readAsStringSync())
        as Map<String, dynamic>;

void main() {
  tearDown(() => L10n.language = AppLanguage.system);

  test('every English string has a Chinese one', () {
    // gen-l10n only warns about a missing translation, and the app then
    // shows English in the middle of a Chinese screen.
    bool isMessage(String key) => !key.startsWith('@');
    final english = _arb('app_en.arb').keys.where(isMessage).toSet();
    final chinese = _arb('app_zh.arb').keys.where(isMessage).toSet();
    expect(english.difference(chinese), isEmpty);
    expect(chinese.difference(english), isEmpty);
  });

  test('code with no context follows the language picked', () {
    L10n.language = AppLanguage.chinese;
    expect(L10n.current.statusStreaming, '在线播放中');
    L10n.language = AppLanguage.english;
    expect(L10n.current.statusStreaming, 'Streaming');
  });

  testWidgets('a queue row reads in Chinese', (tester) async {
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('zh'),
      home: Scaffold(
        body: ReorderableListView(
          onReorderItem: (_, _) {},
          children: [
            QueueTile(
              key: const ValueKey('tile'),
              item: QueueItem(
                id: 'a',
                url: 'https://www.youtube.com/watch?v=jNQXAC9IVRw',
                title: 'Me at the zoo',
                addedAt: DateTime(2026),
                state: ItemState.downloading,
                progress: 0.4,
              ),
              index: 0,
              isCurrent: false,
              onPlay: () {},
              onRemove: () {},
              onRetry: () {},
              onRestart: () {},
              onSelectMode: (_) {},
            ),
          ],
        ),
      ),
    ));

    expect(find.text('下载中 40%'), findsOneWidget);
  });
}
