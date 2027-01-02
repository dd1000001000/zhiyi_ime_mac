// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Stand-ins for the voice key reader and the timers. The reader here decides nothing: a test says
// what each call sends to the engine, and sees what the adapter asked of it. The real reader is
// tested in mac/core/tests/voice_key_test.cc and, with the adapter, in mac/ime/Tests/voice.

import Foundation

@MainActor
final class FakeVoiceKeys: VoiceKeys {
    enum Call: Equatable {
        case keyDown(UInt32, EngineModifiers, isRepeat: Bool)
        case modifier(UInt32, isDown: Bool, spoiled: Bool)
        case otherKey
        case tick
        case focusLost
    }

    typealias Send = (UInt32) -> VoiceState

    private(set) var calls: [Call] = []
    var needsTicks = false
    var candidatesToPick = false
    /// Answers whether the key is the voice shortcut (and may send).
    var onKeyDown: ((UInt32, Send) -> Bool)?
    var onModifier: ((UInt32, Bool, Send) -> Void)?
    var onOtherKey: ((Send) -> Void)?
    var onTick: (((UInt32) -> Bool, Send) -> Void)?

    func count(_ call: Call) -> Int { calls.filter { $0 == call }.count }
    func forgetCalls() { calls.removeAll() }

    func keyDown(_ virtualKey: UInt32, modifiers: EngineModifiers, isRepeat: Bool,
                 time: TimeInterval, send: (UInt32) -> VoiceState) -> Bool {
        calls.append(.keyDown(virtualKey, modifiers, isRepeat: isRepeat))
        return onKeyDown?(virtualKey, send) ?? false
    }

    func modifierKey(_ virtualKey: UInt32, isDown: Bool, modifiers: EngineModifiers,
                     spoiled: Bool, time: TimeInterval, send: (UInt32) -> VoiceState) {
        calls.append(.modifier(virtualKey, isDown: isDown, spoiled: spoiled))
        onModifier?(virtualKey, isDown, send)
    }

    func otherKey(time: TimeInterval, send: (UInt32) -> VoiceState) {
        calls.append(.otherKey)
        onOtherKey?(send)
    }

    func tick(time: TimeInterval, held: (UInt32) -> Bool, send: (UInt32) -> VoiceState) {
        calls.append(.tick)
        onTick?(held, send)
    }

    func focusLost() {
        calls.append(.focusLost)
        needsTicks = false
    }
}

@MainActor
final class FakeTimers {
    final class FakeTimer: VoiceTimer {
        let interval: TimeInterval
        let action: @MainActor () -> Void
        private(set) var cancelled = false

        init(interval: TimeInterval, action: @escaping @MainActor () -> Void) {
            self.interval = interval
            self.action = action
        }

        func cancel() { cancelled = true }
    }

    private(set) var made: [FakeTimer] = []

    var factory: VoiceTimerFactory {
        { interval, action in
            let timer = FakeTimer(interval: interval, action: action)
            self.made.append(timer)
            return timer
        }
    }

    func running(_ interval: TimeInterval) -> [FakeTimer] {
        made.filter { !$0.cancelled && $0.interval == interval }
    }

    /// The running timers of that interval each fire once.
    func fire(_ interval: TimeInterval) {
        for timer in running(interval) { timer.action() }
    }
}
