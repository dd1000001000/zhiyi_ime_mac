// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The adapter's key down path (README "Key model", steps 1 to 10): key up
// before every non-repeat key down, repeats as they are, the modifiers the engine gets, eaten
// answers, Command combinations, keys without a VK, the session being invalid, secure input.

import CoreGraphics
import Foundation

@MainActor
func registerKeyDownTests() {
    typealias T = TestKit

    // MARK: key up before key down

    T.test("key: a non-repeat key sends its key up first, then its key down, nothing after") {
        let r = Rig()
        r.answerKeyDowns([Out.composing("n", candidates: ["你"])])
        let handled = r.key(KC.n)
        T.expect(handled, "the engine ate the key")
        let keys = r.session.realKeys
        T.expectEqual(keys.count, 2)
        guard keys.count == 2 else { return }
        T.expect(keys[0].isKeyUp)
        T.expectEqual(keys[0].virtualKey, 0x4E)
        T.expect(!keys[1].isKeyUp)
        T.expectEqual(keys[1].virtualKey, 0x4E)
    }

    T.test("key: repeats go to the engine as key downs only") {
        let r = Rig()
        r.answerKeyDowns([Out.composing("n", candidates: ["你"])])
        r.key(KC.n)
        r.key(KC.n, repeat: true)
        r.key(KC.n, repeat: true)
        r.key(KC.n, repeat: true)
        let keys = r.session.realKeys
        T.expectEqual(keys.map { $0.isKeyUp }, [true, false, false, false, false])
        T.expect(keys.allSatisfy { $0.virtualKey == 0x4E })
    }

    T.test("key: every new press of a key is preceded by its own key up") {
        let r = Rig()
        r.answerKeyDowns([Out.composing("n", candidates: ["你"]), Out.composing("ni", candidates: ["你"])])
        r.key(KC.n)
        r.key(KC.i)
        let keys = r.session.realKeys
        T.expectEqual(keys.map { $0.isKeyUp }, [true, false, true, false])
        T.expectEqual(keys.map { $0.virtualKey }, [0x4E, 0x4E, 0x49, 0x49])
    }

    T.test("key: pressing the same key again (not a repeat) sends a new key up first") {
        let r = Rig()
        r.answerKeyDowns([Out.composing("n", candidates: ["你"]), Out.composing("nn", candidates: ["你"])])
        r.key(KC.n)
        r.key(KC.n)
        T.expectEqual(r.session.realKeys.map { $0.isKeyUp }, [true, false, true, false])
    }

    T.test("key: the key up's answer is applied before the key down is sent") {
        let r = Rig()
        r.answerKeyUps([Out.commit("上屏", eaten: false)])
        r.answerKeyDowns([Out.composing("n", candidates: ["你"])])
        let mark = r.log.mark()
        r.key(KC.n)
        let events = r.log.since(mark)
        let up = events.firstIndex { $0.engineKey?.isKeyUp == true }
        let insert = events.firstIndex { $0.insertedText == "上屏" }
        let down = events.firstIndex { $0.engineKey?.isKeyUp == false }
        let marked = events.firstIndex { $0.isSetMarked }
        T.expect(up != nil && insert != nil && down != nil && marked != nil, "\(events)")
        if let up = up, let insert = insert, let down = down, let marked = marked {
            T.expect(up < insert && insert < down && down < marked, "order \(up) \(insert) \(down) \(marked)")
        }
        T.expectEqual(r.client.insertedTexts, ["上屏"])
    }

    T.test("key: a held combination is one key up, one key down and then key downs only") {
        let r = Rig()
        r.ensureSession()
        r.key(KC.a, Flags.controlDown)
        r.key(KC.a, Flags.controlDown, repeat: true)
        r.key(KC.a, Flags.controlDown, repeat: true)
        let keys = r.session.realKeys
        T.expectEqual(keys.map { $0.isKeyUp }, [true, false, false, false])
        T.expect(keys.allSatisfy { $0.modifiers == [.control] && $0.virtualKey == 0x41 })
    }

    // README "Key behaviours against the Windows documentation", groups 8, 9 and 16.
    T.test("key: a held paging, editing or confirming key sends one key up and then key downs only") {
        // Space, Enter, Backspace, Esc, PageDown, PageUp, Down, Tab and the page keys a user can
        // configure ("-" "=" "," "."): a repeat is a key down with no key up before it, as on
        // Windows (the engine decides a repeat of a switch key is no new press).
        let codes: [(UInt16, UInt32)] = [
            (KC.space, 0x20), (KC.returnKey, 0x0D), (KC.delete, 0x08), (KC.escape, 0x1B),
            (KC.pageDown, 0x22), (KC.pageUp, 0x21), (KC.down, 0x28), (KC.tab, 0x09),
            (27, 0xBD), (24, 0xBB), (43, 0xBC), (47, 0xBE),
        ]
        for (code, vk) in codes {
            let r = Rig()
            r.ensureSession()
            r.key(code)
            r.key(code, repeat: true)
            r.key(code, repeat: true)
            let keys = r.session.realKeys
            T.expectEqual(keys.map { $0.isKeyUp }, [true, false, false, false], "key code \(code)")
            T.expect(keys.allSatisfy { $0.virtualKey == vk }, "key code \(code) is VK \(vk)")
        }
    }

    T.test("key: Shift+Space held is one key up and key downs, so a repeat is not a new width toggle") {
        let r = Rig()
        r.ensureSession()
        r.key(KC.space, Flags.shiftDown)
        r.key(KC.space, Flags.shiftDown, repeat: true)
        r.key(KC.space, Flags.shiftDown, repeat: true)
        let keys = r.session.realKeys
        T.expectEqual(keys.map { $0.isKeyUp }, [true, false, false, false])
        T.expect(keys.allSatisfy { $0.modifiers == [.shift] && $0.virtualKey == 0x20 })
    }

    T.test("key: keypad Enter is the engine's Enter, keypad digits are VK numpad and not modifiers") {
        let r = Rig()
        r.ensureSession()
        r.key(76, [.numericPad])
        T.expectEqual(r.session.keyDowns.last?.virtualKey, 0x0D)
        T.expectEqual(r.session.keyDowns.last?.modifiers, [])
        r.key(83, [.numericPad])  // keypad 1
        T.expectEqual(r.session.keyDowns.last?.virtualKey, VK.numpad0 + 1)
        T.expectEqual(r.session.keyDowns.last?.modifiers, [])
    }

    T.test("key: the key up of a key carries the same modifiers as its key down") {
        let r = Rig()
        r.ensureSession()
        r.key(KC.a, Flags.shiftDown)
        let keys = r.session.realKeys
        T.expectEqual(keys.map { $0.modifiers }, [[.shift], [.shift]])
    }

    // MARK: what the engine is told with a key

    T.test("key: modifiers become engine modifiers (Shift, Control, Option as Alt, Caps Lock)") {
        let cases: [(ModifierFlags, EngineModifiers)] = [
            ([], []),
            (Flags.shiftDown, [.shift]),
            (Flags.controlDown, [.control]),
            (Flags.optionDown, [.alt]),
            ([.capsLock], [.capsLock]),
            ([.shift, .leftShift, .control, .leftControl], [.shift, .control]),
            ([.capsLock, .shift, .leftShift], [.capsLock, .shift]),
        ]
        for (flags, expected) in cases {
            let r = Rig()
            r.ensureSession()
            r.key(KC.a, flags)
            T.expectEqual(r.session.keyDowns.last?.modifiers, expected, "flags \(flags.rawValue)")
        }
    }

    T.test("key: arrow keys carry function / numeric pad flags that are not modifiers") {
        let r = Rig()
        r.ensureSession()
        r.key(KC.left, [.function, .numericPad])
        let down = r.session.keyDowns.last
        T.expectEqual(down?.virtualKey, VK.left)
        T.expectEqual(down?.modifiers, [])
    }

    T.test("key: Shift with a number row key sends the digit's VK with the Shift bit") {
        let r = Rig()
        r.ensureSession()
        r.key(KC.digit1, Flags.shiftDown)
        let down = r.session.keyDowns.last
        T.expectEqual(down?.virtualKey, 0x31)
        T.expectEqual(down?.modifiers, [.shift])
    }

    T.test("key: the engine is told whether the window shows and how many candidates") {
        let r = Rig()
        r.answerKeyDowns([Out.composing("n", candidates: ["你", "尼", "泥"]),
                          Out.composing("ni", candidates: ["你", "尼", "泥"])])
        r.key(KC.n)
        r.key(KC.i)
        let downs = r.session.keyDowns
        T.expectEqual(downs.count, 2)
        guard downs.count == 2 else { return }
        T.expect(!downs[0].candidateWindowVisible)
        T.expectEqual(downs[0].visibleCandidateCount, 0)
        T.expect(!downs[0].wasComposing)
        T.expect(downs[1].candidateWindowVisible)
        T.expectEqual(downs[1].visibleCandidateCount, 3)
        T.expect(downs[1].wasComposing)
    }

    T.test("key: wasComposing follows the marked text the adapter has open") {
        let r = Rig()
        r.answerKeyDowns([Out.composing("n", candidates: ["你"]), Out.commit("你")])
        r.key(KC.n)
        r.key(KC.space)
        r.key(KC.a)
        let downs = r.session.keyDowns
        T.expectEqual(downs.map { $0.wasComposing }, [false, true, false])
    }

    // MARK: eaten

    T.test("key: the key is eaten when the answer says so, and not when it does not") {
        let r = Rig()
        r.answerKeyDowns([Out.idle(eaten: false), Out.idle(eaten: true, result: .accepted)])
        T.expect(!r.key(KC.a))
        T.expect(r.key(KC.b))
    }

    T.test("key: a toggle result is eaten even when the answer says it is not, and never toggled twice") {
        for result in [EngineResult.toggleShape, EngineResult.togglePunct] {
            let r = Rig()
            r.answerKeyDowns([Out.idle(eaten: false, result: result)])
            let eaten = r.key(KC.space, Flags.shiftDown)
            T.expect(eaten, "result \(result)")
            T.expect(!r.session.has(.toggleFullShape))
            T.expect(!r.session.has(.togglePunctuation))
        }
    }

    T.test("key: a failed answer is not eaten outside a composition") {
        let r = Rig()
        r.answerKeyDowns([Out.failed(.processFailed)])
        T.expect(!r.key(KC.a))
        T.expect(!r.adapter.isComposing)
    }

    T.test("key: a processFailed answer while composing is eaten and keeps the composition shown") {
        let r = Rig()
        r.startComposition()
        var failed = Out.composing("ni", candidates: ["你"], eaten: true, status: .processFailed)
        failed.result = .rejected
        r.answerKeyDowns([failed])
        T.expect(r.key(KC.tab))
        T.expect(r.adapter.isComposing)
        T.expect(r.client.hasMarkedText)
    }

    // MARK: keys that are not for the engine

    T.test("key: a key with no VK and nothing composing is passed on and calls nothing") {
        let r = Rig()
        r.ensureSession()
        let before = r.session.calls.count
        for code: UInt16 in [63, 102, 104, 200] {
            T.expect(!r.key(code), "key code \(code)")
        }
        T.expectEqual(r.session.calls.count, before, "no call to the engine")
        T.expect(r.client.insertedTexts.isEmpty)
    }

    T.test("key: a key with no VK commits an open composition first and is passed on") {
        // Commit before letting through any combination we do not handle. Otherwise the
        // application's insertText replaces the marked text and the engine keeps a composition
        // nobody shows.
        for code: UInt16 in [81, 102, 104, 110, 200] {
            let r = Rig()
            r.startComposition()
            let mark = r.log.mark()
            T.expect(!r.key(code), "key code \(code)")
            T.expectEqual(r.session.count(of: .commitComposition), 1, "key code \(code)")
            T.expectEqual(r.client.insertedTexts, ["ni"], "key code \(code)")
            T.expect(!r.adapter.isComposing)
            T.expect(!r.client.hasMarkedText)
            T.expect(!r.window.isVisible)
            T.expect(r.engineKeys(since: mark).allSatisfy { $0.virtualKey == VK.noKey },
                     "the key itself never reaches the engine")
        }
    }

    T.test("key: a key with no VK cancels a pending Shift tap") {
        let r = Rig(model: true)
        r.activate()
        r.flagsChanged(KC.shift, Flags.shiftDown)
        T.expect(!r.key(81, Flags.shiftDown))
        r.flagsChanged(KC.shift, [])
        T.expectEqual(r.session.model?.taps, [])
    }

    T.test("key: a Command combination commits the composition as typed and is passed on") {
        let r = Rig()
        r.startComposition("ni")
        let mark = r.log.mark()
        let eaten = r.key(KC.c, Flags.commandDown)
        T.expect(!eaten)
        T.expectEqual(r.session.count(of: .commitComposition), 1)
        T.expectEqual(r.client.insertedTexts, ["ni"])
        T.expect(!r.adapter.isComposing)
        T.expect(!r.client.hasMarkedText)
        T.expectEqual(r.client.string, "ni")
        T.expect(!r.window.isVisible)
        T.expect(r.session.realKeys.allSatisfy { $0.virtualKey != 0x43 }, "the C key never reaches the engine")
        T.expect(r.log.since(mark).allSatisfy { $0.engineKey?.virtualKey != 0x43 })
    }

    T.test("key: a Command combination with nothing composing is passed on and calls nothing") {
        let r = Rig()
        r.ensureSession()
        let before = r.session.calls.count
        T.expect(!r.key(KC.v, Flags.commandDown))
        T.expect(!r.key(KC.v, [.command, .shift, .leftCommand, .leftShift]))
        T.expectEqual(r.session.calls.count, before)
    }

    T.test("key: Command with other modifiers is still a Command combination") {
        let r = Rig()
        r.startComposition("ni")
        T.expect(!r.key(KC.a, [.command, .control, .leftCommand, .leftControl]))
        T.expectEqual(r.client.insertedTexts, ["ni"])
        T.expect(r.session.realKeys.allSatisfy { $0.virtualKey != 0x41 })
    }

    // A shortcut between a commit and Backspace keeps what the commit taught, as on Windows, where
    // the engine sees the shortcut (engine.cc Engine::process_key). Here it cannot see Command, so
    // a key down that is no key goes to it before the next key.
    @MainActor func downs(_ r: Rig, from start: Int) -> [UInt32] {
        r.session.keys.dropFirst(start).filter { !$0.isKeyUp }.map(\.virtualKey)
    }

    T.test("passed key: after a Command shortcut the engine hears of a key before the Backspace") {
        let r = Rig()
        r.ensureSession()
        r.answerKeyDowns([Out.commit("是")])
        r.key(KC.space)
        let committed = r.session.keys.count
        T.expect(!r.key(KC.a, Flags.commandDown))
        T.expectEqual(r.session.keys.count, committed, "nothing is called at the shortcut itself")
        r.key(KC.delete)
        T.expectEqual(downs(r, from: committed), [VK.noKey, VK.back])
        let after = r.session.keys.count
        r.key(KC.delete)
        T.expectEqual(downs(r, from: after), [VK.back], "told once")
    }

    T.test("passed key: a menu shortcut that sends no key down counts, by its press of Command") {
        let r = Rig()
        r.ensureSession()
        r.answerKeyDowns([Out.commit("是")])
        r.key(KC.space)
        let committed = r.session.keys.count
        r.flagsChanged(KC.command, Flags.commandDown)
        r.flagsChanged(KC.command, [])
        T.expectEqual(r.session.keys.count, committed)
        r.key(KC.delete)
        T.expectEqual(downs(r, from: committed), [VK.noKey, VK.back])
    }

    T.test("passed key: a shortcut that committed the composition, then a held Backspace") {
        // The shortcut came after the commit it made. Cmd+Backspace held on after Command is
        // released goes on as repeats: the engine hears of the key before the first of them.
        let r = Rig()
        r.startComposition("ni")
        T.expect(!r.key(KC.delete, Flags.commandDown))
        let before = r.session.keys.count
        r.key(KC.delete, repeat: true)
        T.expectEqual(downs(r, from: before), [VK.noKey, VK.back])
    }

    T.test("passed key: a key with no engine code counts as well, and the lock goes along") {
        let r = Rig()
        r.ensureSession()
        T.expect(!r.key(81))  // keypad =
        let before = r.session.keys.count
        r.key(KC.delete, [.capsLock])
        let told = r.session.keys.dropFirst(before).first
        T.expectEqual(told?.virtualKey, VK.noKey)
        T.expectEqual(told?.isKeyUp, false)
        T.expectEqual(told?.modifiers, [.capsLock], "or the engine would take the lock for off")
    }

    T.test("passed key: not before a digit, Esc, an arrow key or Space for next words that are shown") {
        // The key of "a key passed" would close them, and the digit would pick nothing; an arrow
        // key moves the highlight over them and Space types it (issue #87).
        for (keyCode, virtualKey) in [(UInt16(18), UInt32(0x31)), (UInt16(53), VK.escape), (KC.delete, VK.back),
                                      (UInt16(123), VK.left), (UInt16(126), VK.up), (UInt16(124), VK.right),
                                      (UInt16(125), VK.down), (UInt16(49), VK.space)] {
            let world = World()
            world.settings.showsNextWords = true
            let r = Rig(world: world)
            r.startComposition("ni")
            r.answerKeyDowns([Out.commit("你")])
            r.key(KC.space)
            var words = Out.composing("", candidates: ["好", "们"], revision: 2)
            words.composing = false
            words.predicting = true
            let shown = words
            r.session.responder = { call in call == .refreshCandidates ? shown : nil }
            r.session.candidatesDidChange?()
            r.session.responder = nil
            T.expect(r.adapter.isPredicting, "setup: next words shown")
            r.flagsChanged(KC.command, Flags.commandDown)
            r.flagsChanged(KC.command, [])
            let before = r.session.keys.count
            r.key(keyCode)
            T.expectEqual(downs(r, from: before), virtualKey == VK.back ? [VK.noKey, VK.back] : [virtualKey])
        }
    }

    /// Next words shown, then a shortcut of the application's menu (only Command is seen).
    @MainActor func shortcutOverNextWords() -> Rig {
        let world = World()
        world.settings.showsNextWords = true
        let r = Rig(world: world)
        r.startComposition("ni")
        r.answerKeyDowns([Out.commit("你")])
        r.key(KC.space)
        var words = Out.composing("", candidates: ["好", "们"], revision: 2)
        words.composing = false
        words.predicting = true
        let shown = words
        r.session.responder = { call in call == .refreshCandidates ? shown : nil }
        r.session.candidatesDidChange?()
        r.session.responder = nil
        r.flagsChanged(KC.command, Flags.commandDown)
        r.flagsChanged(KC.command, [])
        return r
    }

    T.test("passed key: Esc that closes next words does not stand for the shortcut") {
        // The session closes them itself: the engine has still seen no key since the commit, and
        // the Backspace would take back what it taught.
        let r = shortcutOverNextWords()
        T.expect(r.adapter.isPredicting, "setup: next words shown")
        r.answerKeyDowns([Out.idle(eaten: true, result: .accepted)])
        r.key(KC.escape)
        T.expect(!r.adapter.isPredicting, "setup: Esc closed them")
        let before = r.session.keys.count
        r.key(KC.delete)
        T.expectEqual(downs(r, from: before), [VK.noKey, VK.back])
    }

    T.test("passed key: a digit that picks no next word reaches the engine and stands for the shortcut") {
        // Told again later it would end "a period after a number is a decimal point".
        let r = shortcutOverNextWords()
        r.answerKeyDowns([Out.idle()])  // past the page: the words go, the application gets it
        r.key(KC.digit9)
        let before = r.session.keys.count
        r.key(KC.delete)
        T.expectEqual(downs(r, from: before), [VK.back])
    }

    T.test("passed key: a digit the next words took keeps the shortcut to be told") {
        // Learning mode, no translation yet: eaten, the page stays, the engine saw nothing.
        let r = shortcutOverNextWords()
        var stays = Out.composing("", candidates: ["好", "们"], revision: 2)
        stays.composing = false
        stays.predicting = true
        r.answerKeyDowns([stays, Out.idle(eaten: true, result: .accepted)])
        r.key(KC.digit1, Flags.controlDown)
        r.key(KC.escape)
        let before = r.session.keys.count
        r.key(KC.delete)
        T.expectEqual(downs(r, from: before), [VK.noKey, VK.back])
    }

    T.test("passed key: nothing is told without a shortcut, while composing, or after a later commit") {
        let plain = Rig()
        plain.ensureSession()
        plain.key(KC.delete)
        T.expect(plain.session.keys.allSatisfy { $0.virtualKey != VK.noKey })

        // A press of Command while composing: nothing is left to take back.
        let composing = Rig()
        composing.startComposition("ni")
        composing.flagsChanged(KC.command, Flags.commandDown)
        composing.flagsChanged(KC.command, [])
        composing.answerKeyDowns([Out.composing("n", candidates: ["你"])])
        composing.key(KC.delete)
        T.expect(composing.session.keys.allSatisfy { $0.virtualKey != VK.noKey || $0.isKeyUp })

        // A commit after the shortcut (here a click) is what the next Backspace is about.
        let clicked = Rig()
        clicked.startComposition("ni")
        clicked.flagsChanged(KC.command, Flags.commandDown)
        clicked.flagsChanged(KC.command, [])
        clicked.adapter.candidateClicked(index: 0)
        let before = clicked.session.keys.count
        clicked.key(KC.delete)
        T.expectEqual(downs(clicked, from: before), [VK.back])
    }

    // The default shortcuts on macOS (README "Default shortcuts on macOS"): the adapter has no
    // special case for any of them; the engine decides what Ctrl+; or Ctrl+Space is.
    T.test("key: Ctrl+;, Ctrl+Space and Option+Space go to the engine unchanged, and pass when it rejects them") {
        let semicolon: UInt16 = 41
        let cases: [(UInt16, ModifierFlags, UInt32, EngineModifiers)] = [
            (semicolon, Flags.controlDown, 0xBA, [.control]),
            (KC.space, Flags.controlDown, 0x20, [.control]),
            (KC.space, Flags.optionDown, 0x20, [.alt]),
            (KC.space, Flags.shiftDown, 0x20, [.shift]),
            (KC.letter("a"), Flags.optionDown, 0x41, [.alt]),
        ]
        for (code, flags, vk, mods) in cases {
            let r = Rig()
            r.ensureSession()
            // The default answer of the fake: the engine rejected the key, nothing composing.
            T.expect(!r.key(code, flags), "key code \(code) flags \(flags.rawValue) is passed on")
            T.expectEqual(r.session.keyDowns.last?.virtualKey, vk, "key code \(code)")
            T.expectEqual(r.session.keyDowns.last?.modifiers, mods, "key code \(code)")
        }
    }

    T.test("key: Ctrl+; eaten by the engine is eaten, as the style key") {
        let r = Rig()
        r.answerKeyDowns([Out.idle(eaten: true, result: .cycleInputStyle)])
        T.expect(r.key(41, Flags.controlDown))
        T.expectEqual(r.session.keyDowns.last?.virtualKey, 0xBA)
    }

    T.test("key: Command + Space, ; or Shift+Space is never sent to the engine and is passed on") {
        let semicolon: UInt16 = 41
        let combinations: [(UInt16, ModifierFlags)] = [
            (KC.space, Flags.commandDown),
            (semicolon, Flags.commandDown),
            (KC.space, [.command, .leftCommand, .shift, .leftShift]),
            (semicolon, [.command, .leftCommand, .control, .leftControl]),
            (47, [.command, .rightCommand, .option, .leftOption]),
        ]
        for (code, flags) in combinations {
            let r = Rig()
            r.ensureSession()
            let before = r.session.realKeys.count
            T.expect(!r.key(code, flags), "key code \(code) flags \(flags.rawValue)")
            T.expectEqual(r.session.realKeys.count, before, "key code \(code): no key reaches the engine")
        }
        // Composing: the composition ends as typed (a Command combination), the key is passed.
        let r = Rig()
        r.startComposition("ni")
        T.expect(!r.key(KC.space, [.command, .leftCommand, .shift, .leftShift]))
        T.expectEqual(r.client.insertedTexts, ["ni"])
        T.expect(!r.adapter.isComposing)
    }

    // MARK: secure input

    T.test("secure input: no key reaches the engine and a composition is dropped, not committed") {
        // The client may be a password field by now: a commit would insert the text there and
        // make the engine learn it (secure input: nothing reaches the engine, no learning).
        let r = Rig()
        r.startComposition("ni")
        r.client.isSecureInputActive = true
        let keysBefore = r.session.keys.count
        T.expect(!r.key(KC.a))
        T.expect(!r.key(KC.b))
        T.expectEqual(r.session.keys.count, keysBefore, "no engine key after secure input was switched on")
        T.expectEqual(r.session.count(of: .clearComposition), 1)
        T.expectEqual(r.session.count(of: .commitComposition), 0)
        T.expect(r.client.insertedTexts.isEmpty, "\(r.client.insertedTexts)")
        T.expect(!r.client.hasMarkedText)
        T.expect(!r.adapter.isComposing)
        T.expect(!r.window.isVisible)
    }

    T.test("secure input: nothing is read, learned or sent, key after key") {
        let r = Rig()
        r.world.settings.contextReadUnits = ContextReader.maximumUnits
        r.world.settings.reportsInputTarget = true
        r.client.isSecureInputActive = true
        r.client.setText("secret", caret: 6)
        r.ensureSession()
        let mark = r.log.mark()
        for code in [KC.p, KC.a, KC.s, KC.s, KC.space, KC.returnKey, KC.delete] {
            T.expect(!r.key(code))
        }
        let events = r.log.since(mark)
        T.expect(events.allSatisfy { $0.engineKey == nil }, "no key to the engine")
        T.expect(events.allSatisfy { event in
            if case .session(_, .setContext) = event { return false }
            return true
        }, "no context")
        T.expect(events.allSatisfy { event in
            if case .textRead = event { return false }
            return true
        }, "no text read")
        T.expectEqual(r.client.totalTextReads, 0)
    }

    T.test("secure input: the modifier keys are not sent either") {
        let r = Rig()
        r.ensureSession()
        r.client.isSecureInputActive = true
        T.expect(!r.flagsChanged(KC.shift, Flags.shiftDown))
        T.expect(!r.flagsChanged(KC.shift, []))
        T.expect(!r.flagsChanged(KC.capsLock, [.capsLock]))
        T.expect(r.session.keys.isEmpty)
    }

    T.test("secure input: when it ends the keys reach the engine again") {
        let r = Rig()
        r.ensureSession()
        r.client.isSecureInputActive = true
        r.key(KC.a)
        T.expect(r.session.keys.isEmpty)
        r.client.isSecureInputActive = false
        r.answerKeyDowns([Out.composing("a", candidates: ["啊"])])
        T.expect(r.key(KC.a))
        T.expect(!r.session.keys.isEmpty)
    }

    // MARK: the session

    T.test("session: an invalid session is replaced and the key is sent again once") {
        let r = Rig()
        r.ensureSession()
        r.session.isDead = true
        r.onNewSession = { $0.downScript = [Out.composing("a", candidates: ["啊"], eaten: true)] }
        let eaten = r.key(KC.a)
        T.expect(eaten)
        T.expectEqual(r.sessions.count, 2)
        T.expectEqual(r.factoryCalls, 2)
        let resent = r.sessions[1].keyDowns.filter { $0.virtualKey == 0x41 }
        T.expectEqual(resent.count, 1, "the key down reached the new session exactly once")
        T.expectEqual(r.client.markedString, "a")
        T.expect(r.adapter.isComposing)
        T.expect(r.window.isVisible)
    }

    T.test("session: an invalid session while composing drops the marked text first") {
        let r = Rig()
        r.startComposition("ni")
        T.expectEqual(r.client.markedString, "ni")
        r.session.isDead = true
        r.onNewSession = { $0.downScript = [Out.idle(eaten: false)] }
        let eaten = r.key(KC.a)
        T.expect(!eaten)
        T.expect(!r.client.hasMarkedText, "the old marked text is gone")
        T.expectEqual(r.client.string, "", "and nothing was committed")
        T.expect(r.client.insertedTexts.isEmpty)
        T.expect(!r.adapter.isComposing)
        T.expect(!r.window.isVisible)
    }

    T.test("session: an invalid session replaced by one that composes shows only the new composition") {
        let r = Rig()
        r.startComposition("ni")
        r.session.isDead = true
        r.onNewSession = { $0.downScript = [Out.composing("a", candidates: ["啊"])] }
        r.key(KC.a)
        T.expectEqual(r.client.string, "a")
        T.expectEqual(r.client.markedString, "a")
    }

    T.test("session: an invalid replacement ends the key; the engine is not asked in a loop") {
        let r = Rig()
        r.ensureSession()
        r.session.isDead = true
        r.onNewSession = { $0.isDead = true }
        let eaten = r.key(KC.a)
        T.expect(!eaten)
        // The README says "once": one session at activation and one replacement. An adapter that
        // also replaces after the key up answered invalidSession is within three.
        T.expect(r.factoryCalls >= 2 && r.factoryCalls <= 3, "factory calls \(r.factoryCalls)")
        for session in r.sessions.dropFirst() {
            T.expect(session.keyDowns.count <= 1, "the key down was sent \(session.keyDowns.count) times")
        }
        T.expect(!r.adapter.isComposing)
        r.key(KC.b)
        T.expect(r.factoryCalls <= 6, "the next key makes at most as many")
    }

    T.test("session: no session (the engine is not running) passes every key through") {
        let r = Rig()
        r.factoryWorks = false
        r.activate()
        T.expect(r.adapter.session == nil)
        T.expect(!r.key(KC.a))
        T.expect(!r.key(KC.space))
        T.expect(!r.flagsChanged(KC.shift, Flags.shiftDown))
        T.expect(!r.flagsChanged(KC.shift, []))
        T.expect(!r.adapter.isComposing)
        T.expect(!r.window.isVisible)
        r.commitComposition()
        r.cancelComposition()
        r.deactivate()
        r.adapter.close()
    }

    T.test("session: a replacement that cannot be made passes the key through") {
        let r = Rig()
        r.startComposition("ni")
        r.session.isDead = true
        r.factoryWorks = false
        T.expect(!r.key(KC.a))
        T.expect(!r.adapter.isComposing)
        T.expect(!r.client.hasMarkedText)
    }

    T.test("session: the session is made once and kept across keys, activations and deactivations") {
        let r = Rig()
        r.key(KC.a)
        r.key(KC.b)
        r.activate()
        r.deactivate()
        r.activate()
        r.key(KC.c)
        T.expectEqual(r.factoryCalls, 1)
        T.expectEqual(r.session.count(of: .end), 0)
        T.expect(r.adapter.session === r.session)
    }

    // MARK: rebinding

    T.test("rebinding: every key goes to the client it came with, without activateServer") {
        let r = Rig()
        let other = FakeTextClient(log: r.log, name: "other")
        r.answerKeyDowns([Out.composing("a", candidates: ["啊"])])
        _ = r.adapter.handleKeyDown(KeyInput(keyCode: KC.a), client: other)
        T.expectEqual(other.markedString, "a")
        T.expect(r.client.markedHistory.isEmpty)
        T.expect(r.registry.active === r.adapter)
    }

    T.test("rebinding: a key from another client while composing ends the composition, not in the new client") {
        let r = Rig()
        r.startComposition("ni")
        let other = FakeTextClient(log: r.log, name: "other")
        other.clientIdentifier = "other"
        r.answerKeyDowns([Out.idle(eaten: false)])
        _ = r.adapter.handleKeyDown(KeyInput(keyCode: KC.a), client: other)
        // Whether the typed text went into the first client (committed where it was) or was
        // dropped is the adapter's choice; it must not appear in the client the key came from.
        T.expect(other.insertedTexts.isEmpty)
        T.expect(!other.hasMarkedText)
        T.expect(!r.adapter.isComposing)
        T.expectEqual(r.session.keyDowns.last?.wasComposing, false)
    }
}
