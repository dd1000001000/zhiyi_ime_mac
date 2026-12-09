// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// NSWorkspace's notifications that say the user went elsewhere, as `SystemChange` values: another
// application in front, one hidden or ended, another Space, the displays asleep, another login
// session. They need no permission (no accessibility, no input monitoring). The center is a
// parameter so that a test can post its own.

import AppKit
import Foundation

@MainActor
final class SystemEventObserver {
    private let center: NotificationCenter
    private var tokens: [NSObjectProtocol] = []

    nonisolated static let names: [Notification.Name] = [
        NSWorkspace.didActivateApplicationNotification,
        NSWorkspace.didHideApplicationNotification,
        NSWorkspace.didTerminateApplicationNotification,
        NSWorkspace.activeSpaceDidChangeNotification,
        NSWorkspace.screensDidSleepNotification,
        NSWorkspace.sessionDidResignActiveNotification,
    ]

    init(center: NotificationCenter, handler: @escaping @MainActor (SystemChange) -> Void) {
        self.center = center
        for name in Self.names {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { note in
                let application = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard let change = Self.change(for: note.name,
                                               bundleIdentifier: application?.bundleIdentifier) else { return }
                MainActor.assumeIsolated { handler(change) }
            })
        }
    }

    func stop() {
        for token in tokens { center.removeObserver(token) }
        tokens.removeAll()
    }

    nonisolated static func change(for name: Notification.Name, bundleIdentifier: String?) -> SystemChange? {
        switch name {
        case NSWorkspace.didActivateApplicationNotification:
            return .applicationActivated(bundleIdentifier: bundleIdentifier)
        case NSWorkspace.didHideApplicationNotification, NSWorkspace.didTerminateApplicationNotification:
            return .applicationGone(bundleIdentifier: bundleIdentifier)
        case NSWorkspace.activeSpaceDidChangeNotification:
            return .spaceChanged
        case NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification:
            return .screenAway
        default:
            return nil
        }
    }
}
