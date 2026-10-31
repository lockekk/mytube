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

  /// Listed with a wildcard under BGTaskSchedulerPermittedIdentifiers in
  /// Info.plist. Each request adds its own suffix.
  static let taskPrefix = "com.lockekk.mytube.download"

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: channelName, binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(DownloadTaskPlugin(), channel: channel)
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

  /// The identifier of the request this plugin is working for, submitted
  /// or begun. A task that begins under any other was given up on first.
  private var taskId: String?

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
    if #available(iOS 26.0, *), !refused {
      if let task = task as? BGContinuedProcessingTask {
        report(to: task)
        return true
      }
      if taskId != nil || submit() { return true }
      refused = true
    }
    beginGrace()
    return false
  }

  /// Registers a handler for a new identifier and submits a request under
  /// it, as a pair.
  ///
  /// One handler for the whole wildcard is what iOS refuses: it accepts
  /// the registration, then ends the app on the submit, with an exception
  /// Swift cannot catch. And each identifier is registered once only, as
  /// a second registration of the same one ends the app too, which is
  /// why every request has a fresh one.
  @available(iOS 26.0, *)
  private func submit() -> Bool {
    let id = "\(Self.taskPrefix).\(UUID().uuidString.prefix(8))"
    let registered = BGTaskScheduler.shared.register(
      forTaskWithIdentifier: id, using: .main
    ) { [weak self] task in
      guard let task = task as? BGContinuedProcessingTask, let self else {
        task.setTaskCompleted(success: false)
        return
      }
      self.began(task)
    }
    guard registered else {
      NSLog("MyTube: could not register \(id)")
      return false
    }
    let request = BGContinuedProcessingTaskRequest(identifier: id, title: title, subtitle: text)
    // Now or not at all: a download queued behind other apps' work
    // would start after the user has stopped waiting for it.
    request.strategy = .fail
    do {
      try BGTaskScheduler.shared.submit(request)
      taskId = id
      done = 0
      return true
    } catch {
      NSLog("MyTube: no continued processing task: \(error)")
      return false
    }
  }

  private func stop() {
    if #available(iOS 26.0, *) {
      if let task = task as? BGContinuedProcessingTask {
        task.progress.completedUnitCount = task.progress.totalUnitCount
        task.setTaskCompleted(success: true)
      } else if let taskId {
        // Submitted and not yet begun: withdrawn, so it does not start
        // for a queue that is already done.
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskId)
      }
    }
    task = nil
    taskId = nil
    refused = false
    done = 0
    endGrace()
  }

  @available(iOS 26.0, *)
  private func began(_ task: BGContinuedProcessingTask) {
    // Given up on before it began: Dart said stop, and may since have
    // asked again under a new identifier.
    guard wanted, task.identifier == taskId else {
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
        self.taskId = nil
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
