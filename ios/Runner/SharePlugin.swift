import Flutter
import UIKit

/// Hands links shared from other apps over to Dart, the iOS half of
/// lib/services/share/share_intake.dart.
///
/// The share extension (ios/ShareExtension) cannot talk to the app
/// directly. It leaves each link in the app group both sides can read and
/// asks iOS to open `mytube://share`. This side answers Dart's
/// `takePending` from that list, and nudges Dart with `shareArrived`
/// whenever a link may have landed — the URL opening, or the app simply
/// coming forward, which covers a share made while iOS declined to open
/// the app.
///
/// A pull, as on Android, and for the same reason: the link is stored
/// before anything is asked of Dart, so a Dart that is not running yet
/// collects it on its startup drain rather than missing a push.
///
/// Unlike Android this keeps a list. iOS can hold shares for as long as
/// the app stays closed, and each was a separate choice to queue.
class SharePlugin: NSObject, FlutterPlugin {
  static let channelName = "com.mytube.app/share"
  static let appGroup = "group.com.lockekk.mytube"
  static let pendingKey = "pendingShares"

  /// The live instance, for SceneDelegate's nudges.
  private(set) static var shared: SharePlugin?

  private let channel: FlutterMethodChannel

  private init(channel: FlutterMethodChannel) {
    self.channel = channel
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: channelName, binaryMessenger: registrar.messenger())
    let instance = SharePlugin(channel: channel)
    registrar.addMethodCallDelegate(instance, channel: channel)
    shared = instance
  }

  /// Tells Dart a link may be waiting. Harmless when none is: Dart's
  /// `takePending` then answers null and nothing happens.
  func nudge() {
    channel.invokeMethod("shareArrived", arguments: nil)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "takePending":
      result(Self.takeOldest())
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static func takeOldest() -> String? {
    guard let defaults = UserDefaults(suiteName: appGroup),
      var pending = defaults.stringArray(forKey: pendingKey), !pending.isEmpty
    else { return nil }
    let link = pending.removeFirst()
    defaults.set(pending, forKey: pendingKey)
    return link
  }
}
