// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Modifier keys (flagsChanged), the Shift / Ctrl tap and its cancellation, Caps Lock
// (README "Key model"). The tap itself is recognised by the engine: tests that
// need that use the model engine (ModelEngine.swift), which counts a tap exactly as the plan
// describes it, so they check the adapter and the engine's contract together.

import Foundation

@MainActor
func registerModifierTests() {
    typealias T = TestKit

    func noKeys(_ keys: [EngineKey]) -> [EngineKey] { keys.filter { $0.virtualKey != VK.noKey } }

    // MARK: flagsChanged to engine keys

    T.test("modifier: Shift down and up are one key down and one key up, and are not eaten") {
        let r = Rig()
        r.ensureSession()
        T.expect(!r.flagsChanged(KC.shift, Flags.shiftDown))
        T.expect(!r.flagsChanged(KC.shift, []))
        let keys = noKeys(r.session.keys)
        T.expectEqual(keys.count, 2)
        guard keys.count == 2 else { return }
        T.expectEqual(keys[0].virtualKey, VK.leftShift)
        T.expectEqual(keys[0].modifiers, [.shift])
        T.expect(!keys[0].isKeyUp)
        T.expectEqual(keys[1].virtualKey, VK.leftShift)
        T.expectEqual(keys[1].modifiers, [])
        T.expect(keys[1].isKeyUp)
    }

    T.test("modifier: the six modifier keys, down and up, with the modifier state after the event") {
        let cases: [(UInt16, ModifierFlags, UInt32, EngineModifiers)] = [
            (KC.shift, Flags.shiftDown, VK.leftShift, [.shift]),
            (KC.rightShift, Flags.rightShiftDown, VK.rightShift, [.shift]),
            (KC.control, Flags.controlDown, VK.leftControl, [.control]),
            (KC.rightControl, Flags.rightControlDown, VK.rightControl, [.control]),
            (KC.option, Flags.optionDown, VK.leftMenu, [.alt]),
            (KC.rightOption, Flags.rightOptionDown, VK.rightMenu, [.alt]),
        ]
        for (code, flags, vk, mods) in cases {
            let r = Rig()
            r.ensureSession()
            T.expect(!r.flagsChanged(code, flags))
            T.expect(!r.flagsChanged(code, []))
            let keys = noKeys(r.session.keys)
            T.expectEqual(keys.count, 2, "key code \(code)")
            guard keys.count == 2 else { continue }
            T.expectEqual(keys[0].virtualKey, vk, "key code \(code)")
            T.expectEqual(keys[0].modifiers, mods)
            T.expect(!keys[0].isKeyUp)
            T.expectEqual(keys[1].virtualKey, vk)
            T.expectEqual(keys[1].modifiers, [])
            T.expect(keys[1].isKeyUp)
        }
    }

    T.test("modifier: a second modifier goes down with both bits; releasing one keeps the other") {
        let r = Rig()
        r.ensureSession()
        r.flagsChanged(KC.control, Flags.controlDown)
        r.flagsChanged(KC.shift, [.control, .leftControl, .shift, .leftShift])
        r.flagsChanged(KC.shift, [.control, .leftControl])
        r.flagsChanged(KC.control, [])
        let keys = noKeys(r.session.keys)
        T.expectEqual(keys.map { $0.virtualKey },
                      [VK.leftControl, VK.leftShift, VK.leftShift, VK.leftControl])
        T.expectEqual(keys.map { $0.isKeyUp }, [false, false, true, true])
        T.expectEqual(keys.map { $0.modifiers }, [[.control], [.control, .shift], [.control], []])
    }

    T.test("modifier: left Shift released while right Shift stays down is a key up of the left one") {
        let r = Rig()
        r.ensureSession()
        r.flagsChanged(KC.shift, Flags.shiftDown)
        r.flagsChanged(KC.rightShift, [.shift, .leftShift, .rightShift])
        r.flagsChanged(KC.shift, [.shift, .rightShift])
        let keys = noKeys(r.session.keys)
        T.expectEqual(keys.map { $0.virtualKey }, [VK.leftShift, VK.rightShift, VK.leftShift])
        T.expectEqual(keys.map { $0.isKeyUp }, [false, false, true])
    }

    T.test("modifier: Command and Fn are ignored") {
        let r = Rig()
        r.ensureSession()
        T.expect(!r.flagsChanged(KC.command, Flags.commandDown))
        T.expect(!r.flagsChanged(KC.command, []))
        T.expect(!r.flagsChanged(KC.rightCommand, [.command, .rightCommand]))
        T.expect(!r.flagsChanged(KC.rightCommand, []))
        T.expect(!r.flagsChanged(KC.function, [.function]))
        T.expect(!r.flagsChanged(KC.function, []))
        T.expect(!r.flagsChanged(200, [.shift]))
        T.expect(r.session.keys.isEmpty, "\(r.session.keys)")
    }

    T.test("modifier: no key up of another key is sent between the down and the up of Shift") {
        let r = Rig()
        r.ensureSession()
        let mark = r.log.mark()
        r.flagsChanged(KC.shift, Flags.shiftDown)
        r.flagsChanged(KC.shift, [])
        let keys = r.engineKeys(since: mark)
        T.expectEqual(keys.map { $0.virtualKey }, [VK.leftShift, VK.leftShift])
        T.expectEqual(keys.map { $0.isKeyUp }, [false, true])
    }

    T.test("modifier: nothing is sent by itself while a modifier is held") {
        let r = Rig()
        r.ensureSession()
        r.flagsChanged(KC.shift, Flags.shiftDown)
        let count = r.session.calls.count
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
        T.expectEqual(r.session.calls.count, count, "the adapter has no timer of its own (README)")
    }

    // MARK: Caps Lock

    T.test("caps lock: every change of the lock is one key down of VK_CAPITAL with the lock after it") {
        let r = Rig()
        r.ensureSession()
        T.expect(!r.flagsChanged(KC.capsLock, [.capsLock]))
        T.expect(!r.flagsChanged(KC.capsLock, []))
        T.expect(!r.flagsChanged(KC.capsLock, [.capsLock]))
        let keys = noKeys(r.session.keys)
        T.expectEqual(keys.map { $0.virtualKey }, [VK.capital, VK.capital, VK.capital])
        T.expectEqual(keys.map { $0.isKeyUp }, [false, false, false], "never a key up")
        T.expectEqual(keys.map { $0.modifiers }, [[.capsLock], [], [.capsLock]])
    }

    T.test("caps lock: the lock bit is on every key while the lock is on") {
        let r = Rig()
        r.ensureSession()
        r.key(KC.a, [.capsLock])
        r.key(KC.space, [.capsLock])
        T.expect(r.session.keys.allSatisfy { $0.modifiers.contains(.capsLock) })
        r.key(KC.b, [])
        T.expectEqual(r.session.keys.last?.modifiers, [])
    }

    // MARK: the tap, with the model engine

    T.test("tap: Shift down then up is a tap and switches to English, committing what was typed") {
        let r = Rig(model: true)
        r.type("ni")
        T.expect(r.adapter.isComposing)
        T.expect(!r.flagsChanged(KC.shift, Flags.shiftDown))
        T.expect(!r.flagsChanged(KC.shift, []))
        T.expectEqual(r.session.model?.taps, [VK.leftShift])
        T.expectEqual(r.session.model?.ime.chineseMode, false)
        T.expectEqual(r.client.insertedTexts, ["ni"], "the switch committed the typed text")
        T.expect(!r.adapter.isComposing)
        T.expect(!r.client.hasMarkedText)
        T.expectEqual(r.client.string, "ni")
    }

    T.test("tap: a Shift tap with nothing composing switches the mode and writes nothing") {
        let r = Rig(model: true)
        r.activate()
        r.flagsChanged(KC.shift, Flags.shiftDown)
        r.flagsChanged(KC.shift, [])
        T.expectEqual(r.session.model?.taps, [VK.leftShift])
        T.expect(r.client.insertedTexts.isEmpty)
        T.expect(!r.client.hasMarkedText)
    }

    T.test("tap: Shift held while a key is typed is a combination, not a tap") {
        let r = Rig(model: true)
        r.activate()
        r.flagsChanged(KC.shift, Flags.shiftDown)
        r.key(KC.a, Flags.shiftDown)
        r.flagsChanged(KC.shift, [])
        T.expectEqual(r.session.model?.taps, [])
        T.expectEqual(r.session.model?.ime.chineseMode, true)
        T.expect(r.adapter.isComposing, "the letter was typed")
    }

    T.test("tap: the key up of the other key is what sits between Shift down and Shift up") {
        let r = Rig(model: true)
        r.activate()
        let mark = r.log.mark()
        r.flagsChanged(KC.shift, Flags.shiftDown)
        r.key(KC.a, Flags.shiftDown)
        r.flagsChanged(KC.shift, [])
        let keys = r.engineKeys(since: mark)
        T.expectEqual(keys.map { $0.virtualKey },
                      [VK.leftShift, 0x41, 0x41, VK.leftShift])
        T.expectEqual(keys.map { $0.isKeyUp }, [false, true, false, true])
    }

    T.test("tap: a tap after a letter is a tap (the letter's key up came before the letter)") {
        let r = Rig(model: true)
        r.type("n")
        r.flagsChanged(KC.shift, Flags.shiftDown)
        r.flagsChanged(KC.shift, [])
        T.expectEqual(r.session.model?.taps, [VK.leftShift])
    }

    T.test("tap: Ctrl pressed twice in a row is two taps") {
        let r = Rig(model: true)
        r.activate()
        for _ in 0..<2 {
            r.flagsChanged(KC.control, Flags.controlDown)
            r.flagsChanged(KC.control, [])
        }
        T.expectEqual(r.session.model?.taps, [VK.leftControl, VK.leftControl])
    }

    T.test("tap: Ctrl held with a key is not a tap") {
        let r = Rig(model: true)
        r.activate()
        r.flagsChanged(KC.control, Flags.controlDown)
        r.key(KC.a, Flags.controlDown)
        r.key(KC.a, Flags.controlDown, repeat: true)
        r.flagsChanged(KC.control, [])
        T.expectEqual(r.session.model?.taps, [])
    }

    T.test("tap: the right Shift key taps too") {
        let r = Rig(model: true)
        r.activate()
        r.flagsChanged(KC.rightShift, Flags.rightShiftDown)
        r.flagsChanged(KC.rightShift, [])
        T.expectEqual(r.session.model?.taps, [VK.rightShift])
    }

    T.test("tap: Shift and Ctrl together are not a tap") {
        let r = Rig(model: true)
        r.activate()
        r.flagsChanged(KC.shift, Flags.shiftDown)
        r.flagsChanged(KC.control, [.shift, .leftShift, .control, .leftControl])
        r.flagsChanged(KC.control, Flags.shiftDown)
        r.flagsChanged(KC.shift, [])
        T.expectEqual(r.session.model?.taps, [])
    }

    // The default Chinese / English switch on macOS is a tap of Shift; a shortcut taken by the
    // system (Ctrl+Shift+key) must never end as one. (Cmd+Shift: the "fix tap" tests below.)
    T.test("tap: Ctrl+Shift with a key, and Ctrl+Shift alone, are not a Shift tap") {
        let r = Rig(model: true)
        r.activate()
        r.flagsChanged(KC.control, Flags.controlDown)
        r.flagsChanged(KC.shift, [.control, .leftControl, .shift, .leftShift])
        T.expect(!r.key(KC.space, [.control, .leftControl, .shift, .leftShift]))
        r.flagsChanged(KC.shift, Flags.controlDown)
        r.flagsChanged(KC.control, [])
        T.expectEqual(r.session.model?.taps, [])
        // Ctrl+Shift and nothing else.
        r.flagsChanged(KC.control, Flags.controlDown)
        r.flagsChanged(KC.shift, [.control, .leftControl, .shift, .leftShift])
        r.flagsChanged(KC.shift, Flags.controlDown)
        r.flagsChanged(KC.control, [])
        T.expectEqual(r.session.model?.taps, [])
        T.expectEqual(r.session.model?.ime.chineseMode, true)
    }

    T.test("tap: Shift with Option and a key is not a Shift tap (the model counts the lone Option tap only)") {
        let r = Rig(model: true)
        r.activate()
        r.flagsChanged(KC.option, Flags.optionDown)
        r.flagsChanged(KC.option, [])
        T.expectEqual(r.session.model?.taps, [VK.leftMenu])  // the engine's own binding is "noop"
        T.expectEqual(r.session.model?.ime.chineseMode, true)
        r.flagsChanged(KC.shift, Flags.shiftDown)
        _ = r.key(KC.letter("a"), [.shift, .leftShift, .option, .leftOption])
        r.flagsChanged(KC.shift, [])
        T.expectEqual(r.session.model?.taps, [VK.leftMenu])
    }

    // MARK: cancelling a pending tap

    func cancels(_ r: Rig) -> Int {
        r.session.keys.filter { $0.virtualKey == VK.noKey && $0.isKeyUp }.count
    }

    T.test("tap cancel: a Command combination cancels a pending tap") {
        let r = Rig(model: true)
        r.activate()
        r.flagsChanged(KC.shift, Flags.shiftDown)
        T.expect(!r.key(KC.c, [.command, .leftCommand, .shift, .leftShift]))
        T.expect(cancels(r) >= 1, "a VK 0xFC key up was sent")
        r.flagsChanged(KC.shift, [])
        T.expectEqual(r.session.model?.taps, [])
    }

    T.test("tap cancel: a selection moved under a composition cancels a pending tap") {
        let r = Rig(model: true)
        r.client.setText("abc", caret: 3)
        r.type("n")
        r.flagsChanged(KC.shift, Flags.shiftDown)
        r.client.userSelects(NSRange(location: 0, length: 0))
        r.flagsChanged(KC.shift, [])
        T.expectEqual(r.session.model?.taps, [])
        T.expect(cancels(r) >= 1)
        T.expect(!r.adapter.isComposing, "the stale composition was dropped")
    }

    T.test("tap cancel: a selection moved before the next key cancels a pending tap") {
        let r = Rig(model: true)
        r.client.setText("abc", caret: 3)
        r.type("n")
        r.flagsChanged(KC.control, Flags.controlDown)
        r.client.userSelects(NSRange(location: 0, length: 0))
        r.key(KC.a, Flags.controlDown)
        r.flagsChanged(KC.control, [])
        T.expectEqual(r.session.model?.taps, [])
        T.expect(cancels(r) >= 1)
    }

    T.test("tap cancel: activation, deactivation and losing the registry cancel a pending tap") {
        // Activation.
        let a = Rig(model: true)
        a.activate()
        a.flagsChanged(KC.shift, Flags.shiftDown)
        a.activate()
        T.expect(cancels(a) >= 1, "activation")
        a.flagsChanged(KC.shift, [])
        T.expectEqual(a.session.model?.taps, [], "activation")
        // Deactivation.
        let d = Rig(model: true)
        d.activate()
        d.flagsChanged(KC.shift, Flags.shiftDown)
        d.deactivate()
        T.expect(cancels(d) >= 1, "deactivation")
        d.activate()
        d.flagsChanged(KC.shift, [])
        T.expectEqual(d.session.model?.taps, [], "deactivation")
        // Another adapter takes over.
        let first = Rig(model: true)
        first.activate()
        first.flagsChanged(KC.shift, Flags.shiftDown)
        let second = Rig(world: first.world, label: "B", model: true)
        second.activate()
        T.expect(cancels(first) >= 1, "yieldFocus")
    }

    T.test("tap cancel: nothing is sent when no modifier is down") {
        let r = Rig()
        r.activate()
        r.deactivate()
        r.activate()
        r.key(KC.c, Flags.commandDown)
        T.expectEqual(cancels(r), 0)
        // A tap that already ended leaves nothing to cancel.
        r.flagsChanged(KC.shift, Flags.shiftDown)
        r.flagsChanged(KC.shift, [])
        r.deactivate()
        r.activate()
        T.expectEqual(cancels(r), 0)
    }

    T.test("tap cancel: the cancelling key is a key up with no key down of it") {
        let r = Rig()
        r.activate()
        r.flagsChanged(KC.shift, Flags.shiftDown)
        r.key(KC.c, Flags.commandDown)
        let cancelling = r.session.keys.filter { $0.virtualKey == VK.noKey }
        T.expect(!cancelling.isEmpty)
        T.expect(cancelling.allSatisfy { $0.isKeyUp })
    }
}
