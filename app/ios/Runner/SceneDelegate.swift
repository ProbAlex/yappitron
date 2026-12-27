import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {

  private var backgroundFlushTaskId: UIBackgroundTaskIdentifier = .invalid
  private var backgroundFlushWorkItem: DispatchWorkItem?

  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    guard let windowScene = scene as? UIWindowScene else {
      super.scene(scene, willConnectTo: session, options: connectionOptions)
      return
    }

    if let appDelegate = UIApplication.shared.delegate as? AppDelegate {
      let engine = appDelegate.ensureSharedEngine()
      if engine.viewController == nil {
        let vc = FlutterViewController(engine: engine, nibName: nil, bundle: nil)
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = vc
        self.window = window
        window.makeKeyAndVisible()
      } else if self.window == nil, let existingVc = engine.viewController {
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = existingVc
        self.window = window
        window.makeKeyAndVisible()
      }
    }

    super.scene(scene, willConnectTo: session, options: connectionOptions)
  }

  override func sceneDidEnterBackground(_ scene: UIScene) {
    super.sceneDidEnterBackground(scene)

    endBackgroundFlushTask()

    // Grant Dart a brief 2s window to flush its WebSocket `{"t":"bg"}` + TCP FIN cleanly before
    // iOS suspends the process.
    let taskId = UIApplication.shared.beginBackgroundTask(withName: "yap-ws-suspend") { [weak self] in
      DispatchQueue.main.async {
        self?.endBackgroundFlushTask()
      }
    }
    guard taskId != .invalid else { return }
    backgroundFlushTaskId = taskId

    let workItem = DispatchWorkItem { [weak self] in
      self?.endBackgroundFlushTask()
    }
    backgroundFlushWorkItem = workItem
    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: workItem)
  }

  override func sceneWillEnterForeground(_ scene: UIScene) {
    endBackgroundFlushTask()
    super.sceneWillEnterForeground(scene)
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    YapCallKitManager.shared.onSceneDidBecomeActive()
  }

  private func endBackgroundFlushTask() {
    backgroundFlushWorkItem?.cancel()
    backgroundFlushWorkItem = nil
    if backgroundFlushTaskId != .invalid {
      let id = backgroundFlushTaskId
      backgroundFlushTaskId = .invalid
      UIApplication.shared.endBackgroundTask(id)
    }
  }
}
