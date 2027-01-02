// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the voice bar is to show, changed from any thread and read by the main thread. The rules of
// each change are those of the public functions of server/src/voice_overlay.cc (Windows 1.9.4). No AppKit.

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
    // no theme was given (following the system), by the system's appearance.
    static let light = VoiceOverlayPalette(background: 16_447_735, border: 14_013_394, text: 2_234_645,
                                           commentText: 4_734_006, accent: 14_181_139, accentText: 16_777_215)
    static let dark = VoiceOverlayPalette(background: 3_090_469, border: 1_249_295, text: 16_315_634,
                                          commentText: 14_669_521, accent: 16_237_729, accentText: 3_349_003)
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

/// A voice plugin recognizing: its name and the seconds waited so far.
struct VoiceOverlayWait: Equatable, Sendable {
    var name: String
    var seconds: Int
}

enum VoiceOverlayMode: Equatable, Sendable {
    case hidden, listening, recognizing, message
}

struct VoiceOverlayState: Equatable, Sendable {
    var mode = VoiceOverlayMode.hidden
    var message = VoiceOverlayMessage.noSpeech
    /// Shown in the place of the message's words ("" the words).
    var trouble = ""
    /// Newest last; 0 while nobody speaks.
    var levels = [Float](repeating: 0, count: voiceOverlayLevelCount)
    var partial = ""
    /// The seconds until the recording ends by itself; nil: not shown.
    var timeLeft: Int?
    /// While a plugin recognizes.
    var wait: VoiceOverlayWait?
    /// Recognizing: `partial`, the plugin's text while speaking, stays on the bar.
    var keepsText = false
    var config = VoiceOverlayConfig()
    var anchor: VoiceOverlayAnchor?
    /// Counts the show and hide calls: a new one restarts the animation or the message's time.
    var serial: UInt64 = 0

    // Each change returns true when the window has to be updated.

    mutating func showListening() -> Bool {
        mode = .listening
        levels = [Float](repeating: 0, count: voiceOverlayLevelCount)
        partial = ""
        timeLeft = nil
        wait = nil
        keepsText = false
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

    mutating func showTimeLeft(_ seconds: Int?) -> Bool {
        guard mode == .listening, timeLeft != seconds else { return false }
        timeLeft = seconds
        return true
    }

    mutating func showRecognizing() -> Bool {
        mode = .recognizing
        wait = nil
        keepsText = false
        serial &+= 1
        return true
    }

    /// show_recognizing and show_recognizing_keeping_text of the Windows window with a plugin: it is
    /// called again each second, which does not start the animation over.
    mutating func showRecognizing(plugin: VoiceOverlayWait, keepText: Bool) -> Bool {
        // Only the plugin's text is kept, not its name shown while nothing came yet.
        keepsText = keepText && (mode == .listening || keepsText) && !partial.isEmpty
            && partial != "\u{2192} " + plugin.name
        if mode != .recognizing { serial &+= 1 }
        mode = .recognizing
        wait = plugin
        return true
    }

    mutating func showMessage(_ shown: VoiceOverlayMessage, trouble text: String = "") -> Bool {
        mode = .message
        message = shown
        trouble = text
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
