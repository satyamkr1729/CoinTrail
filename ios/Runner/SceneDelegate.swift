import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  override func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
    let appDelegate = UIApplication.shared.delegate as? AppDelegate
    let remaining = contexts.filter {
      if appDelegate?.gmailAuth.resume(with: $0.url) == true { return false }
      return appDelegate?.outlookAuth.resume(with: $0.url, sourceApplication: $0.options.sourceApplication) != true
    }
    if !remaining.isEmpty { super.scene(scene, openURLContexts: remaining) }
  }
}
