import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {

  /// `mytube://share`, opened by the share extension once it has stored
  /// a link. The URL carries nothing; it only brings the app forward and
  /// tells Dart to look.
  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    if URLContexts.contains(where: { $0.url.scheme == "mytube" }) {
      SharePlugin.shared?.nudge()
    }
    super.scene(scene, openURLContexts: URLContexts)
  }

  /// Also on every return to the foreground, for a share made while iOS
  /// would not open the app: the link has been waiting in the app group,
  /// and this is the next moment anyone will see it arrive.
  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    SharePlugin.shared?.nudge()
  }
}
