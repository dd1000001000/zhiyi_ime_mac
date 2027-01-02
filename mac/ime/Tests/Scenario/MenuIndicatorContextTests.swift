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

    T.test("menu: a method the settings do not tick leaves what is typed open") {
        let rig = ScenarioRig()
        rig.session.methodsRefused = true
        rig.startComposition("ni")
        let result = menu(.wubi, rig: rig)
        T.expectEqual(result.calls, [.switchInputMode(.wubi), .refresh])
        T.expect(rig.adapter.isComposing)
        T.expectEqual(rig.client.markedString, "ni")
    }

    T.test("menu: a held modifier is no tap after a choice of the menu") {
        let rig = ScenarioRig()
        rig.modifier(KC.leftShift, FL.leftShiftDown)
        T.expectEqual(menu(.fullShape, rig: rig).calls, [.noteShortcut, .toggleFullShape])
        rig.modifier(KC.leftShift, [])
        T.expectEqual(menu(.halfShape, rig: rig).calls, [.toggleFullShape], "nothing is held")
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
        rig.settings.languageNotice = true
        rig.sessions.configure = { $0.imeStatus = english }
        rig.adapter.activate(client: rig.client)
        rig.type(KC.a, answer: Reply.passThrough(status: english))
        rig.type(KC.a, answer: Reply.passThrough(status: english))
        T.expectEqual(rig.indicator.texts, [])
    }

    T.test("indicator: 中 / 英 when the mode changes, nothing when it does not or for Caps Lock") {
        let rig = ScenarioRig()
        rig.settings.languageNotice = true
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
        T.expectEqual(rig.indicator.texts, ["英", "中"])
        rig.type(KC.a, answer: Reply.passThrough())
        T.expectEqual(rig.indicator.texts, ["英", "中"], "Caps Lock is no switch of the language")
    }

    T.test("indicator: 繁 when the language changes to Traditional (issue #62)") {
        var traditional = ImeStatus()
        traditional.traditional = true
        let rig = ScenarioRig()
        rig.settings.languageNotice = true
        rig.type(KC.a, answer: Reply.passThrough())
        rig.type(KC.a, answer: Reply.passThrough(status: traditional))
        T.expectEqual(rig.indicator.texts, ["繁"])
        rig.type(KC.a, answer: Reply.passThrough(status: english))
        rig.type(KC.a, answer: Reply.passThrough())
        T.expectEqual(rig.indicator.texts, ["繁", "英", "中"])
    }

    T.test("indicator: the level is the client's window level") {
        let rig = ScenarioRig()
        rig.settings.languageNotice = true
        rig.client.windowLevelValue = 77
        rig.type(KC.a, answer: Reply.passThrough())
        rig.type(KC.a, answer: Reply.passThrough(status: english))
        T.expectEqual(rig.indicator.shown.map(\.level), [77])
        T.expect(rig.indicator.shown.first?.caretRect != CGRect.zero)
    }

    T.test("indicator: any answer counts, a modifier event included") {
        let rig = ScenarioRig()
        rig.settings.languageNotice = true
        rig.type(KC.a, answer: Reply.passThrough())
        rig.modifier(KC.leftShift, FL.leftShiftDown)
        rig.session.keyUpScript = [Reply.passThrough(status: english)]
        rig.modifier(KC.leftShift, [])
        T.expectEqual(rig.indicator.texts, ["英"])
    }

    T.test("indicator: a new activation starts again without showing") {
        let rig = ScenarioRig()
        rig.settings.languageNotice = true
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

    T.test("context: by default nothing is read; the box is reported with no text") {
        let rig = ScenarioRig(text: "你好世界")
        rig.startComposition("ni")
        T.expectEqual(rig.trace.calls().filter(isSetContext), [.setContext("", textRead: true, newInputBox: false)])
        T.expectEqual(rig.client.readRanges, [])
    }

    T.test("context: the text before the caret goes to the engine before the first key of a composition") {
        let rig = ScenarioRig(text: "你好世界", caret: 4)
        rig.settings.contextReadUnits = ContextReader.maximumUnits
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
        rig.settings.contextReadUnits = ContextReader.maximumUnits
        rig.startComposition("ni")
        T.expect(rig.trace.calls().contains(.setContext("你好", textRead: true, newInputBox: false)))
    }

    T.test("context: sent once per composition, not for every key") {
        let rig = ScenarioRig(text: "你好", caret: 2)
        rig.settings.contextReadUnits = ContextReader.maximumUnits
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
        rig.settings.contextReadUnits = ContextReader.maximumUnits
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
        rig.settings.contextReadUnits = ContextReader.maximumUnits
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
            rig.settings.contextReadUnits = ContextReader.maximumUnits
            rig.startComposition("ni")
            T.expectEqual(rig.trace.calls().filter(isSetContext), [.setContext("", textRead: false, newInputBox: true)],
                          "\(bundle): a box whose text is unknown")
            T.expectEqual(rig.client.totalTextReads, 0, bundle)
        }
    }

    T.test("context: never in secure input") {
        let rig = ScenarioRig(text: "secret", caret: 6)
        rig.settings.contextReadUnits = ContextReader.maximumUnits
        rig.client.secure = true
        rig.key(KC.n)
        T.expect(!rig.trace.calls().contains(where: isSetContext))
        T.expectEqual(rig.client.totalTextReads, 0)
    }

    T.test("context: a client whose text cannot be read is a new input box without text") {
        let rig = ScenarioRig(text: "你好", caret: 2)
        rig.client.textReadable = false
        rig.settings.contextReadUnits = ContextReader.maximumUnits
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
        rig.settings.contextReadUnits = ContextReader.maximumUnits
        rig.startComposition("ni")
        T.expect(!rig.trace.calls().contains { call in
            if case .setContext(let text, true, _) = call { return !text.isEmpty }
            return false
        }, "no text can be said to be before the caret")
    }
}
