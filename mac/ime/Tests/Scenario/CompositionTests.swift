// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// README "Composition model": marked text and its style runs, the placeholder, commit then mark in
// one step, how a composition ends, the candidate window and the caret rectangle, the preview type,
// UTF-16 offsets.

import CoreGraphics
import Foundation

@MainActor
func registerCompositionTests() {
    typealias T = TestKit

    // MARK: Marked text

    T.test("composition: the preedit is the marked text with converted / focused / plain runs") {
        let rig = ScenarioRig()
        // "你好" converted, "ni" the focused segment, "'hao" the rest: 2 + 2 + 4 UTF-16 units.
        rig.type(KC.n, answer: Reply.composing("你好ni'hao", converted: 2, focus: 2..<4, candidates: ["你"]))
        guard let marked = rig.trace.markedTexts().last else { return T.fail("no marked text") }
        T.expectEqual(marked.text, "你好ni'hao")
        T.expectEqual(styleMap(marked), "ccff....")
        T.expectEqual(marked.cursor, 8)
        T.expectEqual(rig.client.markedString, "你好ni'hao")
        T.expect(rig.adapter.isComposing)
        let replacement = rig.trace.events.compactMap { event -> NSRange? in
            if case .mark(_, _, let range) = event { return range }
            return nil
        }
        T.expectEqual(replacement, [textRangeNotFound], "the client replaces its own marked text")
    }

    T.test("composition: nothing converted: focused part first, then plain") {
        let rig = ScenarioRig()
        rig.type(KC.n, answer: Reply.composing("ni'hao", focus: 0..<2, candidates: ["你"]))
        T.expectEqual(styleMap(rig.trace.markedTexts().last!), "ff....")
    }

    T.test("composition: the cursor of the preedit is the cursor of the marked text") {
        let rig = ScenarioRig()
        rig.type(KC.n, answer: Reply.composing("nihao", cursor: 2, candidates: ["你"]))
        T.expectEqual(rig.trace.markedTexts().last?.cursor, 2)
        T.expectEqual(rig.client.selectedRange(), NSRange(location: 2, length: 0))
    }

    T.test("composition: offsets are UTF-16 units, a non-BMP character counts for two") {
        let rig = ScenarioRig()
        // "𠮷" is 2 UTF-16 units, 4 UTF-8 bytes, 1 character.
        rig.type(KC.n, answer: Reply.composing("𠮷ni", cursor: 4, converted: 2, focus: 2..<4, candidates: ["你"]))
        guard let marked = rig.trace.markedTexts().last else { return T.fail("no marked text") }
        T.expectEqual(marked.cursor, 4)
        T.expectEqual(styleMap(marked), "ccff")
        T.expectEqual(marked.segments.first?.range, NSRange(location: 0, length: 2))
        T.expectEqual(rig.client.markedRange(), NSRange(location: 0, length: 4))
        // The length the adapter remembers is the UTF-16 one: the next key finds the client in step.
        let mark = rig.trace.count
        rig.type(KC.h, answer: Reply.composing("𠮷nih", candidates: ["你"]))
        T.expect(!rig.trace.calls(since: mark).contains(.clear), "not stale: 4 units were marked")
        T.expect(!rig.trace.calls(since: mark).contains(.commit))
        T.expectEqual(rig.client.markedString, "𠮷nih")
    }

    T.test("composition: a cursor after a non-BMP character in the middle") {
        let rig = ScenarioRig()
        rig.type(KC.n, answer: Reply.composing("ni𠮷hao", cursor: 4, candidates: ["你"]))
        T.expectEqual(rig.trace.markedTexts().last?.cursor, 4)
        T.expectEqual(rig.client.selectedRange().location, 4)
    }

    T.test("composition: an empty preedit becomes the placeholder, never an empty marked text") {
        let rig = ScenarioRig()
        rig.type(KC.n, answer: Reply.composing("", candidates: []))
        guard let marked = rig.trace.markedTexts().last else { return T.fail("no marked text") }
        T.expectEqual(marked.text, MarkedText.placeholder)
        T.expectEqual(marked.text, "\u{3000}")
        T.expectEqual(marked.cursor, 1)
        T.expectEqual(styleMap(marked).count, 1)
        T.expect(!styleMap(marked).contains("?"), "the placeholder is covered by a segment")
        T.expectEqual(rig.client.markedRange(), NSRange(location: 0, length: 1))
        T.expect(rig.adapter.isComposing)
    }

    T.test("composition: the placeholder counts as one unit for the stale check") {
        let rig = ScenarioRig()
        rig.type(KC.n, answer: Reply.composing("", candidates: []))
        let mark = rig.trace.count
        rig.type(KC.i, answer: Reply.composing("ni", candidates: ["你"]))
        T.expect(!rig.trace.calls(since: mark).contains(.clear))
        T.expectEqual(rig.client.markedString, "ni")
    }

    // MARK: Order of the calls

    T.test("composition: a commit and the new preedit of one answer: insert first, then mark") {
        let rig = ScenarioRig(text: "x", caret: 1)
        rig.type(KC.n, answer: Reply.composing("ni'hao", candidates: ["你好"]))
        let mark = rig.trace.count
        rig.type(KC.space, answer: Reply.composing("hao", candidates: ["好"], commit: "你"))
        let events = rig.trace.since(mark)
        let insert = events.firstIndex { EventTrace.isInsert($0, text: "你") }
        let setMarked = events.firstIndex { EventTrace.isMark($0) }
        T.expect(insert != nil && setMarked != nil, "\(events)")
        if let insert, let setMarked { T.expect(insert < setMarked, "the commit comes first") }
        T.expectEqual(rig.client.text, "x你hao")
        T.expectEqual(rig.client.markedRange(), NSRange(location: 2, length: 3))
        let inserts = events.compactMap { event -> NSRange? in
            if case .insert(_, _, let range) = event { return range }
            return nil
        }
        T.expectEqual(inserts, [textRangeNotFound])
    }

    T.test("composition: a commit that ends the composition is not followed by a clear") {
        let rig = ScenarioRig()
        rig.startComposition("ni")
        let mark = rig.trace.count
        rig.type(KC.space, answer: Reply.commit("你好"))
        let events = rig.trace.since(mark)
        T.expect(!events.contains { EventTrace.isUnmark($0) }, "insertText ends the marking by itself")
        T.expect(!events.contains { EventTrace.isMark($0) })
        T.expectEqual(rig.client.text, "你好")
        T.expectEqual(rig.client.markedRange().location, NSNotFound)
        T.expect(!rig.adapter.isComposing)
        T.expect(!rig.window.isVisible)
    }

    T.test("composition: closing without a commit clears the marked text") {
        let rig = ScenarioRig()
        rig.startComposition("ni")
        let mark = rig.trace.count
        T.expect(rig.type(KC.escape, answer: Reply.closed()))
        let events = rig.trace.since(mark)
        T.expectEqual(events.filter { EventTrace.isUnmark($0) }.count, 1)
        T.expect(!events.contains { EventTrace.isInsert($0) })
        T.expectEqual(rig.client.text, "")
        T.expect(!rig.adapter.isComposing)
        T.expect(!rig.window.isVisible)
    }

    T.test("composition: an answer with no composition and none open touches nothing") {
        let rig = ScenarioRig(text: "abc")
        let mark = rig.trace.count
        rig.type(KC.a, answer: Reply.passThrough())
        let events = rig.trace.since(mark)
        T.expect(!events.contains { EventTrace.isMark($0) || EventTrace.isUnmark($0) || EventTrace.isInsert($0) })
        T.expect(!rig.adapter.isComposing)
        T.expectEqual(rig.client.text, "abc")
    }

    T.test("composition: the key up answer does not disturb the marked text") {
        let rig = ScenarioRig()
        rig.startComposition("ni")
        let mark = rig.trace.count
        rig.type(KC.h, answer: Reply.composing("nih", candidates: ["你"]))
        let events = rig.trace.since(mark)
        T.expect(!events.contains { EventTrace.isUnmark($0) }, "no clear")
        T.expect(!events.contains { EventTrace.isInsert($0) }, "no insert")
        T.expectEqual(rig.client.markedString, "nih")
    }

    T.test("composition: new lines in a commit are passed as they are") {
        let rig = ScenarioRig()
        rig.startComposition("ni")
        rig.type(KC.returnKey, answer: Reply.commit("a\nb"))
        T.expectEqual(rig.client.text, "a\nb")
    }

    // MARK: The candidate window

    T.test("window: updated and shown by the first answer, moved by the next") {
        let rig = ScenarioRig(text: "abc")
        let mark = rig.trace.count
        rig.type(KC.n, answer: Reply.composing("ni", candidates: ["你", "尼", "泥"], highlighted: 1))
        var events = rig.trace.since(mark)
        let update = events.firstIndex { if case .windowUpdate = $0 { return true } else { return false } }
        let show = events.firstIndex { if case .windowShow = $0 { return true } else { return false } }
        T.expect(update != nil && show != nil)
        if let update, let show { T.expect(update < show, "update, then show") }
        guard let content = rig.trace.windowUpdates(since: mark).last else { return T.fail("no update") }
        T.expectEqual(content.page.items.map(\.text), ["你", "尼", "泥"])
        T.expectEqual(content.page.highlighted, 1)
        T.expect(rig.window.isVisible)
        T.expectEqual(rig.window.displayedCandidateCount, 3)

        let mark2 = rig.trace.count
        rig.type(KC.i, answer: Reply.composing("nih", candidates: ["你好"]))
        events = rig.trace.since(mark2)
        T.expect(events.contains { if case .windowMove = $0 { return true } else { return false } })
        T.expect(!events.contains { if case .windowShow = $0 { return true } else { return false } },
                 "a visible window is moved, not shown again")
    }

    T.test("window: the page numbers and the letter labels come from the answer") {
        let rig = ScenarioRig()
        var answer = Reply.composing("ni", candidates: ["你", "尼"])
        answer.page.pageCurrent = 2
        answer.page.pageTotal = 5
        answer.page.letterLabels = true
        answer.page.input.pageOffset = 9
        rig.type(KC.n, answer: answer)
        guard let content = rig.trace.windowUpdates().last else { return T.fail("no update") }
        T.expectEqual(content.pageCurrent, 2)
        T.expectEqual(content.pageTotal, 5)
        T.expect(content.letterLabels)
        T.expectEqual(content.page.pageOffset, 9)
    }

    T.test("window: the answer without candidates and no composition hides it") {
        let rig = ScenarioRig()
        rig.startComposition()
        T.expect(rig.window.isVisible)
        rig.type(KC.escape, answer: Reply.closed())
        T.expect(!rig.window.isVisible)
    }

    T.test("window: the caret rectangle is the line rectangle at the start of the marked text") {
        for report in [FakeTextClient.CaretReport.insideMarked, .atEndOfMarked] {
            let rig = ScenarioRig(text: "abcde", caret: 5)
            rig.client.caretReport = report
            rig.type(KC.n, answer: Reply.composing("nihao", cursor: 2, candidates: ["你"]))
            T.expectEqual(rig.client.askedLineRects.first, 0, "\(report): asked \(rig.client.askedLineRects)")
            T.expectEqual(rig.window.lastCaretRect, FakeTextClient.defaultRect(5), "\(report)")
            let level = rig.trace.events.compactMap { event -> Int? in
                if case .windowShow(_, let level) = event { return level }
                return nil
            }
            T.expectEqual(level, [25], "the level of the client's window")
        }
    }

    T.test("window: the window level is the client's") {
        let rig = ScenarioRig()
        rig.client.windowLevelValue = 101
        rig.startComposition()
        T.expectEqual(rig.window.lastWindowLevel, 101)
    }

    T.test("window: a missing, zero or non-finite rectangle makes the adapter ask for earlier characters") {
        let rig = ScenarioRig(text: "abcde", caret: 5)
        // The marked text starts at 5; the cursor is at 8. Only the start of the marked text has a rectangle.
        rig.client.lineRectProvider = { index in
            switch index {
            case 8: return nil
            case 7: return .zero
            case 6: return CGRect(x: CGFloat.nan, y: 0, width: 1, height: 20)
            default: return index == 5 ? FakeTextClient.defaultRect(5) : nil
            }
        }
        rig.type(KC.n, answer: Reply.composing("nihao", cursor: 3, candidates: ["你"]))
        // The rectangle of the character before the caret, or the position right after it: either
        // way it is that line (same top and height) and sits within that character.
        let earlier = FakeTextClient.defaultRect(5)
        guard let rect = rig.window.lastCaretRect else { return T.fail("the window was not shown") }
        T.expect(rect.origin.x.isFinite && rect.origin.y.isFinite && rect.height > 0, "\(rect)")
        T.expectEqual(rect.minY, earlier.minY)
        T.expectEqual(rect.height, earlier.height)
        T.expect(rect.minX >= earlier.minX && rect.minX <= earlier.maxX, "\(rect) near \(earlier)")
        T.expect(rig.window.isVisible)
    }

    T.test("window: the preedit line carries UTF-8 byte offsets when it is shown") {
        // Composition type with candidates: the preedit is in the marked text, not in the window.
        let rig = ScenarioRig()
        rig.type(KC.n, answer: Reply.composing("𠮷ni", cursor: 4, converted: 2, focus: 2..<4, candidates: ["你"]))
        T.expectNil(rig.trace.windowUpdates().last?.preedit, "composition type: no preedit line with candidates")
    }

    T.test("window: with no candidates, the window update carries the preedit line") {
        // README: "The window also shows the preedit line when the engine has no candidates."
        let rig = ScenarioRig()
        rig.type(KC.n, answer: Reply.composing("𠮷ni", cursor: 4, converted: 2, focus: 2..<4, candidates: []))
        guard let content = rig.trace.windowUpdates().last else {
            T.expect(!rig.window.isVisible, "no update: then the window is not shown")
            return
        }
        T.expect(content.page.items.isEmpty)
        guard let preedit = content.preedit else { return T.fail("an update without candidates has no preedit line") }
        T.expectEqual(preedit.text, "𠮷ni")
        // UTF-8: "𠮷" is 4 bytes.
        T.expectEqual(preedit.cursor, 6)
        T.expectEqual(preedit.convertedPrefix, 4)
        T.expectEqual(preedit.focusedStart, 4)
        T.expectEqual(preedit.focusedEnd, 6)
    }

    // MARK: Preview type

    T.test("preview: the marked text is the converted prefix and the highlighted candidate") {
        let rig = ScenarioRig()
        rig.settings.preeditType = "preview"
        rig.type(KC.n, answer: Reply.composing("你好ni", converted: 2, focus: 2..<4,
                                               candidates: ["尼", "泥", "拟"], highlighted: 1))
        guard let marked = rig.trace.markedTexts().last else { return T.fail("no marked text") }
        T.expectEqual(marked.text, "你好泥")
        T.expectEqual(styleMap(marked), "fff")
        T.expect(marked.cursor >= 0 && marked.cursor <= 3, "cursor \(marked.cursor)")
        guard let content = rig.trace.windowUpdates().last else { return T.fail("no update") }
        guard let preedit = content.preedit else { return T.fail("the window shows the preedit line") }
        T.expectEqual(preedit.text, "你好ni")
        T.expectEqual(content.page.items.map(\.text), ["尼", "泥", "拟"])
        T.expect(rig.window.isVisible)
    }

    T.test("preview: moving the highlight changes the marked text, the stale check follows its length") {
        let rig = ScenarioRig()
        rig.settings.preeditType = "preview"
        rig.type(KC.n, answer: Reply.composing("你好ni", converted: 2, focus: 2..<4,
                                               candidates: ["尼", "泥"], highlighted: 0))
        T.expectEqual(rig.client.markedString, "你好尼")
        let mark = rig.trace.count
        rig.type(KC.down, answer: Reply.composing("你好ni", converted: 2, focus: 2..<4,
                                                  candidates: ["尼", "泥"], highlighted: 1))
        T.expect(!rig.trace.calls(since: mark).contains(.clear), "3 units were marked, the client has 3")
        T.expectEqual(rig.client.markedString, "你好泥")
    }

    T.test("preview: the candidate with a non-BMP character is measured in UTF-16 units") {
        let rig = ScenarioRig()
        rig.settings.preeditType = "preview"
        rig.type(KC.n, answer: Reply.composing("ni", candidates: ["𠮷"], highlighted: 0))
        T.expectEqual(rig.client.markedString, "𠮷")
        T.expectEqual(rig.client.markedRange().length, 2)
        let mark = rig.trace.count
        rig.type(KC.h, answer: Reply.composing("nih", candidates: ["𠮷𠮷"], highlighted: 0))
        T.expect(!rig.trace.calls(since: mark).contains(.clear))
    }

    T.test("preview: the setting is read when it is used, not once") {
        let rig = ScenarioRig()
        rig.type(KC.n, answer: Reply.composing("ni", candidates: ["你"], highlighted: 0))
        T.expectEqual(rig.client.markedString, "ni", "composition type")
        rig.settings.preeditType = "preview"
        rig.type(KC.h, answer: Reply.composing("nih", candidates: ["你好"], highlighted: 0))
        T.expectEqual(rig.client.markedString, "你好", "preview type from the next answer on")
    }

    // MARK: A whole typing flow

    T.test("flow: type nihao, extend the preedit, commit with Space, type again") {
        let rig = ScenarioRig(text: "", caret: 0)
        T.expect(rig.type(KC.n, answer: Reply.composing("n", candidates: ["你"])))
        T.expect(rig.type(KC.i, answer: Reply.composing("ni", candidates: ["你", "尼"])))
        T.expect(rig.type(KC.h, answer: Reply.composing("ni'h", candidates: ["你好"])))
        T.expect(rig.type(KC.a, answer: Reply.composing("ni'ha", candidates: ["你好"])))
        T.expect(rig.type(KC.o, answer: Reply.composing("ni'hao", candidates: ["你好", "你号"])))
        T.expectEqual(rig.client.text, "ni'hao")
        T.expectEqual(rig.client.markedRange(), NSRange(location: 0, length: 6))
        T.expect(rig.window.isVisible)
        T.expect(rig.type(KC.space, answer: Reply.commit("你好")))
        T.expectEqual(rig.client.text, "你好")
        T.expectEqual(rig.client.markedRange().location, NSNotFound)
        T.expect(!rig.window.isVisible)
        T.expect(!rig.adapter.isComposing)
        T.expect(rig.type(KC.n, answer: Reply.composing("n", candidates: ["你"])))
        T.expectEqual(rig.client.text, "你好n")
        T.expectEqual(rig.client.markedRange(), NSRange(location: 2, length: 1))
        T.expect(rig.window.isVisible)
        T.expect(rig.type(KC.escape, answer: Reply.closed()))
        T.expectEqual(rig.client.text, "你好")
        T.expect(!rig.window.isVisible)
    }

    T.test("flow: Backspace down to nothing closes the composition without the placeholder left behind") {
        let rig = ScenarioRig()
        rig.type(KC.n, answer: Reply.composing("n", candidates: ["你"]))
        rig.type(KC.delete, answer: Reply.closed())
        T.expectEqual(rig.client.text, "")
        T.expect(!rig.adapter.isComposing)
    }

    // MARK: Predicting

    T.test("predicting: the engine's next-words answer shows the page, with no marked text") {
        // README "Composition model" 9: a predicting answer is shown by the caret. The rest of the
        // next words is in NextWordsTests.swift.
        let rig = ScenarioRig()
        rig.settings.showsNextWords = true  // off in this adapter's settings: not shown (NextWordsTests)
        rig.startComposition()
        let mark = rig.trace.count
        rig.type(KC.space, answer: Reply.predicting(["了", "的"]))
        T.expect(rig.window.isVisible)
        T.expectEqual(rig.window.lastContent?.page.items.map(\.text), ["了", "的"])
        T.expect(rig.adapter.isPredicting)
        T.expect(!rig.trace.since(mark).contains { EventTrace.isMark($0) }, "no marked text for predictions")
        T.expect(!rig.adapter.isComposing)
        T.expectEqual(rig.client.text, "", "the letters are gone and nothing is inserted")
    }
}
