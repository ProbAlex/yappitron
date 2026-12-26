//
//  SampleHandler.swift
//  Broadcast Extension
//
//  Created by Alex-Dan Bumbu on 04.06.2021.
//

import ReplayKit
import OSLog

let broadcastLogger = OSLog(subsystem: "tech.leafyserver.yappitron", category: "Broadcast")
private enum Constants {
    static let appGroupIdentifier = "group.tech.leafyserver.yappitron"
    static let screenSharingStoppedCode = 10001
}

class SampleHandler: RPBroadcastSampleHandler {

    private var clientConnection: SocketConnection?
    private var uploader: SampleUploader?
    private var connectTimer: DispatchSourceTimer?

    private var frameCount: Int = 0

    var socketFilePath: String {
        let sharedContainer = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: Constants.appGroupIdentifier
        )
        return sharedContainer?.appendingPathComponent("rtc_SSFD").path ?? ""
    }

    override init() {
        super.init()
        if let connection = SocketConnection(filePath: socketFilePath) {
            clientConnection = connection
            setupConnection()

            uploader = SampleUploader(connection: connection)
        }
        os_log(.debug, log: broadcastLogger, "%{public}s", socketFilePath)
    }

    deinit {
        DarwinNotificationCenter.shared.removeObserver(for: .broadcastRequestStop)
        connectTimer?.cancel()
        connectTimer = nil
    }

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        frameCount = 0

        DarwinNotificationCenter.shared.addObserver(for: .broadcastRequestStop) { [weak self] in
            os_log(.debug, log: broadcastLogger, "received broadcastRequestStop from host app")
            self?.stopBroadcastFromHostApp()
        }

        DarwinNotificationCenter.shared.postNotification(.broadcastStarted)
        openConnection()
    }

    override func broadcastPaused() {
        // User has requested to pause the broadcast. Samples will stop being delivered.
    }

    override func broadcastResumed() {
        // User has requested to resume the broadcast. Samples delivery will resume.
    }

    override func broadcastFinished() {
        DarwinNotificationCenter.shared.removeObserver(for: .broadcastRequestStop)
        connectTimer?.cancel()
        connectTimer = nil
        DarwinNotificationCenter.shared.postNotification(.broadcastStopped)
        clientConnection?.close()
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        switch sampleBufferType {
        case RPSampleBufferType.video:
            uploader?.send(sample: sampleBuffer)
        default:
            break
        }
    }
}

private extension SampleHandler {

    func setupConnection() {
        clientConnection?.didClose = { [weak self] error in
            os_log(.debug, log: broadcastLogger, "client connection did close %{public}s", String(describing: error))
            DarwinNotificationCenter.shared.removeObserver(for: .broadcastRequestStop)

            if let error = error {
                self?.finishBroadcastWithError(error)
            } else {
                let customError = NSError(
                    domain: RPRecordingErrorDomain,
                    code: Constants.screenSharingStoppedCode,
                    userInfo: [NSLocalizedDescriptionKey: "Screen sharing stopped"]
                )
                self?.finishBroadcastWithError(customError)
            }
        }
    }

    func stopBroadcastFromHostApp() {
        DarwinNotificationCenter.shared.removeObserver(for: .broadcastRequestStop)
        connectTimer?.cancel()
        connectTimer = nil
        clientConnection?.close()

        let stopError = NSError(
            domain: RPRecordingErrorDomain,
            code: Constants.screenSharingStoppedCode,
            userInfo: [NSLocalizedDescriptionKey: "Screen sharing stopped"]
        )
        finishBroadcastWithError(stopError)
    }

    func openConnection() {
        let queue = DispatchQueue(label: "tech.leafyserver.yappitron.broadcast.connectTimer")
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(100), leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in
            guard self?.clientConnection?.open() == true else {
                return
            }

            timer.cancel()
            self?.connectTimer = nil
        }

        connectTimer = timer
        timer.resume()
    }
}
