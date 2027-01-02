// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The switch keys of the Keys page (Chinese/English, input style, punctuation, full/half width, voice
// input) and how the configuration stores them, as settings/switch_keys.cc: a combination in shortcuts.*, or a
// modifier tapped alone in ascii_composer.switch_key (Shift_L/R, Control_L/R, Alt_L/R, which is
// Option). The rules of a combination are those of shared/src/keyboard_shortcut.cc, and the set is
// valid by the rules of switch_keys_valid (engine/src/config.cc): a set that breaks them makes the
// engine fall back to the defaults for all keys, so the page never writes one.
// Tests/SwitchKeyOracleTests.swift compares all of it with that C++ code.
//
// The voice key (shortcuts.voice_input, or "toggle_voice" on a modifier) is one of them. The input
// method uses the combination and every tapped modifier of it (mac/core/voice_key.cc); its box shows
// the combination first, as the others. Since Windows 1.8.2 its box is on the Voice input page and the
// other four on the Keys page; each page restores its own (`restoringDefaults(slots:)`). voice.key_mode,
// tapped or held, is not here.
//
// 混输's own key (Windows 1.9.6, shortcuts.mixed) gets in and out of it, so it is always a combination and
// cannot be cleared; Control with a digit picks a translation. The engine does not count it in the set that
// must be valid: a key another switch has only stops 混输's (`mixedIssue`).
//
// What differs from the Windows program, which writes every box when Apply is clicked (and so drops
// every tap that no box shows): here a change of one switch rewrites the keys that switch had or
// gets, and every other action stays as it is written (a hand-written "inline_ascii" on Shift
// survives a change of the punctuation key). The voice key is not given a modifier on which another
// switch has such a hidden tap, nor the other way round (`refusal`).

import Foundation

/// A key combination. The modifier bits are the engine's (cxxime/key_event.h), the key is a
/// Windows virtual key (the engine's key codes on every platform).
struct KeyShortcut: Equatable, Sendable {
    static let shift: UInt32 = 0x01
    static let control: UInt32 = 0x02
    static let option: UInt32 = 0x04  // the engine's Alt
    static let modifierMask: UInt32 = shift | control | option

    static let space: UInt32 = 0x20
    static let f1: UInt32 = 0x70
    static let f4: UInt32 = 0x73
    static let f11: UInt32 = 0x7A
    /// The punctuation keys and the names the file gives them.
    static let punctuationKeys: [(name: String, virtualKey: UInt32)] = [
        (";", 0xBA), ("=", 0xBB), (",", 0xBC), ("-", 0xBD), (".", 0xBE), ("/", 0xBF), ("`", 0xC0),
        ("[", 0xDB), ("\\", 0xDC), ("]", 0xDD), ("'", 0xDE),
    ]

    var modifiers: UInt32 = 0
    var virtualKey: UInt32 = 0

    static let disabled = KeyShortcut()
    var isEnabled: Bool { virtualKey != 0 }

    static func letter(_ character: Character) -> UInt32 { UInt32(character.asciiValue ?? 0) }

    private static func isLetterOrDigit(_ key: UInt32) -> Bool {
        (0x41...0x5A).contains(key) || (0x30...0x39).contains(key)
    }

    /// The name of the key ("E", "Space", "F5", ";"); nil for a key a shortcut cannot have.
    static func keyName(_ key: UInt32) -> String? {
        if isLetterOrDigit(key) { return String(UnicodeScalar(UInt8(key))) }
        if key == space { return "Space" }
        if (f1...f11).contains(key) { return "F\(key - f1 + 1)" }
        return punctuationKeys.first { $0.virtualKey == key }?.name
    }

    /// is_valid_keyboard_shortcut
    var isValid: Bool {
        if !isEnabled { return modifiers == 0 }
        return modifiers & ~Self.modifierMask == 0 && Self.keyName(virtualKey) != nil
    }

    /// is_common_app_shortcut: copy, paste, undo ... which a switch key would take from programs.
    var isCommonAppShortcut: Bool {
        if modifiers == Self.control { return "ACFSVXYZ".contains { Self.letter($0) == virtualKey } }
        return modifiers == Self.option && (virtualKey == Self.f4 || virtualKey == Self.space)
    }

    /// is_valid_input_mode_shortcut: what a switch key may be.
    var isValidSwitchKey: Bool {
        if !isValid { return false }
        if !isEnabled { return true }
        if isCommonAppShortcut { return false }
        if (Self.f1...Self.f11).contains(virtualKey) { return true }
        if modifiers == Self.shift && virtualKey == Self.space { return true }
        return modifiers & (Self.control | Self.option) != 0
    }

    /// is_reserved_mixed_shortcut: Control and a digit picks a translation, so 混输 cannot have it.
    var isReservedForMixed: Bool { modifiers == Self.control && (0x30...0x39).contains(virtualKey) }

    /// keyboard_shortcut_string: how the file spells it ("Ctrl+Alt+Shift+E", "disabled").
    var configString: String {
        guard isEnabled, isValid, let name = Self.keyName(virtualKey) else { return "disabled" }
        var value = ""
        if modifiers & Self.control != 0 { value += "Ctrl+" }
        if modifiers & Self.option != 0 { value += "Alt+" }
        if modifiers & Self.shift != 0 { value += "Shift+" }
        return value + name
    }

    /// parse_keyboard_shortcut: nil for text the engine does not take.
    static func parse(_ text: String) -> KeyShortcut? {
        var normalized: [UInt8] = []
        for byte in text.utf8 {
            if byte == UInt8(ascii: "_") {
                normalized.append(UInt8(ascii: "+"))
            } else if byte == 0x20 || (0x09...0x0D).contains(byte) {
                continue
            } else if (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) {
                normalized.append(byte - 32)
            } else {
                normalized.append(byte)
            }
        }
        if normalized == Array("DISABLED".utf8) { return .disabled }
        if normalized.isEmpty || normalized.last == UInt8(ascii: "+") { return nil }
        var parsed = KeyShortcut()
        for part in normalized.split(separator: UInt8(ascii: "+"), omittingEmptySubsequences: false) {
            let token = String(decoding: part, as: UTF8.self)
            let bit: UInt32? = token == "CTRL" ? control : token == "ALT" ? option : token == "SHIFT" ? shift : nil
            if let bit {
                if parsed.modifiers & bit != 0 { return nil }
                parsed.modifiers |= bit
            } else {
                guard parsed.virtualKey == 0, let key = virtualKey(named: token) else { return nil }
                parsed.virtualKey = key
            }
        }
        return parsed.isEnabled && parsed.isValid ? parsed : nil
    }

    private static func virtualKey(named token: String) -> UInt32? {
        let bytes = Array(token.utf8)
        if bytes.count == 1, isLetterOrDigit(UInt32(bytes[0])) { return UInt32(bytes[0]) }
        if token == "SPACE" { return space }
        if let key = punctuationKeys.first(where: { $0.name == token }) { return key.virtualKey }
        if (2...3).contains(bytes.count), bytes[0] == UInt8(ascii: "F") {
            let digits = bytes.dropFirst()
            guard digits.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }) else { return nil }
            let number = digits.reduce(UInt32(0)) { $0 * 10 + UInt32($1 - UInt8(ascii: "0")) }
            if (1...11).contains(number) { return f1 + number - 1 }
        }
        return nil
    }
}

/// A modifier that can be tapped alone. `allCases` is the order the Windows program reads them in.
enum ModifierFamily: CaseIterable, Sendable {
    case shift, control, option

    /// The names in ascii_composer.switch_key.
    var leftName: String { name + "_L" }
    var rightName: String { name + "_R" }
    private var name: String {
        switch self {
        case .shift: return "Shift"
        case .control: return "Control"
        case .option: return "Alt"
        }
    }

    var textKey: String {
        switch self {
        case .shift: return "keys.mod_shift"
        case .control: return "keys.mod_ctrl"
        case .option: return "keys.mod_alt"
        }
    }

    var modifierBit: UInt32 {
        switch self {
        case .shift: return KeyShortcut.shift
        case .control: return KeyShortcut.control
        case .option: return KeyShortcut.option
        }
    }
}

enum TapSide: CaseIterable, Sendable { case either, left, right }

/// A switch, in the box order of the Windows page.
enum SwitchSlot: Int, CaseIterable, Sendable, Identifiable {
    case chineseEnglish, inputStyle, punctuation, width, voice, correct, mixed

    var id: Int { rawValue }

    /// The page the box is on (slot_page of basic_view_model.cc).
    var page: SettingsPage { self == .voice ? .voice : self == .correct || self == .mixed ? .playground : .keys }

    /// The boxes the card of a page shows and restores. 混输's has buttons of its own (MixedKeyRows).
    static func boxes(on page: SettingsPage) -> [SwitchSlot] { allCases.filter { $0.page == page && $0 != .mixed } }

    /// The boxes of the Keys page.
    static let keysPage: [SwitchSlot] = [.chineseEnglish, .inputStyle, .punctuation, .width]

    /// The member of "shortcuts".
    var shortcutName: String {
        switch self {
        case .chineseEnglish: return "ascii_toggle"
        case .inputStyle: return "english_style"
        case .punctuation: return "punct_toggle"
        case .width: return "shape_toggle"
        case .voice: return "voice_input"
        case .correct: return "correct"
        case .mixed: return "mixed"
        }
    }

    /// The switch_key action of a tapped modifier. "code": the keys typed so far are committed as
    /// letters, then the mode switches.
    var tapAction: String {
        switch self {
        case .chineseEnglish: return "code"
        case .inputStyle: return "toggle_style"
        case .punctuation: return "toggle_punct"
        case .width: return "toggle_shape"
        case .voice: return "toggle_voice"
        case .correct: return "toggle_correct"  // never written: 改错 has combinations only
        case .mixed: return "toggle_mixed"  // nor this one
        }
    }

    var labelKey: String {
        switch self {
        case .chineseEnglish: return "keys.switch"
        case .inputStyle: return "keys.style"
        case .punctuation: return "keys.punct"
        case .width: return "keys.shape"
        case .voice: return "keys.voice"
        case .correct: return "keys.correct"
        case .mixed: return "playground.uni.mixed_key"
        }
    }

    var hintKey: String? {
        switch self {
        case .chineseEnglish: return "keys.switch_hint"
        case .inputStyle: return "keys.style_hint"
        case .voice: return "mac.keys.voice_hint"
        case .mixed: return "playground.uni.mixed_key_hint"
        case .punctuation, .width, .correct: return nil
        }
    }

    /// What a file without the key means in the macOS build (cxxime::Config under __APPLE__: the style
    /// key is Control+; because macOS takes Control+Space). The punctuation and width keys are the old
    /// ones for such a file: since Windows 1.9.5 none is the default (`restoredShortcut`).
    var defaultShortcut: KeyShortcut {
        switch self {
        case .inputStyle: return KeyShortcut(modifiers: KeyShortcut.control, virtualKey: 0xBA)
        case .punctuation: return KeyShortcut(modifiers: KeyShortcut.control, virtualKey: 0xBE)
        case .width: return KeyShortcut(modifiers: KeyShortcut.shift, virtualKey: KeyShortcut.space)
        case .correct: return KeyShortcut(modifiers: KeyShortcut.control | KeyShortcut.option, virtualKey: KeyShortcut.letter("G"))
        case .mixed: return KeyShortcut(modifiers: KeyShortcut.control | KeyShortcut.option, virtualKey: KeyShortcut.letter("M"))
        case .chineseEnglish, .voice: return .disabled
        }
    }

    /// What Restore defaults gives (reset_switch_keys): no punctuation nor width key since Windows 1.9.5.
    var restoredShortcut: KeyShortcut { self == .punctuation || self == .width ? .disabled : defaultShortcut }

    /// The switch a switch_key action belongs to: noop is none, and any action but the four toggles
    /// taps the Chinese/English switch (code, inline_ascii, clear, set_ascii_mode ...).
    static func owner(ofAction action: String?) -> SwitchSlot? {
        guard let action, action != "noop" else { return nil }
        return allCases.first { $0 != .chineseEnglish && $0.tapAction == action } ?? .chineseEnglish
    }
}

/// What a box holds.
enum KeyChoice: Equatable, Sendable {
    case none
    case tap(ModifierFamily, TapSide)
    case combo(KeyShortcut)
    /// Text in "shortcuts" that is no shortcut (the engine's own report never has it): shown as it is.
    case unknown(String)

    /// Whether two boxes may not both hold them: one modifier is for one switch, whichever side.
    func clashes(with other: KeyChoice) -> Bool {
        switch (self, other) {
        case let (.tap(a, _), .tap(b, _)): return a == b
        case let (.combo(a), .combo(b)): return a == b
        default: return false
        }
    }
}

/// The switch keys of a configuration document.
struct SwitchKeys: Equatable, Sendable {
    static let shortcutsPath = ["shortcuts"]
    static let tapPath = ["ascii_composer", "switch_key"]
    /// The members of switch_key the page may write. The others (Caps_Lock, Super_L ...) never change.
    static let tapNames: [String] = ModifierFamily.allCases.flatMap { [$0.leftName, $0.rightName] }
    /// What a document without any switch_key means: a tap of Shift is Chinese/English.
    static let defaultTapActions: [String: String] = [
        "Shift_L": "code", "Shift_R": "code", "Control_L": "noop", "Control_R": "noop",
    ]

    /// The text of each member of "shortcuts".
    private(set) var shortcuts: [SwitchSlot: String]
    /// switch_key, the six modifier members that are there.
    private(set) var tapActions: [String: String]
    /// shortcuts.activate_ime (Windows only; a switch key equal to it is refused by the engine).
    let activateIME: KeyShortcut
    /// 改错 or 高级模型 is off: its key, even the default one, is in nobody's way.
    let correctResting: Bool
    /// The same for 混输's key.
    let mixedResting: Bool

    init(document: JSONValue) {
        var texts: [SwitchSlot: String] = [:]
        for slot in SwitchSlot.allCases {
            texts[slot] = document.value(at: Self.shortcutsPath + [slot.shortcutName])?.stringValue
                ?? slot.defaultShortcut.configString
        }
        shortcuts = texts
        if let members = document.value(at: Self.tapPath)?.objectValue {
            tapActions = members.filter { Self.tapNames.contains($0.key) }.compactMapValues(\.stringValue)
        } else {
            tapActions = Self.defaultTapActions
        }
        activateIME = (document.value(at: Self.shortcutsPath + ["activate_ime"])?.stringValue)
            .flatMap(KeyShortcut.parse) ?? .disabled
        correctResting = !(document.value(at: AdvancedKeys.enable.path)?.boolValue == true
            && document.value(at: AdvancedKeys.correct.path)?.boolValue == true)
        mixedResting = !(document.value(at: AdvancedKeys.enable.path)?.boolValue == true
            && document.value(at: ["languages", "cycle"])?.arrayValue?.contains(.string(InputLanguage.mixed.id)) == true)
    }

    private func resting(_ slot: SwitchSlot) -> Bool {
        slot == .correct ? correctResting : slot == .mixed && mixedResting
    }

    /// Whether `other`'s key is kept from `slot` (reserves_key). 混输 takes no key at all that a switch has,
    /// also one that rests: the input method would then let nobody out of it.
    private func reserves(_ other: SwitchSlot, from slot: SwitchSlot) -> Bool {
        other != slot && (slot == .mixed || !resting(other))
    }

    /// Why 混输's key does not work now, a text key; nil: it does (usable_mixed_shortcut).
    var mixedIssue: String? {
        guard let mine = shortcuts[.mixed].flatMap(KeyShortcut.parse) else { return "keys.mixed_required" }
        if mine.isReservedForMixed { return "keys.mixed_reserved" }
        if !mine.isEnabled || !mine.isValidSwitchKey { return "keys.mixed_required" }
        let others = SwitchSlot.allCases.filter { $0 != .mixed }.compactMap { shortcuts[$0].flatMap(KeyShortcut.parse) }
        return others.contains(mine) || mine == activateIME ? "keys.mixed_conflict" : nil
    }

    // MARK: Reading (switch_key_choice)

    /// The combination of the switch, else its tapped modifier (one side when only that side has the
    /// switch's action), else none.
    func choice(_ slot: SwitchSlot) -> KeyChoice {
        let text = shortcuts[slot] ?? "disabled"
        guard let shortcut = KeyShortcut.parse(text) else { return .unknown(text) }
        if shortcut.isEnabled { return .combo(shortcut) }
        for family in ModifierFamily.allCases {
            let left = SwitchSlot.owner(ofAction: tapActions[family.leftName]) == slot
            let right = SwitchSlot.owner(ofAction: tapActions[family.rightName]) == slot
            if left && right { return .tap(family, .either) }
            if left { return .tap(family, .left) }
            if right { return .tap(family, .right) }
        }
        return .none
    }

    /// The choices of the boxes.
    var choices: [KeyChoice] { SwitchSlot.allCases.map(choice) }

    // MARK: Changing

    enum Refusal: Equatable, Sendable {
        /// Another switch has the key.
        case takenBy(SwitchSlot)
        /// It is the Windows "switch to the input method" shortcut of the configuration.
        case activateShortcut
        /// Not a key a switch may have.
        case notASwitchKey
        /// 改错 and 混输 have no key tapped alone.
        case needsCombination
        /// 混输 cannot be without a key.
        case mixedNeedsKey
        /// Control and a digit.
        case reservedForTranslations
    }

    /// Why `slot` may not have `choice` (nil: it may). Taking a key away is always allowed.
    func refusal(_ slot: SwitchSlot, _ choice: KeyChoice) -> Refusal? {
        switch choice {
        case .none: return slot == .mixed ? .mixedNeedsKey : nil
        case .unknown: return .notASwitchKey
        case let .tap(family, _):
            if slot == .correct || slot == .mixed { return .needsCombination }
            for other in SwitchSlot.allCases where other != slot && choice.clashes(with: self.choice(other)) {
                return .takenBy(other)
            }
            // A tap that no box shows (written by hand: behind a combination, or a second modifier)
            // is not lost. The voice key's is kept from every other switch, and the voice key takes
            // none of theirs. (Among the four others a hidden tap goes to the switch that is given
            // its modifier.)
            if choice != self.choice(slot) {
                let owners = [family.leftName, family.rightName].compactMap { SwitchSlot.owner(ofAction: tapActions[$0]) }
                if let other = owners.first(where: { $0 != slot && ($0 == .voice || slot == .voice) }) {
                    return .takenBy(other)
                }
            }
        case let .combo(shortcut):
            if !shortcut.isEnabled || !shortcut.isValidSwitchKey { return .notASwitchKey }
            if slot == .mixed && shortcut.isReservedForMixed { return .reservedForTranslations }
            for other in SwitchSlot.allCases where reserves(other, from: slot) && choice.clashes(with: self.choice(other)) {
                return .takenBy(other)
            }
            if shortcut == activateIME { return .activateShortcut }
        }
        return nil
    }

    /// The keys with `slot` set to `choice` (apply_switch_key_choices, for one box). The caller asks
    /// `refusal` first. The same choice changes nothing.
    func setting(_ slot: SwitchSlot, to choice: KeyChoice) -> SwitchKeys {
        if case .unknown = choice { return self }
        guard choice != self.choice(slot) else { return self }
        var result = self
        // 混输's key alone changes: a hand-written tap stays (set_choice).
        if slot == .mixed {
            guard case let .combo(shortcut) = choice else { return self }
            result.shortcuts[.mixed] = shortcut.configString
            return result
        }
        if case let .combo(shortcut) = choice {
            result.shortcuts[slot] = shortcut.configString
        } else {
            result.shortcuts[slot] = "disabled"
        }
        var wanted: [String] = []
        if case let .tap(family, side) = choice {
            if side != .right { wanted.append(family.leftName) }
            if side != .left { wanted.append(family.rightName) }
        }
        let had = Self.tapNames.filter { SwitchSlot.owner(ofAction: tapActions[$0]) == slot }
        for name in had where !wanted.contains(name) { result.tapActions[name] = "noop" }
        // A switch that had one action keeps it on its new key (a hand-written "inline_ascii").
        let actions = Set(had.compactMap { tapActions[$0] })
        let action = actions.count == 1 ? actions.first! : slot.tapAction
        for name in wanted where !had.contains(name) { result.tapActions[name] = action }
        return result.givingWay()
    }

    /// 改错's key gives way to another switch's and to the activate key (config.cc
    /// drop_taken_correct_shortcut): the keys as the input method then has them. Also what turning 改错
    /// or 高级模型 on does.
    func givingWay() -> SwitchKeys {
        guard let mine = shortcuts[.correct].flatMap(KeyShortcut.parse), mine.isEnabled else { return self }
        let others = SwitchSlot.allCases.filter { $0 != .correct && $0 != .mixed }.compactMap { shortcuts[$0].flatMap(KeyShortcut.parse) }
        guard others.contains(mine) || mine == activateIME else { return self }
        var result = self
        result.shortcuts[.correct] = "disabled"
        return result
    }

    // MARK: A key tapped alone (basic_view_model.cc of Windows 1.9.0)

    /// What the language switch's tapped key does with the letters typed so far, as the Keys page
    /// offers it (ascii_composer.shift_action).
    static let shiftActions = ["code", "clear", "candidate"]

    /// The tapped keys that switch the language (Shift by default): an action that is not noop nor
    /// another switch's toggle_*.
    var languageTapKeys: [String] {
        Self.tapNames.filter { name in
            guard let action = tapActions[name] else { return false }
            return action != "noop" && !action.hasPrefix("toggle_")
        }
    }

    /// The action of those keys when it is one the page offers (all the same), else "custom" (written
    /// in the file by hand, e.g. set_ascii_mode); "code" when no key is tapped for the language.
    var shiftAction: String {
        let keys = languageTapKeys
        guard let first = keys.first.flatMap({ tapActions[$0] }) else { return Self.shiftActions[0] }
        guard keys.allSatisfy({ tapActions[$0] == first }) else { return "custom" }
        return Self.shiftActions.contains(first) ? first : "custom"
    }

    /// The keys with every language tap key doing `action`; nil for an action the page does not offer
    /// ("custom" is shown, never chosen).
    func settingShiftAction(_ action: String) -> SwitchKeys? {
        guard Self.shiftActions.contains(action) else { return nil }
        var result = self
        for name in languageTapKeys { result.tapActions[name] = action }
        return result
    }

    // MARK: Restore defaults (reset_switch_keys)

    /// Every switch at its default (reset_switch_keys): the voice key has none, 改错 keeps its key
    /// unless another switch has it now. The pages restore
    /// only their own boxes (`restoringDefaults(slots:)`), from this.
    func restoringDefaults() -> SwitchKeys {
        var result = self
        for slot in SwitchSlot.allCases where slot != .correct {
            let shortcut = slot.restoredShortcut
            result.shortcuts[slot] = shortcut == activateIME ? "disabled" : shortcut.configString
        }
        for name in Self.tapNames {
            let isShift = name == ModifierFamily.shift.leftName || name == ModifierFamily.shift.rightName
            result.tapActions[name] = isShift ? SwitchSlot.chineseEnglish.tapAction : "noop"
        }
        return result.givingWay()
    }

    /// What a restore did: the keys, and the boxes of another page it cleared, in box order.
    struct Restored: Equatable, Sendable {
        var keys: SwitchKeys
        var cleared: [SwitchSlot] = []
        /// The box that could not have its default because another has that key (nil: the "switch to the
        /// input method" shortcut). Then nothing changed.
        var blocked: Blocked?
    }

    struct Blocked: Equatable, Sendable {
        let slot: SwitchSlot
        let other: SwitchSlot?
    }

    /// Only the boxes `slots` at their defaults (restore_defaults of basic_view_model.cc, Windows
    /// 1.8.2: the Keys page restores its four, the Voice input page the voice key). A box of the other
    /// page left with a key a restored box now has is cleared (two boxes never share a key): `cleared`.
    /// The other boxes keep their keys and any hand-written action stays where it is (`setting`).
    /// Where 混输 is one of the two, nothing is restored (Windows 1.9.6): neither the key out of it
    /// nor the one that has its default is cleared without a word.
    func restoringDefaults(slots: [SwitchSlot]) -> Restored {
        let defaults = restoringDefaults()
        // 改错 alone: its default key, or none when another switch has it.
        if slots == [.correct] {
            var result = self
            result.shortcuts[.correct] = SwitchSlot.correct.defaultShortcut.configString
            if !mixedResting && result.choice(.correct).clashes(with: choice(.mixed)) {
                return Restored(keys: self, blocked: Blocked(slot: .correct, other: .mixed))
            }
            return Restored(keys: result.givingWay())
        }
        if slots.contains(.mixed) && SwitchSlot.mixed.defaultShortcut == activateIME {
            return Restored(keys: self, blocked: Blocked(slot: .mixed, other: nil))
        }
        var cleared: [SwitchSlot] = []
        var result = self
        for other in SwitchSlot.allCases where !slots.contains(other) {
            let kept = choice(other)
            guard kept != .none,
                  let slot = SwitchSlot.allCases.first(where: {
                      slots.contains($0) && reserves(other, from: $0) && kept.clashes(with: defaults.choice($0))
                  }) else { continue }
            if slot == .mixed || other == .mixed {
                return Restored(keys: self, blocked: Blocked(slot: slot, other: other))
            }
            result = result.setting(other, to: .none)
            cleared.append(other)
        }
        for slot in SwitchSlot.allCases where slots.contains(slot) {
            // Emptied first: the default action goes on the default key (and a box with text the page
            // cannot read is written over).
            result = result.setting(slot, to: .none).setting(slot, to: defaults.choice(slot))
        }
        return Restored(keys: slots == [.mixed] ? result : result.givingWay(), cleared: cleared)
    }

    // MARK: Writing

    /// `document` with these keys: only the members that differ are written. A switch_key that is not
    /// there at all is written whole (one member alone would mean the others are "noop").
    func writing(to document: JSONValue) -> JSONValue {
        let old = SwitchKeys(document: document)
        var result = document
        for slot in SwitchSlot.allCases where shortcuts[slot] != old.shortcuts[slot] {
            result = result.setting(Self.shortcutsPath + [slot.shortcutName], to: .string(shortcuts[slot] ?? "disabled"))
        }
        let whole = document.value(at: Self.tapPath)?.objectValue == nil
        for name in Self.tapNames {
            guard let action = tapActions[name] else { continue }
            let before = old.tapActions[name]
            let differs = action != before && !(action == "noop" && before == nil)
            if differs || (whole && tapActions != old.tapActions) {
                result = result.setting(Self.tapPath + [name], to: .string(action))
            }
        }
        return result
    }

    /// The engine checks the switch keys as one set (a clash or a key it cannot read resets all of
    /// them), so a patch that writes one of them writes all the document has: nothing older in the
    /// user's file can then undo what the window shows.
    static func completing(_ patch: JSONValue, from document: JSONValue) -> JSONValue {
        let paths = SwitchSlot.allCases.map { shortcutsPath + [$0.shortcutName] } + tapNames.map { tapPath + [$0] }
        guard paths.contains(where: { patch.value(at: $0) != nil }) else { return patch }
        var result = patch
        for path in paths where result.value(at: path) == nil {
            if let value = document.value(at: path) { result = result.setting(path, to: value) }
        }
        return result
    }
}
