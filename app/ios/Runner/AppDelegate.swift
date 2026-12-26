import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    Self.anchorYapFfiSymbols()
    // Prepare PushKit + CallKit early so killed-state VoIP pushes are handled synchronously
    // even before a UIScene connects and starts the Flutter engine.
    YapCallKitManager.shared.prepareEarly()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let messenger = engineBridge.applicationRegistrar.messenger()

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
    }
    super.application(
      application,
      didReceiveRemoteNotification: userInfo,
      fetchCompletionHandler: completionHandler
    )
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
