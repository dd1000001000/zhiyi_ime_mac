// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Voice input in the adapter (mac/ime/README.md "Voice input"), with a fake clock, client, voice
// key reader and timers. The expected behaviour is the Windows text service's
// (tsf/src/text_service_voice.cpp, _send_voice_key; docs/voice-input.md).

import CoreGraphics
import Foundation

@MainActor
final class VoiceRig {
    let rig: Rig
    let keys = FakeVoiceKeys()
    let timers = FakeTimers()
    /// What the keyboard says is held (the adapter's NSEvent.modifierFlags).
    final class Keyboard { var flags: ModifierFlags = [] }
    let keyboard = Keyboard()
    var heldFlags: ModifierFlags {
        get { keyboard.flags }
        set { keyboard.flags = newValue }
    }

    static let poll: TimeInterval = 0.1
    static let tick: TimeInterval = 0.03

    init(world: World = World(), label: String = "A", text: String = "") {
        rig = Rig(world: world, label: label, text: text, voiceKeys: keys, voiceTimers: timers,
                  modifierState: { [keyboard] in keyboard.flags })
        rig.activate()
    }

    var client: FakeTextClient { rig.client }
    var session: FakeBridgeSession { rig.session }
    var adapter: InputAdapter { rig.adapter }
    var polling: Bool { timers.running(Self.poll).count == 1 }
    var ticking: Bool { timers.running(Self.tick).count == 1 }

    /// The engine answers voice key codes with `state`, everything else as before.
    func engineAnswers(_ state: VoiceState) {
        session.responder = { call in
            guard case .key(let key) = call, (0x97...0x99).contains(key.virtualKey) else { return nil }
            var out = Out.idle(eaten: true)
            out.voiceState = state
            return out
        }
    }

    /// The voice key codes the engine got.
    var voiceCodes: [UInt32] {
        session.keys.map(\.virtualKey).filter { (0x97...0x99).contains($0) }
    }

    /// Starts a recording by the voice shortcut (the fake reader says that F9 is it).
    func startRecording() {
        engineAnswers(.listening)
        keys.onKeyDown = { _, send in
            _ = send(VoiceKeyCode.press)
            return true
        }
        rig.key(KC.v, Flags.controlDown)
        keys.onKeyDown = nil
        session.responder = nil
    }

    /// The next poll finds the recording done with `text`.
    func finish(_ text: String, commit: Bool = false) {
        session.voiceStatuses = [VoiceStatus(state: commit ? .doneCommit : .done, text: text)]
        timers.fire(Self.poll)
    }

    /// A recording with `text` in the input box while speaking (voice.text_in_box).
    func say(_ text: String) {
        if !adapter.isVoiceActive {
            rig.world.settings.voiceTextInBox = true
            startRecording()
            engineRecords()
        }
        hear(text)
    }

    /// The next poll finds the recording going on with `text` so far.
    func hear(_ text: String, _ state: VoiceState = .listening) {
        session.voiceStatuses = [VoiceStatus(state: state, text: text)]
        timers.fire(Self.poll)
        session.voiceStatuses = [VoiceStatus(state: state, text: text)]  // for a poll out of turn
    }

    /// The engine while a recording is on: every key is taken and does nothing, a modifier is the
    /// application's too.
    func engineRecords() {
        session.responder = { call in
            guard case .key(let key) = call else { return nil }
            let modifier = [VK.leftShift, VK.rightShift, VK.leftControl, VK.rightControl, VK.leftMenu,
                            VK.rightMenu].contains(key.virtualKey)
            var out = Out.idle(eaten: !modifier)
            out.voiceState = .listening
            return out
        }
    }

    /// A recording that has ended with `text` shown as marked text.
    func show(_ text: String) {
        startRecording()
        finish(text)
        session.forgetCalls()
        keys.forgetCalls()
    }
}

@MainActor
func registerVoiceTests() {
    typealias T = TestKit

    T.test("voice: without a voice key reader nothing of voice happens") {
        let timers = FakeTimers()
        let r = Rig(voiceTimers: timers)
        r.activate()
        r.key(KC.n)
        r.flagsChanged(KC.rightOption, Flags.rightOptionDown)
        r.flagsChanged(KC.rightOption, [])
        r.deactivate()
        T.expect(timers.made.isEmpty)
        T.expect(!r.session.has(.takeVoiceStatus(textInBox: false)))
        T.expect(!r.session.has(.cancelVoice))
        T.expect(!r.session.keys.contains { (0x97...0x99).contains($0.virtualKey) })
    }

    T.test("voice: the shortcut is consumed, the anchor given, and the state asked every 100 ms") {
        let v = VoiceRig(text: "ab")
        v.engineAnswers(.listening)
        v.keys.onKeyDown = { _, send in
            T.expectEqual(send(VoiceKeyCode.press), .listening)
            return true
        }
        let consumed = v.rig.key(KC.v, Flags.controlDown)
        T.expect(consumed)
        T.expectEqual(v.session.realKeys.map(\.virtualKey), [VoiceKeyCode.press])
        T.expectEqual(v.session.count(of: .setVoiceAnchor(FakeTextClient.defaultRect(index: 2), 5)), 1)
        T.expect(v.polling)
        T.expect(v.adapter.isVoiceActive)
        T.expectEqual(InputAdapter.voicePollInterval, 0.1)

        v.session.voiceStatuses = [VoiceStatus(state: .listening), VoiceStatus(state: .recognizing)]
        v.timers.fire(VoiceRig.poll)
        v.timers.fire(VoiceRig.poll)
        T.expect(v.polling)
        T.expectNil(v.adapter.shownVoiceText)
        v.finish("你好。")
        T.expect(!v.polling)
        T.expect(!v.adapter.isVoiceActive)
        T.expectEqual(v.adapter.shownVoiceText, "你好。")
        T.expectEqual(v.client.markedString, "你好。")
        T.expectEqual(v.client.insertedTexts, [])
        T.expectEqual(v.session.count(of: .cancelVoice), 0)
    }

    // Windows `_report_box_for_voice`: the engine lets a voice plugin hear the box it was last
    // told of, and the voice key types nothing.
    T.test("voice: a press after a password field tells the box before the engine gets the key") {
        let world = World()
        world.settings.contextReadUnits = ContextReader.maximumUnits
        world.settings.voicePluginChosen = true
        let v = VoiceRig(world: world, text: "ab")
        v.client.isSecureInputActive = true
        v.rig.flagsChanged(KC.rightOption, Flags.rightOptionDown)
        T.expect(v.session.has(.setPrivateInput(true)), "setup: the password field was reported")
        T.expectEqual(v.voiceCodes, [])
        v.client.isSecureInputActive = false
        v.session.forgetCalls()
        v.engineAnswers(.listening)
        v.keys.onModifier = { _, _, send in _ = send(VoiceKeyCode.press) }
        v.rig.flagsChanged(KC.rightOption, [])
        let calls = v.session.calls
        let lifted = calls.firstIndex(of: .setPrivateInput(false))
        let told = calls.firstIndex(of: .setContext("ab", textRead: true, newInputBox: false))
        let press = calls.firstIndex { call in
            if case .key(let key) = call { return key.virtualKey == VoiceKeyCode.press }
            return false
        }
        T.expect(lifted != nil && told != nil && press != nil, "\(calls)")
        if let lifted, let told, let press { T.expect(lifted < told && told < press, "\(calls)") }
    }

    // The context is wanted for the model, but no voice plugin is chosen: nothing would use the
    // text, so the press reads none (as on Windows). The private state is still lifted.
    T.test("voice: without a voice plugin a press reads no text, and still lifts the private state") {
        let world = World()
        world.settings.contextReadUnits = ContextReader.maximumUnits
        let v = VoiceRig(world: world, text: "ab")
        v.client.isSecureInputActive = true
        v.rig.flagsChanged(KC.rightOption, Flags.rightOptionDown)
        T.expect(v.session.has(.setPrivateInput(true)), "setup: the password field was reported")
        v.client.isSecureInputActive = false
        v.session.forgetCalls()
        v.engineAnswers(.listening)
        v.keys.onModifier = { _, _, send in _ = send(VoiceKeyCode.press) }
        v.rig.flagsChanged(KC.rightOption, [])
        T.expect(v.voiceCodes.contains(VoiceKeyCode.press))
        T.expect(v.session.has(.setPrivateInput(false)), "\(v.session.calls)")
        T.expect(!v.session.calls.contains { call in
            if case .setContext = call { return true }
            return false
        }, "\(v.session.calls)")
        T.expectEqual(v.client.totalTextReads, 0)
    }

    T.test("voice: a press while composing or recording does not tell the box again") {
        let world = World()
        world.settings.contextReadUnits = ContextReader.maximumUnits
        world.settings.voicePluginChosen = true
        let v = VoiceRig(world: world)
        @MainActor func reports() -> Int {
            v.session.calls.filter { call in
                if case .setContext = call { return true }
                return false
            }.count
        }
        v.startRecording()
        v.session.forgetCalls()
        v.engineAnswers(.recognizing)
        v.keys.onKeyDown = { _, send in
            _ = send(VoiceKeyCode.press)
            return true
        }
        v.rig.key(KC.v, Flags.controlDown)
        T.expectEqual(reports(), 0, "recording: the press stops it")

        let composing = VoiceRig(world: world, label: "B")
        composing.rig.startComposition("ni")
        composing.session.forgetCalls()
        composing.keys.onKeyDown = { _, send in
            _ = send(VoiceKeyCode.press)
            return true
        }
        composing.rig.key(KC.v, Flags.controlDown)
        T.expect(composing.voiceCodes.contains(VoiceKeyCode.press))
        T.expect(!composing.session.calls.contains { call in
            if case .setContext = call { return true }
            return false
        }, "composing: its first key told it")
    }

    T.test("voice: a key that is not the shortcut goes to the engine as usual") {
        let v = VoiceRig()
        v.rig.key(KC.n)
        T.expectEqual(v.keys.calls, [.keyDown(0x4E, [], isRepeat: false)])
        T.expectEqual(v.session.keyDowns.map(\.virtualKey), [0x4E])
        T.expect(v.timers.made.isEmpty)
    }

    T.test("voice: the press commits an open composition as the engine says") {
        let v = VoiceRig()
        v.rig.startComposition("ni")
        v.session.responder = { call in
            guard case .key(let key) = call, key.virtualKey == VoiceKeyCode.press else { return nil }
            var out = Out.commit("ni")
            out.voiceState = .listening
            return out
        }
        v.keys.onKeyDown = { _, send in
            _ = send(VoiceKeyCode.press)
            return true
        }
        v.rig.key(KC.v, Flags.controlDown)
        T.expectEqual(v.client.insertedTexts, ["ni"])
        T.expect(!v.adapter.isComposing)
        T.expect(v.polling)
    }

    T.test("voice: an engine that records nothing leaves no poll") {
        let v = VoiceRig()
        v.engineAnswers(.idle)
        v.keys.onKeyDown = { _, send in
            T.expectEqual(send(VoiceKeyCode.press), .idle)
            return true
        }
        v.rig.key(KC.v, Flags.controlDown)
        T.expect(!v.polling)
    }

    T.test("voice: the modifier of the voice shortcut is no tap") {
        let v = VoiceRig()
        v.rig.flagsChanged(KC.control, Flags.controlDown)
        let before = v.session.keys.count
        v.engineAnswers(.listening)
        v.keys.onKeyDown = { _, send in
            _ = send(VoiceKeyCode.press)
            return true
        }
        T.expect(v.rig.key(KC.v, Flags.controlDown))
        // The engine saw Control go down and never sees the shortcut's letter: it is told that
        // another key came, before the release would make a tap of it.
        T.expectEqual(Array(v.session.keys.dropFirst(before)).map(\.virtualKey),
                      [VoiceKeyCode.press, VK.noKey])
        T.expect(v.session.keys.last?.isKeyUp == true)
        v.rig.flagsChanged(KC.control, [])
    }

    T.test("voice: a modifier's tap and a press that lasted or moved the selection") {
        let v = VoiceRig(text: "abc")
        v.rig.flagsChanged(KC.rightOption, Flags.rightOptionDown)
        v.rig.world.now += 0.2
        v.rig.flagsChanged(KC.rightOption, [])
        T.expectEqual(v.keys.calls, [.modifier(VK.rightMenu, isDown: true, spoiled: false),
                                     .modifier(VK.rightMenu, isDown: false, spoiled: false)])
        v.keys.forgetCalls()
        v.rig.flagsChanged(KC.rightOption, Flags.rightOptionDown)
        v.rig.world.now += InputAdapter.tapTimeLimit + 0.1
        v.rig.flagsChanged(KC.rightOption, [])
        T.expectEqual(v.keys.calls.last, .modifier(VK.rightMenu, isDown: false, spoiled: true))
        v.keys.forgetCalls()
        v.rig.flagsChanged(KC.rightShift, Flags.rightShiftDown)
        v.client.userSelects(NSRange(location: 0, length: 2))
        v.rig.flagsChanged(KC.rightShift, [])
        T.expectEqual(v.keys.calls.last, .modifier(VK.rightShift, isDown: false, spoiled: true))
    }

    T.test("voice: a held modifier ticks, and the keyboard's state ends a press with no release") {
        let v = VoiceRig()
        v.keys.onModifier = { [unowned keys = v.keys] _, down, _ in keys.needsTicks = down }
        v.heldFlags = Flags.rightOptionDown
        v.rig.flagsChanged(KC.rightOption, Flags.rightOptionDown)
        T.expect(v.ticking)
        T.expectEqual(InputAdapter.voiceTickInterval, 0.03)

        var seen: [Bool] = []
        v.engineAnswers(.listening)
        v.keys.onTick = { held, send in
            seen.append(held(VK.rightMenu))
            seen.append(held(VK.leftMenu))
            if seen.count == 2 { _ = send(VoiceKeyCode.press) }
        }
        v.timers.fire(VoiceRig.tick)
        T.expectEqual(seen, [true, false])
        T.expectEqual(v.voiceCodes, [VoiceKeyCode.press])
        T.expect(v.polling)
        T.expect(v.ticking)

        // The key went up and no event said so.
        v.heldFlags = []
        v.engineAnswers(.recognizing)
        v.keys.onTick = { [unowned keys = v.keys] held, send in
            if !held(VK.rightMenu) {
                _ = send(VoiceKeyCode.release)
                keys.needsTicks = false
            }
        }
        v.timers.fire(VoiceRig.tick)
        T.expectEqual(v.voiceCodes, [VoiceKeyCode.press, VoiceKeyCode.release])
        T.expect(!v.ticking)
        T.expect(v.polling)
    }

    T.test("voice: the keyboard's bits of a modifier, with and without the physical key's") {
        T.expect(KeyMap.isModifierDown(VK.rightMenu, in: Flags.rightOptionDown))
        T.expect(!KeyMap.isModifierDown(VK.leftMenu, in: Flags.rightOptionDown))
        T.expect(KeyMap.isModifierDown(VK.leftMenu, in: [.option]))
        T.expect(KeyMap.isModifierDown(VK.rightShift, in: [.shift]))
        T.expect(!KeyMap.isModifierDown(VK.rightShift, in: Flags.shiftDown))
        T.expect(KeyMap.isModifierDown(VK.leftControl, in: Flags.controlDown))
        T.expect(!KeyMap.isModifierDown(VK.rightMenu, in: []))
        T.expect(!KeyMap.isModifierDown(0x41, in: Flags.optionDown))
    }

    T.test("voice: Command, Caps Lock and a Command shortcut are other keys") {
        let v = VoiceRig()
        v.rig.key(KC.c, Flags.commandDown)
        T.expectEqual(v.keys.calls, [.otherKey])
        v.keys.forgetCalls()
        v.rig.flagsChanged(KC.command, Flags.commandDown)
        T.expectEqual(v.keys.calls, [.otherKey])
        v.rig.flagsChanged(KC.command, [])
        v.keys.forgetCalls()
        v.rig.flagsChanged(KC.capsLock, [.capsLock])
        T.expectEqual(v.keys.calls, [.otherKey])
    }

    T.test("voice: no voice key code in secure input") {
        let v = VoiceRig()
        v.client.isSecureInputActive = true
        v.keys.onKeyDown = { _, send in
            _ = send(VoiceKeyCode.press)
            return true
        }
        T.expect(!v.rig.key(KC.v, Flags.controlDown))
        v.rig.flagsChanged(KC.rightOption, Flags.rightOptionDown)
        T.expectEqual(v.voiceCodes, [])
        T.expect(!v.keys.calls.contains { if case .keyDown = $0 { return true } else { return false } })
        T.expect(!v.keys.calls.contains { if case .modifier = $0 { return true } else { return false } })
        T.expect(!v.polling)
    }

    T.test("voice: secure input stops a held modifier at its next tick") {
        let v = VoiceRig()
        v.keys.onModifier = { [unowned keys = v.keys] _, down, _ in keys.needsTicks = down }
        v.rig.flagsChanged(KC.rightOption, Flags.rightOptionDown)
        v.client.isSecureInputActive = true
        v.keys.onTick = { _, send in _ = send(VoiceKeyCode.press) }
        v.keys.forgetCalls()
        v.timers.fire(VoiceRig.tick)
        T.expectEqual(v.voiceCodes, [])
        T.expectEqual(v.keys.calls, [.focusLost])
        T.expect(!v.ticking)
    }

    T.test("voice: a code is not sent when secure input came on just before it") {
        let v = VoiceRig()
        v.keys.onModifier = { [unowned keys = v.keys] _, down, _ in keys.needsTicks = down }
        v.rig.flagsChanged(KC.rightOption, Flags.rightOptionDown)
        v.engineAnswers(.listening)
        v.keys.onTick = { [unowned client = v.client] _, send in
            client.isSecureInputActive = true
            T.expectEqual(send(VoiceKeyCode.press), .idle)
        }
        v.timers.fire(VoiceRig.tick)
        T.expectEqual(v.voiceCodes, [])
        T.expect(!v.session.calls.contains { if case .setVoiceAnchor = $0 { return true } else { return false } })
        T.expect(!v.polling)
    }

    T.test("voice: secure input drops a recording, from the poll and from a key") {
        for byKey in [false, true] {
            let v = VoiceRig()
            v.startRecording()
            v.session.forgetCalls()
            v.client.isSecureInputActive = true
            v.session.voiceStatuses = [VoiceStatus(state: .done, text: "secret")]
            if byKey { v.rig.key(KC.n) } else { v.timers.fire(VoiceRig.poll) }
            T.expect(!v.polling, "byKey \(byKey)")
            T.expectEqual(v.session.count(of: .cancelVoice), 1, "byKey \(byKey)")
            // Asked once, so that the voice service says why; the text goes nowhere.
            T.expectEqual(v.session.count(of: .takeVoiceStatus(textInBox: false)), 1, "byKey \(byKey)")
            T.expectEqual(v.client.insertedTexts, [], "byKey \(byKey)")
            T.expect(!v.client.hasMarkedText, "byKey \(byKey)")
        }
    }

    T.test("voice: secure input removes shown text instead of keeping it") {
        let v = VoiceRig(text: "ab")
        v.show("你好")
        v.client.isSecureInputActive = true
        v.rig.key(KC.n)
        T.expectEqual(v.client.insertedTexts, [])
        T.expectEqual(v.client.string, "ab")
        T.expectNil(v.adapter.shownVoiceText)

        let w = VoiceRig(text: "ab")
        w.show("你好")
        w.client.isSecureInputActive = true
        w.rig.deactivate()
        T.expectEqual(w.client.insertedTexts, [])
        T.expectEqual(w.client.string, "ab")
    }

    T.test("voice: Backspace and Esc delete shown text and are consumed") {
        for code in [KC.delete, KC.escape] {
            let v = VoiceRig(text: "ab")
            v.show("你好")
            T.expect(v.rig.key(code), "\(code)")
            T.expectEqual(v.client.string, "ab", "\(code)")
            T.expectEqual(v.client.insertedTexts, [], "\(code)")
            T.expectEqual(v.session.realKeys.count, 0, "\(code)")
            T.expectNil(v.adapter.shownVoiceText)
            // The next one is an ordinary key again.
            v.rig.key(code)
            T.expectEqual(v.session.keyDowns.count, 1, "\(code)")
        }
    }

    // Issue #64 (Windows `_voiceUndoKey`): a held key that deleted the shown text must not go on
    // to delete what is before it.
    T.test("voice: a held Backspace or Esc that deleted shown text deletes nothing more") {
        for code in [KC.delete, KC.escape] {
            let v = VoiceRig(text: "ab")
            v.show("你好")
            T.expect(v.rig.key(code), "\(code)")
            for _ in 0..<3 { T.expect(v.rig.key(code, repeat: true), "\(code) repeat") }
            T.expectEqual(v.client.string, "ab", "\(code)")
            T.expectEqual(v.session.realKeys.count, 0, "no key reached the engine: \(code)")
            // A new press is the application's (the engine answers nothing).
            T.expect(!v.rig.key(code), "\(code) new press")
            T.expectEqual(v.session.keyDowns.count, 1, "\(code)")
        }
    }

    T.test("voice: another key between ends the held key's swallowing") {
        let v = VoiceRig(text: "ab")
        v.show("你好")
        T.expect(v.rig.key(KC.delete))
        v.rig.key(KC.left)
        let before = v.session.keyDowns.count
        // An auto-repeat of Backspace after another key goes on as usual.
        T.expect(!v.rig.key(KC.delete, repeat: true))
        T.expectEqual(v.session.keyDowns.count, before + 1)
    }

    T.test("voice: the swallowing is forgotten in another input box and on deactivation") {
        let v = VoiceRig(text: "ab")
        v.show("你好")
        T.expect(v.rig.key(KC.delete))
        v.rig.deactivate()
        v.rig.activate()
        let before = v.session.keyDowns.count
        T.expect(!v.rig.key(KC.delete, repeat: true))
        T.expectEqual(v.session.keyDowns.count, before + 1)
    }

    T.test("voice: Return keeps shown text and goes no further") {
        let v = VoiceRig(text: "ab")
        v.show("你好")
        T.expect(v.rig.key(KC.returnKey))
        T.expectEqual(v.client.string, "ab你好")
        T.expect(!v.client.hasMarkedText)
        T.expectEqual(v.session.realKeys.count, 0)
    }

    T.test("voice: Return and Backspace with a modifier keep shown text and go on") {
        for (code, flags) in [(KC.returnKey, Flags.shiftDown), (KC.delete, Flags.optionDown),
                              (KC.delete, Flags.commandDown)] {
            let v = VoiceRig()
            v.show("你好")
            v.rig.key(code, flags)
            T.expectEqual(v.client.insertedTexts, ["你好"], "\(code) \(flags.rawValue)")
            if !flags.contains(.command) {
                T.expectEqual(v.session.keyDowns.count, 1, "\(code) \(flags.rawValue)")
            }
        }
    }

    T.test("voice: any other key keeps shown text before the engine sees the key") {
        let v = VoiceRig()
        v.show("你好")
        let mark = v.rig.log.mark()
        v.rig.key(KC.n)
        let events = v.rig.log.since(mark)
        let insert = events.firstIndex { $0.insertedText == "你好" }
        let key = events.firstIndex { $0.engineKey?.virtualKey == 0x4E }
        T.expect(insert != nil && key != nil && insert! < key!, "\(events)")
        T.expectEqual(v.client.insertedTexts, ["你好"])
    }

    T.test("voice: a modifier or Caps Lock going down keeps shown text") {
        for (code, flags) in [(KC.shift, Flags.shiftDown), (KC.command, Flags.commandDown),
                              (KC.capsLock, ModifierFlags.capsLock)] {
            let v = VoiceRig()
            v.show("你好")
            v.rig.flagsChanged(code, flags)
            T.expectEqual(v.client.insertedTexts, ["你好"], "\(code)")
        }
    }

    T.test("voice: the release of the voice modifier leaves the text it made") {
        let v = VoiceRig()
        v.rig.flagsChanged(KC.rightOption, Flags.rightOptionDown)
        v.startRecording()
        v.finish("你好")
        v.rig.flagsChanged(KC.rightOption, [])
        T.expectEqual(v.adapter.shownVoiceText, "你好")
        T.expectEqual(v.client.insertedTexts, [])
    }

    T.test("voice: text of a pause is inserted at once") {
        let v = VoiceRig(text: "ab")
        v.startRecording()
        v.finish("你好", commit: true)
        T.expectEqual(v.client.string, "ab你好")
        T.expect(!v.client.hasMarkedText)
        T.expectNil(v.adapter.shownVoiceText)
        T.expect(!v.polling)
    }

    T.test("voice: no text, nothing shown; idle ends the poll without a cancel") {
        for state in [VoiceState.done, VoiceState.doneCommit, VoiceState.idle] {
            let v = VoiceRig(text: "ab")
            v.startRecording()
            v.session.voiceStatuses = [VoiceStatus(state: state)]
            v.timers.fire(VoiceRig.poll)
            T.expect(!v.polling, "\(state)")
            T.expectEqual(v.session.count(of: .cancelVoice), 0, "\(state)")
            T.expectEqual(v.client.string, "ab", "\(state)")
            T.expectEqual(v.client.clearCount, 0, "\(state)")
        }
    }

    T.test("voice: a client without marked text support gets the text inserted") {
        for invisible in [false, true] {
            let v = VoiceRig(text: "ab")
            if invisible { v.client.marksAreInvisible = true } else { v.client.reportsMarkedRange = false }
            v.startRecording()
            v.finish("你好")
            T.expectEqual(v.client.string, "ab你好", "invisible \(invisible)")
            T.expect(!v.client.hasMarkedText, "invisible \(invisible)")
            T.expectNil(v.adapter.shownVoiceText)
            // Backspace is the application's now.
            T.expect(!v.rig.key(KC.delete), "invisible \(invisible)")
        }
    }

    T.test("voice: commitComposition, a menu choice and close keep shown text") {
        let v = VoiceRig()
        v.show("你好")
        v.rig.commitComposition()
        T.expectEqual(v.client.insertedTexts, ["你好"])
        T.expectNil(v.adapter.shownVoiceText)

        let w = VoiceRig()
        w.show("你好")
        w.rig.menu(.english)
        T.expectEqual(w.client.insertedTexts.first, "你好")

        let x = VoiceRig()
        x.show("你好")
        x.adapter.close()
        T.expectEqual(x.client.insertedTexts, ["你好"])
    }

    T.test("voice: cancelComposition drops shown text") {
        let v = VoiceRig(text: "ab")
        v.show("你好")
        v.rig.cancelComposition()
        T.expectEqual(v.client.string, "ab")
        T.expectEqual(v.client.insertedTexts, [])
        T.expectNil(v.adapter.shownVoiceText)
    }

    T.test("voice: deactivation, commitComposition, a menu choice and close end a recording") {
        let endings: [(String, (VoiceRig) -> Void)] = [
            ("deactivate", { $0.rig.deactivate() }),
            ("commit", { $0.rig.commitComposition() }),
            ("cancel", { $0.rig.cancelComposition() }),
            ("menu", { $0.rig.menu(.english) }),
            ("close", { $0.adapter.close() }),
        ]
        for (name, end) in endings {
            let v = VoiceRig()
            v.startRecording()
            v.session.forgetCalls()
            v.keys.forgetCalls()
            end(v)
            T.expectEqual(v.session.count(of: .cancelVoice), 1, name)
            T.expect(!v.polling, name)
            T.expect(v.keys.count(.focusLost) >= 1, name)
            v.session.voiceStatuses = [VoiceStatus(state: .done, text: "late")]
            v.timers.fire(VoiceRig.poll)
            T.expectEqual(v.client.insertedTexts, [], name)
        }
    }

    T.test("voice: deactivation stops the ticks of a held modifier") {
        let v = VoiceRig()
        v.keys.onModifier = { [unowned keys = v.keys] _, down, _ in keys.needsTicks = down }
        v.rig.flagsChanged(KC.rightOption, Flags.rightOptionDown)
        T.expect(v.ticking)
        v.rig.deactivate()
        T.expect(!v.ticking)
    }

    T.test("voice: another input box of the same controller ends the recording") {
        let v = VoiceRig()
        v.startRecording()
        v.session.forgetCalls()
        let other = FakeTextClient(log: v.rig.log, name: "other")
        other.clientIdentifier = "other"
        _ = v.adapter.handleKeyDown(KeyInput(keyCode: KC.n, flags: [], isRepeat: false), client: other)
        T.expectEqual(v.session.count(of: .cancelVoice), 1)
        T.expect(!v.polling)
    }

    T.test("voice: another input box of the same controller keeps shown text in the old one") {
        let v = VoiceRig()
        v.show("你好")
        let other = FakeTextClient(log: v.rig.log, name: "other")
        other.clientIdentifier = "other"
        _ = v.adapter.handleKeyDown(KeyInput(keyCode: KC.n, flags: [], isRepeat: false), client: other)
        T.expectEqual(v.client.insertedTexts, ["你好"])
        T.expectEqual(other.insertedTexts, [])
    }

    T.test("voice: another controller taking the focus ends the recording and keeps shown text") {
        let first = VoiceRig()
        first.startRecording()
        first.session.forgetCalls()
        let second = VoiceRig(world: first.rig.world, label: "B")
        T.expectEqual(first.session.count(of: .cancelVoice), 1)
        T.expect(!first.polling)
        T.expectEqual(second.client.insertedTexts, [])

        let third = VoiceRig()
        third.show("你好")
        _ = VoiceRig(world: third.rig.world, label: "B")
        T.expectEqual(third.client.insertedTexts, ["你好"])
        T.expectNil(third.adapter.shownVoiceText)
    }

    T.test("voice: the caret moved away keeps the text where it is") {
        let v = VoiceRig(text: "abcdef")
        v.show("你好")
        v.client.userSelects(NSRange(location: 1, length: 0))
        // A plain Backspace after a click is the application's: the text was kept, not deleted.
        T.expect(!v.rig.key(KC.delete))
        T.expectEqual(v.client.string, "abcdef你好")
        T.expectEqual(v.client.insertedTexts, ["你好"])
    }

    T.test("voice: text the application took over is not inserted again") {
        for kept in [true, false] {
            let v = VoiceRig(text: "ab")
            v.show("你好")
            if kept { v.client.applicationUnmarksKeepingText() } else { v.client.applicationRemovesMarkedText() }
            v.rig.key(KC.n)
            T.expectEqual(v.client.insertedTexts, [], "kept \(kept)")
            T.expectEqual(v.client.string, kept ? "ab你好" : "ab", "kept \(kept)")
        }
    }

    T.test("voice: an engine that forgot the session ends the poll and keeps shown text") {
        let v = VoiceRig()
        v.show("你好")
        v.session.isDead = true
        v.rig.flagsChanged(KC.shift, [])
        v.rig.key(KC.n)
        T.expectEqual(v.client.insertedTexts, ["你好"])

        let w = VoiceRig()
        w.startRecording()
        w.session.isDead = true
        w.rig.key(KC.n)
        T.expectEqual(w.rig.sessions.count, 2)
        T.expect(!w.polling)
    }

    T.test("voice: no context is read while recording") {
        let v = VoiceRig(text: "ab")
        v.rig.world.settings.contextReadUnits = ContextReader.maximumUnits
        v.startRecording()
        v.session.forgetCalls()
        v.rig.key(KC.n)
        T.expect(!v.session.calls.contains { if case .setContext = $0 { return true } else { return false } })
    }
}
