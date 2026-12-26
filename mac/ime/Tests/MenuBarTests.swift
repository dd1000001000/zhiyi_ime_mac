// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The 中 / 英 button of the menu bar (Adapter/MenuBarIndicator.swift), against the Windows language
// bar button: there only while the input method is selected, the icon and tooltip, the two clicks,
// and that it follows every way the states change.

import Foundation

@MainActor
func registerMenuBarTests() {
    typealias T = TestKit

    func english() -> ImeStatus {
        var status = ImeStatus()
        status.chineseMode = false
        return status
    }

    T.test("menu bar: there only while the input method is the selected one") {
        let bar = MenuBarRig()
        bar.source.isSelected = false
        bar.button.refresh()
        T.expect(!bar.item.isShown && !bar.isPolling, "another input source: nothing")
        T.expectEqual(bar.engine.statusReads, 0, "and nothing is asked")
        bar.source.select(true)  // the system's notice alone: no activation
        T.expect(bar.item.isShown && bar.isPolling)
        T.expectEqual(bar.item.title, "中")
        bar.source.select(false)
        T.expect(!bar.item.isShown && !bar.isPolling)
        T.expectEqual(bar.engine.endCount, 1, "nothing of the engine is held while hidden")
        bar.source.select(true)
        T.expect(bar.item.isShown)
    }

    T.test("menu bar: a notice that never came is made up for while shown") {
        let bar = MenuBarRig()
        bar.button.refresh()
        bar.source.isSelected = false
        bar.tick()
        T.expect(!bar.item.isShown && !bar.isPolling)
    }

    T.test("menu bar: going from one application to another leaves it where it is") {
        let bar = MenuBarRig()
        let a = bar.inputBox(label: "A")
        let b = bar.inputBox(label: "B")
        bar.button.refresh()
        a.activate()
        a.deactivate()
        bar.runPending()
        b.activate()
        bar.runPending()
        bar.tick()
        T.expect(bar.item.isShown)
        T.expectEqual(bar.item.hideCount, 0)
        T.expectEqual(bar.item.showCount, 1, "and it is not drawn again")
    }

    T.test("menu bar: caps, else Chinese, else English, with the tooltip of all the states") {
        let bar = MenuBarRig()
        bar.button.refresh()
        T.expectEqual(bar.item.title, "中")
        T.expectEqual(bar.item.tooltip, "知意 - " + bar.engine.summary())
        bar.engine.shared = english()
        bar.tick()
        T.expectEqual(bar.item.title, "英")
        bar.capsLock = true
        bar.tick()
        T.expectEqual(bar.item.title, "A")
        bar.engine.shared?.chineseMode = true  // Caps Lock goes first, as on Windows
        bar.tick()
        T.expectEqual(bar.item.title, "A")
        // A state with the same icon (another program, a settings change): the tooltip follows.
        bar.capsLock = false
        bar.tick()
        bar.engine.shared?.fullShape = true
        bar.tick()
        T.expectEqual(bar.item.title, "中")
        T.expectEqual(bar.item.tooltip, "知意 - " + bar.engine.summary())
        bar.engine.uiLanguageIsChinese = false
        bar.tick()
        T.expectEqual(bar.item.tooltip, "Zhiyi - " + bar.engine.summary())
        let shown = bar.item.showCount
        bar.tick()
        bar.tick()
        T.expectEqual(bar.item.showCount, shown, "unchanged: the item is left alone")
    }

    T.test("menu bar: Caps Lock with no input box is told to the engine") {
        let bar = MenuBarRig()
        bar.button.refresh()
        bar.capsLock = true
        bar.tick()
        T.expectEqual(bar.engine.synced, [true])
        T.expectEqual(bar.item.title, "A")
        bar.tick()
        T.expectEqual(bar.engine.synced, [true], "once")
        bar.capsLock = false
        bar.tick()
        T.expectEqual(bar.engine.synced, [true, false])
        T.expectEqual(bar.item.title, "中")
    }

    T.test("menu bar: while a composition is open the Caps Lock key reaches the engine first") {
        let bar = MenuBarRig()
        let r = bar.inputBox()
        r.startComposition("ni")
        bar.capsLock = true
        bar.button.refresh()
        T.expectEqual(bar.engine.synced, [], "what Caps Lock does to the letters is the key's")
        T.expectEqual(bar.item.title, "中")
    }

    T.test("menu bar: a key that changes nothing asks nothing; one that switches is shown after it") {
        let bar = MenuBarRig()
        let r = bar.inputBox()
        r.activate()
        bar.button.refresh()
        bar.runPending()
        r.key(KC.a)
        r.key(KC.a)
        T.expectEqual(bar.pending.count, 0)
        let reads = bar.engine.statusReads
        let shown = bar.item.showCount
        r.answerKeyDowns([Out.idle(eaten: true, ime: english())])
        bar.engine.shared = english()
        r.key(KC.a)
        T.expectEqual(bar.engine.statusReads, reads, "nothing is done inside the key")
        T.expectEqual(bar.item.showCount, shown)
        T.expectEqual(bar.pending.count, 1, "put off once")
        bar.runPending()
        T.expectEqual(bar.item.title, "英")
    }

    T.test("menu bar: a left click is the language key: the next language, what is typed is committed") {
        let bar = MenuBarRig()
        let r = bar.inputBox()
        r.startComposition("ni")
        bar.button.refresh()
        let calls = r.session.calls.count
        bar.item.clicked?(.toggle)
        T.expectEqual(Array(r.session.calls.dropFirst(calls)), [.setLanguage(.next)],
                      "the Windows button's SET_LANGUAGE and nothing else")
        T.expectNil(r.client.markedString)
        T.expectEqual(r.client.insertedTexts, ["ni"])
        T.expect(!r.adapter.isComposing && !r.window.isVisible)
        T.expectEqual(r.adapter.lastImeStatus?.chineseMode, false)
        T.expectEqual(bar.detached.count, 0)
    }

    // Changed with the fix of the Windows defect (owner: known defects are fixed on the Mac): the
    // Windows button leaves the next words, and a later digit picks one of them.
    T.test("menu bar: a left click closes next words, as every switch of the mode does") {
        let world = World()
        world.settings.showsNextWords = true
        let bar = MenuBarRig(world: world)
        let r = bar.inputBox()
        r.startComposition("ni")
        r.answerKeyDowns([Out.commit("你")])
        r.key(KC.space)
        var words = Out.composing("", candidates: ["好", "们"], revision: 2)
        words.composing = false
        words.predicting = true
        let shown = words
        r.session.responder = { call in call == .refreshCandidates ? shown : nil }
        r.session.candidatesDidChange?()
        r.session.responder = nil
        T.expect(r.adapter.isPredicting, "setup: next words shown")
        bar.item.clicked?(.toggle)
        T.expect(!r.adapter.isPredicting && !r.window.isVisible)
        T.expectEqual(r.session.count(of: .clearComposition), 1)
        T.expect(r.session.has(.setLanguage(.next)))
    }

    T.test("menu bar: a left click with no input box switches through a session of its own") {
        let bar = MenuBarRig()
        bar.button.refresh()
        bar.item.clicked?(.toggle)
        T.expectEqual(bar.detached.count, 1)
        T.expectEqual(bar.detached.first?.session.calls, [.setLanguage(.next), .end])
    }

    T.test("menu bar: a left click in a password field puts nothing there") {
        let bar = MenuBarRig()
        let r = bar.inputBox()
        r.startComposition("ni")
        r.client.isSecureInputActive = true
        bar.button.refresh()
        bar.item.clicked?(.toggle)
        T.expectEqual(r.client.insertedTexts, [])
        T.expect(!r.adapter.isComposing && !r.window.isVisible)
        T.expect(r.session.has(.setLanguage(.next)))
    }

    T.test("menu bar: a session the engine forgot is made again at a click") {
        let bar = MenuBarRig()
        let r = bar.inputBox()
        r.activate()
        bar.button.refresh()
        r.session.isDead = true
        bar.item.clicked?(.toggle)
        T.expectEqual(r.sessions.count, 2)
        T.expect(r.session.has(.setLanguage(.next)))
    }

    T.test("menu bar: right or Control click opens the menu, any other click toggles") {
        T.expectEqual(MenuBarClick.of(rightButton: false, controlKey: false), .toggle)
        T.expectEqual(MenuBarClick.of(rightButton: true, controlKey: false), .menu)
        T.expectEqual(MenuBarClick.of(rightButton: false, controlKey: true), .menu)
        let bar = MenuBarRig()
        bar.button.refresh()
        bar.item.clicked?(.menu)
        T.expectEqual(bar.item.menus, [bar.engine.entries], "the engine's own list")
        T.expectEqual(bar.detached.count, 0, "closed without a choice")
        T.expectEqual(bar.appCommands, [])
    }

    T.test("menu bar: a choice does what it does in the input method's menu") {
        let bar = MenuBarRig()
        let r = bar.inputBox()
        r.startComposition("ni")
        bar.button.refresh()
        bar.item.pick = .english
        bar.item.clicked?(.menu)
        // Windows 1.9.0: the language items send SET_LANGUAGE.
        T.expect(r.session.has(.setLanguage(.english)), "中文 / 英文 commit, like a switch key")
        T.expectEqual(r.client.insertedTexts, ["ni"])
        bar.item.pick = .fullShape
        bar.item.clicked?(.menu)
        T.expect(r.session.has(.toggleFullShape))
        bar.item.pick = .wubi
        bar.item.clicked?(.menu)
        T.expect(r.session.has(.switchInputMode(.wubi)))
        T.expectEqual(bar.detached.count, 0)
        T.expectEqual(bar.appCommands, [])
    }

    T.test("menu bar: a choice with no input box, and Settings, About and Exit") {
        let bar = MenuBarRig()
        bar.button.refresh()
        bar.item.pick = .englishPunct
        bar.item.clicked?(.menu)
        T.expectEqual(bar.detached.first?.session.calls, [.status, .togglePunctuation, .end])
        for command in [MenuCommand.settings, .about, .exit] {
            bar.item.pick = command
            bar.item.clicked?(.menu)
        }
        T.expectEqual(bar.appCommands, [.settings, .about, .exit])
        T.expectEqual(bar.detached.count, 1, "the application's commands need no session")
    }

    T.test("menu bar: no engine, no state that could be stale") {
        let bar = MenuBarRig()
        bar.engine.shared = nil
        bar.button.refresh()
        T.expectEqual(bar.item.title, MenuBarIndicator.unavailableTitle)
        T.expectEqual(bar.item.tooltip, "知意 - 引擎未运行")
        bar.item.clicked?(.toggle)
        T.expectEqual(bar.detached.count, 0, "nothing to switch")
        bar.item.clicked?(.menu)
        T.expectEqual(bar.item.menus.last?.map(\.tag), [MenuCommand.about.rawValue, MenuCommand.exit.rawValue])
        bar.engine.shared = ImeStatus()  // a later start worked
        bar.tick()
        T.expectEqual(bar.item.title, "中")
        bar.engine.shared = nil  // lost while running
        bar.tick()
        T.expectEqual(bar.item.title, MenuBarIndicator.unavailableTitle)
    }

    T.test("menu bar: a click that arrives after another source was selected does nothing") {
        let bar = MenuBarRig()
        bar.button.refresh()
        bar.source.isSelected = false
        bar.item.clicked?(.toggle)
        T.expect(!bar.item.isShown)
        T.expectEqual(bar.detached.count, 0)
    }

    T.test("menu bar: nothing is looked at while the screen sleeps or another user has it") {
        let bar = MenuBarRig()
        bar.button.refresh()
        bar.button.screenDidChange(.asleep)
        T.expect(!bar.isPolling)
        bar.button.screenDidChange(.switchedOut)
        bar.button.screenDidChange(.awake)
        T.expect(!bar.isPolling, "still another user")
        bar.engine.shared = english()
        bar.button.screenDidChange(.switchedIn)
        T.expect(bar.isPolling)
        T.expectEqual(bar.item.title, "英", "looked at again at once")
        let shown = bar.item.showCount
        bar.button.screenDidChange(.displaysChanged)
        T.expectEqual(bar.item.showCount, shown + 1, "drawn again")
        // The source changed while away.
        bar.button.screenDidChange(.switchedOut)
        bar.source.isSelected = false
        bar.button.screenDidChange(.switchedIn)
        T.expect(!bar.item.isShown)
    }

    T.test("menu bar: a change of the displays does not leave an item of another input source") {
        let bar = MenuBarRig()
        bar.button.refresh()
        bar.source.isSelected = false  // no notice yet
        bar.button.screenDidChange(.displaysChanged)
        T.expect(!bar.item.isShown && !bar.isPolling)
    }

    T.test("menu bar: a choice made over a password field puts nothing there") {
        let bar = MenuBarRig()
        let r = bar.inputBox()
        r.startComposition("ni")
        r.client.isSecureInputActive = true
        bar.button.refresh()
        bar.item.pick = .english
        bar.item.clicked?(.menu)
        T.expectEqual(r.client.insertedTexts, [])
        T.expect(!r.adapter.isComposing && !r.window.isVisible)
    }

    T.test("menu bar: gone after quit, whatever arrives later") {
        let bar = MenuBarRig()
        bar.button.refresh()
        bar.button.stateMayHaveChanged()
        let notice = bar.source.changed
        let click = bar.item.clicked
        bar.button.stop()
        bar.button.stop()
        T.expect(bar.item.isRemoved && !bar.item.isShown && !bar.isPolling)
        T.expect(bar.source.isStopped)
        let shown = bar.item.showCount
        bar.runPending()
        notice?()
        click?(.toggle)
        bar.button.screenDidChange(.awake)
        bar.button.stateMayHaveChanged()
        T.expectEqual(bar.item.showCount, shown)
        T.expect(!bar.isPolling && bar.pending.isEmpty)
        T.expectEqual(bar.detached.count, 0)
    }
}
