// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Issue #62: the input method has two input modes in the system's list (Info.plist
// ComponentInputModeDict): Simplified (<bundle>.Hans) and Traditional (<bundle>.Hant). The
// system tells the controller which one the user picked (setValue:forTag:client: with
// kTextServiceInputModePropertyTag). This decides what the engine is told. Pure: no AppKit.
//
// The system mode does not follow the engine: a Shift tap that goes to Traditional leaves the
// system's Simplified mode selected (macOS has no way for an input method to change it without
// the user). So the engine is told only when the mode the system names changes, never because it
// names the same one again (each activation may repeat it).
//
// A mode counts as the current one only once the engine is in it (`took`): Traditional chosen
// while Traditional is not ticked in the settings is first ticked (InputAdapter.inputModeSelected:
// the tick is saved, then Traditional asked for), and without Traditional's data the engine stays
// in Simplified; the same mode chosen again must still ask for Traditional (not wait for
// Simplified first).

import Foundation

struct InputModeSwitch {
    /// The suffix of the Traditional mode's identifier.
    static let traditionalSuffix = ".Hant"
    /// The suffix of the Simplified mode's identifier.
    static let simplifiedSuffix = ".Hans"

    /// The mode the system named last in this process that took effect; nil before the first.
    private(set) var current: String?

    /// The menu command that does what choosing `mode` asks, with the engine's `status` now: the
    /// Traditional mode asks for Traditional; the Simplified mode asks for Simplified only when
    /// the engine is in Traditional (English stays English). nil: nothing to do (the same mode
    /// again, an unknown one, or the engine is there already); the mode is then current. The
    /// first Simplified mode of the process is only stored: the language saved last (a Shift
    /// tap to Traditional) stays. A command returned is not current yet: the caller reports what
    /// the engine did with `took`.
    mutating func selected(_ mode: String, status: ImeStatus) -> MenuCommand? {
        guard mode != current else { return nil }
        let first = current == nil
        var command: MenuCommand?
        if mode.hasSuffix(Self.traditionalSuffix) {
            command = status.language == .traditional ? nil : .traditional
        } else if mode.hasSuffix(Self.simplifiedSuffix) {
            command = !first && status.language == .traditional ? .chinese : nil
        }
        if command == nil { current = mode }
        return command
    }

    /// The command `selected` returned for `mode` was performed and the engine is now in
    /// `status`: the mode is current only when the engine went there (Traditional refused
    /// because it is not ticked leaves it as it was, so the same mode chosen again asks again).
    mutating func took(_ mode: String, status: ImeStatus) {
        if mode.hasSuffix(Self.traditionalSuffix) {
            if status.language == .traditional { current = mode }
        } else if status.language != .traditional {
            current = mode
        }
    }
}
