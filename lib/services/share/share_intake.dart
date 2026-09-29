import 'dart:async';
import 'dart:io';

import 'package:receive_sharing_intent/receive_sharing_intent.dart';

import '../core/debug_logger.dart';

/// Receives links shared into the app from other apps.
///
/// Two Android entry points end up here, and they arrive shaped
/// differently:
///
///  * **Share sheet** (`ACTION_SEND`) — YouTube hands over plain text,
///    a caption plus the watch URL, as [SharedMediaType.text]. The
///    payload is scanned for the first http(s) link rather than parsed
///    whole.
///  * **Open with** (`ACTION_VIEW`) — a bare link, delivered as
///    [SharedMediaType.url].
///
/// Only mobile has a share sheet; desktop builds paste URLs in by hand,
/// so this stays inert there.
class ShareIntake {
  static const _tag = 'ShareIntake';

  ShareIntake(this._onUrl);

  /// Called for each shared link, in arrival order.
  final Future<void> Function(String url) _onUrl;

  StreamSubscription<List<SharedMediaFile>>? _sub;

  static bool get supported => Platform.isAndroid || Platform.isIOS;

  Future<void> start() async {
    if (!supported) return;
    try {
      // Shares that arrive while the app is already running. These reach
      // the plugin through onNewIntent, which is why MainActivity is
      // declared launchMode="singleTask".
      _sub = ReceiveSharingIntent.instance.getMediaStream().listen(
        _dispatch,
        onError: (Object e) => DebugLogger.log(_tag, 'share stream error: $e'),
      );

      // The share that launched the app, if any.
      final initial = await ReceiveSharingIntent.instance.getInitialMedia();
      if (initial.isNotEmpty) {
        await _dispatch(initial);
        // Without this the same launch share is replayed on every resume.
        ReceiveSharingIntent.instance.reset();
      }
    } catch (e, s) {
      DebugLogger.error(_tag, e, s);
    }
  }

  Future<void> _dispatch(List<SharedMediaFile> items) async {
    for (final item in items) {
      switch (item.type) {
        case SharedMediaType.url:
        case SharedMediaType.text:
          final payload = item.path.trim();
          if (payload.isEmpty) continue;
          DebugLogger.log(_tag, 'shared ${item.type.name}: $payload');
          await _onUrl(payload);
        case SharedMediaType.image:
        case SharedMediaType.video:
        case SharedMediaType.file:
          // A shared file is already on the device; there is nothing for
          // a downloader to do with it. `path` here is a local file
          // path, not a link, so passing it on would only produce a
          // confusing "no link in that share" message.
          DebugLogger.log(_tag, 'ignoring shared ${item.type.name}');
      }
    }
  }

  Future<void> dispose() async {
    await _sub?.cancel();
    _sub = null;
  }
}
