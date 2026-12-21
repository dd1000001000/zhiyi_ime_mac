// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The menu commands (mirroring TextService::_handle_ime_menu_command), the state indicator, and the
// context the engine is given.

import CoreGraphics
import Foundation

@MainActor
func registerMenuTests() {
    typealias T = TestKit

    /// The calls a menu command made, without the status queries.
    func menu(_ command: MenuCommand, prepare: (FakeBridgeSession) -> Void = { _ in },
              client: Bool = true, rig: ScenarioRig? = nil) -> (calls: [SessionCall], rig: ScenarioRig) {
        let rig = rig ?? ScenarioRig()
        prepare(rig.session)
        let mark = rig.trace.count
        rig.adapter.performMenuCommand(command, client: client ? rig.client : nil)
        return (rig.trace.calls(since: mark).filter { $0 != .status }, rig)
    }

    // Windows 1.9.0 (_handle_ime_menu_command): the language items send SET_LANGUAGE.
    T.test("menu: Chinese / English / Traditional set the language only when it changes") {
        T.expectEqual(menu(.chinese).calls, [], "already Chinese")
        T.expectEqual(menu(.english).calls, [.setLanguage(.english)])
        T.expectEqual(menu(.traditional).calls, [.setLanguage(.traditional)])
        T.expectEqual(menu(.chinese, prepare: { $0.imeStatus.chineseMode = false }).calls, [.setLanguage(.simplified)])
        T.expectEqual(menu(.english, prepare: { $0.imeStatus.chineseMode = false }).calls, [])
        T.expectEqual(menu(.traditional, prepare: { $0.imeStatus.traditional = true }).calls, [],
                      "already Traditional")
        T.expectEqual(menu(.chinese, prepare: { $0.imeStatus.traditional = true }).calls,
                      [.setLanguage(.simplified)], "Traditional to Simplified")
    }

    T.test("menu: English while composing commits what was typed, into the client") {
        let rig = ScenarioRig()
        rig.startComposition("ni")
        let result = menu(.english, rig: rig)
        T.expectEqual(result.calls, [.setLanguage(.english)])
        T.expectEqual(rig.client.text, "ni")
        T.expectEqual(rig.client.markedRange().location, NSNotFound)
        T.expect(!rig.adapter.isComposing)
        T.expect(!rig.window.isVisible)
    }

    T.test("menu: a command without a client does not crash") {
        T.expectEqual(menu(.english, client: false).calls, [.setLanguage(.english)])
        T.expectEqual(menu(.wubi, client: false).calls, [.switchInputMode(.wubi)])
    }

    T.test("menu: input modes and pinyin styles") {
        T.expectEqual(menu(.pinyin, prepare: { $0.imeStatus.inputMode = .wubi }).calls,
                      [.switchInputMode(.pinyin), .setPinyinStyle(.full)])
        T.expectEqual(menu(.pinyin).calls, [.setPinyinStyle(.full)], "already pinyin: only the style")
        // Windows 1.8.3 retired the initials-only item (#79).
        T.expectEqual(menu(.shuangpin).calls, [.setPinyinStyle(.shuangpin)], "already pinyin: only the style")
        T.expectEqual(menu(.shuangpin, prepare: { $0.imeStatus.inputMode = .wubi }).calls,
                      [.switchInputMode(.pinyin), .setPinyinStyle(.shuangpin)])
        T.expectEqual(menu(.wubi).calls, [.switchInputMode(.wubi)])
        T.expectEqual(menu(.wubi, prepare: { $0.imeStatus.inputMode = .wubi }).calls, [], "already wubi")
    }

    // Windows 1.9.0: English's word completion and letters are a choice of one (two items).
    T.test("menu: English words / letters are a choice of one") {
        T.expectEqual(menu(.englishWords).calls, [], "already words")
        T.expectEqual(menu(.englishLetters).calls, [.setEnglishWords(false)])
        T.expectEqual(menu(.englishWords, prepare: { $0.imeStatus.englishWords = false }).calls,
                      [.setEnglishWords(true)])
        T.expectEqual(menu(.englishLetters, prepare: { $0.imeStatus.englishWords = false }).calls, [])
    }

    T.test("menu: Traditional's methods and tables (issue #62, #76 S11)") {
        @MainActor func traditional(_ session: FakeBridgeSession) { session.imeStatus.traditional = true }
        T.expectEqual(menu(.zhuyin, prepare: traditional).calls, [.setTraditionalMethod(.zhuyin)])
        T.expectEqual(menu(.jyutping, prepare: traditional).calls, [.setTraditionalMethod(.jyutping)])
        T.expectEqual(menu(.cangjie5, prepare: traditional).calls, [.setTraditionalTable(TableNumber.cangjie5)])
        T.expectEqual(menu(.array30, prepare: traditional).calls, [.setTraditionalTable(TableNumber.array30)])
        // Wubi is Simplified's mode, and a table of Traditional's.
        T.expectEqual(menu(.wubi, prepare: traditional).calls, [.setTraditionalTable(TableNumber.wubi)])
        T.expectEqual(menu(.wubi).calls, [.switchInputMode(.wubi)])
        // Full pinyin in Traditional: the style, which the engine takes as Traditional's method.
        T.expectEqual(menu(.pinyin, prepare: { traditional($0); $0.imeStatus.zhuyin = true }).calls,
                      [.setPinyinStyle(.full)])
    }

    T.test("menu: a Traditional method ends what is typed first") {
        let rig = ScenarioRig()
        rig.session.imeStatus.traditional = true
        rig.startComposition("ni")
        let result = menu(.zhuyin, rig: rig)
        T.expect(result.calls.contains(.setTraditionalMethod(.zhuyin)))
        T.expect(!rig.adapter.isComposing)
        T.expectEqual(rig.client.markedRange().location, NSNotFound)
    }

    T.test("menu: punctuation and shape are a choice of one: only a different choice toggles") {
        T.expectEqual(menu(.chinesePunct).calls, [], "already Chinese punctuation")
        T.expectEqual(menu(.englishPunct).calls, [.togglePunctuation])
        T.expectEqual(menu(.chinesePunct, prepare: { $0.imeStatus.chinesePunct = false }).calls, [.togglePunctuation])
        T.expectEqual(menu(.englishPunct, prepare: { $0.imeStatus.chinesePunct = false }).calls, [])
        T.expectEqual(menu(.halfShape).calls, [], "already half width")
        T.expectEqual(menu(.fullShape).calls, [.toggleFullShape])
        T.expectEqual(menu(.halfShape, prepare: { $0.imeStatus.fullShape = true }).calls, [.toggleFullShape])
        T.expectEqual(menu(.fullShape, prepare: { $0.imeStatus.fullShape = true }).calls, [])
    }

    T.test("menu: the engine's state decides, not what this adapter saw last") {
        let rig = ScenarioRig()
        rig.type(KC.a, answer: Reply.passThrough())  // the adapter has seen "half width"
        rig.session.imeStatus.fullShape = true       // another application switched it
        let result = menu(.fullShape, rig: rig)
        T.expectEqual(result.calls, [], "it is full width already")
    }

    T.test("menu: Settings, About and Exit are the app's, not the engine's") {
        for command in [MenuCommand.settings, .about, .exit] {
            let result = menu(command)
            T.expectEqual(result.calls, [], "\(command)")
        }
    }
}

@MainActor
func registerIndicatorTests() {
    typealias T = TestKit

    var english: ImeStatus {
        var status = ImeStatus()
        status.chineseMode = false
        return status
    }
    var caps: ImeStatus {
        var status = ImeStatus()
        status.capsLock = true
        return status
    }

    T.test("indicator: the first status after activation is stored without showing") {
        // The engine is in English mode from the start: every answer says so, and it is no change.
        let rig = ScenarioRig(activate: false)
        rig.sessions.configure = { $0.imeStatus = english }
        rig.adapter.activate(client: rig.client)
        rig.type(KC.a, answer: Reply.passThrough(status: english))
        rig.type(KC.a, answer: Reply.passThrough(status: english))
        T.expectEqual(rig.indicator.texts, [])
    }

    T.test("indicator: 中 / 英 / 大写 when the mode or the lock changes, nothing when it does not") {
        let rig = ScenarioRig()
        rig.type(KC.a, answer: Reply.passThrough())
        rig.type(KC.a, answer: Reply.passThrough())
        T.expectEqual(rig.indicator.texts, [], "no change")
        rig.type(KC.a, answer: Reply.passThrough(status: english))
        T.expectEqual(rig.indicator.texts, ["英"])
        rig.type(KC.a, answer: Reply.passThrough(status: english))
        T.expectEqual(rig.indicator.texts, ["英"], "still English: nothing new")
        rig.type(KC.a, answer: Reply.passThrough())
        T.expectEqual(rig.indicator.texts, ["英", "中"])
        rig.type(KC.a, answer: Reply.passThrough(status: caps))
        T.expectEqual(rig.indicator.texts, ["英", "中", "大写"])
        rig.type(KC.a, answer: Reply.passThrough())
        T.expectEqual(rig.indicator.texts, ["英", "中", "大写", "中"])
    }

    T.test("indicator: 繁 when the language changes to Traditional (issue #62)") {
        var traditional = ImeStatus()
        traditional.traditional = true
        let rig = ScenarioRig()
        rig.type(KC.a, answer: Reply.passThrough())
        rig.type(KC.a, answer: Reply.passThrough(status: traditional))
        T.expectEqual(rig.indicator.texts, ["繁"])
        rig.type(KC.a, answer: Reply.passThrough(status: english))
        rig.type(KC.a, answer: Reply.passThrough())
        T.expectEqual(rig.indicator.texts, ["繁", "英", "中"])
    }

    T.test("input mode: the system's Traditional mode asks for Traditional, once (issue #62)") {
        InputAdapter.inputModes = InputModeSwitch()
        defer { InputAdapter.inputModes = InputModeSwitch() }
        let rig = ScenarioRig()
        var mark = rig.trace.count
        rig.adapter.inputModeSelected("io.example.zhiyi.Hans", client: rig.client)
        T.expectEqual(rig.trace.calls(since: mark).filter { $0 != .status }, [],
                      "the first Simplified mode: stored only")
        mark = rig.trace.count
        rig.adapter.inputModeSelected("io.example.zhiyi.Hant", client: rig.client)
        T.expectEqual(rig.trace.calls(since: mark).filter { $0 != .status },
                      [.tickLanguage(.traditional, true), .setLanguage(.traditional)], "ticked already: asked at once")
        mark = rig.trace.count
        rig.adapter.inputModeSelected("io.example.zhiyi.Hant", client: rig.client)
        T.expectEqual(rig.trace.calls(since: mark).filter { $0 != .status }, [], "the same mode again")
        // Back to Simplified: only from Traditional; English stays English.
        mark = rig.trace.count
        rig.adapter.inputModeSelected("io.example.zhiyi.Hans", client: rig.client)
        T.expectEqual(rig.trace.calls(since: mark).filter { $0 != .status },
                      [.tickLanguage(.simplified, true), .setLanguage(.simplified)], "ticked already: asked at once")
        rig.adapter.inputModeSelected("io.example.zhiyi.Hant", client: rig.client)
        rig.session.imeStatus.chineseMode = false
        mark = rig.trace.count
        rig.adapter.inputModeSelected("io.example.zhiyi.Hans", client: rig.client)
        T.expectEqual(rig.trace.calls(since: mark).filter { $0 != .status }, [], "English stays English")
    }

    T.test("input mode: the Traditional source ticks Traditional when it is not, then enters it (issue #62)") {
        InputAdapter.inputModes = InputModeSwitch()
        defer { InputAdapter.inputModes = InputModeSwitch(); InputAdapter.pendingLanguage = nil; InputAdapter.unavailableNoticeMode = nil }
        let rig = ScenarioRig()
        rig.session.traditionalTicked = false
        rig.adapter.inputModeSelected("io.example.zhiyi.Hans", client: rig.client)
        rig.type(KC.a, answer: Reply.passThrough())  // the indicator has seen Simplified
        var mark = rig.trace.count
        rig.adapter.inputModeSelected("io.example.zhiyi.Hant", client: rig.client)
        T.expectEqual(rig.trace.calls(since: mark).filter { $0 != .status }, [.tickLanguage(.traditional, true)],
                      "not ticked: the tick is saved first, Traditional not asked for yet")
        T.expect(!rig.session.imeStatus.traditional)
        // Another settings change is applied before the tick: still waiting.
        mark = rig.trace.count
        rig.adapter.settingsDidChange()
        T.expectEqual(rig.trace.calls(since: mark).filter { $0 != .status }, [.tickLanguage(.traditional, false)])
        T.expect(!rig.session.imeStatus.traditional)
        // The writer applied the tick: Traditional now, said by the indicator.
        rig.session.applyLanguageTick()
        mark = rig.trace.count
        rig.adapter.settingsDidChange()
        T.expectEqual(rig.trace.calls(since: mark).filter { $0 != .status },
                      [.tickLanguage(.traditional, false), .setLanguage(.traditional)])
        T.expect(rig.session.imeStatus.traditional, "ticked and entered")
        T.expectEqual(rig.indicator.texts.last, "繁")
        // Done: a later settings change asks nothing more; the mode is current.
        mark = rig.trace.count
        rig.adapter.settingsDidChange()
        rig.adapter.inputModeSelected("io.example.zhiyi.Hant", client: rig.client)
        T.expectEqual(rig.trace.calls(since: mark).filter { $0 != .status }, [], "now current: the same mode again")
        // Back to the Simplified source: Simplified.
        mark = rig.trace.count
        rig.adapter.inputModeSelected("io.example.zhiyi.Hans", client: rig.client)
        T.expectEqual(rig.trace.calls(since: mark).filter { $0 != .status },
                      [.tickLanguage(.simplified, true), .setLanguage(.simplified)])
        T.expect(!rig.session.imeStatus.traditional)
    }

    T.test("input mode: a tick still waiting is dropped by a later choice or after its time (issue #62)") {
        InputAdapter.inputModes = InputModeSwitch()
        var clock = Date(timeIntervalSince1970: 1_000)
        InputAdapter.now = { clock }
        defer {
            InputAdapter.inputModes = InputModeSwitch()
            InputAdapter.pendingLanguage = nil
            InputAdapter.unavailableNoticeMode = nil
            InputAdapter.now = { Date() }
        }
        let rig = ScenarioRig()
        rig.session.traditionalTicked = false
        rig.adapter.inputModeSelected("io.example.zhiyi.Hans", client: rig.client)
        rig.adapter.inputModeSelected("io.example.zhiyi.Hant", client: rig.client)
        // Simplified chosen again before the tick is in force: Traditional is not entered.
        rig.adapter.inputModeSelected("io.example.zhiyi.Hans", client: rig.client)
        rig.session.applyLanguageTick()
        var mark = rig.trace.count
        rig.adapter.settingsDidChange()
        T.expectEqual(rig.trace.calls(since: mark).filter { $0 != .status }, [])
        T.expect(!rig.session.imeStatus.traditional)
        // A tick that comes too late is not acted on.
        rig.session.traditionalTicked = false
        InputAdapter.inputModes = InputModeSwitch()
        rig.adapter.inputModeSelected("io.example.zhiyi.Hans", client: rig.client)
        rig.adapter.inputModeSelected("io.example.zhiyi.Hant", client: rig.client)
        rig.session.applyLanguageTick()
        clock += InputAdapter.pendingLanguageLifetime + 1
        mark = rig.trace.count
        rig.adapter.settingsDidChange()
        T.expectEqual(rig.trace.calls(since: mark).filter { $0 != .status }, [])
        T.expect(!rig.session.imeStatus.traditional)
        // Chosen again: ticked now, so entered at once.
        clock += 1
        rig.adapter.inputModeSelected("io.example.zhiyi.Hant", client: rig.client)
        T.expect(rig.session.imeStatus.traditional)
    }

    T.test("input mode: the Traditional source without Traditional's data changes nothing (issue #62)") {
        InputAdapter.inputModes = InputModeSwitch()
        defer { InputAdapter.inputModes = InputModeSwitch(); InputAdapter.pendingLanguage = nil; InputAdapter.unavailableNoticeMode = nil }
        let rig = ScenarioRig()
        rig.session.traditionalTicked = false
        rig.session.traditionalDataInstalled = false
        rig.adapter.inputModeSelected("io.example.zhiyi.Hans", client: rig.client)
        var mark = rig.trace.count
        let shownBefore = rig.indicator.texts.count
        rig.adapter.inputModeSelected("io.example.zhiyi.Hant", client: rig.client)
        T.expectEqual(rig.trace.calls(since: mark).filter { $0 != .status }, [.tickLanguage(.traditional, true)],
                      "nothing is ticked, Traditional not asked for")
        T.expect(!rig.session.imeStatus.traditional && rig.session.imeStatus.chineseMode)
        T.expect(rig.session.languageTickQueued == nil)
        T.expectEqual(Array(rig.indicator.texts.dropFirst(shownBefore)), ["繁体中文数据未安装"], "a notice by the caret")
        mark = rig.trace.count
        rig.adapter.settingsDidChange()
        T.expectEqual(rig.trace.calls(since: mark).filter { $0 != .status }, [], "nothing waits")
        // Named again (each activation repeats it; still no data): asked again, still unchanged,
        // and the notice is not shown again.
        for _ in 0..<3 {
            mark = rig.trace.count
            rig.adapter.inputModeSelected("io.example.zhiyi.Hant", client: rig.client)
            T.expectEqual(rig.trace.calls(since: mark).filter { $0 != .status }, [.tickLanguage(.traditional, true)])
            T.expect(!rig.session.imeStatus.traditional)
        }
        T.expectEqual(Array(rig.indicator.texts.dropFirst(shownBefore)), ["繁体中文数据未安装"], "once for the choice")
        // Simplified chosen, then Traditional again: a new choice, said again.
        rig.adapter.inputModeSelected("io.example.zhiyi.Hans", client: rig.client)
        rig.adapter.inputModeSelected("io.example.zhiyi.Hant", client: rig.client)
        T.expectEqual(Array(rig.indicator.texts.dropFirst(shownBefore)), ["繁体中文数据未安装", "繁体中文数据未安装"])
        // The data installed meanwhile: the next activation enters Traditional.
        rig.session.traditionalDataInstalled = true
        rig.session.traditionalTicked = true
        rig.adapter.inputModeSelected("io.example.zhiyi.Hant", client: rig.client)
        T.expect(rig.session.imeStatus.traditional)
    }

    T.test("input mode: the data notice in the interface language, zh-TW in Traditional characters (issue #62)") {
        defer {
            InputAdapter.inputModes = InputModeSwitch()
            InputAdapter.pendingLanguage = nil
            InputAdapter.unavailableNoticeMode = nil
        }
        let cases: [(chinese: Bool, traditional: Bool, text: String)] = [
            (true, false, "繁体中文数据未安装"),
            (true, true, "繁體中文資料未安裝"),
            (false, false, "Traditional Chinese data is not installed"),
        ]
        for (chinese, traditional, text) in cases {
            InputAdapter.inputModes = InputModeSwitch()
            InputAdapter.unavailableNoticeMode = nil
            let rig = ScenarioRig()
            rig.settings.uiLanguageIsChinese = chinese
            rig.settings.uiLanguageIsTraditional = traditional
            rig.session.traditionalDataInstalled = false
            rig.adapter.inputModeSelected("io.example.zhiyi.Hans", client: rig.client)
            let shownBefore = rig.indicator.texts.count
            rig.adapter.inputModeSelected("io.example.zhiyi.Hant", client: rig.client)
            T.expectEqual(Array(rig.indicator.texts.dropFirst(shownBefore)), [text], text)
        }
    }

    T.test("input mode: the Simplified source ticks Simplified when it is not, then enters it") {
        InputAdapter.inputModes = InputModeSwitch()
        defer { InputAdapter.inputModes = InputModeSwitch(); InputAdapter.pendingLanguage = nil; InputAdapter.unavailableNoticeMode = nil }
        // A zh-TW user who ticked Traditional and English only, typing Traditional.
        let rig = ScenarioRig()
        rig.session.simplifiedTicked = false
        rig.adapter.inputModeSelected("io.example.zhiyi.Hant", client: rig.client)
        T.expect(rig.session.imeStatus.traditional)
        rig.type(KC.a, answer: Reply.passThrough(status: rig.session.imeStatus))  // the indicator has seen it
        var mark = rig.trace.count
        rig.adapter.inputModeSelected("io.example.zhiyi.Hans", client: rig.client)
        T.expectEqual(rig.trace.calls(since: mark).filter { $0 != .status }, [.tickLanguage(.simplified, true)],
                      "not ticked: the tick is saved first, Simplified not asked for yet")
        T.expect(rig.session.imeStatus.traditional)
        // Another settings change first: still waiting.
        mark = rig.trace.count
        rig.adapter.settingsDidChange()
        T.expectEqual(rig.trace.calls(since: mark).filter { $0 != .status }, [.tickLanguage(.simplified, false)])
        T.expect(rig.session.imeStatus.traditional)
        // The writer applied the tick: Simplified now, said by the indicator.
        rig.session.applyLanguageTick()
        mark = rig.trace.count
        rig.adapter.settingsDidChange()
        T.expectEqual(rig.trace.calls(since: mark).filter { $0 != .status },
                      [.tickLanguage(.simplified, false), .setLanguage(.simplified)])
        T.expect(!rig.session.imeStatus.traditional && rig.session.imeStatus.chineseMode, "ticked and entered")
        T.expectEqual(rig.indicator.texts.last, "中")
        // Now current: the same mode again (each activation) asks nothing.
        mark = rig.trace.count
        rig.adapter.settingsDidChange()
        rig.adapter.inputModeSelected("io.example.zhiyi.Hans", client: rig.client)
        T.expectEqual(rig.trace.calls(since: mark).filter { $0 != .status }, [], "now current")
    }

    T.test("input mode: a Simplified tick still waiting is dropped by a later choice or after its time") {
        InputAdapter.inputModes = InputModeSwitch()
        var clock = Date(timeIntervalSince1970: 1_000)
        InputAdapter.now = { clock }
        defer {
            InputAdapter.inputModes = InputModeSwitch()
            InputAdapter.pendingLanguage = nil
            InputAdapter.unavailableNoticeMode = nil
            InputAdapter.now = { Date() }
        }
        let rig = ScenarioRig()
        rig.session.simplifiedTicked = false
        rig.adapter.inputModeSelected("io.example.zhiyi.Hant", client: rig.client)
        rig.adapter.inputModeSelected("io.example.zhiyi.Hans", client: rig.client)
        // Traditional chosen again before the tick is in force: Simplified is not entered.
        rig.adapter.inputModeSelected("io.example.zhiyi.Hant", client: rig.client)
        rig.session.applyLanguageTick()
        var mark = rig.trace.count
        rig.adapter.settingsDidChange()
        T.expectEqual(rig.trace.calls(since: mark).filter { $0 != .status }, [])
        T.expect(rig.session.imeStatus.traditional)
        // A tick that comes too late is not acted on.
        rig.session.simplifiedTicked = false
        rig.adapter.inputModeSelected("io.example.zhiyi.Hans", client: rig.client)
        rig.session.applyLanguageTick()
        clock += InputAdapter.pendingLanguageLifetime + 1
        mark = rig.trace.count
        rig.adapter.settingsDidChange()
        T.expectEqual(rig.trace.calls(since: mark).filter { $0 != .status }, [])
        T.expect(rig.session.imeStatus.traditional)
        // Named again (the next activation): ticked now, so entered at once.
        clock += 1
        rig.adapter.inputModeSelected("io.example.zhiyi.Hans", client: rig.client)
        T.expect(!rig.session.imeStatus.traditional && rig.session.imeStatus.chineseMode)
    }

    T.test("input mode: Traditional ticked in the settings while its source waits is entered (issue #62)") {
        InputAdapter.inputModes = InputModeSwitch()
        defer { InputAdapter.inputModes = InputModeSwitch(); InputAdapter.pendingLanguage = nil; InputAdapter.unavailableNoticeMode = nil }
        let rig = ScenarioRig()
        rig.session.traditionalTicked = false
        rig.adapter.inputModeSelected("io.example.zhiyi.Hans", client: rig.client)
        rig.adapter.inputModeSelected("io.example.zhiyi.Hant", client: rig.client)
        // The settings program ticked it meanwhile: entered with that settings change.
        rig.session.traditionalTicked = true
        rig.adapter.settingsDidChange()
        T.expect(rig.session.imeStatus.traditional)
        let mark = rig.trace.count
        rig.adapter.inputModeSelected("io.example.zhiyi.Hant", client: rig.client)
        T.expectEqual(rig.trace.calls(since: mark).filter { $0 != .status }, [], "now current: the same mode again")
    }

    T.test("indicator: the level is the client's window level") {
        let rig = ScenarioRig()
        rig.client.windowLevelValue = 77
        rig.type(KC.a, answer: Reply.passThrough())
        rig.type(KC.a, answer: Reply.passThrough(status: english))
        T.expectEqual(rig.indicator.shown.map(\.level), [77])
        T.expect(rig.indicator.shown.first?.caretRect != CGRect.zero)
    }

    T.test("indicator: any answer counts, a modifier event included") {
        let rig = ScenarioRig()
        rig.type(KC.a, answer: Reply.passThrough())
        rig.modifier(KC.leftShift, FL.leftShiftDown)
        rig.session.keyUpScript = [Reply.passThrough(status: english)]
        rig.modifier(KC.leftShift, [])
        T.expectEqual(rig.indicator.texts, ["英"])
    }

    T.test("indicator: a new activation starts again without showing") {
        let rig = ScenarioRig()
        rig.type(KC.a, answer: Reply.passThrough())
        rig.adapter.deactivate(client: rig.client)
        // Meanwhile another application switched to English.
        rig.session.imeStatus = english
        rig.adapter.activate(client: rig.client)
        rig.type(KC.a, answer: Reply.passThrough(status: english))
        T.expectEqual(rig.indicator.texts, [], "the state at activation is the new baseline")
        rig.type(KC.a, answer: Reply.passThrough())
        T.expectEqual(rig.indicator.texts, ["中"])
    }

    T.test("indicator: deactivation hides it") {
        let rig = ScenarioRig()
        let mark = rig.trace.count
        rig.adapter.deactivate(client: rig.client)
        T.expect(rig.trace.since(mark).contains(.indicatorHide))
    }
}

@MainActor
func registerContextTests() {
    typealias T = TestKit

    func isSetContext(_ call: SessionCall) -> Bool {
        if case .setContext = call { return true }
        return false
    }

    T.test("context: off by default: nothing is read, nothing is sent") {
        let rig = ScenarioRig(text: "你好世界")
        rig.startComposition("ni")
        T.expect(!rig.trace.calls().contains(where: isSetContext))
        T.expectEqual(rig.client.readRanges, [])
    }

    T.test("context: the text before the caret goes to the engine before the first key of a composition") {
        let rig = ScenarioRig(text: "你好世界", caret: 4)
        rig.settings.readsContext = true
        let mark = rig.trace.count
        rig.startComposition("ni")
        let events = rig.trace.since(mark)
        let context = events.firstIndex { EventTrace.isCall($0, .setContext("你好世界", textRead: true, newInputBox: false)) }
        let down = events.firstIndex { EventTrace.isKey($0, up: false) }
        T.expect(context != nil, "setContext: \(rig.trace.calls(since: mark))")
        if let context, let down { T.expect(context < down, "before the key down") }
    }

    T.test("context: only what is before the caret") {
        let rig = ScenarioRig(text: "你好世界", caret: 2)
        rig.settings.readsContext = true
        rig.startComposition("ni")
        T.expect(rig.trace.calls().contains(.setContext("你好", textRead: true, newInputBox: false)))
    }

    T.test("context: sent once per composition, not for every key") {
        let rig = ScenarioRig(text: "你好", caret: 2)
        rig.settings.readsContext = true
        rig.startComposition("ni")
        let mark = rig.trace.count
        rig.type(KC.h, answer: Reply.composing("nih", candidates: ["你好"]))
        rig.type(KC.a, answer: Reply.composing("niha", candidates: ["你好"]))
        T.expect(!rig.trace.calls(since: mark).contains(where: isSetContext))
    }

    T.test("context: at most 256 UTF-16 units, cut on a character boundary") {
        // 1 + 256 + 1 units: the 256 before the caret start inside the first non-BMP character.
        let text = "a" + String(repeating: "𠮷", count: 128) + "b"
        let rig = ScenarioRig(text: text)
        rig.settings.readsContext = true
        rig.startComposition("ni")
        let contexts = rig.trace.calls().compactMap { call -> String? in
            if case .setContext(let context, true, _) = call { return context }
            return nil
        }
        T.expectEqual(contexts.count, 1)
        guard let context = contexts.first else { return }
        T.expect(context.utf16.count <= 256, "\(context.utf16.count) units")
        T.expectEqual(context, String(repeating: "𠮷", count: 127) + "b")
    }

    T.test("context: exactly 256 units when the text is longer") {
        let rig = ScenarioRig(text: String(repeating: "a", count: 300) + "z")
        rig.settings.readsContext = true
        rig.startComposition("ni")
        let contexts = rig.trace.calls().compactMap { call -> String? in
            if case .setContext(let context, true, _) = call { return context }
            return nil
        }
        T.expectEqual(contexts.first?.utf16.count, 256)
        T.expectEqual(contexts.first, String(repeating: "a", count: 255) + "z")
    }

    T.test("context: never in a terminal") {
        for bundle in ["com.apple.Terminal", "com.googlecode.iterm2"] {
            let rig = ScenarioRig(text: "ls", caret: 2)
            rig.client.bundleIdentifierValue = bundle
            rig.settings.readsContext = true
            rig.startComposition("ni")
            T.expect(!rig.trace.calls().contains(where: isSetContext), bundle)
            T.expectEqual(rig.client.totalTextReads, 0, bundle)
        }
    }

    T.test("context: never in secure input") {
        let rig = ScenarioRig(text: "secret", caret: 6)
        rig.settings.readsContext = true
        rig.client.secure = true
        rig.key(KC.n)
        T.expect(!rig.trace.calls().contains(where: isSetContext))
        T.expectEqual(rig.client.totalTextReads, 0)
    }

    T.test("context: a client whose text cannot be read is a new input box without text") {
        let rig = ScenarioRig(text: "你好", caret: 2)
        rig.client.textReadable = false
        rig.settings.readsContext = true
        rig.startComposition("ni")
        let contexts = rig.trace.calls().compactMap { call -> (Bool, Bool)? in
            if case .setContext(_, let read, let newBox) = call { return (read, newBox) }
            return nil
        }
        T.expectEqual(contexts.count, 1)
        T.expect(contexts.first?.0 == false && contexts.first?.1 == true, "\(contexts)")
    }

    T.test("context: a client that does not tell its selection is not read") {
        let rig = ScenarioRig(text: "你好", caret: 2)
        rig.client.tellsSelection = false
        rig.settings.readsContext = true
        rig.startComposition("ni")
        T.expect(!rig.trace.calls().contains { call in
            if case .setContext(let text, true, _) = call { return !text.isEmpty }
            return false
        }, "no text can be said to be before the caret")
    }
}
