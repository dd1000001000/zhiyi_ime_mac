// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// KeyMap against the translation table of mac/ime/README.md. The expected values are written out
// here from the README (key code by position, Windows VK), not computed from the implementation.

import Foundation

@MainActor
func registerKeyMapTests() {
    typealias T = TestKit

    // key code -> VK, the whole table.
    let letters: [(UInt16, Character)] = [
        (0, "A"), (11, "B"), (8, "C"), (2, "D"), (14, "E"), (3, "F"), (5, "G"), (4, "H"), (34, "I"),
        (38, "J"), (40, "K"), (37, "L"), (46, "M"), (45, "N"), (31, "O"), (35, "P"), (12, "Q"),
        (15, "R"), (1, "S"), (17, "T"), (32, "U"), (9, "V"), (13, "W"), (7, "X"), (16, "Y"), (6, "Z"),
    ]
    let digits: [(UInt16, UInt32)] = [
        (18, 0x31), (19, 0x32), (20, 0x33), (21, 0x34), (23, 0x35), (22, 0x36), (26, 0x37), (28, 0x38),
        (25, 0x39), (29, 0x30),
    ]
    let others: [(UInt16, UInt32, String)] = [
        (24, 0xBB, "= +"), (27, 0xBD, "- _"), (30, 0xDD, "] }"), (33, 0xDB, "[ {"), (39, 0xDE, "' \""),
        (41, 0xBA, "; :"), (42, 0xDC, "\\ |"), (43, 0xBC, ", <"), (44, 0xBF, "/ ?"), (47, 0xBE, ". >"),
        (50, 0xC0, "` ~"), (10, 0xE2, "ISO extra"), (93, 0xDC, "JIS yen"), (94, 0xE2, "JIS underscore"),
        (95, 0x6C, "JIS keypad comma"), (65, 0x6E, "keypad ."), (67, 0x6A, "keypad *"),
        (69, 0x6B, "keypad +"), (78, 0x6D, "keypad -"), (123, 0x25, "Left"), (124, 0x27, "Right"),
        (125, 0x28, "Down"), (126, 0x26, "Up"), (115, 0x24, "Home"), (119, 0x23, "End"),
        (116, 0x21, "Page Up"), (121, 0x22, "Page Down"), (117, 0x2E, "Forward Delete"),
        (114, 0x2D, "Help/Insert"), (36, 0x0D, "Return"), (76, 0x0D, "keypad Enter"), (48, 0x09, "Tab"),
        (49, 0x20, "Space"), (51, 0x08, "Backspace"), (53, 0x1B, "Escape"), (71, 0x0C, "keypad Clear"),
        (75, 0x6F, "keypad /"),
    ]
    let keypadDigits: [(UInt16, UInt32)] = [
        (82, 0x60), (83, 0x61), (84, 0x62), (85, 0x63), (86, 0x64), (87, 0x65), (88, 0x66), (89, 0x67),
        (91, 0x68), (92, 0x69),
    ]
    let functionKeys: [(UInt16, UInt32)] = [
        (122, 0x70), (120, 0x71), (99, 0x72), (118, 0x73), (96, 0x74), (97, 0x75), (98, 0x76),
        (100, 0x77), (101, 0x78), (109, 0x79), (103, 0x7A), (111, 0x7B), (105, 0x7C), (107, 0x7D),
        (113, 0x7E), (106, 0x7F), (64, 0x80), (79, 0x81), (80, 0x82), (90, 0x83),
    ]

    T.test("keymap: letters by position") {
        for (code, letter) in letters {
            T.expectEqual(KeyMap.virtualKey(forKeyCode: code), UInt32(letter.asciiValue!), "key code \(code)")
        }
    }

    T.test("keymap: digit row") {
        for (code, vk) in digits { T.expectEqual(KeyMap.virtualKey(forKeyCode: code), vk, "key code \(code)") }
    }

    T.test("keymap: punctuation, editing keys and keypad operators") {
        for (code, vk, name) in others {
            T.expectEqual(KeyMap.virtualKey(forKeyCode: code), vk, "key code \(code) (\(name))")
        }
    }

    T.test("keymap: keypad digits") {
        for (code, vk) in keypadDigits { T.expectEqual(KeyMap.virtualKey(forKeyCode: code), vk, "key code \(code)") }
    }

    T.test("keymap: F1 to F20") {
        for (code, vk) in functionKeys { T.expectEqual(KeyMap.virtualKey(forKeyCode: code), vk, "key code \(code)") }
    }

    T.test("keymap: keys without an engine code pass through") {
        // Fn, Eisu, Kana, keypad =, volume and media keys, an unknown code.
        for code: UInt16 in [63, 102, 104, 81, 72, 73, 74, 77, 190, 160, 200, 0xFFFF] {
            T.expectNil(KeyMap.virtualKey(forKeyCode: code), "key code \(code)")
        }
    }

    T.test("keymap: modifier key codes are not keys") {
        for code: UInt16 in [54, 55, 56, 57, 58, 59, 60, 61, 62] {
            T.expectNil(KeyMap.virtualKey(forKeyCode: code), "modifier key code \(code)")
        }
    }

    T.test("keymap: the table has exactly the documented entries and the documented duplicates") {
        var mapped: [UInt16: UInt32] = [:]
        for code in UInt16(0)...UInt16(255) {
            if let vk = KeyMap.virtualKey(forKeyCode: code) { mapped[code] = vk }
        }
        let expectedCount = letters.count + digits.count + others.count + keypadDigits.count + functionKeys.count
        T.expectEqual(mapped.count, expectedCount, "number of key codes with a VK")
        // Two key codes may share a VK only where the README says so.
        var byVK: [UInt32: [UInt16]] = [:]
        for (code, vk) in mapped { byVK[vk, default: []].append(code) }
        let shared = byVK.filter { $0.value.count > 1 }.mapValues { $0.sorted() }
        T.expectEqual(shared.count, 3, "VKs with more than one key: \(shared)")
        T.expectEqual(shared[0x0D] ?? [], [36, 76])
        T.expectEqual(shared[0xDC] ?? [], [42, 93])
        T.expectEqual(shared[0xE2] ?? [], [10, 94])
    }

    // MARK: engineModifiers

    T.test("keymap: engine modifiers") {
        T.expectEqual(KeyMap.engineModifiers(for: []), [])
        T.expectEqual(KeyMap.engineModifiers(for: [.shift]), [.shift])
        T.expectEqual(KeyMap.engineModifiers(for: [.control]), [.control])
        T.expectEqual(KeyMap.engineModifiers(for: [.option]), [.alt])
        T.expectEqual(KeyMap.engineModifiers(for: [.capsLock]), [.capsLock])
        T.expectEqual(KeyMap.engineModifiers(for: [.shift, .control, .option, .capsLock]),
                      [.shift, .control, .alt, .capsLock])
    }

    T.test("keymap: Command is never sent, keypad / function / help flags are not modifiers") {
        T.expectEqual(KeyMap.engineModifiers(for: [.command]), [])
        T.expectEqual(KeyMap.engineModifiers(for: [.command, .shift]), [.shift])
        T.expectEqual(KeyMap.engineModifiers(for: [.numericPad, .function, .help]), [])
    }

    T.test("keymap: device-dependent bits do not change the engine modifiers") {
        T.expectEqual(KeyMap.engineModifiers(for: FL.leftShiftDown), [.shift])
        T.expectEqual(KeyMap.engineModifiers(for: FL.rightControlDown), [.control])
        T.expectEqual(KeyMap.engineModifiers(for: FL.leftOptionDown), [.alt])
        T.expectEqual(KeyMap.engineModifiers(for: FL.bothShiftsDown), [.shift])
        T.expectEqual(KeyMap.engineModifiers(for: [.leftShift]), [], "a device bit alone is not the modifier")
    }

    // MARK: modifierKeyChange

    func change(_ code: UInt16, _ flags: ModifierFlags, _ previous: ModifierFlags) -> ModifierKeyChange? {
        KeyMap.modifierKeyChange(keyCode: code, flags: flags, previous: previous)
    }

    T.test("keymap: left and right keys are told by the key code, down by the device bit") {
        let cases: [(UInt16, ModifierFlags, ModifierKeyChange.Kind, UInt32)] = [
            (56, FL.leftShiftDown, .shift, 0xA0), (60, FL.rightShiftDown, .shift, 0xA1),
            (59, FL.leftControlDown, .control, 0xA2), (62, FL.rightControlDown, .control, 0xA3),
            (58, FL.leftOptionDown, .option, 0xA4), (61, FL.rightOptionDown, .option, 0xA5),
            (55, FL.leftCommandDown, .command, 0x5B), (54, FL.rightCommandDown, .command, 0x5C),
        ]
        for (code, down, kind, vk) in cases {
            let pressed = change(code, down, [])
            T.expectEqual(pressed, ModifierKeyChange(kind: kind, virtualKey: vk, isDown: true), "down \(code)")
            let released = change(code, [], down)
            T.expectEqual(released, ModifierKeyChange(kind: kind, virtualKey: vk, isDown: false), "up \(code)")
        }
    }

    T.test("keymap: the other shift key still held") {
        // Right Shift goes down while the left one is down: the family flag was already set.
        T.expectEqual(change(60, FL.bothShiftsDown, FL.leftShiftDown),
                      ModifierKeyChange(kind: .shift, virtualKey: 0xA1, isDown: true))
        // Left Shift goes up while the right one stays down: the family flag is still set.
        T.expectEqual(change(56, FL.rightShiftDown, FL.bothShiftsDown),
                      ModifierKeyChange(kind: .shift, virtualKey: 0xA0, isDown: false))
        // Right goes up, left stays.
        T.expectEqual(change(60, FL.leftShiftDown, FL.bothShiftsDown),
                      ModifierKeyChange(kind: .shift, virtualKey: 0xA1, isDown: false))
    }

    T.test("keymap: without device bits the family flag decides") {
        T.expectEqual(change(56, [.shift], []), ModifierKeyChange(kind: .shift, virtualKey: 0xA0, isDown: true))
        T.expectEqual(change(56, [], [.shift]), ModifierKeyChange(kind: .shift, virtualKey: 0xA0, isDown: false))
        T.expectEqual(change(62, [.control], []), ModifierKeyChange(kind: .control, virtualKey: 0xA3, isDown: true))
        T.expectEqual(change(58, [], [.option]), ModifierKeyChange(kind: .option, virtualKey: 0xA4, isDown: false))
        T.expectEqual(change(54, [.command], []), ModifierKeyChange(kind: .command, virtualKey: 0x5C, isDown: true))
        // Nothing known about the other bits: Shift stays set while the other family key moves.
        T.expectEqual(change(56, [.shift, .control], [.control]),
                      ModifierKeyChange(kind: .shift, virtualKey: 0xA0, isDown: true))
    }

    T.test("keymap: the device bits are used when only the previous state has them") {
        // The up event of the last key: flags are empty, the previous state carries the bit.
        T.expectEqual(change(59, [], FL.leftControlDown),
                      ModifierKeyChange(kind: .control, virtualKey: 0xA2, isDown: false))
        // The previous state decides that the device bits are in use: the family flag alone, which
        // the other Control key could still hold up, does not make this key down.
        T.expectEqual(change(59, [.control], [.control, .leftControl, .rightControl]),
                      ModifierKeyChange(kind: .control, virtualKey: 0xA2, isDown: false))
        // Another modifier family in the flags does not make this one down.
        T.expectEqual(change(59, [.shift, .leftShift], [.control, .leftControl, .shift, .leftShift]),
                      ModifierKeyChange(kind: .control, virtualKey: 0xA2, isDown: false))
    }

    T.test("keymap: Caps Lock reports the lock, not the key") {
        T.expectEqual(change(57, [.capsLock], []), ModifierKeyChange(kind: .capsLock, virtualKey: 0x14, isDown: true))
        T.expectEqual(change(57, [], [.capsLock]), ModifierKeyChange(kind: .capsLock, virtualKey: 0x14, isDown: false))
        T.expectEqual(change(57, [.capsLock, .shift], [.shift]),
                      ModifierKeyChange(kind: .capsLock, virtualKey: 0x14, isDown: true))
    }

    T.test("keymap: Fn and unknown key codes are no modifier change") {
        T.expectNil(change(63, [.function], []))
        T.expectNil(change(0, [.shift], []), "a letter key code in a flagsChanged event")
        T.expectNil(change(200, [.shift], []))
    }

    T.test("keymap: VK constants of the contract match the Windows values") {
        T.expectEqual(VK.returnKey, 0x0D)
        T.expectEqual(VK.escape, 0x1B)
        T.expectEqual(VK.prior, 0x21)
        T.expectEqual(VK.next, 0x22)
        T.expectEqual(VK.capital, 0x14)
        T.expectEqual(VK.leftShift, 0xA0)
        T.expectEqual(VK.noKey, 0xFC)
    }
}
