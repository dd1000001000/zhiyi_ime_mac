// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the adapter knows of the modifier keys. IMK delivers only flagsChanged events (no key
// up), so the state is the flags of the last flagsChanged event; `KeyMap.modifierKeyChange`
// turns two successive states into one key down or up. Pure: no AppKit.

import Foundation

struct ModifierTracker: Equatable, Sendable {
    /// The flags of the last flagsChanged event (device-dependent bits included), or empty after
    /// a reset.
    private(set) var flags: ModifierFlags = []
    /// A flagsChanged event was seen since the last reset: `flags` tells the state of the Caps
    /// Lock. Before that the lock is unknown and a Caps Lock event always counts as a change.
    private(set) var capsLockKnown = false
    /// Modifier keys that went down while Command was held and were therefore not given to the
    /// engine: their key up is not given either (a key up never outnumbers its key downs).
    var withheldDowns: Set<UInt32> = []

    /// The bits worth remembering: the five modifiers and the device-dependent ones.
    private static let tracked: ModifierFlags = ModifierFlags.relevant.union(KeyMap.deviceBits)

    /// A modifier the engine counts as a key (Shift, Control, Option) is down, so a Shift / Ctrl
    /// tap may be pending in the engine. Command and Caps Lock never start a tap.
    var hasModifierDown: Bool {
        !flags.isDisjoint(with: [.shift, .control, .option, .leftShift, .rightShift, .leftControl,
                                 .rightControl, .leftOption, .rightOption])
    }

    /// The state after a flagsChanged event.
    mutating func record(_ newFlags: ModifierFlags) {
        flags = newFlags.intersection(Self.tracked)
        capsLockKnown = true
    }

    /// Forgets the state (activation, focus lost): no modifier is considered down and the lock is
    /// unknown.
    mutating func reset() {
        flags = []
        capsLockKnown = false
        withheldDowns = []
    }

    /// The modifier state is now `current` (known from a key event): a pending tap was cancelled.
    /// Keeps `capsLockKnown` as it was.
    mutating func settle(to current: ModifierFlags) {
        flags = current.intersection(Self.tracked)
    }

    /// Whether the Caps Lock event that leaves the lock at `newFlags` changed the lock.
    func capsLockChanged(to newFlags: ModifierFlags) -> Bool {
        !capsLockKnown || flags.contains(.capsLock) != newFlags.contains(.capsLock)
    }
}
