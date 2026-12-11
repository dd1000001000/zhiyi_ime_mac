// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The system's light or dark appearance, for the "follow the system" theme: what it is now, and the
// change of it. An input method has no window of its own in front, so the application's effective
// appearance is read (it is the system's), never that of a window this process gave one.

import AppKit
import Foundation

@MainActor
final class AppearanceObserver {
    private var observation: NSKeyValueObservation?

    static func systemIsDark(of application: NSApplication = .shared) -> Bool {
        application.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    /// `handler` is called, on the main thread, after the application's effective appearance
    /// changed.
    init(application: NSApplication = .shared, handler: @escaping @MainActor () -> Void) {
        observation = application.observe(\.effectiveAppearance) { _, _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { handler() }
            } else {
                DispatchQueue.main.async { handler() }
            }
        }
    }

    func stop() {
        observation?.invalidate()
        observation = nil
    }
}
