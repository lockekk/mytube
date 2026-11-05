import Flutter
import UIKit

/// Gives a download a little longer once MyTube leaves the screen, the
/// iOS half of lib/services/queue/download_keep_alive.dart.
///
/// iOS suspends an app shortly after it goes to the background unless it
/// is playing. While the queue is busy this holds the usual background
/// grace of about thirty seconds, which puts nothing on screen. A
/// download still going after that picks up when the app comes back.
///
/// iOS 26's continued processing task would run for longer, but iOS then
/// shows its progress at the top of the screen, even with MyTube open,
/// and no app can turn that off. Every link added put a banner up for a
/// download the user was already watching, so it is not used.
class DownloadTaskPlugin: NSObject, FlutterPlugin {
  static let channelName = "com.mytube.app/downloads"

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: channelName, binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(DownloadTaskPlugin(), channel: channel)
  }

  private var grace: UIBackgroundTaskIdentifier = .invalid

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "show":
      beginGrace()
      result(true)
    case "stop":
      endGrace()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func beginGrace() {
    guard grace == .invalid else { return }
    grace = UIApplication.shared.beginBackgroundTask(withName: "MyTube download") { [weak self] in
      self?.endGrace()
    }
  }

  private func endGrace() {
    guard grace != .invalid else { return }
    UIApplication.shared.endBackgroundTask(grace)
    grace = .invalid
  }
}
