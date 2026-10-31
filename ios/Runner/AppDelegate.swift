import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let registry = engineBridge.pluginRegistry
    StoragePlugin.register(with: registry.registrar(forPlugin: "MyTubeStorage")!)
    SharePlugin.register(with: registry.registrar(forPlugin: "MyTubeShare")!)
    DownloadTaskPlugin.register(with: registry.registrar(forPlugin: "MyTubeDownloads")!)
  }
}
