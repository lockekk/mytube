import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../core/debug_logger.dart';

/// Receives links shared into the app from other apps.
///
/// On iOS there is one entry point, the share extension, which leaves
/// each link in an app group for ios/Runner/SharePlugin.swift to hand
/// over; it can hold several, so a drain takes links until none is left.
///
/// Two Android entry points end up here, and they arrive shaped
/// differently:
///
///  * **Share sheet** (`ACTION_SEND`) — YouTube hands over plain text, a
///    caption plus the watch URL. The payload is scanned for the first
///    http(s) link rather than parsed whole.
///  * **Open with** (`ACTION_VIEW`) — a bare link.
///
/// `SharePlugin` on the Android side sorts one from the other; both
/// arrive here as a string to be queued.
///
/// Only mobile has a share sheet; desktop builds paste URLs in by hand,
/// so this stays inert there.
///
/// **This pulls, and never waits to be pushed to.** A share can land
/// before Dart exists to hear about it — Android reclaims the process,
/// keeps the ActivityRecord, and hands the next share to a relaunched
/// activity during `onCreate`. Anything that waits for a callback misses
/// that share entirely, which is what used to happen: the app came up on
/// a share and the queue was unchanged, because the payload had been
/// pushed at a listener Dart had not registered yet. So Kotlin holds the
/// link and this asks for it when it is ready, which is a question that
/// cannot be asked too late.
class ShareIntake {
  static const _tag = 'ShareIntake';

  static const _channel = MethodChannel('com.mytube.app/share');

  ShareIntake(this._onUrl);

  /// Called for each shared link, in arrival order.
  final Future<void> Function(String url) _onUrl;

  /// Serialises the drains, so two shares in quick succession reach
  /// [_onUrl] one after the other rather than racing. Queueing a link is
  /// not instant — a playlist costs a round trip — and two of them
  /// interleaving could let the same URL past the duplicate check twice.
  Future<void> _work = Future<void>.value();

  bool _started = false;

  static bool get supported => Platform.isAndroid || Platform.isIOS;

  Future<void> start() async {
    if (!supported || _started) return;
    _started = true;
    try {
      // A nudge from Kotlin that something is waiting. Registered before
      // the first drain so a share landing during it is not missed.
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'shareArrived') await _drain();
      });
      // Whatever was already waiting, including the share that launched
      // the app.
      await _drain();
    } catch (e, s) {
      DebugLogger.error(_tag, e, s);
    }
  }

  /// Takes the waiting link, if there is one, and queues it.
  ///
  /// Safe to call when nothing is waiting: `takePending` answers null and
  /// this does nothing. That is what makes the nudge and the startup
  /// drain able to overlap without delivering the same link twice —
  /// whichever gets there first takes it, and the other finds an empty
  /// hand.
  ///
  /// Takes until there is nothing left. Android holds one link and so
  /// answers null the second time; iOS can have kept several while the
  /// app was closed, and each was its own decision to queue something.
  Future<void> _drain() {
    _work = _work.then((_) async {
      try {
        while (true) {
          final url = await _channel.invokeMethod<String>('takePending');
          if (url == null || url.isEmpty) return;
          DebugLogger.log(_tag, 'shared: $url');
          await _onUrl(url);
        }
      } catch (e, s) {
        DebugLogger.error(_tag, e, s);
      }
    });
    return _work;
  }

  Future<void> dispose() async {
    if (!supported) return;
    _channel.setMethodCallHandler(null);
    _started = false;
  }
}
