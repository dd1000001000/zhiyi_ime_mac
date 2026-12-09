// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Whether the user asked the system for less transparency (System Settings > Accessibility >
// Display > Reduce transparency), as the window's glassy look needs it: it falls back to the opaque
// look at once when the switch is turned while the window is open, and back again when it is turned
// off. The system's answer and its notification are handed in (the App layer gives NSWorkspace's),
// so that the tests drive them by hand.

import Combine
import Foundation

@MainActor
final class ReduceTransparency: ObservableObject {
    @Published private(set) var isReduced: Bool
    private let read: @MainActor () -> Bool
    private var following: AnyCancellable?

    /// `read` is the system's current answer; `name` posted on `center` says it may have changed
    /// (NSWorkspace posts one notification for all display options: it is read again each time).
    init(read: @escaping @MainActor () -> Bool, center: NotificationCenter, name: Notification.Name) {
        self.read = read
        isReduced = read()
        following = center.publisher(for: name).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    /// Reads the system's answer again.
    func refresh() {
        let now = read()
        if now != isReduced { isReduced = now }
    }
}
