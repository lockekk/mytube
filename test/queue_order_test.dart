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
}
