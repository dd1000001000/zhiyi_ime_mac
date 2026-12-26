// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// 混输: its line in the text and in the window, the keys that start one, the text around the caret,
// the menu and the menu bar.

import Foundation

private func mixedStatus(english: Bool = false, traditional: Bool = false) -> ImeStatus {
    var status = ImeStatus()
    status.mixedTyping = true
    status.mixedReady = true
    status.mixedEnglish = english
    status.traditional = traditional
    return status
}

/// The answer of a key with a line open: `text` its words, `keys` the letters of the group typed.
private func line(_ text: String, keys: String = "", candidates: [String] = [], commit: String = "",
                  revision: UInt64 = 1) -> KeyOutput {
    var out = Out.composing(text, commit: commit, candidates: candidates, revision: revision,
                            ime: mixedStatus())
    var view = CandidateMixedView()
    view.open = true
    view.candidateRevision = revision
    view.text = text
    view.keys = keys
    out.mixed = view
    return out
}

private let keypad1: UInt16 = 83

@MainActor
private func mixedRig(_ world: World = World(), text: String = "", ime: ImeStatus = mixedStatus()) -> Rig {
    let rig = Rig(world: world, text: text, onNewSession: { $0.imeStatus = ime })
    rig.initialStatus = ime
    rig.activate()
    return rig
}

@MainActor
func registerMixedTests() {
    typealias T = TestKit

    T.test("mixed: the window has the line with and without candidates, and no preedit of its own") {
        let r = mixedRig()
        r.answerKeyDowns([line("我w", keys: "wow")])
        r.key(KC.w)
        T.expectEqual(r.client.markedString, "我w")
        T.expect(r.window.isVisible, "shown without candidates")
        T.expectEqual(r.window.lastContent?.mixed?.text, "我w")
        T.expectNil(r.window.lastContent?.preedit)
        r.answerKeyDowns([line("我们", candidates: ["我们", "我门"], revision: 2)])
        r.key(KC.tab)
        T.expectEqual(r.window.lastContent?.page.items.map(\.text), ["我们", "我门"])
        T.expect(r.window.lastContent?.mixed != nil)
    }

    T.test("mixed: the window stays where compositionOnly and preview would change it") {
        for type in ["preview", "composition", "window"] {
            var out = line("你好world")
            out.compositionOnly = true
            let shown = MarkedTextBuilder.present(out, preeditType: type)
            T.expectEqual(shown.marked.text, "你好world", type)
            T.expect(shown.window?.mixed != nil, type)
        }
        var closed = line("你好")
        closed.mixed = nil
        closed.compositionOnly = true
        T.expect(MarkedTextBuilder.present(closed, preeditType: "composition").window?.mixed == nil)
    }

    T.test("mixed: the old line is committed before the new one is marked") {
        let r = mixedRig()
        r.answerKeyDowns([line("你好"), line("w", commit: "你好，", revision: 2)])
        r.key(KC.n)
        let mark = r.log.mark()
        r.key(KC.w)
        T.expectEqual(r.client.stableString, "你好，")
        T.expectEqual(r.client.markedString, "w")
        let insert = r.log.firstIndex(from: mark) { $0.isInsert } ?? -1
        let marked = r.log.firstIndex(from: mark) { $0.isSetMarked } ?? -1
        T.expect(insert >= 0 && insert < marked)
    }

    T.test("mixed: a refresh changes the line, and may commit its first part") {
        let r = mixedRig()
        r.answerKeyDowns([line("women", keys: "women")])
        r.key(KC.w)
        r.session.responder = { $0 == .refreshCandidates ? line("jintian", commit: "我们", revision: 2) : nil }
        r.session.candidatesDidChange?()
        T.expectEqual(r.client.stableString, "我们")
        T.expectEqual(r.client.markedString, "jintian")
        T.expectEqual(r.window.lastContent?.mixed?.text, "jintian")
    }

    T.test("mixed: a click on a word goes with the revision shown") {
        let r = mixedRig()
        r.answerKeyDowns([line("我们", candidates: ["我们", "我门"], revision: 7)])
        r.key(KC.tab)
        r.window.userClicksCandidate(1)
        T.expect(r.session.has(.selectCandidate(1, 7)))
    }

    T.test("mixed: the keypad's digits have their own codes and start a line") {
        T.expect(InputAdapter.startsTextInput(virtualKey: 0x61, modifiers: [], mixed: true))
        T.expect(!InputAdapter.startsTextInput(virtualKey: 0x61, modifiers: []))
        T.expect(!InputAdapter.startsTextInput(virtualKey: 0x61, modifiers: .control, mixed: true))
        let r = mixedRig()
        r.key(keypad1, .numericPad)
        T.expectEqual(r.session.keyDowns.last?.virtualKey, 0x61)
        r.key(KC.digit1)
        T.expectEqual(r.session.keyDowns.last?.virtualKey, 0x31)
    }

    T.test("mixed: Tab and Shift combinations go to the engine as they are") {
        let r = mixedRig()
        r.answerKeyDowns([line("women")])
        r.key(KC.w)
        for (code, virtualKey) in [(KC.tab, VK.tab), (KC.returnKey, VK.returnKey), (KC.delete, VK.back)] {
            r.answerKeyDowns([line("women")])
            T.expect(r.key(code, Flags.shiftDown))
            T.expectEqual(r.session.keyDowns.last?.virtualKey, virtualKey)
            T.expect(r.session.keyDowns.last?.modifiers.contains(.shift) == true)
        }
        // Option and an arrow is not turned into the pinyin's Control and an arrow.
        r.key(KC.left, Flags.optionDown)
        T.expectEqual(r.session.keyDowns.last?.modifiers, .alt)
    }

    T.test("mixed: a long line is marked whole") {
        let long = String(repeating: "很长的一句话and more ", count: 20)
        let r = mixedRig()
        r.answerKeyDowns([line(long)])
        r.key(KC.w)
        T.expectEqual(r.client.markedString, long)
        T.expectEqual(r.window.lastContent?.mixed?.text, long)
    }

    T.test("mixed: leaving the field keeps the line, a password field drops it") {
        let r = mixedRig()
        r.answerKeyDowns([line("我们")])
        r.key(KC.w)
        r.deactivate()
        T.expectEqual(r.client.stableString, "我们")
        T.expect(!r.window.isVisible)
        let other = mixedRig()
        other.answerKeyDowns([line("我们")])
        other.key(KC.w)
        other.client.isSecureInputActive = true
        T.expect(!other.key(KC.a))
        T.expectEqual(other.client.string, "")
    }

    T.test("mixed: text is read before and after the caret by its own numbers") {
        let world = World()
        world.settings.contextReadUnits = 0
        world.settings.mixedContextReadUnits = 4
        world.settings.mixedAfterCaretUnits = 3
        let r = mixedRig(world, text: "一二三四五六七八")
        r.client.userSelects(NSRange(location: 4, length: 1))
        r.key(KC.w)
        T.expect(r.session.has(.setContext("一二三四", textRead: true, newInputBox: false)))
        T.expect(r.session.has(.setTextAfterCaret("六七八")), "behind the selection")
        // Not mixed: nothing of it.
        let plain = Rig(world: world, label: "B", text: "一二三四")
        plain.activate()
        plain.key(KC.w)
        T.expectEqual(plain.client.totalTextReads, 0)
    }

    T.test("mixed: a text after the caret is taken back where there is none") {
        let world = World()
        world.settings.mixedContextReadUnits = 4
        world.settings.mixedAfterCaretUnits = 4
        let r = mixedRig(world, text: "前后")
        r.client.userSelects(NSRange(location: 1, length: 0))
        r.key(KC.w)
        T.expect(r.session.has(.setTextAfterCaret("后")))
        r.session.forgetCalls()
        r.client.userSelects(NSRange(location: 2, length: 0))
        r.key(KC.w)
        r.key(KC.w)
        T.expect(!r.session.has(.setTextAfterCaret("后")))
        T.expect(r.session.count(of: .setTextAfterCaret("")) <= 1)
    }

    T.test("mixed: no text after the caret from a terminal, a password field or a broken pair") {
        let log = CallLog()
        let client = FakeTextClient(log: log, text: "a😀b\u{FFFC}c")
        client.userSelects(NSRange(location: 1, length: 0))
        T.expectEqual(ContextReader.readAfter(from: client, maximum: 1), "", "half of a pair")
        T.expectEqual(ContextReader.readAfter(from: client, maximum: 2), "😀")
        T.expectEqual(ContextReader.readAfter(from: client, maximum: 50), "😀bc")
        client.isSecureInputActive = true
        T.expectEqual(ContextReader.readAfter(from: client, maximum: 50), "")
        client.isSecureInputActive = false
        let reads = client.totalTextReads
        client.bundleIdentifier = "com.apple.Terminal"
        T.expectEqual(ContextReader.readAfter(from: client, maximum: 50), "")
        T.expectEqual(client.totalTextReads, reads)
    }

    T.test("mixed: the character before the caret goes with every key that may start a line") {
        let world = World()
        world.settings.mixedCaretBeforeWanted = true
        let r = mixedRig(world, text: "字")
        r.key(KC.digit3)
        T.expect(r.session.keyDowns.last?.caret != CaretText())
        r.key(KC.left)
        T.expectEqual(r.session.keyDowns.last?.caret, CaretText())
    }

    T.test("mixed: the menu switches to it and ticks it") {
        let r = Rig()
        r.activate()
        r.menu(.mixedTyping)
        T.expect(r.session.has(.setLanguage(.mixedTyping)))
        T.expectEqual(r.adapter.lastImeStatus?.language, .mixedTyping)
        T.expect(MenuCommand.mixedTyping.isChecked(in: mixedStatus()))
        T.expect(!MenuCommand.chinese.isChecked(in: mixedStatus()))
        T.expect(!MenuCommand.traditional.isChecked(in: mixedStatus(traditional: true)))
    }

    T.test("mixed: the menu bar shows 混, and 英 or 繁 with a line for one script") {
        for (status, title, lined) in [(mixedStatus(), "混", false), (mixedStatus(english: true), "英", true),
                                       (mixedStatus(traditional: true), "繁", true)] {
            let bar = MenuBarRig()
            bar.engine.shared = status
            bar.button.refresh()
            T.expectEqual(bar.item.title, title)
            T.expectEqual(bar.item.lined, lined, title)
        }
        var capital = mixedStatus(english: true)
        capital.capsLock = true
        T.expectEqual(MenuBarIndicator.languageTitle(mixedStatus()), "混")
        T.expectEqual(MenuBarIndicator.stateText(capital), "混·英")
        T.expectEqual(MenuBarIndicator.stateText(ImeStatus()), "中")
    }

    T.test("mixed: the next language commits an open line") {
        let r = mixedRig()
        r.answerKeyDowns([line("我们")])
        r.key(KC.w)
        r.adapter.toggleChineseFromMenuBar()
        T.expect(r.session.has(.setLanguage(.next)))
        T.expect(!r.session.has(.toggleChinese))
        T.expectEqual(r.client.stableString, "我们")
        T.expect(!r.window.isVisible)
    }

    T.test("mixed: settings") {
        func parsed(_ json: String) -> AppSettings { AppSettings(runtimeJSON: json, uiLanguageIsChinese: false) }
        T.expect(parsed("{}").adapter.mixedCaretBeforeWanted, "on unless switched off")
        T.expect(!parsed("{\"methods\":{\"mixed\":{\"space\":false}}}").adapter.mixedCaretBeforeWanted)
        T.expectEqual(parsed("{\"ui\":{\"language\":\"zh-TW\"}}").uiTable, "zh-TW")
        for (setting, system, table) in [("auto", "zh-Hant-HK", "zh-TW"), ("auto", "zh-Hans-CN", "zh-CN"),
                                         ("auto", "fr-FR", "en-US"), ("en-US", "zh-Hans", "en-US"),
                                         ("zh-CN", "en-US", "zh-CN")] {
            T.expectEqual(uiTableName(setting: setting, system: system), table, setting + system)
        }
    }
}
