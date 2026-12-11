import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/l10n/l10n.dart';
import 'package:mytube/models/media_queue.dart';
import 'package:mytube/models/queue_item.dart';
import 'package:mytube/services/core/app_services.dart';
import 'package:mytube/services/queue/download_manager.dart';
import 'package:mytube/ui/home/queue_bar.dart';

class _Queue extends Fake implements DownloadManager {
  static const otherId = 'q-other';

  @override
  final queues = [
    MediaQueue(id: MediaQueue.defaultId, name: 'Renamed default'),
    MediaQueue(id: otherId, name: 'Other queue'),
  ];

  @override
  List<QueueItem> itemsOf(String queueId) => [];
}

class _Services extends Fake implements AppServices {
  @override
  final queue = _Queue();
}

Future<void> openPicker(
  WidgetTester tester,
  ValueChanged<String?> onPicked,
) async {
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async => onPicked(
              await pickQueue(
                context,
                _Services(),
                title: 'Choose a queue',
                selectedId: _Queue.otherId,
                autoPickDefault: true,
              ),
            ),
            child: const Text('Open picker'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open picker'));
  await tester.pump();
}

void main() {
  testWidgets('timeout selects the default even with another queue selected', (
    tester,
  ) async {
    final choices = <String?>[];
    await openPicker(tester, choices.add);

    final countdown = find.descendant(
      of: find.byKey(const ValueKey('pick-default')),
      matching: find.text('Renamed default(3)'),
    );
    expect(countdown, findsOneWidget);
    final title = tester.widget<Text>(countdown).textSpan! as TextSpan;
    expect(
      title.children!.single.style?.color,
      Theme.of(tester.element(countdown)).colorScheme.error,
    );
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Renamed default(1)'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 999));
    expect(choices, isEmpty);

    await tester.pump(const Duration(milliseconds: 1));
    await tester.pumpAndSettle();
    expect(choices, [MediaQueue.defaultId]);
    expect(find.text('Choose a queue'), findsNothing);
  });

  testWidgets('a manual choice takes precedence near the deadline', (
    tester,
  ) async {
    final choices = <String?>[];
    await openPicker(tester, choices.add);
    await tester.pump(const Duration(milliseconds: 2999));
    await tester.tap(find.text('Other queue'));
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pumpAndSettle();

    expect(choices, [_Queue.otherId]);
    expect(find.text('Open picker'), findsOneWidget);
    expect(find.text('Choose a queue'), findsNothing);
  });
}
