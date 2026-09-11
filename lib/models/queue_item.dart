import 'dart:math';

/// How an item is fetched and presented.
///
/// The mode is chosen before the download runs, because it decides which
/// streams yt-dlp is asked for: [video] muxes best video + best audio into
/// an mp4, [audio] pulls audio only. That asymmetry matters when the mode
/// is toggled after the fact — see [QueueItem.needsRefetchFor].
enum PlaybackMode { video, audio }

enum ItemState { queued, downloading, ready, failed }

/// One entry in the download/playback queue. List position is the play
/// order; [QueueStore] persists the list verbatim.
class QueueItem {
  final String id;
  final String url;

  /// yt-dlp's `%(title)s`, or the bare URL until metadata arrives.
  String title;

  /// The source platform's stable id (YouTube's 11-char id), when known.
  String? videoId;

  PlaybackMode mode;
  ItemState state;

  /// Absolute path of the finished media file. Null until [ItemState.ready].
  String? filePath;

  /// True when [filePath] holds audio with no video stream, i.e. it was
  /// fetched in [PlaybackMode.audio]. Playing it as video is not possible
  /// without re-fetching.
  bool audioOnlyFile;

  int? durationSeconds;
  int? fileSizeBytes;

  /// 0..1 while downloading; not meaningful in other states.
  double progress;

  /// Human-readable failure reason when [state] is [ItemState.failed].
  String? error;

  /// Set when the failure looks like a stale yt-dlp would explain it, so
  /// the UI can offer an update instead of a bare error.
  bool upgradeSuggested;

  final DateTime addedAt;

  /// Resume point in seconds, so a part-watched item reopens where it was.
  int positionSeconds;

  QueueItem({
    required this.id,
    required this.url,
    required this.title,
    required this.addedAt,
    this.videoId,
    this.mode = PlaybackMode.video,
    this.state = ItemState.queued,
    this.filePath,
    this.audioOnlyFile = false,
    this.durationSeconds,
    this.fileSizeBytes,
    this.progress = 0,
    this.error,
    this.upgradeSuggested = false,
    this.positionSeconds = 0,
  });

  factory QueueItem.fresh(String url) => QueueItem(
        id: _newId(),
        url: url,
        title: url,
        addedAt: DateTime.now(),
      );

  /// True when switching to [next] cannot be served by the file on disk.
  ///
  /// Going video-file → audio playback is free: we simply don't render the
  /// video surface. Going audio-file → video playback is not, because the
  /// video stream was never downloaded.
  bool needsRefetchFor(PlaybackMode next) =>
      state == ItemState.ready && next == PlaybackMode.video && audioOnlyFile;

  bool get isPlayable => state == ItemState.ready && filePath != null;

  Map<String, dynamic> toJson() => {
        'id': id,
        'url': url,
        'title': title,
        'videoId': videoId,
        'mode': mode.name,
        // An interrupted download is not resumable across launches: the
        // partial file is swept on startup, so persist it as queued.
        'state': (state == ItemState.downloading ? ItemState.queued : state).name,
        'filePath': filePath,
        'audioOnlyFile': audioOnlyFile,
        'durationSeconds': durationSeconds,
        'fileSizeBytes': fileSizeBytes,
        'error': error,
        'upgradeSuggested': upgradeSuggested,
        'addedAt': addedAt.toIso8601String(),
        'positionSeconds': positionSeconds,
      };

  factory QueueItem.fromJson(Map<String, dynamic> json) => QueueItem(
        id: json['id'] as String? ?? _newId(),
        url: json['url'] as String? ?? '',
        title: json['title'] as String? ?? (json['url'] as String? ?? ''),
        videoId: json['videoId'] as String?,
        mode: PlaybackMode.values.firstWhere(
          (m) => m.name == json['mode'],
          orElse: () => PlaybackMode.video,
        ),
        state: ItemState.values.firstWhere(
          (s) => s.name == json['state'],
          orElse: () => ItemState.queued,
        ),
        filePath: json['filePath'] as String?,
        audioOnlyFile: json['audioOnlyFile'] as bool? ?? false,
        durationSeconds: json['durationSeconds'] as int?,
        fileSizeBytes: json['fileSizeBytes'] as int?,
        error: json['error'] as String?,
        upgradeSuggested: json['upgradeSuggested'] as bool? ?? false,
        addedAt: DateTime.tryParse(json['addedAt'] as String? ?? '') ??
            DateTime.now(),
        positionSeconds: json['positionSeconds'] as int? ?? 0,
      );

  static final _rand = Random();

  static String _newId() =>
      '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
      '${_rand.nextInt(1 << 20).toRadixString(36)}';
}
