import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';

import 'debug_logger.dart';

/// When an item may be streamed before its download has finished.
///
/// Streaming and downloading run at once, so the bytes are paid for
/// twice: once to watch now, once to keep. That is a fine trade on
/// Wi-Fi and a rude one on a metered plan, which is why this is the
/// user's call rather than a constant.
enum StreamPolicy {
  /// Never. An item plays when its file has landed, as it always did.
  off(label: 'Off', detail: 'Wait for the download to finish'),

  /// On an unmetered connection only.
  wifiOnly(label: 'Wi-Fi only', detail: 'Stream on Wi-Fi, wait on mobile data'),

  /// Whatever the connection.
  always(label: 'Always', detail: 'Stream on any connection');

  const StreamPolicy({required this.label, required this.detail});

  /// Short name for a segmented button.
  final String label;

  /// One line for the settings subtitle.
  final String detail;

  /// Stored in preferences, so the name is part of the file format.
  static StreamPolicy fromName(String? name) => StreamPolicy.values.firstWhere(
        (p) => p.name == name,
        // Wi-Fi only: the useful behaviour for most people most of the
        // time, and the one that cannot surprise anyone with a bill.
        orElse: () => StreamPolicy.wifiOnly,
      );
}

/// Whether the connection in use is one to spend freely on.
///
/// Only ever asked about streaming, and only ever consulted for
/// [StreamPolicy.wifiOnly] -- so "unknown" resolves to *unmetered*
/// rather than blocking a feature because a platform plugin had
/// nothing to say.
class NetworkStatus extends ChangeNotifier {
  static const _tag = 'NetworkStatus';

  NetworkStatus();

  StreamSubscription<List<ConnectivityResult>>? _sub;

  /// True unless the platform says the connection is mobile.
  ///
  /// Starts true so the first share after launch is not held back by a
  /// check that has not answered yet. The desktop platforms have no
  /// cellular radio at all and never move off it.
  bool _unmetered = true;
  bool get isUnmetered => _unmetered;

  /// Begins watching. Failures are swallowed: a missing connectivity
  /// plugin should cost the Wi-Fi-only *distinction*, not streaming
  /// itself.
  Future<void> start() async {
    // Nothing on desktop is metered in any sense this app should act
    // on, and the Linux plugin talks to NetworkManager, which is not
    // always there.
    if (!Platform.isAndroid && !Platform.isIOS) return;
    try {
      final connectivity = Connectivity();
      _apply(await connectivity.checkConnectivity());
      _sub = connectivity.onConnectivityChanged.listen(
        _apply,
        onError: (Object e) => DebugLogger.log(_tag, 'connectivity error: $e'),
      );
    } catch (e, s) {
      DebugLogger.error(_tag, e, s);
    }
  }

  /// Mobile *only* counts as metered. A phone on Wi-Fi reports both
  /// while it hands over, and treating that as metered would stop a
  /// stream mid-handover for no reason.
  ///
  /// Anything else — Wi-Fi, ethernet, an empty list from a platform with
  /// nothing to say — is unmetered, because the only decision resting on
  /// this is whether to spend data the user has already allowed.
  static bool unmeteredFrom(List<ConnectivityResult> results) =>
      !(results.length == 1 && results.single == ConnectivityResult.mobile);

  void _apply(List<ConnectivityResult> results) {
    final value = unmeteredFrom(results);
    if (value == _unmetered) return;
    _unmetered = value;
    DebugLogger.log(_tag, 'connection is ${value ? 'unmetered' : 'metered'}');
    notifyListeners();
  }

  /// Whether [policy] permits streaming on the connection in use.
  bool allows(StreamPolicy policy) =>
      permits(policy, unmetered: _unmetered);

  /// The decision itself, with the connection passed in. Pure, so the
  /// rule can be checked without a radio.
  static bool permits(StreamPolicy policy, {required bool unmetered}) =>
      switch (policy) {
        StreamPolicy.off => false,
        StreamPolicy.wifiOnly => unmetered,
        StreamPolicy.always => true,
      };

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }
}
