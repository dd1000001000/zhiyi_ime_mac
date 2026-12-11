// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the setup guide reads of the system: whether the input method's input source is listed, added
// and selected. Text Input Source Services, read only: no permission is needed, and nothing here
// enables, selects or registers anything (TISEnableInputSource and TISSelectInputSource are never
// called; GuideTests checks the sources for them).

import Carbon
import Foundation

@MainActor
enum SystemInputSources {
    /// `bundleIdentifier`: the input method's. Installed sources are listed too, added or not.
    static func state(bundleIdentifier: String) -> InputSourceState {
        let filter = [kTISPropertyBundleID as String: bundleIdentifier] as CFDictionary
        // No list at all is the system's answer for "nothing matches". Installed sources are
        // listed too; which of them mean "added" is InputSourceState.of(parts:).
        let list = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource] ?? []
        return InputSourceState.of(parts: list.map {
            (holdsModes: type($0) == kTISTypeKeyboardInputMethodModeEnabled as String,
             selectable: flag($0, kTISPropertyInputSourceIsSelectCapable),
             enabled: flag($0, kTISPropertyInputSourceIsEnabled),
             selected: flag($0, kTISPropertyInputSourceIsSelected))
        })
    }

    private static func type(_ source: TISInputSource) -> String {
        guard let value = TISGetInputSourceProperty(source, kTISPropertyInputSourceType) else { return "" }
        return Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String
    }

    private static func flag(_ source: TISInputSource, _ key: CFString) -> Bool {
        guard let value = TISGetInputSourceProperty(source, key) else { return false }
        return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(value).takeUnretainedValue())
    }
}
