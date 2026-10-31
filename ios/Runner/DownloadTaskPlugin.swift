import BackgroundTasks
import Flutter
import UIKit

/// Keeps a download going once MyTube leaves the screen, the iOS half of
/// lib/services/queue/download_keep_alive.dart.
///
/// iOS suspends an app shortly after it goes to the background unless it
/// is playing, so a link shared in and left to download stopped until the
/// app was opened again. From iOS 26 a download the user started can run
/// on as a continued processing task: iOS keeps the app running and shows
/// the progress itself, on the Lock Screen and in the Dynamic Island, with
/// a way to stop it. It has to be asked for while the app is on screen,
/// which is when a shared link arrives.
///
/// Before iOS 26, or when iOS turns the task down, the most there is is
/// the usual background grace of about thirty seconds.
class DownloadTaskPlugin: NSObject, FlutterPlugin {
  static let channelName = "com.mytube.app/downloads"

  /// Listed under BGTaskSchedulerPermittedIdentifiers in Info.plist. Each
  /// request adds its own suffix.
  static let taskPrefix = "com.lockekk.mytube.download"

  /// The live instance, for the task handler registered at launch.
  private static var shared: DownloadTaskPlugin?

  /// Whether the handler is registered. A request submitted without one is
  /// refused, so none is made.
  private static var registered = false

  /// Registers the task handler. iOS wants this done once, during launch:
  /// a second registration of the same identifier ends the app.
  static func registerTask() {
    guard #available(iOS 26.0, *), !registered else { return }
    registered = BGTaskScheduler.shared.register(
      forTaskWithIdentifier: "\(taskPrefix).*", using: .main
    ) { task in
      guard let task = task as? BGContinuedProcessingTask else {
        task.setTaskCompleted(success: false)
        return
      }
      if let plugin = shared {
        plugin.began(task)
      } else {
        task.setTaskCompleted(success: true)
      }
    }
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: channelName, binaryMessenger: registrar.messenger())
    let instance = DownloadTaskPlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
    shared = instance
  }

  /// What Dart last asked for. Everything here runs on the main queue.
  private var wanted = false
  private var item = ""
  private var title = ""
  private var text = ""
  private var progress: Double?
  private var queued = 0

  /// The running task, as `Any` so the stored property needs no iOS 26.
  private var task: Any?
  private var submitted = false

  /// iOS said no to a task in this run, or the user stopped it from the
  /// Lock Screen. Not asked again until the queue next goes idle: asking
  /// once a second would undo the user's stop.
  private var refused = false

  /// Items finished since the task began, so its progress only moves
  /// forward as the queue works through them.
  private var done = 0

  private var grace: UIBackgroundTaskIdentifier = .invalid

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "show":
      let args = call.arguments as? [String: Any] ?? [:]
      let next = args["id"] as? String ?? ""
      // Another item is the next one: the last is done.
      if wanted, !item.isEmpty, next != item { done += 1 }
      item = next
      title = args["title"] as? String ?? ""
      text = args["text"] as? String ?? ""
      progress = args["progress"] as? Double
      queued = args["queued"] as? Int ?? 0
      wanted = true
      result(show())
    case "stop":
      wanted = false
      stop()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func show() -> Bool {
    if #available(iOS 26.0, *), Self.registered, !refused {
      if let task = task as? BGContinuedProcessingTask {
        report(to: task)
        return true
      }
      if submitted { return true }
      let request = BGContinuedProcessingTaskRequest(
        identifier: "\(Self.taskPrefix).\(UUID().uuidString.prefix(8))",
        title: title, subtitle: text)
      // Now or not at all: a download queued behind other apps' work
      // would start after the user has stopped waiting for it.
      request.strategy = .fail
      do {
        try BGTaskScheduler.shared.submit(request)
        submitted = true
        done = 0
        return true
      } catch {
        NSLog("MyTube: no continued processing task: \(error)")
        refused = true
      }
    }
    beginGrace()
    return false
  }

  private func stop() {
    if #available(iOS 26.0, *), let task = task as? BGContinuedProcessingTask {
      task.progress.completedUnitCount = task.progress.totalUnitCount
      task.setTaskCompleted(success: true)
    }
    task = nil
    submitted = false
    refused = false
    done = 0
    endGrace()
  }

  @available(iOS 26.0, *)
  private func began(_ task: BGContinuedProcessingTask) {
    // Dart said stop while iOS was still starting it.
    guard wanted else {
      task.setTaskCompleted(success: true)
      return
    }
    self.task = task
    task.expirationHandler = { [weak self] in
      // The user stopped it, or iOS needed the room. The download goes on
      // for as long as the app does. Let go of the task before completing
      // it, so stop() cannot complete it a second time.
      let letGo = {
        guard let self, self.task as AnyObject? === task else { return }
        self.task = nil
        self.submitted = false
        self.refused = true
      }
      if Thread.isMainThread { letGo() } else { DispatchQueue.main.sync(execute: letGo) }
      task.setTaskCompleted(success: false)
    }
    endGrace()
    report(to: task)
  }

  /// Progress over the whole run, not one item: iOS treats a task whose
  /// progress stops moving as stalled, and one item's going back to zero
  /// as the next starts would read as going backwards.
  @available(iOS 26.0, *)
  private func report(to task: BGContinuedProcessingTask) {
    task.updateTitle(title, subtitle: text)
    let total = Int64((done + 1 + queued) * 100)
    let current = Int64(((progress ?? 0) * 100).rounded())
    task.progress.totalUnitCount = total
    task.progress.completedUnitCount = min(total, Int64(done * 100) + current)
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
