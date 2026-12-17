// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Scroll wheel and trackpad paging for the candidate window: turns the stream of scroll deltas
// into "previous page" / "next page" steps. The Windows window has no wheel handling; this is a
// macOS addition, kept pure so that it can be tested without events.
//
// Sign convention: `deltaY` is NSEvent.scrollingDeltaY, which already has the user's "natural
// scrolling" setting folded in. A negative value is content moving up (scrolling down), which
// asks for the next page; a positive one asks for the previous page.

import CoreGraphics
import Foundation

struct PageScrollAccumulator {
    /// The distance of a trackpad (or any precise device) that makes one page step, in points.
    static let preciseStep: CGFloat = 20

    private var remainder: CGFloat = 0

    /// Forgets a gesture in progress: call when a new gesture begins or the pointer leaves.
    mutating func reset() {
        remainder = 0
    }

    /// The direction a page direction asks for, from the sign of a scroll delta; nil for zero or a
    /// value that is not a number.
    static func direction(forDeltaY deltaY: CGFloat) -> CandidatePageDirection? {
        if deltaY < 0 { return .next }
        if deltaY > 0 { return .previous }
        return nil
    }

    /// Adds one scroll event. Returns the page step it completes, if any.
    ///
    /// * A classic wheel (`precise` false) steps once per event: a notch is one step, however many
    ///   lines the system's wheel acceleration puts into it.
    /// * A precise device accumulates `preciseStep` points per step; a reversal of direction drops
    ///   what was gathered the other way.
    /// * Momentum events (the glide after the fingers left the trackpad) are ignored, so one
    ///   flick does not run through many pages.
    mutating func add(deltaY: CGFloat, precise: Bool, momentum: Bool) -> CandidatePageDirection? {
        if momentum { return nil }
        guard deltaY.isFinite, let direction = Self.direction(forDeltaY: deltaY) else { return nil }
        if !precise {
            remainder = 0
            return direction
        }
        if remainder != 0 && (remainder < 0) != (deltaY < 0) { remainder = 0 }
        remainder += deltaY
        if abs(remainder) >= Self.preciseStep {
            // One step per crossing; the excess carries over to the next step.
            remainder -= remainder < 0 ? -Self.preciseStep : Self.preciseStep
            return direction
        }
        return nil
    }
}

extension ExpandedPanelAction {
    /// Issue #69: over the open expanded panel the wheel steps the highlight one candidate a step:
    /// down to the next (along the row, then the next row's start), up back.
    static func step(_ direction: CandidatePageDirection) -> ExpandedPanelAction {
        direction == .next ? .stepNext : .stepPrevious
    }
}

extension CandidateWindowLayout {
    /// Whether the window can go a page in `direction`: the same conditions as a click on the
    /// matching button (`clickAction`).
    func canPage(_ direction: CandidatePageDirection) -> Bool {
        if rows.isEmpty { return false }
        switch direction {
        case .previous: return pageCurrent > 1
        case .next: return pageCurrent < pageTotal
        }
    }
}
