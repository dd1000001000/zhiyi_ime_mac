// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The state indicator ("中" / "英" / "大写" by the caret when the state changes, README Key model
// step 10) and how it interacts with focus.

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

    T.test("indicator: the first state seen after activation is not announced") {
        let r = Rig()
        r.initialStatus = english()
        r.activate()
        r.answerKeyDowns([Out.idle(eaten: false, ime: english())])
        r.key(KC.a)
        T.expect(r.indicator.shown.isEmpty, "\(r.indicator.texts)")
    }

    T.test("indicator: a state that does not change is not announced, key after key") {
        let r = Rig()
        r.answerKeyDowns((0..<6).map { _ in Out.composing("n", candidates: ["你"]) })
        for _ in 0..<6 { r.key(KC.n) }
        T.expect(r.indicator.shown.isEmpty)
    }

    T.test("indicator: Chinese to English shows 英 by the caret, back shows 中") {
        let r = Rig(text: "abc")
        r.answerKeyDowns([Out.idle(eaten: false), Out.idle(eaten: true, ime: english()),
                          Out.idle(eaten: true, ime: ImeStatus())])
        r.key(KC.a)
        T.expect(r.indicator.shown.isEmpty)
        r.key(KC.b)
        T.expectEqual(r.indicator.texts, ["英"])
        T.expectEqual(r.indicator.shown.last?.level, r.client.windowLevel)
        if let rect = r.indicator.shown.last?.rect {
            T.expect(r.client.lineRectRequests.contains { FakeTextClient.defaultRect(index: $0) == rect },
                     "the rectangle is one the client gave for the caret")
        }
        r.key(KC.c)
        T.expectEqual(r.indicator.texts, ["英", "中"])
    }

    T.test("indicator: Caps Lock on shows 大写; off shows the mode again") {
        let r = Rig()
        r.answerKeyDowns([Out.idle(eaten: false), Out.idle(eaten: true, ime: withCaps()),
                          Out.idle(eaten: true, ime: ImeStatus())])
        r.key(KC.a)
        r.key(KC.b)
        T.expectEqual(r.indicator.texts, ["大写"])
        r.key(KC.c)
        T.expectEqual(r.indicator.texts.count, 2)
        T.expect(r.indicator.texts.last != "大写")
        T.expect(r.indicator.texts.last?.isEmpty == false)
    }

    T.test("indicator: a Shift tap with the model engine shows 英, and a second tap 中") {
        let r = Rig(model: true)
        r.activate()
        r.flagsChanged(KC.shift, Flags.shiftDown)
        T.expect(r.indicator.shown.isEmpty, "a key down changes nothing")
        r.flagsChanged(KC.shift, [])
        T.expectEqual(r.indicator.texts, ["英"])
        r.flagsChanged(KC.shift, Flags.shiftDown)
        r.flagsChanged(KC.shift, [])
        T.expectEqual(r.indicator.texts, ["英", "中"])
    }

    T.test("indicator: Caps Lock through flagsChanged shows 大写") {
        let r = Rig(model: true)
        r.activate()
        r.flagsChanged(KC.capsLock, [.capsLock])
        T.expectEqual(r.indicator.texts, ["大写"])
    }

    T.test("indicator: an engine answer to a menu command is announced too") {
        let r = Rig(model: true)
        r.activate()
        r.menu(.english)
        T.expectEqual(r.indicator.texts, ["英"])
    }

    T.test("indicator: after a new activation the first state is the baseline again") {
        let r = Rig()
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

    T.test("indicator: it is hidden when the input method loses the focus") {
        let r = Rig()
        r.activate()
        r.deactivate()
        T.expect(r.indicator.hideCount >= 1)
    }

    T.test("indicator: with an English interface the state is still announced, in some words") {
        let r = Rig(text: "abc")
        r.world.settings.uiLanguageIsChinese = false
        r.answerKeyDowns([Out.idle(eaten: false), Out.idle(eaten: true, ime: english())])
        r.key(KC.a)
        r.key(KC.b)
        T.expectEqual(r.indicator.shown.count, 1)
        T.expect(r.indicator.texts.first?.isEmpty == false)
    }

    T.test("indicator: an engine that is not running is announced at most once, keys pass through") {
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

    T.test("indicator: an adapter that was never activated also stores its first state without showing it") {
        let r = Rig()
        r.initialStatus = english()
        r.onNewSession = { $0.downScript = [Out.idle(eaten: false, ime: english())] }
        r.key(KC.a)
        T.expect(r.indicator.shown.isEmpty, "\(r.indicator.texts)")
    }
}
