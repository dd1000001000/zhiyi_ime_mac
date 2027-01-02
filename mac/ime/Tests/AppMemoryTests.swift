// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Windows 1.9.6 in the shell: an input state for each application (issue #134), the key of 混输 (#150),
// the language notice by the pointer (#128), Tab and the arrow keys in next words (#141, #144), and the
// two flags the engine tells a capital by (#148).

import CoreGraphics
import Foundation

@MainActor
func registerAppMemoryTests() {
    typealias T = TestKit

    let mail = "com.example.mail", chat = "com.example.chat"

    func status(_ language: Language) -> ImeStatus {
        var ime = ImeStatus()
        ime.chineseMode = language != .english
        ime.traditional = language == .traditional
        ime.mixedTyping = language == .mixedTyping
        return ime
    }

    /// A rig in `mail`, with a state for each application unless `apart` is false.
    @MainActor func rig(apart: Bool = true, notice: Bool = false) -> Rig {
        let r = Rig(onNewSession: { $0.statusOf = [mail: status(.simplified), chat: status(.english)] })
        r.world.settings.remembersPerApplication = apart
        r.world.settings.languageNotice = notice
        r.client.bundleIdentifier = mail
        return r
    }

    @MainActor func client(_ r: Rig, _ bundle: String) -> FakeTextClient {
        let other = FakeTextClient(log: r.log, name: bundle, text: "")
        other.clientIdentifier = bundle
        other.bundleIdentifier = bundle
        return other
    }

    // MARK: An input state for each application

    T.test("app memory: the setting is languages.memory_scope, and only \"app\" turns it on") {
        for (json, on) in [(#"{}"#, false), (#"{"languages":{"memory_scope":"global"}}"#, false),
                           (#"{"languages":{"memory_scope":"app"}}"#, true),
                           (#"{"languages":{"memory_scope":true}}"#, false)] {
            T.expectEqual(AppSettings(runtimeJSON: json, uiLanguageIsChinese: true).adapter.remembersPerApplication, on, json)
        }
    }

    T.test("app memory: a session hears of its application before anything else, whatever the setting") {
        for apart in [true, false] {
            let r = rig(apart: apart)
            r.activate()
            T.expectEqual(r.session.calls.first, .setApplicationIdentifier(mail))
            T.expectEqual(r.session.count(of: .setApplicationIdentifier(mail)), 1)
            r.key(KC.a)
            r.deactivate()
            r.activate()
            T.expectEqual(r.session.count(of: .setApplicationIdentifier(mail)), 1, "told once")
        }
    }

    T.test("app memory: an application without an identifier is told as none") {
        let r = rig()
        r.activate()
        r.deactivate()
        r.client.bundleIdentifier = nil
        r.activate()
        T.expect(r.session.has(.setApplicationIdentifier(nil)))
    }

    T.test("app memory: another client ends the old one's temporary language, then its own state is read") {
        let r = rig(notice: true)
        r.activate()
        T.expectEqual(r.adapter.lastImeStatus?.language, .simplified)
        r.session.forgetCalls()
        _ = r.adapter.handleFlagsChanged(ModifierEvent(keyCode: KC.shift, flags: Flags.shiftDown), client: client(r, chat))
        T.expectEqual(Array(r.session.calls.prefix(3)), [.focusOut, .setApplicationIdentifier(chat), .status])
        T.expectEqual(r.adapter.lastImeStatus?.language, .english)
        T.expect(r.indicator.shown.isEmpty, "the user switched nothing: \(r.indicator.texts)")
    }

    T.test("app memory: with one state for all, another client is only told") {
        let r = rig(apart: false)
        r.activate()
        r.session.forgetCalls()
        r.adapter.performMenuCommand(.about, client: client(r, chat))
        T.expectEqual(r.session.calls, [.setApplicationIdentifier(chat)])
    }

    T.test("app memory: a new session after the engine forgot the old one hears of the application first") {
        let r = rig()
        r.activate()
        r.session.isDead = true
        r.key(KC.a)
        T.expectEqual(r.sessions.count, 2)
        T.expectEqual(r.session.calls.first, .setApplicationIdentifier(mail))
    }

    T.test("app memory: a private box is said before its state is read or switched") {
        let r = rig()
        r.client.isSecureInputActive = true
        r.activate()
        let calls = r.session.calls
        let told = calls.firstIndex(of: .setPrivateInput(true)) ?? Int.max
        T.expect(told < (calls.firstIndex(of: .status) ?? -1), "\(calls)")
        T.expect(told < (calls.firstIndex(of: .focusIn) ?? -1), "\(calls)")

        let menu = rig()
        menu.activate()
        menu.client.isSecureInputActive = true
        menu.session.forgetCalls()
        menu.menu(.english)
        let switched = menu.session.calls
        T.expectEqual(switched.first, .setPrivateInput(true))
        T.expect(switched.contains(.setLanguage(.english)))
    }

    T.test("app memory: after a private box the application's own state is read, and not announced") {
        let r = rig(notice: true)
        r.activate()
        r.client.isSecureInputActive = true
        r.key(KC.a)
        r.session.imeStatus = status(.english)  // switched to in the private box
        r.client.isSecureInputActive = false
        r.session.forgetCalls()
        r.key(KC.a)
        T.expectEqual(Array(r.session.calls.prefix(2)), [.setPrivateInput(false), .status])
        T.expect(r.indicator.shown.isEmpty, "\(r.indicator.texts)")
    }

    T.test("app memory: the setting changes: the active adapter reads its state again, and only then") {
        let r = rig(apart: false)
        r.activate()
        r.session.forgetCalls()
        r.adapter.settingsDidChange()
        T.expectEqual(r.session.calls, [])
        r.session.imeStatus = status(.english)
        r.world.settings.remembersPerApplication = true
        r.adapter.settingsDidChange()
        T.expectEqual(r.session.calls, [.status])
        T.expectEqual(r.adapter.lastImeStatus?.language, .english)
        r.adapter.settingsDidChange()
        T.expectEqual(r.session.calls, [.status])
        r.deactivate()
        r.session.forgetCalls()
        r.world.settings.remembersPerApplication = false
        r.adapter.settingsDidChange()
        T.expectEqual(r.session.calls, [], "not the active one")
    }

    T.test("app memory: the menu's checked language, Wubi and English style are sent all the same") {
        @MainActor func sent(_ command: MenuCommand, apart: Bool, _ change: (inout ImeStatus) -> Void = { _ in }) -> [SessionCall] {
            let r = rig(apart: apart)
            r.activate()
            var ime = r.session.imeStatus
            change(&ime)
            r.session.imeStatus = ime
            r.session.forgetCalls()
            r.menu(command)
            return r.session.calls.filter { $0 != .status }
        }
        T.expectEqual(sent(.chinese, apart: true), [.setLanguage(.simplified)])
        T.expectEqual(sent(.wubi, apart: true) { $0.inputMode = .wubi }, [.switchInputMode(.wubi)])
        T.expectEqual(sent(.englishWords, apart: true), [.setEnglishWords(true)])
        T.expectEqual(sent(.chinese, apart: false), [])
        T.expectEqual(sent(.wubi, apart: false) { $0.inputMode = .wubi }, [])
        T.expectEqual(sent(.englishWords, apart: false), [])
        // The marks and the width are never missing, so a choice of what is on changes nothing.
        T.expectEqual(sent(.chinesePunct, apart: true), [])
        T.expectEqual(sent(.halfShape, apart: true), [])
    }

    T.test("app memory: the checked English style chosen again does not put in what is typed") {
        let r = rig()
        r.startComposition("ni")
        r.menu(.englishWords)
        T.expect(r.session.has(.setEnglishWords(true)))
        T.expectEqual(r.client.insertedTexts, [])
        T.expect(r.adapter.isComposing)
    }

    // MARK: The key of 混输

    T.test("mixed key: Control+Option+M goes to the engine, a held one says so") {
        let r = Rig()
        r.activate()
        let held: ModifierFlags = Flags.controlDown.union(Flags.optionDown)
        r.answerKeyDowns([Out.idle(eaten: true, ime: status(.mixedTyping)), Out.idle(eaten: true, ime: status(.mixedTyping))])
        T.expect(r.key(KC.m, held))
        T.expect(r.key(KC.m, held, repeat: true))
        let downs = r.session.keyDowns.filter { $0.virtualKey == 0x4D }
        T.expectEqual(downs.map(\.isRepeat), [false, true])
        T.expectEqual(downs.map(\.modifiers), [[.control, .alt], [.control, .alt]])
        T.expect(r.session.keys.filter(\.isKeyUp).allSatisfy { !$0.isRepeat })
        T.expectEqual(r.adapter.lastImeStatus?.language, .mixedTyping)
    }

    T.test("mixed key: what was typed goes in with the switch, and the notice says 混") {
        let r = Rig()
        r.world.settings.languageNotice = true
        r.startComposition("ni")
        r.answerKeyDowns([Out.commit("ni", ime: status(.mixedTyping))])
        T.expect(r.key(KC.m, Flags.controlDown.union(Flags.optionDown)))
        T.expectEqual(r.client.insertedTexts, ["ni"])
        T.expect(!r.adapter.isComposing)
        T.expectEqual(r.indicator.texts, ["混"])
    }

    T.test("mixed key: where 混输 cannot be used the key is the application's") {
        let r = Rig()
        r.activate()
        r.answerKeyDowns([Out.idle(eaten: false)])
        T.expect(!r.key(KC.m, Flags.controlDown.union(Flags.optionDown)))
        T.expect(r.client.insertedTexts.isEmpty)
    }

    T.test("mixed key: not in a password field") {
        let r = Rig()
        r.activate()
        r.client.isSecureInputActive = true
        T.expect(!r.key(KC.m, Flags.controlDown.union(Flags.optionDown)))
        T.expect(r.session.keys.isEmpty)
    }

    // MARK: The language notice by the pointer

    let retry = InputAdapter.languageNoticeRetryInterval

    /// The caret is not known, the pointer is at (300, 200); 英 is due.
    @MainActor func lost(time: TimeInterval = 0.8) -> Rig {
        let r = Rig(model: true)
        r.world.settings.languageNotice = true
        r.world.settings.languageNoticeTime = time
        r.world.pointer = CGPoint(x: 300, y: 200)
        r.activate()
        r.client.lineRectProvider = { _ in nil }
        r.menu(.english)
        return r
    }

    @MainActor func look(_ r: Rig) {
        r.world.now += retry
        r.watchTimers.fire(retry)
    }

    T.test("notice by the pointer: after four more looks, where the pointer was at the first") {
        let r = lost()
        r.world.pointer = CGPoint(x: 900, y: 900)
        for _ in 0..<3 { look(r) }
        T.expect(r.indicator.shown.isEmpty)
        look(r)
        T.expectEqual(r.indicator.texts, ["英"])
        T.expectEqual(r.indicator.shown.last?.rect, CGRect(x: 300, y: 184, width: 1, height: 16))
        T.expect(r.watchTimers.running(retry).isEmpty)
        for _ in 0..<3 { look(r) }
        T.expectEqual(r.indicator.texts, ["英"], "it stays there")
    }

    T.test("notice by the pointer: a caret found in time is taken instead") {
        let r = lost()
        look(r)
        r.client.lineRectProvider = { FakeTextClient.defaultRect(index: $0) }
        look(r)
        T.expectEqual(r.indicator.shown.last?.rect, FakeTextClient.defaultRect(index: 0))
    }

    T.test("notice by the pointer: a short notice does not wait for all the looks") {
        let short = lost(time: 0.1)
        T.expect(short.indicator.shown.isEmpty)
        look(short)
        T.expectEqual(short.indicator.texts, ["英"])
    }

    T.test("notice by the pointer: only the last of several quick switches shows") {
        let r = lost()
        look(r)
        r.menu(.chinese)
        r.menu(.traditional)
        for _ in 0..<6 { look(r) }
        T.expectEqual(r.indicator.texts, ["繁"])
    }

    T.test("notice by the pointer: typing, a password field and the setting switched off end it") {
        let typed = lost()
        typed.key(KC.a)
        for _ in 0..<6 { look(typed) }
        T.expect(typed.indicator.shown.isEmpty)
        let secure = lost()
        secure.client.isSecureInputActive = true
        for _ in 0..<6 { look(secure) }
        T.expect(secure.indicator.shown.isEmpty)
        let off = lost()
        off.world.settings.languageNotice = false
        off.adapter.settingsDidChange()
        for _ in 0..<6 { look(off) }
        T.expect(off.indicator.shown.isEmpty)
    }

    T.test("notice: switched off in the settings, a shown one goes at once") {
        let r = Rig(model: true)
        r.world.settings.languageNotice = true
        r.activate()
        r.menu(.english)
        let hides = r.indicator.hideCount
        r.adapter.settingsDidChange()
        T.expectEqual(r.indicator.hideCount, hides, "still on")
        r.world.settings.languageNotice = false
        r.adapter.settingsDidChange()
        T.expectEqual(r.indicator.hideCount, hides + 1)
    }

    T.test("notice by the pointer: the candidate window never goes there") {
        let r = Rig()
        r.world.pointer = CGPoint(x: 300, y: 200)
        r.client.lineRectProvider = { _ in nil }
        r.startComposition("ni")
        T.expect(!r.log.events.contains { event in
            if case .windowShow(let rect, _) = event { return rect.minX == 300 }
            return false
        })
    }

    // MARK: Next words

    /// Next words 好, 们 on the screen.
    @MainActor func nextWords() -> (Rig, KeyOutput) {
        let r = Rig()
        r.world.settings.showsNextWords = true
        r.startComposition("ni")
        r.answerKeyDowns([Out.commit("你")])
        r.key(KC.space)
        var words = Out.composing("", candidates: ["好", "们"], revision: 2)
        words.composing = false
        words.predicting = true
        let shown = words
        r.session.responder = { $0 == .refreshCandidates ? shown : nil }
        r.session.candidatesDidChange?()
        r.session.responder = nil
        T.expect(r.adapter.isPredicting, "setup: next words shown")
        r.session.forgetCalls()
        return (r, shown)
    }

    T.test("next words: Tab and the arrow keys go to the engine with the window's real count") {
        for (code, virtualKey) in [(KC.tab, VK.tab), (KC.left, VK.left), (KC.right, VK.right), (KC.up, VK.up), (KC.down, VK.down)] {
            let (r, shown) = nextWords()
            var kept = shown
            kept.eaten = true
            r.answerKeyDowns([kept])
            T.expect(r.key(code), "\(virtualKey)")
            let down = r.session.keyDowns.last
            T.expectEqual(down?.virtualKey, virtualKey)
            T.expectEqual(down?.candidateWindowVisible, true)
            T.expectEqual(down?.visibleCandidateCount, 2)
            T.expect(r.adapter.isPredicting)
        }
    }

    T.test("next words: an arrow key or Tab the engine leaves goes to the application, once") {
        for code in [KC.tab, KC.left, KC.right] {
            let (r, _) = nextWords()
            r.answerKeyDowns([Out.idle(eaten: false)])
            T.expect(!r.key(code))
            T.expect(!r.adapter.isPredicting && !r.window.isVisible)
            T.expectEqual(r.session.keyDowns.count, 1)
        }
    }

    T.test("next words: a shortcut that passed is not told before Tab, which would lose the words") {
        let (r, shown) = nextWords()
        r.flagsChanged(KC.command, Flags.commandDown)
        r.flagsChanged(KC.command, [])
        var kept = shown
        kept.eaten = true
        r.answerKeyDowns([kept])
        T.expect(r.key(KC.tab))
        T.expect(!r.session.keyDowns.contains { $0.virtualKey == VK.noKey }, "\(r.session.keyDowns)")
    }

    // MARK: Capitals

    T.test("capitals: Shift and the lock are both told, so that the engine takes one or the other") {
        let r = Rig()
        r.activate()
        let cases: [(ModifierFlags, EngineModifiers)] = [
            ([], []), (Flags.shiftDown, .shift), (.capsLock, .capsLock),
            (Flags.shiftDown.union(.capsLock), EngineModifiers.shift.union(.capsLock)),
        ]
        for (flags, told) in cases {
            r.key(KC.r, flags)
            T.expectEqual(r.session.keyDowns.last?.modifiers, told)
        }
    }
}
