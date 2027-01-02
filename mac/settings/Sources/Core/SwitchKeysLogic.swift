// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the switch key card does and says (the view is App/SwitchKeyViews.swift): the words of a
// box, the note about a key macOS itself uses, and the changes: refused, or written to the model
// and checked against what the input method then reports.

import Combine
import Foundation

/// The advisory note of a combination: what macOS or its programs commonly use it for. A note only
/// (the user's system settings are not read, and the key is taken all the same).
enum SystemShortcutAdvice {
    static func textKey(for shortcut: KeyShortcut) -> String? {
        let control = KeyShortcut.control, option = KeyShortcut.option, shift = KeyShortcut.shift
        let key = shortcut.virtualKey, modifiers = shortcut.modifiers
        guard shortcut.isEnabled else { return nil }
        if key == KeyShortcut.space && (modifiers == control || modifiers == control | option) {
            return "mac.keys.advice_input_source"
        }
        if (KeyShortcut.f1...KeyShortcut.f11).contains(key) {
            if modifiers == 0 { return "mac.keys.advice_function_key" }
            if modifiers == control && key < KeyShortcut.f1 + 8 { return "mac.keys.advice_keyboard_focus" }
            return nil
        }
        if modifiers == control {
            if (KeyShortcut.letter("1")...KeyShortcut.letter("9")).contains(key) { return "mac.keys.advice_desktops" }
            // Text fields (Emacs keys) and terminals; the common ones are refused outright.
            if "BDEHKLNOPRTUW".contains(where: { KeyShortcut.letter($0) == key }) || key == 0xC0 {
                return "mac.keys.advice_editing"
            }
        }
        if modifiers == option || modifiers == option | shift,
           !(KeyShortcut.f1...KeyShortcut.f11).contains(key) {
            return "mac.keys.advice_option"
        }
        return nil
    }
}

/// The words of the card.
enum SwitchKeyText {
    /// "Shift", "右 Control".
    static func modifier(_ family: ModifierFamily, _ side: TapSide, _ strings: UIStrings) -> String {
        let name = strings(family.textKey)
        switch side {
        case .either: return name
        case .left: return strings("keys.side_left") + " " + name
        case .right: return strings("keys.side_right") + " " + name
        }
    }

    /// What a box shows: its key, or while it records the invitation to press one (why a key was not
    /// taken is said under the row, which can wrap).
    static func box(_ choice: KeyChoice, recording: Bool, _ strings: UIStrings) -> String {
        recording ? strings("keys.press") : name(of: choice, strings)
    }

    /// The name of a key.
    static func name(of choice: KeyChoice, _ strings: UIStrings) -> String {
        switch choice {
        case .none: return strings("keys.none")
        case let .tap(family, side): return modifier(family, side, strings)
        case let .combo(shortcut):
            var parts: [String] = []
            for family in [ModifierFamily.control, .option, .shift] where shortcut.modifiers & family.modifierBit != 0 {
                parts.append(strings(family.textKey))
            }
            parts.append(KeyShortcut.keyName(shortcut.virtualKey) ?? "?")
            return parts.joined(separator: " + ")
        case let .unknown(text): return text
        }
    }

    /// An item of the side menu: "either side", "left Shift only".
    static func side(_ side: TapSide, of family: ModifierFamily, _ strings: UIStrings) -> String {
        side == .either ? strings("keys.side_either")
                        : strings.format("keys.side_only", [modifier(family, side, strings)])
    }

    /// The name of a switch: its label without the colon.
    static func slot(_ slot: SwitchSlot, _ strings: UIStrings) -> String {
        var label = strings(slot.labelKey)
        while let last = label.last, last == ":" || last == "：" || last == " " { label.removeLast() }
        return label
    }

    /// Why `slot` did not get the key: another box has it, named with its page when that is another
    /// page (keys.taken_on_page).
    static func refusal(_ refusal: SwitchKeys.Refusal, for slot: SwitchSlot? = nil, _ strings: UIStrings) -> String {
        switch refusal {
        case let .takenBy(other):
            if let slot, other.page != slot.page {
                return strings.format("keys.taken_on_page", [self.slot(other, strings), strings(PageRegistry.info(for: other.page).titleKey)])
            }
            return strings.format("keys.taken", [self.slot(other, strings)])
        case .activateShortcut: return strings("keys.conflict")
        case .notASwitchKey: return strings("keys.invalid")
        case .needsCombination: return strings("keys.need_combo")
        case .mixedNeedsKey: return strings("keys.mixed_required")
        case .reservedForTranslations: return strings("keys.mixed_reserved")
        }
    }

    /// Under the voice key: "Hold" is chosen and the key is a combination, which cannot be held
    /// here (InputMethodKit delivers no key up; mac/core/voice_key.h). nil: nothing to say.
    static func holdNote(mode: String, voiceKey: KeyChoice) -> String? {
        guard mode == "hold", case .combo = voiceKey else { return nil }
        return "mac.keys.voice_hold_combo"
    }

    /// The question of Restore defaults: the Keys page's four boxes, the Voice input page's voice
    /// key and how it is pressed, or 改错's key.
    static func restoreQuestion(_ page: SettingsPage, _ strings: UIStrings) -> String {
        page == .playground ? strings("mac.keys.correct_restore_confirm")
            : strings(page == .voice ? "voice.key_restore_confirm" : "keys.restore_confirm")
    }

    /// Why a restore changed nothing: the switch that has the key, as in `refusal`.
    static func blockedNote(_ blocked: SwitchKeys.Blocked, _ strings: UIStrings) -> String {
        guard let other = blocked.other else { return strings("keys.conflict") }
        return refusal(.takenBy(other), for: blocked.slot, strings)
    }

    /// What a restore cleared on the other page (keys.voice_cleared on the Keys page,
    /// keys.other_cleared on the Voice input page); nil when nothing was.
    static func clearedNote(_ cleared: [SwitchSlot], restoredOn page: SettingsPage, _ strings: UIStrings) -> String? {
        guard !cleared.isEmpty else { return nil }
        if page == .keys && cleared == [.voice] { return strings("keys.voice_cleared") }
        return cleared.map {
            strings.format("keys.other_cleared", [slot($0, strings), strings(PageRegistry.info(for: $0.page).titleKey)])
        }.joined(separator: "\n")
    }
}

/// The changes the card makes.
@MainActor
final class SwitchKeysEditor: ObservableObject {
    struct Refused: Equatable {
        let slot: SwitchSlot
        let reason: SwitchKeys.Refusal
    }

    /// The last change that was refused, until the next one.
    @Published private(set) var refused: Refused?
    /// The question of Restore defaults is on the window.
    @Published var confirmingRestore = false
    /// What the last restore cleared on the other page (SwitchKeyText.clearedNote), until the next change.
    @Published private(set) var cleared: [SwitchSlot] = []
    /// The restore that was asked for changed nothing: 混输 has, or needs, a key of another switch.
    @Published private(set) var blocked: SwitchKeys.Blocked?
    /// The input method saved, but reports other keys than the ones chosen.
    @Published private(set) var notKept = false
    private var generation = 0
    /// The check of the last change (the tests wait for it).
    private(set) var checking: Task<Void, Never>?

    /// Sets the key of `slot`; false (and `refused` says why) when it may not have it.
    @discardableResult
    func choose(_ slot: SwitchSlot, _ choice: KeyChoice, in model: ConfigModel) -> Bool {
        let keys = SwitchKeys(document: model.document)
        refused = nil
        cleared = []
        blocked = nil
        if let reason = keys.refusal(slot, choice) {
            refused = Refused(slot: slot, reason: reason)
            return false
        }
        return write(keys.setting(slot, to: choice), over: keys, in: model)
    }

    /// Restore defaults: asks first.
    func askRestore() {
        refused = nil
        blocked = nil
        confirmingRestore = true
    }

    /// What the question's button does: the boxes of `page` at their defaults (the Voice input page
    /// also voice.key_mode), a box of the other page with the same key cleared (`cleared`).
    @discardableResult
    func restoreDefaults(on page: SettingsPage, in model: ConfigModel) -> Bool {
        restoreDefaults(SwitchSlot.boxes(on: page), on: page, in: model)
    }

    /// The same for 混输's key alone.
    @discardableResult
    func restoreMixed(in model: ConfigModel) -> Bool { restoreDefaults([.mixed], on: .playground, in: model) }

    private func restoreDefaults(_ slots: [SwitchSlot], on page: SettingsPage, in model: ConfigModel) -> Bool {
        let keys = SwitchKeys(document: model.document)
        refused = nil
        let restored = keys.restoringDefaults(slots: slots)
        blocked = restored.blocked
        cleared = []
        guard restored.blocked == nil else { return false }
        guard write(restored.keys, over: keys, in: model) else { return false }
        cleared = restored.cleared
        if page == .voice { model.reset(VoiceKeys.keyMode) }
        return true
    }

    func dismissRefusal() { refused = nil }

    private func write(_ keys: SwitchKeys, over old: SwitchKeys, in model: ConfigModel) -> Bool {
        if keys == old { return true }
        generation += 1
        notKept = false
        let mine = generation
        let failures = model.failedSaves
        guard model.setSwitchKeys(keys) else { return false }
        let chosen = keys.choices
        checking = Task { @MainActor [weak self] in
            await model.flush()
            // A later change has its own check; a failed save has its own message.
            guard let self, mine == self.generation, failures == model.failedSaves else { return }
            if SwitchKeys(document: model.document).choices != chosen { self.notKept = true }
        }
        return true
    }
}
