// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Windows 1.9.3 as the adapter sees it: aux codes inside the input and the correction of one
// character (the lead key with the cursor in the pinyin), text locked with Tab, the cursor by
// characters (Option+Left / Right), Space without candidates, phrases of several lines. The engine
// decides all of it (mac/core/tests/typing_codes_test.cc); here: every key reaches it, and its
// answers are shown as they are.

import CoreGraphics
import Foundation

@MainActor
func registerTypingCodesTests() {
    typealias T = TestKit

    let right: UInt16 = 124, up: UInt16 = 126, home: UInt16 = 115, end: UInt16 = 119
    let forwardDelete: UInt16 = 117, slash: UInt16 = 44, grave: UInt16 = 50

    func downs(_ rig: ScenarioRig, since mark: Int) -> [EngineKey] {
        rig.trace.keys(since: mark).filter { !$0.isKeyUp }
    }

    // MARK: Keys

    T.test("typing codes: the editing and code keys go to the engine at any cursor, with or without candidates") {
        let keys: [(UInt16, ModifierFlags, UInt32, EngineModifiers)] = [
            (KC.tab, [], VK.tab, []), (KC.tab, FL.leftShiftDown, VK.tab, .shift),
            (grave, [], VK.oem3, []), (slash, [], VK.oem2, []), (KC.comma, [], VK.oemComma, []),
            (KC.left, [], VK.left, []), (right, [], VK.right, []), (up, [], VK.up, []),
            (KC.down, [], VK.down, []), (home, [], VK.home, []), (end, [], VK.end, []),
            (KC.delete, [], VK.back, []), (forwardDelete, [], VK.delete, []), (KC.space, [], VK.space, []),
        ]
        for candidates in [["他不免在想"], []] {
            for cursor in [0, 2, 5] {
                for (code, flags, virtualKey, modifiers) in keys {
                    let rig = ScenarioRig()
                    let open = Reply.composing("tabumian", cursor: cursor, candidates: candidates)
                    rig.type(KC.n, answer: open)
                    let mark = rig.trace.count
                    T.expect(rig.type(code, flags, answer: open), "key \(code) is eaten")
                    let sent = rig.trace.keys(since: mark)
                    T.expectEqual(sent.map(\.virtualKey), [virtualKey, virtualKey], "key \(code)")
                    T.expectEqual(sent.map(\.isKeyUp), [true, false], "key \(code)")
                    T.expect(sent.allSatisfy { $0.modifiers == modifiers }, "key \(code): \(sent)")
                    T.expectEqual(rig.trace.insertedTexts(since: mark), [], "key \(code)")
                    T.expectEqual(rig.client.markedString, "tabumian")
                    T.expect(rig.adapter.isComposing)
                }
            }
        }
    }

    T.test("option+arrow: the engine's Ctrl+arrow while pinyin is typed, key up and down, either Option") {
        for (code, virtualKey) in [(KC.left, VK.left), (right, VK.right)] {
            for flags in [FL.leftOptionDown, FL.rightOptionDown] {
                let rig = ScenarioRig()
                rig.startComposition("nihao")
                let mark = rig.trace.count
                // The arrows of a real keyboard carry these two flags.
                T.expect(rig.type(code, flags.union([.numericPad, .function]),
                                  answer: Reply.composing("nihao", cursor: 2, candidates: ["你好"])))
                let sent = rig.trace.keys(since: mark)
                T.expectEqual(sent.map(\.virtualKey), [virtualKey, virtualKey])
                T.expect(sent.allSatisfy { $0.modifiers == .control }, "\(sent)")
                T.expectEqual(rig.trace.markedTexts().last?.cursor, 2)
                // Held: the repeat moves on.
                rig.session.keyScript.append(Reply.composing("nihao", cursor: 0, candidates: ["你好"]))
                T.expect(rig.key(code, flags, repeat: true))
                T.expectEqual(rig.trace.keys().last?.modifiers, .control)
            }
        }
        let rig = ScenarioRig()
        rig.startComposition()
        rig.type(KC.left, FL.leftOptionDown.union(.capsLock), answer: Reply.composing("ni", cursor: 0))
        T.expectEqual(rig.trace.keys().last?.modifiers, [.control, .capsLock], "Caps Lock stays")
    }

    T.test("option+arrow: as it is in zhuyin and tables, with another modifier, and on another key") {
        var zhuyin = ImeStatus()
        zhuyin.traditional = true
        zhuyin.zhuyin = true
        var table = ImeStatus()
        table.inputMode = .wubi
        for status in [zhuyin, table] {
            let rig = ScenarioRig()
            rig.type(KC.n, answer: Reply.composing("n", candidates: ["不"], status: status))
            rig.type(KC.left, FL.leftOptionDown, answer: Reply.composing("n", candidates: ["不"], status: status))
            T.expectEqual(rig.trace.keys().last?.modifiers, .alt)
        }
        let shifted = FL.leftOptionDown.union(FL.leftShiftDown)
        let controlled = FL.leftOptionDown.union(FL.leftControlDown)
        let others: [(UInt16, ModifierFlags, EngineModifiers)] = [
            (KC.left, shifted, [.alt, .shift]), (KC.left, controlled, [.alt, .control]),
            (KC.down, FL.leftOptionDown, [.alt]), (KC.a, FL.leftOptionDown, [.alt]),
        ]
        for (code, flags, modifiers) in others {
            let rig = ScenarioRig()
            rig.startComposition()
            rig.type(code, flags, answer: Reply.composing("ni", candidates: ["你"]))
            T.expectEqual(rig.trace.keys().last?.modifiers, modifiers)
        }
        // 粵拼 is typed as pinyin.
        var jyutping = ImeStatus()
        jyutping.traditional = true
        jyutping.jyutping = true
        let rig = ScenarioRig()
        rig.type(KC.n, answer: Reply.composing("nei", candidates: ["你"], status: jyutping))
        rig.type(KC.left, FL.leftOptionDown, answer: Reply.composing("nei", cursor: 0, status: jyutping))
        T.expectEqual(rig.trace.keys().last?.modifiers, .control)
    }

    T.test("option+arrow: with nothing typed it is the application's") {
        let rig = ScenarioRig(text: "one two", caret: 7)
        T.expect(!rig.type(KC.left, FL.leftOptionDown, answer: Reply.passThrough()))
        T.expectEqual(rig.trace.keys().last?.modifiers, .alt)
    }

    // MARK: What is shown

    T.test("no candidates: the window stays with the typed line") {
        for (text, converted, error) in [("wo`rm", 0, true), ("zzz", 0, false), ("你好i", 2, false)] {
            let rig = ScenarioRig()
            rig.startComposition()
            var out = Reply.composing(text, converted: converted, candidates: [])
            out.auxError = error
            if error { out.displayPreedit.auxSuffix = 3; out.logicalPreedit.auxSuffix = 3 }
            // The second time (Space, which keeps the text) as the first.
            for code in [KC.i, KC.space] {
                let mark = rig.trace.count
                T.expect(rig.type(code, answer: out))
                T.expectEqual(rig.trace.insertedTexts(since: mark), [])
                T.expect(rig.window.isVisible, text)
                T.expectEqual(rig.window.lastContent?.page.items.count, 0, text)
                T.expectEqual(rig.window.lastContent?.preedit?.text, text)
                T.expectEqual(rig.client.markedString, text)
                T.expect(rig.adapter.isComposing)
            }
        }
    }

    T.test("all locked: the marked text stays and the window goes, and comes back with typing") {
        for (text, converted) in [("你好", 2), ("𠮷", 2), ("一\n二", 3)] {
            let rig = ScenarioRig()
            rig.startComposition()
            T.expect(rig.window.isVisible)
            let out = Reply.composing(text, converted: converted, candidates: [])
            rig.type(KC.tab, answer: out)
            T.expect(!rig.window.isVisible, text)
            T.expectEqual(rig.client.markedString, text.replacingOccurrences(of: "\n", with: " "))
            T.expect(rig.adapter.isComposing)
            // Another key with the same answer (Space, an arrow) changes nothing.
            let mark = rig.trace.count
            T.expect(rig.type(KC.space, answer: out))
            T.expectEqual(rig.trace.insertedTexts(since: mark), [])
            T.expect(!rig.window.isVisible)
            // A modifier alone does not bring an empty window up.
            rig.modifier(KC.leftOption, FL.leftOptionDown)
            T.expect(!rig.window.isVisible)
            // Letters after it bring the window back, with candidates or without.
            for candidates in [["是"], []] {
                rig.type(KC.s, answer: Reply.composing(text + "shi", converted: converted, candidates: candidates))
                T.expect(rig.window.isVisible)
                rig.type(KC.tab, answer: out)
                T.expect(!rig.window.isVisible)
            }
        }
    }

    T.test("all locked: with candidates, or where no marked text is shown, the window stays") {
        let listed = MarkedTextBuilder.present(Reply.composing("你好", converted: 2, candidates: ["你好"]),
                                               preeditType: "composition")
        T.expectEqual(listed.window?.page.items.count, 1)
        let rig = ScenarioRig()
        rig.client.tellsMarkedRange = false
        for code in [KC.n, KC.tab] {
            rig.type(code, answer: Reply.composing("你好", converted: 2, candidates: []))
            T.expect(rig.window.isVisible, "the only place the text is seen")
            T.expectEqual(rig.window.lastContent?.preedit?.text, "你好")
        }
    }

    T.test("no candidates: preview shows the locked text without a window, the placeholder with one") {
        let rig = ScenarioRig()
        rig.settings.preeditType = "preview"
        rig.type(KC.tab, answer: Reply.composing("你好", converted: 2, candidates: []))
        T.expectEqual(rig.client.markedString, "你好")
        T.expect(!rig.window.isVisible)
        let typed = ScenarioRig()
        typed.settings.preeditType = "preview"
        typed.type(KC.z, answer: Reply.composing("zzz", candidates: []))
        T.expectEqual(typed.client.markedString, MarkedText.placeholder)
        T.expect(typed.window.isVisible, "the only place the letters are seen")
        T.expectEqual(typed.window.lastContent?.preedit?.text, "zzz")
    }

    T.test("aux error: the range starts in the middle of the preedit, the cursor inside or before it") {
        for cursor in [2, 5, 8] {
            let rig = ScenarioRig()
            var out = Reply.composing("你wo`rmmen", cursor: cursor, converted: 1, candidates: ["我"], highlighted: -1)
            out.auxError = true
            out.displayPreedit.auxSuffix = 6
            out.logicalPreedit.auxSuffix = 6
            rig.type(KC.n, answer: out)
            guard let marked = rig.trace.markedTexts().last else { return T.fail("no marked text") }
            T.expectEqual(styleMap(marked), "cffeeeeee")
            T.expectEqual(marked.cursor, cursor)
            T.expectEqual(rig.client.selectedRange(), NSRange(location: cursor, length: 0))
            T.expect(rig.window.isVisible, "there are candidates (greyed)")
        }
    }

    T.test("correction: the cursor goes from the middle to the end, each answer shown as it is") {
        let rig = ScenarioRig()
        let steps: [(UInt16, String, Int)] = [
            (KC.i, "tabumian", 8), (home, "tabumian", 0), (right, "tabumian", 1), (right, "tabumian", 2),
            (grave, "ta`bumian", 3), (KC.n, "ta`nbumian", 4), (KC.b, "ta`nbbumian", 11),
        ]
        for (code, text, cursor) in steps {
            T.expect(rig.type(code, answer: Reply.composing(text, cursor: cursor, candidates: ["她不免"])))
            T.expectEqual(rig.trace.markedTexts().last?.cursor, cursor, text)
            T.expectEqual(rig.client.markedString, text)
            T.expect(rig.adapter.isComposing, "the caret inside the marked text is not a caret moved away")
        }
        T.expectEqual(rig.trace.insertedTexts(), [])
    }

    // MARK: Line breaks

    T.test("line breaks: the commit keeps them") {
        let rig = ScenarioRig()
        rig.startComposition("dz", candidates: ["第一行\n第二行"])
        rig.type(KC.space, answer: Reply.commit("第一行\n第二行"))
        T.expectEqual(rig.trace.insertedTexts(), ["第一行\n第二行"])
    }

    T.test("line breaks: spaces in the marked text, whose offsets stay") {
        for breakText in ["\n", "\r", "\u{2028}", "\u{85}"] {
            let rig = ScenarioRig()
            rig.type(KC.tab, answer: Reply.composing("一\(breakText)二shi", converted: 3, candidates: ["是"]))
            guard let marked = rig.trace.markedTexts().last else { return T.fail("no marked text") }
            T.expectEqual(marked.text, "一 二shi")
            T.expectEqual(styleMap(marked), "cccfff")
            T.expectEqual(marked.cursor, 6)
        }
        let rig = ScenarioRig()
        rig.settings.preeditType = "preview"
        rig.type(KC.z, answer: Reply.composing("一\n二dz", converted: 3, candidates: ["甲\r\n乙"]))
        T.expectEqual(rig.client.markedString, "一 二甲 乙")
        T.expectEqual(rig.window.lastContent?.preedit?.text, "一 二dz")
        T.expectEqual(rig.window.lastContent?.page.items.first?.text, "甲\r\n乙", "the layout shows it on one line")
    }
}
