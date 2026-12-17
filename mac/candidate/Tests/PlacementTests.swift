// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// AppKit screen coordinates: y grows upward, a window's origin is its bottom left corner.

import CoreGraphics
import Foundation

private let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)

private func caret(x: CGFloat, y: CGFloat, height: CGFloat = 20) -> CGRect {
    CGRect(x: x, y: y, width: 1, height: height)
}

private func place(_ caret: CGRect, size: CGSize = CGSize(width: 300, height: 100),
                   bounds: CGRect = screen, previous: CandidatePlacementSide = .unset,
                   scale: CGFloat = 1) -> CandidateWindowPlacement {
    calculateCandidateWindowPlacement(caretRect: caret, size: size, bounds: bounds,
                                      previousSide: previous, pixelScale: scale)
}

@MainActor
func registerPlacementTests() {
    typealias T = TestKit

    T.test("placement: below the caret with a 4 point gap, left edges aligned") {
        let p = place(caret(x: 120, y: 500))
        T.expect(p.side == .below)
        T.expectEqual(p.origin.x, 120)
        // The caret's lower edge is y = 500; the window's top is 4 below it: 500 - 4 - 100.
        T.expectEqual(p.origin.y, 396)
        T.expectEqual(p.origin.y + 100 + 4, 500)
    }

    T.test("placement: flips above when there is no room below") {
        let p = place(caret(x: 120, y: 50))     // only 46 points below
        T.expect(p.side == .above)
        T.expectEqual(p.origin.y, 50 + 20 + 4)  // caret top plus the gap
    }

    T.test("placement: stays inside the screen on every edge") {
        T.expectEqual(place(caret(x: 900, y: 500)).origin.x, 700)     // right edge: 1000 - 300
        T.expectEqual(place(caret(x: -50, y: 500)).origin.x, 0)       // left edge
        // Above the top edge: the caret is at the top of the screen and below does not fit either.
        let tiny = CGRect(x: 0, y: 0, width: 1000, height: 120)
        let top = place(caret(x: 10, y: 60), bounds: tiny)
        T.expect(top.origin.y >= 0 && top.origin.y + 100 <= 120)
        // A window larger than the screen is put at its left and bottom edge.
        let huge = place(caret(x: 400, y: 400), size: CGSize(width: 1200, height: 900))
        T.expectEqual(huge.origin.x, 0)
        T.expectEqual(huge.origin.y, 0)
    }

    T.test("placement: a negative size counts as zero") {
        let p = place(caret(x: 10, y: 300), size: CGSize(width: -5, height: -5))
        T.expectEqual(p.origin.x, 10)
        T.expectEqual(p.origin.y, 296)
    }

    T.test("placement: keeps the side it had while the window still fits there") {
        // Both sides fit at this caret; the side chosen before wins either way.
        let c = caret(x: 100, y: 400)
        T.expect(place(c, previous: .below).side == .below)
        T.expect(place(c, previous: .above).side == .above)
        T.expectEqual(place(c, previous: .above).origin.y, 424)
        // It moves when its side no longer fits and the other does.
        T.expect(place(caret(x: 100, y: 50), previous: .below).side == .above)
        T.expect(place(caret(x: 100, y: 740), previous: .above).side == .below)
    }

    T.test("placement: neither side fits: keep the side, else the one with more room") {
        let small = CGRect(x: 0, y: 0, width: 1000, height: 200)
        let size = CGSize(width: 300, height: 150)
        let c = caret(x: 100, y: 100)   // 96 points below it, 76 above
        let kept = place(c, size: size, bounds: small, previous: .above)
        T.expect(kept.side == .above)
        T.expectEqual(kept.origin.y, 50)      // clamped so that the window ends at the screen top
        let fresh = place(c, size: size, bounds: small, previous: .unset)
        T.expect(fresh.side == .below)
        T.expectEqual(fresh.origin.y, 0)      // clamped at the bottom
        // Neither fits and there is more room above (116 points) than below (56).
        let low = place(caret(x: 100, y: 60), size: size, bounds: small, previous: .unset)
        T.expect(low.side == .above)
        T.expectEqual(low.origin.y, 50)
    }

    T.test("placement: a caret that moves by one point near the boundary does not make the window jump") {
        // Below fits for caret.y >= 104 (window 100 + gap 4). Walk the caret across the edge
        // in both directions: the side changes once going down, and stays there coming back.
        var tracker = CandidatePlacementTracker()
        var sides: [CandidatePlacementSide] = []
        let walk = Array(stride(from: 110, through: 98, by: -1)) + Array(stride(from: 98, through: 112, by: 1))
        for y in walk {
            sides.append(tracker.place(caretRect: caret(x: 50, y: CGFloat(y)), size: CGSize(width: 300, height: 100),
                                       screens: [screen])!.side)
        }
        var changes = 0
        for pair in zip(sides, sides.dropFirst()) where pair.0 != pair.1 { changes += 1 }
        T.expectEqual(changes, 1)
        T.expect(sides.first == .below)
        T.expect(sides.last == .above)

        // Alternating between the two sides of the boundary does not flip-flop.
        tracker.reset()
        var alternating: [CandidatePlacementSide] = []
        for index in 0..<10 {
            let y: CGFloat = index % 2 == 0 ? 104 : 103
            alternating.append(tracker.place(caretRect: caret(x: 50, y: y), size: CGSize(width: 300, height: 100),
                                             screens: [screen])!.side)
        }
        T.expectEqual(alternating.filter { $0 == .below }.count, 1)   // only the very first one
    }

    T.test("placement: the window getting taller does not bring it back below") {
        var tracker = CandidatePlacementTracker()
        let c = caret(x: 100, y: 120)
        T.expect(tracker.place(caretRect: c, size: CGSize(width: 200, height: 60), screens: [screen])!.side == .below)
        // 150 points do not fit below this caret: above.
        T.expect(tracker.place(caretRect: c, size: CGSize(width: 200, height: 150), screens: [screen])!.side == .above)
        // Shorter again: it stays above.
        let back = tracker.place(caretRect: c, size: CGSize(width: 200, height: 60), screens: [screen])!
        T.expect(back.side == .above)
        T.expectEqual(back.origin.y, 144)
    }

    T.test("placement: the side survives hiding, and ends with reset or another screen") {
        let left = CGRect(x: -1000, y: 0, width: 1000, height: 800)
        var tracker = CandidatePlacementTracker()
        _ = tracker.place(caretRect: caret(x: 100, y: 50), size: CGSize(width: 300, height: 100), screens: [screen, left])
        T.expect(tracker.side == .above)
        // The same screen, caret now in the middle: the side is still above.
        T.expect(tracker.place(caretRect: caret(x: 100, y: 400), size: CGSize(width: 300, height: 100),
                               screens: [screen, left])!.side == .above)
        // The other screen: starts again, and prefers below.
        let moved = tracker.place(caretRect: caret(x: -500, y: 400), size: CGSize(width: 300, height: 100),
                                  screens: [screen, left])!
        T.expect(moved.side == .below)
        T.expect(tracker.screen == 1)
        tracker.reset()
        T.expect(tracker.side == .unset && tracker.screen == nil)
        T.expect(tracker.place(caretRect: caret(x: 0, y: 0), size: CGSize(width: 1, height: 1), screens: []) == nil)
    }

    T.test("placement: a screen to the left has negative coordinates") {
        let left = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let p = place(caret(x: -20, y: 900), size: CGSize(width: 400, height: 100), bounds: left)
        T.expect(p.side == .below)
        T.expectEqual(p.origin.x, -400)   // pushed back so that the window ends at x = 0
        T.expectEqual(p.origin.y, 796)
    }

    T.test("placement: results are snapped to device pixels") {
        let p = place(caret(x: 100.3, y: 500.3), scale: 2)
        T.expectEqual(p.origin.x, 100.5)
        T.expectEqual((p.origin.y * 2).rounded(), p.origin.y * 2)
        T.expectEqual(place(caret(x: 100.3, y: 500.3), scale: 1).origin.x, 100)
    }

    T.test("screens: a rectangle belongs to the screen it overlaps most") {
        let screens = [CGRect(x: 0, y: 0, width: 1000, height: 800), CGRect(x: 1000, y: 0, width: 1000, height: 800)]
        T.expectEqual(screenIndex(for: CGRect(x: 990, y: 100, width: 30, height: 10), in: screens), 1)
        T.expectEqual(screenIndex(for: CGRect(x: 980, y: 100, width: 30, height: 10), in: screens), 0)
        // A caret has no width: it counts as one point wide.
        T.expectEqual(screenIndex(for: CGRect(x: 1000, y: 100, width: 0, height: 20), in: screens), 1)
        T.expectEqual(screenIndex(for: CGRect(x: 999, y: 100, width: 0, height: 20), in: screens), 0)
        // Off every screen: the nearest.
        T.expectEqual(screenIndex(for: CGRect(x: 5000, y: 100, width: 1, height: 20), in: screens), 1)
        T.expectEqual(screenIndex(for: CGRect(x: -300, y: 100, width: 1, height: 20), in: screens), 0)
        T.expect(screenIndex(for: .zero, in: []) == nil)
    }

    T.test("caret: asks for earlier characters when the rectangle is zero") {
        var asked: [Int] = []
        let rect = resolveCaretRect(cursorIndex: 5) { index in
            asked.append(index)
            return index <= 3 ? CGRect(x: 200, y: 300, width: 9, height: 18) : .zero
        }
        T.expectEqual(asked, [5, 4, 3])
        // The caret is after character 3: the right edge of its rectangle, as a zero-width caret.
        T.expectEqual(rect, CGRect(x: 209, y: 300, width: 0, height: 18))

        // A usable rectangle at the cursor itself is used as it is.
        let direct = resolveCaretRect(cursorIndex: 2) { _ in CGRect(x: 10, y: 20, width: 0, height: 15) }
        T.expectEqual(direct, CGRect(x: 10, y: 20, width: 0, height: 15))
    }

    T.test("caret: gives up after a few characters and rejects garbage") {
        var asked = 0
        T.expect(resolveCaretRect(cursorIndex: 100, maximumLookBack: 3) { _ in asked += 1; return .zero } == nil)
        T.expectEqual(asked, 4)
        T.expect(resolveCaretRect(cursorIndex: 0) { _ in .zero } == nil)
        T.expect(resolveCaretRect(cursorIndex: 0) { _ in CGRect(x: CGFloat.nan, y: 0, width: 1, height: 1) } == nil)
        T.expect(resolveCaretRect(cursorIndex: 0) { _ in nil } == nil)
        // A rectangle at the origin with a size is real (a caret at the corner of the screen).
        T.expect(resolveCaretRect(cursorIndex: 0) { _ in CGRect(x: 0, y: 0, width: 0, height: 12) } != nil)
    }

    // A 1000 x 800 screen with a 62 point Dock at the bottom and a 24 point menu bar at the top.
    let visible = CGRect(x: 0, y: 62, width: 1000, height: 714)

    T.test("placement: the usable area keeps the window off the Dock (flips above)") {
        var tracker = CandidatePlacementTracker()
        let size = CGSize(width: 300, height: 100)
        // Caret at y 120: below it the window would span 16..116, partly under the Dock (y < 62).
        let c = caret(x: 100, y: 120)
        let whole = tracker.place(caretRect: c, size: size, screens: [screen])!
        T.expect(whole.side == .below)
        T.expectEqual(whole.origin.y, 16)
        tracker.reset()
        let usableBounds = tracker.place(caretRect: c, size: size, screens: [screen], usable: [visible])!
        T.expect(usableBounds.side == .above)
        T.expectEqual(usableBounds.origin.y, 144)
        T.expect(usableBounds.origin.y >= visible.minY)
    }

    T.test("placement: the usable area keeps the window below the menu bar") {
        var tracker = CandidatePlacementTracker()
        let size = CGSize(width: 300, height: 100)
        // Caret at the top: above it does not fit under the menu bar (776), below does.
        let c = caret(x: 100, y: 740)
        let p = tracker.place(caretRect: c, size: size, screens: [screen], usable: [visible])!
        T.expect(p.side == .below)
        T.expect(p.origin.y + size.height <= visible.maxY)
        // Neither side fits in a very low usable area: clamped inside it.
        tracker.reset()
        let low = CGRect(x: 0, y: 62, width: 1000, height: 90)
        let q = tracker.place(caretRect: caret(x: 0, y: 100), size: size, screens: [screen], usable: [low])!
        T.expectEqual(q.origin.y, 62)
    }

    T.test("placement: a caret over the Dock still picks its own screen") {
        let right = CGRect(x: 1000, y: 0, width: 1000, height: 800)
        let rightVisible = CGRect(x: 1000, y: 62, width: 1000, height: 714)
        var tracker = CandidatePlacementTracker()
        // The caret is at y 20, inside the right screen's frame but outside its visible frame.
        let p = tracker.place(caretRect: caret(x: 1200, y: 20), size: CGSize(width: 300, height: 100),
                              screens: [screen, right], usable: [visible, rightVisible])!
        T.expectEqual(tracker.screen, 1)
        T.expect(p.origin.x >= 1000 && p.origin.y >= 62)
        T.expect(p.side == .above)
    }

    T.test("placement: without a usable area, or with one of the wrong length, the frame is used") {
        var a = CandidatePlacementTracker(), b = CandidatePlacementTracker(), c = CandidatePlacementTracker()
        let size = CGSize(width: 300, height: 100), at = caret(x: 100, y: 120)
        let none = a.place(caretRect: at, size: size, screens: [screen])!
        let wrong = b.place(caretRect: at, size: size, screens: [screen], usable: [visible, visible])!
        let empty = c.place(caretRect: at, size: size, screens: [screen], usable: [])!
        T.expectEqual(none, wrong)
        T.expectEqual(none, empty)
    }

    T.test("screen width: the width of the screen the caret is on") {
        let narrow = CGRect(x: 0, y: 0, width: 800, height: 600)
        let wide = CGRect(x: 800, y: 0, width: 1920, height: 1080)
        T.expectEqual(layoutScreenWidth(caretRect: caret(x: 100, y: 100), screens: [narrow, wide], fallback: 1), 800)
        T.expectEqual(layoutScreenWidth(caretRect: caret(x: 900, y: 100), screens: [narrow, wide], fallback: 1), 1920)
        // Off every screen: the nearest one.
        T.expectEqual(layoutScreenWidth(caretRect: caret(x: 5000, y: 100), screens: [narrow, wide], fallback: 1), 1920)
        T.expectEqual(layoutScreenWidth(caretRect: caret(x: 100, y: 100), screens: [], fallback: 1234), 1234)
        T.expectEqual(layoutScreenWidth(caretRect: caret(x: 100, y: 100), screens: [.zero], fallback: 77), 77)
    }

    T.test("indicator: below the caret by default, above at the bottom edge") {
        let size = CGSize(width: 40, height: 30)
        let below = calculateIndicatorOrigin(caretRect: caret(x: 200, y: 500), size: size, screens: [screen],
                                             usable: [visible])!
        T.expectEqual(below.x, 200)
        T.expectEqual(below.y, 500 - 4 - 30)
        // Low caret: 90 - 4 - 30 = 56 would be under the Dock, so above the caret line.
        let above = calculateIndicatorOrigin(caretRect: caret(x: 200, y: 90), size: size, screens: [screen],
                                             usable: [visible])!
        T.expectEqual(above.y, 90 + 20 + 4)
    }

    T.test("indicator: clamped at the right edge, and on the screen of a pointer-fallback caret") {
        let size = CGSize(width: 40, height: 30)
        let edge = calculateIndicatorOrigin(caretRect: caret(x: 990, y: 500), size: size, screens: [screen])!
        T.expectEqual(edge.x, 960)
        // CaretFallback gives an empty rectangle at the pointer; here it is on a second screen.
        let second = CGRect(x: 1000, y: 0, width: 1000, height: 800)
        let pointer = CGRect(x: 1500, y: 400, width: 0, height: 0)
        let p = calculateIndicatorOrigin(caretRect: pointer, size: size, screens: [screen, second])!
        T.expectEqual(p.x, 1500)
        T.expectEqual(p.y, 400 - 4 - 30)
        T.expect(calculateIndicatorOrigin(caretRect: pointer, size: size, screens: []) == nil)
    }

    T.test("placement: the open expanded panel keeps its side, held on the screen") {
        // Above was chosen; now only below fits. The panel stays above, pushed down to the top edge.
        let kept = calculateCandidateWindowPlacement(caretRect: caret(x: 100, y: 700), size: CGSize(width: 300, height: 200),
                                                     bounds: screen, previousSide: .above, keepSide: true)
        T.expect(kept.side == .above)
        T.expectEqual(kept.origin.y, 600)
        let flipped = calculateCandidateWindowPlacement(caretRect: caret(x: 100, y: 700), size: CGSize(width: 300, height: 200),
                                                        bounds: screen, previousSide: .above)
        T.expect(flipped.side == .below)
        // Unset: chosen as usual.
        let fresh = calculateCandidateWindowPlacement(caretRect: caret(x: 100, y: 700), size: CGSize(width: 300, height: 200),
                                                      bounds: screen, previousSide: .unset, keepSide: true)
        T.expect(fresh.side == .below)
    }

    T.test("placement: the expanded panel takes the rows that fit by the caret, at least the minimum") {
        // A panel of 4 grid rows is 300 high, each row 50; the caret's lower edge at y = 254.
        func fit(_ y: CGFloat, side: CandidatePlacementSide = .unset, minRows: Int = 2) -> (Int, CandidatePlacementSide) {
            let r = fitExpandedPanel(caretRect: caret(x: 10, y: y), fullHeight: 300, rowPitch: 50, wanted: 4,
                                     minRows: minRows, bounds: screen, side: side)
            return (r.gridRows, r.side)
        }
        T.expect(fit(400) == (4, .below))
        T.expect(fit(254) == (3, .below))      // 254 - 4 - 250 = 0
        T.expect(fit(210) == (2, .below))      // 2 rows are 200 high: 210 - 4 - 200 = 6
        T.expect(fit(150) == (4, .above))      // below takes not even 2 rows; above all 4
        // Above, once chosen, stays even when below would fit more.
        T.expect(fit(400, side: .above) == (4, .above))
        T.expect(fit(500, side: .above) == (3, .above))   // 500 + 20 + 4 + 300 > 800: one row less
        T.expect(fit(700, side: .above) == (2, .above))   // not even the minimum fits: the minimum
        // Nowhere room for the minimum: the minimum, below.
        let small = CGRect(x: 0, y: 0, width: 1000, height: 200)
        let none = fitExpandedPanel(caretRect: caret(x: 10, y: 90), fullHeight: 300, rowPitch: 50, wanted: 4,
                                    minRows: 2, bounds: small, side: .unset)
        T.expect(none.gridRows == 2 && none.side == .below)
        // Fewer wanted than the minimum: the wanted rows.
        let one = fitExpandedPanel(caretRect: caret(x: 10, y: 90), fullHeight: 100, rowPitch: 50, wanted: 1,
                                   minRows: 2, bounds: small, side: .unset)
        T.expectEqual(one.gridRows, 1)
    }

    T.test("placement: the tracker fits the panel's rows and remembers the side; the usable width") {
        var tracker = CandidatePlacementTracker()
        T.expectEqual(tracker.fitExpandedRows(caretRect: caret(x: 10, y: 150), fullHeight: 300, rowPitch: 50,
                                              wanted: 4, screens: [screen]), 4)
        T.expect(tracker.side == .above)
        T.expect(tracker.fitExpandedRows(caretRect: caret(x: 10, y: 150), fullHeight: 300, rowPitch: 50,
                                         wanted: 4, screens: []) == nil)
        let menuBar = CGRect(x: 0, y: 0, width: 900, height: 770)
        T.expectEqual(layoutScreenWidth(caretRect: caret(x: 10, y: 150), screens: [screen], usable: [menuBar],
                                        fallback: 1), 900)
        T.expectEqual(layoutScreenWidth(caretRect: caret(x: 10, y: 150), screens: [screen], fallback: 1), 1000)
        // A usable list that does not match the screens is not used.
        T.expectEqual(layoutScreenWidth(caretRect: caret(x: 10, y: 150), screens: [screen], usable: [],
                                        fallback: 1), 1000)
    }
}
