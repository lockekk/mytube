import 'package:flutter_test/flutter_test.dart';
import 'package:mytube/models/queue_item.dart';
import 'package:mytube/services/queue/queue_order.dart';

QueueItem _item(String id, ItemState state) => QueueItem(
      id: id,
      url: 'https://youtu.be/$id',
      title: id,
      addedAt: DateTime(2026),
      state: state,
    );

/// A row with its file on disk, so it starts without any waiting.
QueueItem _ready(String id) => QueueItem(
      id: id,
      url: 'https://youtu.be/$id',
      title: id,
      addedAt: DateTime(2026),
      state: ItemState.ready,
      filePath: '/media/$id.mp4',
    );

List<String> _ids(List<QueueItem> rows) => rows.map((r) => r.id).toList();

void main() {
  group('insertIndex', () {
    test('a share lands straight after what is playing', () {
      // The whole point: the item in progress is not disturbed, and the
      // new one is what comes next.
      final items = [
        _item('a', ItemState.ready),
        _item('b', ItemState.ready),
        _item('c', ItemState.ready),
      ];
      expect(QueueOrder.insertIndex(items, 'b'), 2);
    });

    test('with nothing playing it goes to the top', () {
      final items = [_item('a', ItemState.ready)];
      expect(QueueOrder.insertIndex(items, null), 0);
    });

    test('an item that has left the queue is not a position', () {
      final items = [_item('a', ItemState.ready)];
      expect(QueueOrder.insertIndex(items, 'gone'), 0);
    });
  });

  group('nextToDownload', () {
    test('fetches from the playhead down', () {
      // 'a' is behind the playhead: what the user is about to reach
      // matters more than what they have already passed.
      final items = [
        _item('a', ItemState.queued),
        _item('b', ItemState.ready),
        _item('c', ItemState.queued),
      ];
      expect(QueueOrder.nextToDownload(items, 'b')?.id, 'c');
    });

    test('falls back to the items behind the playhead', () {
      final items = [
        _item('a', ItemState.queued),
        _item('b', ItemState.ready),
      ];
      expect(QueueOrder.nextToDownload(items, 'b')?.id, 'a');
    });

    test('the playing item itself is fetched when it has no file', () {
      // A mode switch re-queues the item being played; it is the one
      // thing that must come back first.
      final items = [
        _item('a', ItemState.ready),
        _item('b', ItemState.queued),
      ];
      expect(QueueOrder.nextToDownload(items, 'b')?.id, 'b');
    });

    test('top down when nothing is playing', () {
      final items = [
        _item('a', ItemState.ready),
        _item('b', ItemState.queued),
        _item('c', ItemState.queued),
      ];
      expect(QueueOrder.nextToDownload(items, null)?.id, 'b');
    });

    test('nothing queued is nothing to do', () {
      final items = [_item('a', ItemState.ready)];
      expect(QueueOrder.nextToDownload(items, 'a'), isNull);
    });
  });

  group('rowsAfter', () {
    final items = [_ready('a'), _ready('b'), _ready('c')];

    test('is the list as shown, from the row below', () {
      expect(_ids(QueueOrder.rowsAfter(items, 'a')), ['b', 'c']);
    });

    test('follows a row that has been moved', () {
      // The order on screen is the only order there is.
      final moved = [_ready('a'), _ready('c'), _ready('b')];
      expect(_ids(QueueOrder.rowsAfter(moved, 'a')), ['c', 'b']);
    });

    test('running out by itself stops at the last row', () {
      expect(QueueOrder.rowsAfter(items, 'c'), isEmpty);
    });

    test('Next on the last row starts from the first', () {
      expect(_ids(QueueOrder.rowsAfter(items, 'c', wrap: true)).first, 'a');
    });

    test('wrapping visits every row and ends on the current one', () {
      expect(
        _ids(QueueOrder.rowsAfter(items, 'b', wrap: true)),
        ['c', 'a', 'b'],
      );
    });

    test('a queue of one wraps to itself', () {
      expect(_ids(QueueOrder.rowsAfter([_ready('a')], 'a', wrap: true)), ['a']);
    });

    test('nothing current is nowhere to go from', () {
      expect(QueueOrder.rowsAfter(items, null, wrap: true), isEmpty);
      expect(QueueOrder.rowsAfter(items, 'gone', wrap: true), isEmpty);
    });
  });

  group('rowsBefore', () {
    final items = [_ready('a'), _ready('b'), _ready('c')];

    test('walks up from the row above', () {
      expect(_ids(QueueOrder.rowsBefore(items, 'c')), ['b', 'a']);
    });

    test('the first row has nothing above it, and does not wrap', () {
      expect(QueueOrder.rowsBefore(items, 'a'), isEmpty);
    });
  });

  group('firstStartable', () {
    Future<void> nothing(QueueItem _) async {}

    test('takes the row below when it is ready', () async {
      final next = await QueueOrder.firstStartable(
        [_ready('b'), _ready('c')],
        nothing,
      );
      expect(next?.id, 'b');
    });

    test('a row with no file gets a stream rather than being jumped', () async {
      // The bug: the next row was still waiting for its download, so the
      // one after it played instead, and the list said otherwise.
      final waiting = _item('b', ItemState.queued);
      final asked = <String>[];

      final next = await QueueOrder.firstStartable(
        [waiting, _ready('c')],
        (row) async {
          asked.add(row.id);
          row.preview = StreamPreview(url: 'https://x', headers: const {});
        },
      );

      expect(asked, ['b']);
      expect(next?.id, 'b');
    });

    test('moves on from a row that cannot get a stream', () async {
      final next = await QueueOrder.firstStartable(
        [_item('b', ItemState.queued), _ready('c')],
        nothing,
      );
      expect(next?.id, 'c');
    });

    test('a failed row is not tried', () async {
      final asked = <String>[];
      final next = await QueueOrder.firstStartable(
        [_item('b', ItemState.failed), _ready('c')],
        (row) async => asked.add(row.id),
      );
      expect(asked, isEmpty);
      expect(next?.id, 'c');
    });

    test('rows past the one that starts are left alone', () async {
      final asked = <String>[];
      await QueueOrder.firstStartable(
        [_ready('b'), _item('c', ItemState.queued)],
        (row) async => asked.add(row.id),
      );
      expect(asked, isEmpty);
    });

    test('nothing startable is nothing to play', () async {
      final next = await QueueOrder.firstStartable(
        [_item('b', ItemState.queued)],
        nothing,
      );
      expect(next, isNull);
    });
  });
}
