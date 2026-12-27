import AVFoundation
import CallKit
import Flutter
import Foundation
import PushKit
import UIKit
#if canImport(livekit_client)
import livekit_client
#endif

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

  private static var isSandbox: Bool {
    #if DEBUG
    return true
    #else
    return false
    #endif
  }

  /// Invoked on the main thread when a killed/locked-state VoIP push or CallKit answer needs
  /// the shared `FlutterEngine` booted immediately.
  var onNeedsFlutterEngine: (() -> Void)?

  private var channel: FlutterMethodChannel?
  private var provider: CXProvider?
  private let callController = CXCallController()
  private var pushRegistry: PKPushRegistry?

  private var activeCalls: [UUID: CallRecord] = [:]
  private var externalToNativeUuid: [String: UUID] = [:]
  private var appInitiatedAnswers: Set<UUID> = []
  private var appInitiatedEnds: Set<UUID> = []
  private var appInitiatedMutes: [UUID: [Bool]] = [:]
  private var ringTimers: [UUID: DispatchSourceTimer] = [:]

  private var cachedVoipTokenHex: String?
  private var pendingLaunchCall: [String: Any]?
  private var isPrepared = false
  private var isDartReady = false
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

  /// Called from `SceneDelegate.sceneDidBecomeActive` so a first-time CallKit call answered on
  /// the Lock Screen immediately prompts for microphone access and enables audio input once unlocked.
  func onSceneDidBecomeActive() {
    guard isAudioSessionActivated, !activeCalls.isEmpty else { return }
    let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    guard micStatus == .notDetermined else { return }
    AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
      DispatchQueue.main.async {
        guard let self = self, self.isAudioSessionActivated else { return }
        self.setLiveKitAudioEngine(inputAvailable: granted, outputAvailable: true)
        if granted, self.channel != nil && self.isDartReady {
          self.invokeOnMain("onAudioSessionActivated", arguments: nil)
        }
      }
    }
  }

  /// Dismisses an active or ringing incoming CallKit call (e.g. from a background `call_cancel` push).
  func dismissIncomingCall(
    externalUuid: String,
    reason: CXCallEndedReason = .remoteEnded,
    notifyDart: Bool = true
  ) {
    guard !externalUuid.isEmpty else { return }
    let work = {
      self.clearPendingIfMatching(externalUuid: externalUuid)
      guard
        let nativeUuid = self.lookupUuid(for: externalUuid)
          ?? self.lookupUuidByCallId(externalUuid)
      else {
        return
      }
      let record = self.activeCalls.removeValue(forKey: nativeUuid)
      if let record = record {
        self.externalToNativeUuid.removeValue(forKey: record.externalUuid)
        self.clearPendingIfMatching(externalUuid: record.externalUuid)
      }
      self.cancelRingTimer(for: nativeUuid)
      self.externalToNativeUuid.removeValue(forKey: externalUuid)
      self.appInitiatedAnswers.remove(nativeUuid)
      self.appInitiatedEnds.remove(nativeUuid)
      self.appInitiatedMutes.removeValue(forKey: nativeUuid)
      if self.activeCalls.isEmpty && !self.isAudioSessionActivated {
        self.setLiveKitAudioEngine(available: true)
      }
      self.provider?.reportCall(with: nativeUuid, endedAt: Date(), reason: reason)
      if notifyDart, let record = record, self.channel != nil && self.isDartReady {
        self.invokeOnMain("onEndCall", arguments: [
          "uuid": record.externalUuid,
          "convId": record.convId,
          "callId": record.callId,
        ])
      }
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
      isDartReady = true
      prepareEarly()
      var response: [String: Any] = [
        "callKitEnabled": !callKitUnavailableInRegion,
        "audioSessionActivated": isAudioSessionActivated,
      ]
      if let tokenHex = cachedVoipTokenHex {
        response["voipToken"] = tokenHex
        response["voipSandbox"] = Self.isSandbox
        emitVoipToken(tokenHex)
      }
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
        guard error == nil else { return }
        DispatchQueue.main.async {
          guard let self = self, let provider = self.provider else { return }
          let update = CXCallUpdate()
          update.remoteHandle = handle
          update.localizedCallerName = handleName
          update.hasVideo = video
          update.supportsHolding = false
          update.supportsGrouping = false
          update.supportsUngrouping = false
          update.supportsDTMF = false
          provider.reportCall(with: nativeUuid, updated: update)
          provider.reportOutgoingCall(with: nativeUuid, startedConnectingAt: Date())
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
        cancelRingTimer(for: nativeUuid)
        appInitiatedAnswers.insert(nativeUuid)
        let answerAction = CXAnswerCallAction(call: nativeUuid)
        callController.request(CXTransaction(action: answerAction)) { [weak self] error in
          if error != nil {
            DispatchQueue.main.async {
              self?.appInitiatedAnswers.remove(nativeUuid)
            }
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
        appInitiatedMutes[nativeUuid, default: []].append(muted)
        let action = CXSetMutedCallAction(call: nativeUuid, muted: muted)
        callController.request(CXTransaction(action: action)) { [weak self] error in
          if error != nil {
            DispatchQueue.main.async {
              guard let self = self else { return }
              if var queue = self.appInitiatedMutes[nativeUuid], !queue.isEmpty {
                queue.removeLast()
                if queue.isEmpty {
                  self.appInitiatedMutes.removeValue(forKey: nativeUuid)
                } else {
                  self.appInitiatedMutes[nativeUuid] = queue
                }
              }
            }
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
      dismissIncomingCall(externalUuid: uuidStr, reason: .answeredElsewhere, notifyDart: false)
      result(nil)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func endCall(externalUuid: String, reason: String) {
    clearPendingIfMatching(externalUuid: externalUuid)
    guard let nativeUuid = lookupUuid(for: externalUuid) ?? lookupUuidByCallId(externalUuid) else {
      return
    }

    cancelRingTimer(for: nativeUuid)
    if let record = activeCalls.removeValue(forKey: nativeUuid) {
      externalToNativeUuid.removeValue(forKey: record.externalUuid)
      clearPendingIfMatching(externalUuid: record.externalUuid)
    }
    externalToNativeUuid.removeValue(forKey: externalUuid)
    appInitiatedAnswers.remove(nativeUuid)
    appInitiatedMutes.removeValue(forKey: nativeUuid)

    if reason == "localEnded" {
      appInitiatedEnds.insert(nativeUuid)
      let endAction = CXEndCallAction(call: nativeUuid)
      callController.request(CXTransaction(action: endAction)) { [weak self] error in
        if error != nil {
          DispatchQueue.main.async {
            guard let self = self else { return }
            self.appInitiatedEnds.remove(nativeUuid)
            if self.activeCalls.isEmpty && !self.isAudioSessionActivated {
              self.setLiveKitAudioEngine(available: true)
            }
            self.provider?.reportCall(with: nativeUuid, endedAt: Date(), reason: .remoteEnded)
          }
        }
      }
    } else {
      if activeCalls.isEmpty && !isAudioSessionActivated {
        setLiveKitAudioEngine(available: true)
      }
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
    let effectiveCallId = callId.isEmpty ? (uuidCandidate ?? "") : callId

    let isMalformedOrCancel = (pushType == "call_cancel") || convId.isEmpty || effectiveCallId.isEmpty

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

    setLiveKitAudioEngine(available: false)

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
      let finish = {
        if error != nil {
          self?.cancelRingTimer(for: nativeUuid)
          self?.activeCalls.removeValue(forKey: nativeUuid)
          self?.externalToNativeUuid.removeValue(forKey: externalUuid)
          if self?.activeCalls.isEmpty == true && self?.isAudioSessionActivated == false {
            self?.setLiveKitAudioEngine(available: true)
          }
        } else {
          self?.startRingTimer(for: nativeUuid)
          self?.deliverIncomingCall(record)
          self?.requestFlutterEngine()
        }
        completion()
      }
      if Thread.isMainThread {
        finish()
      } else {
        DispatchQueue.main.async(execute: finish)
      }
    }
  }

  // MARK: - CXProviderDelegate

  func providerDidReset(_ provider: CXProvider) {
    cancelAllRingTimers()
    isAudioSessionActivated = false
    activeCalls.removeAll()
    externalToNativeUuid.removeAll()
    appInitiatedAnswers.removeAll()
    appInitiatedEnds.removeAll()
    appInitiatedMutes.removeAll()
    pendingLaunchCall = nil
    setLiveKitAudioEngine(available: true)
  }

  func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
    let isVideo = activeCalls[action.callUUID]?.video ?? action.isVideo
    setLiveKitAudioEngine(available: false)
    configureAudioSession(video: isVideo)
    action.fulfill()
  }

  func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
    cancelRingTimer(for: action.callUUID)
    let wasAppInitiated = appInitiatedAnswers.remove(action.callUUID) != nil
    guard let record = activeCalls[action.callUUID] else {
      action.fail()
      return
    }
    if !isAudioSessionActivated {
      setLiveKitAudioEngine(available: false)
    }
    configureAudioSession(video: record.video)
    if !wasAppInitiated {
      deliverAnswerCall(record)
    }
    requestFlutterEngine()
    action.fulfill()
  }

  func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
    cancelRingTimer(for: action.callUUID)
    appInitiatedAnswers.remove(action.callUUID)
    appInitiatedMutes.removeValue(forKey: action.callUUID)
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
    if activeCalls.isEmpty && !isAudioSessionActivated {
      setLiveKitAudioEngine(available: true)
    }
    action.fulfill()
  }

  func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
    var expected: Bool?
    if var queue = appInitiatedMutes[action.callUUID], !queue.isEmpty {
      expected = queue.removeFirst()
      if queue.isEmpty {
        appInitiatedMutes.removeValue(forKey: action.callUUID)
      } else {
        appInitiatedMutes[action.callUUID] = queue
      }
    }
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
    let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    if micStatus == .notDetermined,
       UIApplication.shared.applicationState == .active {
      // Enable output immediately while prompting for microphone so remote audio starts without delay.
      setLiveKitAudioEngine(inputAvailable: false, outputAvailable: true)
      AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
        DispatchQueue.main.async {
          guard let self = self, self.isAudioSessionActivated else { return }
          self.setLiveKitAudioEngine(inputAvailable: granted, outputAvailable: true)
          if self.channel != nil && self.isDartReady {
            self.invokeOnMain("onAudioSessionActivated", arguments: nil)
          }
        }
      }
      return
    }
    setLiveKitAudioEngine(inputAvailable: micStatus == .authorized, outputAvailable: true)
    if channel != nil && isDartReady {
      invokeOnMain("onAudioSessionActivated", arguments: nil)
    }
  }

  func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
    isAudioSessionActivated = false
    setLiveKitAudioEngine(available: false)
    if channel != nil && isDartReady {
      invokeOnMain("onAudioSessionDeactivated", arguments: nil)
    }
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

  private func setLiveKitAudioEngine(available: Bool) {
    setLiveKitAudioEngine(inputAvailable: available, outputAvailable: available)
  }

  private func setLiveKitAudioEngine(inputAvailable: Bool, outputAvailable: Bool) {
    #if canImport(livekit_client)
    LiveKitPlugin.setEngineAvailability(
      isInputAvailable: inputAvailable,
      isOutputAvailable: outputAvailable
    )
    #endif
  }

  private func requestFlutterEngine() {
    let notify: () -> Void = { [weak self] in
      self?.onNeedsFlutterEngine?()
    }
    if Thread.isMainThread {
      notify()
    } else {
      DispatchQueue.main.async(execute: notify)
    }
  }

  private func startRingTimer(for nativeUuid: UUID) {
    cancelRingTimer(for: nativeUuid)
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(deadline: .now() + 60.0)
    timer.setEventHandler { [weak self] in
      guard let self = self else { return }
      self.cancelRingTimer(for: nativeUuid)
      guard let record = self.activeCalls.removeValue(forKey: nativeUuid) else { return }
      self.externalToNativeUuid.removeValue(forKey: record.externalUuid)
      self.clearPendingIfMatching(externalUuid: record.externalUuid)
      self.appInitiatedAnswers.remove(nativeUuid)
      self.appInitiatedEnds.remove(nativeUuid)
      self.appInitiatedMutes.removeValue(forKey: nativeUuid)
      if self.activeCalls.isEmpty && !self.isAudioSessionActivated {
        self.setLiveKitAudioEngine(available: true)
      }
      self.provider?.reportCall(with: nativeUuid, endedAt: Date(), reason: .unanswered)
      if self.channel != nil && self.isDartReady {
        self.invokeOnMain("onEndCall", arguments: [
          "uuid": record.externalUuid,
          "convId": record.convId,
          "callId": record.callId,
        ])
      }
    }
    ringTimers[nativeUuid] = timer
    timer.resume()
  }

  private func cancelRingTimer(for nativeUuid: UUID) {
    if let timer = ringTimers.removeValue(forKey: nativeUuid) {
      timer.cancel()
    }
  }

  private func cancelAllRingTimers() {
    for timer in ringTimers.values {
      timer.cancel()
    }
    ringTimers.removeAll()
  }

  private func emitVoipToken(_ tokenHex: String) {
    guard channel != nil && isDartReady else { return }
    invokeOnMain("onVoipToken", arguments: [
      "token": tokenHex,
      "sandbox": Self.isSandbox,
    ])
  }

  private func deliverIncomingCall(_ record: CallRecord) {
    if channel != nil && isDartReady {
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
    if channel != nil && isDartReady {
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
      guard let self = self, self.isDartReady, let channel = self.channel else { return }
      channel.invokeMethod(method, arguments: arguments)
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
