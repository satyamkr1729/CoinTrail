import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  override func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
    let gmailAuth = (UIApplication.shared.delegate as? AppDelegate)?.gmailAuth
    let remaining = contexts.filter { gmailAuth?.resume(with: $0.url) != true }
    if !remaining.isEmpty { super.scene(scene, openURLContexts: remaining) }
  }
}
