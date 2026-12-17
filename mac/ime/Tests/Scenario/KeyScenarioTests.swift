// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// handleKeyDown against README "Key model": key up before key down, repeats, eaten keys, the
// toggles, keys without a code, modifiers, Command combinations, failed answers.

import CoreGraphics
import Foundation

@MainActor
func registerKeyScenarioTests() {
    typealias T = TestKit

    T.test("key: the key up goes to the engine before the key down") {
        let rig = ScenarioRig()
        let mark = rig.trace.count
        rig.key(KC.n)
        let keys = rig.trace.keys(since: mark)
        T.expectEqual(keys.count, 2)
        guard keys.count == 2 else { return }
        T.expectEqual(keys[0].virtualKey, vkLetter("N"))
        T.expect(keys[0].isKeyUp, "first the key up")
        T.expectEqual(keys[1].virtualKey, vkLetter("N"))
        T.expect(!keys[1].isKeyUp, "then the key down")
        T.expectEqual(keys[1].modifiers, [])
        T.expect(!keys[1].candidateWindowVisible)
        T.expectEqual(keys[1].visibleCandidateCount, 0)
        T.expect(!keys[1].wasComposing)
    }

    T.test("key: a repeat sends only the key down") {
        let rig = ScenarioRig()
        rig.key(KC.n)
        let mark = rig.trace.count
        rig.key(KC.n, repeat: true)
        rig.key(KC.n, repeat: true)
        let keys = rig.trace.keys(since: mark)
        T.expectEqual(keys.count, 2)
        T.expect(keys.allSatisfy { !$0.isKeyUp && $0.virtualKey == vkLetter("N") }, "\(keys)")
    }

    T.test("key: every new press sends its own key up first") {
        let rig = ScenarioRig()
        let mark = rig.trace.count
        rig.key(KC.n)
        rig.key(KC.i)
        rig.key(KC.i, repeat: true)
        rig.key(KC.h)
        let shape = rig.trace.keys(since: mark).map { "\($0.virtualKey)\($0.isKeyUp ? "^" : "v")" }
        T.expectEqual(shape, ["78^", "78v", "73^", "73v", "73v", "72^", "72v"])
    }

    T.test("key: the answer to the key up is applied before the key down is sent") {
        let rig = ScenarioRig()
        rig.session.keyUpScript = [Reply.commit("X", eaten: false)]
        let mark = rig.trace.count
        rig.key(KC.n)
        let events = rig.trace.since(mark)
        let up = events.firstIndex { EventTrace.isKey($0, up: true) }
        let insert = events.firstIndex { EventTrace.isInsert($0, text: "X") }
        let down = events.firstIndex { EventTrace.isKey($0, up: false) }
        T.expect(up != nil && insert != nil && down != nil, "\(events)")
        if let up, let insert, let down { T.expect(up < insert && insert < down, "order \(up) \(insert) \(down)") }
    }

    T.test("key: an eaten answer eats the key, a rejected one passes it") {
        let rig = ScenarioRig()
        T.expect(rig.type(KC.n, answer: Reply.composing("n", candidates: ["你"])))
        T.expect(!rig.type(KC.o, FL.leftOptionDown, answer: Reply.passThrough()),
                 "the engine did not take the key: the application gets it")
    }

    T.test("key: toggle results are eaten and the adapter never toggles again") {
        for result in [EngineResult.toggleShape, .togglePunct] {
            let rig = ScenarioRig()
            let mark = rig.trace.count
            T.expect(rig.type(KC.space, [.shift, .leftShift], answer: Reply.toggle(result)), "\(result)")
            let calls = rig.trace.calls(since: mark)
            T.expect(!calls.contains(.toggleFullShape), "\(result): toggleFullShape would switch back")
            T.expect(!calls.contains(.togglePunctuation), "\(result): togglePunctuation would switch back")
        }
    }

    T.test("key: keys without an engine code pass through and reach no engine") {
        let rig = ScenarioRig()
        let mark = rig.trace.count
        for code in [KC.fn, KC.eisu, KC.kana, 72, 200] {
            T.expect(!rig.key(code), "key code \(code)")
        }
        T.expectEqual(rig.trace.calls(since: mark), [], "nothing reaches the engine")
        T.expectEqual(rig.trace.insertedTexts(since: mark), [])
    }

    T.test("key: a key without an engine code commits an open composition first") {
        let rig = ScenarioRig()
        rig.startComposition()
        let mark = rig.trace.count
        T.expect(!rig.key(KC.kana))
        T.expectEqual(rig.trace.calls(since: mark), [.commit], "only the commit reaches the engine")
        T.expectEqual(rig.trace.insertedTexts(since: mark), ["ni"])
        T.expect(!rig.adapter.isComposing)
    }

    T.test("key: the code of each key reaches the engine") {
        let cases: [(UInt16, UInt32)] = [
            (KC.space, 0x20), (KC.returnKey, 0x0D), (KC.escape, 0x1B), (KC.delete, 0x08), (KC.tab, 0x09),
            (KC.digit1, 0x31), (KC.digit2, 0x32), (KC.pageUp, 0x21), (KC.pageDown, 0x22), (KC.left, 0x25),
            (KC.comma, 0xBC), (KC.period, 0xBE), (KC.a, 0x41), (KC.z, 0x5A),
        ]
        for (code, vk) in cases {
            let rig = ScenarioRig()
            let mark = rig.trace.count
            rig.key(code)
            let keys = rig.trace.keys(since: mark)
            T.expectEqual(keys.map(\.virtualKey), [vk, vk], "key code \(code)")
        }
    }

    T.test("key: Shift, Control, Option and Caps Lock reach both the key up and the key down") {
        let cases: [(ModifierFlags, EngineModifiers)] = [
            ([.shift, .leftShift], [.shift]),
            ([.control, .leftControl], [.control]),
            ([.option, .rightOption], [.alt]),
            ([.capsLock], [.capsLock]),
            ([.shift, .control, .option, .capsLock], [.shift, .control, .alt, .capsLock]),
        ]
        for (flags, expected) in cases {
            let rig = ScenarioRig()
            let mark = rig.trace.count
            rig.key(KC.a, flags)
            let keys = rig.trace.keys(since: mark)
            T.expectEqual(keys.count, 2)
            T.expect(keys.allSatisfy { $0.modifiers == expected }, "flags \(flags.rawValue): \(keys.map(\.modifiers))")
        }
    }

    T.test("key: keypad and function flags are not modifiers") {
        let rig = ScenarioRig()
        let mark = rig.trace.count
        rig.key(123, [.numericPad, .function])
        T.expect(rig.trace.keys(since: mark).allSatisfy { $0.modifiers == [] })
    }

    T.test("key: the candidate window state and wasComposing go with the key down") {
        let rig = ScenarioRig()
        rig.startComposition("ni", candidates: ["你", "尼", "泥", "拟", "逆"])
        T.expect(rig.window.isVisible)
        let mark = rig.trace.count
        rig.key(KC.h)
        guard let down = rig.trace.keys(since: mark).last else { return T.fail("no key down") }
        T.expect(!down.isKeyUp)
        T.expect(down.candidateWindowVisible)
        T.expectEqual(down.visibleCandidateCount, 5)
        T.expect(down.wasComposing)
    }

    T.test("key: Command combination commits as typed and passes the key") {
        let rig = ScenarioRig()
        rig.startComposition("ni")
        let mark = rig.trace.count
        T.expect(!rig.key(KC.c, FL.leftCommandDown), "the application gets Command-C")
        T.expectEqual(rig.trace.keys(since: mark), [], "no key reaches the engine")
        T.expect(rig.trace.calls(since: mark).contains(.commit))
        T.expectEqual(rig.trace.insertedTexts(since: mark), ["ni"])
        T.expectEqual(rig.client.text, "ni")
        T.expectEqual(rig.client.markedRange().location, NSNotFound)
        T.expect(!rig.adapter.isComposing)
        T.expect(!rig.window.isVisible)
    }

    T.test("key: Command combination with no composition sends nothing") {
        let rig = ScenarioRig()
        let mark = rig.trace.count
        T.expect(!rig.key(KC.c, FL.rightCommandDown))
        T.expectEqual(rig.trace.calls(since: mark), [])
        T.expectEqual(rig.trace.insertedTexts(since: mark), [])
    }

    T.test("key: Command combination cancels a pending Shift tap") {
        let rig = ScenarioRig()
        rig.modifier(KC.leftShift, FL.leftShiftDown)
        rig.modifier(KC.leftCommand, [.shift, .leftShift, .command, .leftCommand])
        let mark = rig.trace.count
        T.expect(!rig.key(KC.c, [.shift, .leftShift, .command, .leftCommand]))
        let keys = rig.trace.keys(since: mark)
        T.expectEqual(keys.map(\.virtualKey), [VK.noKey])
        T.expectEqual(keys.map(\.isKeyUp), [true])
    }

    T.test("key: the default shortcuts of macOS reach the engine as typed; Command ones never do") {
        // README "Default shortcuts on macOS": Ctrl+; (style), Ctrl+. (punctuation), Shift+Space
        // (width); Ctrl+Space and Option+key are rejected by the engine and pass to the application.
        let semicolon: UInt16 = 41
        let reaches: [(UInt16, ModifierFlags, UInt32, EngineModifiers)] = [
            (semicolon, FL.leftControlDown, 0xBA, [.control]),
            (KC.period, FL.leftControlDown, 0xBE, [.control]),
            (KC.space, FL.leftShiftDown, 0x20, [.shift]),
            (KC.space, FL.leftControlDown, 0x20, [.control]),
            (KC.space, FL.leftOptionDown, 0x20, [.alt]),
            (KC.a, FL.rightOptionDown, 0x41, [.alt]),
        ]
        for (code, flags, vk, mods) in reaches {
            let rig = ScenarioRig()
            let mark = rig.trace.count
            rig.key(code, flags)
            let keys = rig.trace.keys(since: mark)
            T.expectEqual(keys.map(\.virtualKey), [vk, vk], "key code \(code) flags \(flags.rawValue)")
            T.expect(keys.allSatisfy { $0.modifiers == mods }, "key code \(code): \(keys.map(\.modifiers))")
        }
        let never: [(UInt16, ModifierFlags)] = [
            (KC.space, FL.leftCommandDown),
            (semicolon, FL.rightCommandDown),
            (KC.space, [.command, .leftCommand, .shift, .leftShift]),
            (semicolon, [.command, .leftCommand, .control, .leftControl]),
        ]
        for (code, flags) in never {
            let rig = ScenarioRig()
            let mark = rig.trace.count
            T.expect(!rig.key(code, flags), "key code \(code) flags \(flags.rawValue) is passed on")
            T.expectEqual(rig.trace.keys(since: mark), [], "key code \(code): no key reaches the engine")
        }
    }

    T.test("key: a failed answer to a key while composing is eaten and keeps the composition") {
        let rig = ScenarioRig()
        rig.startComposition("ni")
        var failed = KeyOutput()
        failed.status = .processFailed
        failed.eaten = true
        let mark = rig.trace.count
        T.expect(rig.type(KC.z, answer: failed), "eaten: the application must not get the key")
        T.expectEqual(rig.client.markedString, "ni")
        T.expect(rig.adapter.isComposing)
        T.expect(rig.window.isVisible, "the engine still has its composition")
        T.expectEqual(rig.trace.insertedTexts(since: mark), [])
    }

    T.test("key: a failed answer with no composition passes the key") {
        let rig = ScenarioRig()
        var failed = KeyOutput()
        failed.status = .engineNotInitialized
        T.expect(!rig.type(KC.a, answer: failed))
        T.expect(!rig.adapter.isComposing)
    }

    T.test("key: the adapter works on the client of each call") {
        let rig = ScenarioRig()
        let other = rig.makeClient("B")
        rig.session.keyScript = [Reply.composing("n", candidates: ["你"])]
        let mark = rig.trace.count
        T.expect(rig.key(KC.n, client: other))
        let marks = rig.trace.since(mark).compactMap { event -> String? in
            if case .mark(let client, _, _) = event { return client }
            return nil
        }
        T.expectEqual(marks, ["B"], "the marked text goes to the client of this call")
        T.expectEqual(other.markedString, "n")
        T.expectEqual(rig.client.text, "")
    }
    T.test("key: a key down says the window draws the expanded panel, its key up never (issue #69)") {
        let rig = ScenarioRig()
        rig.window.supportsExpandedPanel = true
        let mark = rig.trace.count
        rig.key(KC.n)
        rig.key(KC.n, repeat: true)
        let keys = rig.trace.keys(since: mark)
        T.expectEqual(keys.map(\.isKeyUp), [true, false, false])
        T.expectEqual(keys.map(\.expandSupported), [false, true, true])
        rig.window.supportsExpandedPanel = false
        rig.key(KC.i)
        T.expect(rig.trace.keys(since: mark).suffix(2).allSatisfy { !$0.expandSupported })
    }

    T.test("key: only a symbol key carries the caret's neighbours for auto pair (issue #63)") {
        let rig = ScenarioRig()
        rig.settings.autoPairWanted = true
        rig.client.typeDirectly("ab")
        let mark = rig.trace.count
        rig.key(43)  // ,
        rig.key(KC.n)
        let downs = rig.trace.keys(since: mark).filter { !$0.isKeyUp }
        T.expectEqual(downs.map(\.caret.readable), [true, false])
        T.expectEqual(downs.first?.caret.before, UInt32(UInt8(ascii: "b")))
        T.expect(rig.trace.keys(since: mark).filter(\.isKeyUp).allSatisfy { $0.caret == CaretText() })
    }
}
