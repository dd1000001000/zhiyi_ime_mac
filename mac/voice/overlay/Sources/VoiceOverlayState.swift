// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the voice bar is to show, changed from any thread and read by the main thread. The rules of
// each change are those of the public functions of server/src/voice_overlay.cc. No AppKit.

import CoreGraphics
import Foundation
import os

/// The number of levels kept: the bars of the waveform (kBars).
let voiceOverlayLevelCount = 22

/// The six colours of the theme the bar uses, each 0xBBGGRR (themes.json order).
struct VoiceOverlayPalette: Equatable, Sendable {
    var background: UInt32
    var border: UInt32
    var text: UInt32
    var commentText: UInt32
    var accent: UInt32
    var accentText: UInt32

    // moon_light and moon_dark of data/themes.json (a test compares them with the file): used when
    // no theme was given, by the system's appearance.
    static let light = VoiceOverlayPalette(background: 16_777_215, border: 13_418_937, text: 2_562_065,
                                           commentText: 7_562_587, accent: 2_562_065, accentText: 16_777_215)
    static let dark = VoiceOverlayPalette(background: 2_038_295, border: 6_115_398, text: 16_184_563,
                                          commentText: 12_695_472, accent: 9_139_300, accentText: 16_777_215)
}

struct VoiceOverlayConfig: Equatable, Sendable {
    var uiLanguage = "auto"
    var theme: VoiceOverlayPalette?
    var fontFamily = ""
}

/// The caret, in screen coordinates (y up), and the level of the client's window.
struct VoiceOverlayAnchor: Equatable, Sendable {
    var caret: CGRect
    var clientWindowLevel: Int

    /// nil for a rectangle no application can really have given.
    init?(x: Double, y: Double, width: Double, height: Double, clientWindowLevel: Int) {
        guard [x, y, width, height].allSatisfy(\.isFinite) else { return nil }
        if x == 0 && y == 0 && width == 0 && height == 0 { return nil }
        caret = CGRect(x: x, y: y, width: width, height: height).standardized
        self.clientWindowLevel = clientWindowLevel
    }
}

enum VoiceOverlayMode: Equatable, Sendable {
    case hidden, listening, recognizing, message
}

struct VoiceOverlayState: Equatable, Sendable {
    var mode = VoiceOverlayMode.hidden
    var message = VoiceOverlayMessage.noSpeech
    /// Newest last; 0 while nobody speaks.
    var levels = [Float](repeating: 0, count: voiceOverlayLevelCount)
    var partial = ""
    var config = VoiceOverlayConfig()
    var anchor: VoiceOverlayAnchor?
    /// Counts the show and hide calls: a new one restarts the animation or the message's time.
    var serial: UInt64 = 0

    // Each change returns true when the window has to be updated.

    mutating func showListening() -> Bool {
        mode = .listening
        levels = [Float](repeating: 0, count: voiceOverlayLevelCount)
        partial = ""
        serial &+= 1
        return true
    }

    mutating func addLevel(_ level: Float, speaking: Bool) {
        let clamped = level.isFinite ? min(max(level, 0), 1) : 0
        levels.removeFirst()
        levels.append(speaking ? clamped : 0)
    }

    mutating func showPartial(_ text: String) -> Bool {
        guard mode == .listening, partial.utf8.elementsEqual(text.utf8) == false else { return false }
        partial = text
        return true
    }

    mutating func showRecognizing() -> Bool {
        mode = .recognizing
        serial &+= 1
        return true
    }

    mutating func showMessage(_ shown: VoiceOverlayMessage) -> Bool {
        mode = .message
        message = shown
        serial &+= 1
        return true
    }

    mutating func hide() -> Bool {
        mode = .hidden
        serial &+= 1
        return true
    }
}

/// The state and a lock held only to copy or change it (an unfair lock: a waiting main thread lends
/// its priority to the holder). `scheduled` coalesces the updates queued on the main thread.
final class VoiceOverlayStore: Sendable {
    private struct Guarded {
        var state = VoiceOverlayState()
        var scheduled = false
    }

    private let guarded = OSAllocatedUnfairLock(initialState: Guarded())

    var state: VoiceOverlayState { guarded.withLock { $0.state } }

    /// Applies `change`; true when the caller has to queue an update of the window (none is queued
    /// yet and the change asks for one).
    func update(_ change: @Sendable (inout VoiceOverlayState) -> Bool) -> Bool {
        guarded.withLock { guarded in
            guard change(&guarded.state), !guarded.scheduled else { return false }
            guarded.scheduled = true
            return true
        }
    }

    /// The state for a queued update: changes made from now on queue another one.
    func takeForUpdate() -> VoiceOverlayState {
        guarded.withLock { guarded in
            guarded.scheduled = false
            return guarded.state
        }
    }

    /// The message of change `serial` has been shown long enough: hidden, unless something newer
    /// came. True when it was hidden.
    func expireMessage(serial: UInt64) -> Bool {
        guarded.withLock { guarded in
            guard guarded.state.mode == .message, guarded.state.serial == serial else { return false }
            guarded.state.mode = .hidden
            return true
        }
    }
}
