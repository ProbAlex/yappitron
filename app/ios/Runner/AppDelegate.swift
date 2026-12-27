import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {

  private(set) var sharedEngine: FlutterEngine?

  /// Lazily creates and starts the single shared `FlutterEngine` on the main thread, registers
  /// all Flutter plugins, and attaches Yappitron's native MethodChannels.
  ///
  /// Used by both `SceneDelegate` (foreground UI) and `YapCallKitManager` (killed-state VoIP
  /// push / lock-screen answer wake) so only one engine ever exists in the process.
  @discardableResult
  func ensureSharedEngine() -> FlutterEngine {
    if Thread.isMainThread {
      return ensureSharedEngineOnMain()
    }
    return DispatchQueue.main.sync {
      ensureSharedEngineOnMain()
    }
  }

  private func ensureSharedEngineOnMain() -> FlutterEngine {
    if let existing = sharedEngine {
      return existing
    }

    let engine = FlutterEngine(name: "yappitron_main")
    _ = engine.run()
    GeneratedPluginRegistrant.register(with: engine)

    let messenger = engine.binaryMessenger

    let callkitChannel = FlutterMethodChannel(
      name: "tech.leafyserver.yappitron/callkit",
      binaryMessenger: messenger
    )
    YapCallKitManager.shared.attach(channel: callkitChannel)

    let mediaChannel = FlutterMethodChannel(
      name: "tech.leafyserver.yappitron/media",
      binaryMessenger: messenger
    )
    YapPhotoEncoder.register(channel: mediaChannel)

    let apnsChannel = FlutterMethodChannel(
      name: "tech.leafyserver.yappitron/apns_push",
      binaryMessenger: messenger
    )
    YapApnsPushManager.shared.attach(channel: apnsChannel)

    self.sharedEngine = engine
    return engine
  }

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    Self.anchorYapFfiSymbols()
    YapCallKitManager.shared.onNeedsFlutterEngine = { [weak self] in
      _ = self?.ensureSharedEngine()
    }
    // Prepare PushKit + CallKit and UNUserNotificationCenter early so killed-state VoIP pushes
    // and cold-start notification taps are handled synchronously before a UIScene connects.
    YapCallKitManager.shared.prepareEarly()
    YapApnsPushManager.shared.prepareEarly()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    YapApnsPushManager.shared.didRegisterForRemoteNotifications(deviceToken: deviceToken)
    super.application(application, didRegisterForRemoteNotificationsWithDeviceToken: deviceToken)
  }

  override func application(
    _ application: UIApplication,
    didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    YapApnsPushManager.shared.didFailToRegisterForRemoteNotifications(error: error)
    super.application(application, didFailToRegisterForRemoteNotificationsWithError: error)
  }

  override func application(
    _ application: UIApplication,
    didReceiveRemoteNotification userInfo: [AnyHashable: Any],
    fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
  ) {
    let nestedData = userInfo["data"] as? [AnyHashable: Any]
    let pushType = (userInfo["t"] as? String) ?? (nestedData?["t"] as? String)
    if pushType == "call_cancel" {
      let uuid =
        (userInfo["uuid"] as? String)
        ?? (nestedData?["uuid"] as? String)
        ?? (userInfo["call_id"] as? String)
        ?? (nestedData?["call_id"] as? String)
        ?? (userInfo["callId"] as? String)
        ?? (nestedData?["callId"] as? String)
      if let uuid = uuid, !uuid.isEmpty {
        if Thread.isMainThread {
          YapCallKitManager.shared.dismissIncomingCall(externalUuid: uuid)
        } else {
          DispatchQueue.main.sync {
            YapCallKitManager.shared.dismissIncomingCall(externalUuid: uuid)
          }
        }
      }
      completionHandler(.newData)
      return
    }
    completionHandler(.noData)
  }

  /// Dead-strip-proof reference to Rust FFI C entry points so `DynamicLibrary.process()` in Dart
  /// always resolves `yap_call` and `yap_free` from the statically linked `YapFfi.xcframework`.
  @inline(never)
  private static func anchorYapFfiSymbols() {
    let callSymbol = yap_call
    let freeSymbol = yap_free
    withExtendedLifetime((callSymbol, freeSymbol)) {}
  }
}
