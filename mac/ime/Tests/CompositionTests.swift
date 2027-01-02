// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// How one engine answer is applied (README "Composition model", rules 1 to 3): marked text and its
// styles, the placeholder, commit before preedit in one step and in order, UTF-16 offsets, the
// preview type, and the window calls that go with it.

import CoreGraphics
import Foundation

@MainActor
func registerCompositionTests() {
    typealias T = TestKit

    // MARK: marked text and its styles

    T.test("marked text: converted prefix thin, focused part thick, the rest plain") {
        struct Case {
            var preedit: String
            var prefix: Int
            var focus: (Int, Int)
            var styles: String
        }
        let cases = [
            Case(preedit: "nihao", prefix: 0, focus: (0, 5), styles: "fffff"),
            Case(preedit: "你hao", prefix: 1, focus: (1, 4), styles: "cfff"),
            Case(preedit: "nihao", prefix: 0, focus: (2, 5), styles: "ppfff"),
            Case(preedit: "nihao", prefix: 0, focus: (0, 2), styles: "ffppp"),
            Case(preedit: "nihao", prefix: 0, focus: (1, 3), styles: "pffpp"),
            Case(preedit: "你好ma", prefix: 2, focus: (2, 3), styles: "ccfp"),
            Case(preedit: "你好ma", prefix: 2, focus: (3, 4), styles: "ccpf"),
        ]
        for item in cases {
            let r = Rig()
            r.answerKeyDowns([Out.composing(item.preedit, prefix: item.prefix, focus: item.focus,
                                            candidates: ["x"])])
            r.key(KC.n)
            guard let marked = r.client.markedHistory.last else {
                T.fail("no marked text for \(item.preedit)")
                continue
            }
            T.expectEqual(marked.text, item.preedit)
            T.expectEqual(styleString(marked), item.styles, "\(item.preedit) prefix \(item.prefix) focus \(item.focus)")
        }
    }

    T.test("marked text: the cursor is the display preedit's cursor, in UTF-16 units") {
        let r = Rig()
        r.answerKeyDowns([Out.composing("nihao", cursor: 2, candidates: ["x"])])
        r.key(KC.n)
        T.expectEqual(r.client.markedHistory.last?.cursor, 2)
        T.expectEqual(r.client.selectedRange(), NSRange(location: 2, length: 0))
    }

    T.test("marked text: it is given with 'no replacement range' and the commit too") {
        let r = Rig()
        r.answerKeyDowns([Out.composing("ni", candidates: ["你"]),
                          Out.composing("h", commit: "你", candidates: ["好"])])
        r.type("nh")
        T.expectEqual(r.client.markReplacementRanges, [textRangeNotFound, textRangeNotFound])
        T.expectEqual(r.client.insertReplacementRanges, [textRangeNotFound])
    }

    T.test("marked text: the display preedit is shown, not the logical one") {
        var out = Out.composing("ni'hao", candidates: ["你好"])
        out.logicalPreedit = PreeditUnits(text: "nihao", cursor: 5, convertedPrefix: 0, focusedStart: 0,
                                          focusedEnd: 5)
        out.hasSyllableBoundaries = true
        let r = Rig()
        r.answerKeyDowns([out])
        r.key(KC.n)
        T.expectEqual(r.client.markedString, "ni'hao")
    }

    // MARK: commit and preedit in one step, in order

    T.test("one answer: the commit is inserted, then the preedit marked, then the window moved") {
        let r = Rig()
        r.answerKeyDowns([Out.composing("ni", candidates: ["你"]),
                          Out.composing("h", commit: "你", candidates: ["好"], revision: 2)])
        r.key(KC.n)
        let mark = r.log.mark()
        r.key(KC.h)
        let events = r.log.since(mark)
        let insert = events.firstIndex { $0.isInsert }
        let marked = events.firstIndex { $0.isSetMarked }
        let update = events.firstIndex { $0.isWindowUpdate }
        let place = events.firstIndex { $0.isWindowPlacement }
        T.expect(insert != nil && marked != nil && update != nil && place != nil, "\(events)")
        if let insert = insert, let marked = marked, let update = update, let place = place {
            T.expect(insert < marked, "the commit goes in before the preedit is marked")
            T.expect(marked < update, "the window follows the text")
            T.expect(update < place)
        }
        T.expectEqual(events.filter { $0.isInsert }.count, 1)
        T.expectEqual(events.filter { $0.isSetMarked }.count, 1)
        T.expectEqual(r.client.stableString, "你")
        T.expectEqual(r.client.markedString, "h")
        T.expect(r.adapter.isComposing)
    }

    T.test("one answer: a commit with no new composition inserts and leaves no marked text") {
        let r = Rig()
        r.answerKeyDowns([Out.composing("ni", candidates: ["你"]), Out.commit("你")])
        r.key(KC.n)
        let mark = r.log.mark()
        T.expect(r.key(KC.space))
        let events = r.log.since(mark)
        T.expectEqual(r.client.string, "你")
        T.expect(!r.client.hasMarkedText)
        T.expect(!r.adapter.isComposing)
        T.expectEqual(r.client.clearCount, 0, "a commit already ended the marking")
        let insert = events.firstIndex { $0.isInsert }
        let hide = events.firstIndex { $0.isWindowHide }
        T.expect(insert != nil && hide != nil)
        if let insert = insert, let hide = hide { T.expect(insert < hide) }
        T.expect(!r.window.isVisible)
    }

    T.test("one answer: a composition that ends without a commit clears the marked text") {
        let r = Rig()
        r.answerKeyDowns([Out.composing("ni", candidates: ["你"]), Out.idle(eaten: true)])
        r.key(KC.n)
        T.expect(r.key(KC.escape))
        T.expect(!r.client.hasMarkedText)
        T.expectEqual(r.client.string, "")
        T.expectEqual(r.client.clearCount, 1)
        T.expect(r.client.insertedTexts.isEmpty)
        T.expect(!r.adapter.isComposing)
        T.expect(!r.window.isVisible)
    }

    T.test("one answer: new lines of a commit are inserted as the engine gave them") {
        let r = Rig()
        r.answerKeyDowns([Out.commit("a\nb")])
        r.key(KC.returnKey)
        T.expectEqual(r.client.insertedTexts, ["a\nb"])
    }

    T.test("one answer: a non-BMP commit text is inserted whole") {
        let r = Rig()
        r.answerKeyDowns([Out.commit("😀")])
        r.key(KC.space)
        T.expectEqual(r.client.insertedTexts, ["😀"])
        T.expectEqual(r.client.string, "😀")
    }

    T.test("one answer: an answer that changes nothing writes nothing") {
        let r = Rig()
        r.answerKeyDowns([Out.idle(eaten: false)])
        let mark = r.log.mark()
        r.key(KC.a)
        T.expect(r.log.since(mark).allSatisfy { !$0.isInsert && !$0.isSetMarked && !$0.isClearMarked })
        T.expect(!r.client.hasMarkedText)
    }

    // MARK: the placeholder

    T.test("placeholder: an empty preedit is marked as one full-width space with the cursor after it") {
        let r = Rig()
        r.answerKeyDowns([Out.composing("", candidates: ["吗"])])
        r.key(KC.a)
        guard let marked = r.client.markedHistory.last else { T.fail("no marked text"); return }
        T.expectEqual(marked.text, MarkedText.placeholder)
        T.expectEqual(marked.text, "\u{3000}")
        T.expectEqual(marked.cursor, 1)
        T.expect(styleString(marked) != nil, "the segments cover the placeholder")
        T.expectEqual(r.client.markedRange(), NSRange(location: 0, length: 1))
        T.expect(r.adapter.isComposing)
    }

    T.test("placeholder: a commit followed by an empty preedit inserts the commit and marks the placeholder") {
        let r = Rig()
        r.answerKeyDowns([Out.composing("", commit: "好", candidates: ["吗"])])
        r.key(KC.a)
        T.expectEqual(r.client.insertedTexts, ["好"])
        T.expectEqual(r.client.markedString, "\u{3000}")
        T.expectEqual(r.client.stableString, "好")
    }

    T.test("placeholder: it is never inserted, however the composition ends") {
        // Ended by an answer.
        let a = Rig()
        a.answerKeyDowns([Out.composing("", candidates: ["吗"]), Out.idle(eaten: true)])
        a.key(KC.a)
        a.key(KC.delete)
        T.expect(!a.client.insertedTexts.contains("\u{3000}"))
        T.expectEqual(a.client.string, "")
        // Ended by the system: the engine has nothing typed to commit.
        let b = Rig()
        b.answerKeyDowns([Out.composing("", candidates: ["吗"])])
        b.key(KC.a)
        b.commitComposition()
        T.expect(!b.client.insertedTexts.contains("\u{3000}"))
        T.expectEqual(b.client.string, "")
        T.expect(!b.client.hasMarkedText)
        // Ended by deactivation.
        let c = Rig()
        c.answerKeyDowns([Out.composing("", candidates: ["吗"])])
        c.key(KC.a)
        c.deactivate()
        T.expect(!c.client.insertedTexts.contains("\u{3000}"))
        T.expectEqual(c.client.string, "")
    }

    T.test("placeholder: the marked text is never empty while composing, whatever the preedit") {
        let preedits = ["", "n", "ni'hao", "你", "😀", "", "你好ma"]
        let r = Rig()
        r.answerKeyDowns(preedits.map { Out.composing($0, candidates: ["x"]) })
        for _ in preedits { r.key(KC.n) }
        T.expectEqual(r.client.markedHistory.count, preedits.count)
        for (index, marked) in r.client.markedHistory.enumerated() {
            T.expect(!marked.text.isEmpty, "answer \(index)")
            T.expect(marked.cursor >= 0 && marked.cursor <= marked.text.utf16.count, "cursor \(index)")
            T.expect(styleString(marked) != nil, "segments cover the text \(index)")
        }
    }

    // MARK: UTF-16

    T.test("utf16: offsets with a non-BMP character are UTF-16 units all the way") {
        let r = Rig(text: "x")
        // "😀ab": 4 units, 3 characters; the emoji is the converted prefix.
        r.answerKeyDowns([Out.composing("😀ab", cursor: 4, prefix: 2, focus: (2, 4), candidates: ["好"]),
                          Out.composing("😀abc", cursor: 5, prefix: 2, focus: (2, 5), candidates: ["好"])])
        r.key(KC.a)
        guard let marked = r.client.markedHistory.last else { T.fail("no marked text"); return }
        T.expectEqual(styleString(marked), "ccff")
        T.expectEqual(marked.cursor, 4)
        T.expectEqual(r.client.markedRange(), NSRange(location: 1, length: 4))
        // The caret is asked for at the start of the marked text (index 0 counts from there).
        T.expectEqual(r.client.lineRectRequests.first, 0)
        // The next key must not find the composition stale: its length is 4 units, not 3.
        r.key(KC.b)
        T.expect(!r.session.has(.clearComposition), "UTF-16 length, not character count")
        T.expectEqual(r.client.markedString, "😀abc")
        T.expectEqual(r.client.markedRange(), NSRange(location: 1, length: 5))
    }

    T.test("utf16: the window's preedit line has UTF-8 offsets") {
        let r = Rig()
        r.world.settings.preeditType = "preview"
        let answer = Out.composing("😀ab", cursor: 4, prefix: 2, focus: (2, 4), candidates: ["好"])
        r.answerKeyDowns([answer])
        r.key(KC.a)
        let preedit = r.window.lastContent?.preedit
        T.expect(preedit != nil)
        T.expectEqual(preedit, Out.windowPreedit(answer))
        T.expectEqual(preedit?.cursor, 6)
        T.expectEqual(preedit?.convertedPrefix, 4)
        T.expectEqual(preedit?.focusedStart, 4)
        T.expectEqual(preedit?.focusedEnd, 6)
    }

    // MARK: preedit types

    T.test("preview type: the marked text is the converted prefix and the highlighted candidate") {
        let r = Rig()
        r.world.settings.preeditType = "preview"
        let answer = Out.composing("你hao", prefix: 1, focus: (1, 4), candidates: ["好", "号"],
                                   highlighted: 1)
        r.answerKeyDowns([answer])
        r.key(KC.h)
        guard let marked = r.client.markedHistory.last else { T.fail("no marked text"); return }
        T.expectEqual(marked.text, "你号")
        T.expectEqual(styleString(marked), "ff", "all of it is the focused (thick) part")
        // And the window shows the preedit line.
        T.expectEqual(r.window.lastContent?.preedit, Out.windowPreedit(answer))
    }

    T.test("preview type: aux codes that match nothing show the typed text, not a candidate") {
        let r = Rig()
        r.world.settings.preeditType = "preview"
        var answer = Out.composing("shi`q", candidates: ["是", "时"], highlighted: -1)
        answer.auxError = true
        answer.displayPreedit.auxSuffix = 2
        answer.logicalPreedit.auxSuffix = 2
        r.answerKeyDowns([answer])
        r.key(KC.h)
        T.expectEqual(r.client.markedString, "shi`q")
        T.expectEqual(r.window.lastContent?.page.highlighted, -1)
    }

    T.test("aux codes: a suffix that matches nothing is marked in the application's text") {
        for type in ["composition", "preview"] {
            let r = Rig()
            r.world.settings.preeditType = type
            // "shi" focused with the two units of the suffix, then the same with a match.
            var wrong = Out.composing("shi`q", candidates: ["是"], highlighted: -1)
            wrong.auxError = true
            wrong.displayPreedit.auxSuffix = 2
            wrong.logicalPreedit.auxSuffix = 2
            var right = Out.composing("shi`r", candidates: ["是"])
            right.displayPreedit.auxSuffix = 2
            right.logicalPreedit.auxSuffix = 2
            r.answerKeyDowns([wrong, right])
            r.key(KC.h)
            guard let marked = r.client.markedHistory.last else { T.fail("no marked text"); return }
            T.expectEqual(marked.text, "shi`q", type)
            T.expectEqual(styleString(marked), "fffee", type)
            r.key(KC.i)
            guard let after = r.client.markedHistory.last else { T.fail("no marked text"); return }
            // Preview shows the candidate then; neither has a part in error.
            T.expectEqual(styleString(after), String(repeating: "f", count: after.text.utf16.count), type)
        }
    }

    T.test("aux codes: the part in error stops the other parts before it") {
        let r = Rig()
        // A converted word, nothing focused before the suffix: "你" + "`q".
        var answer = Out.composing("你`q", prefix: 1, focus: (1, 3), candidates: ["好"], highlighted: -1)
        answer.auxError = true
        answer.displayPreedit.auxSuffix = 2
        answer.logicalPreedit.auxSuffix = 2
        r.answerKeyDowns([answer])
        r.key(KC.h)
        guard let marked = r.client.markedHistory.last else { T.fail("no marked text"); return }
        T.expectEqual(styleString(marked), "cee")
    }

    T.test("aux codes: the window gets the suffix in bytes and whether it matches nothing") {
        for error in [false, true] {
            let r = Rig()
            r.world.settings.preeditType = "preview"
            // The suffix is counted in UTF-16 units (3 here, the last a surrogate pair) and is
            // 5 bytes of the text.
            var answer = Out.composing("shi`𠀀", candidates: ["是"], highlighted: error ? -1 : 0)
            answer.auxError = error
            answer.displayPreedit.auxSuffix = 3
            answer.logicalPreedit.auxSuffix = 3
            r.answerKeyDowns([answer])
            r.key(KC.h)
            T.expectEqual(r.window.lastContent?.auxError, error)
            T.expectEqual(r.window.lastContent?.preedit?.auxSuffixBytes, 5)
        }
    }

    T.test("composition type: the window shows candidates without a preedit line") {
        let r = Rig()
        r.answerKeyDowns([Out.composing("ni", candidates: ["你", "尼"])])
        r.key(KC.n)
        T.expectNil(r.window.lastContent?.preedit)
        T.expectEqual(r.client.markedString, "ni")
    }

    T.test("preedit type: the setting is read again for every answer") {
        let r = Rig()
        r.answerKeyDowns([Out.composing("ni", prefix: 0, candidates: ["你"]),
                          Out.composing("ni", prefix: 0, candidates: ["你"])])
        r.key(KC.n)
        T.expectEqual(r.client.markedString, "ni")
        r.world.settings.preeditType = "preview"
        r.key(KC.i)
        T.expectEqual(r.client.markedString, "你")
    }

    // MARK: the window that goes with an answer

    T.test("window: shown at the caret on the first answer, moved on the next, hidden at the end") {
        let r = Rig()
        r.client.windowLevel = 12
        r.answerKeyDowns([Out.composing("n", candidates: ["你"]), Out.composing("ni", candidates: ["你"]),
                          Out.commit("你")])
        r.key(KC.n)
        T.expectEqual(r.window.showCount, 1)
        T.expectEqual(r.window.moveCount, 0)
        T.expectEqual(r.window.lastShownRect, FakeTextClient.defaultRect(index: 0))
        T.expectEqual(r.window.lastClientWindowLevel, 12)
        r.key(KC.i)
        T.expectEqual(r.window.showCount, 1)
        T.expectEqual(r.window.moveCount, 1)
        T.expectEqual(r.window.lastMovedRect, FakeTextClient.defaultRect(index: 0))
        r.key(KC.space)
        T.expect(!r.window.isVisible)
        T.expect(r.window.hideCount >= 1)
    }

    T.test("window: the page, its numbers and the label style come from the answer") {
        let r = Rig()
        r.answerKeyDowns([Out.composing("ni", candidates: ["你", "尼", "泥"], highlighted: 2,
                                        pages: (2, 5), letterLabels: true)])
        r.key(KC.n)
        guard let content = r.window.lastContent else { T.fail("the window was not updated"); return }
        T.expectEqual(content.page.items.map { $0.text }, ["你", "尼", "泥"])
        T.expectEqual(content.page.highlighted, 2)
        T.expectEqual(content.pageCurrent, 2)
        T.expectEqual(content.pageTotal, 5)
        T.expect(content.letterLabels)
        T.expectEqual(r.window.displayedCandidateCount, 3)
    }

    T.test("window: the star goes with the candidate the engine marks, the first or the second") {
        // laya.promote_position 2 (issue #95): the engine keeps its own first word first and puts
        // the model's differing pick second, still recommended; the highlight stays on the first.
        for at in [0, 1] {
            let r = Rig()
            var out = Out.composing("tianqi", candidates: ["天启", "天气", "添起"])
            out.page.input.items[at].recommended = true
            r.answerKeyDowns([out])
            r.key(KC.t)
            guard let content = r.window.lastContent else { T.fail("the window was not updated"); return }
            T.expectEqual(content.page.items.map { $0.text }, ["天启", "天气", "添起"])
            T.expectEqual(content.page.items.map { $0.recommended }, (0..<3).map { $0 == at })
            T.expectEqual(content.page.highlighted, 0)
        }
    }

    T.test("window: the window goes to the start of the marked text (index 0 counts from there)") {
        let r = Rig(text: "已有")
        r.answerKeyDowns([Out.composing("nihao", cursor: 2, candidates: ["你好"])])
        r.key(KC.n)
        T.expectEqual(r.client.markedRange(), NSRange(location: 2, length: 5))
        T.expectEqual(r.client.lineRectRequests.first, 0)
        // The rectangle of the character at document index 2, where the marked text starts.
        T.expectEqual(r.window.lastShownRect, FakeTextClient.defaultRect(index: 2))
    }

    T.test("window: the same caret index for applications that put the caret at the end of the marked text") {
        let r = Rig(text: "已有")
        r.client.caretReport = .endOfMarked
        r.answerKeyDowns([Out.composing("nihao", cursor: 2, candidates: ["你好"])])
        r.key(KC.n)
        T.expectEqual(r.client.lineRectRequests.first, 0)
        T.expectEqual(r.window.lastShownRect, FakeTextClient.defaultRect(index: 2))
    }

    T.test("window: a missing, zero or non-finite rectangle at the start is asked again at earlier characters") {
        // Document indexes: the marked text "ni" is at 2...3, the cursor after it. Only the
        // character at document index 3 (marked index 1) has a rectangle.
        let bad: [(String, CGRect?)] = [
            ("nil", nil), ("zero", .zero),
            ("nan", CGRect(x: CGFloat.nan, y: 0, width: 1, height: 10)),
            ("infinite", CGRect(x: 0, y: CGFloat.infinity, width: 1, height: 10)),
        ]
        for (name, rect) in bad {
            let r = Rig(text: "已有")
            r.client.lineRectProvider = { $0 == 3 ? FakeTextClient.defaultRect(index: 3) : rect }
            r.answerKeyDowns([Out.composing("ni", candidates: ["你"])])
            r.key(KC.n)
            let asked = r.client.lineRectRequests
            T.expectEqual(Array(asked.prefix(3)), [0, 2, 1], "\(name): the start first, then back from the cursor")
            // The rectangle of the character before the caret, or the point after it.
            let earlier = FakeTextClient.defaultRect(index: 3)
            if let shown = r.window.lastShownRect {
                T.expect(shown.minX == earlier.minX || shown.minX == earlier.maxX,
                         "\(name): x \(shown.minX) is not at character 3 (\(earlier.minX)...\(earlier.maxX))")
                T.expectEqual(shown.minY, earlier.minY, name)
                T.expectEqual(shown.height, earlier.height, name)
                T.expect(shown.minX.isFinite && shown.minY.isFinite && shown.width.isFinite, name)
            } else {
                T.fail("\(name): the window was not shown")
            }
            T.expect(r.window.isVisible, name)
        }
    }

    T.test("window: when no character has a rectangle the adapter gives up without looping") {
        let r = Rig(text: "已有")
        r.client.lineRectProvider = { _ in nil }
        r.answerKeyDowns([Out.composing("ni", candidates: ["你"])])
        r.key(KC.n)
        T.expect(r.client.lineRectRequests.count < 50, "\(r.client.lineRectRequests.count) requests")
        T.expect(r.adapter.isComposing)
        T.expectEqual(r.client.markedString, "ni")
    }

    T.test("window: a client that does not report the marked range still gets a window") {
        let r = Rig()
        r.client.reportsMarkedRange = false
        r.answerKeyDowns([Out.composing("ni", candidates: ["你"])])
        r.key(KC.n)
        T.expect(r.window.isVisible)
        T.expect(!r.client.lineRectRequests.isEmpty)
    }

    T.test("window: an answer that is not composing and not predicting hides the window") {
        let r = Rig()
        r.answerKeyDowns([Out.composing("ni", candidates: ["你"]), Out.idle(eaten: true)])
        r.key(KC.n)
        T.expect(r.window.isVisible)
        r.key(KC.escape)
        T.expect(!r.window.isVisible)
    }

    T.test("window: the engine's extent reaches the window's page buttons, and a click turns the page") {
        let rig = Rig()
        var out = Out.composing("ni", candidates: ["你", "尼"])
        out.page.input.extent = CandidateExtent(knownCount: 2, state: .indeterminate, complete: false)
        rig.ensureSession().downScript = [out]
        rig.key(KC.n)
        guard let content = rig.window.lastContent else {
            T.fail("no window content")
            return
        }
        T.expectEqual(content.page.extent, out.page.input.extent)
        let layout = calculateCandidateWindowLayout(
            CandidateWindowInput(page: content.page, pageCurrent: content.pageCurrent,
                                 pageTotal: content.pageTotal),
            style: CandidateStyle(), theme: Theme(), measurer: FixedMeasurer())
        T.expect(layout.canPage(.next), "the next page button is on")
        T.expect(!layout.canPage(.previous))
        let mark = rig.log.mark()
        rig.window.userClicksPageButton(.next)
        T.expectEqual(rig.engineKeys(since: mark).map(\.virtualKey), [VK.next])
    }

    T.test("window: a predicting answer never opens marked text") {
        var predict = Out.idle(eaten: true)
        predict.predicting = true
        predict.page.input = CandidatePageInput(items: [CandidateItem(text: "好")], highlighted: 0)
        let r = Rig()
        r.answerKeyDowns([predict])
        r.key(KC.space)
        T.expect(!r.client.hasMarkedText)
        T.expect(r.client.markedHistory.isEmpty)
        T.expect(!r.adapter.isComposing)
    }

    // MARK: the engine says about the window what the window shows

    T.test("engine key: the window state the engine is told is the window's, after each answer") {
        let r = Rig()
        r.answerKeyDowns([Out.composing("n", candidates: ["你", "尼"]),
                          Out.composing("ni", candidates: ["你"]),
                          Out.idle(eaten: true),
                          Out.idle()])
        r.key(KC.n); r.key(KC.i); r.key(KC.escape); r.key(KC.a)
        let downs = r.session.keyDowns
        T.expectEqual(downs.map { $0.candidateWindowVisible }, [false, true, true, false])
        T.expectEqual(downs[1].visibleCandidateCount, 2)
        T.expectEqual(downs[2].visibleCandidateCount, 1)
    }

    // PR #88 / issue #62: composition-only answers and Zhuyin's composition.

    T.test("composition only: the marked text shows the typing, no window") {
        var out = Out.composing("Hello")
        out.compositionOnly = true
        let shown = MarkedTextBuilder.present(out, preeditType: "composition")
        T.expectEqual(shown.marked.text, "Hello")
        T.expectNil(shown.window)
        // Zhuyin with its list shut: candidates in the answer, still no window.
        var zhuyin = ImeStatus()
        zhuyin.traditional = true
        zhuyin.zhuyin = true
        var shut = Out.composing("今天ㄕ", cursor: 1, candidates: ["今", "金"], ime: zhuyin)
        shut.compositionOnly = true
        let closed = MarkedTextBuilder.present(shut, preeditType: "composition")
        T.expectEqual(closed.marked.text, "今天ㄕ")
        T.expectEqual(closed.marked.cursor, 1, "the caret inside the sentence")
        T.expectNil(closed.window)
        // The list opened (Down): not composition only, the window shows.
        shut.compositionOnly = false
        T.expect(MarkedTextBuilder.present(shut, preeditType: "composition").window != nil)
    }

    T.test("composition only: the preview style's placeholder keeps the window") {
        // "preview" with no candidate puts the placeholder inline: the window is the only place
        // the letters are seen.
        var out = Out.composing("Hello")
        out.compositionOnly = true
        let shown = MarkedTextBuilder.present(out, preeditType: "preview")
        T.expectEqual(shown.marked.text, MarkedText.placeholder)
        T.expect(shown.window?.preedit != nil)
    }

    T.test("zhuyin: the composition style whatever the settings say") {
        var zhuyin = ImeStatus()
        zhuyin.traditional = true
        zhuyin.zhuyin = true
        let out = Out.composing("今天ㄕ", cursor: 2, candidates: ["是", "時"], ime: zhuyin)
        let shown = MarkedTextBuilder.present(out, preeditType: "preview")
        T.expectEqual(shown.marked.text, "今天ㄕ", "not the highlighted candidate")
        T.expectEqual(shown.marked.cursor, 2)
        // Pinyin keeps the preview.
        let pinyin = Out.composing("ni", candidates: ["你"])
        T.expectEqual(MarkedTextBuilder.present(pinyin, preeditType: "preview").marked.text, "你")
    }

    T.test("composition only: the adapter hides the window") {
        let r = Rig()
        var first = Out.composing("H")
        first.compositionOnly = true
        r.answerKeyDowns([Out.composing("n", candidates: ["你"]), first])
        r.key(KC.n)
        T.expect(r.window.isVisible)
        r.key(KC.h, Flags.shiftDown)
        T.expect(!r.window.isVisible)
        T.expectEqual(r.client.markedString, "H")
    }

    T.test("English begun by Shift+letter: its words show, and every key goes to the engine") {
        // 1.9.5 (issue #120): `compositionOnly` comes only while no word fits.
        let r = Rig()
        var alone = Out.composing("X")
        alone.compositionOnly = true
        var picked = Out.commit("Help")
        picked.candidateRevision = 9
        r.answerKeyDowns([alone, Out.composing("He", candidates: ["He", "Hello", "Help"]),
                          Out.composing("HeL", candidates: ["HeL", "Hello"]),
                          Out.composing("He", candidates: ["He", "Hello", "Help"]),
                          Out.composing("He", candidates: ["He", "Hello", "Help"]), picked])
        r.key(KC.h, Flags.shiftDown)
        T.expect(!r.window.isVisible)
        r.key(KC.e)
        T.expect(r.window.isVisible)
        T.expectEqual(r.client.markedString, "He", "the letters, not the first word")
        r.key(KC.l, Flags.shiftDown)
        T.expectEqual(r.client.markedString, "HeL")
        r.key(KC.delete)
        r.key(KC.down)
        r.key(KC.digit3)
        let sent = r.session.realKeys.filter { !$0.isKeyUp }.map(\.virtualKey)
        T.expectEqual(sent, [0x48, 0x45, 0x4C, VK.back, VK.down, 0x33])
        T.expectEqual(r.client.string, "Help")
        T.expect(!r.window.isVisible)
    }

    T.test("composition only: an application that shows no marked text keeps the window") {
        // Windows composition_only_hides_window: not for a program that draws no composition
        // (ui_element_only). On macOS: one that gives no marked range back.
        var out = Out.composing("Hello")
        out.compositionOnly = true
        let shown = MarkedTextBuilder.present(out, preeditType: "composition", drawsMarkedText: false)
        T.expectEqual(shown.marked.text, "Hello")
        T.expect(shown.window?.preedit != nil, "the window shows the letters")
        for invisible in [true, false] {
            let r = Rig()
            if invisible { r.client.marksAreInvisible = true } else { r.client.reportsMarkedRange = false }
            var first = Out.composing("H")
            first.compositionOnly = true
            var second = Out.composing("He")
            second.compositionOnly = true
            r.answerKeyDowns([first, second])
            r.key(KC.h, Flags.shiftDown)
            T.expect(r.window.isVisible, "Shift+letter: the window shows it (\(invisible))")
            r.key(KC.e)
            T.expect(r.window.isVisible, "and keeps showing it (\(invisible))")
        }
    }
}

private struct FixedMeasurer: TextMeasuring {
    func width(of text: String, font: FontSpec) -> CGFloat { CGFloat(text.utf16.count) * 12 }
    func lineHeight(of font: FontSpec) -> CGFloat { 20 }
}
