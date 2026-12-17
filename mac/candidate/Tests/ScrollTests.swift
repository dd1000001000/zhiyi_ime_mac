// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

import CoreGraphics
import Foundation

@MainActor
func registerScrollTests() {
    typealias T = TestKit

    T.test("scroll: a classic wheel notch is one step, down is the next page") {
        var acc = PageScrollAccumulator()
        T.expect(acc.add(deltaY: -1, precise: false, momentum: false) == .next)
        T.expect(acc.add(deltaY: 1, precise: false, momentum: false) == .previous)
        // Accelerated wheels deliver several lines per event: still one step.
        T.expect(acc.add(deltaY: -7, precise: false, momentum: false) == .next)
        T.expect(acc.add(deltaY: 0, precise: false, momentum: false) == nil)
        T.expect(acc.add(deltaY: .nan, precise: false, momentum: false) == nil)
    }

    T.test("scroll: a trackpad gathers about 20 points per step") {
        var acc = PageScrollAccumulator()
        var steps: [CandidatePageDirection] = []
        for _ in 0..<5 {
            if let step = acc.add(deltaY: -6, precise: true, momentum: false) { steps.append(step) }
        }
        // 30 points gathered: one step at the 4th event (24), 6 left over.
        T.expectEqual(steps, [.next])
        T.expect(acc.add(deltaY: -14, precise: true, momentum: false) == .next)
        T.expect(acc.add(deltaY: -1, precise: true, momentum: false) == nil)
    }

    T.test("scroll: one long swipe gives one step per 20 points") {
        var acc = PageScrollAccumulator()
        var steps = 0
        for _ in 0..<10 where acc.add(deltaY: 8, precise: true, momentum: false) == .previous { steps += 1 }
        T.expectEqual(steps, 4)  // 80 points
    }

    T.test("scroll: momentum is ignored") {
        var acc = PageScrollAccumulator()
        T.expect(acc.add(deltaY: -100, precise: true, momentum: true) == nil)
        T.expect(acc.add(deltaY: -1, precise: false, momentum: true) == nil)
        // It did not gather anything either.
        T.expect(acc.add(deltaY: -10, precise: true, momentum: false) == nil)
    }

    T.test("scroll: a reversal and reset() drop what was gathered") {
        var acc = PageScrollAccumulator()
        T.expect(acc.add(deltaY: -15, precise: true, momentum: false) == nil)
        T.expect(acc.add(deltaY: 15, precise: true, momentum: false) == nil)  // not 0, not a step
        T.expect(acc.add(deltaY: 10, precise: true, momentum: false) == .previous)
        acc.reset()
        T.expect(acc.add(deltaY: -15, precise: true, momentum: false) == nil)
        acc.reset()
        T.expect(acc.add(deltaY: -15, precise: true, momentum: false) == nil)
        // A classic wheel step also clears the remainder.
        _ = acc.add(deltaY: -15, precise: true, momentum: false)
        _ = acc.add(deltaY: -1, precise: false, momentum: false)
        T.expect(acc.add(deltaY: -15, precise: true, momentum: false) == nil)
    }

    T.test("scroll: direction from the sign of the delta") {
        T.expect(PageScrollAccumulator.direction(forDeltaY: -0.1) == .next)
        T.expect(PageScrollAccumulator.direction(forDeltaY: 0.1) == .previous)
        T.expect(PageScrollAccumulator.direction(forDeltaY: 0) == nil)
    }

    T.test("scroll: the window pages only where a click on the button would") {
        func layout(current: Int, total: Int, rows: Int) -> CandidateWindowLayout {
            var l = CandidateWindowLayout()
            l.pageCurrent = current
            l.pageTotal = total
            l.rows = (0..<rows).map {
                CandidateRow(index: $0, label: "", text: "", comment: "", labelRect: .zero, textRect: .zero,
                             commentRect: .zero, highlightRect: .zero, recommended: false, markRect: .zero,
                             gloss: "", glossRect: .zero)
            }
            return l
        }
        let middle = layout(current: 2, total: 3, rows: 5)
        T.expect(middle.canPage(.previous) && middle.canPage(.next))
        let first = layout(current: 1, total: 3, rows: 5)
        T.expect(!first.canPage(.previous) && first.canPage(.next))
        let last = layout(current: 3, total: 3, rows: 5)
        T.expect(last.canPage(.previous) && !last.canPage(.next))
        let single = layout(current: 1, total: 1, rows: 5)
        T.expect(!single.canPage(.previous) && !single.canPage(.next))
        let empty = layout(current: 2, total: 3, rows: 0)
        T.expect(!empty.canPage(.previous) && !empty.canPage(.next))
    }

    T.test("scroll: with the expanded panel open a step is one candidate, down the next one") {
        T.expectEqual(ExpandedPanelAction.step(.next), .stepNext)
        T.expectEqual(ExpandedPanelAction.step(.previous), .stepPrevious)
        var acc = PageScrollAccumulator()
        T.expectEqual(acc.add(deltaY: -1, precise: false, momentum: false).map(ExpandedPanelAction.step), .stepNext)
    }
}
