// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Focus and the end of a composition (README "Composition model", rules 4 to 7 and 10):
// activate, deactivate, commitComposition, cancelComposition, close, the registry and yieldFocus,
// the stale composition check, clicks on the window and the page buttons.

import CoreGraphics
import Foundation

@MainActor
func registerLifecycleTests() {
    typealias T = TestKit

    /// A rig with "ni" composing, in a field that already holds "abc" with the caret after it.
    func composingRig(model: Bool = false) -> Rig {
        let r = Rig(text: "abc", model: model)
        if model {
            r.type("ni")
        } else {
            r.startComposition("ni")
            r.answerKeyDowns([Out.composing("ni", candidates: ["你", "尼", "泥"])])
            r.key(KC.i)
        }
        return r
    }

    // MARK: activate

    T.test("activate: makes the session, focuses it, resets the window and takes the handlers") {
        let r = Rig()
        r.activate()
        T.expectEqual(r.factoryCalls, 1)
        T.expect(r.session.has(.focusIn))
        T.expect(r.window.resetCount >= 1, "the placement was reset")
        T.expect(r.window.handlerOwner === r.adapter)
        T.expect(r.registry.active === r.adapter)
        T.expect(r.adapter.session === r.session)
        T.expect(r.session.candidatesDidChange != nil, "the adapter listens to the session")
        T.expect(!r.window.isVisible)
        T.expect(!r.adapter.isComposing)
    }

    T.test("activate: twice makes one session") {
        let r = Rig()
        r.activate()
        r.activate()
        T.expectEqual(r.factoryCalls, 1)
        T.expectEqual(r.sessions.count, 1)
    }

    T.test("activate: tells the engine the program when that is switched on, and only then") {
        let on = Rig()
        on.world.settings.reportsInputTarget = true
        on.client.bundleIdentifier = "com.apple.TextEdit"
        on.activate()
        T.expect(on.session.has(.setInputTarget(app: "com.apple.TextEdit", windowTitle: "")))
        let off = Rig()
        off.client.bundleIdentifier = "com.apple.TextEdit"
        off.activate()
        T.expect(off.session.calls.allSatisfy { call in
            if case .setInputTarget = call { return false }
            return true
        })
    }

    // MARK: commitComposition / cancelComposition

    T.test("commitComposition: the engine commits what was typed, it replaces the marked text") {
        let r = composingRig()
        let mark = r.log.mark()
        r.commitComposition()
        T.expectEqual(r.session.count(of: .commitComposition), 1)
        T.expectEqual(r.client.insertedTexts, ["ni"])
        T.expectEqual(r.client.string, "abcni")
        T.expect(!r.client.hasMarkedText)
        T.expect(!r.adapter.isComposing)
        T.expect(!r.window.isVisible)
        T.expect(r.log.since(mark).filter { $0.isClearMarked }.isEmpty)
    }

    T.test("commitComposition: when the engine has no text the marked text is cleared") {
        let r = composingRig()
        r.session.responder = { call in call == .commitComposition ? Out.idle() : nil }
        r.commitComposition()
        T.expect(r.client.insertedTexts.isEmpty)
        T.expect(!r.client.hasMarkedText)
        T.expectEqual(r.client.string, "abc")
        T.expect(!r.adapter.isComposing)
        T.expect(!r.window.isVisible)
    }

    T.test("commitComposition: with nothing composing it only hides the window") {
        let r = Rig()
        r.activate()
        let mark = r.log.mark()
        r.commitComposition()
        let events = r.log.since(mark)
        T.expect(events.allSatisfy { !$0.isInsert && !$0.isSetMarked && !$0.isClearMarked })
        T.expect(!r.session.has(.commitComposition))
        T.expect(!r.window.isVisible)
    }

    T.test("commitComposition: the model engine's text is the typed text, including a prefix") {
        let r = Rig(model: true)
        r.useFancyPreedit()
        r.type("ni")
        r.commitComposition()
        T.expectEqual(r.client.string, "😀ni")
    }

    T.test("cancelComposition: the engine drops the typed text and nothing is inserted") {
        let r = composingRig()
        r.cancelComposition()
        T.expectEqual(r.session.count(of: .clearComposition), 1)
        T.expect(r.client.insertedTexts.isEmpty)
        T.expect(!r.client.hasMarkedText)
        T.expectEqual(r.client.string, "abc")
        T.expect(!r.adapter.isComposing)
        T.expect(!r.window.isVisible)
        T.expect(!r.session.has(.commitComposition))
    }

    // MARK: deactivate

    T.test("deactivate: commits as typed, focuses out, hides, and lets go of the registry") {
        let r = composingRig()
        let mark = r.log.mark()
        r.deactivate()
        let events = r.log.since(mark)
        let commit = events.firstIndex { $0.sessionCall == .commitComposition }
        let focusOut = events.firstIndex { $0.sessionCall == .focusOut }
        T.expect(commit != nil && focusOut != nil, "\(events)")
        if let commit = commit, let focusOut = focusOut { T.expect(commit < focusOut) }
        T.expectEqual(r.client.insertedTexts, ["ni"])
        T.expect(!r.client.hasMarkedText)
        T.expect(!r.adapter.isComposing)
        T.expect(!r.window.isVisible)
        T.expect(r.registry.active == nil)
        T.expect(r.window.handlerOwner == nil)
        T.expect(!r.window.hasHandlers)
        T.expect(r.indicator.hideCount >= 1)
    }

    T.test("deactivate: the session stays for the next activation") {
        let r = composingRig()
        r.deactivate()
        r.activate()
        T.expectEqual(r.factoryCalls, 1)
        T.expectEqual(r.session.count(of: .end), 0)
        T.expect(r.window.handlerOwner === r.adapter)
    }

    T.test("deactivate: after another adapter took over, it does not take the window back") {
        let first = Rig(label: "A")
        first.activate()
        let second = Rig(world: first.world, label: "B")
        second.activate()
        first.deactivate()
        // The second adapter can still type and click.
        second.answerKeyDowns([Out.composing("a", candidates: ["啊", "阿"])])
        second.key(KC.a)
        T.expect(second.window.isVisible)
        second.answerKeyDowns([])
        second.window.userClicksCandidate(1)
        T.expect(second.session.calls.contains { if case .selectCandidate(1, _) = $0 { return true } else { return false } })
    }

    T.test("deactivate: a late deactivation of the old controller does not disturb the new one") {
        // The system may activate the new controller before it deactivates the old one
        // (mac/ime/README.md, "Composition model"): the new one keeps the window, the registry and its composition.
        let world = World()
        let old = Rig(world: world, label: "A")
        let new = Rig(world: world, label: "B")
        old.activate()
        new.answerKeyDowns([Out.composing("ni", candidates: ["你", "尼"], revision: 4)])
        new.activate()
        new.key(KC.n)
        T.expect(new.adapter.isComposing)
        T.expect(world.window.isVisible)
        old.deactivate()
        T.expect(new.adapter.isComposing, "the new controller's composition survives")
        T.expectEqual(new.client.markedString, "ni")
        T.expect(world.window.isVisible)
        T.expect(world.registry.active === new.adapter)
        T.expect(world.window.handlerOwner === new.adapter)
        T.expect(new.client.insertedTexts.isEmpty)
        // A click on the window still reaches the new controller.
        world.window.userClicksCandidate(1)
        T.expect(new.session.has(.selectCandidate(1, 4)))
    }

    // MARK: close

    T.test("close: ends the composition and the session and lets go of everything") {
        let r = composingRig()
        r.adapter.close()
        let commit = r.log.firstIndex { $0.sessionCall == .commitComposition }
        let end = r.log.firstIndex { $0.sessionCall == .end }
        T.expect(commit != nil && end != nil)
        if let commit = commit, let end = end { T.expect(commit < end, "commit before end") }
        T.expectEqual(r.client.insertedTexts, ["ni"])
        T.expect(r.session.ended)
        T.expect(r.registry.active == nil)
        T.expect(r.window.handlerOwner == nil)
        T.expect(!r.window.isVisible)
    }

    T.test("close: with nothing composing it ends the session once and does not touch the field") {
        let r = Rig(text: "abc")
        r.activate()
        let mark = r.log.mark()
        r.adapter.close()
        T.expectEqual(r.session.count(of: .end), 1)
        T.expect(r.log.since(mark).allSatisfy { !$0.isInsert && !$0.isSetMarked && !$0.isClearMarked })
        T.expect(r.registry.active == nil)
    }

    T.test("close: a second close and calls after it do no harm") {
        let r = Rig()
        r.activate()
        r.adapter.close()
        r.adapter.close()
        T.expect(r.session.count(of: .end) <= 1)
    }

    // MARK: registry

    T.test("registry: the adapter that handles a key becomes the active one and the other yields") {
        let world = World()
        let a = Rig(world: world, label: "A")
        let b = Rig(world: world, label: "B")
        a.activate()
        b.activate()
        T.expect(world.registry.active === b.adapter, "activation claims")
        a.answerKeyDowns([Out.composing("ni", candidates: ["你"])])
        a.key(KC.n)
        T.expect(world.registry.active === a.adapter, "a key claims")
        T.expect(world.window.handlerOwner === a.adapter)
        b.answerKeyDowns([Out.composing("a", candidates: ["啊"])])
        b.key(KC.a)
        T.expect(world.registry.active === b.adapter)
        T.expect(world.window.handlerOwner === b.adapter)
    }

    T.test("registry: the adapter that loses it commits its composition into its own client first") {
        let world = World()
        let a = Rig(world: world, label: "A")
        let b = Rig(world: world, label: "B")
        a.startComposition("ni")
        T.expect(a.adapter.isComposing)
        // B is not activated: its first key claims the registry and makes its session.
        b.onNewSession = { $0.downScript.append(Out.composing("a", candidates: ["啊"])) }
        let mark = world.log.mark()
        b.key(KC.a)
        let events = world.log.since(mark)
        let yielded = events.firstIndex { $0.sessionCall == .commitComposition }
        let bKey = events.firstIndex { event in
            if case .session("B#1", .key) = event { return true }
            return false
        }
        T.expect(yielded != nil && bKey != nil, "\(events)")
        if let yielded = yielded, let bKey = bKey { T.expect(yielded < bKey, "A yields before B's key") }
        T.expectEqual(a.client.insertedTexts, ["ni"])
        T.expect(!a.client.hasMarkedText)
        T.expect(!a.adapter.isComposing)
        T.expectEqual(b.client.markedString, "a")
        T.expect(b.client.insertedTexts.isEmpty)
        T.expect(b.adapter.isComposing)
        T.expect(world.window.isVisible, "the window now belongs to B and shows its composition")
    }

    T.test("registry: a yielding adapter hides the window and forgets modifiers") {
        let world = World()
        let a = Rig(world: world, label: "A", model: true)
        let b = Rig(world: world, label: "B")
        a.type("n")
        T.expect(world.window.isVisible)
        b.activate()
        T.expect(!world.window.isVisible)
        T.expect(!a.adapter.isComposing)
    }

    T.test("registry: claiming twice by the same adapter is harmless") {
        let r = Rig()
        r.activate()
        r.activate()
        r.key(KC.a)
        r.key(KC.a)
        T.expect(r.registry.active === r.adapter)
        T.expect(!r.session.has(.commitComposition))
    }

    // MARK: stale composition

    /// The adapter composes "ni" at 3...5 of "abc"; `change` is what the application does; then a
    /// key arrives. Returns the rig.
    func staleRig(caret: FakeTextClient.CaretReport = .insideMarked,
                  change: (FakeTextClient) -> Void) -> Rig {
        let r = Rig(text: "abc")
        r.client.caretReport = caret
        r.startComposition("ni")
        change(r.client)
        return r
    }

    T.test("stale: the application dropped the marked text") {
        let r = staleRig { $0.applicationRemovesMarkedText() }
        r.answerKeyDowns([Out.composing("a", candidates: ["啊"])])
        let mark = r.log.mark()
        T.expect(r.key(KC.a))
        let events = r.log.since(mark)
        let clear = events.firstIndex { $0.sessionCall == .clearComposition }
        let down = events.firstIndex { $0.engineKey?.isKeyUp == false }
        T.expect(clear != nil && down != nil, "\(events)")
        if let clear = clear, let down = down { T.expect(clear < down, "reset before the key") }
        T.expect(r.client.insertedTexts.isEmpty, "nothing is committed")
        T.expect(!r.session.has(.commitComposition))
        T.expectEqual(r.session.keyDowns.last?.wasComposing, false)
        T.expectEqual(r.client.markedString, "a", "the key started a new composition")
    }

    T.test("stale: the application ended the marking and kept the text") {
        let r = staleRig { $0.applicationUnmarksKeepingText() }
        r.answerKeyDowns([Out.idle(eaten: false)])
        T.expect(!r.key(KC.a))
        T.expect(r.session.has(.clearComposition))
        T.expect(r.client.insertedTexts.isEmpty)
        T.expectEqual(r.client.string, "abcni", "the text stays as the application left it")
        T.expect(!r.adapter.isComposing)
        T.expect(!r.window.isVisible)
    }

    T.test("stale: the caret moved out of the marked text") {
        for target in [0, 1, 2, 6, 40] {
            let r = staleRig { $0.userSelects(NSRange(location: target, length: 0)) }
            r.answerKeyDowns([Out.idle(eaten: false)])
            r.key(KC.a)
            T.expect(r.session.has(.clearComposition), "caret at \(target)")
            // Nothing is committed (no learning); the letters the application still held as
            // marked text are made ordinary text where they are, not overwritten by the next
            // composition (README "Composition model" 5).
            T.expect(!r.session.has(.commitComposition), "caret at \(target)")
            T.expectEqual(r.client.insertedTexts, ["ni"], "caret at \(target)")
            T.expect(!r.client.hasMarkedText, "caret at \(target)")
            T.expectEqual(r.client.string, "abcni", "caret at \(target)")
        }
    }

    T.test("stale: a selection that reaches outside the marked text") {
        let r = staleRig { $0.userSelects(NSRange(location: 3, length: 9)) }
        r.answerKeyDowns([Out.idle(eaten: false)])
        r.key(KC.a)
        T.expect(r.session.has(.clearComposition))
    }

    T.test("stale: the marked length differs from what was set") {
        let r = staleRig { $0.applicationResizesMarked(to: 4) }
        r.answerKeyDowns([Out.idle(eaten: false)])
        r.key(KC.a)
        T.expect(r.session.has(.clearComposition))
        let shorter = staleRig { $0.applicationResizesMarked(to: 1) }
        shorter.answerKeyDowns([Out.idle(eaten: false)])
        shorter.key(KC.a)
        T.expect(shorter.session.has(.clearComposition))
    }

    T.test("stale: a caret inside, at the start or at the end of the marked text is not stale") {
        for caret in [3, 4, 5] {
            for report in [FakeTextClient.CaretReport.insideMarked, .endOfMarked] {
                let r = staleRig(caret: report) { $0.userSelects(NSRange(location: caret, length: 0)) }
                r.answerKeyDowns([Out.composing("nih", candidates: ["你"])])
                r.key(KC.h)
                T.expect(!r.session.has(.clearComposition), "caret \(caret) \(report)")
                T.expectEqual(r.session.keyDowns.last?.wasComposing, true, "caret \(caret) \(report)")
                T.expectEqual(r.client.markedString, "nih")
            }
        }
    }

    T.test("stale: both application kinds (caret inside, caret at the end) pass after a normal answer") {
        for report in [FakeTextClient.CaretReport.insideMarked, .endOfMarked] {
            let r = Rig(text: "abc")
            r.client.caretReport = report
            r.answerKeyDowns([Out.composing("n", candidates: ["你"]), Out.composing("ni", candidates: ["你"]),
                              Out.composing("nih", cursor: 1, candidates: ["你"])])
            r.type("nih")
            T.expect(!r.session.has(.clearComposition), "\(report)")
            T.expect(r.adapter.isComposing)
        }
    }

    T.test("stale: an application that does not report the marked range gives no conclusion") {
        let r = staleRig { client in
            client.reportsMarkedRange = false
            client.userSelects(NSRange(location: 0, length: 0))
        }
        r.answerKeyDowns([Out.composing("nih", candidates: ["你"])])
        r.key(KC.h)
        T.expect(!r.session.has(.clearComposition))
    }

    T.test("stale: an application that does not report the selection is judged by the marked range only") {
        let ok = staleRig { $0.reportsSelection = false }
        ok.answerKeyDowns([Out.composing("nih", candidates: ["你"])])
        ok.key(KC.h)
        T.expect(!ok.session.has(.clearComposition))
        let gone = staleRig { client in
            client.reportsSelection = false
            client.applicationRemovesMarkedText()
        }
        gone.answerKeyDowns([Out.idle(eaten: false)])
        gone.key(KC.a)
        T.expect(gone.session.has(.clearComposition))
    }

    T.test("stale: not checked when nothing is composing") {
        let r = Rig(text: "abc")
        r.activate()
        r.client.userSelects(NSRange(location: 0, length: 0))
        r.key(KC.a)
        T.expect(!r.session.has(.clearComposition))
    }

    T.test("stale: a modifier event while composing checks it too") {
        let r = staleRig { $0.applicationRemovesMarkedText() }
        r.flagsChanged(KC.shift, Flags.shiftDown)
        T.expect(r.session.has(.clearComposition))
        T.expect(!r.adapter.isComposing)
        T.expect(r.client.insertedTexts.isEmpty)
    }

    T.test("stale: the window is hidden") {
        let r = staleRig { $0.applicationRemovesMarkedText() }
        T.expect(r.window.isVisible)
        r.answerKeyDowns([Out.idle(eaten: false)])
        r.key(KC.a)
        T.expect(!r.window.isVisible)
    }

    // MARK: clicks and paging

    T.test("click: a candidate click sends its index and the revision of the page shown") {
        let r = Rig()
        r.answerKeyDowns([Out.composing("ni", candidates: ["你", "尼", "泥"], revision: 7)])
        r.key(KC.n)
        r.window.userClicksCandidate(2)
        T.expect(r.session.has(.selectCandidate(2, 7)))
        T.expectEqual(r.client.insertedTexts, ["泥"])
        T.expect(!r.adapter.isComposing)
        T.expect(!r.window.isVisible)
    }

    T.test("click: the adapter's own entry point does the same") {
        let r = Rig()
        r.answerKeyDowns([Out.composing("ni", candidates: ["你", "尼"], revision: 3)])
        r.key(KC.n)
        r.adapter.candidateClicked(index: 1)
        T.expect(r.session.has(.selectCandidate(1, 3)))
        T.expectEqual(r.client.insertedTexts, ["尼"])
    }

    T.test("click: a stale page shows the new page and picks nothing") {
        let r = Rig()
        r.answerKeyDowns([Out.composing("ni", candidates: ["你", "尼"], revision: 5)])
        r.key(KC.n)
        var fresh = Out.composing("ni", candidates: ["泥", "拟", "逆"], revision: 6,
                                  status: .staleCandidate)
        fresh.eaten = false
        r.session.responder = { call in
            if case .selectCandidate(_, 5) = call { return fresh }
            return nil
        }
        r.window.userClicksCandidate(0)
        T.expect(r.client.insertedTexts.isEmpty, "nothing was picked")
        T.expect(r.adapter.isComposing)
        T.expectEqual(r.window.lastContent?.page.items.map { $0.text }, ["泥", "拟", "逆"])
        // The next click carries the new revision.
        r.session.responder = nil
        r.window.userClicksCandidate(1)
        T.expect(r.session.has(.selectCandidate(1, 6)), "\(r.session.calls)")
    }

    T.test("click: a click with nothing composing does not crash and picks nothing") {
        let r = Rig()
        r.activate()
        r.window.userClicksCandidate(0)
        r.adapter.candidateClicked(index: 0)
        T.expect(r.client.insertedTexts.isEmpty)
    }

    T.test("paging: the page buttons are PageUp and PageDown keys with the window visible") {
        let r = Rig()
        r.answerKeyDowns([Out.composing("ni", candidates: ["你", "尼"], pages: (1, 3)),
                          Out.composing("ni", candidates: ["泥", "拟"], pages: (2, 3)),
                          Out.composing("ni", candidates: ["你", "尼"], pages: (1, 3))])
        r.key(KC.n)
        r.window.userClicksPageButton(.next)
        var last = r.session.keys.last
        T.expectEqual(last?.virtualKey, VK.next)
        T.expectEqual(last?.isKeyUp, false)
        T.expectEqual(last?.candidateWindowVisible, true)
        T.expectEqual(r.window.lastContent?.pageCurrent, 2)
        r.adapter.pageRequested(.previous)
        last = r.session.keys.last
        T.expectEqual(last?.virtualKey, VK.prior)
        T.expectEqual(last?.isKeyUp, false)
        T.expectEqual(r.window.lastContent?.pageCurrent, 1)
        T.expectEqual(r.client.markedString, "ni")
    }

    T.test("handlers: a click goes to the adapter that owns the window now") {
        let world = World()
        let a = Rig(world: world, label: "A")
        let b = Rig(world: world, label: "B")
        a.answerKeyDowns([Out.composing("ni", candidates: ["你", "尼"], revision: 1)])
        b.answerKeyDowns([Out.composing("a", candidates: ["啊", "阿"], revision: 9)])
        a.key(KC.n)
        b.key(KC.a)
        world.window.userClicksCandidate(1)
        T.expect(b.session.has(.selectCandidate(1, 9)))
        T.expect(!a.session.calls.contains { if case .selectCandidate = $0 { return true } else { return false } })
        T.expectEqual(b.client.insertedTexts, ["阿"])
    }

    // MARK: the engine has a better page

    T.test("refresh: candidatesDidChange asks the session for the page and shows it") {
        let r = Rig()
        r.answerKeyDowns([Out.composing("ni", candidates: ["你"], revision: 1)])
        r.key(KC.n)
        r.session.responder = { call in
            call == .refreshCandidates
                ? Out.composing("ni", candidates: ["你", "尼", "泥"], revision: 2) : nil
        }
        r.adapter.candidatesDidChange()
        T.expectEqual(r.session.count(of: .refreshCandidates), 1)
        T.expectEqual(r.window.lastContent?.page.items.count, 3)
        T.expect(r.window.isVisible)
        // The session's hook does the same.
        r.session.candidatesDidChange?()
        T.expectEqual(r.session.count(of: .refreshCandidates), 2)
    }
}
