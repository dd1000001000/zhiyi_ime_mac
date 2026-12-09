// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Which adapter owns the candidate window and the engine focus right now. Several controllers
// can exist (one per application using the input method) and the system does not keep the order
// of their activation and deactivation: the adapter that handles a key claims the registry
// first, and the adapter it replaces yields (hides the window, ends its composition).

import Foundation

@MainActor
final class ActiveAdapterRegistry {
    private(set) weak var active: InputAdapter?

    /// The "Zhiyi failed to start" message was shown already (once per process, whichever
    /// adapter met the failure first).
    var startFailureReported = false

    init() {}

    /// Makes `adapter` the active one; the previous active adapter, if another, gets
    /// `yieldFocus()`.
    func claim(_ adapter: InputAdapter) {
        let previous = active
        active = adapter
        if let previous, previous !== adapter { previous.yieldFocus() }
    }

    /// `adapter` is no longer the active one (when it was).
    func release(_ adapter: InputAdapter) {
        if active === adapter { active = nil }
    }
}
