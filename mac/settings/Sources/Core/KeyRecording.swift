// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// One recording of a switch key box, from the events of the keyboard (settings/key_capture.cc:
// on_key_down, on_key_up): a combination is taken at its key down, a modifier at its release when no
// other key came with it (as either side; the side is picked afterwards). Escape alone cancels.
// What macOS adds: Command is no part of any switch key, and a key is known by its position
// (NSEvent.keyCode), translated as the input method translates it (mac/ime/Adapter/KeyMap.swift;
// a test compares the tables). The App feeds it from an event monitor (App/KeyRecorder.swift).
// A shortcut macOS or another program takes for itself (Control+Space, Control+arrows, a global
// Option+Space) never arrives: only the modifier's release does. Before taking a modifier as a tap
// the recording therefore asks whether any key went down since the modifier did (KeyboardActivity).

import Foundation

/// What the login session knows of key presses, whoever got them. The App gives the system's.
struct KeyboardActivity: Sendable {
    /// Seconds since the last key down.
    var secondsSinceKeyDown: @Sendable () -> Double
    /// Now, on the clock of NSEvent.timestamp.
    var uptime: @Sendable () -> Double

    func keyPressed(since start: Double) -> Bool { secondsSinceKeyDown() < uptime() - start }
}

struct KeyRecording: Equatable, Sendable {
    /// NSEvent.ModifierFlags.rawValue, the bits used here (device bits: IOKit NX_DEVICE*KEYMASK).
    enum Flag {
        static let capsLock: UInt = 1 << 16
        static let shift: UInt = 1 << 17
        static let control: UInt = 1 << 18
        static let option: UInt = 1 << 19
        static let command: UInt = 1 << 20
        static let held: UInt = shift | control | option | command
        static let deviceBits: UInt = 0x207F
    }

    enum Rejection: Equatable, Sendable {
        case unsupported
        case common
        case needsCombination
        case command
        /// A key was pressed with the modifier, and something else got it.
        case takenElsewhere

        var textKey: String {
            switch self {
            case .unsupported: return "keys.unsupported"
            case .common: return "keys.common"
            case .needsCombination: return "keys.need_combo"
            case .command: return "mac.keys.command"
            case .takenElsewhere: return "mac.keys.taken_elsewhere"
            }
        }
    }

    enum Step: Equatable, Sendable {
        /// Nothing to show yet.
        case ignore
        case choose(KeyChoice)
        /// Escape: the box keeps its key.
        case cancel
        /// Not taken; the box goes on recording and says why.
        case reject(Rejection)
    }

    private struct Modifier {
        let family: ModifierFamily
        let familyFlag: UInt
        let deviceFlag: UInt
    }

    /// kVK_* of the modifiers that can be tapped.
    private static let modifierKeys: [UInt16: Modifier] = [
        56: Modifier(family: .shift, familyFlag: Flag.shift, deviceFlag: 0x0002),
        60: Modifier(family: .shift, familyFlag: Flag.shift, deviceFlag: 0x0004),
        59: Modifier(family: .control, familyFlag: Flag.control, deviceFlag: 0x0001),
        62: Modifier(family: .control, familyFlag: Flag.control, deviceFlag: 0x2000),
        58: Modifier(family: .option, familyFlag: Flag.option, deviceFlag: 0x0020),
        61: Modifier(family: .option, familyFlag: Flag.option, deviceFlag: 0x0040),
    ]
    static let escapeKeyCode: UInt16 = 53
    private static let capsLockKeyCode: UInt16 = 57
    private static let commandKeyCodes: Set<UInt16> = [54, 55]

    /// kVK_* (ANSI positions) -> VK_* of the keys a shortcut can be made of. Any other key is one
    /// the engine takes in no shortcut.
    static let virtualKeys: [UInt16: UInt32] = {
        var table: [UInt16: UInt32] = [:]
        let letters: [(UInt16, Character)] = [
            (0, "A"), (1, "S"), (2, "D"), (3, "F"), (4, "H"), (5, "G"), (6, "Z"), (7, "X"), (8, "C"),
            (9, "V"), (11, "B"), (12, "Q"), (13, "W"), (14, "E"), (15, "R"), (16, "Y"), (17, "T"),
            (31, "O"), (32, "U"), (34, "I"), (35, "P"), (37, "L"), (38, "J"), (40, "K"), (45, "N"),
            (46, "M"),
        ]
        let digits: [(UInt16, Character)] = [
            (18, "1"), (19, "2"), (20, "3"), (21, "4"), (23, "5"), (22, "6"), (26, "7"), (28, "8"),
            (25, "9"), (29, "0"),
        ]
        for (code, character) in letters + digits { table[code] = KeyShortcut.letter(character) }
        let functionKeys: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103]  // F1 ... F11
        for (offset, code) in functionKeys.enumerated() { table[code] = KeyShortcut.f1 + UInt32(offset) }
        let punctuation: [(UInt16, UInt32)] = [
            (41, 0xBA), (24, 0xBB), (43, 0xBC), (27, 0xBD), (47, 0xBE), (44, 0xBF), (50, 0xC0),
            (33, 0xDB), (42, 0xDC), (93, 0xDC), (30, 0xDD), (39, 0xDE), (49, KeyShortcut.space),
        ]
        for (code, key) in punctuation { table[code] = key }
        return table
    }()

    private var flags: UInt
    private var modifiersSeen: UInt32 = 0
    /// When the first of them went down.
    private var modifierDownAt: Double = 0
    /// Something else happened while the modifiers were down: releasing them is no tap.
    private var otherKeySeen: Bool

    /// `flags`: what is held when the recording starts (a modifier held then is never a tap).
    init(flags: UInt = 0) {
        self.flags = flags
        otherKeySeen = flags & Flag.held != 0
    }

    mutating func keyDown(keyCode: UInt16, flags newFlags: UInt, isRepeat: Bool) -> Step {
        flags = newFlags
        if isRepeat { return .ignore }
        otherKeySeen = true
        if newFlags & Flag.command != 0 { return .reject(.command) }
        var modifiers: UInt32 = 0
        if newFlags & Flag.shift != 0 { modifiers |= KeyShortcut.shift }
        if newFlags & Flag.control != 0 { modifiers |= KeyShortcut.control }
        if newFlags & Flag.option != 0 { modifiers |= KeyShortcut.option }
        if keyCode == Self.escapeKeyCode && modifiers == 0 { return .cancel }
        guard let key = Self.virtualKeys[keyCode] else { return .reject(.unsupported) }
        let shortcut = KeyShortcut(modifiers: modifiers, virtualKey: key)
        if shortcut.isCommonAppShortcut { return .reject(.common) }
        if !shortcut.isValidSwitchKey { return .reject(shortcut.isValid ? .needsCombination : .unsupported) }
        return .choose(.combo(shortcut))
    }

    /// `time`: the event's (NSEvent.timestamp). `keyPressedSince`: whether a key went down after
    /// that time, also one that did not arrive here.
    mutating func flagsChanged(keyCode: UInt16, flags newFlags: UInt, time: Double,
                               keyPressedSince: (Double) -> Bool) -> Step {
        let previous = flags
        flags = newFlags
        if keyCode == Self.capsLockKeyCode {
            otherKeySeen = true
            return .reject(.unsupported)
        }
        if Self.commandKeyCodes.contains(keyCode) {
            otherKeySeen = true
            if newFlags & Flag.command != 0 { return .reject(.command) }
            settleWhenReleased()
            return .ignore
        }
        guard let modifier = Self.modifierKeys[keyCode] else { return .ignore }  // Fn
        // Which physical key moved is the device bit's to say, when the event has any.
        let hasDeviceBits = (previous | newFlags) & Flag.deviceBits != 0
        let isDown = newFlags & (hasDeviceBits ? modifier.deviceFlag : modifier.familyFlag) != 0
        if isDown {
            if newFlags & Flag.command != 0 { otherKeySeen = true }
            if modifiersSeen == 0 { modifierDownAt = time }
            modifiersSeen |= modifier.family.modifierBit
            return .ignore
        }
        let alone = !otherKeySeen && modifiersSeen == modifier.family.modifierBit
        let taken = alone && keyPressedSince(modifierDownAt)
        if alone && !taken { return .choose(.tap(modifier.family, .either)) }
        if taken { otherKeySeen = true }
        settleWhenReleased()
        return taken ? .reject(.takenElsewhere) : .ignore
    }

    private mutating func settleWhenReleased() {
        if flags & Flag.held == 0 {
            modifiersSeen = 0
            otherKeySeen = false
        }
    }
}
