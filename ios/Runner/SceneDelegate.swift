import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  override func sceneWillResignActive(_ scene: UIScene) {
    MekaarPrivacyShield.show(in: window)
    super.sceneWillResignActive(scene)
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    MekaarPrivacyShield.hide(in: window)
    super.sceneDidBecomeActive(scene)
  }
}
