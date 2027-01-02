// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What Windows 1.8.3 added between the adapter and its window, and to the marked text: the
// expanded candidate panel (issue #69; server_app.cc PROCESS_KEY expand_supported,
// session_manager.cc select_global_candidate and expanded_panel_action), a held Backspace that
// empties the composition, the corrected keys (issue #64) and style.pinyin_in_candidates.

import Foundation

@MainActor
func registerPanelTests() {
    typealias T = TestKit

    /// An open panel of a horizontal bar: three cells on the bar, four more below.
    func openView(revision: UInt64 = 1) -> ExpandedPanelInput {
        var view = ExpandedPanelInput()
        view.revision = 1
        view.candidateRevision = revision
        view.allowed = true
        view.expandable = true
        view.open = true
        view.columns = 3
        view.row0Count = 3
        view.highlighted = 4
        view.knownRows = 3
        view.cells = ["你", "尼", "泥", "呢", "妮", "拟", "逆"].map { CandidateItem(text: $0) }
        view.places = (0..<7).map { ExpandedCellPlace(row: $0 / 3, column: $0 % 3) }
        return view
    }

    func composingWithPanel(_ view: ExpandedPanelInput?, revision: UInt64 = 1) -> KeyOutput {
        var out = Out.composing("ni", candidates: ["你", "尼", "泥"], revision: revision)
        out.expanded = view
        return out
    }

    // MARK: K1, the capability on key downs

    T.test("panel: a key down tells the engine that the window draws the panel, its key up never") {
        let r = Rig()
        r.window.supportsExpandedPanel = true
        r.answerKeyDowns([Out.composing("n", candidates: ["你"])])
        r.key(KC.n)
        r.key(KC.n, repeat: true)
        let keys = r.session.realKeys
        T.expectEqual(keys.map(\.isKeyUp), [true, false, false])
        T.expectEqual(keys.map(\.expandSupported), [false, true, true])
    }

    T.test("panel: a window that cannot draw it is never said to") {
        let r = Rig()
        r.answerKeyDowns([Out.composing("n", candidates: ["你"])])
        r.key(KC.n)
        T.expect(r.session.realKeys.allSatisfy { !$0.expandSupported })
    }

    // MARK: K2, the view in the window's content

    T.test("panel: the window gets the view of a composing answer, closed or open") {
        let r = Rig()
        var closed = openView()
        closed.open = false
        r.answerKeyDowns([composingWithPanel(closed), composingWithPanel(openView())])
        r.key(KC.n)
        T.expectEqual(r.window.lastContent?.expanded, closed, "a closed bar keeps the button's room")
        r.key(KC.down)
        T.expectEqual(r.window.lastContent?.expanded, openView())
        T.expectEqual(r.window.displayedCandidateCount, 3, "the bar's own row while open")
    }

    T.test("panel: no view when the panel is off for the session, and none for next words") {
        var off = openView()
        off.allowed = false
        off.open = false
        let none = MarkedTextBuilder.present(composingWithPanel(off), preeditType: "composition")
        T.expectNil(none.window?.expanded)
        let missing = MarkedTextBuilder.present(composingWithPanel(nil), preeditType: "composition")
        T.expectNil(missing.window?.expanded)
        var words = composingWithPanel(openView())
        words.composing = false
        words.predicting = true
        T.expectNil(MarkedTextBuilder.presentNextWords(words)?.expanded)
    }

    T.test("panel: a move inside it that leaves the marked text as it is still reaches the window") {
        let r = Rig()
        var moved = openView()
        moved.highlighted = 5
        r.answerKeyDowns([composingWithPanel(openView()), composingWithPanel(moved)])
        r.key(KC.n)
        let marks = r.client.markedHistory.count
        r.key(KC.right)
        T.expectEqual(r.window.lastContent?.expanded?.highlighted, 5)
        T.expectEqual(r.client.markedHistory.count, marks, "the marked text was not written again")
    }

    // MARK: K3, clicks, the button and the wheel

    T.test("panel: a click on a cell sends its global index with the shown revision and inserts the commit") {
        let r = Rig()
        r.answerKeyDowns([composingWithPanel(openView(revision: 4), revision: 4)])
        r.key(KC.n)
        r.window.userClicksPanelCell(globalIndex: 5)
        T.expect(r.session.has(.selectGlobalCandidate(5, 4)))
        T.expectEqual(r.client.insertedTexts, ["拟"])
        T.expect(!r.client.hasMarkedText)
        T.expect(!r.window.isVisible)
    }

    T.test("panel: a stale click shows what the engine has now, and commits nothing") {
        let r = Rig()
        r.answerKeyDowns([composingWithPanel(openView(revision: 4), revision: 4)])
        r.key(KC.n)
        var now = composingWithPanel(openView(revision: 5), revision: 5)
        now.status = .staleCandidate
        now.page.input.items = ["呢", "妮"].map { CandidateItem(text: $0) }
        r.session.responder = { call in
            if case .selectGlobalCandidate = call { return now }
            return nil
        }
        r.window.userClicksPanelCell(globalIndex: 1)
        T.expectEqual(r.client.insertedTexts, [])
        T.expectEqual(r.window.lastContent?.page.items.map(\.text), ["呢", "妮"])
        T.expectEqual(r.window.lastContent?.expanded?.candidateRevision, 5)
    }

    T.test("panel: a click with nothing composed, or over next words, asks nothing") {
        let r = Rig()
        r.activate()
        r.adapter.globalCandidateClicked(index: 0)
        T.expectEqual(r.session.count(of: .selectGlobalCandidate(0, 0)), 0)

        let world = World()
        world.settings.showsNextWords = true
        let p = Rig(world: world)
        p.startComposition("ni")
        p.answerKeyDowns([Out.commit("你")])
        p.key(KC.space)
        var words = Out.composing("", candidates: ["好", "们"], revision: 2)
        words.composing = false
        words.predicting = true
        let shown = words
        p.session.responder = { call in call == .refreshCandidates ? shown : nil }
        p.session.candidatesDidChange?()
        p.session.responder = nil
        T.expect(p.adapter.isPredicting, "setup: next words shown")
        p.session.forgetCalls()
        p.adapter.globalCandidateClicked(index: 0)
        T.expectEqual(p.session.calls, [])
    }

    T.test("panel: the button and the wheel go to the engine with the window's state") {
        let r = Rig()
        r.window.supportsExpandedPanel = true
        r.answerKeyDowns([composingWithPanel(openView())])
        r.key(KC.n)
        for action in [ExpandedPanelAction.close, .open, .stepNext, .stepPrevious] {
            var moved = openView()
            moved.highlighted = Int(action.rawValue)
            moved.open = action != .close
            let answer = composingWithPanel(moved)
            r.session.responder = { call in
                if case .expandedPanel = call { return answer }
                return nil
            }
            let count = r.window.displayedCandidateCount
            r.window.userUsesPanel(action)
            T.expect(r.session.has(.expandedPanel(action, visible: true, count: count, supported: true)),
                     "\(action)")
            T.expectEqual(r.window.lastContent?.expanded?.highlighted, Int(action.rawValue), "\(action)")
        }
        T.expectEqual(r.client.insertedTexts, [])
    }

    T.test("panel: a refused panel action changes nothing; one with no composition asks nothing") {
        let r = Rig()
        r.answerKeyDowns([composingWithPanel(openView())])
        r.key(KC.n)
        let content = r.window.lastContent
        r.session.responder = { call in
            if case .expandedPanel = call { return Out.failed(.processFailed) }
            return nil
        }
        r.window.userUsesPanel(.stepNext)
        T.expectEqual(r.window.lastContent, content)
        T.expect(r.client.hasMarkedText)

        let idle = Rig()
        idle.activate()
        idle.adapter.expandedPanelAction(.open)
        T.expect(!idle.session.calls.contains { if case .expandedPanel = $0 { return true } else { return false } })
    }

    T.test("panel: an engine that forgot the session gets a new one on a click") {
        let r = Rig()
        r.answerKeyDowns([composingWithPanel(openView())])
        r.key(KC.n)
        r.session.responder = { call in
            if case .selectGlobalCandidate = call { return Out.failed(.invalidSession) }
            return nil
        }
        r.window.userClicksPanelCell(globalIndex: 4)
        T.expectEqual(r.factoryCalls, 2)
        T.expect(!r.client.hasMarkedText)
    }

    // MARK: K6, a held Backspace that empties the composition

    T.test("held Backspace: the repeats the engine eats after the composition ended are eaten, no key up between") {
        let r = Rig(text: "ab")
        r.startComposition("n", candidates: ["你"])
        r.answerKeyDowns([Out.idle(eaten: true, result: .accepted),
                          Out.idle(eaten: true, result: .inputModeShortcutHandled),
                          Out.idle(eaten: true, result: .inputModeShortcutHandled)])
        let before = r.session.keys.count
        T.expect(r.key(KC.delete))
        T.expect(!r.client.hasMarkedText)
        T.expect(r.key(KC.delete, repeat: true))
        T.expect(r.key(KC.delete, repeat: true))
        let sent = r.session.keys.dropFirst(before).filter { $0.virtualKey != VK.noKey }
        T.expectEqual(sent.map(\.isKeyUp), [true, false, false, false], "one key up, before the press")
        T.expect(sent.allSatisfy { $0.virtualKey == VK.back })
        T.expectEqual(r.client.string, "ab")
    }

    T.test("held Backspace: a new press after the composition ended is the application's") {
        let r = Rig(text: "ab")
        r.startComposition("n", candidates: ["你"])
        r.answerKeyDowns([Out.idle(eaten: true, result: .accepted)])
        r.key(KC.delete)
        // The engine passes a new press: its key up ended the swallowing.
        T.expect(!r.key(KC.delete))
    }

    // MARK: K7, the corrected keys

    func corrected(_ preedit: String, _ start: Int, _ end: Int, prefix: Int = 0) -> KeyOutput {
        var out = Out.composing(preedit, prefix: prefix, candidates: ["你好"])
        out.displayPreedit.correctedKeys = [KeyRange(start, end)]
        out.logicalPreedit = out.displayPreedit
        return out
    }

    T.test("corrected keys: their own part of the marked text, cutting the focused part") {
        let shown = MarkedTextBuilder.present(corrected("nihoa", 3, 5), preeditType: "composition")
        T.expectEqual(styleString(shown.marked), "fffxx")
        let inside = MarkedTextBuilder.present(corrected("你hoa", 2, 3, prefix: 1), preeditType: "composition")
        T.expectEqual(styleString(inside.marked), "cfxf")
    }

    T.test("corrected keys: a range that is empty, reversed, off a boundary or in the converted part is none") {
        for (text, start, end, prefix) in [("nihoa", 3, 3, 0), ("nihoa", 4, 2, 0), ("nihoa", 3, 9, 0),
                                           ("你hoa", 0, 2, 1), ("a😀b", 2, 4, 0), ("nihoa", -1, 2, 0)] {
            let shown = MarkedTextBuilder.present(corrected(text, start, end, prefix: prefix),
                                                  preeditType: "composition")
            T.expect(!(styleString(shown.marked) ?? "x").contains("x"), "\(text) \(start) \(end)")
        }
    }

    T.test("corrected keys: none over the candidate shown inline in preview") {
        let shown = MarkedTextBuilder.present(corrected("nihoa", 3, 5), preeditType: "preview")
        T.expectEqual(styleString(shown.marked), "ff")
    }

    T.test("corrected keys: the window's preedit line gets them in bytes") {
        var out = corrected("你hoa", 2, 4, prefix: 1)
        out.page.input.items = []
        let shown = MarkedTextBuilder.present(out, preeditType: "composition")
        T.expectEqual(shown.window?.preedit?.correctedKeys, [KeyRange(4, 6)])
    }

    T.test("corrected keys: several of them, in the marked text and in the window; a bad one goes alone") {
        var out = corrected("你wieshnme", 2, 4, prefix: 1)
        out.displayPreedit.correctedKeys = [KeyRange(2, 4), KeyRange(0, 2), KeyRange(5, 7), KeyRange(8, 12)]
        let shown = MarkedTextBuilder.present(out, preeditType: "composition")
        T.expectEqual(styleString(shown.marked), "cfxxfxxff")
        out.page.input.items = []
        T.expectEqual(MarkedTextBuilder.present(out, preeditType: "composition").window?.preedit?.correctedKeys,
                      [KeyRange(4, 6), KeyRange(7, 9)])
        // One in the focused word, one after it.
        var word = corrected("nihoashiej", 3, 5)
        word.displayPreedit.focusedEnd = 5
        word.displayPreedit.correctedKeys.append(KeyRange(8, 10))
        T.expectEqual(styleString(MarkedTextBuilder.present(word, preeditType: "composition").marked), "fffxxpppxx")
    }

    // MARK: K8, style.pinyin_in_candidates

    T.test("pinyin in candidates: the preedit line in Chinese mode with candidates, only when on") {
        var chinese = Out.composing("ni", candidates: ["你"])
        chinese.imeStatus.chineseMode = true
        let on = MarkedTextBuilder.present(chinese, preeditType: "composition", pinyinInCandidates: true)
        T.expectEqual(on.window?.preedit?.text, "ni")
        T.expectEqual(on.marked.text, "ni", "the marked text is the same")
        T.expectNil(MarkedTextBuilder.present(chinese, preeditType: "composition").window?.preedit)
        var english = chinese
        english.imeStatus.chineseMode = false
        T.expectNil(MarkedTextBuilder.present(english, preeditType: "composition",
                                              pinyinInCandidates: true).window?.preedit)
    }

    T.test("pinyin in candidates: the adapter reads the setting for every answer") {
        let r = Rig()
        r.initialStatus.chineseMode = true
        var a = Out.composing("n", candidates: ["你"])
        a.imeStatus.chineseMode = true
        var b = Out.composing("ni", candidates: ["你"])
        b.imeStatus.chineseMode = true
        r.answerKeyDowns([a, b])
        r.key(KC.n)
        T.expectNil(r.window.lastContent?.preedit)
        r.world.settings.pinyinInCandidates = true
        r.key(KC.i)
        T.expectEqual(r.window.lastContent?.preedit?.text, "ni")
    }
}
