import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../models/media_queue.dart';
import '../../models/queue_item.dart';
import '../core/debug_logger.dart';
import '../core/settings_service.dart';
import '../playback/loudness.dart';
import '../ytdlp/desktop_tools.dart';
import '../storage/storage_service.dart';
import '../ytdlp/resolution_probe.dart';
import '../ytdlp/youtube_url.dart';
import '../ytdlp/ytdlp_backend.dart';
import '../ytdlp/ytdlp_errors.dart';
import 'queue_order.dart';
import 'retry_policy.dart';

/// Outcome of [DownloadManager.add], so the caller can tell the user
/// whether anything actually happened.
enum AddOutcome {
  added,
  duplicate,
  rejected,

  /// The link held many videos. Nothing has been queued: the expanded
  /// list is on [AddResult.playlist] and the caller has to put it to the
  /// user before any of it lands, because "add a link" and "add 237
  /// links" are not the same request.
  playlist,

  /// The playlist probe failed; [AddResult.message] says why.
  failed,
}

class AddResult {
  final AddOutcome outcome;

  /// The item added, or for [AddOutcome.duplicate] the one already
  /// queued, which may be in a different queue from the one asked for:
  /// see its [QueueItem.queueId].
  final QueueItem? item;

  /// The expanded list, when [outcome] is [AddOutcome.playlist].
  final PlaylistInfo? playlist;

  /// Why the add failed, when [outcome] is [AddOutcome.failed].
  final String? message;

  /// The start time the link carried, in seconds, which [item] now
  /// starts from. Null when it carried none.
  final int? startSeconds;

  const AddResult(this.outcome, [this.item, this.startSeconds])
      : playlist = null,
        message = null;

  const AddResult.expanded(PlaylistInfo this.playlist)
      : outcome = AddOutcome.playlist,
        item = null,
        message = null,
        startSeconds = null;

  const AddResult.failed(String this.message)
      : outcome = AddOutcome.failed,
        item = null,
        playlist = null,
        startSeconds = null;
}

/// Where a batch of items lands in an existing queue.
///
/// A share has exactly one sensible answer — [afterPlaying] — and so
/// needs no choice. A queue arriving whole from another device does not:
/// the same list can be meant as a replacement for what is here, as more
/// to watch afterwards, or as something to get to first, and only the
/// user knows which.
enum QueuePlacement {
  /// Straight after whatever is playing, which is where a shared link
  /// goes. See [QueueOrder.insertIndex].
  afterPlaying,

  /// The top of the queue, ahead of everything — including whatever is
  /// playing.
  head,

  /// The bottom, after everything already queued.
  end,

  /// Empties the queue first, so the arriving list is the whole of it.
  /// Downloaded files are left alone; Settings → Storage is where those
  /// are reclaimed, and losing them to a hand-off nobody asked to be
  /// destructive would be a nasty surprise.
  replace,
}

/// Outcome of [DownloadManager.addAll].
class AddAllResult {
  final List<QueueItem> added;

  /// Entries skipped because the queue already held them. A playlist
  /// added twice, or one overlapping another, is common enough that the
  /// count is worth reporting rather than silently swallowing.
  final int duplicates;

  const AddAllResult(this.added, this.duplicates);
}

/// Owns the queues: their order, their persistence, and the one download
/// allowed to run at a time.
///
/// Every video is in [items], one list across all the queues, with its
/// [QueueItem.queueId] saying which it belongs to; a queue's own order
/// is the order its videos have in that list. That keeps a link in one
/// place only, however many queues there are: yt-dlp names a file after
/// the video, so two rows for one link would be two rows over one file,
/// and removing either would delete the other's.
///
/// Downloads are serialised deliberately. Two yt-dlp runs on a phone
/// compete for the radio and for CPU during the ffmpeg merge, and the
/// result is that neither finishes soon — which matters when the user
/// queued three videos and wants the first one playable now.
class DownloadManager extends ChangeNotifier {
  static const _tag = 'DownloadManager';

  /// [retryDelay] decides how long to wait before each automatic retry,
  /// and returns null once they are spent. Injected rather than called
  /// statically so a schedule that takes twenty seconds in life can be
  /// exercised in milliseconds by a test.
  /// [reachable] decides whether a resolved stream is one the player can
  /// actually open. Injected so tests need no network.
  DownloadManager(
    this._backend, {
    Duration? Function(int retriesSoFar)? retryDelay,
    Future<bool> Function(StreamSource)? reachable,
  })  : _retryDelay = retryDelay ?? RetryPolicy.delayAfter,
        _reachable = reachable ?? _fetchable;

  final YtdlpBackend _backend;
  final Duration? Function(int retriesSoFar) _retryDelay;
  final Future<bool> Function(StreamSource) _reachable;

  /// Asks the CDN for one byte.
  ///
  /// Resolving a URL and being *served* by it are different things. A
  /// signed media URL can come back from a perfectly successful probe
  /// and then answer 403 to the player — the signature did not cover
  /// this client, the edge refuses, the token has already been spent.
  /// Handed to mpv, that failure is silent: the stream opens, buffers,
  /// and produces nothing, so the user waits longer than if the feature
  /// had never existed.
  ///
  /// One range request settles it in a few hundred milliseconds, which
  /// is cheap against the seconds the probe itself took.
  static Future<bool> _fetchable(StreamSource source) async {
    try {
      final request = http.Request('GET', Uri.parse(source.url))
        ..headers.addAll({...source.headers, 'Range': 'bytes=0-0'})
        ..followRedirects = true;
      final response = await http.Client()
          .send(request)
          .timeout(const Duration(seconds: 6));
      // Drained rather than read: the body is one byte and the socket
      // should not be left open on a request made only for its status.
      unawaited(response.stream.drain<void>().catchError((Object _) {}));
      return response.statusCode >= 200 && response.statusCode < 300;
    } catch (_) {
      // No network, DNS, TLS, timeout — all the same answer here.
      return false;
    }
  }
  final _items = <QueueItem>[];

  /// The queues, the default first, then in the order they were made.
  final _queues = <MediaQueue>[MediaQueue(id: MediaQueue.defaultId)];

  /// The queue on screen, which is also where a link goes when nothing
  /// says otherwise. Persisted, so the app opens on it again.
  String _activeQueueId = MediaQueue.defaultId;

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

  /// Pending automatic retries, by item id. Held so removing an item, or
  /// the user retrying it by hand, cancels the wait rather than racing
  /// it — a stale timer firing after a removal would re-queue a row the
  /// list no longer has.
  final _retryTimers = <String, Timer>{};

  /// When each in-flight item started, so the log can say which of the
  /// two routes to playback actually won and by how much. The whole
  /// feature is a race; without numbers a lost race and a broken path
  /// look identical.
  final _raceClocks = <String, Stopwatch>{};

  /// Preview resolutions in flight, by item id, so two callers asking
  /// for the same item share one round trip instead of racing.
  final _previewWork = <String, Future<void>>{};

  /// How many times each item has been restarted.
  ///
  /// A download and a preview probe both outlive the call that started
  /// them, and [restart] exists precisely to disown work that is still
  /// running. Cancelling the process covers the common case; this covers
  /// the rest — a probe part-way through its own retries, a download
  /// that finished in the instant between the cancel and the wipe. Each
  /// of those compares the number it started with against this one, and
  /// a result from a previous life is dropped rather than applied to a
  /// row the user has already asked to start over.
  final _epochs = <String, int>{};

  int _epochOf(String id) => _epochs[id] ?? 0;

  /// Whether a stream preview may be resolved at all right now. Set by
  /// the owner from the user's setting and the connection in use; the
  /// queue itself has no business knowing about Wi-Fi.
  ///
  /// Null means no, which is the safe answer before anything wires it.
  bool Function()? previewAllowed;

  /// What the queue is currently fetching at.
  ///
  /// Pushed in by the owner through [applyDownloadChoice] rather than
  /// read from settings here, for the same reason [previewAllowed] is a
  /// callback: this is the user's tier for the connection in use, and
  /// which connection that is is not the queue's business.
  ///
  /// Null until the owner first arms it, which it does before anything
  /// can be fetched. [DownloadChoice.best] until then — what the app did
  /// when there was one tier for every connection.
  DownloadChoice? _choice;

  /// The tier in force. Never null, so [_runOne] always has an answer.
  DownloadChoice get downloadChoice => _choice ?? DownloadChoice.best;

  /// H.264 ahead of a better picture in another codec, always. Phones
  /// decode it in hardware and, on most models, the newer codecs on the
  /// CPU: heat and battery for a picture no better on a phone screen. The
  /// cost is that YouTube's H.264 stops at 1080p; the quality menu still
  /// fetches more for one video when asked.
  static const _preferH264 = true;

  /// Called when an item's file lands, so the player can swap a stream
  /// it is part-way through for the real thing.
  ///
  /// Returns when the swap is done, and the queue waits for it before
  /// starting the next download — see [_runOne].
  Future<void> Function(QueueItem item)? onReady;

  /// Called when a copy fetched by [switchResolution] has become an
  /// item's file, so the player can move onto it. The old file is
  /// deleted once this returns.
  Future<void> Function(QueueItem item)? onFileReplaced;

  /// Called when [mergeSplitFiles] has made one file of an item's two,
  /// so the player can move onto it. Falls back to [onFileReplaced].
  Future<void> Function(QueueItem item)? onMerged;

  /// Joins a picture file and a sound file into one file, true when it
  /// did. Set where a video download is two files (iOS, which has no
  /// ffmpeg to merge them as the download finishes); see
  /// [mergeSplitFiles]. Left null elsewhere.
  Future<bool> Function(String video, String audio, String out, [int? seconds])?
      mergeFiles;

  /// Merges one at a time: each is a long write to the same disk.
  Future<void> _mergeChain = Future.value();

  /// Called on every progress report of a download that is fetching a
  /// picture of its own, so a player streaming that item can move onto
  /// the picture before the merged file exists.
  void Function(QueueItem item, GrowingPicture picture)? onPicture;

  /// Whether a picture size may be checked for or fetched right now. Set
  /// by the owner from the connection: a size is hundreds of megabytes,
  /// and not something to spend a data plan on.
  ///
  /// Null means no, as with [previewAllowed].
  bool Function()? switchAllowed;

  /// Copies being fetched at another resolution, by item id.
  final _switches = <String, _Switch>{};

  /// The resolution [id] is being fetched at, while it is.
  Resolution? switchingTo(String id) => _switches[id]?.to;

  /// How far that has got, 0..1, or null before yt-dlp knows the size.
  double? switchProgress(String id) => _switches[id]?.progress;

  /// Resolution checks in flight, by item id, so callers share one.
  final _asking = <String, Future<Map<Resolution, String>>>{};

  /// Asks YouTube which resolutions [id]'s video has, reading its page
  /// and no media, and saves the answer on the item. See
  /// [ResolutionProbe] and [QueueItem.resolutions].
  ///
  /// Throws [YtdlpException] when the page cannot be read, or when
  /// [switchAllowed] says no; the next ask tries again.
  Future<Map<Resolution, String>> checkResolutions(String id) {
    final item = byId(id);
    if (item == null) return Future.value(const {});
    final known = item.resolutions;
    if (known != null) return Future.value(known);
    if (!(switchAllowed?.call() ?? false)) {
      return Future.error(const YtdlpException('Sizes are on Wi-Fi only.'));
    }
    return _asking[id] ??= () async {
      try {
        final found = await _backend.resolutions(item.url);
        item.resolutions = found;
        _scheduleSave();
        DebugLogger.log(
            _tag,
            'offered ${found.entries.map((e) => '${e.key.label} (${e.value})').join(', ')}: '
            '${item.title}');
        return found;
      } finally {
        _asking.remove(id);
        _notify();
      }
    }();
  }

  /// [checkResolutions] in the background, for an item that has just
  /// started playing, so the quality menu is ready before it is opened.
  /// A failure is only logged: opening the menu asks again.
  ///
  /// Only once its file is here. Nothing can be switched before then,
  /// and on Android the download of a picture brings the answer with it.
  void prefetchResolutions(String id) {
    final item = byId(id);
    if (item == null || !item.isPlayable || item.resolutions != null) return;
    // Not on mobile data, where nothing it finds could be fetched.
    if (!(switchAllowed?.call() ?? false)) return;
    unawaited(checkResolutions(id).then<void>((_) {}, onError: (Object e) {
      DebugLogger.log(_tag, 'could not check resolutions: $e');
    }));
  }

  /// True once [dispose] has run.
  ///
  /// A download, a retry timer and a preview probe all outlive the call
  /// that started them, and any of the three can land after the app has
  /// torn its services down. Notifying then throws, so every
  /// notification goes through [_notify] rather than straight to
  /// [notifyListeners].
  bool _disposed = false;

  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }

  /// Every video, in every queue. For anything that does not care which
  /// queue a video is in: the downloader, the download notice, finding
  /// an item by id. What a queue holds is [itemsOf].
  List<QueueItem> get items => List.unmodifiable(_items);

  List<MediaQueue> get queues => List.unmodifiable(_queues);

  String get activeQueueId => _activeQueueId;

  MediaQueue get activeQueue => queueById(_activeQueueId)!;

  MediaQueue? queueById(String? id) {
    for (final queue in _queues) {
      if (queue.id == id) return queue;
    }
    return null;
  }

  /// The videos in queue [queueId], in play order.
  List<QueueItem> itemsOf(String queueId) =>
      List.unmodifiable(_items.where((i) => i.queueId == queueId));

  /// The videos in the queue on screen.
  List<QueueItem> get activeItems => itemsOf(_activeQueueId);

  /// The queue [itemId] is in, or null when it is in none.
  String? queueIdOf(String? itemId) =>
      itemId == null ? null : byId(itemId)?.queueId;

  /// Shows queue [id], which is also where links go from now on.
  void selectQueue(String id) {
    if (id == _activeQueueId || queueById(id) == null) return;
    _activeQueueId = id;
    _notify();
    _scheduleSave();
  }

  /// Adds an empty queue called [name] at the end, and returns it. Not
  /// shown by itself: the caller decides whether to [selectQueue] it.
  MediaQueue createQueue(String name) {
    final queue = MediaQueue(id: MediaQueue.newId(), name: name.trim());
    _queues.add(queue);
    DebugLogger.log(_tag, 'new queue ${queue.id}');
    _notify();
    _scheduleSave();
    return queue;
  }

  void renameQueue(String id, String name) {
    final queue = queueById(id);
    final trimmed = name.trim();
    if (queue == null || trimmed.isEmpty || queue.name == trimmed) return;
    queue.name = trimmed;
    _notify();
    _scheduleSave();
  }

  /// Takes queue [id] away. Its videos go to the end of the default
  /// queue when [keepItems] is set, and are removed with their files
  /// when it is not. The default queue itself cannot be deleted.
  ///
  /// The caller unloads the player first when it holds one of the videos
  /// being removed, as for [remove].
  Future<void> deleteQueue(String id, {required bool keepItems}) async {
    final queue = queueById(id);
    if (queue == null || queue.isDefault) return;
    // Unlisted before anything here waits. Removing the videos waits on
    // a download being cancelled and files being deleted, and a link
    // shared in that time would otherwise be put in this queue, after
    // its rows were collected and before it was gone: in no queue at all,
    // never fetched, and refused as a duplicate if shared again.
    _queues.remove(queue);
    if (_activeQueueId == id) _activeQueueId = MediaQueue.defaultId;
    final rows = itemsOf(id);
    if (keepItems) {
      for (final item in rows) {
        _place(item, MediaQueue.defaultId, QueuePlacement.end);
      }
    } else {
      await removeAll(rows.map((i) => i.id));
    }
    DebugLogger.log(_tag,
        'deleted queue $id, ${rows.length} videos ${keepItems ? 'kept' : 'removed'}');
    _notify();
    await save();
  }

  /// Moves video [itemId] into queue [toQueueId], to where [placement]
  /// says. Returns false when either is unknown, or it is there already.
  ///
  /// Only the row moves. The file, the position, a download in flight
  /// and the player holding it all carry on: the player follows the
  /// queue of whatever it is playing, so it plays on into this one.
  bool moveItem(
    String itemId,
    String toQueueId, {
    QueuePlacement placement = QueuePlacement.end,
  }) {
    final item = byId(itemId);
    if (item == null || queueById(toQueueId) == null) return false;
    if (item.queueId == toQueueId) return false;
    _place(item, toQueueId, placement);
    _notify();
    _scheduleSave();
    return true;
  }

  /// Takes [item] out of wherever it is in the list and puts it in queue
  /// [queueId] at [placement]. [QueuePlacement.replace] reads as [head]:
  /// emptying a queue is not something a move does.
  void _place(QueueItem item, String queueId, QueuePlacement placement) {
    _items.remove(item);
    final rows = _items.where((i) => i.queueId == queueId).toList();
    final index = switch (placement) {
      QueuePlacement.afterPlaying => QueueOrder.insertIndex(rows, nowPlayingId),
      QueuePlacement.head || QueuePlacement.replace => 0,
      QueuePlacement.end => rows.length,
    };
    _insertInto(queueId, index, item);
  }

  /// Puts [item] at [index] among queue [queueId]'s videos, which must
  /// not include it already.
  ///
  /// A queue that has gone since the caller chose it -- deleted while a
  /// playlist was being read, say -- stands for the one on screen.
  void _insertInto(String requested, int index, QueueItem item) {
    final queueId = queueById(requested)?.id ?? _activeQueueId;
    item.queueId = queueId;
    final rows = _items.where((i) => i.queueId == queueId).toList();
    final int at;
    if (rows.isEmpty) {
      at = _items.length;
    } else if (index >= rows.length) {
      at = _items.indexOf(rows.last) + 1;
    } else {
      at = _items.indexOf(rows[index < 0 ? 0 : index]);
    }
    _items.insert(at, item);
  }

  /// Marks [id] as played to its end. See [QueueItem.played].
  void markPlayed(String id) {
    final item = byId(id);
    if (item == null || item.played) return;
    item.played = true;
    _scheduleSave();
    _notify();
  }

  bool get isPaused => _paused;
  bool get isLoaded => _loaded;
  String? get downloadingId => _currentItemId;

  int get queuedCount =>
      _items.where((i) => i.state == ItemState.queued).length;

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
    await _loadQueues();
    await _reconcileWithDisk();
    _loaded = true;
    // Videos left as two files by a build from before they were merged,
    // or by a merge that did not finish.
    await _sweepMergeLeftovers();
    for (final item in _items) {
      mergeSplitFiles(item);
    }
    // These rows were written under whatever tier was in force when the
    // app was last closed, which is not necessarily the one it has just
    // opened on. Nothing is running yet, so there is nothing to park —
    // the switch alone is enough.
    if (_repointWaiting(downloadChoice)) _scheduleSave();
    _notify();
    unawaited(_pump());
  }

  /// Reads the queues' names, and puts any video naming a queue that is
  /// not among them back in the default one. A missing or unreadable
  /// file leaves just the default, which is every queue file from before
  /// there were others.
  Future<void> _loadQueues() async {
    try {
      final file = await StorageService.instance.queuesFile();
      if (await file.exists()) {
        final raw = jsonDecode(await file.readAsString());
        if (raw is Map) {
          final listed = raw['queues'];
          if (listed is List) {
            for (final queue in listed.map(MediaQueue.fromJson)) {
              if (queue == null) continue;
              final known = queueById(queue.id);
              if (known == null) {
                _queues.add(queue);
              } else {
                known.name = queue.name;
              }
            }
          }
          final active = raw['active'];
          if (active is String && queueById(active) != null) {
            _activeQueueId = active;
          }
        }
      }
    } catch (e, s) {
      DebugLogger.error(_tag, e, s);
    }
    // A video naming a queue the names file does not list: the names
    // file was lost or could not be read, since deleting a queue empties
    // it first. The queue is put back, untitled, rather than its videos
    // being folded into the default one, which the next save would make
    // permanent.
    for (final item in _items) {
      if (item.queueId.isEmpty) item.queueId = MediaQueue.defaultId;
      if (queueById(item.queueId) == null) {
        DebugLogger.log(_tag, 'restoring unnamed queue ${item.queueId}');
        _queues.add(MediaQueue(id: item.queueId));
      }
    }
  }

  /// Drops file references that no longer resolve. Files disappear when
  /// the user clears the cache from another entry point, or when Android
  /// reclaims storage, and a "ready" item pointing at nothing would fail
  /// confusingly at play time instead of visibly here.
  Future<void> _reconcileWithDisk() async {
    final storage = StorageService.instance;
    for (final item in _items) {
      final path = item.filePath;
      if (path == null) continue;
      // iOS moves an app's container to a new path when the app is
      // updated, so a path written by the last version names a folder
      // that no longer exists while the file sits safely in the new one.
      final found = await storage.locate(path);
      final audio = item.audioPath;
      final foundAudio = audio == null ? null : await storage.locate(audio);
      if (found != null && (audio == null || foundAudio != null)) {
        item
          ..filePath = found
          ..audioPath = foundAudio;
        continue;
      }
      item
        ..filePath = null
        ..audioPath = null
        ..fileSizeBytes = null
        ..progress = 0
        ..state = ItemState.queued;
    }
  }

  /// Queues [rawUrl]. Duplicates are reported rather than added twice —
  /// sharing the same video from YouTube a second time is far more often
  /// a slip than a request for two copies.
  ///
  /// A link that holds many videos does not queue anything here. It comes
  /// back as [AddOutcome.playlist] carrying the expanded list, for the
  /// caller to confirm and then pass to [addAll]. Set [expand] false to
  /// take such a link at face value and queue it as a single item.
  ///
  /// Expanding costs a network round trip, so this can take seconds on a
  /// long channel; callers should show the user something meanwhile.
  ///
  /// It goes into queue [queueId], or the one on screen when that is
  /// null. A link already in any queue is a duplicate, wherever it is.
  Future<AddResult> add(
    String rawUrl, {
    bool expand = true,
    String? queueId,
  }) async {
    final target = queueById(queueId)?.id ?? _activeQueueId;
    final extracted = YoutubeUrl.firstUrlIn(rawUrl) ?? rawUrl.trim();
    if (!extracted.startsWith('http')) {
      return const AddResult(AddOutcome.rejected);
    }

    if (expand && _holdsManyVideos(extracted)) {
      try {
        final info = await _backend.expand(extracted);
        // A list of one is just that video. Asking "add all 1 video?"
        // would be a dialog that only ever has one sensible answer.
        if (info.entries.length == 1) {
          return _addOne(info.entries.single.url,
              entry: info.entries.single, queueId: target);
        }
        return AddResult.expanded(info);
      } on YtdlpException catch (e) {
        DebugLogger.log(_tag, 'expand failed for $extracted: ${e.message}');
        return AddResult.failed(briefError(e));
      }
    }

    return _addOne(extracted, queueId: target);
  }

  /// Whether [url] is worth a probe. Only shapes [YoutubeUrl] is sure
  /// about: an unrecognised site is left alone rather than paying a round
  /// trip on every paste to learn what it already handles correctly.
  static bool _holdsManyVideos(String url) {
    final kind = YoutubeUrl.kindOf(url);
    return kind == LinkKind.playlist || kind == LinkKind.channel;
  }

  /// Queues exactly one URL, filling in what an expanded [entry] already
  /// told us so the row is not a bare URL until the download starts.
  AddResult _addOne(
    String rawUrl, {
    PlaylistEntry? entry,
    required String queueId,
  }) {
    final url = YoutubeUrl.canonicalize(rawUrl);
    // Read before it is lost: the canonical URL has no start time, so
    // that the same video shared from two points is still one item.
    final start = YoutubeUrl.startSecondsOf(rawUrl);

    for (final existing in _items) {
      if (existing.url == url) {
        // Shared again from a chosen point: that point is the newer
        // wish than wherever it was left.
        if (start != null) rememberPosition(existing.id, start);
        return AddResult(AddOutcome.duplicate, existing, start);
      }
    }

    final item = _itemFor(url, entry);
    if (start != null) item.positionSeconds = start;
    // Straight after whatever is playing, never on top of it: a video
    // shared in from another app is the next thing to watch, not a
    // reason to interrupt the one already running. In a queue other than
    // the one playing, that is its top.
    _insertInto(queueId,
        QueueOrder.insertIndex(itemsOf(queueId), nowPlayingId), item);
    _notify();
    _scheduleSave();
    unawaited(_pump());
    return AddResult(AddOutcome.added, item, start);
  }

  /// Queues every entry of a playlist the user has accepted, or of a
  /// queue scanned from another device.
  ///
  /// Unlike repeated single adds, which stack newest-nearest-the-playhead,
  /// these go in listed order: a playlist's order is the thing the user
  /// picked it for, and reversing it would be wrong in a way a queue of
  /// unrelated shares never is.
  ///
  /// [placement] decides where the run lands. It defaults to where a
  /// share goes, which is what a playlist wants.
  ///
  /// Into queue [queueId], or the one on screen when that is null.
  /// [QueuePlacement.replace] empties that queue only.
  Future<AddAllResult> addAll(
    List<PlaylistEntry> entries, {
    PlaybackMode? mode,
    QueuePlacement placement = QueuePlacement.afterPlaying,
    String? queueId,
  }) async {
    final target = queueById(queueId)?.id ?? _activeQueueId;
    // Before the duplicate check below, so replacing a queue with one
    // that overlaps it is not read as adding nothing.
    if (placement == QueuePlacement.replace) {
      await removeAll(itemsOf(target).map((i) => i.id));
    }

    final added = <QueueItem>[];
    var duplicates = 0;
    final rows = itemsOf(target);
    var at = switch (placement) {
      QueuePlacement.afterPlaying => QueueOrder.insertIndex(rows, nowPlayingId),
      QueuePlacement.head || QueuePlacement.replace => 0,
      QueuePlacement.end => rows.length,
    };

    for (final entry in entries) {
      final url = YoutubeUrl.canonicalize(entry.url);
      // Against the live list, so a playlist that lists the same video
      // twice is caught by the same check that catches one already queued.
      final existing = _items.where((i) => i.url == url).firstOrNull;
      if (existing != null) {
        // A replacement is this queue becoming exactly that list, so one
        // of its videos sitting in another queue is brought over rather
        // than left out. Anywhere else it stays where the user put it.
        if (placement == QueuePlacement.replace &&
            existing.queueId != target) {
          _items.remove(existing);
          _insertInto(target, at++, existing);
          added.add(existing);
          continue;
        }
        duplicates++;
        continue;
      }
      final item = _itemFor(url, entry);
      if (mode != null) item.mode = mode;
      _insertInto(target, at++, item);
      added.add(item);
    }

    if (added.isEmpty) return AddAllResult(added, duplicates);

    DebugLogger.log(_tag,
        'added ${added.length} of ${entries.length} playlist entries');
    _notify();
    _scheduleSave();
    unawaited(_pump());
    return AddAllResult(added, duplicates);
  }

  QueueItem _itemFor(String url, PlaylistEntry? entry) {
    final item = QueueItem.fresh(url)
      ..videoId = entry?.videoId ?? YoutubeUrl.videoIdOf(url);
    if (entry == null) return item;
    // The flat listing already knows these, so the row reads as the video
    // rather than as a URL while it waits its turn to download.
    if (entry.title.isNotEmpty) item.title = entry.title;
    item.durationSeconds = entry.durationSeconds;
    return item;
  }

  /// Turns a video held as a picture file and a sound file into one file,
  /// in the background, then moves playback onto it and deletes the two.
  /// Afterwards the user has the merged file and nothing else.
  ///
  /// The two files keep working until it is done, and keep working if it
  /// fails: the video simply stays as two files and is tried again on the
  /// next launch. Anything else that happens to the item meanwhile (it is
  /// removed, restarted, given another resolution) wins, and the merged
  /// copy is thrown away.
  void mergeSplitFiles(QueueItem item) {
    if (mergeFiles == null || item.audioPath == null) return;
    _mergeChain = _mergeChain.then((_) => _mergeOne(item)).catchError(
        (Object e, StackTrace s) => DebugLogger.error(_tag, e, s));
  }

  Future<void> _mergeOne(QueueItem item) async {
    final merge = mergeFiles;
    final video = item.filePath;
    final audio = item.audioPath;
    if (merge == null || video == null || audio == null) return;
    if (item.state != ItemState.ready || byId(item.id) == null) return;
    final out = p.join(p.dirname(video), '${item.id}$_mergingSuffix');
    DebugLogger.log(_tag, 'merging the files of ${item.title}');
    final clock = Stopwatch()..start();
    var merged = false;
    try {
      merged = await merge(video, audio, out, item.durationSeconds);
    } catch (e) {
      DebugLogger.log(_tag, 'merge failed: ${item.title}: $e');
    }
    if (!merged) {
      await StorageService.instance.deleteFile(out);
      return;
    }
    // All the waiting is done before the check below, and nothing is
    // awaited between that check and the change it allows: removing,
    // restarting or re-fetching the item in the meantime must not be
    // overwritten by a merge that started before it.
    final done = p.join(p.dirname(out), '${item.id}.merged.mp4');
    int size;
    try {
      size = await File(out).length();
      await File(out).rename(done);
    } catch (e) {
      DebugLogger.log(_tag, 'merged file unusable: ${item.title}: $e');
      await StorageService.instance.deleteFile(out);
      await StorageService.instance.deleteFile(done);
      return;
    }
    // Still the same two files, still in the queue.
    final unchanged = byId(item.id) != null &&
        item.state == ItemState.ready &&
        item.filePath == video &&
        item.audioPath == audio;
    if (!unchanged) {
      await StorageService.instance.deleteFile(done);
      return;
    }
    item
      ..filePath = done
      ..audioPath = null
      ..fileSizeBytes = size;
    DebugLogger.log(
        _tag, 'merged in ${clock.elapsedMilliseconds} ms: ${item.title}');
    _notify();
    await save();
    // The player moves onto the new file, where it has got to. The old
    // ones are safe to delete under it: it reads on from the handle it
    // holds.
    try {
      await (onMerged ?? onFileReplaced)?.call(item).timeout(_swapGrace);
    } catch (_) {
      // The player logs its own failures.
    }
    await StorageService.instance.deleteFile(video);
    await StorageService.instance.deleteFile(audio);
  }

  static const _mergingSuffix = '.merging.mp4';

  /// A merge the app was closed in the middle of leaves its half-written
  /// file behind.
  Future<void> _sweepMergeLeftovers() async {
    try {
      final root = await StorageService.instance.root();
      await for (final entity in root.list(recursive: true)) {
        if (entity is File && entity.path.endsWith(_mergingSuffix)) {
          await entity.delete();
        }
      }
    } catch (e) {
      DebugLogger.log(_tag, 'could not sweep merge leftovers: $e');
    }
  }

  Future<void> remove(String id) async {
    final item = byId(id);
    if (item == null) return;
    _cancelRetry(id);
    _epochs.remove(id);
    if (_currentItemId == id) await _cancelCurrent();
    await cancelSwitch(id);
    await StorageService.instance.deleteFile(item.filePath);
    await StorageService.instance.deleteFile(item.audioPath);
    _items.removeWhere((i) => i.id == id);
    _notify();
    _scheduleSave();
    unawaited(_pump());
  }

  /// Removes every video in [ids] in one go, with their files: one
  /// notification and one write however many there are, and nothing
  /// among them started downloading while the rest are taken away.
  ///
  /// As with [remove], the caller unloads the player first if it holds
  /// one of them. Returns how many were removed.
  Future<int> removeAll(Iterable<String> ids) async {
    final wanted = ids.toSet();
    final going = _items.where((i) => wanted.contains(i.id)).toList();
    if (going.isEmpty) return 0;
    // Out of the list before anything here waits, for the reason
    // [clearAll] gives: a cancelled download starts the next one as it
    // winds down, and that must not be one of these.
    _items.removeWhere((i) => wanted.contains(i.id));
    for (final item in going) {
      _cancelRetry(item.id);
      _epochs.remove(item.id);
      if (_currentItemId == item.id) await _cancelCurrent();
      await cancelSwitch(item.id);
    }
    for (final item in going) {
      await StorageService.instance.deleteFile(item.filePath);
      await StorageService.instance.deleteFile(item.audioPath);
    }
    DebugLogger.log(_tag, 'removed ${going.length} videos');
    _notify();
    await save();
    unawaited(_pump());
    return going.length;
  }

  /// Moves a row within queue [queueId] (the one on screen when null),
  /// by its position among that queue's videos.
  void reorder(int oldIndex, int newIndex, {String? queueId}) {
    final rows = itemsOf(queueById(queueId)?.id ?? _activeQueueId);
    if (oldIndex < 0 || oldIndex >= rows.length) return;
    // newIndex is where the row lands once it is lifted out, which is
    // what ReorderableListView's onReorderItem reports.
    var target = newIndex;
    if (target < 0) target = 0;
    if (target >= rows.length) target = rows.length - 1;
    if (target == oldIndex) return;

    final item = rows[oldIndex];
    final queue = item.queueId;
    _items.remove(item);
    _insertInto(queue, target, item);
    _notify();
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

    // A pending retry belongs to the old mode's download, so the wait is
    // cancelled — and the item put back in the queue, or it would sit in
    // [ItemState.retrying] with no timer left to move it on.
    final wasRetrying = item.state == ItemState.retrying;
    _cancelRetry(id);

    final refetch =
        item.needsRefetchFor(mode) || _currentItemId == id || wasRetrying;
    item
      ..mode = mode
      // Chosen by hand for this row, so it stops following the tier the
      // connection would otherwise set. See [QueueItem.modePinned].
      ..modePinned = true;
    // Resolved against the streams the *old* mode asked for, so it is
    // the wrong media now — an audio preview for an item the user just
    // asked to see.
    item.preview = null;

    if (wasRetrying) {
      item
        ..state = ItemState.queued
        ..retries = 0
        ..error = null
        ..progress = 0;
    }

    if (_currentItemId == id) {
      // The running download is fetching the wrong streams now.
      await _cancelCurrent();
      item
        ..state = ItemState.queued
        ..progress = 0;
    } else if (refetch) {
      await StorageService.instance.deleteFile(item.filePath);
      await StorageService.instance.deleteFile(item.audioPath);
      item
        ..filePath = null
        ..audioPath = null
        ..fileSizeBytes = null
        ..audioOnlyFile = false
        ..positionSeconds = 0
        ..progress = 0
        ..state = ItemState.queued;
    }
    _notify();
    // Written straight away rather than debounced: this is a deliberate
    // choice by the user, it happens rarely, and it is exactly the kind
    // of change that must survive the app being closed right after.
    await save();
    if (refetch) unawaited(_pump());
  }

  /// Fetches [id] again at [resolution], beside the file it has, and
  /// makes that copy its file once it lands.
  ///
  /// The old file stays, and goes on playing, until then: the player is
  /// moved onto the new one where it has got to — see [onFileReplaced]
  /// — and only after that is the old one deleted.
  ///
  /// Runs beside the queue rather than in it. On Android yt-dlp runs one
  /// thing at a time all the same, so a download already going there
  /// finishes first.
  ///
  /// Asks for the one format [checkResolutions] found, so nothing this
  /// device cannot play is downloaded.
  ///
  /// Throws [YtdlpException] when the video has no such format or the
  /// fetch fails, and [YtdlpCancelled] when a later pick, a restart, a
  /// removal or a move onto mobile data took over.
  Future<void> switchResolution(String id, Resolution resolution) async {
    final item = byId(id);
    if (item == null || !item.isPlayable) return;
    final formatId = item.resolutions?[resolution];
    if (formatId == null) {
      throw YtdlpException('No ${resolution.label} this device can play.');
    }
    if (!(switchAllowed?.call() ?? false)) {
      throw const YtdlpException('Sizes are on Wi-Fi only.');
    }
    // Registered before anything is awaited, so a second pick in quick
    // succession finds this one to call off.
    final job = _Switch(resolution);
    final previous = _switches[id];
    _switches[id] = job;
    _notify();
    await previous?.cancel();
    final root = (await StorageService.instance.root()).path;
    if (!identical(_switches[id], job)) throw const YtdlpCancelled();

    DebugLogger.log(_tag, 'fetching ${resolution.label}: ${item.title}');
    final download = job.download = _backend.start(
      url: item.url,
      // yt-dlp names a file after the video alone, so a copy written
      // beside the one it replaces would be taken for it, and not fetched.
      directory: p.join(root, resolution.name),
      mode: PlaybackMode.video,
      quality: DownloadQuality.best,
      preferH264: _preferH264,
      format: '$formatId+ba',
      onProgress: (progress) {
        if (!identical(_switches[id], job)) return;
        job.progress = progress.fraction ?? job.progress;
        _notify();
      },
    );

    try {
      final result = await download.done;
      // Called off in the instant before it landed.
      if (!identical(_switches[id], job)) {
        for (final path in [result.filePath, ?result.audioPath]) {
          if (path != item.filePath && path != item.audioPath) {
            await StorageService.instance.deleteFile(path);
          }
        }
        throw const YtdlpCancelled();
      }
      final oldFile = item.filePath;
      final oldAudio = item.audioPath;
      item
        ..filePath = result.filePath
        ..audioPath = result.audioPath
        ..fileSizeBytes = result.fileSizeBytes
        ..audioOnlyFile = false
        ..mode = PlaybackMode.video
        ..modePinned = true;
      _switches.remove(id);
      DebugLogger.log(_tag, 'now ${resolution.label}: ${item.title}');
      _notify();
      await save();
      try {
        await onFileReplaced?.call(item).timeout(_swapGrace);
      } catch (_) {
        // The player logs its own failures. Deleting the old file under
        // it is still safe: it reads on from the handle it holds.
      }
      if (oldFile != item.filePath) {
        await StorageService.instance.deleteFile(oldFile);
      }
      if (oldAudio != item.audioPath) {
        await StorageService.instance.deleteFile(oldAudio);
      }
      mergeSplitFiles(item);
    } on YtdlpException catch (e) {
      DebugLogger.log(_tag, 'no ${resolution.label}: ${e.message}');
      // YouTube has dropped the format since it was checked: ask again
      // next time rather than offer it for ever.
      if (e.message.toLowerCase().contains('requested format is not available')) {
        item.resolutions = null;
        _scheduleSave();
      }
      rethrow;
    } finally {
      if (identical(_switches[id], job)) {
        _switches.remove(id);
        _notify();
      }
    }
  }

  /// Stops fetching [id] at another resolution, if it was.
  Future<void> cancelSwitch(String id) async {
    final job = _switches.remove(id);
    if (job == null) return;
    _notify();
    await job.cancel();
  }

  /// Stops every fetch at another resolution, as the connection moves
  /// onto mobile data.
  Future<void> cancelSwitches() async {
    for (final id in _switches.keys.toList()) {
      DebugLogger.log(_tag, 'stopping a size download: on mobile data');
      await cancelSwitch(id);
    }
  }

  /// Puts a failed item back in the queue at the user's request.
  ///
  /// Resets the automatic counter, so a tap buys another full round of
  /// retries rather than landing on an exhausted one — which is the
  /// difference between a button that does something and a button that
  /// fails again immediately.
  Future<void> retry(String id) async {
    final item = byId(id);
    if (item == null || item.state == ItemState.downloading) return;
    _cancelRetry(id);
    item
      ..state = ItemState.queued
      ..error = null
      ..upgradeSuggested = false
      ..retries = 0
      ..progress = 0;
    _notify();
    _scheduleSave();
    unawaited(_pump());
  }

  /// Throws away everything fetched for [id] and starts it again from
  /// nothing.
  ///
  /// [retry] is the gentle version: it puts a failed row back in the
  /// queue and leaves whatever has already been resolved alone. This is
  /// for when what has been fetched is itself the problem — a download
  /// wedged at 3%, a stream that plays silence, a file that came down
  /// truncated. Everything describing the attempt goes: the running
  /// process, the wait before the next one, the partial or finished
  /// file, the resolved stream, the resume position.
  ///
  /// And the choice of what to fetch goes with them. The row takes the
  /// tier for the connection in use, as a link shared now would, rather
  /// than the mode it was last fetched in -- which may have been picked
  /// on another connection, or by hand. The quality follows by itself:
  /// it is read as each download starts.
  ///
  /// The caller is expected to have unloaded the item from the player
  /// first if it was holding it — the file underneath is deleted here.
  Future<void> restart(String id) async {
    final item = byId(id);
    if (item == null) return;

    _cancelRetry(id);
    // Disowns the probe and the download still running for the old
    // attempt, so neither can write its answer into the new one.
    _epochs[id] = _epochOf(id) + 1;
    _previewWork.remove(id);
    if (_currentItemId == id) await _cancelCurrent();
    await cancelSwitch(id);

    // Wiped in one go, with no await in the middle. The download just
    // cancelled resumes its own tail the moment this yields, and that
    // tail starts the next item in the queue — which can be this one.
    // Half a restarted item left visible to that is how a row ends up
    // reading "queued" on screen while it downloads underneath.
    final orphan = item.filePath;
    final orphanAudio = item.audioPath;
    item
      ..state = ItemState.queued
      ..filePath = null
      ..audioPath = null
      ..fileSizeBytes = null
      ..audioOnlyFile = false
      ..mode = downloadChoice.mode
      ..modePinned = false
      ..positionSeconds = 0
      ..played = false
      ..progress = 0
      ..preview = null
      ..error = null
      ..upgradeSuggested = false
      ..retries = 0;
    DebugLogger.log(_tag, 'restart: ${item.url}');
    _notify();

    await StorageService.instance.deleteFile(orphan);
    await StorageService.instance.deleteFile(orphanAudio);
    // Written straight away rather than debounced, for the same reason
    // [setMode] is: the file this row named has just been deleted, and a
    // queue file still pointing at it would survive the app closing in
    // the next half second.
    await save();
    unawaited(_pump());
  }

  /// Empties every queue: every entry gone, nothing left to fetch. The
  /// queues themselves stay, empty.
  ///
  /// This used to put each entry back to queued instead, which handed the
  /// whole list straight back to [_pump] -- so deleting the downloads to
  /// reclaim space started fetching every one of them again, and reclaimed
  /// nothing. Clearing space has to end with the space cleared.
  ///
  /// Cancel first: [_cancelCurrent] puts the item it stops back in the
  /// queue, so a clear before it would leave that one entry behind.
  Future<void> clearAll() async {
    // Emptied before anything here waits. A cancelled download starts the
    // next one as it winds down, and with the list still full that was
    // another item, fetched into a folder about to be wiped.
    _items.clear();
    await _cancelCurrent();
    for (final id in List.of(_switches.keys)) {
      await cancelSwitch(id);
    }
    for (final timer in _retryTimers.values) {
      timer.cancel();
    }
    _retryTimers.clear();
    _epochs.clear();
    _notify();
    // Mark it owed before flushing. [flush] writes only what [_scheduleSave]
    // has marked dirty, so clearing and flushing on its own emptied the list
    // in memory and left every entry sitting in the queue file -- which the
    // next launch read back and started downloading again.
    _scheduleSave();
    await flush();
  }

  /// Brings the queue in line with [choice] — the download tier for the
  /// connection now paying — after the connection moved, or after the
  /// user changed what that connection is worth spending.
  ///
  /// The handover happens in that order, and the order is the point.
  ///
  /// **Park first.** The run in flight is pulling a format that was
  /// chosen for a connection which is no longer the one being billed.
  /// Every byte it drags in while the rest of this decides comes out of
  /// the new allowance, so it stops before anything else happens and the
  /// runner is held shut until the switch is done.
  ///
  /// **Then switch.** Everything still waiting takes the new mode. A
  /// mode the user set on a row by hand does not — see
  /// [QueueItem.modePinned]. A resolved stream goes with the old mode:
  /// it names the wrong media now.
  ///
  /// **Then start again, unless the bytes still serve.** A file that has
  /// landed is kept, whatever the new tier says: it is already paid for,
  /// and re-fetching a complete download to honour a smaller setting is
  /// the one thing this must never do. A part-finished one has nothing
  /// to keep — yt-dlp takes its `.part` files with it when it is
  /// cancelled, and the new tier asks for a different stream in any case
  /// — so it goes back in the queue and starts from nothing.
  Future<void> applyDownloadChoice(DownloadChoice choice) async {
    final previous = _choice;
    if (previous == choice) return;
    _choice = choice;
    // The arming call. Nothing has been fetched under an older tier, so
    // there is nothing to park and nothing to throw away.
    if (previous == null) return;
    // The connection can answer before the queue file has been read —
    // [NetworkStatus.start] is not awaited at boot. There is nothing in
    // flight to park that early, and nothing to re-point: the new tier
    // is recorded above and the first download reads it.
    if (!_loaded) return;

    DebugLogger.log(
        _tag, 'download tier ${previous.name} -> ${choice.name}');

    // Park. Held shut across the switch below rather than only for the
    // cancel: [_pump] runs off the cancelled download's own tail, and
    // letting it start the next item now would start it at the tier this
    // is half-way through changing.
    final wasPaused = _paused;
    _paused = true;
    final parked = _currentItemId;
    if (parked != null) {
      // Disowns the run being stopped. It can finish in the instant
      // between the cancel being asked for and it landing, and the file
      // it lands is the old tier's — written onto a row this is about to
      // re-point at a different format, which is how a video file ends
      // up labelled audio-only.
      _epochs[parked] = _epochOf(parked) + 1;
      _previewWork.remove(parked);
      // Puts the item back in the queue, at progress 0.
      await _cancelCurrent();
    }

    _repointWaiting(choice);

    _notify();
    // Written straight away rather than debounced, for the same reason
    // [setMode] is: these rows now name a different format from the one
    // the queue file on disk says they do.
    await save();

    if (!wasPaused) {
      _paused = false;
      unawaited(_pump());
    }
  }

  /// Points everything the queue has yet to finish fetching at [choice].
  /// Returns true when any row moved, so a caller can skip a needless
  /// write.
  ///
  /// Deliberately not the parking half of [applyDownloadChoice]: this is
  /// also what [load] runs, where nothing is in flight to park.
  bool _repointWaiting(DownloadChoice choice) {
    var moved = false;
    for (final item in _items) {
      // Already fetched, so already paid for.
      if (item.state == ItemState.ready) continue;
      if (item.modePinned || item.mode == choice.mode) continue;
      item
        ..mode = choice.mode
        // Resolved against the streams the old mode asked for.
        ..preview = null;
      // A wait belonging to the old mode's download. Cancelled, and the
      // item put back in the queue, or it would sit in
      // [ItemState.retrying] with no timer left to move it on.
      if (item.state == ItemState.retrying) {
        _cancelRetry(item.id);
        item
          ..state = ItemState.queued
          ..retries = 0
          ..error = null
          ..progress = 0;
      }
      moved = true;
    }
    return moved;
  }

  void setPaused(bool paused) {
    if (_paused == paused) return;
    _paused = paused;
    _notify();
    if (!paused) unawaited(_pump());
  }

  void rememberPosition(String id, int seconds) {
    final item = byId(id);
    if (item == null || item.positionSeconds == seconds) return;
    item.positionSeconds = seconds;
    _scheduleSave();
  }

  /// Resolves a stream URL for [id], so it can be played before its
  /// download finishes.
  ///
  /// Cheap to call repeatedly: a fresh preview is kept, an in-flight
  /// resolution is shared, and a refusal is silent. Failing to resolve
  /// one is not an error anybody needs to see — it costs the user the
  /// wait they would have had anyway.
  Future<void> ensurePreview(String id) {
    final existing = _previewWork[id];
    if (existing != null) return existing;

    final item = byId(id);
    if (item == null || item.isPlayable) return Future.value();
    if (item.preview?.isFresh ?? false) return Future.value();
    if (!(previewAllowed?.call() ?? false)) return Future.value();

    late final Future<void> work;
    work = _resolvePreview(item).whenComplete(() {
      // Only its own entry: a restart drops the pending probe and the
      // next one takes the slot, and a late finisher clearing that would
      // leave two probes racing for one item.
      if (identical(_previewWork[id], work)) _previewWork.remove(id);
    });
    _previewWork[id] = work;
    return work;
  }

  /// Tries the probe, giving it the same automatic retries a download
  /// gets. Silent throughout: the download behind it is the real answer,
  /// and this is only ever trying to beat it.
  Future<void> _resolvePreview(QueueItem item) async {
    final epoch = _epochOf(item.id);
    for (var attempt = 0;; attempt++) {
      // Re-checked each time round: the item can be removed, finish
      // downloading, be restarted, or the connection can go metered,
      // while a retry is still waiting.
      if (byId(item.id) == null || item.isPlayable) return;
      if (_epochOf(item.id) != epoch) return;
      if (!(previewAllowed?.call() ?? false)) return;

      try {
        final probe = Stopwatch()..start();
        final source = await _backend.resolveStream(item.url, item.mode);
        // The probe itself takes seconds, which is long enough for a
        // restart to land in the middle of one.
        if (_epochOf(item.id) != epoch) return;
        item.preview = StreamPreview(
          url: source.url,
          audioUrl: source.audioUrl,
          headers: source.headers,
        );
        // Only over the placeholder. A fresh item is titled with its own
        // URL, and the download's answer is the authoritative one — this
        // just stops the row, the player and the media session reading
        // out a googlevideo link for the seconds in between.
        final title = source.title;
        if (title != null && item.title == item.url) item.title = title;
        DebugLogger.log(
            _tag,
            'preview ready at ${_sinceStart(item.id)} '
            '(resolve ${probe.elapsedMilliseconds}ms): ${item.title}');
        // Deliberately *not* verified before it is offered. A pre-flight
        // fetch was tried and removed: it put another round trip on the
        // critical path, and a false negative — an edge that refuses a
        // bare range request but serves mpv perfectly well — silently
        // disabled the whole feature with nothing in the log to say so.
        // The player's watchdog is the safer guard: it costs nothing
        // when the stream works, and when it does not the file is
        // adopted anyway, which is exactly the old behaviour.
        unawaited(_warnIfUnreachable(item, source));
        // The gain matters most here, not after the download: a preview
        // is the copy the user actually hears first.
        unawaited(ensureLoudness(item.id));
        _notify();
        return;
      } on YtdlpException catch (e) {
        final wait = _retryDelay(attempt);
        DebugLogger.log(
            _tag,
            'preview failed at ${_sinceStart(item.id)} for ${item.url}: ${e.message}'
            '${wait == null ? '; giving up' : '; retrying in ${wait.inSeconds}s'}');
        if (wait == null) return;
        await Future<void>.delayed(wait);
      } catch (e, s) {
        DebugLogger.error(_tag, e, s);
        return;
      }
    }
  }

  /// Puts [item] back in the queue after a wait, or gives up and leaves
  /// it failed for the user to deal with.
  ///
  /// The row stays visible as [ItemState.retrying] throughout, so a
  /// failure that is about to be handled does not look like one that
  /// needs a tap.
  void _scheduleRetry(QueueItem item, String message, bool upgradeSuggested) {
    final wait = _retryDelay(item.retries);
    if (wait == null) {
      item
        ..state = ItemState.failed
        ..error = message
        ..upgradeSuggested = upgradeSuggested;
      DebugLogger.log(_tag, 'gave up on ${item.url} after ${item.retries} retries');
      return;
    }

    item
      ..retries += 1
      ..state = ItemState.retrying
      ..error = message
      ..upgradeSuggested = upgradeSuggested
      ..progress = 0;
    DebugLogger.log(_tag,
        'retry ${item.retries}/${RetryPolicy.maxRetries} for ${item.url} in ${wait.inSeconds}s');

    _retryTimers[item.id]?.cancel();
    _retryTimers[item.id] = Timer(wait, () {
      _retryTimers.remove(item.id);
      // Gone, or dealt with by hand while the timer ran.
      final live = byId(item.id);
      if (live == null || live.state != ItemState.retrying) return;
      live
        ..state = ItemState.queued
        ..error = null;
      _notify();
      unawaited(_pump());
    });
  }

  /// Drops any pending retry for [id]. Called wherever an item stops
  /// being the thing the timer was scheduled for.
  void _cancelRetry(String id) {
    _retryTimers.remove(id)?.cancel();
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
    _notify();
  }

  /// Starts the next queued item, if nothing is already running.
  Future<void> _pump() async {
    if (_paused || _current != null || !_loaded || _disposed) return;

    final next = _nextToDownload();
    if (next == null) return;

    if (!await _backend.isAvailable()) {
      DebugLogger.log(_tag, 'backend unavailable; leaving queue idle');
      return;
    }

    final item = next;
    final directory = (await StorageService.instance.root()).path;
    // Removed, or the queue cleared, while this waited.
    if (!_items.contains(item)) return;
    item
      ..state = ItemState.downloading
      ..progress = 0
      ..error = null;
    _currentItemId = item.id;
    _notify();

    _raceClocks[item.id] = Stopwatch()..start();

    // What this run is for. A restart bumps it, and anything this run
    // still has to say afterwards is about an attempt the user has
    // already thrown away.
    final epoch = _epochOf(item.id);
    bool restarted() => _epochOf(item.id) != epoch;

    /// The handover to the player, once this download lands.
    Future<void>? swap;

    // The item being fetched is the one the user is most likely to want
    // to start, so its preview is resolved alongside. Not awaited: the
    // download must not wait on it, and failing costs nothing.
    unawaited(ensurePreview(item.id));

    final download = _backend.start(
      url: item.url,
      directory: directory,
      mode: item.mode,
      // Read now rather than when the item was queued, so changing
      // the setting — or walking off Wi-Fi — affects everything still
      // waiting.
      quality: downloadChoice.effectiveQuality,
      preferH264: _preferH264,
      onProgress: (progress) {
        // A progress tick for a download that has since been cancelled
        // must not resurrect its row.
        if (_currentItemId != item.id) return;
        if (progress.fraction != null) item.progress = progress.fraction!;
        _notify();
        final picture = progress.picture;
        if (picture != null && !restarted()) onPicture?.call(item, picture);
      },
    );
    _current = download;

    try {
      final result = await download.done;
      // A cancel that lost by a hair: the process finished between the
      // restart asking it to stop and it stopping. The file is real, but
      // it belongs to the attempt that was discarded.
      if (restarted()) {
        DebugLogger.log(_tag, 'restarted mid-download; dropping the file');
        await StorageService.instance.deleteFile(result.filePath);
        await StorageService.instance.deleteFile(result.audioPath);
        return;
      }
      item
        ..state = ItemState.ready
        ..filePath = result.filePath
        ..audioPath = result.audioPath
        ..title = result.title ?? item.title
        ..videoId = result.videoId ?? item.videoId
        ..durationSeconds = result.durationSeconds ?? item.durationSeconds
        ..fileSizeBytes = result.fileSizeBytes
        // yt-dlp's own answer for which video this file is, which is the
        // only authority when the queued link named a collection.
        ..webpageUrl = result.webpageUrl ?? item.webpageUrl
        // Found on the way by a backend that checks what it may fetch,
        // so the quality menu needs no check of its own.
        ..resolutions = result.resolutions ?? item.resolutions
        ..audioOnlyFile = item.mode == PlaybackMode.audio
        ..progress = 1
        ..retries = 0
        // The file is here; nothing should reach for the stream again.
        ..preview = null
        ..error = null;
      DebugLogger.log(_tag, 'file ready at ${_sinceStart(item.id)}: ${item.title}');
      // Now that there is a file, a measurement is possible for anything
      // YouTube would not answer for. Cheap and skipped outright when
      // the gain is already known, which it usually is by this point.
      unawaited(ensureLoudness(item.id));
      // Before the notify below, so a player part-way through the
      // stream swaps to the file in the same frame the row turns ready.
      // Not awaited here: the row should turn ready now, not when the
      // swap finishes. It is awaited further down, before the next
      // download starts.
      swap = onReady?.call(item);
    } on YtdlpCancelled {
      // _cancelCurrent already put the item back in the queue; a mode
      // switch or a removal is driving this, not a failure.
      DebugLogger.log(_tag, 'cancelled: ${item.url}');
    } on YtdlpException catch (e) {
      DebugLogger.log(_tag, 'failed: ${item.url}: ${e.message}');
      // A restart has already put the row back in the queue; scheduling
      // a retry for the run it cancelled would drag it out again.
      if (!restarted()) _scheduleRetry(item, e.message, e.upgradeSuggested);
    } catch (e, s) {
      DebugLogger.error(_tag, e, s);
      if (!restarted()) _scheduleRetry(item, '$e', false);
    } finally {
      if (_currentItemId == item.id) {
        _current = null;
        _currentItemId = null;
      }
      _raceClocks.remove(item.id);
      _notify();
      _scheduleSave();
    }

    // The swap goes first. On Android yt-dlp runs inside this very
    // process, and starting the next extraction is the heaviest thing
    // the app ever does — a JavaScript runtime and a Python interpreter
    // both waking up. Doing that while mpv is opening the file the user
    // is watching put the two in competition at the one moment the
    // screen is black, so the queue now waits the half second out.
    //
    // Bounded, because nothing here is worth a stalled queue: a swap
    // that hangs is left to finish on its own and the next download
    // starts anyway.
    if (swap != null) {
      try {
        await swap.timeout(_swapGrace);
      } on TimeoutException {
        DebugLogger.log(_tag, 'swap still running; starting the next anyway');
      } catch (_) {
        // The player logs its own failures; this only ever waited.
      }
    }

    // Two files become one in the background, once the item is ready and
    // the swap above is out of the way.
    mergeSplitFiles(item);
    await _pump();
  }

  /// What to fetch next, across all the queues: the queue playing first,
  /// from the playhead down, then the one on screen, then the rest in
  /// their order. What is about to play arrives first, and what the user
  /// is looking at next.
  QueueItem? _nextToDownload() {
    final order = <String>{
      ?queueIdOf(nowPlayingId),
      _activeQueueId,
      for (final queue in _queues) queue.id,
    };
    for (final id in order) {
      final next = QueueOrder.nextToDownload(itemsOf(id), nowPlayingId);
      if (next != null) return next;
    }
    return null;
  }

  /// The longest the queue will hold off the next download for a swap.
  static const _swapGrace = Duration(seconds: 5);

  /// Asks the CDN for one byte purely so the log can say whether a
  /// stream that produced nothing was refused or merely slow. Never
  /// gates anything: by the time it answers, the player may already be
  /// playing.
  Future<void> _warnIfUnreachable(QueueItem item, StreamSource source) async {
    if (await _reachable(source)) return;
    DebugLogger.log(
        _tag, 'note: the CDN refused a test byte for ${item.title}');
  }

  /// How long [id] has been racing, for the log. `?` once the clock has
  /// been cleared, which only happens after the download settles.
  String _sinceStart(String id) {
    final clock = _raceClocks[id];
    return clock == null ? '?' : '${clock.elapsedMilliseconds}ms';
  }

  /// In-flight loudness lookups, so two callers asking about one item
  /// share the answer rather than each paying for it.
  final _loudnessWork = <String, Future<void>>{};

  /// Works out how far [id] sits from the level YouTube plays it at, and
  /// remembers it on the item.
  ///
  /// Called twice for a typical item — once when its stream resolves and
  /// once when its file lands — and does the work at most once: the
  /// second call finds the answer already there and returns.
  ///
  /// Silent on failure. An item with no gain plays the way the whole app
  /// played before this existed, which is a worse outcome than getting
  /// it right and a much better one than refusing to play.
  Future<void> ensureLoudness(String id) {
    final existing = _loudnessWork[id];
    if (existing != null) return existing;

    final item = byId(id);
    if (item == null || item.loudnessGainDb != null) return Future.value();

    late final Future<void> work;
    work = _resolveLoudness(item).whenComplete(() {
      if (identical(_loudnessWork[id], work)) _loudnessWork.remove(id);
    });
    _loudnessWork[id] = work;
    return work;
  }

  Future<void> _resolveLoudness(QueueItem item) async {
    final epoch = _epochOf(item.id);
    // YouTube's own figure first: it needs no media, so it is available
    // while the file is still downloading, and it is what the site
    // itself would have applied.
    var gain = item.videoId == null
        ? null
        : await Loudness.forVideoId(item.videoId!);
    if (gain == null) {
      // Anywhere else, and any YouTube video the endpoint would not
      // answer for. Needs the finished file and an ffmpeg to read it,
      // so it is desktop-only and only once the download has landed.
      final path = item.filePath;
      if (path != null) {
        await DesktopTools.instance.resolve(withFfmpeg: true);
        gain = await Loudness.measureFile(
            path, DesktopTools.instance.ffmpegPath);
      }
    }
    if (gain == null) return;
    // A restart between the request going out and the answer coming
    // back leaves a different item under this id; the number describes
    // the media, not the attempt, but the item may be gone entirely.
    if (byId(item.id) == null || _epochOf(item.id) != epoch) return;
    item.loudnessGainDb = gain;
    _notify();
    _scheduleSave();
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

  /// The write in progress, so the next waits for it. Saves come from the
  /// debounce and straight from the deliberate changes, and two running
  /// at once could finish in the wrong order, leaving the older state on
  /// disk.
  Future<void> _saving = Future.value();

  Future<void> save() {
    final next = _saving.then((_) => _write());
    _saving = next;
    return next;
  }

  /// Writes [contents] beside [file] and renames it over, so a process
  /// killed half-way leaves the old file whole rather than a truncated
  /// one that reads as nothing.
  static Future<void> _replace(File file, String contents) async {
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(contents, flush: true);
    await temp.rename(file.path);
  }

  Future<void> _write() async {
    // Nothing is owed before the file has been read, and writing the
    // empty list that a queue in that state holds would delete it.
    if (!_loaded) return;
    _dirty = false;
    try {
      // The names first. A queue file naming a queue the names file
      // lacks loses that queue's name only, see [_loadQueues]; the other
      // way round would lose nothing, but this is the order a crash
      // between the two costs least in.
      await _replace(
        await StorageService.instance.queuesFile(),
        jsonEncode({
          'active': _activeQueueId,
          'queues': _queues.map((q) => q.toJson()).toList(),
        }),
      );
      await _replace(
        await StorageService.instance.queueFile(),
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
    _disposed = true;
    // Cancelling the debounce alone would throw away a save that is
    // still owed, so write it first.
    unawaited(flush());
    for (final timer in _retryTimers.values) {
      timer.cancel();
    }
    _retryTimers.clear();
    super.dispose();
  }
}

/// One run of [DownloadManager.switchResolution].
class _Switch {
  _Switch(this.to);

  final Resolution to;

  /// Null until the run has started.
  YtdlpDownload? download;

  double? progress;

  Future<void> cancel() async => download?.cancel();
}
