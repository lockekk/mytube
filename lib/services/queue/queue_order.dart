import '../../models/queue_item.dart';

/// Where new items go, which one is fetched next, and what plays next.
///
/// All three answers depend on where the playhead is, which is why they
/// live together. Functions over a queue snapshot, so the rules can be
/// tested without a backend or a player.
class QueueOrder {
  QueueOrder._();

  /// Where a newly added item belongs: straight after whatever is
  /// playing, so it is the next thing up without disturbing the item
  /// the user is in the middle of.
  ///
  /// With nothing playing it goes to the top — what you just shared is
  /// almost always what you want first.
  ///
  /// Sharing several in a row puts the newest nearest the playhead, so
  /// a batch plays newest-first. That is the same instinct the top of
  /// the queue follows, applied where the playhead actually is.
  static int insertIndex(List<QueueItem> items, String? playingId) {
    if (playingId == null) return 0;
    final playing = items.indexWhere((i) => i.id == playingId);
    return playing < 0 ? 0 : playing + 1;
  }

  /// The item the downloader should fetch next: the first queued one
  /// from the playhead down, so what plays next is what arrives next.
  ///
  /// Items above the playhead have already been passed; they are picked
  /// up once the run below is clear, rather than making the video the
  /// user is about to reach wait behind them.
  static QueueItem? nextToDownload(List<QueueItem> items, String? playingId) {
    final playing =
        playingId == null ? -1 : items.indexWhere((i) => i.id == playingId);
    final from = playing < 0 ? 0 : playing;

    for (var i = from; i < items.length; i++) {
      if (items[i].state == ItemState.queued) return items[i];
    }
    for (var i = 0; i < from; i++) {
      if (items[i].state == ItemState.queued) return items[i];
    }
    return null;
  }

  /// The rows after [currentId], nearest first, exactly as the list shows
  /// them. What plays next is the row below, and nothing else decides it.
  ///
  /// [wrap] carries on round from the top and finishes on [currentId]
  /// itself. That is Next pressed on the last row, which starts the list
  /// again. A list that runs out by itself just stops, so one item
  /// rolling into the next leaves it off.
  static List<QueueItem> rowsAfter(
    List<QueueItem> items,
    String? currentId, {
    bool wrap = false,
  }) {
    final at = items.indexWhere((i) => i.id == currentId);
    if (at < 0) return const [];
    return [...items.skip(at + 1), if (wrap) ...items.take(at + 1)];
  }

  /// The rows above [currentId], nearest first. Unlike [rowsAfter] this
  /// never wraps: going back from the first row has nowhere to go.
  static List<QueueItem> rowsBefore(List<QueueItem> items, String? currentId) {
    final at = items.indexWhere((i) => i.id == currentId);
    if (at < 0) return const [];
    return items.take(at).toList().reversed.toList();
  }

  /// The first of [rows] that can be started, given the chance.
  ///
  /// A row with no file yet is not passed over for that alone: [prepare]
  /// is asked to get it a stream first, as a tap on the row would. Moving
  /// on to whichever row happened to be downloaded is what made the
  /// order on screen stop being the order things played in.
  ///
  /// Only a row that still cannot start is left behind. A failed one is
  /// not tried at all, for the same reason the list does not offer it as
  /// something to tap.
  static Future<QueueItem?> firstStartable(
    List<QueueItem> rows,
    Future<void> Function(QueueItem row) prepare,
  ) async {
    for (final row in rows) {
      if (!row.canStartNow && row.state != ItemState.failed) {
        await prepare(row);
      }
      if (row.canStartNow) return row;
    }
    return null;
  }
}
