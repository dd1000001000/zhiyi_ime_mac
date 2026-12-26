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

    /// Issue #63: whether moving the caret works in an application (by bundle identifier), as the
    /// adapter found it out (InputAdapter, "Auto pair"); missing: not tried yet. Kept for the
    /// process: every input box of an application is the same code.
    var caretMoves: [String: Bool] = [:]

    /// Applications (by bundle identifier) that put a text of 改错 in at the caret instead of at the
    /// place it was for: not tried again there.
    var ignoresRanges: Set<String> = []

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
