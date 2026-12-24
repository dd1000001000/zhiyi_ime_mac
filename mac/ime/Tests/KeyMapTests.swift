// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// KeyMap: the table of mac/ime/README.md ("Translation table"), key by key, and the modifier
// functions. The expected values are written out here independently of the implementation.

import Foundation

/// The README table: key code -> VK.
private let expectedTable: [UInt16: UInt32] = {
    var table: [UInt16: UInt32] = [:]
    // Letters by position.
    let letters: [(UInt16, Character)] = [
        (0, "A"), (1, "S"), (2, "D"), (3, "F"), (4, "H"), (5, "G"), (6, "Z"), (7, "X"), (8, "C"),
        (9, "V"), (11, "B"), (12, "Q"), (13, "W"), (14, "E"), (15, "R"), (16, "Y"), (17, "T"),
        (31, "O"), (32, "U"), (34, "I"), (35, "P"), (37, "L"), (38, "J"), (40, "K"), (45, "N"),
        (46, "M"),
    ]
    for (code, letter) in letters { table[code] = letter.unicodeScalars.first!.value }
    // Digits by position.
    let digits: [(UInt16, Character)] = [
        (18, "1"), (19, "2"), (20, "3"), (21, "4"), (23, "5"), (22, "6"), (26, "7"), (28, "8"),
        (25, "9"), (29, "0"),
    ]
    for (code, digit) in digits { table[code] = digit.unicodeScalars.first!.value }
    // Punctuation, ISO and JIS keys.
    table[24] = 0xBB; table[27] = 0xBD; table[30] = 0xDD; table[33] = 0xDB; table[39] = 0xDE
    table[41] = 0xBA; table[42] = 0xDC; table[43] = 0xBC; table[44] = 0xBF; table[47] = 0xBE
    table[50] = 0xC0; table[10] = 0xE2; table[93] = 0xDC; table[94] = 0xE2; table[95] = 0x6C
    // Keypad.
    table[65] = 0x6E; table[67] = 0x6A; table[69] = 0x6B; table[78] = 0x6D; table[75] = 0x6F
    table[76] = 0x0D; table[71] = 0x0C
    let keypadDigits: [(UInt16, UInt32)] = [
        (82, 0x60), (83, 0x61), (84, 0x62), (85, 0x63), (86, 0x64), (87, 0x65), (88, 0x66),
        (89, 0x67), (91, 0x68), (92, 0x69),
    ]
    for (code, vk) in keypadDigits { table[code] = vk }
    // Navigation and editing.
    table[123] = 0x25; table[124] = 0x27; table[125] = 0x28; table[126] = 0x26; table[115] = 0x24
    table[119] = 0x23; table[116] = 0x21; table[121] = 0x22; table[117] = 0x2E; table[114] = 0x2D
    table[36] = 0x0D; table[48] = 0x09; table[49] = 0x20; table[51] = 0x08; table[53] = 0x1B
    // Function keys F1...F12 and F13...F20.
    let functionKeys: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
    for (offset, code) in functionKeys.enumerated() { table[code] = 0x70 + UInt32(offset) }
    let upperFunctionKeys: [UInt16] = [105, 107, 113, 106, 64, 79, 80, 90]
    for (offset, code) in upperFunctionKeys.enumerated() { table[code] = 0x7C + UInt32(offset) }
    return table
}()

@MainActor
func registerKeyMapTests() {
    typealias T = TestKit

    T.test("keymap: every key of the README table maps to its VK") {
        for (code, vk) in expectedTable.sorted(by: { $0.key < $1.key }) {
            T.expectEqual(KeyMap.virtualKey(forKeyCode: code), vk, "key code \(code)")
        }
    }

    T.test("keymap: every other key code has no VK (Fn, Eisu, Kana, media, keypad =, modifiers)") {
        for code in 0...UInt16(0x3FF) where expectedTable[code] == nil {
            T.expectNil(KeyMap.virtualKey(forKeyCode: code), "key code \(code)")
        }
        T.expectNil(KeyMap.virtualKey(forKeyCode: UInt16.max))
    }

    T.test("keymap: named keys the README singles out") {
        T.expectEqual(KeyMap.virtualKey(forKeyCode: 63), nil)   // Fn
        T.expectEqual(KeyMap.virtualKey(forKeyCode: 102), nil)  // Eisu
        T.expectEqual(KeyMap.virtualKey(forKeyCode: 104), nil)  // Kana
        T.expectEqual(KeyMap.virtualKey(forKeyCode: 81), nil)   // keypad =
        for modifier: UInt16 in [54, 55, 56, 57, 58, 59, 60, 61, 62] {
            T.expectNil(KeyMap.virtualKey(forKeyCode: modifier), "modifier key \(modifier)")
        }
        // The VK constants the shell uses are the Windows values.
        T.expectEqual(VK.returnKey, 0x0D)
        T.expectEqual(VK.back, 0x08)
        T.expectEqual(VK.leftShift, 0xA0)
        T.expectEqual(VK.capital, 0x14)
    }

    T.test("keymap: both Return keys and both OEM_5 / OEM_102 pairs agree, nothing else collides") {
        T.expectEqual(KeyMap.virtualKey(forKeyCode: 36), KeyMap.virtualKey(forKeyCode: 76))
        T.expectEqual(KeyMap.virtualKey(forKeyCode: 42), KeyMap.virtualKey(forKeyCode: 93))
        T.expectEqual(KeyMap.virtualKey(forKeyCode: 10), KeyMap.virtualKey(forKeyCode: 94))
        var seen: [UInt32: UInt16] = [:]
        let allowed: Set<UInt16> = [76, 93, 94]  // the second key of a documented pair
        for code in expectedTable.keys.sorted() {
            guard let vk = KeyMap.virtualKey(forKeyCode: code) else { continue }
            if let first = seen[vk], !allowed.contains(code), !allowed.contains(first) {
                T.fail("key codes \(first) and \(code) share VK \(vk)")
            }
            seen[vk] = seen[vk] ?? code
        }
    }

    // Issue #62 / #76: the Zhuyin layouts (data/zhuyin_layouts.json: dachen, eten, ibm, hsu,
    // eten26) and the tables are keyed by the characters of the US keys, which the engine reads
    // from the VK. Every such key, the punctuation keys included, gets the VK of its US character
    // whatever input source is in front (the translation is by position).
    T.test("keymap: every US key of the Zhuyin layouts and tables gets its Windows VK") {
        let keys: [(Character, UInt16, UInt32)] = [
            (",", 43, 0xBC), (".", 47, 0xBE), ("/", 44, 0xBF), (";", 41, 0xBA), ("-", 27, 0xBD),
            ("'", 39, 0xDE), ("[", 33, 0xDB), ("]", 30, 0xDD), ("=", 24, 0xBB), ("`", 50, 0xC0),
            ("\\", 42, 0xDC),
            ("1", 18, 0x31), ("5", 23, 0x35), ("6", 22, 0x36), ("0", 29, 0x30),
            ("q", 12, 0x51), ("a", 0, 0x41), ("z", 6, 0x5A), ("m", 46, 0x4D), ("p", 35, 0x50),
        ]
        for (character, code, vk) in keys {
            T.expectEqual(KeyMap.virtualKey(forKeyCode: code), vk, "the key \(character)")
        }
    }

    T.test("keymap: the table does not depend on the shift state (Shift+1 is VK '1')") {
        // virtualKey takes a key code only: the character of the key is never looked at.
        T.expectEqual(KeyMap.virtualKey(forKeyCode: 18), 0x31)
    }

    T.test("characterMoveModifiers: Option alone with Left or Right, in pinyin") {
        for key in [VK.left, VK.right] {
            T.expectEqual(KeyMap.characterMoveModifiers(key, .alt, pinyin: true), .control)
            T.expectEqual(KeyMap.characterMoveModifiers(key, [.alt, .capsLock], pinyin: true), [.control, .capsLock])
            T.expectNil(KeyMap.characterMoveModifiers(key, .alt, pinyin: false))
            for other in [[], .control, .shift, [.alt, .shift], [.alt, .control]] as [EngineModifiers] {
                T.expectNil(KeyMap.characterMoveModifiers(key, other, pinyin: true), "\(other)")
            }
        }
        for key in [VK.up, VK.down, VK.home, VK.back, VK.space] {
            T.expectNil(KeyMap.characterMoveModifiers(key, .alt, pinyin: true))
        }
    }

    // MARK: engineModifiers

    T.test("engine modifiers: Shift, Control, Option as Alt and the lock; Command never") {
        T.expectEqual(KeyMap.engineModifiers(for: []), [])
        T.expectEqual(KeyMap.engineModifiers(for: [.shift]), [.shift])
        T.expectEqual(KeyMap.engineModifiers(for: [.control]), [.control])
        T.expectEqual(KeyMap.engineModifiers(for: [.option]), [.alt])
        T.expectEqual(KeyMap.engineModifiers(for: [.capsLock]), [.capsLock])
        T.expectEqual(KeyMap.engineModifiers(for: [.command]), [])
        T.expectEqual(EngineModifiers.shift.rawValue, 0x01)
        T.expectEqual(EngineModifiers.control.rawValue, 0x02)
        T.expectEqual(EngineModifiers.alt.rawValue, 0x04)
        T.expectEqual(EngineModifiers.capsLock.rawValue, 0x08)
    }

    T.test("engine modifiers: every combination of the five relevant flags") {
        let flags: [ModifierFlags] = [.capsLock, .shift, .control, .option, .command]
        for mask in 0..<32 {
            var input: ModifierFlags = []
            var expected: EngineModifiers = []
            for (bit, flag) in flags.enumerated() where mask & (1 << bit) != 0 {
                input.insert(flag)
                switch flag {
                case .capsLock: expected.insert(.capsLock)
                case .shift: expected.insert(.shift)
                case .control: expected.insert(.control)
                case .option: expected.insert(.alt)
                default: break
                }
            }
            T.expectEqual(KeyMap.engineModifiers(for: input), expected, "mask \(mask)")
        }
    }

    T.test("default shortcut keys: Ctrl+; Ctrl+. Shift+Space as the engine reads them, never Command") {
        // README "Default shortcuts on macOS": the style key Ctrl+; (OEM_1), Ctrl+. (OEM_PERIOD),
        // Shift+Space; Ctrl+Space and Option+key are what the engine rejects, not what we change.
        let semicolon = KeyMap.virtualKey(forKeyCode: 41)
        let period = KeyMap.virtualKey(forKeyCode: 47)
        let space = KeyMap.virtualKey(forKeyCode: 49)
        T.expectEqual(semicolon, 0xBA)
        T.expectEqual(period, 0xBE)
        T.expectEqual(space, 0x20)
        T.expectEqual(KeyMap.engineModifiers(for: [.control, .leftControl]), [.control])
        T.expectEqual(KeyMap.engineModifiers(for: [.shift, .leftShift]), [.shift])
        T.expectEqual(KeyMap.engineModifiers(for: [.option, .rightOption]), [.alt])
        // Ctrl+Option (the system's input-source variants) is Control and Alt, nothing more.
        T.expectEqual(KeyMap.engineModifiers(for: [.control, .option]), [.control, .alt])
        // Command with any of them: the Command bit is dropped here (the adapter does not send
        // the key at all, KeyDownTests), and Command alone gives no modifier.
        T.expectEqual(KeyMap.engineModifiers(for: [.command, .control]), [.control])
        T.expectEqual(KeyMap.engineModifiers(for: [.command, .shift]), [.shift])
        T.expectEqual(KeyMap.engineModifiers(for: [.command, .option]), [.alt])
        T.expectEqual(KeyMap.engineModifiers(for: [.command, .leftCommand, .rightCommand]), [])
    }

    T.test("engine modifiers: numeric pad, function, help and the device bits are not modifiers") {
        T.expectEqual(KeyMap.engineModifiers(for: [.numericPad, .function]), [])
        T.expectEqual(KeyMap.engineModifiers(for: [.help]), [])
        T.expectEqual(KeyMap.engineModifiers(for: [.leftShift, .rightControl, .leftOption]), [])
        T.expectEqual(KeyMap.engineModifiers(for: [.shift, .leftShift, .function]), [.shift])
        // A raw NSEvent value of a Shift press: 0x20102 (shift, left shift device bit, 0x100).
        T.expectEqual(KeyMap.engineModifiers(for: ModifierFlags(rawValue: 0x20102)), [.shift])
    }

    // MARK: modifierKeyChange

    T.test("modifier change: key codes name the key, left and right") {
        let cases: [(UInt16, ModifierFlags, ModifierKeyChange.Kind, UInt32)] = [
            (56, Flags.shiftDown, .shift, VK.leftShift),
            (60, Flags.rightShiftDown, .shift, VK.rightShift),
            (59, Flags.controlDown, .control, VK.leftControl),
            (62, Flags.rightControlDown, .control, VK.rightControl),
            (58, Flags.optionDown, .option, VK.leftMenu),
            (61, Flags.rightOptionDown, .option, VK.rightMenu),
            (55, Flags.commandDown, .command, VK.leftWin),
            (54, [.command, .rightCommand], .command, VK.rightWin),
        ]
        for (code, flags, kind, vk) in cases {
            let change = KeyMap.modifierKeyChange(keyCode: code, flags: flags, previous: [])
            T.expectEqual(change, ModifierKeyChange(kind: kind, virtualKey: vk, isDown: true),
                          "key code \(code) down")
            let up = KeyMap.modifierKeyChange(keyCode: code, flags: [], previous: flags)
            T.expectEqual(up, ModifierKeyChange(kind: kind, virtualKey: vk, isDown: false),
                          "key code \(code) up")
        }
    }

    T.test("modifier change: Caps Lock reports the lock state, not a key state") {
        let on = KeyMap.modifierKeyChange(keyCode: 57, flags: [.capsLock], previous: [])
        T.expectEqual(on, ModifierKeyChange(kind: .capsLock, virtualKey: VK.capital, isDown: true))
        let off = KeyMap.modifierKeyChange(keyCode: 57, flags: [], previous: [.capsLock])
        T.expectEqual(off, ModifierKeyChange(kind: .capsLock, virtualKey: VK.capital, isDown: false))
        // Other flags do not matter.
        let withShift = KeyMap.modifierKeyChange(keyCode: 57, flags: [.capsLock, .shift, .leftShift],
                                                 previous: [.shift, .leftShift])
        T.expectEqual(withShift?.isDown, true)
    }

    T.test("modifier change: Fn and key codes that are not modifiers answer nil") {
        T.expectNil(KeyMap.modifierKeyChange(keyCode: 63, flags: [.function], previous: []))
        T.expectNil(KeyMap.modifierKeyChange(keyCode: 0, flags: [.shift], previous: []))
        T.expectNil(KeyMap.modifierKeyChange(keyCode: 49, flags: [], previous: [.shift]))
        T.expectNil(KeyMap.modifierKeyChange(keyCode: 200, flags: [], previous: []))
    }

    T.test("modifier change: with device bits the physical key decides (left up while right is down)") {
        // Both Shift keys down; the left one is released: the family flag is still set.
        let leftUp = KeyMap.modifierKeyChange(
            keyCode: 56, flags: [.shift, .rightShift], previous: [.shift, .leftShift, .rightShift])
        T.expectEqual(leftUp, ModifierKeyChange(kind: .shift, virtualKey: VK.leftShift, isDown: false))
        // The right one is released while the left stays.
        let rightUp = KeyMap.modifierKeyChange(
            keyCode: 60, flags: [.shift, .leftShift], previous: [.shift, .leftShift, .rightShift])
        T.expectEqual(rightUp, ModifierKeyChange(kind: .shift, virtualKey: VK.rightShift, isDown: false))
        // The left one goes down while the right is already down.
        let leftDown = KeyMap.modifierKeyChange(
            keyCode: 56, flags: [.shift, .leftShift, .rightShift], previous: [.shift, .rightShift])
        T.expectEqual(leftDown, ModifierKeyChange(kind: .shift, virtualKey: VK.leftShift, isDown: true))
        // The same for Control and Option.
        let controlUp = KeyMap.modifierKeyChange(
            keyCode: 62, flags: [.control, .leftControl], previous: [.control, .leftControl, .rightControl])
        T.expectEqual(controlUp?.isDown, false)
        T.expectEqual(controlUp?.virtualKey, VK.rightControl)
        let optionDown = KeyMap.modifierKeyChange(
            keyCode: 61, flags: [.option, .leftOption, .rightOption], previous: [.option, .leftOption])
        T.expectEqual(optionDown?.isDown, true)
        T.expectEqual(optionDown?.virtualKey, VK.rightMenu)
    }

    T.test("modifier change: with no device bits at all the family flag decides") {
        T.expectEqual(KeyMap.modifierKeyChange(keyCode: 56, flags: [.shift], previous: [])?.isDown, true)
        T.expectEqual(KeyMap.modifierKeyChange(keyCode: 56, flags: [], previous: [.shift])?.isDown, false)
        T.expectEqual(KeyMap.modifierKeyChange(keyCode: 60, flags: [.shift], previous: [])?.virtualKey,
                      VK.rightShift)
        T.expectEqual(KeyMap.modifierKeyChange(keyCode: 59, flags: [.control], previous: [])?.isDown, true)
        T.expectEqual(KeyMap.modifierKeyChange(keyCode: 58, flags: [], previous: [.option])?.isDown, false)
        T.expectEqual(KeyMap.modifierKeyChange(keyCode: 55, flags: [.command], previous: [])?.isDown, true)
    }

    T.test("modifier change: a raw NSEvent flags value of a Shift press and release") {
        let down = KeyMap.modifierKeyChange(keyCode: 56, flags: ModifierFlags(rawValue: 0x20102),
                                            previous: ModifierFlags(rawValue: 0x100))
        T.expectEqual(down?.isDown, true)
        let up = KeyMap.modifierKeyChange(keyCode: 56, flags: ModifierFlags(rawValue: 0x100),
                                          previous: ModifierFlags(rawValue: 0x20102))
        T.expectEqual(up?.isDown, false)
    }
}
