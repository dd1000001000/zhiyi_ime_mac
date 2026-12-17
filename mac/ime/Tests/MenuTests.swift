// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// performMenuCommand mirrors the Windows TextService::_handle_ime_menu_command: the engine's
// current state decides what a choice changes, a choice of one item only switches when it is not
// set already, and an answer that commits (switching to English) is applied.

import Foundation

@MainActor
func registerMenuTests() {
    typealias T = TestKit

    /// The calls after `mark` that change something, i.e. all but `status`.
    func changes(_ r: Rig, since count: Int) -> [SessionCall] {
        Array(r.session.calls.dropFirst(count)).filter { $0 != .status }
    }

    /// A rig whose session answers `status()` with `ime` (set after activation, so that only a
    /// status read at the time of the command can know it).
    func rig(_ configure: (inout ImeStatus) -> Void) -> Rig {
        let r = Rig()
        r.activate()
        var ime = r.session.imeStatus
        configure(&ime)
        r.session.imeStatus = ime
        return r
    }

    func run(_ r: Rig, _ command: MenuCommand) -> [SessionCall] {
        let before = r.session.calls.count
        r.menu(command)
        return changes(r, since: before)
    }

    T.test("menu: pinyin from Wubi switches the mode, then sets full pinyin") {
        let r = rig { $0.inputMode = .wubi }
        T.expectEqual(run(r, .pinyin), [.switchInputMode(.pinyin), .setPinyinStyle(.full)])
    }

    T.test("menu: pinyin while in pinyin only sets the style") {
        let r = rig { $0.inputMode = .pinyin; $0.pinyinStyle = .shuangpin }
        T.expectEqual(run(r, .pinyin), [.setPinyinStyle(.full)])
    }

    // Windows 1.8.3 retired the initials-only item (#79): shuangpin is the other pinyin style.
    T.test("menu: shuangpin sets its style, switching the mode when needed") {
        let a = rig { $0.inputMode = .pinyin }
        T.expectEqual(run(a, .shuangpin), [.setPinyinStyle(.shuangpin)])
        let b = rig { $0.inputMode = .mixed }
        T.expectEqual(run(b, .shuangpin), [.switchInputMode(.pinyin), .setPinyinStyle(.shuangpin)])
    }

    T.test("menu: Wubi switches the mode when it is not Wubi and does nothing when it is") {
        let a = rig { $0.inputMode = .pinyin }
        T.expectEqual(run(a, .wubi), [.switchInputMode(.wubi)])
        let b = rig { $0.inputMode = .wubi }
        T.expectEqual(run(b, .wubi), [])
    }

    T.test("menu: English words toggles the state the engine has now") {
        let on = rig { $0.englishWords = true }
        T.expectEqual(run(on, .englishWords), [.setEnglishWords(false)])
        let off = rig { $0.englishWords = false }
        T.expectEqual(run(off, .englishWords), [.setEnglishWords(true)])
    }

    T.test("menu: Chinese and English punctuation switch only when not set already") {
        let chinese = rig { $0.chinesePunct = true }
        T.expectEqual(run(chinese, .chinesePunct), [])
        T.expectEqual(run(chinese, .englishPunct), [.togglePunctuation])
        let english = rig { $0.chinesePunct = false }
        T.expectEqual(run(english, .englishPunct), [])
        T.expectEqual(run(english, .chinesePunct), [.togglePunctuation])
    }

    T.test("menu: full and half shape switch only when not set already") {
        let half = rig { $0.fullShape = false }
        T.expectEqual(run(half, .halfShape), [])
        T.expectEqual(run(half, .fullShape), [.toggleFullShape])
        let full = rig { $0.fullShape = true }
        T.expectEqual(run(full, .fullShape), [])
        T.expectEqual(run(full, .halfShape), [.toggleFullShape])
    }

    T.test("menu: the state of the engine now decides, not what the last answer said") {
        let r = Rig()
        r.activate()
        // The shape was switched in another program since this adapter last heard of it.
        var ime = r.session.imeStatus
        ime.fullShape = true
        r.session.imeStatus = ime
        T.expectEqual(run(r, .fullShape), [])
    }

    T.test("menu: English while composing commits the typed text and ends the composition") {
        let r = Rig()
        r.startComposition("ni")
        let before = r.session.calls.count
        r.menu(.english)
        T.expectEqual(changes(r, since: before), [.setChineseMode(false)])
        T.expectEqual(r.client.insertedTexts, ["ni"])
        T.expect(!r.adapter.isComposing)
        T.expect(!r.client.hasMarkedText)
        T.expect(!r.window.isVisible)
    }

    T.test("menu: Chinese and English do nothing when the mode is already that") {
        let chinese = rig { $0.chineseMode = true }
        T.expectEqual(run(chinese, .chinese), [])
        let english = rig { $0.chineseMode = false }
        T.expectEqual(run(english, .english), [])
        T.expectEqual(run(english, .chinese), [.setChineseMode(true)])
    }

    T.test("menu: Settings, About and Exit are for the application, not the engine") {
        let r = rig { _ in }
        for command in [MenuCommand.settings, .about, .exit] {
            T.expectEqual(run(r, command), [], "\(command)")
        }
    }

    T.test("menu: without a client the adapter uses the one it is bound to") {
        let r = Rig()
        r.startComposition("ni")
        r.adapter.performMenuCommand(.english, client: nil)
        T.expectEqual(r.client.insertedTexts, ["ni"])
    }

    T.test("menu: no key reaches the engine and nothing is toggled twice") {
        let r = rig { $0.fullShape = false }
        _ = run(r, .fullShape)
        T.expectEqual(r.session.count(of: .toggleFullShape), 1)
        T.expect(r.session.keys.isEmpty)
    }
}
