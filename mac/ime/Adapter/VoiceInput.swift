// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the adapter needs for voice input besides the session (BridgeSession.swift): the voice key
// as one input box reads it, and timers. Pure: Foundation only; tests give their own.
//
// The behaviour is that of the Windows text service (tsf/src/text_service_voice.cpp,
// text_service_gesture.cpp; docs/voice-input.md): mac/ime/README.md, "Voice input".

import Foundation

/// The key codes the voice key reader gives the engine (cxxime::kVoiceKey*).
enum VoiceKeyCode {
    static let press: UInt32 = 0x97
    static let release: UInt32 = 0x98
    static let cancel: UInt32 = 0x99
}

/// The voice key of one input box (ZYBVoiceKeys; mac/core/voice_key.h). `send` hands one of
/// `VoiceKeyCode` to the engine and answers where voice input is afterwards.
@MainActor
protocol VoiceKeys: AnyObject {
    /// Issue #98: Chinese is composed (not a line of 混输), there are candidates and nothing is
    /// recorded: a Shift or Control that picks the second or third one is then no voice key. Set
    /// before every call below but `focusLost`.
    var candidatesToPick: Bool { get set }
    /// A key that is no modifier went down. True: it is the voice shortcut, to be consumed.
    func keyDown(_ virtualKey: UInt32, modifiers: EngineModifiers, isRepeat: Bool,
                 time: TimeInterval, send: (UInt32) -> VoiceState) -> Bool
    /// Shift, Control or Option went down or up. `spoiled`: this release is no tap.
    func modifierKey(_ virtualKey: UInt32, isDown: Bool, modifiers: EngineModifiers,
                     spoiled: Bool, time: TimeInterval, send: (UInt32) -> VoiceState)
    /// Command, Caps Lock, a key with Command or without a virtual key.
    func otherKey(time: TimeInterval, send: (UInt32) -> VoiceState)
    /// While `needsTicks`: long presses begin, and a modifier whose release never came ends.
    func tick(time: TimeInterval, held: (UInt32) -> Bool, send: (UInt32) -> VoiceState)
    /// The input box lost the focus: every press is forgotten.
    func focusLost()
    var needsTicks: Bool { get }
}

/// A repeating timer on the main thread.
@MainActor
protocol VoiceTimer: AnyObject {
    func cancel()
}

/// Makes a timer that calls `action` every `interval` seconds until cancelled.
typealias VoiceTimerFactory =
    @MainActor (_ interval: TimeInterval, _ action: @escaping @MainActor () -> Void) -> VoiceTimer

/// The timers of the running input method: on the main run loop, also while a menu is open or a
/// window is dragged.
@MainActor
final class RunLoopVoiceTimer: VoiceTimer {
    private var timer: Timer?

    init(interval: TimeInterval, action: @escaping @MainActor () -> Void) {
        let timer = Timer(timeInterval: interval, repeats: true) { _ in
            MainActor.assumeIsolated { action() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
    }
}

extension KeyMap {
    /// Whether the Shift, Control or Option key `virtualKey` is down in `flags` (the state of the
    /// keyboard, not of an event): the bit of that physical key when `flags` has any such bit,
    /// else the family's.
    static func isModifierDown(_ virtualKey: UInt32, in flags: ModifierFlags) -> Bool {
        let family: ModifierFlags
        let device: ModifierFlags
        switch virtualKey {
        case VK.leftShift: (family, device) = (.shift, .leftShift)
        case VK.rightShift: (family, device) = (.shift, .rightShift)
        case VK.leftControl: (family, device) = (.control, .leftControl)
        case VK.rightControl: (family, device) = (.control, .rightControl)
        case VK.leftMenu: (family, device) = (.option, .leftOption)
        case VK.rightMenu: (family, device) = (.option, .rightOption)
        default: return false
        }
        return flags.isDisjoint(with: deviceBits) ? flags.contains(family) : flags.contains(device)
    }
}
