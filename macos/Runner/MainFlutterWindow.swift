import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  /// Carries a link dragged onto the window across to Dart
  /// (lib/services/share/link_drop.dart). Flutter takes no drops from
  /// other apps by itself, and its view registers for none, so the window
  /// is the drop target for all of it.
  private var dropChannel: FlutterMethodChannel?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    dropChannel = FlutterMethodChannel(
      name: "mytube/drop",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    registerForDraggedTypes([.URL, .string])

    super.awakeFromNib()
  }

  /// The text a drop would hand over, or nil when there is nothing in it
  /// that could be a link.
  ///
  /// The URL first: a browser dragging a link offers its title as the
  /// plain text, and the address only as the URL. Files are refused
  /// outright. A file's path is no link, and Finder offers the path as
  /// text too, which would otherwise come through as one.
  private func droppedText(_ info: NSDraggingInfo) -> String? {
    let pasteboard = info.draggingPasteboard
    let urls = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
    if let link = urls.first(where: { !$0.isFileURL }) {
      return link.absoluteString
    }
    if !urls.isEmpty { return nil }
    return pasteboard.string(forType: .string)
  }
}

extension MainFlutterWindow: NSDraggingDestination {
  func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard droppedText(sender) != nil else { return [] }
    dropChannel?.invokeMethod("hover", arguments: true)
    return .copy
  }

  func draggingExited(_ sender: NSDraggingInfo?) {
    dropChannel?.invokeMethod("hover", arguments: false)
  }

  func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    guard let text = droppedText(sender) else {
      dropChannel?.invokeMethod("hover", arguments: false)
      return false
    }
    dropChannel?.invokeMethod("drop", arguments: text)
    return true
  }
}
