// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The life of the adapter and its session: activation, deactivation, commitComposition,
// cancelComposition, close, invalidSession retry, no engine.

import CoreGraphics
import Foundation

@MainActor
func registerSessionTests() {
    typealias T = TestKit

    // MARK: Activation

    T.test("activate: claims the registry, makes the session, focusIn, resets placement, registers the window") {
        let rig = ScenarioRig(activate: false)
        let mark = rig.trace.count
        rig.adapter.activate(client: rig.client)
        T.expectEqual(rig.sessions.makeCount, 1)
        T.expect(rig.registry.active === rig.adapter)
        T.expect(rig.trace.calls(since: mark).contains(.focusIn))
        T.expect(rig.trace.since(mark).contains(.windowResetPlacement))
        T.expect(rig.window.handlerOwner === rig.adapter, "the window sends its clicks to this adapter")
        T.expectEqual(rig.trace.keys(since: mark), [], "no key at activation when no modifier is down")
        T.expect(rig.adapter.session != nil)
    }

    T.test("activate: twice makes one session") {
        let rig = ScenarioRig()
        rig.adapter.activate(client: rig.client)
        T.expectEqual(rig.sessions.makeCount, 1)
    }

    T.test("activate: an application that never activates still works: the first key binds everything") {
        let rig = ScenarioRig(activate: false)
        let mark = rig.trace.count
        rig.key(KC.n)
        T.expectEqual(rig.sessions.makeCount, 1)
        T.expectEqual(rig.trace.keys(since: mark).count, 2)
        T.expect(rig.registry.active === rig.adapter)
        T.expect(rig.window.handlerOwner === rig.adapter)
    }

    T.test("activate: the engine is not running: keys pass and nothing breaks; it recovers") {
        let rig = ScenarioRig(activate: false)
        rig.sessions.available = false
        rig.adapter.activate(client: rig.client)
        T.expect(!rig.key(KC.n))
        T.expect(!rig.key(KC.space))
        T.expect(!rig.modifier(KC.leftShift, FL.leftShiftDown))
        T.expectEqual(rig.sessions.makeCount, 0)
        T.expect(!rig.adapter.isComposing)
        T.expect(!rig.window.isVisible)
        T.expectEqual(rig.client.text, "")
        T.expectEqual(rig.indicator.texts, ["知意未能启动"], "said once by the caret, not at every key")
        rig.sessions.available = true
        rig.sessions.pendingKeyScript = [Reply.composing("n", candidates: ["你"])]
        T.expect(rig.key(KC.n), "the engine is there now")
        T.expectEqual(rig.client.markedString, "n")
    }

    // MARK: Ending a composition from outside

    T.test("commitComposition: the engine commits what was typed, in place of the marked text") {
        let rig = ScenarioRig()
        rig.type(KC.n, answer: Reply.composing("ni'hao", candidates: ["你好"]))
        let mark = rig.trace.count
        rig.adapter.commitComposition(client: rig.client)
        T.expect(rig.trace.calls(since: mark).contains(.commit))
        T.expectEqual(rig.trace.insertedTexts(since: mark), ["nihao"])
        T.expectEqual(rig.client.text, "nihao")
        T.expectEqual(rig.client.markedRange().location, NSNotFound)
        T.expect(!rig.window.isVisible)
        T.expect(!rig.adapter.isComposing)
    }

    T.test("commitComposition: the engine answers no text: the marked text is cleared") {
        let rig = ScenarioRig()
        rig.startComposition("ni")
        rig.session.commitAnswer = Reply.closed(eaten: false)
        let mark = rig.trace.count
        rig.adapter.commitComposition(client: rig.client)
        T.expectEqual(rig.client.text, "")
        T.expect(rig.trace.since(mark).contains { EventTrace.isUnmark($0) })
        T.expect(!rig.adapter.isComposing)
        T.expect(!rig.window.isVisible)
    }

    T.test("commitComposition: with nothing composing it does nothing but hide the window") {
        let rig = ScenarioRig(text: "abc")
        let mark = rig.trace.count
        rig.adapter.commitComposition(client: rig.client)
        T.expect(!rig.trace.calls(since: mark).contains(.commit))
        T.expectEqual(rig.trace.insertedTexts(since: mark), [])
        T.expect(rig.trace.since(mark).contains { EventTrace.isWindowHide($0) })
        T.expectEqual(rig.client.text, "abc")
    }

    T.test("cancelComposition: clear without commit, marked text removed, window hidden") {
        let rig = ScenarioRig()
        rig.startComposition("ni")
        let mark = rig.trace.count
        rig.adapter.cancelComposition(client: rig.client)
        let calls = rig.trace.calls(since: mark)
        T.expect(calls.contains(.clear))
        T.expect(!calls.contains(.commit))
        T.expectEqual(rig.client.text, "")
        T.expectEqual(rig.client.markedRange().location, NSNotFound)
        T.expect(!rig.window.isVisible)
        T.expect(!rig.adapter.isComposing)
    }

    T.test("deactivate: commits as typed, then focusOut, hides, releases the registry and the window") {
        let rig = ScenarioRig()
        rig.type(KC.n, answer: Reply.composing("ni'hao", candidates: ["你好"]))
        let mark = rig.trace.count
        rig.adapter.deactivate(client: rig.client)
        let events = rig.trace.since(mark)
        let commit = events.firstIndex { EventTrace.isCall($0, .commit) }
        let focusOut = events.firstIndex { EventTrace.isCall($0, .focusOut) }
        T.expect(commit != nil && focusOut != nil, "\(events)")
        if let commit, let focusOut { T.expect(commit < focusOut, "commit before focusOut") }
        T.expectEqual(rig.client.text, "nihao")
        T.expect(!rig.window.isVisible)
        T.expect(rig.trace.since(mark).contains(.indicatorHide))
        T.expect(rig.registry.active == nil)
        T.expect(!rig.window.hasHandlers, "the window no longer sends clicks here")
        T.expect(!rig.adapter.isComposing)
    }

    T.test("deactivate: with nothing composing: focusOut and no commit") {
        let rig = ScenarioRig()
        let mark = rig.trace.count
        rig.adapter.deactivate(client: rig.client)
        let calls = rig.trace.calls(since: mark)
        T.expect(calls.contains(.focusOut))
        T.expect(!calls.contains(.commit))
        T.expect(rig.registry.active == nil)
    }

    T.test("close: ends the composition and the session, releases everything") {
        let rig = ScenarioRig()
        rig.startComposition("ni")
        let session = rig.session
        rig.adapter.close()
        T.expect(session.ended, "the engine session is ended")
        T.expect(rig.registry.active == nil)
        T.expect(!rig.window.hasHandlers)
        T.expect(!rig.window.isVisible)
        T.expectEqual(rig.client.markedRange().location, NSNotFound, "no marked text left in the field")
        T.expect(!rig.adapter.isComposing)
    }

    T.test("close: an adapter that was never used closes quietly") {
        let rig = ScenarioRig(activate: false)
        rig.adapter.close()
        T.expectEqual(rig.sessions.makeCount, 0)
        T.expect(rig.registry.active == nil)
    }

    T.test("activate: the failure to start is said in English with an English interface") {
        let rig = ScenarioRig(activate: false)
        rig.settings.uiLanguageIsChinese = false
        rig.sessions.available = false
        rig.adapter.activate(client: rig.client)
        rig.key(KC.a)
        T.expectEqual(rig.indicator.texts, ["Zhiyi failed to start"])
    }

    // MARK: The engine's own notification

    T.test("candidatesDidChange: the adapter takes the better page of the engine") {
        let rig = ScenarioRig()
        rig.startComposition("ni", candidates: ["你"], revision: 1)
        guard let notify = rig.session.candidatesDidChange else { return T.fail("the adapter registers no callback") }
        rig.session.refreshAnswer = Reply.composing("ni", candidates: ["你", "尼", "泥"], revision: 2)
        let mark = rig.trace.count
        notify()
        T.expect(rig.trace.calls(since: mark).contains(.refresh))
        T.expectEqual(rig.window.lastContent?.page.items.map(\.text), ["你", "尼", "泥"])
        rig.window.userClicksCandidate(1)
        T.expect(rig.trace.calls(since: mark).contains(.select(index: 1, revision: 2)))
    }

    T.test("candidatesDidChange: nothing to refresh when nothing is open or awaited") {
        // A refresh is also taken while next words are awaited after a commit
        // (NextWordsTests.swift); with nothing composed or committed, none is, next words on or not.
        for showsNextWords in [false, true] {
            let rig = ScenarioRig()
            rig.settings.showsNextWords = showsNextWords
            let mark = rig.trace.count
            rig.session.candidatesDidChange?()
            T.expect(!rig.trace.calls(since: mark).contains(.refresh))
            T.expect(!rig.window.isVisible)
            // A key that commits nothing awaits nothing either.
            rig.type(KC.returnKey, answer: Reply.passThrough())
            rig.session.candidatesDidChange?()
            T.expect(!rig.trace.calls(since: mark).contains(.refresh))
        }
    }

    // MARK: invalidSession

    T.test("invalid session: a fresh session gets the key, once, and the old marked text goes") {
        let rig = ScenarioRig(text: "", caret: 0)
        rig.startComposition("ni")
        let old = rig.session
        old.keyScript = [Reply.invalid()]
        rig.sessions.configure = { $0.keyScript = [Reply.composing("a", candidates: ["啊"])] }
        let mark = rig.trace.count
        T.expect(rig.key(KC.a), "the new session's answer is eaten")
        T.expectEqual(rig.sessions.makeCount, 2)
        let fresh = rig.session
        T.expect(fresh !== old)
        let keys = rig.trace.keys(of: fresh.sessionID, since: mark)
        T.expect(keys.contains { $0.virtualKey == vkLetter("A") && !$0.isKeyUp }, "key down resent: \(keys)")
        T.expectEqual(keys.filter { !$0.isKeyUp }.count, 1, "once")
        T.expectEqual(keys.last?.wasComposing, false, "the new session has no composition")
        T.expectEqual(keys.last?.candidateWindowVisible, false, "the window was hidden before the retry")
        T.expectEqual(rig.client.markedString, "a")
        T.expectEqual(rig.client.text, "a", "the marked text of the dead session was removed")
        T.expect(rig.adapter.isComposing)
        T.expect(rig.window.isVisible)
    }

    T.test("invalid session: the key up already failed: the key down still reaches a live session") {
        let rig = ScenarioRig()
        rig.session.invalid = true
        rig.sessions.configure = { $0.keyScript = [Reply.composing("n", candidates: ["你"])] }
        T.expect(rig.key(KC.n))
        T.expect(rig.sessions.makeCount >= 2)
        let fresh = rig.session
        T.expect(!fresh.invalid)
        T.expect(rig.trace.keys(of: fresh.sessionID).contains { !$0.isKeyUp && $0.virtualKey == vkLetter("N") })
        T.expectEqual(rig.client.markedString, "n")
    }

    T.test("invalid session: a second failure is final: no third session, key passes") {
        let rig = ScenarioRig()
        rig.session.invalid = true
        rig.sessions.configure = { $0.invalid = true }
        T.expect(!rig.key(KC.n))
        T.expect(rig.sessions.makeCount <= 3, "bounded: \(rig.sessions.makeCount)")
        let made = rig.sessions.makeCount
        T.expect(!rig.key(KC.i))
        T.expect(rig.sessions.makeCount <= made + 2, "each key makes at most one new session")
        T.expect(!rig.adapter.isComposing)
        T.expectEqual(rig.client.text, "")
    }

    T.test("invalid session: the factory has no engine for the retry: the key passes") {
        let rig = ScenarioRig()
        rig.session.invalid = true
        rig.sessions.available = false
        T.expect(!rig.key(KC.n))
        T.expect(!rig.adapter.isComposing)
    }

    // MARK: The input target (privacy.collect_input)

    T.test("input target: told to the engine at activation only when the setting is on") {
        let off = ScenarioRig(activate: false)
        off.adapter.activate(client: off.client)
        T.expect(!off.trace.calls().contains { if case .setInputTarget = $0 { return true } else { return false } })

        let on = ScenarioRig(activate: false)
        on.settings.reportsInputTarget = true
        on.adapter.activate(client: on.client)
        T.expect(on.trace.calls().contains(.setInputTarget(app: "com.example.Editor", windowTitle: "")))
    }
}
