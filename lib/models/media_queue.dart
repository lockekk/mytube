import 'dart:math';

/// One named list of videos. The queue the app always had is
/// [defaultId]; the user can add more beside it.
///
/// Holds only the name. Which videos belong to it is said by each
/// [QueueItem.queueId], so the items stay one list that the downloader
/// works through whole, and an older build reading the queue file still
/// finds every video in it.
class MediaQueue {
  MediaQueue({required this.id, this.name});

  /// The queue every video was in before there were others. It cannot
  /// be deleted: it is where a video goes when its own queue is, and
  /// where anything naming a queue that no longer exists is put back.
  static const defaultId = 'default';

  final String id;

  /// What the user called it. Null for [defaultId] until it is renamed,
  /// so the default reads in whichever language the app is in.
  String? name;

  bool get isDefault => id == defaultId;

  Map<String, dynamic> toJson() => {'id': id, 'name': name};

  static MediaQueue? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    if (id is! String || id.isEmpty) return null;
    final name = json['name'];
    return MediaQueue(id: id, name: name is String ? name : null);
  }

  static final _rand = Random();

  static String newId() =>
      'q${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
      '${_rand.nextInt(1 << 20).toRadixString(36)}';
}
