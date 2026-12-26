// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// 改错: which text is taken, the keys of its window, the one replacement, and what the window shows.

import CoreGraphics
import Foundation

private let shortcut: ModifierFlags = Flags.controlDown.union(Flags.optionDown)

@MainActor
private func correctionWorld() -> World {
    let world = World()
    world.settings.correctionShortcut = KeyShortcut("Ctrl+Alt+G")
    world.settings.correction = CorrectionLimits(enabled: true, maxChars: 40, sentenceChars: 20, beforeChars: 6,
                                                 afterChars: 5)
    return world
}

@MainActor
private func correctionRig(_ text: String) -> Rig {
    let rig = Rig(world: correctionWorld(), text: text)
    rig.activate()
    return rig
}

extension Rig {
    @discardableResult
    fileprivate func correct() -> Bool { key(KC.g, shortcut) }

    fileprivate var begun: [SessionCall] {
        session.calls.filter { if case .beginCorrection = $0 { return true } else { return false } }
    }
    fileprivate var written: [SessionCall] {
        session.calls.filter { if case .correctionWritten = $0 { return true } else { return false } }
    }
    /// The window with `edits`, then Enter.
    fileprivate func correct(_ edits: [CorrectionEdit]) {
        correct()
        session.correctionAnswers = [VK.returnKey: .take]
        session.edits = edits
        key(KC.returnKey)
    }
    /// The adapter looks whether the application took the changes.
    fileprivate func lookAtWriting(_ times: Int = InputAdapter.correctionLooks) {
        for _ in 0..<times { watchTimers.fire(InputAdapter.correctionLookInterval) }
    }
    fileprivate func lookAtCorrection(_ times: Int = 1) {
        for _ in 0..<times { watchTimers.fire(InputAdapter.correctionWatchInterval) }
    }
}

private func edit(_ location: Int, _ length: Int, _ text: String) -> CorrectionEdit {
    CorrectionEdit(range: NSRange(location: location, length: length), text: text)
}

@MainActor
func registerCorrectionTests() {
    typealias T = TestKit

    T.test("correction: the shortcut as the settings write it") {
        T.expectEqual(KeyShortcut("Ctrl+Alt+G"), KeyShortcut(virtualKey: 0x47, modifiers: [.control, .alt]))
        T.expectEqual(KeyShortcut("Shift+F11"), KeyShortcut(virtualKey: 0x7A, modifiers: .shift))
        T.expectEqual(KeyShortcut("Ctrl+Space")?.virtualKey, 0x20)
        T.expectEqual(KeyShortcut("Ctrl+;")?.virtualKey, 0xBA)
        T.expectEqual(KeyShortcut("Alt+5")?.virtualKey, 0x35)
        for wrong in ["disabled", "", "Ctrl", "Ctrl+", "Ctrl+A+B", "F12", "Win+A"] { T.expectNil(KeyShortcut(wrong), wrong) }
        T.expect(KeyShortcut("Ctrl+A")!.matches(0x41, [.control, .capsLock]))
        T.expect(!KeyShortcut("Ctrl+A")!.matches(0x41, [.control, .shift]))
        let settings = AppSettings(runtimeJSON: "{\"shortcuts\":{\"correct\":\"Ctrl+Alt+G\"}}", uiLanguageIsChinese: true)
        T.expectEqual(settings.adapter.correctionShortcut?.virtualKey, 0x47)
        T.expectNil(AppSettings(runtimeJSON: "{\"shortcuts\":{\"correct\":\"disabled\"}}", uiLanguageIsChinese: true)
            .adapter.correctionShortcut)
    }

    T.test("correction: switched off the shortcut is an ordinary key") {
        let r = correctionRig("你好")
        r.world.settings.correction.enabled = false
        T.expect(!r.correct())
        T.expectEqual(r.begun, [])
        T.expect(r.session.keyDowns.contains { $0.virtualKey == 0x47 })
    }

    T.test("correction: the last sentence before the caret, with the text around it") {
        let r = correctionRig("第一句。我在再家。后面的字")
        r.client.userSelects(NSRange(location: 9, length: 0))
        T.expect(r.correct())
        T.expectEqual(r.begun, [.beginCorrection(.text, text: "我在再家。", before: "第一句。")])
        T.expect(r.session.has(.setTextAfterCaret("后面的字")), "with nothing else that reads it")
        T.expect(!r.session.keyDowns.contains { $0.virtualKey == 0x47 }, "the engine does not see the key")
        T.expect(r.adapter.isCorrecting)
    }

    T.test("correction: the selection, all of it") {
        let r = correctionRig("第一句。第二句。第三句")
        r.client.userSelects(NSRange(location: 1, length: 7))
        r.correct()
        T.expectEqual(r.begun, [.beginCorrection(.text, text: "一句。第二句。", before: "第")])
    }

    T.test("correction: why there is nothing to correct") {
        @MainActor func reason(_ text: String, _ change: @MainActor (Rig) -> Void) -> [SessionCall] {
            let r = correctionRig(text)
            change(r)
            T.expect(r.correct(), "the key is taken")
            return r.begun
        }
        func said(_ read: CorrectionRead) -> [SessionCall] { [.beginCorrection(read, text: "", before: "")] }
        T.expectEqual(reason("") { _ in }, said(.nothing))
        T.expectEqual(reason("  \n ") { _ in }, said(.nothing))
        T.expectEqual(reason("字\u{FFFC}") { _ in }, said(.nothing))
        T.expectEqual(reason(String(repeating: "字", count: 41)) {
            $0.client.userSelects(NSRange(location: 0, length: 41))
        }, said(.tooLong))
        T.expectEqual(reason("你好") { $0.client.textReadable = false }, said(.unreadable))
        T.expectEqual(reason("你好") { $0.client.reportsSelection = false }, said(.unreadable))
        T.expectEqual(reason("你\u{0}好") { _ in }, said(.unreadable))
        T.expectEqual(reason("你好") { $0.client.isSecureInputActive = true }, said(.privateBox))
        T.expectEqual(reason("你好") { $0.startComposition("ni") }, said(.busy))
    }

    T.test("correction: no text of a terminal or a password field is read") {
        for secure in [false, true] {
            let r = correctionRig("ls -l")
            if secure { r.client.isSecureInputActive = true } else { r.client.bundleIdentifier = "com.apple.Terminal" }
            r.correct()
            T.expectEqual(r.begun, [.beginCorrection(secure ? .privateBox : .unreadable, text: "", before: "")])
            T.expectEqual(r.client.totalTextReads, 0)
        }
    }

    T.test("correction: a client that answers with another text the second time") {
        let r = correctionRig("你好吗")
        var asked = 0
        r.client.textAnswer = { _, text in
            asked += 1
            return asked == 1 ? text : text.map { String($0.reversed()) }
        }
        r.correct()
        T.expectEqual(r.begun, [.beginCorrection(.unreadable, text: "", before: "")])
    }

    T.test("correction: Enter writes one replacement and leaves the caret behind the text") {
        let r = correctionRig("甲。我在再家他得书")
        r.client.bundleIdentifier = "org.example.editor"
        r.correct()
        r.session.correctionAnswers = [VK.returnKey: .take]
        r.session.edits = [edit(1, 1, "再"), edit(5, 1, "的")]
        T.expect(r.key(KC.returnKey))
        T.expectEqual(r.client.string, "甲。我再再家他的书")
        T.expectEqual(r.client.insertedTexts, ["再再家他的书"], "one change for the application")
        T.expectEqual(r.client.insertReplacementRanges, [NSRange(location: 3, length: 6)])
        T.expectEqual(r.client.selection, NSRange(location: 9, length: 0))
        T.expectEqual(r.written, [.correctionWritten(.done)])
        T.expect(!r.adapter.isCorrecting)
        let calls = r.session.calls.count
        T.expect(r.key(KC.returnKey, repeat: true), "held, it sends no message")
        T.expectEqual(r.session.calls.count, calls)
        r.answerKeyDowns([Out.idle()])
        T.expect(!r.key(KC.returnKey), "a new press is the application's")
    }

    T.test("correction: a selection is replaced whole") {
        let r = correctionRig("我在再家了")
        r.client.bundleIdentifier = "org.example.editor"
        r.client.userSelects(NSRange(location: 0, length: 4))
        r.correct()
        r.session.correctionAnswers = [VK.returnKey: .take]
        r.session.edits = [edit(1, 1, "")]
        r.key(KC.returnKey)
        T.expectEqual(r.client.insertReplacementRanges, [NSRange(location: 0, length: 4)])
        T.expectEqual(r.client.string, "我再家了")
        T.expectEqual(r.client.selection, NSRange(location: 3, length: 0))
    }

    T.test("correction: a text that changed is not written, one that is refused says so") {
        let changed = correctionRig("我在再家")
        changed.correct()
        changed.session.correctionAnswers = [VK.returnKey: .take]
        changed.session.edits = [edit(1, 1, "")]
        changed.client.setText("你在再家")
        changed.key(KC.returnKey)
        T.expectEqual(changed.client.insertedTexts, [])
        T.expectEqual(changed.written, [.correctionWritten(.changed)])
        T.expect(changed.adapter.isCorrecting, "the window says it")

        let refused = correctionRig("我在再家")
        refused.correct()
        refused.session.correctionAnswers = [VK.returnKey: .take]
        refused.session.edits = [edit(1, 1, "")]
        refused.client.textAnswer = { range, text in range.length == 4 ? "我在再家" : nil }
        refused.key(KC.returnKey)
        T.expectEqual(refused.written, [], "it may only be late")
        refused.lookAtWriting()
        T.expectEqual(refused.written, [.correctionWritten(.failed)])
        T.expect(refused.adapter.isCorrecting)
        refused.lookAtCorrection(3)
        T.expect(refused.adapter.isCorrecting, "the message stays until it is closed")
    }

    T.test("correction: an application that knows only the text around the caret") {
        for text in [String(repeating: "很长的话，", count: 6) + "我在再家", String(repeating: "😀", count: 15) + "我在再家"] {
            let r = correctionRig(text)
            r.client.bundleIdentifier = "org.example.browser"
            r.client.knownAround = 13
            r.world.settings.correction.sentenceChars = 30
            r.correct()
            guard case .beginCorrection(let read, let found, _)? = r.begun.first else { return T.expect(false) }
            T.expectEqual(read, .text)
            T.expect(found.hasSuffix("我在再家") && !found.contains("\u{FFFD}"), found)
        }
        let r = correctionRig("第一二三四五六七八句。我在再家")
        r.client.knownAround = 8
        r.correct()
        T.expectEqual(r.begun, [.beginCorrection(.text, text: "我在再家", before: "七八句。")], "what precedes too")
    }

    T.test("correction: an application that shows the change only later") {
        for selected in [false, true] {
            let r = correctionRig("我在再家")
            r.client.bundleIdentifier = "org.example.browser"
            r.client.isLate = true
            if selected { r.client.userSelects(NSRange(location: 0, length: 4)) }
            r.correct([edit(1, 1, "")])
            T.expectEqual(r.written, [])
            T.expect(r.adapter.isCorrecting)
            T.expect(r.key(KC.returnKey), "a second Enter is not a new line")
            r.session.correctionApplyRequested?()
            r.lookAtWriting(3)
            r.lookAtCorrection(3)
            T.expectEqual(r.written, [])
            r.client.isLate = false
            r.lookAtWriting(1)
            T.expectEqual(r.written, [.correctionWritten(.done)])
            T.expectEqual(r.client.string, "我再家")
            T.expectEqual(r.client.insertedTexts.count, 1)
            T.expect(!r.adapter.isCorrecting)
            T.expect(r.watchTimers.running(InputAdapter.correctionLookInterval).isEmpty)
        }
    }

    T.test("correction: a long selection, of which only the end is seen afterwards") {
        for new in ["", "在"] {  // shorter, and as long as before
            let r = correctionRig("我在再" + String(repeating: "家", count: 30))
            r.client.bundleIdentifier = "org.example.browser"
            r.client.knownAround = 10
            r.client.isLate = true
            r.client.userSelects(NSRange(location: 0, length: 33))
            r.correct([edit(2, 1, new)])
            r.lookAtWriting(2)
            T.expectEqual(r.written, [])
            r.client.isLate = false
            r.lookAtWriting(1)
            T.expectEqual(r.written, [.correctionWritten(.done)])
        }
    }

    T.test("correction: another key while the change is awaited does its own work") {
        let r = correctionRig("我在再家")
        r.client.bundleIdentifier = "org.example.browser"
        r.client.isLate = true
        r.correct([edit(1, 1, "")])
        r.client.isLate = false
        r.startComposition("ni")
        T.expect(!r.adapter.isCorrecting)
        T.expectEqual(r.client.markedString, "ni")
        r.lookAtWriting()
        T.expectEqual(r.client.markedString, "ni")
        T.expectEqual(r.written, [])
    }

    T.test("correction: an application that ignores the range is written to only once") {
        let r = correctionRig("我在再家")
        r.client.bundleIdentifier = "org.example.old"
        r.client.ignoresRanges = true
        r.correct([edit(1, 1, "")])
        r.lookAtWriting()
        T.expectEqual(r.written, [.correctionWritten(.failed)])
        T.expectEqual(r.client.insertedTexts.count, 1)
        r.key(KC.escape)
        r.client.setText("我在再家")
        r.correct([edit(1, 1, "")])
        T.expectEqual(r.written.last, .correctionWritten(.failed))
        T.expectEqual(r.client.insertedTexts.count, 1, "not again")
        // What is selected is replaced all the same.
        r.key(KC.escape)
        r.client.userSelects(NSRange(location: 0, length: 4))
        r.correct([edit(1, 1, "")])
        T.expectEqual(r.client.string, "我再家")
        T.expectEqual(r.written.last, .correctionWritten(.done))
    }

    T.test("correction: only the changed part where a range is known to be followed") {
        for bundle in ["com.apple.TextEdit", "org.example.editor"] {
            let r = correctionRig("看这里我在再家他得书了")
            r.client.bundleIdentifier = bundle
            r.registry.caretMoves["org.example.editor"] = true
            r.client.userSelects(NSRange(location: 0, length: 11))
            r.correct([edit(4, 1, ""), edit(8, 1, "的")])
            T.expectEqual(r.client.insertReplacementRanges.first, NSRange(location: 4, length: 5))
            T.expectEqual(r.client.string, "看这里我再家他的书了")
            T.expectEqual(r.client.selection, NSRange(location: 10, length: 0))
            T.expectEqual(r.written, [.correctionWritten(.done)])
        }
    }

    T.test("correction: a key handed over while the application is asked is not written over") {
        let r = correctionRig("我在再家")
        r.correct()
        r.session.correctionAnswers = [VK.returnKey: .take]
        r.session.edits = [edit(1, 1, "")]
        // Asked once whether the selection is still there for the key, then for the writing.
        r.client.whileAsked = (.text, { r.startComposition("ni") })
        r.key(KC.returnKey)
        T.expectEqual(r.client.insertedTexts, [])
        T.expectEqual(r.client.markedString, "ni")
        T.expect(r.adapter.isComposing && !r.adapter.isCorrecting)
    }

    T.test("correction: its keys make a combination of a voice modifier that is held") {
        let keys = FakeVoiceKeys()
        let r = Rig(world: correctionWorld(), text: "你好", voiceKeys: keys, voiceTimers: FakeTimers())
        r.activate()
        r.correct()
        T.expectEqual(keys.count(.otherKey), 1)
    }

    T.test("correction: the message while something is typed keeps clear of the candidates") {
        let r = correctionRig("你好")
        r.window.frame = CGRect(x: 90, y: 200, width: 300, height: 90)
        r.startComposition("ni")
        r.correct()
        T.expect(r.session.correctionRect?.contains(CGRect(x: 90, y: 200, width: 300, height: 90)) == true)
    }

    T.test("correction: an application that does not tell where the text is: the window goes by the caret") {
        // As in a Chromium application: `textRect` gives nothing, the caret is known.
        let r = correctionRig("我门去公司")
        r.client.lineRectProvider = { $0 == 5 ? CGRect(x: 323, y: 716, width: 1, height: 24) : nil }
        r.correct()
        T.expectEqual(r.session.correctionRect, CGRect(x: 323, y: 716, width: 1, height: 24))
    }

    T.test("correction: a rectangle InputMethodKit did not fill in is no place") {
        let asked = NSRange(location: 0, length: 20)
        let good = CGRect(x: 305, y: 600, width: 348, height: 21)
        T.expectEqual(checkedTextRect(good, of: asked, actual: asked), good)
        T.expectEqual(checkedTextRect(good, of: asked, actual: NSRange(location: 0, length: 9)), good)
        // Seen in Electron 45: InputMethodKit's answer for every range.
        let unset = CGRect(origin: CGPoint(x: 1.6e-314, y: 0), size: CGSize(width: 0, height: -1))
        T.expect(checkedTextRect(unset, of: asked, actual: NSRange(location: 0, length: 0)) == nil)
        T.expect(checkedTextRect(unset, of: asked, actual: asked) == nil)
        T.expect(checkedTextRect(good, of: asked, actual: NSRange(location: 0, length: 0)) == nil)
        T.expect(checkedTextRect(good, of: asked, actual: NSRange(location: NSNotFound, length: 0)) == nil)
        T.expect(checkedTextRect(good, of: asked, actual: NSRange(location: 30, length: 5)) == nil)
        let endless = CGRect(x: CGFloat.infinity, y: 0, width: 1, height: 21)
        T.expect(checkedTextRect(endless, of: asked, actual: asked) == nil)
    }

    T.test("correction: edits that do not fit are not written") {
        let target = CorrectionTarget(selection: NSRange(location: 4, length: 0), range: NSRange(location: 0, length: 4),
                                      text: "我在再家")
        T.expectNil(target.replacement(for: []))
        T.expectNil(target.replacement(for: [edit(3, 2, "x")]))
        T.expectNil(target.replacement(for: [edit(2, 1, "x"), edit(1, 1, "y")]))
        T.expectEqual(target.replacement(for: [edit(1, 0, "们")]), edit(1, 3, "们在再家"))
    }

    T.test("correction: the keys of the window") {
        let r = correctionRig("我在再家")
        r.correct()
        r.session.correctionAnswers = [VK.space: .eaten, VK.left: .eaten, 0x30: .eaten, 0x31: .eaten]
        let downs = r.session.keyDowns.count
        for (code, flags) in [(KC.space, ModifierFlags()), (KC.left, .numericPad), (82, .numericPad), (83, .numericPad), (KC.digit0, ModifierFlags()), (KC.digit1, ModifierFlags())] as [(UInt16, ModifierFlags)] {
            T.expect(r.key(code, flags))
        }
        T.expectEqual(r.session.calls.filter { $0 == .correctionKey(0x31) }.count, 2, "the keypad's 1 is a 1")
        T.expectEqual(r.session.calls.filter { $0 == .correctionKey(0x30) }.count, 2, "0 stays in the window too")
        T.expect(r.adapter.isCorrecting)
        T.expectEqual(r.session.keyDowns.count, downs, "none for the engine")
        // A held digit does not switch on and off, a held arrow goes on.
        r.session.forgetCalls()
        T.expect(r.key(KC.digit1, repeat: true))
        T.expectEqual(r.session.count(of: .correctionKey(0x31)), 0)
        r.key(KC.left)
        r.key(KC.left, repeat: true)
        T.expectEqual(r.session.count(of: .correctionKey(VK.left)), 2)
        // Esc closes and is used up.
        T.expect(r.key(KC.escape))
        T.expect(!r.adapter.isCorrecting)
    }

    T.test("correction: any other key closes the window and does its own work") {
        for flags in [ModifierFlags(), Flags.shiftDown, Flags.commandDown] {
            let r = correctionRig("我在再家")
            r.correct()
            r.key(flags.isEmpty ? KC.a : KC.returnKey, flags)
            T.expect(!r.adapter.isCorrecting)
            T.expectEqual(r.written, [])
        }
        let r = correctionRig("我在再家")
        r.correct()
        r.startComposition("ni")
        T.expectEqual(r.client.markedString, "ni")
        T.expect(!r.adapter.isCorrecting)
    }

    T.test("correction: the shortcut again closes it, held it does nothing more") {
        let r = correctionRig("我在再家")
        r.correct()
        T.expect(r.key(KC.g, shortcut, repeat: true))
        T.expect(r.adapter.isCorrecting)
        T.expect(r.correct())
        T.expect(!r.adapter.isCorrecting)
        T.expectEqual(r.begun.count, 1)
    }

    T.test("correction: it closes when the selection moves, the field is left or the system changes") {
        let r = correctionRig("我在再家")
        r.correct()
        r.lookAtCorrection(3)
        T.expect(r.adapter.isCorrecting)
        r.client.userSelects(NSRange(location: 1, length: 0))
        r.lookAtCorrection()
        T.expect(r.adapter.isCorrecting, "one look may come at a bad moment")
        r.lookAtCorrection()
        T.expect(!r.adapter.isCorrecting)
        r.correct()
        r.client.userSelects(NSRange(location: 2, length: 0))
        r.session.correctionAnswers = [VK.returnKey: .take]
        r.answerKeyDowns([Out.idle()])
        T.expect(!r.key(KC.returnKey), "a key after a move is not for the window")
        T.expect(!r.adapter.isCorrecting)
        r.correct()
        r.deactivate()
        T.expect(!r.adapter.isCorrecting)
        r.activate()
        r.correct()
        let session = r.session
        r.adapter.close()
        T.expect(!session.correctionOpen && session.correctionApplyRequested == nil)
    }

    T.test("correction: Replace clicked writes as Enter does") {
        let r = correctionRig("我在再家")
        r.correct()
        r.session.edits = [edit(1, 1, "")]
        r.session.correctionApplyRequested?()
        T.expectEqual(r.client.string, "我再家")
        T.expectEqual(r.written, [.correctionWritten(.done)])
        r.session.correctionApplyRequested?()
        T.expectEqual(r.client.insertedTexts.count, 1, "nothing without a window")
    }

    T.test("correction: an application that ends the composition from inside the insertion") {
        let r = correctionRig("我在再家")
        r.correct()
        r.session.correctionAnswers = [VK.returnKey: .take]
        r.session.edits = [edit(1, 1, "")]
        r.client.onInsertText = { _ in r.commitComposition() }
        r.key(KC.returnKey)
        T.expectEqual(r.client.string, "我再家")
        T.expectEqual(r.written, [.correctionWritten(.done)])
    }

    T.test("correction: all of a voice text just put in is taken, until another key") {
        @MainActor func rig(_: Void = ()) -> (Rig, FakeVoiceKeys, FakeTimers) {
            let world = correctionWorld()
            let keys = FakeVoiceKeys()
            let timers = FakeTimers()
            let r = Rig(world: world, text: "先前。", voiceKeys: keys, voiceTimers: timers)
            r.activate()
            return (r, keys, timers)
        }
        @MainActor func speak(_ r: Rig, _ keys: FakeVoiceKeys, _ timers: FakeTimers, _ text: String, commit: Bool) {
            r.session.responder = { call in
                guard case .key(let key) = call, (0x97...0x99).contains(key.virtualKey) else { return nil }
                var out = Out.idle(eaten: true)
                out.voiceState = .listening
                return out
            }
            keys.onKeyDown = { _, send in
                _ = send(VoiceKeyCode.press)
                return true
            }
            r.key(KC.v, Flags.controlDown)
            keys.onKeyDown = nil
            r.session.responder = nil
            r.session.voiceStatuses = [VoiceStatus(state: commit ? .doneCommit : .done, text: text)]
            timers.fire(0.1)
        }
        for commit in [true, false] {
            let (r, keys, timers) = rig()
            speak(r, keys, timers, "一句。两句。", commit: commit)
            r.correct()
            T.expectEqual(r.client.string, "先前。一句。两句。")
            T.expectNil(r.client.markedString)
            T.expectEqual(r.begun, [.beginCorrection(.text, text: "一句。两句。", before: "先前。")], "commit \(commit)")
        }
        let (r, keys, timers) = rig()
        speak(r, keys, timers, "一句。两句。", commit: true)
        r.key(KC.shift, [])
        r.correct()
        T.expectEqual(r.begun, [.beginCorrection(.text, text: "两句。", before: "先前。一句。")], "after another key the sentence")
    }

    T.test("correction: while a recording runs the window says so") {
        let keys = FakeVoiceKeys()
        let r = Rig(world: correctionWorld(), text: "你好", voiceKeys: keys, voiceTimers: FakeTimers())
        r.activate()
        r.session.responder = { call in
            guard case .key(let key) = call, (0x97...0x99).contains(key.virtualKey) else { return nil }
            var out = Out.idle(eaten: true)
            out.voiceState = .listening
            return out
        }
        keys.onKeyDown = { _, send in
            _ = send(VoiceKeyCode.press)
            return true
        }
        r.key(KC.v, Flags.controlDown)
        keys.onKeyDown = nil
        T.expect(r.adapter.isVoiceActive, "setup")
        r.correct()
        T.expectEqual(r.begun, [.beginCorrection(.busy, text: "", before: "")])
        // The message takes no key: Return goes on, and closes it.
        let asked = r.session.calls.filter { if case .correctionKey = $0 { return true } else { return false } }.count
        T.expect(!r.key(KC.returnKey), "Return is the application's")
        T.expectEqual(r.session.calls.filter { if case .correctionKey = $0 { return true } else { return false } }.count, asked)
        T.expect(!r.session.correctionOpen)
    }

    // MARK: The window

    T.test("correction window: the bottom row") {
        var view = CorrectionContent()
        view.labels = CorrectionLabels(apply: "替换", cancel: "关闭", copy: "复制", skipOne: "跳过某处", skipThis: "跳过",
                                       restoreThis: "恢复", select: "选择", space: "空格")
        func row() -> [String] { CorrectionRowPart.row(of: view).map { "\($0.key)|\($0.label)" } }
        view.notice = "没有文字"
        T.expectEqual(row(), ["|没有文字"], "a notice alone has no keys")
        view.shownText = "字"
        view.working = true
        view.changesOn = [true]
        T.expectEqual(row(), ["|没有文字", "Esc|关闭"])
        view.working = false
        view.notice = ""
        view.canApply = true
        T.expectEqual(row(), ["Enter|替换", "1|跳过", "Esc|关闭"])
        view.changesOn = [false]
        T.expectEqual(row(), ["Enter|替换", "1|恢复", "Esc|关闭"])
        view.changesOn = [true, true, false]
        T.expectEqual(row(), ["Enter|替换", "1–3|跳过某处", "Esc|关闭"])
        view.changesOn = Array(repeating: true, count: 10)
        T.expectEqual(row(), ["Enter|替换", "← →|选择", "空格|跳过", "Esc|关闭"])
        view.changesOn[4] = false
        view.current = 4
        T.expectEqual(row(), ["Enter|替换", "← →|选择", "空格|恢复", "Esc|关闭"])
        view.canApply = false
        view.canCopy = true
        T.expectEqual(row(), ["复制|", "Esc|关闭"])
    }

    T.test("correction window: what a screen reader is told") {
        var view = CorrectionContent()
        view.shownText = "在再得的"
        view.runs = (0..<4).map {
            CorrectionRun(range: NSRange(location: $0, length: 1), kind: $0 % 2 == 0 ? .removed : .added, change: $0 / 2)
        }
        view.labels.skipThis = "不改这处"
        view.changesOn = [true, true]
        T.expectEqual(view.announcement(before: []), "1: 在 → 再, 2: 得 → 的")
        view.current = 0
        T.expectEqual(view.announcement(before: [true, true]), "1: 在 → 再")
        view.changesOn = [false, true]
        T.expectEqual(view.announcement(before: [true, true]), "1: 在 → 再, 不改这处")
        T.expectEqual(view.announcement(before: [false, false]), "2: 得 → 的", "a digit, not the present one")
        view.current = -1
        view.notice = "有 1 段没改成"
        T.expectEqual(view.announcement(before: [false, true]), "有 1 段没改成")
    }

    T.test("correction window: size and scrolling") {
        let screen = CGSize(width: 1000, height: 500)
        let small = CorrectionLayout(text: CGSize(width: 100, height: 20), textSize: 18, rowWidth: 200, screen: screen)
        T.expectEqual(small.size, CGSize(width: 232, height: 78))
        T.expect(small.scrollBar(at: 0) == nil)
        T.expectEqual(CorrectionLayout(text: nil, textSize: 18, rowWidth: 100, screen: screen).size,
                      CGSize(width: 132, height: 50))
        let long = CorrectionLayout(text: CGSize(width: 900, height: 1000), textSize: 18, rowWidth: 200, screen: screen)
        T.expectEqual(long.size, CGSize(width: 560, height: 300))
        T.expectEqual(long.seen, 242)
        T.expectEqual(long.scroll(-5), 0)
        T.expectEqual(long.scroll(5000), 758)
        T.expectEqual(long.scroll(0, reveal: 500...520), 278)
        T.expectEqual(long.scroll(600, reveal: 500...520), 500)
        T.expectEqual(long.scroll(300, reveal: 500...520), 300)
        T.expectEqual(CorrectionLayout.textSize(fontPoints: 4), 12)
        T.expectEqual(CorrectionLayout.textSize(fontPoints: 72), 40)
    }
}
