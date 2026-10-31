import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:mytube/l10n/l10n.dart';
import 'package:mytube/services/share/queue_code.dart';
import 'package:mytube/ui/transfer/queue_qr_dialog.dart';
import 'package:qr_flutter/qr_flutter.dart';

List<String> watchUrls(int count) => [
      for (var i = 0; i < count; i++)
        'https://www.youtube.com/watch?v=vid${i.toString().padLeft(8, '0')}',
    ];

Future<void> pumpDialog(WidgetTester tester, List<String> urls) async {
  // A window wide enough for the dialog; the default test surface is a
  // phone and the code alone is 340 logical pixels.
  tester.view.physicalSize = const Size(1400, 1800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: Scaffold(body: QueueQrDialog(urls: urls)),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('a short queue shows one code and no arrows', (tester) async {
    await pumpDialog(tester, watchUrls(5));

    expect(find.byType(QrImageView), findsOneWidget);
    expect(find.textContaining('Code 1 of'), findsNothing);
    expect(find.text('5 videos'), findsOneWidget);
  });

  testWidgets('an empty queue says so instead of drawing nothing',
      (tester) async {
    await pumpDialog(tester, const []);

    expect(find.byType(QrImageView), findsNothing);
    expect(find.textContaining('nothing in the queue'), findsOneWidget);
  });

  testWidgets('a long queue is paged, and the arrows step through it',
      (tester) async {
    final urls = watchUrls(200);
    final codes = QueueCode.encode(urls);
    expect(codes.length, greaterThan(2),
        reason: 'this test needs a queue that actually splits');

    await pumpDialog(tester, urls);
    expect(find.text('Code 1 of ${codes.length}'), findsOneWidget);
    // The first code starts at the first video, and stops short of the
    // whole queue — which is the thing the paging exists to handle.
    expect(find.textContaining('Videos 1–'), findsOneWidget);
    expect(find.textContaining('of 200'), findsOneWidget);

    final back = find.widgetWithIcon(IconButton, LucideIcons.chevronLeft);
    final forward = find.widgetWithIcon(IconButton, LucideIcons.chevronRight);

    await tester.tap(forward);
    await tester.pump();
    expect(find.text('Code 2 of ${codes.length}'), findsOneWidget);

    await tester.tap(back);
    await tester.pump();
    expect(find.text('Code 1 of ${codes.length}'), findsOneWidget);
  });

  testWidgets('the arrows stop at the ends rather than wrapping round',
      (tester) async {
    final codes = QueueCode.encode(watchUrls(200));
    await pumpDialog(tester, watchUrls(200));

    IconButton button(IconData icon) =>
        tester.widget<IconButton>(find.widgetWithIcon(IconButton, icon));

    // On the first code there is nothing to go back to.
    expect(button(LucideIcons.chevronLeft).onPressed, isNull);
    expect(button(LucideIcons.chevronRight).onPressed, isNotNull);

    for (var i = 1; i < codes.length; i++) {
      await tester.tap(find.widgetWithIcon(IconButton, LucideIcons.chevronRight));
      await tester.pump();
    }

    expect(find.text('Code ${codes.length} of ${codes.length}'), findsOneWidget);
    expect(button(LucideIcons.chevronRight).onPressed, isNull);
    expect(button(LucideIcons.chevronLeft).onPressed, isNotNull);
  });

  testWidgets('every video in the queue is on exactly one code',
      (tester) async {
    // Paging is only worth having if the parts add back up to the queue,
    // so the ranges the dialog prints have to tile it without a gap.
    final urls = watchUrls(200);
    final codes = QueueCode.encode(urls);
    await pumpDialog(tester, urls);

    var covered = 0;
    for (var i = 0; i < codes.length; i++) {
      covered += QueueCode.decode(codes[i])!.urls.length;
      if (i < codes.length - 1) {
        await tester.tap(find.widgetWithIcon(IconButton, LucideIcons.chevronRight));
        await tester.pump();
      }
    }
    expect(covered, urls.length);
    // And the last code's range ends where the queue does.
    expect(find.textContaining('–${urls.length} of ${urls.length}'),
        findsOneWidget);
  });
}
