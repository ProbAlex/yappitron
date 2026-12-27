import Flutter
import Foundation
import UIKit
import UserNotifications

/// Native iOS direct-APNs push notification bridge for `tech.leafyserver.yappitron/apns_push`.
///
/// Key invariants:
/// - `prepareEarly()` is called in `AppDelegate.application(_:didFinishLaunchingWithOptions:)` so
///   cold-start notification taps are captured before the Flutter engine finishes initializing.
/// - `attach(channel:)` and `"init"` re-assert `UNUserNotificationCenter.current().delegate = self`
///   so direct APNs handling takes precedence even if `FLTFirebaseMessagingPlugin` is registered.
/// - Never logs device tokens, conversation IDs, or notification content.
final class YapApnsPushManager: NSObject, UNUserNotificationCenterDelegate {

  static let shared = YapApnsPushManager()

  static var isSandbox: Bool {
    #if DEBUG
    return true
    #else
    return false
    #endif
  }

  private var channel: FlutterMethodChannel?
  private var isDartReady = false
  private var cachedTokenHex: String?
  private var activeConversationId: String?
  private var pendingOpenChatId: String?
  private var tokenWaiters: [UUID: (Result<String, Error>) -> Void] = [:]

  private override init() {
    super.init()
  }

  /// Claims `UNUserNotificationCenter.current().delegate` early on the main thread so cold-start
  /// notification taps are buffered until Dart attaches.
  func prepareEarly() {
    let assign = {
      UNUserNotificationCenter.current().delegate = self
    }
    if Thread.isMainThread {
      assign()
    } else {
      DispatchQueue.main.async(execute: assign)
    }
  }

  /// Attaches the Flutter MethodChannel and re-asserts the notification center delegate.
  func attach(channel: FlutterMethodChannel) {
    self.channel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handleMethodCall(call, result: result)
    }
    prepareEarly()
  }

  /// Forwarded from `AppDelegate.application(_:didRegisterForRemoteNotificationsWithDeviceToken:)`.
  func didRegisterForRemoteNotifications(deviceToken: Data) {
    let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
    let work = {
      self.cachedTokenHex = hex
      let waiters = Array(self.tokenWaiters.values)
      self.tokenWaiters.removeAll()
      for waiter in waiters {
        waiter(.success(hex))
      }
      if let channel = self.channel, self.isDartReady {
        channel.invokeMethod("onToken", arguments: [
          "token": hex,
          "sandbox": Self.isSandbox,
        ])
      }
    }
    if Thread.isMainThread {
      work()
    } else {
      DispatchQueue.main.async(execute: work)
    }
  }

  /// Forwarded from `AppDelegate.application(_:didFailToRegisterForRemoteNotificationsWithError:)`.
  func didFailToRegisterForRemoteNotifications(error: Error) {
    let work = {
      let waiters = Array(self.tokenWaiters.values)
      self.tokenWaiters.removeAll()
      for waiter in waiters {
        waiter(.failure(error))
      }
    }
    if Thread.isMainThread {
      work()
    } else {
      DispatchQueue.main.async(execute: work)
    }
  }

  // MARK: - MethodChannel (Dart -> Native)

  private func handleMethodCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "init":
      isDartReady = true
      UNUserNotificationCenter.current().delegate = self

      UNUserNotificationCenter.current().getNotificationSettings { settings in
        if settings.authorizationStatus == .authorized
          || settings.authorizationStatus == .provisional
        {
          DispatchQueue.main.async {
            UIApplication.shared.registerForRemoteNotifications()
          }
        }
      }

      let initial = pendingOpenChatId
      pendingOpenChatId = nil

      var response: [String: Any] = [
        "sandbox": Self.isSandbox,
      ]
      if let initial = initial, !initial.isEmpty {
        response["initialChatId"] = initial
        response["initialChat"] = initial
      }
      if let token = cachedTokenHex, !token.isEmpty {
        response["token"] = token
      }
      result(response)

    case "getPermission", "permissionState":
      UNUserNotificationCenter.current().getNotificationSettings { settings in
        let status: String
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
          status = "granted"
        case .denied:
          status = "denied"
        case .notDetermined:
          status = "prompt"
        @unknown default:
          status = "prompt"
        }
        DispatchQueue.main.async {
          result(status)
        }
      }

    case "requestAndRegister", "requestAndGetToken":
      UNUserNotificationCenter.current().requestAuthorization(
        options: [.alert, .badge, .sound]
      ) { [weak self] granted, _ in
        DispatchQueue.main.async {
          guard let self = self, granted else {
            result(nil)
            return
          }
          UNUserNotificationCenter.current().delegate = self

          let waiterId = UUID()
          var completed = false
          var timeoutItem: DispatchWorkItem?

          let finish: (Any?) -> Void = { value in
            guard !completed else { return }
            completed = true
            self.tokenWaiters.removeValue(forKey: waiterId)
            timeoutItem?.cancel()
            timeoutItem = nil
            result(value)
          }

          self.tokenWaiters[waiterId] = { [weak self] outcome in
            guard let self = self else {
              finish(nil)
              return
            }
            switch outcome {
            case .success(let hex):
              finish([
                "token": hex,
                "sandbox": Self.isSandbox,
              ])
            case .failure:
              if let cached = self.cachedTokenHex, !cached.isEmpty {
                finish([
                  "token": cached,
                  "sandbox": Self.isSandbox,
                ])
              } else {
                finish(nil)
              }
            }
          }

          let workItem = DispatchWorkItem { [weak self] in
            guard let self = self else {
              finish(nil)
              return
            }
            if let cached = self.cachedTokenHex, !cached.isEmpty {
              finish([
                "token": cached,
                "sandbox": Self.isSandbox,
              ])
            } else {
              finish(nil)
            }
          }
          timeoutItem = workItem
          DispatchQueue.main.asyncAfter(deadline: .now() + 10.0, execute: workItem)

          UIApplication.shared.registerForRemoteNotifications()
        }
      }

    case "unregister":
      UIApplication.shared.unregisterForRemoteNotifications()
      cachedTokenHex = nil
      clearAppBadge()
      result(nil)

    case "setActiveConversation":
      let rawId: String?
      if let direct = call.arguments as? String {
        rawId = direct
      } else if let args = call.arguments as? [String: Any] {
        rawId = (args["conversationId"] as? String) ?? (args["convId"] as? String)
      } else {
        rawId = nil
      }

      if let convId = rawId, !convId.isEmpty {
        activeConversationId = convId
        removeDeliveredNotifications(forConversationId: convId)
      } else {
        activeConversationId = nil
      }
      result(nil)

    case "clearBadge":
      clearAppBadge()
      result(nil)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - UNUserNotificationCenterDelegate

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    let userInfo = notification.request.content.userInfo
    let pushType = Self.extractField("t", from: userInfo)
    let convId = Self.extractField("c", from: userInfo)

    let evaluate = {
      if pushType == "call_cancel" {
        completionHandler([])
        return
      }
      if let convId = convId, !convId.isEmpty, convId == self.activeConversationId {
        completionHandler([])
        return
      }
      completionHandler([.banner, .list, .sound, .badge])
    }

    if Thread.isMainThread {
      evaluate()
    } else {
      DispatchQueue.main.async(execute: evaluate)
    }
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let userInfo = response.notification.request.content.userInfo
    let convId = Self.extractField("c", from: userInfo)

    let handle = {
      if let convId = convId, !convId.isEmpty {
        if let channel = self.channel, self.isDartReady {
          channel.invokeMethod("onOpenChat", arguments: [
            "conversationId": convId,
          ])
        } else {
          self.pendingOpenChatId = convId
        }
      }
      completionHandler()
    }

    if Thread.isMainThread {
      handle()
    } else {
      DispatchQueue.main.async(execute: handle)
    }
  }

  // MARK: - Helpers

  private func clearAppBadge() {
    if #available(iOS 16.0, *) {
      UNUserNotificationCenter.current().setBadgeCount(0, withCompletionHandler: nil)
    } else {
      UIApplication.shared.applicationIconBadgeNumber = 0
    }
  }

  private func removeDeliveredNotifications(forConversationId convId: String) {
    let center = UNUserNotificationCenter.current()
    center.getDeliveredNotifications { notifications in
      let matchingIds = notifications.compactMap { notification -> String? in
        let c = Self.extractField("c", from: notification.request.content.userInfo)
        return (c == convId) ? notification.request.identifier : nil
      }
      if !matchingIds.isEmpty {
        center.removeDeliveredNotifications(withIdentifiers: matchingIds)
      }
    }
  }

  private static func extractField(_ key: String, from userInfo: [AnyHashable: Any]) -> String? {
    if let direct = stringValue(userInfo[key]) {
      return direct
    }
    if let nested = userInfo["data"] as? [AnyHashable: Any],
       let nestedValue = stringValue(nested[key]) {
      return nestedValue
    }
    return nil
  }

  private static func stringValue(_ value: Any?) -> String? {
    if let s = value as? String, !s.isEmpty {
      return s
    }
    if let n = value as? NSNumber {
      let s = n.stringValue
      return s.isEmpty ? nil : s
    }
    return nil
  }
}
