//
//  DarwinNotificationCenter.swift
//  Broadcast Extension
//
//  Created by Alex-Dan Bumbu on 23/03/2021.
//  Copyright © 2021 8x8, Inc. All rights reserved.
//

import Foundation

enum DarwinNotification: String {
    case broadcastStarted = "iOS_BroadcastStarted"
    case broadcastStopped = "iOS_BroadcastStopped"
    case broadcastRequestStop = "iOS_BroadcastRequestStop"
}

final class DarwinNotificationCenter {

    static let shared = DarwinNotificationCenter()

    private let notificationCenter: CFNotificationCenter
    private let lock = NSLock()
    private var observers: [DarwinNotification: () -> Void] = [:]

    private init() {
        notificationCenter = CFNotificationCenterGetDarwinNotifyCenter()
    }

    func postNotification(_ name: DarwinNotification) {
        CFNotificationCenterPostNotification(
            notificationCenter,
            CFNotificationName(rawValue: name.rawValue as CFString),
            nil,
            nil,
            true
        )
    }

    func addObserver(for name: DarwinNotification, handler: @escaping () -> Void) {
        lock.lock()
        let alreadyRegistered = observers[name] != nil
        observers[name] = handler
        lock.unlock()

        guard !alreadyRegistered else { return }

        let observerPtr = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(
            notificationCenter,
            observerPtr,
            DarwinNotificationCenter.notificationCallback,
            name.rawValue as CFString,
            nil,
            .deliverImmediately
        )
    }

    func removeObserver(for name: DarwinNotification) {
        lock.lock()
        let existed = observers.removeValue(forKey: name) != nil
        lock.unlock()

        guard existed else { return }

        let observerPtr = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterRemoveObserver(
            notificationCenter,
            observerPtr,
            CFNotificationName(rawValue: name.rawValue as CFString),
            nil
        )
    }

    private func handleNotification(named rawName: String) {
        guard let name = DarwinNotification(rawValue: rawName) else { return }
        lock.lock()
        let handler = observers[name]
        lock.unlock()
        handler?()
    }

    private static let notificationCallback: CFNotificationCallback = { _, observer, cfName, _, _ in
        guard let observer = observer, let cfName = cfName else { return }
        let center = Unmanaged<DarwinNotificationCenter>.fromOpaque(observer).takeUnretainedValue()
        center.handleNotification(named: cfName.rawValue as String)
    }
}
