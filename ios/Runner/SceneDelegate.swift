import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  private var pendingInvite: String?

  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    pendingInvite = invitation(in: connectionOptions.urlContexts)
  }

  // On cold start the storyboard's Flutter engine may still be starting in
  // willConnectTo. Keep the link in memory only until this scene is active.
  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    sendPendingInvite()
  }

  override func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
    super.scene(scene, openURLContexts: contexts)
    guard let link = invitation(in: contexts) else { return }
    pendingInvite = link
    if scene.activationState == .foregroundActive { sendPendingInvite() }
  }

  private func invitation(in contexts: Set<UIOpenURLContext>) -> String? {
    guard contexts.count == 1, let url = contexts.first?.url,
          url.scheme == "pappus-invite", url.absoluteString.utf8.count <= 512,
          url.fragment?.hasPrefix("pappus-invite=") == true else { return nil }
    return url.absoluteString
  }

  private func sendPendingInvite() {
    guard let link = pendingInvite,
          let controller = window?.rootViewController as? FlutterViewController else { return }
    pendingInvite = nil
    FlutterBasicMessageChannel(
      name: "dev.calyptra.pappus/invite",
      binaryMessenger: controller.binaryMessenger,
      codec: FlutterStringCodec.sharedInstance()
    ).sendMessage(link)
  }
}
