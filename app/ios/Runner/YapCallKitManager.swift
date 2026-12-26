import AVFoundation
import CallKit
import Flutter
import Foundation
import PushKit

/// Native iOS PushKit (VoIP) + CallKit bridge for `tech.leafyserver.yappitron/callkit`.
///
/// Key invariants:
/// - `prepareEarly()` is called in `AppDelegate.application(_:didFinishLaunchingWithOptions:)` so
///   PushKit wakes work even when the app was terminated before the Flutter engine attaches.
/// - `pushRegistry(_:didReceiveIncomingPushWith:for:completion:)` ALWAYS invokes
///   `CXProvider.reportNewIncomingCall` synchronously before returning (iOS 13+ PushKit rule).
/// - On China Mainland (`CN`) locales, CallKit & VoIP PushKit registration are skipped gracefully.
final class YapCallKitManager: NSObject, PKPushRegistryDelegate, CXProviderDelegate {

  static let shared = YapCallKitManager()

  private struct CallRecord {
    let uuid: UUID
    let externalUuid: String
    let convId: String
    let callId: String
    let caller: String
    let video: Bool
    let isOutgoing: Bool
  }

  private var channel: FlutterMethodChannel?
  private var provider: CXProvider?
  private let callController = CXCallController()
  private var pushRegistry: PKPushRegistry?

  private var activeCalls: [UUID: CallRecord] = [:]
  private var externalToNativeUuid: [String: UUID] = [:]
  private var appInitiatedAnswers: Set<UUID> = []
  private var appInitiatedEnds: Set<UUID> = []
  private var appInitiatedMutes: [UUID: Bool] = [:]

  private var cachedVoipTokenHex: String?
  private var pendingLaunchCall: [String: Any]?
  private var isPrepared = false
  private var isAudioSessionActivated = false

  private let callKitUnavailableInRegion: Bool

  private override init() {
    self.callKitUnavailableInRegion = YapCallKitManager.isChinaMainlandRegion()
    super.init()
  }

  /// Called early in `didFinishLaunchingWithOptions` so killed-state VoIP pushes are never missed.
  func prepareEarly() {
    guard !callKitUnavailableInRegion else { return }
    guard !isPrepared else { return }
    isPrepared = true

    ensureProvider()

    let registry = PKPushRegistry(queue: .main)
    registry.delegate = self
    registry.desiredPushTypes = [.voIP]
    pushRegistry = registry
  }

  /// Attaches the Flutter MethodChannel once the implicit Flutter engine initializes.
  func attach(channel: FlutterMethodChannel) {
    self.channel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handleMethodCall(call, result: result)
    }
  }

  /// Dismisses an active or ringing incoming CallKit call (e.g. from a background `call_cancel` push).
  func dismissIncomingCall(externalUuid: String, reason: CXCallEndedReason = .remoteEnded) {
    guard !externalUuid.isEmpty else { return }
    let work = {
      self.clearPendingIfMatching(externalUuid: externalUuid)
      guard
        let nativeUuid = self.lookupUuid(for: externalUuid)
          ?? self.lookupUuidByCallId(externalUuid)
      else {
        return
      }
      if let record = self.activeCalls.removeValue(forKey: nativeUuid) {
        self.externalToNativeUuid.removeValue(forKey: record.externalUuid)
        self.clearPendingIfMatching(externalUuid: record.externalUuid)
      }
      self.externalToNativeUuid.removeValue(forKey: externalUuid)
      self.appInitiatedAnswers.remove(nativeUuid)
      self.provider?.reportCall(with: nativeUuid, endedAt: Date(), reason: reason)
    }
    if Thread.isMainThread {
      work()
    } else {
      DispatchQueue.main.sync(execute: work)
    }
  }

  // MARK: - MethodChannel (Dart -> Native)

  private func handleMethodCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]

    switch call.method {
    case "init":
      prepareEarly()
      if let tokenHex = cachedVoipTokenHex {
        emitVoipToken(tokenHex)
      }
      var response: [String: Any] = [
        "callKitEnabled": !callKitUnavailableInRegion,
        "audioSessionActivated": isAudioSessionActivated,
      ]
      if let launchPayload = pendingLaunchCall {
        pendingLaunchCall = nil
        for (key, value) in launchPayload {
          response[key] = value
        }
        response["launchCall"] = launchPayload
      }
      result(response)

    case "reportOutgoingCall":
      guard let uuidStr = args["uuid"] as? String, !uuidStr.isEmpty else {
        result(FlutterError(code: "INVALID_ARGS", message: "reportOutgoingCall requires uuid", details: nil))
        return
      }
      let convId = args["convId"] as? String ?? ""
      let callId = args["callId"] as? String ?? uuidStr
      let handleName = (args["handle"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Yappitron Call"
      let video = args["video"] as? Bool ?? false

      guard !callKitUnavailableInRegion else {
        result(nil)
        return
      }
      ensureProvider()

      let nativeUuid = resolveOrCreateUuid(for: uuidStr)
      let record = CallRecord(
        uuid: nativeUuid,
        externalUuid: uuidStr,
        convId: convId,
        callId: callId,
        caller: handleName,
        video: video,
        isOutgoing: true
      )
      activeCalls[nativeUuid] = record

      let handle = CXHandle(type: .generic, value: handleName)
      let startAction = CXStartCallAction(call: nativeUuid, handle: handle)
      startAction.isVideo = video
      startAction.contactIdentifier = handleName

      let transaction = CXTransaction(action: startAction)
      callController.request(transaction) { [weak self] error in
        if error == nil {
          self?.provider?.reportOutgoingCall(with: nativeUuid, startedConnectingAt: Date())
        }
      }
      result(nil)

    case "reportIncomingCallAnswered":
      guard let uuidStr = args["uuid"] as? String, !uuidStr.isEmpty else {
        result(nil)
        return
      }
      guard !callKitUnavailableInRegion else {
        result(nil)
        return
      }
      if let nativeUuid = lookupUuid(for: uuidStr) ?? lookupUuidByCallId(uuidStr),
         activeCalls[nativeUuid] != nil {
        appInitiatedAnswers.insert(nativeUuid)
        let answerAction = CXAnswerCallAction(call: nativeUuid)
        callController.request(CXTransaction(action: answerAction)) { [weak self] error in
          if error != nil {
            self?.appInitiatedAnswers.remove(nativeUuid)
          }
        }
      }
      result(nil)

    case "reportCallConnected":
      guard let uuidStr = args["uuid"] as? String, !uuidStr.isEmpty else {
        result(nil)
        return
      }
      if let nativeUuid = lookupUuid(for: uuidStr), activeCalls[nativeUuid]?.isOutgoing == true {
        provider?.reportOutgoingCall(with: nativeUuid, connectedAt: Date())
      }
      result(nil)

    case "reportCallEnded":
      guard let uuidStr = args["uuid"] as? String, !uuidStr.isEmpty else {
        result(nil)
        return
      }
      let reason = args["reason"] as? String ?? "localEnded"
      endCall(externalUuid: uuidStr, reason: reason)
      result(nil)

    case "setMuted":
      guard let uuidStr = args["uuid"] as? String, !uuidStr.isEmpty else {
        result(nil)
        return
      }
      let muted = args["muted"] as? Bool ?? false
      if let nativeUuid = lookupUuid(for: uuidStr) {
        appInitiatedMutes[nativeUuid] = muted
        let action = CXSetMutedCallAction(call: nativeUuid, muted: muted)
        callController.request(CXTransaction(action: action)) { [weak self] error in
          if error != nil {
            self?.appInitiatedMutes.removeValue(forKey: nativeUuid)
          }
        }
      }
      result(nil)

    case "setScreenShare":
      // iOS screen sharing runs through the ReplayKit BroadcastExtension rather than an FGS.
      result(nil)

    case "dismissIncomingCall":
      guard let uuidStr = args["uuid"] as? String, !uuidStr.isEmpty else {
        result(nil)
        return
      }
      dismissIncomingCall(externalUuid: uuidStr, reason: .answeredElsewhere)
      result(nil)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func endCall(externalUuid: String, reason: String) {
    clearPendingIfMatching(externalUuid: externalUuid)
    guard let nativeUuid = lookupUuid(for: externalUuid) else { return }

    activeCalls.removeValue(forKey: nativeUuid)
    externalToNativeUuid.removeValue(forKey: externalUuid)

    if reason == "localEnded" {
      appInitiatedEnds.insert(nativeUuid)
      let endAction = CXEndCallAction(call: nativeUuid)
      callController.request(CXTransaction(action: endAction)) { [weak self] error in
        if error != nil {
          self?.appInitiatedEnds.remove(nativeUuid)
          self?.provider?.reportCall(with: nativeUuid, endedAt: Date(), reason: .remoteEnded)
        }
      }
    } else {
      let cxReason: CXCallEndedReason
      switch reason {
      case "remoteEnded":
        cxReason = .remoteEnded
      case "failed":
        cxReason = .failed
      case "unanswered":
        cxReason = .unanswered
      default:
        cxReason = .remoteEnded
      }
      provider?.reportCall(with: nativeUuid, endedAt: Date(), reason: cxReason)
    }
  }

  // MARK: - PKPushRegistryDelegate

  func pushRegistry(
    _ registry: PKPushRegistry,
    didUpdate pushCredentials: PKPushCredentials,
    for type: PKPushType
  ) {
    guard type == .voIP else { return }
    let tokenHex = pushCredentials.token.map { String(format: "%02x", $0) }.joined()
    cachedVoipTokenHex = tokenHex
    emitVoipToken(tokenHex)
  }

  func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
    guard type == .voIP else { return }
    cachedVoipTokenHex = nil
  }

  func pushRegistry(
    _ registry: PKPushRegistry,
    didReceiveIncomingPushWith payload: PKPushPayload,
    for type: PKPushType,
    completion: @escaping () -> Void
  ) {
    guard type == .voIP else {
      completion()
      return
    }

    // Ensure CXProvider exists synchronously before returning (mandatory on iOS 13+).
    ensureProvider()
    guard let provider = self.provider else {
      completion()
      return
    }

    let raw = extractPayloadMap(from: payload.dictionaryPayload)
    let pushType = stringValue(raw["t"])

    let callId = stringValue(raw["callId"]) ?? stringValue(raw["call_id"]) ?? ""
    let convId = stringValue(raw["c"]) ?? stringValue(raw["convId"]) ?? stringValue(raw["conv_id"]) ?? ""
    let caller = stringValue(raw["caller"]) ?? stringValue(raw["caller_name"]) ?? "Incoming call"
    let video = boolValue(raw["video"])
    let uuidCandidate = stringValue(raw["uuid"]) ?? (callId.isEmpty ? nil : callId)

    let nativeUuid = uuidCandidate.flatMap(UUID.init(uuidString:)) ?? UUID()
    let externalUuid = uuidCandidate ?? nativeUuid.uuidString.lowercased()
    let effectiveCallId = callId.isEmpty ? externalUuid : callId

    let isMalformedOrCancel = (pushType == "call_cancel") || (convId.isEmpty && callId.isEmpty && uuidCandidate == nil)

    let update = CXCallUpdate()
    update.remoteHandle = CXHandle(type: .generic, value: caller)
    update.localizedCallerName = caller
    update.hasVideo = isMalformedOrCancel ? false : video
    update.supportsHolding = false
    update.supportsGrouping = false
    update.supportsUngrouping = false
    update.supportsDTMF = false

    if isMalformedOrCancel {
      // Apple strictly requires every VoIP push to invoke reportNewIncomingCall synchronously.
      // Report and immediately terminate so iOS never blacklists this device's VoIP token.
      provider.reportNewIncomingCall(with: nativeUuid, update: update) { _ in
        provider.reportCall(with: nativeUuid, endedAt: Date(), reason: .remoteEnded)
        completion()
      }
      return
    }

    let record = CallRecord(
      uuid: nativeUuid,
      externalUuid: externalUuid,
      convId: convId,
      callId: effectiveCallId,
      caller: caller,
      video: video,
      isOutgoing: false
    )
    activeCalls[nativeUuid] = record
    externalToNativeUuid[externalUuid] = nativeUuid

    provider.reportNewIncomingCall(with: nativeUuid, update: update) { [weak self] error in
      if error != nil {
        self?.activeCalls.removeValue(forKey: nativeUuid)
        self?.externalToNativeUuid.removeValue(forKey: externalUuid)
      } else {
        self?.deliverIncomingCall(record)
      }
      completion()
    }
  }

  // MARK: - CXProviderDelegate

  func providerDidReset(_ provider: CXProvider) {
    isAudioSessionActivated = false
    activeCalls.removeAll()
    externalToNativeUuid.removeAll()
    appInitiatedAnswers.removeAll()
    appInitiatedEnds.removeAll()
    appInitiatedMutes.removeAll()
    pendingLaunchCall = nil
  }

  func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
    let isVideo = activeCalls[action.callUUID]?.video ?? action.isVideo
    configureAudioSession(video: isVideo)
    action.fulfill()
  }

  func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
    let wasAppInitiated = appInitiatedAnswers.remove(action.callUUID) != nil
    guard let record = activeCalls[action.callUUID] else {
      action.fail()
      return
    }
    configureAudioSession(video: record.video)
    if !wasAppInitiated {
      deliverAnswerCall(record)
    }
    action.fulfill()
  }

  func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
    appInitiatedAnswers.remove(action.callUUID)
    let wasAppInitiated = appInitiatedEnds.remove(action.callUUID) != nil
    let record = activeCalls.removeValue(forKey: action.callUUID)
    if let record = record {
      externalToNativeUuid.removeValue(forKey: record.externalUuid)
      clearPendingIfMatching(externalUuid: record.externalUuid)
      if !wasAppInitiated {
        invokeOnMain("onEndCall", arguments: [
          "uuid": record.externalUuid,
          "convId": record.convId,
          "callId": record.callId,
        ])
      }
    }
    action.fulfill()
  }

  func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
    let expected = appInitiatedMutes.removeValue(forKey: action.callUUID)
    if expected != action.isMuted {
      let externalUuid = activeCalls[action.callUUID]?.externalUuid ?? action.callUUID.uuidString.lowercased()
      invokeOnMain("onMuteChanged", arguments: [
        "uuid": externalUuid,
        "muted": action.isMuted,
      ])
    }
    action.fulfill()
  }

  func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
    isAudioSessionActivated = true
    invokeOnMain("onAudioSessionActivated", arguments: nil)
  }

  func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
    isAudioSessionActivated = false
    invokeOnMain("onAudioSessionDeactivated", arguments: nil)
  }

  // MARK: - Helpers

  private func ensureProvider() {
    guard provider == nil else { return }
    let config = CXProviderConfiguration()
    config.supportsVideo = true
    config.maximumCallsPerCallGroup = 1
    config.maximumCallGroups = 1
    config.supportedHandleTypes = [.generic]
    config.includesCallsInRecents = true

    let newProvider = CXProvider(configuration: config)
    newProvider.setDelegate(self, queue: nil)
    provider = newProvider
  }

  private func configureAudioSession(video: Bool) {
    let session = AVAudioSession.sharedInstance()
    do {
      let mode: AVAudioSession.Mode = video ? .videoChat : .voiceChat
      try session.setCategory(
        .playAndRecord,
        mode: mode,
        options: [.allowBluetooth, .allowBluetoothA2DP]
      )
    } catch {
      // LiveKit / WebRTC also configures the audio session once CallKit activates it.
    }
  }

  private func emitVoipToken(_ tokenHex: String) {
    #if DEBUG
    let isSandbox = true
    #else
    let isSandbox = false
    #endif
    invokeOnMain("onVoipToken", arguments: [
      "token": tokenHex,
      "sandbox": isSandbox,
    ])
  }

  private func deliverIncomingCall(_ record: CallRecord) {
    if channel != nil {
      invokeOnMain("onIncomingCall", arguments: [
        "uuid": record.externalUuid,
        "convId": record.convId,
        "callId": record.callId,
        "caller": record.caller,
        "video": record.video,
      ])
    } else {
      pendingLaunchCall = [
        "uuid": record.externalUuid,
        "convId": record.convId,
        "callId": record.callId,
        "caller": record.caller,
        "video": record.video,
        "action": "incoming",
      ]
    }
  }

  private func deliverAnswerCall(_ record: CallRecord) {
    if channel != nil {
      clearPendingIfMatching(externalUuid: record.externalUuid)
      invokeOnMain("onAnswerCall", arguments: [
        "uuid": record.externalUuid,
        "convId": record.convId,
        "callId": record.callId,
        "video": record.video,
      ])
    } else {
      pendingLaunchCall = [
        "uuid": record.externalUuid,
        "convId": record.convId,
        "callId": record.callId,
        "caller": record.caller,
        "video": record.video,
        "action": "answer",
      ]
    }
  }

  private func invokeOnMain(_ method: String, arguments: Any?) {
    DispatchQueue.main.async { [weak self] in
      self?.channel?.invokeMethod(method, arguments: arguments)
    }
  }

  private func resolveOrCreateUuid(for externalUuid: String) -> UUID {
    if let existing = externalToNativeUuid[externalUuid] {
      return existing
    }
    let resolved = UUID(uuidString: externalUuid) ?? UUID()
    externalToNativeUuid[externalUuid] = resolved
    return resolved
  }

  private func lookupUuid(for externalUuid: String) -> UUID? {
    if let mapped = externalToNativeUuid[externalUuid] {
      return mapped
    }
    return UUID(uuidString: externalUuid)
  }

  private func lookupUuidByCallId(_ callId: String) -> UUID? {
    return activeCalls.values.first(where: { $0.callId == callId })?.uuid
  }

  private func clearPendingIfMatching(externalUuid: String) {
    if let pendingUuid = pendingLaunchCall?["uuid"] as? String, pendingUuid == externalUuid {
      pendingLaunchCall = nil
    }
  }

  private func extractPayloadMap(from dict: [AnyHashable: Any]) -> [String: Any] {
    var result: [String: Any] = [:]
    for (k, v) in dict {
      if let key = k as? String {
        result[key] = v
      }
    }
    if let nested = result["data"] as? [String: Any] {
      for (k, v) in nested where result[k] == nil {
        result[k] = v
      }
    }
    return result
  }

  private func stringValue(_ value: Any?) -> String? {
    if let s = value as? String {
      return s.isEmpty ? nil : s
    }
    if let n = value as? NSNumber {
      return n.stringValue
    }
    return nil
  }

  private func boolValue(_ value: Any?) -> Bool {
    if let b = value as? Bool { return b }
    if let n = value as? NSNumber { return n.boolValue }
    if let s = value as? String {
      let lower = s.lowercased()
      return lower == "true" || lower == "1"
    }
    return false
  }

  private static func isChinaMainlandRegion() -> Bool {
    if #available(iOS 16.0, *) {
      return Locale.current.region?.identifier.uppercased() == "CN"
    } else {
      return Locale.current.regionCode?.uppercased() == "CN"
    }
  }
}
