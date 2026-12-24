// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// CONTRACT FILE: the types, the constants and the signatures; the table and the
// function bodies follow mac/ime/README.md ("Key model", "Translation table"). Pure: Foundation
// only.
//
// The engine takes Windows virtual-key codes. NSEvent.keyCode is a position on the keyboard
// (kVK_ANSI_A = 0, the key where an ANSI keyboard has A), not a character: the translation is by
// position, which is what the engine needs when the input source is a US-layout one. The
// controller asks the client for the "com.apple.keylayout.ABC" layout at activation
// (overrideKeyboard(withKeyboardNamed:)) so that the letters on the keys are the ANSI ones.

import Foundation

/// The values of the Windows VK_* constants the shell uses (zhiyi/vk_codes.h has the same).
enum VK {
    static let back: UInt32 = 0x08
    static let tab: UInt32 = 0x09
    static let clear: UInt32 = 0x0C
    static let returnKey: UInt32 = 0x0D
    static let shift: UInt32 = 0x10
    static let control: UInt32 = 0x11
    static let menu: UInt32 = 0x12
    static let capital: UInt32 = 0x14
    static let escape: UInt32 = 0x1B
    static let space: UInt32 = 0x20
    static let prior: UInt32 = 0x21  // Page Up
    static let next: UInt32 = 0x22   // Page Down
    static let end: UInt32 = 0x23
    static let home: UInt32 = 0x24
    static let left: UInt32 = 0x25
    static let up: UInt32 = 0x26
    static let right: UInt32 = 0x27
    static let down: UInt32 = 0x28
    static let insert: UInt32 = 0x2D
    static let delete: UInt32 = 0x2E
    // '0'...'9' are 0x30...0x39 and 'A'...'Z' are 0x41...0x5A.
    static let leftWin: UInt32 = 0x5B
    static let rightWin: UInt32 = 0x5C
    static let numpad0: UInt32 = 0x60  // ... numpad9 = 0x69
    static let multiply: UInt32 = 0x6A
    static let add: UInt32 = 0x6B
    static let separator: UInt32 = 0x6C
    static let subtract: UInt32 = 0x6D
    static let decimal: UInt32 = 0x6E
    static let divide: UInt32 = 0x6F
    static let f1: UInt32 = 0x70  // ... f12 = 0x7B, f13 = 0x7C ... f20 = 0x83
    static let leftShift: UInt32 = 0xA0
    static let rightShift: UInt32 = 0xA1
    static let leftControl: UInt32 = 0xA2
    static let rightControl: UInt32 = 0xA3
    static let leftMenu: UInt32 = 0xA4   // left Option
    static let rightMenu: UInt32 = 0xA5  // right Option
    static let oem1: UInt32 = 0xBA       // ; :
    static let oemPlus: UInt32 = 0xBB    // = +
    static let oemComma: UInt32 = 0xBC   // , <
    static let oemMinus: UInt32 = 0xBD   // - _
    static let oemPeriod: UInt32 = 0xBE  // . >
    static let oem2: UInt32 = 0xBF       // / ?
    static let oem3: UInt32 = 0xC0       // ` ~
    static let oem4: UInt32 = 0xDB       // [ {
    static let oem5: UInt32 = 0xDC       // \ |
    static let oem6: UInt32 = 0xDD       // ] }
    static let oem7: UInt32 = 0xDE       // ' "
    static let oem102: UInt32 = 0xE2     // the extra key of ISO keyboards
    /// A key code that is no key: sent as a key up to end a pending Shift / Ctrl tap in the engine
    /// (any non-modifier key cancels it), see README "Cancelling a tap"; and as a key down to tell
    /// it that a shortcut it did not see came after the last commit (README "Key model").
    static let noKey: UInt32 = 0xFC
}

/// The modifier state of an NSEvent, as NSEvent.ModifierFlags.rawValue carries it: the bit values
/// are the same, so the App converts with `ModifierFlags(rawValue: event.modifierFlags.rawValue)`
/// without masking (the device-dependent bits are needed to tell the left key from the right).
struct ModifierFlags: OptionSet, Hashable, Sendable {
    let rawValue: UInt

    // Device independent.
    static let capsLock = ModifierFlags(rawValue: 1 << 16)
    static let shift = ModifierFlags(rawValue: 1 << 17)
    static let control = ModifierFlags(rawValue: 1 << 18)
    static let option = ModifierFlags(rawValue: 1 << 19)
    static let command = ModifierFlags(rawValue: 1 << 20)
    static let numericPad = ModifierFlags(rawValue: 1 << 21)  // set on keypad keys: not a modifier
    static let help = ModifierFlags(rawValue: 1 << 22)
    static let function = ModifierFlags(rawValue: 1 << 23)    // set on arrows, F keys: not a modifier

    // Device dependent (IOKit NX_DEVICE*KEYMASK), which physical key is down.
    static let leftControl = ModifierFlags(rawValue: 0x0000_0001)
    static let leftShift = ModifierFlags(rawValue: 0x0000_0002)
    static let rightShift = ModifierFlags(rawValue: 0x0000_0004)
    static let leftCommand = ModifierFlags(rawValue: 0x0000_0008)
    static let rightCommand = ModifierFlags(rawValue: 0x0000_0010)
    static let leftOption = ModifierFlags(rawValue: 0x0000_0020)
    static let rightOption = ModifierFlags(rawValue: 0x0000_0040)
    static let rightControl = ModifierFlags(rawValue: 0x0000_2000)

    /// The five that matter here: everything else (numericPad, function, help) is dropped.
    static let relevant: ModifierFlags = [.capsLock, .shift, .control, .option, .command]
}

/// A keyDown as the controller hands it to the adapter.
struct KeyInput: Equatable, Sendable {
    /// NSEvent.keyCode (kVK_*).
    var keyCode: UInt16
    var flags: ModifierFlags
    /// NSEvent.isARepeat.
    var isRepeat: Bool

    init(keyCode: UInt16, flags: ModifierFlags = [], isRepeat: Bool = false) {
        self.keyCode = keyCode
        self.flags = flags
        self.isRepeat = isRepeat
    }
}

/// A flagsChanged event as the controller hands it to the adapter.
struct ModifierEvent: Equatable, Sendable {
    /// NSEvent.keyCode of the modifier key that changed (kVK_Shift ...).
    var keyCode: UInt16
    /// NSEvent.modifierFlags.rawValue after the change, unmasked.
    var flags: ModifierFlags

    init(keyCode: UInt16, flags: ModifierFlags) {
        self.keyCode = keyCode
        self.flags = flags
    }
}

/// One modifier key going down or up (a flagsChanged event turned into what the engine counts).
struct ModifierKeyChange: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case shift
        case control
        case option
        case command
        /// `isDown` is the state of the lock after the event, not of the physical key. The adapter
        /// sends VK_CAPITAL as a key DOWN for every change, whatever `isDown` is (README, Key model).
        case capsLock
    }

    var kind: Kind
    /// VK_LSHIFT, VK_RSHIFT, VK_LCONTROL, VK_RCONTROL, VK_LMENU, VK_RMENU, VK_LWIN, VK_RWIN or
    /// VK_CAPITAL.
    var virtualKey: UInt32
    var isDown: Bool

    init(kind: Kind, virtualKey: UInt32, isDown: Bool) {
        self.kind = kind
        self.virtualKey = virtualKey
        self.isDown = isDown
    }
}

enum KeyMap {
    /// The Windows virtual key for a macOS key code (kVK_*), by position, for every key that is
    /// not a modifier: letters, digits, punctuation, Space, Return, Tab, Delete (Backspace),
    /// Escape, ForwardDelete, Home, End, Page Up / Down, the arrows, F1 to F20, the numeric keypad
    /// and the ISO / JIS extra keys listed in the README table. nil for a key the engine has no
    /// code for (Fn, Eisu, Kana, media keys, an unknown code): the key passes to the application
    /// untouched and nothing is committed.
    static func virtualKey(forKeyCode keyCode: UInt16) -> UInt32? {
        keyTable[keyCode]
    }

    /// The modifier bits the engine gets with a key: Shift, Control, Option as Alt, and Caps
    /// Lock as the lock state; Command is never sent (a key with Command is passed to the
    /// application, see README).
    static func engineModifiers(for flags: ModifierFlags) -> EngineModifiers {
        var result: EngineModifiers = []
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.option) { result.insert(.alt) }
        if flags.contains(.capsLock) { result.insert(.capsLock) }
        return result
    }

    /// Option+Left / Option+Right as the engine's Ctrl+Left / Ctrl+Right, which move the cursor by
    /// a character of the pinyin typed (Engine::moves_by_character, Windows 1.9.3): on a Mac Option
    /// is the key that moves by words, and Control+arrow switches Spaces. nil for every other key:
    /// Option alone with an arrow only, and only while pinyin is typed (`pinyin`; not zhuyin and not
    /// a table, whose cursor the engine moves by keys).
    static func characterMoveModifiers(_ virtualKey: UInt32, _ modifiers: EngineModifiers,
                                       pinyin: Bool) -> EngineModifiers? {
        guard pinyin, virtualKey == VK.left || virtualKey == VK.right,
              modifiers.subtracting(.capsLock) == .alt else { return nil }
        return modifiers.subtracting(.alt).union(.control)
    }

    /// Which modifier key a flagsChanged event is about, and whether it went down or up. nil for
    /// a key code that is not Shift, Control, Option, Command or Caps Lock (Fn, an unknown code).
    ///
    /// `flags` is the state after the event and `previous` the state the adapter saw before it.
    /// The left or right key (kVK_Shift 56 / kVK_RightShift 60, kVK_Control 59 / 62,
    /// kVK_Option 58 / 61, kVK_Command 55 / 54) is told by the key code; whether it went down is
    /// the device-dependent bit of that physical key (ModifierFlags.leftShift ...) when `flags` or
    /// `previous` has any device-dependent bit, else the device-independent flag of its family
    /// (.shift ...). Caps Lock: kVK_CapsLock 57, `isDown` = `flags.contains(.capsLock)`.
    static func modifierKeyChange(keyCode: UInt16, flags: ModifierFlags,
                                  previous: ModifierFlags) -> ModifierKeyChange? {
        if keyCode == 57 {
            return ModifierKeyChange(kind: .capsLock, virtualKey: VK.capital,
                                     isDown: flags.contains(.capsLock))
        }
        guard let key = modifierKeys[keyCode] else { return nil }
        let isDown: Bool
        if !flags.isDisjoint(with: deviceBits) || !previous.isDisjoint(with: deviceBits) {
            isDown = flags.contains(key.device)
        } else {
            isDown = flags.contains(key.family)
        }
        return ModifierKeyChange(kind: key.kind, virtualKey: key.virtualKey, isDown: isDown)
    }

    // MARK: Tables

    /// Every device-dependent bit: when any of them is set the system delivers the left / right
    /// state, otherwise only the family flags are known.
    static let deviceBits: ModifierFlags = [
        .leftControl, .leftShift, .rightShift, .leftCommand, .rightCommand, .leftOption,
        .rightOption, .rightControl,
    ]

    private struct ModifierKey: Sendable {
        var kind: ModifierKeyChange.Kind
        var virtualKey: UInt32
        var family: ModifierFlags
        var device: ModifierFlags
    }

    private static let modifierKeys: [UInt16: ModifierKey] = [
        56: ModifierKey(kind: .shift, virtualKey: VK.leftShift, family: .shift, device: .leftShift),
        60: ModifierKey(kind: .shift, virtualKey: VK.rightShift, family: .shift, device: .rightShift),
        59: ModifierKey(kind: .control, virtualKey: VK.leftControl, family: .control,
                        device: .leftControl),
        62: ModifierKey(kind: .control, virtualKey: VK.rightControl, family: .control,
                        device: .rightControl),
        58: ModifierKey(kind: .option, virtualKey: VK.leftMenu, family: .option,
                        device: .leftOption),
        61: ModifierKey(kind: .option, virtualKey: VK.rightMenu, family: .option,
                        device: .rightOption),
        55: ModifierKey(kind: .command, virtualKey: VK.leftWin, family: .command,
                        device: .leftCommand),
        54: ModifierKey(kind: .command, virtualKey: VK.rightWin, family: .command,
                        device: .rightCommand),
    ]

    /// kVK_* (ANSI positions) -> VK_*. The README table, entry by entry.
    private static let keyTable: [UInt16: UInt32] = {
        var table: [UInt16: UInt32] = [:]
        func ascii(_ character: Character) -> UInt32 { character.asciiValue.map(UInt32.init) ?? 0 }
        // Letters, by the key position of an ANSI keyboard.
        let letters: [(UInt16, Character)] = [
            (0, "A"), (1, "S"), (2, "D"), (3, "F"), (4, "H"), (5, "G"), (6, "Z"), (7, "X"),
            (8, "C"), (9, "V"), (11, "B"), (12, "Q"), (13, "W"), (14, "E"), (15, "R"), (16, "Y"),
            (17, "T"), (31, "O"), (32, "U"), (34, "I"), (35, "P"), (37, "L"), (38, "J"),
            (40, "K"), (45, "N"), (46, "M"),
        ]
        for (code, letter) in letters { table[code] = ascii(letter) }
        // The number row.
        let digits: [(UInt16, Character)] = [
            (18, "1"), (19, "2"), (20, "3"), (21, "4"), (23, "5"), (22, "6"), (26, "7"),
            (28, "8"), (25, "9"), (29, "0"),
        ]
        for (code, digit) in digits { table[code] = ascii(digit) }
        // The numeric keypad: 0 to 9 (kVK_ANSI_Keypad0 ... Keypad9; 90 is F20, not a keypad key).
        let keypad: [UInt16] = [82, 83, 84, 85, 86, 87, 88, 89, 91, 92]
        for (offset, code) in keypad.enumerated() { table[code] = VK.numpad0 + UInt32(offset) }
        // F1 ... F12, F13 ... F20: 0x70 + n.
        let functionKeys: [UInt16] = [
            122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111,  // F1 ... F12
            105, 107, 113, 106, 64, 79, 80, 90,                       // F13 ... F20
        ]
        for (offset, code) in functionKeys.enumerated() { table[code] = VK.f1 + UInt32(offset) }

        let others: [(UInt16, UInt32)] = [
            (24, VK.oemPlus), (27, VK.oemMinus), (30, VK.oem6), (33, VK.oem4), (39, VK.oem7),
            (41, VK.oem1), (42, VK.oem5), (43, VK.oemComma), (44, VK.oem2), (47, VK.oemPeriod),
            (50, VK.oem3), (10, VK.oem102), (93, VK.oem5), (94, VK.oem102), (95, VK.separator),
            (65, VK.decimal), (67, VK.multiply), (69, VK.add), (78, VK.subtract),
            (75, VK.divide), (71, VK.clear),
            (123, VK.left), (124, VK.right), (125, VK.down), (126, VK.up),
            (115, VK.home), (119, VK.end), (116, VK.prior), (121, VK.next),
            (117, VK.delete), (114, VK.insert),
            (36, VK.returnKey), (76, VK.returnKey), (48, VK.tab), (49, VK.space),
            (51, VK.back), (53, VK.escape),
        ]
        for (code, vk) in others { table[code] = vk }
        return table
    }()
}
