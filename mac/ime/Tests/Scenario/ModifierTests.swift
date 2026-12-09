// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// handleFlagsChanged and the tap cancel, against README "Key model".

import CoreGraphics
import Foundation

@MainActor
func registerModifierTests() {
    typealias T = TestKit

    func shape(_ keys: [EngineKey]) -> String {
        keys.map { String($0.virtualKey, radix: 16) + ($0.isKeyUp ? "^" : "v") }.joined(separator: " ")
    }

    T.test("modifier: each Shift, Control and Option key goes down and up as its own VK") {
        // (key code, flags after the down event, VK, engine modifier while down)
        let cases: [(UInt16, ModifierFlags, UInt32, EngineModifiers)] = [
            (KC.leftShift, FL.leftShiftDown, 0xA0, .shift),
            (KC.rightShift, FL.rightShiftDown, 0xA1, .shift),
            (KC.leftControl, FL.leftControlDown, 0xA2, .control),
            (KC.rightControl, FL.rightControlDown, 0xA3, .control),
            (KC.leftOption, FL.leftOptionDown, 0xA4, .alt),
            (KC.rightOption, FL.rightOptionDown, 0xA5, .alt),
        ]
        for (code, down, vk, modifier) in cases {
            let rig = ScenarioRig()
            let mark = rig.trace.count
            T.expect(!rig.modifier(code, down), "a modifier change is never consumed")
            T.expect(!rig.modifier(code, []))
            let keys = rig.trace.keys(since: mark)
            T.expectEqual(keys.count, 2, "key code \(code): \(keys)")
            guard keys.count == 2 else { continue }
            T.expectEqual(keys[0].virtualKey, vk)
            T.expect(!keys[0].isKeyUp)
            T.expectEqual(keys[0].modifiers, modifier, "the state after the event")
            T.expectEqual(keys[1].virtualKey, vk)
            T.expect(keys[1].isKeyUp)
            T.expectEqual(keys[1].modifiers, [], "the state after the event")
        }
    }

    T.test("modifier: right Shift while left Shift is held, and releases in turn") {
        let rig = ScenarioRig()
        let mark = rig.trace.count
        rig.modifier(KC.leftShift, FL.leftShiftDown)
        rig.modifier(KC.rightShift, FL.bothShiftsDown)
        rig.modifier(KC.rightShift, FL.leftShiftDown)
        rig.modifier(KC.leftShift, [])
        let keys = rig.trace.keys(since: mark)
        T.expectEqual(shape(keys), "a0v a1v a1^ a0^")
        T.expectEqual(keys.map(\.modifiers), [[.shift], [.shift], [.shift], []])
    }

    T.test("modifier: a Shift tap reaches the engine as down then up and nothing between") {
        let rig = ScenarioRig()
        let mark = rig.trace.count
        rig.modifier(KC.leftShift, FL.leftShiftDown)
        rig.modifier(KC.leftShift, [])
        T.expectEqual(shape(rig.trace.keys(since: mark)), "a0v a0^")
    }

    T.test("modifier: Shift held over a letter is a combination: the letter's key up comes between") {
        let rig = ScenarioRig()
        let mark = rig.trace.count
        rig.modifier(KC.leftShift, FL.leftShiftDown)
        rig.key(KC.a, FL.leftShiftDown)
        rig.modifier(KC.leftShift, [])
        T.expectEqual(shape(rig.trace.keys(since: mark)), "a0v 41^ 41v a0^")
    }

    T.test("modifier: Command is ignored") {
        let rig = ScenarioRig()
        let mark = rig.trace.count
        T.expect(!rig.modifier(KC.leftCommand, FL.leftCommandDown))
        T.expect(!rig.modifier(KC.rightCommand, [.command, .leftCommand, .rightCommand]))
        T.expect(!rig.modifier(KC.leftCommand, []))
        T.expectEqual(rig.trace.calls(since: mark), [])
    }

    T.test("modifier: Fn and unknown key codes are ignored") {
        let rig = ScenarioRig()
        let mark = rig.trace.count
        T.expect(!rig.modifier(KC.fn, [.function]))
        T.expect(!rig.modifier(200, [.shift]))
        T.expectEqual(rig.trace.calls(since: mark), [])
    }

    T.test("modifier: Caps Lock is one key down of VK_CAPITAL for each change of the lock, never a key up") {
        let rig = ScenarioRig()
        let mark = rig.trace.count
        T.expect(!rig.modifier(KC.capsLock, FL.capsOn))
        T.expect(!rig.modifier(KC.capsLock, []))
        T.expect(!rig.modifier(KC.capsLock, FL.capsOn))
        let keys = rig.trace.keys(since: mark)
        T.expectEqual(shape(keys), "14v 14v 14v")
        T.expectEqual(keys.map { $0.modifiers.contains(.capsLock) }, [true, false, true],
                      "the lock bit is the state after the change")
    }

    T.test("modifier: the lock bit follows the keys that come after Caps Lock") {
        let rig = ScenarioRig()
        rig.modifier(KC.capsLock, FL.capsOn)
        let mark = rig.trace.count
        rig.key(KC.a, FL.capsOn)
        T.expect(rig.trace.keys(since: mark).allSatisfy { $0.modifiers.contains(.capsLock) })
    }

    T.test("modifier: a mode switch that ends a composition commits it as typed") {
        let rig = ScenarioRig()
        rig.startComposition("ni")
        rig.modifier(KC.leftShift, FL.leftShiftDown)
        var english = ImeStatus()
        english.chineseMode = false
        rig.session.keyUpScript = [Reply.commit("ni", eaten: false, status: english)]
        let mark = rig.trace.count
        T.expect(!rig.modifier(KC.leftShift, []), "still not consumed")
        T.expectEqual(rig.trace.insertedTexts(since: mark), ["ni"])
        T.expectEqual(rig.client.text, "ni")
        T.expectEqual(rig.client.markedRange().location, NSNotFound)
        T.expect(!rig.adapter.isComposing)
        T.expect(!rig.window.isVisible)
    }

    // MARK: Cancelling a pending tap

    func isCancel(_ key: EngineKey) -> Bool { key.virtualKey == VK.noKey && key.isKeyUp }

    T.test("tap cancel: activation, deactivation and yielding send a non-key key up when a modifier is down") {
        // Activation.
        do {
            let rig = ScenarioRig()
            rig.modifier(KC.leftShift, FL.leftShiftDown)
            let mark = rig.trace.count
            rig.adapter.activate(client: rig.client)
            T.expect(rig.trace.keys(since: mark).contains(where: isCancel), "activate")
        }
        // Deactivation.
        do {
            let rig = ScenarioRig()
            rig.modifier(KC.rightControl, FL.rightControlDown)
            let mark = rig.trace.count
            rig.adapter.deactivate(client: rig.client)
            T.expect(rig.trace.keys(since: mark).contains(where: isCancel), "deactivate")
        }
        // Yielding to another adapter.
        do {
            let rig = ScenarioRig()
            let other = rig.makeAdapter(factory: FakeSessionFactory(trace: rig.trace))
            rig.modifier(KC.leftShift, FL.leftShiftDown)
            let mark = rig.trace.count
            other.activate(client: rig.makeClient("B"))
            T.expect(rig.trace.keys(since: mark).contains(where: isCancel), "yieldFocus")
        }
    }

    T.test("tap cancel: nothing is sent when no modifier is down") {
        let rig = ScenarioRig()
        var mark = rig.trace.count
        rig.adapter.activate(client: rig.client)
        T.expectEqual(rig.trace.keys(since: mark), [], "activate")
        // A modifier that went down and up again is not pending.
        rig.modifier(KC.leftShift, FL.leftShiftDown)
        rig.modifier(KC.leftShift, [])
        mark = rig.trace.count
        rig.adapter.deactivate(client: rig.client)
        T.expectEqual(rig.trace.keys(since: mark), [], "deactivate")
        mark = rig.trace.count
        rig.adapter.activate(client: rig.client)
        T.expectEqual(rig.trace.keys(since: mark), [], "activate again")
    }
}
