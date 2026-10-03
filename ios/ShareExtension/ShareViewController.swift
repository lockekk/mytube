import UIKit
import UniformTypeIdentifiers

/// MyTube in the iOS share sheet.
///
/// Shows nothing. It finds the link in what was shared, leaves it in the
/// app group both sides can read, and opens MyTube, whose SharePlugin
/// hands it to Dart (lib/services/share/share_intake.dart). The link is
/// stored before MyTube is asked to open, so if iOS declines to open it
/// the link is still waiting the next time the app comes forward —
/// nothing shared is lost either way.
///
/// YouTube shares a URL and, depending on the app, a caption with the
/// URL inside it. Either is accepted; the first http(s) link wins.
class ShareViewController: UIViewController {
  static let appGroup = "group.com.lockekk.mytube"
  static let pendingKey = "pendingShares"

  private var handled = false

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    guard !handled else { return }
    handled = true
    Task { @MainActor in
      if let link = await firstLink() {
        Self.store(link)
        openHostApp()
      }
      extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
    }
  }

  private func firstLink() async -> String? {
    let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
    let providers = items.flatMap { $0.attachments ?? [] }
    // A URL attachment is the cleaner answer, so all of those are tried
    // before any text is scanned.
    for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
      if let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL,
        url.scheme == "http" || url.scheme == "https"
      {
        return url.absoluteString
      }
    }
    for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
      if let text = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String,
        let link = Self.link(in: text)
      {
        return link
      }
    }
    return nil
  }

  static func link(in text: String) -> String? {
    guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    else { return nil }
    let range = NSRange(text.startIndex..., in: text)
    return detector.matches(in: text, range: range)
      .compactMap { $0.url }
      .first { $0.scheme == "http" || $0.scheme == "https" }?
      .absoluteString
  }

  static func store(_ link: String) {
    let defaults = UserDefaults(suiteName: appGroup)
    var pending = defaults?.stringArray(forKey: pendingKey) ?? []
    pending.append(link)
    defaults?.set(pending, forKey: pendingKey)
  }

  /// An extension cannot open its app through any API meant for it. On
  /// iOS 18 and later the responder chain still reaches UIApplication,
  /// and asking that to open the app's URL scheme works; score-cut's
  /// share extension relies on the same route.
  private func openHostApp() {
    guard let url = URL(string: "mytube://share") else { return }
    var responder: UIResponder? = self
    while let current = responder {
      if let application = current as? UIApplication {
        application.open(url, options: [:], completionHandler: nil)
        return
      }
      responder = current.next
    }
  }
}
