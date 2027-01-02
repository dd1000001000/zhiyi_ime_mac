// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The language by the caret after the user switched it (issue #128, style.language_notice, README Key
// model step 10): when it shows and when it goes, and how it looks (Adapter/LanguageNotice.swift).

import CoreGraphics
import Foundation

@MainActor
func registerIndicatorTests() {
    typealias T = TestKit

    func english() -> ImeStatus {
        var ime = ImeStatus()
        ime.chineseMode = false
        return ime
    }

    func withCaps() -> ImeStatus {
        var ime = ImeStatus()
        ime.capsLock = true
        return ime
    }

    /// A rig with the notice switched on (it is off by default).
    func noticeRig(text: String = "", model: Bool = false) -> Rig {
        let r = Rig(text: text, model: model)
        r.world.settings.languageNotice = true
        return r
    }

    T.test("language notice: off by default, nothing is shown") {
        let r = Rig(model: true)
        r.activate()
        r.flagsChanged(KC.shift, Flags.shiftDown)
        r.flagsChanged(KC.shift, [])
        r.menu(.traditional)
        T.expect(r.indicator.shown.isEmpty, "\(r.indicator.texts)")
        T.expect(r.watchTimers.running(InputAdapter.languageNoticeRetryInterval).isEmpty)
    }

    T.test("language notice: the first state seen after activation is not announced") {
        let r = noticeRig()
        r.initialStatus = english()
        r.activate()
        r.answerKeyDowns([Out.idle(eaten: false, ime: english())])
        r.key(KC.a)
        T.expect(r.indicator.shown.isEmpty, "\(r.indicator.texts)")
    }

    T.test("language notice: a state that does not change is not announced, key after key") {
        let r = noticeRig()
        r.answerKeyDowns((0..<6).map { _ in Out.composing("n", candidates: ["你"]) })
        for _ in 0..<6 { r.key(KC.n) }
        T.expect(r.indicator.shown.isEmpty)
    }

    T.test("language notice: Chinese to English shows 英 by the caret, back shows 中") {
        let r = noticeRig(text: "abc")
        r.answerKeyDowns([Out.idle(eaten: false), Out.idle(eaten: true, ime: english()),
                          Out.idle(eaten: true, ime: ImeStatus())])
        r.key(KC.a)
        T.expect(r.indicator.shown.isEmpty)
        r.key(KC.b)
        T.expectEqual(r.indicator.texts, ["英"])
        T.expectEqual(r.indicator.shown.last?.level, r.client.windowLevel)
        // The rectangle the client gave for the caret (index 0: the selection, after abc).
        T.expectEqual(r.indicator.shown.last?.rect, FakeTextClient.defaultRect(index: r.client.selection.location))
        r.key(KC.c)
        T.expectEqual(r.indicator.texts, ["英", "中"])
    }

    T.test("language notice: not for Caps Lock, which shows as English, nor for a switch under it") {
        let r = noticeRig()
        var capsEnglish = english()
        capsEnglish.capsLock = true
        r.answerKeyDowns([Out.idle(eaten: false), Out.idle(eaten: true, ime: withCaps()),
                          Out.idle(eaten: true, ime: capsEnglish), Out.idle(eaten: true, ime: ImeStatus())])
        for _ in 0..<4 { r.key(KC.a) }
        T.expect(r.indicator.shown.isEmpty, "\(r.indicator.texts)")
    }

    T.test("language notice: a Shift tap with the model engine shows 英, and a second tap 中") {
        let r = noticeRig(model: true)
        r.activate()
        r.flagsChanged(KC.shift, Flags.shiftDown)
        T.expect(r.indicator.shown.isEmpty, "a key down changes nothing")
        r.flagsChanged(KC.shift, [])
        T.expectEqual(r.indicator.texts, ["英"])
        r.flagsChanged(KC.shift, Flags.shiftDown)
        r.flagsChanged(KC.shift, [])
        T.expectEqual(r.indicator.texts, ["英", "中"])
    }

    T.test("language notice: Caps Lock through flagsChanged shows nothing") {
        let r = noticeRig(model: true)
        r.activate()
        r.flagsChanged(KC.capsLock, [.capsLock])
        T.expect(r.indicator.shown.isEmpty)
    }

    T.test("language notice: an engine answer to a menu command is announced too") {
        let r = noticeRig(model: true)
        r.activate()
        r.menu(.english)
        T.expectEqual(r.indicator.texts, ["英"])
    }

    T.test("language notice: after a new activation the first state is the baseline again") {
        let r = noticeRig()
        r.activate()
        r.answerKeyDowns([Out.idle(eaten: false)])
        r.key(KC.a)
        r.deactivate()
        r.session.imeStatus = english()
        r.activate()
        r.answerKeyDowns([Out.idle(eaten: false, ime: english())])
        r.key(KC.a)
        T.expect(r.indicator.shown.isEmpty, "\(r.indicator.texts)")
    }

    T.test("language notice: it is hidden when the input method loses the focus") {
        let r = noticeRig()
        r.activate()
        r.deactivate()
        T.expect(r.indicator.hideCount >= 1)
    }

    T.test("language notice: the same character with an English interface") {
        let r = noticeRig(text: "abc")
        r.world.settings.uiLanguageIsChinese = false
        r.answerKeyDowns([Out.idle(eaten: false), Out.idle(eaten: true, ime: english())])
        r.key(KC.a)
        r.key(KC.b)
        T.expectEqual(r.indicator.texts, ["英"])
    }

    T.test("language notice: an engine that is not running is announced at most once, keys pass through") {
        let r = Rig()
        r.factoryWorks = false
        for _ in 0..<6 {
            r.activate()
            T.expect(!r.key(KC.a))
        }
        T.expect(r.indicator.shown.count <= 1, "\(r.indicator.texts)")
        if let text = r.indicator.texts.first {
            T.expect(text == "知意未能启动" || text == "Zhiyi failed to start", text)
        }
    }

    T.test("language notice: an adapter that was never activated also stores its first state without showing it") {
        let r = Rig()
        r.initialStatus = english()
        r.onNewSession = { $0.downScript = [Out.idle(eaten: false, ime: english())] }
        r.key(KC.a)
        T.expect(r.indicator.shown.isEmpty, "\(r.indicator.texts)")
    }

    T.test("language notice: 繁 and 混; another script of 混输 is no other language") {
        var traditional = ImeStatus()
        traditional.traditional = true
        var mixed = ImeStatus()
        mixed.mixedTyping = true
        var mixedEnglish = mixed
        mixedEnglish.mixedEnglish = true
        let r = noticeRig()
        r.answerKeyDowns([Out.idle(eaten: true), Out.idle(eaten: true, ime: traditional),
                          Out.idle(eaten: true, ime: mixed), Out.idle(eaten: true, ime: mixedEnglish)])
        for _ in 0..<4 { r.key(KC.a) }
        T.expectEqual(r.indicator.texts, ["繁", "混"])
    }

    T.test("language notice: for style.language_notice_ms") {
        let r = noticeRig(model: true)
        r.world.settings.languageNoticeTime = 2.5
        r.activate()
        r.menu(.english)
        T.expectEqual(r.indicator.durations, [2.5])
    }

    T.test("language notice: typing ends it; a modifier and an auto-repeat do not") {
        let r = noticeRig(model: true)
        r.activate()
        r.menu(.english)
        let hides = r.indicator.hideCount
        r.flagsChanged(KC.shift, Flags.shiftDown)
        r.key(KC.space, Flags.shiftDown, repeat: true)
        T.expectEqual(r.indicator.hideCount, hides)
        r.key(KC.a)
        T.expectEqual(r.indicator.hideCount, hides + 1)
        r.key(KC.a)
        T.expectEqual(r.indicator.hideCount, hides + 1, "it is gone already")
    }

    T.test("language notice: another input box ends it") {
        let r = noticeRig(model: true)
        r.activate()
        r.menu(.english)
        let hides = r.indicator.hideCount
        let other = FakeTextClient(log: r.log, name: "other", text: "")
        other.clientIdentifier = "other"
        r.adapter.activate(client: other)
        T.expect(r.indicator.hideCount > hides)
    }

    T.test("language notice: not in a password field, not while the composition stays open") {
        let secure = noticeRig(model: true)
        secure.activate()
        secure.client.isSecureInputActive = true
        secure.menu(.english)
        T.expect(secure.indicator.shown.isEmpty)

        let open = noticeRig()
        open.answerKeyDowns([Out.composing("n", candidates: ["你"]),
                             Out.composing("n", candidates: ["你"], ime: english())])
        open.key(KC.n)
        open.key(KC.i)
        T.expect(open.indicator.shown.isEmpty)
        for _ in 0..<6 { open.watchTimers.fire(InputAdapter.languageNoticeRetryInterval) }
        T.expect(open.indicator.shown.isEmpty)
        T.expect(open.watchTimers.running(InputAdapter.languageNoticeRetryInterval).isEmpty)
    }

    T.test("language notice: a caret the application does not know yet is asked for a few times, never guessed") {
        let late = noticeRig(model: true)
        late.activate()
        late.client.lineRectProvider = { _ in nil }
        late.menu(.english)
        T.expect(late.indicator.shown.isEmpty)
        late.watchTimers.fire(InputAdapter.languageNoticeRetryInterval)
        late.client.lineRectProvider = { FakeTextClient.defaultRect(index: $0) }
        late.watchTimers.fire(InputAdapter.languageNoticeRetryInterval)
        T.expectEqual(late.indicator.texts, ["英"])
        T.expect(late.watchTimers.running(InputAdapter.languageNoticeRetryInterval).isEmpty)

        let never = noticeRig(model: true)
        never.activate()
        never.client.lineRectProvider = { _ in nil }
        never.menu(.english)
        for _ in 0..<6 { never.watchTimers.fire(InputAdapter.languageNoticeRetryInterval) }
        T.expect(never.indicator.shown.isEmpty)
        T.expect(never.watchTimers.running(InputAdapter.languageNoticeRetryInterval).isEmpty)

        // Typing before the caret is known: nothing comes afterwards.
        let typed = noticeRig(model: true)
        typed.activate()
        typed.client.lineRectProvider = { _ in nil }
        typed.menu(.english)
        typed.key(KC.a)
        typed.client.lineRectProvider = { FakeTextClient.defaultRect(index: $0) }
        typed.watchTimers.fire(InputAdapter.languageNoticeRetryInterval)
        T.expect(typed.indicator.shown.isEmpty)
    }

    T.test("language notice: the colours of the language, light and dark, as on Windows") {
        for (language, text, pale, deep, onDeep) in [
            (Language.simplified, "中", 0xE6F1FB, 0x0C447C, 0xB5D4F4), (.english, "英", 0xEAF3DE, 0x27500A, 0xC0DD97),
            (.traditional, "繁", 0xFAEEDA, 0x633806, 0xFAC775), (.mixedTyping, "混", 0xEEEDFE, 0x3C3489, 0xCECBF6),
        ] {
            func rgb(_ color: RGBColor) -> Int { Int(color.red) << 16 | Int(color.green) << 8 | Int(color.blue) }
            let light = LanguageNoticeLook(language, dark: false), dark = LanguageNoticeLook(language, dark: true)
            T.expectEqual(light.text, text)
            T.expectEqual([rgb(light.background), rgb(light.color)], [pale, deep], text)
            T.expectEqual([rgb(dark.background), rgb(dark.color)], [deep, onDeep], text)
        }
        T.expect(!LanguageNoticeLook.isDark(RGBColor(red: 128, green: 128, blue: 128)))
        T.expect(LanguageNoticeLook.isDark(RGBColor(red: 127, green: 127, blue: 127)))
    }

    T.test("language notice: only by a caret, on a screen") {
        let screens = [CGRect(x: 0, y: 0, width: 1000, height: 800)]
        func takes(_ rect: CGRect) -> Bool { LanguageNoticeLook.takes(caret: rect, screens: screens) }
        T.expect(takes(CGRect(x: 10, y: 20, width: 1, height: 18)))
        T.expect(takes(CGRect(x: 10, y: 20, width: 0, height: 256)))
        T.expect(!takes(CGRect(x: 10, y: 20, width: 1, height: 257)), "a whole view")
        T.expect(!takes(CGRect(x: 10, y: 20, width: 1, height: 0)))
        T.expect(!takes(CGRect(x: 2000, y: 20, width: 1, height: 18)), "on no screen")
    }
}
