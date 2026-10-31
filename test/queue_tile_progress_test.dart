import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/l10n/l10n.dart';
import 'package:mytube/models/queue_item.dart';
import 'package:mytube/ui/home/queue_tile.dart';

QueueItem _item({
  ItemState state = ItemState.ready,
  double progress = 0,
  int retries = 0,
  bool withPreview = false,
}) {
  final item = QueueItem(
    id: 'a',
    url: 'https://www.youtube.com/watch?v=jNQXAC9IVRw',
    title: 'Me at the zoo',
    addedAt: DateTime(2026),
    state: state,
    progress: progress,
    retries: retries,
    filePath: state == ItemState.ready ? '/tmp/a.mp4' : null,
  );
  if (withPreview) {
    item.preview = StreamPreview(
      url: 'https://cdn.example.com/a.mp4',
      headers: const {},
    );
  }
  return item;
}

Future<void> _pump(
  WidgetTester tester,
  QueueItem item, {
  double? playProgress,
  bool isCurrent = false,
  bool isStreaming = false,
  bool canStream = false,
}) =>
    tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: Scaffold(
        body: ReorderableListView(
          onReorderItem: (_, _) {},
          children: [
            QueueTile(
              key: const ValueKey('tile'),
              item: item,
              index: 0,
              isCurrent: isCurrent,
              playProgress: playProgress,
              isStreaming: isStreaming,
              canStream: canStream,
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

/// The line is drawn as fractionally sized boxes over a track, so this is
/// how much of the row each fill actually claims.
List<double> _fillFactors(WidgetTester tester) => tester
    .widgetList<FractionallySizedBox>(find.byType(FractionallySizedBox))
    .map((w) => w.widthFactor ?? 0)
    .toList();

void main() {
  testWidgets('a row that is not playing carries no playback line',
      (tester) async {
    // Every other row would otherwise show the position it was last left
    // at, which is not what a line reads as.
    await _pump(tester, _item());
    expect(find.byType(FractionallySizedBox), findsNothing);
  });

  testWidgets('the playing row shows how far in it is', (tester) async {
    await _pump(tester, _item(), isCurrent: true, playProgress: 0.42);

    expect(_fillFactors(tester), contains(closeTo(0.42, 0.001)));
  });

  testWidgets('streaming while downloading shows both at once',
      (tester) async {
    // The point of the two-layer line: where you are, and how far the
    // file has got, in one glance.
    await _pump(
      tester,
      _item(state: ItemState.downloading, progress: 0.30),
      isCurrent: true,
      isStreaming: true,
      playProgress: 0.10,
    );

    final factors = _fillFactors(tester);
    expect(factors, hasLength(2));
    expect(factors, contains(closeTo(0.30, 0.001)));
    expect(factors, contains(closeTo(0.10, 0.001)));
    // One state, not two: the line already carries the download.
    expect(find.text('Streaming'), findsOneWidget);
    expect(find.textContaining('Downloading'), findsNothing);
  });

  testWidgets('a download nobody is watching says downloading',
      (tester) async {
    // Before any bytes it used to say "Starting…", which next to a
    // stream read as the player starting rather than the download.
    await _pump(tester, _item(state: ItemState.downloading));
    expect(find.text('Downloading…'), findsOneWidget);

    await _pump(tester, _item(state: ItemState.downloading, progress: 0.4));
    expect(find.text('Downloading 40%'), findsOneWidget);
    expect(find.textContaining('Starting'), findsNothing);
  });

  testWidgets('a stream that opens before its download starts says streaming',
      (tester) async {
    await _pump(
      tester,
      _item(state: ItemState.downloading),
      isCurrent: true,
      isStreaming: true,
    );

    expect(find.text('Streaming'), findsOneWidget);
    expect(find.textContaining('Starting'), findsNothing);
  });

  testWidgets('a download with no total yet gets a moving bar',
      (tester) async {
    await _pump(tester, _item(state: ItemState.downloading));

    final bar = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator));
    expect(bar.value, isNull, reason: 'a stuck 0% reads as broken');
  });

  testWidgets('a retrying row says so instead of asking for a tap',
      (tester) async {
    await _pump(tester, _item(state: ItemState.retrying, retries: 2));

    expect(find.textContaining('Retrying'), findsOneWidget);
    expect(find.textContaining('2 of 3'), findsOneWidget);
    expect(find.byTooltip('Retry'), findsNothing);
  });

  testWidgets('a failed row hands the problem back to the user',
      (tester) async {
    await _pump(tester, _item(state: ItemState.failed));

    expect(find.byTooltip('Retry'), findsOneWidget);
  });

  testWidgets('a queued row with a stream says it can start now',
      (tester) async {
    // Without this the feature is invisible: the row looks like any
    // other thing waiting its turn.
    await _pump(tester, _item(state: ItemState.queued, withPreview: true));

    expect(find.textContaining('tap to start now'), findsOneWidget);
  });

  testWidgets('the row being streamed does not also ask to be started',
      (tester) async {
    // The bug this covers: a queued item playing from the network kept
    // the "tap to start now" nudge, so the row contradicted the
    // transport above it. What is queued is the download, not the item.
    await _pump(
      tester,
      _item(state: ItemState.queued, withPreview: true),
      isCurrent: true,
      isStreaming: true,
    );

    expect(find.textContaining('tap to start now'), findsNothing);
    expect(find.text('Streaming'), findsOneWidget);
  });

  testWidgets('a queued row with nothing behind it is not tappable',
      (tester) async {
    await _pump(tester, _item(state: ItemState.queued));

    final inkWell = tester.widget<InkWell>(find.byType(InkWell).first);
    expect(inkWell.onTap, isNull);
  });

  testWidgets('streaming being allowed makes an unprobed row tappable',
      (tester) async {
    // The tap resolves a stream first; gating on an already-resolved
    // preview would limit "start this now" to whichever row the queue
    // happened to probe.
    await _pump(tester, _item(state: ItemState.queued), canStream: true);

    final inkWell = tester.widget<InkWell>(find.byType(InkWell).first);
    expect(inkWell.onTap, isNotNull);
  });

  group('copy link', () {
    testWidgets('puts the item link on the clipboard', (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null));

      await _pump(tester, _item());
      await tester.tap(find.byIcon(Icons.more_vert));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Copy link'));
      await tester.pumpAndSettle();

      expect(copied, 'https://www.youtube.com/watch?v=jNQXAC9IVRw');
      // A copy leaves nothing on screen otherwise, so "did that work?"
      // has to be answered.
      expect(find.text('Link copied'), findsOneWidget);
    });

    testWidgets('is offered whatever state the row is in', (tester) async {
      // The link is the one thing every row has, ready or failed.
      for (final state in [ItemState.queued, ItemState.failed]) {
        await _pump(tester, _item(state: state));
        await tester.tap(find.byIcon(Icons.more_vert));
        await tester.pumpAndSettle();
        expect(find.text('Copy link'), findsOneWidget);
        await tester.tap(find.text('Copy link'));
        await tester.pumpAndSettle();
      }
    });
  });
}
