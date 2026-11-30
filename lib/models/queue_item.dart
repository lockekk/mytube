import 'dart:math';

import '../services/ytdlp/youtube_url.dart';
import '../services/ytdlp/ytdlp_backend.dart' show Resolution;
import 'media_queue.dart';

/// How an item is fetched and presented.
///
/// The mode is chosen before the download runs, because it decides which
/// streams yt-dlp is asked for: [video] muxes best video + best audio into
/// an mp4, [audio] pulls audio only. That asymmetry matters when the mode
/// is toggled after the fact — see [QueueItem.needsRefetchFor].
enum PlaybackMode { video, audio }

/// A resolved stream for an item whose download has not finished.
///
/// Held on the item rather than in the player so the queue row can
/// offer "play" the moment it resolves, before anything is playing.
class StreamPreview {
  final String url;

  /// The sound for [url] when the picture came without any. See
  /// [StreamSource.audioUrl].
  final String? audioUrl;

  final Map<String, String> headers;

  /// When it was resolved. Signed media URLs expire in hours, so one
  /// left over from the morning is refreshed rather than trusted.
  final DateTime at;

  StreamPreview({
    required this.url,
    required this.headers,
    this.audioUrl,
    DateTime? at,
  }) : at = at ?? DateTime.now();

  /// Generous against the usual six-hour signature, and short enough
  /// that nothing stale is ever handed to the player.
  static const _life = Duration(hours: 2);

  bool get isFresh => DateTime.now().difference(at) < _life;
}

enum ItemState {
  queued,
  downloading,
  ready,
  failed,

  /// Failed, but the app is about to try again by itself.
  ///
  /// Never persisted — see [QueueItem.toJson]. A retry countdown is a
  /// live thing, and a relaunch hours later should start the item
  /// cleanly rather than resuming a wait nobody is watching.
  retrying,
}

/// One entry in the download/playback queue. List position is the play
/// order; [QueueStore] persists the list verbatim.
class QueueItem {
  final String id;
  final String url;

  /// The [MediaQueue] this belongs to. Moving a video to another queue
  /// changes only this, so the file, the position and everything else
  /// about it go along unchanged.
  String queueId;

  /// True once it has been played through to its end, for "remove
  /// watched". Cleared by a restart, which makes it a new video again.
  bool played;

  /// yt-dlp's `%(title)s`, or the bare URL until metadata arrives.
  String title;

  /// The source platform's stable id (YouTube's 11-char id), when known.
  String? videoId;

  PlaybackMode mode;

  /// True once the user has set [mode] on this row by hand.
  ///
  /// The default mode follows the connection — sound only on mobile
  /// data, the picture back on Wi-Fi — and that default is re-applied to
  /// everything still waiting whenever the connection changes. Someone
  /// who has answered the question for *this* item has answered it, so
  /// this row stops following along.
  bool modePinned;

  ItemState state;

  /// Absolute path of the finished media file. Null until [ItemState.ready].
  String? filePath;

  /// The sound, when it is a file of its own rather than inside [filePath].
  ///
  /// iOS only. Everywhere else ffmpeg merges picture and sound into one
  /// file; iOS gives an app no ffmpeg to run, so a video download there
  /// stays two files and the player plays them together, exactly as it
  /// already does for a streamed preview.
  String? audioPath;

  /// True when [filePath] holds audio with no video stream, i.e. it was
  /// fetched in [PlaybackMode.audio]. Playing it as video is not possible
  /// without re-fetching.
  bool audioOnlyFile;

  int? durationSeconds;
  int? fileSizeBytes;

  /// Gain in dB that brings this item to the loudness YouTube plays it
  /// at, or null when it has not been worked out yet.
  ///
  /// Persisted, unlike [preview]: it describes the media rather than a
  /// signed URL, so it does not go stale, and re-deriving it on every
  /// launch would mean either a network call or an ffmpeg pass per item.
  /// See [Loudness].
  double? loudnessGainDb;

  /// The [Resolution]s the video is offered at in a format this device
  /// can play, each with that format's yt-dlp id, or null until checked.
  ///
  /// Checked once, in the background as the item starts playing, and
  /// persisted like [loudnessGainDb]: it describes the video, so the
  /// quality menu is ready on every later visit without asking again.
  Map<Resolution, String>? resolutions;

  /// 0..1 while downloading; not meaningful in other states.
  double progress;

  /// Human-readable failure reason when [state] is [ItemState.failed].
  String? error;

  /// Set when the failure looks like a stale yt-dlp would explain it, so
  /// the UI can offer an update instead of a bare error.
  bool upgradeSuggested;

  final DateTime addedAt;

  /// Resume point in seconds, so a part-watched item reopens where it was.
  /// What the player starts from is [resumeSeconds].
  int positionSeconds;

  /// How close to the end a resume point has to be for the item to count
  /// as finished. Wide enough for yt-dlp's whole-second duration against
  /// the file's own.
  static const _finishedWithin = 5;

  /// Where to start this again: [positionSeconds], or the beginning when
  /// that is the first couple of seconds or the last few.
  ///
  /// The end is not a resume point. Opened there, the item ends a moment
  /// later, so tapping one that had played through looked like doing
  /// nothing. Finishing resets the position, but one stopped during the
  /// closing seconds, or saved after the reset, still sat at the end.
  int get resumeSeconds {
    final at = positionSeconds;
    if (at <= 2) return 0;
    final length = durationSeconds;
    if (length != null && length - at <= _finishedWithin) return 0;
    return at;
  }

  /// yt-dlp's `%(webpage_url)s` for the video that was actually fetched,
  /// once one has been. See [shareUrl].
  String? webpageUrl;

  /// A URL the player can open before [filePath] exists, and the headers
  /// to fetch it with.
  ///
  /// Transient: these are signed, IP-bound and expire within hours, so
  /// one stored on disk would be stale by the time anything read it.
  /// Resolved fresh each session, and only for items worth previewing.
  StreamPreview? preview;

  /// Automatic retries spent on the current failure. Reset whenever the
  /// user asks for a retry themselves, so their tap buys another full
  /// round rather than landing on an exhausted counter.
  ///
  /// Transient for the same reason [preview] is: a fresh launch is a
  /// fresh chance, and a count carried across one would silently deny
  /// the first failure of the session its automatic attempts.
  int retries;

  QueueItem({
    required this.id,
    required this.url,
    required this.title,
    required this.addedAt,
    this.queueId = MediaQueue.defaultId,
    this.played = false,
    this.videoId,
    this.mode = PlaybackMode.video,
    this.modePinned = false,
    this.state = ItemState.queued,
    this.filePath,
    this.audioPath,
    this.audioOnlyFile = false,
    this.durationSeconds,
    this.fileSizeBytes,
    this.progress = 0,
    this.loudnessGainDb,
    this.resolutions,
    this.error,
    this.upgradeSuggested = false,
    this.positionSeconds = 0,
    this.retries = 0,
    this.webpageUrl,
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

  /// True once [title] is the item's real name rather than the URL that
  /// stands in for it until the metadata arrives.
  bool get hasTitle => title.trim().isNotEmpty && title != url;

  bool get isPlayable => state == ItemState.ready && filePath != null;

  /// True when the item can be played *now* even though its file has
  /// not landed — the preview URL has been resolved and the download is
  /// still in front of it.
  ///
  /// Deliberately independent of [state]: an item that is queued,
  /// downloading, or even between automatic retries is still worth
  /// watching if a stream for it resolved.
  bool get canPreview => (preview?.isFresh ?? false) && !isPlayable;

  /// Anything the user can start, by either route.
  bool get canStartNow => isPlayable || canPreview;

  /// True when a restart would actually throw something away: a file, a
  /// resolved stream, a download in flight, a failure, or a wait between
  /// attempts.
  ///
  /// A queued item with none of those is already in the state a restart
  /// would leave it in, and offering the option there is offering a tap
  /// that does nothing.
  bool get canRestart =>
      state != ItemState.queued || filePath != null || preview != null;

  /// A link that points at *this video*, for copying and sharing on.
  ///
  /// [url] is usually already that — a shared watch link is canonicalised
  /// on the way in. It is not always: a link naming a playlist, a channel
  /// tab, or a collection on some other site is queued as one item, and
  /// `--no-playlist` then fetches a single video out of it. Copying the
  /// collection would hand somebody the wrong thing.
  ///
  /// So, in order of authority:
  ///  1. [webpageUrl] — yt-dlp's own answer for the file on disk, right
  ///     for every site it supports.
  ///  2. [url], when it already names a video.
  ///  3. A watch URL rebuilt from [videoId], for a YouTube link that has
  ///     not been downloaded yet.
  ///  4. [url] unchanged, which is the best that can be said about a
  ///     link to a site whose shape means nothing here.
  String get shareUrl {
    final fetched = webpageUrl;
    if (fetched != null && fetched.startsWith('http')) return fetched;
    if (YoutubeUrl.videoIdOf(url) != null) return url;
    if (YoutubeUrl.isYoutube(url)) {
      final rebuilt = YoutubeUrl.watchUrlIfVideoId(videoId);
      if (rebuilt != null) return rebuilt;
    }
    return url;
  }

  /// This video on YouTube from the point playback here has reached, or
  /// null when it is not a YouTube video. For handing it over to the
  /// YouTube app, which starts a watch link at its `t`.
  String? get youtubeResumeUrl {
    final id = YoutubeUrl.videoIdOf(shareUrl);
    if (id == null) return null;
    final watch = YoutubeUrl.watchUrl(id);
    final at = resumeSeconds;
    return at > 0 ? '$watch&t=${at}s' : watch;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'url': url,
        'queueId': queueId,
        'played': played,
        'title': title,
        'videoId': videoId,
        'mode': mode.name,
        'modePinned': modePinned,
        // Neither an interrupted download nor a pending retry survives a
        // relaunch: the partial file is swept on startup and the retry
        // timer dies with the isolate, so both persist as queued.
        'state': (state == ItemState.downloading || state == ItemState.retrying
                ? ItemState.queued
                : state)
            .name,
        'filePath': filePath,
        'audioPath': audioPath,
        'audioOnlyFile': audioOnlyFile,
        'durationSeconds': durationSeconds,
        'fileSizeBytes': fileSizeBytes,
        'loudnessGainDb': loudnessGainDb,
        'resolutions': resolutions?.map((r, id) => MapEntry(r.name, id)),
        'error': error,
        'upgradeSuggested': upgradeSuggested,
        'addedAt': addedAt.toIso8601String(),
        'positionSeconds': positionSeconds,
        'webpageUrl': webpageUrl,
      };

  factory QueueItem.fromJson(Map<String, dynamic> json) => QueueItem(
        id: json['id'] as String? ?? _newId(),
        url: json['url'] as String? ?? '',
        // Absent from every queue file written before there were queues.
        queueId: json['queueId'] as String? ?? MediaQueue.defaultId,
        played: json['played'] as bool? ?? false,
        title: json['title'] as String? ?? (json['url'] as String? ?? ''),
        videoId: json['videoId'] as String?,
        mode: PlaybackMode.values.firstWhere(
          (m) => m.name == json['mode'],
          orElse: () => PlaybackMode.video,
        ),
        modePinned: json['modePinned'] as bool? ?? false,
        state: ItemState.values.firstWhere(
          (s) => s.name == json['state'],
          orElse: () => ItemState.queued,
        ),
        filePath: json['filePath'] as String?,
        audioPath: json['audioPath'] as String?,
        audioOnlyFile: json['audioOnlyFile'] as bool? ?? false,
        durationSeconds: json['durationSeconds'] as int?,
        fileSizeBytes: json['fileSizeBytes'] as int?,
        loudnessGainDb: (json['loudnessGainDb'] as num?)?.toDouble(),
        resolutions: switch (json['resolutions']) {
          final Map<String, dynamic> ids => {
              for (final r in Resolution.values)
                if (ids[r.name] case final String id) r: id,
            },
          _ => null,
        },
        error: json['error'] as String?,
        upgradeSuggested: json['upgradeSuggested'] as bool? ?? false,
        addedAt: DateTime.tryParse(json['addedAt'] as String? ?? '') ??
            DateTime.now(),
        positionSeconds: json['positionSeconds'] as int? ?? 0,
        webpageUrl: json['webpageUrl'] as String?,
      );

  static final _rand = Random();

  static String _newId() =>
      '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
      '${_rand.nextInt(1 << 20).toRadixString(36)}';
}
