import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../models/queue_item.dart';
import '../core/debug_logger.dart';
import '../core/settings_service.dart';
import '../storage/storage_service.dart';
import '../ytdlp/youtube_url.dart';
import '../ytdlp/ytdlp_backend.dart';
import 'queue_order.dart';

/// Outcome of [DownloadManager.add], so the caller can tell the user
/// whether anything actually happened.
enum AddOutcome { added, duplicate, rejected }

class AddResult {
  final AddOutcome outcome;
  final QueueItem? item;

  const AddResult(this.outcome, [this.item]);
}

/// Owns the queue: its order, its persistence, and the one download
/// allowed to run at a time.
///
/// Downloads are serialised deliberately. Two yt-dlp runs on a phone
/// compete for the radio and for CPU during the ffmpeg merge, and the
/// result is that neither finishes soon — which matters when the user
/// queued three videos and wants the first one playable now.
class DownloadManager extends ChangeNotifier {
  static const _tag = 'DownloadManager';

  DownloadManager(this._backend);

  final YtdlpBackend _backend;
  final _items = <QueueItem>[];

  YtdlpDownload? _current;
  String? _currentItemId;

  /// Pauses the runner without touching the queue. A download already in
  /// flight is left to finish.
  bool _paused = false;

  /// The item the player currently holds, or null. Set by the player, and
  /// used only to order the queue around the playhead: a share lands
  /// after it, and downloads run from it outwards.
  String? nowPlayingId;

  bool _loaded = false;
  Timer? _saveDebounce;

  List<QueueItem> get items => List.unmodifiable(_items);
  bool get isPaused => _paused;
  bool get isLoaded => _loaded;
  String? get downloadingId => _currentItemId;

  int get queuedCount =>
      _items.where((i) => i.state == ItemState.queued).length;

  /// Paths the queue still claims, so the cache sweeper knows what to spare.
  Set<String> get claimedPaths =>
      _items.map((i) => i.filePath).whereType<String>().toSet();

  QueueItem? byId(String id) {
    for (final item in _items) {
      if (item.id == id) return item;
    }
    return null;
  }

  Future<void> load() async {
    if (_loaded) return;
    try {
      final file = await StorageService.instance.queueFile();
      if (await file.exists()) {
        final raw = jsonDecode(await file.readAsString());
        if (raw is List) {
          _items
            ..clear()
            ..addAll(raw
                .whereType<Map>()
                .map((m) => QueueItem.fromJson(m.cast<String, dynamic>())));
        }
      }
    } catch (e, s) {
      // A corrupt queue file must not brick the app; an empty queue is
      // recoverable, a crash loop on launch is not.
      DebugLogger.error(_tag, e, s);
    }
    await _reconcileWithDisk();
    _loaded = true;
    notifyListeners();
    unawaited(_pump());
  }

  /// Drops file references that no longer resolve. Files disappear when
  /// the user clears the cache from another entry point, or when Android
  /// reclaims storage, and a "ready" item pointing at nothing would fail
  /// confusingly at play time instead of visibly here.
  Future<void> _reconcileWithDisk() async {
    for (final item in _items) {
      final path = item.filePath;
      if (path == null) continue;
      if (await File(path).exists()) continue;
      item
        ..filePath = null
        ..fileSizeBytes = null
        ..progress = 0
        ..state = ItemState.queued;
    }
  }

  /// Queues [rawUrl]. Duplicates are reported rather than added twice —
  /// sharing the same video from YouTube a second time is far more often
  /// a slip than a request for two copies.
  Future<AddResult> add(String rawUrl) async {
    final extracted = YoutubeUrl.firstUrlIn(rawUrl) ?? rawUrl.trim();
    if (!extracted.startsWith('http')) {
      return const AddResult(AddOutcome.rejected);
    }
    final url = YoutubeUrl.canonicalize(extracted);

    for (final existing in _items) {
      if (existing.url == url) return AddResult(AddOutcome.duplicate, existing);
    }

    final item = QueueItem.fresh(url)
      ..videoId = YoutubeUrl.videoIdOf(url);
    // Straight after whatever is playing, never on top of it: a video
    // shared in from another app is the next thing to watch, not a
    // reason to interrupt the one already running.
    _items.insert(QueueOrder.insertIndex(_items, nowPlayingId), item);
    notifyListeners();
    _scheduleSave();
    unawaited(_pump());
    return AddResult(AddOutcome.added, item);
  }

  Future<void> remove(String id) async {
    final item = byId(id);
    if (item == null) return;
    if (_currentItemId == id) await _cancelCurrent();
    await StorageService.instance.deleteFile(item.filePath);
    _items.removeWhere((i) => i.id == id);
    notifyListeners();
    _scheduleSave();
    unawaited(_pump());
  }

  void reorder(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= _items.length) return;
    // ReorderableListView reports the target index as measured before the
    // dragged row is lifted out, so a downward move is one too high.
    var target = newIndex;
    if (target > oldIndex) target -= 1;
    if (target < 0) target = 0;
    if (target >= _items.length) target = _items.length - 1;
    if (target == oldIndex) return;

    final item = _items.removeAt(oldIndex);
    _items.insert(target, item);
    notifyListeners();
    _scheduleSave();
  }

  /// Switches an item between video and audio.
  ///
  /// Video-file → audio playback is free: the file already holds the
  /// audio, so the change is purely how it is presented. Audio-file →
  /// video is not, because the video stream was never fetched — that case
  /// discards the file and re-queues.
  Future<void> setMode(String id, PlaybackMode mode) async {
    final item = byId(id);
    if (item == null || item.mode == mode) return;

    final refetch = item.needsRefetchFor(mode) || _currentItemId == id;
    item.mode = mode;

    if (_currentItemId == id) {
      // The running download is fetching the wrong streams now.
      await _cancelCurrent();
      item
        ..state = ItemState.queued
        ..progress = 0;
    } else if (refetch) {
      await StorageService.instance.deleteFile(item.filePath);
      item
        ..filePath = null
        ..fileSizeBytes = null
        ..audioOnlyFile = false
        ..positionSeconds = 0
        ..progress = 0
        ..state = ItemState.queued;
    }
    notifyListeners();
    // Written straight away rather than debounced: this is a deliberate
    // choice by the user, it happens rarely, and it is exactly the kind
    // of change that must survive the app being closed right after.
    await save();
    if (refetch) unawaited(_pump());
  }

  Future<void> retry(String id) async {
    final item = byId(id);
    if (item == null || item.state == ItemState.downloading) return;
    item
      ..state = ItemState.queued
      ..error = null
      ..upgradeSuggested = false
      ..progress = 0;
    notifyListeners();
    _scheduleSave();
    unawaited(_pump());
  }

  /// Re-queues every item whose file is gone, after a cache clear.
  /// Empties the queue: every entry gone, nothing left to fetch.
  ///
  /// This used to put each entry back to queued instead, which handed the
  /// whole list straight back to [_pump] -- so deleting the downloads to
  /// reclaim space started fetching every one of them again, and reclaimed
  /// nothing. Clearing space has to end with the space cleared.
  ///
  /// Cancel first: [_cancelCurrent] puts the item it stops back in the
  /// queue, so a clear before it would leave that one entry behind.
  Future<void> clearAll() async {
    await _cancelCurrent();
    _items.clear();
    notifyListeners();
    // Mark it owed before flushing. [flush] writes only what [_scheduleSave]
    // has marked dirty, so clearing and flushing on its own emptied the list
    // in memory and left every entry sitting in the queue file -- which the
    // next launch read back and started downloading again.
    _scheduleSave();
    await flush();
  }

  void setPaused(bool paused) {
    if (_paused == paused) return;
    _paused = paused;
    notifyListeners();
    if (!paused) unawaited(_pump());
  }

  Future<void> cancelCurrent() => _cancelCurrent();

  void rememberPosition(String id, int seconds) {
    final item = byId(id);
    if (item == null || item.positionSeconds == seconds) return;
    item.positionSeconds = seconds;
    _scheduleSave();
  }

  Future<void> _cancelCurrent() async {
    final current = _current;
    if (current == null) return;
    _current = null;
    final id = _currentItemId;
    _currentItemId = null;
    await current.cancel();
    final item = id == null ? null : byId(id);
    if (item != null && item.state == ItemState.downloading) {
      item
        ..state = ItemState.queued
        ..progress = 0;
    }
    notifyListeners();
  }

  /// Starts the next queued item, if nothing is already running.
  Future<void> _pump() async {
    if (_paused || _current != null || !_loaded) return;

    final next = QueueOrder.nextToDownload(_items, nowPlayingId);
    if (next == null) return;

    if (!await _backend.isAvailable()) {
      DebugLogger.log(_tag, 'backend unavailable; leaving queue idle');
      return;
    }

    final item = next;
    final directory = (await StorageService.instance.root()).path;
    item
      ..state = ItemState.downloading
      ..progress = 0
      ..error = null;
    _currentItemId = item.id;
    notifyListeners();

    final download = _backend.start(
      url: item.url,
      directory: directory,
      mode: item.mode,
      // Read now rather than when the item was queued, so changing
      // the setting affects everything still waiting.
      quality: SettingsService.instance.downloadQuality,
      onProgress: (progress) {
        // A progress tick for a download that has since been cancelled
        // must not resurrect its row.
        if (_currentItemId != item.id) return;
        if (progress.fraction != null) item.progress = progress.fraction!;
        notifyListeners();
      },
    );
    _current = download;

    try {
      final result = await download.done;
      item
        ..state = ItemState.ready
        ..filePath = result.filePath
        ..title = result.title ?? item.title
        ..videoId = result.videoId ?? item.videoId
        ..durationSeconds = result.durationSeconds ?? item.durationSeconds
        ..fileSizeBytes = result.fileSizeBytes
        ..audioOnlyFile = item.mode == PlaybackMode.audio
        ..progress = 1
        ..error = null;
      DebugLogger.log(_tag, 'ready: ${item.title}');
    } on YtdlpCancelled {
      // _cancelCurrent already put the item back in the queue; a mode
      // switch or a removal is driving this, not a failure.
      DebugLogger.log(_tag, 'cancelled: ${item.url}');
    } on YtdlpException catch (e) {
      item
        ..state = ItemState.failed
        ..error = e.message
        ..upgradeSuggested = e.upgradeSuggested;
      DebugLogger.log(_tag, 'failed: ${item.url}: ${e.message}');
    } catch (e, s) {
      item
        ..state = ItemState.failed
        ..error = '$e';
      DebugLogger.error(_tag, e, s);
    } finally {
      if (_currentItemId == item.id) {
        _current = null;
        _currentItemId = null;
      }
      notifyListeners();
      _scheduleSave();
    }

    await _pump();
  }

  /// Writes are debounced because progress ticks arrive several times a
  /// second and the queue file is not worth rewriting that often.
  /// True while a debounced save is still owed, so [flush] knows
  /// whether there is anything to write.
  bool _dirty = false;

  void _scheduleSave() {
    _dirty = true;
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(milliseconds: 400), () {
      unawaited(save());
    });
  }

  /// Writes a pending save now instead of waiting out the debounce.
  ///
  /// Android kills a backgrounded process whenever it likes, and the
  /// debounce is longer than the gap between the last tap and the app
  /// going away — so without this, the final change of a session is the
  /// one that gets lost. That is how a mode switch, or the position a
  /// long item reached, could vanish on reopen.
  Future<void> flush() async {
    _saveDebounce?.cancel();
    _saveDebounce = null;
    if (!_dirty) return;
    await save();
  }

  Future<void> save() async {
    _dirty = false;
    try {
      final file = await StorageService.instance.queueFile();
      await file.writeAsString(
        jsonEncode(_items.map((i) => i.toJson()).toList()),
      );
    } catch (e, s) {
      DebugLogger.error(_tag, e, s);
      // Unwritten, so still owed — a later flush should try again.
      _dirty = true;
    }
  }

  @override
  void dispose() {
    // Cancelling the debounce alone would throw away a save that is
    // still owed, so write it first.
    unawaited(flush());
    super.dispose();
  }
}
