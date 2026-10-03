import Flutter
import UIKit

/// The one storage question Dart cannot answer on iOS: keeping the
/// downloads out of the iCloud backup.
///
/// Media lives in Application Support (see StorageService), which iOS
/// backs up by default. Gigabytes of video that can be fetched again do
/// not belong in someone's iCloud quota, and Apple's own rule for such
/// files is exactly this flag. It is set on the directory, which covers
/// everything inside it.
class StoragePlugin: NSObject, FlutterPlugin {
  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "mytube/storage", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(StoragePlugin(), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "excludeFromBackup":
      guard let path = call.arguments as? String else {
        result(FlutterError(code: "bad_args", message: "a path is required", details: nil))
        return
      }
      var url = URL(fileURLWithPath: path)
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      do {
        try url.setResourceValues(values)
        result(true)
      } catch {
        result(FlutterError(code: "failed", message: error.localizedDescription, details: nil))
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
