// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the panels do with a caret rectangle the application did not give (nil, zero or not
// finite): they go by the pointer, which is the nearest thing to where the user is looking. A zero
// rectangle would put the candidate window at the bottom-left corner of the primary screen.

import AppKit
import Foundation

enum CaretFallback {
    /// A rectangle an application can really have given: finite and not the all-zero one.
    static func isUsable(_ rect: CGRect) -> Bool {
        let values = [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height]
        guard values.allSatisfy({ $0.isFinite }) else { return false }
        return !(rect.origin == .zero && rect.size == .zero)
    }

    /// `rect` when usable, else an empty rectangle at `mouse` (screen coordinates, y up).
    static func resolved(_ rect: CGRect, mouse: CGPoint) -> CGRect {
        isUsable(rect) ? rect : CGRect(x: mouse.x, y: mouse.y, width: 0, height: 0)
    }

    /// `resolved` with the pointer where it is now.
    @MainActor
    static func resolved(_ rect: CGRect) -> CGRect {
        resolved(rect, mouse: NSEvent.mouseLocation)
    }
}
