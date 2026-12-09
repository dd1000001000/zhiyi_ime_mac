// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The display options that take the glass away ("Reduce transparency", "Increase contrast"), read
// from NSWorkspace, and the notification that says one of them changed. The center and the reader
// are parameters so that a test can post its own.

import AppKit
import Foundation

@MainActor
final class DisplayOptionsObserver {
    private let center: NotificationCenter
    private var token: NSObjectProtocol?

    nonisolated static let notification = NSWorkspace.accessibilityDisplayOptionsDidChangeNotification

    /// What the system says now.
    static func current() -> DisplayOptions {
        let workspace = NSWorkspace.shared
        return DisplayOptions(reduceTransparency: workspace.accessibilityDisplayShouldReduceTransparency,
                              increaseContrast: workspace.accessibilityDisplayShouldIncreaseContrast)
    }

    /// `handler` is called, on the main thread, with the options after every change of the system's
    /// display options (it may be called for a change of another option: it gets the same options
    /// again then). The notification of NSWorkspace comes on the workspace's own center.
    init(center: NotificationCenter = NSWorkspace.shared.notificationCenter,
         read: @escaping @MainActor () -> DisplayOptions = { DisplayOptionsObserver.current() },
         handler: @escaping @MainActor (DisplayOptions) -> Void) {
        self.center = center
        token = center.addObserver(forName: Self.notification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { handler(read()) }
        }
    }

    func stop() {
        if let token { center.removeObserver(token) }
        token = nil
    }
}
