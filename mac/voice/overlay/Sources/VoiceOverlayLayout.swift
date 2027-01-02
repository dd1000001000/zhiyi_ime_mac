// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Where everything on the voice bar is, and where the bar is on the screens. The numbers are those
// of server/src/voice_overlay.cc (Windows 1.9.4), one Windows DIP being one point. No AppKit.
//
// The bar's own coordinates have the origin at its top left, y down (the view is flipped). The
// window is exactly the bar: the shadow is the system's, so there is no margin around it.

import CoreGraphics
import Foundation

enum VoiceOverlayMetrics {
    static let barHeight: CGFloat = 52
    static let barWidth: CGFloat = 236
    static let button: CGFloat = 34       // the microphone and stop circles
    static let sideGap: CGFloat = 9       // from the bar's end to a circle
    static let bottomGap: CGFloat = 72    // above the bottom of the visible area
    static let waveBars = voiceOverlayLevelCount
    static let partialBarWidth: CGFloat = 560
    static let partialWaveBars = 8
    static let textSize: CGFloat = 13
    static let messageMinWidth: CGFloat = 200
    // Wider than Windows's 560: the longest plugin message of the system font would be cut there.
    static let messageMaxWidth: CGFloat = 700
    /// The widest text given in the place of a message's words: a bar of Windows's 560.
    static var troubleRoom: CGFloat { partialBarWidth - (sideGap + button + 12 + 22) }
    /// The widest "Recognizing ..." of a plugin: a bar of partialBarWidth less what is around it.
    static var recognizingLabelRoom: CGFloat { partialBarWidth - (sideGap + button + 14 + 50) }
    static let frameInterval: TimeInterval = 0.033
    static let messageDuration: TimeInterval = 2.2

    static var middle: CGFloat { barHeight / 2 }
    static var microphoneCenter: CGPoint { CGPoint(x: sideGap + button / 2, y: middle) }
    static func stopCenter(width: CGFloat) -> CGPoint { CGPoint(x: width - sideGap - button / 2, y: middle) }

    /// The click area of the stop button: a little larger than its circle.
    static func isOverStop(_ point: CGPoint, width: CGFloat) -> Bool {
        let center = stopCenter(width: width)
        let dx = point.x - center.x, dy = point.y - center.y, radius = button / 2 + 2
        return dx * dx + dy * dy <= radius * radius
    }

    /// The width of the bar. `textWidth`: that of a message, or of the label of a plugin that
    /// recognizes (0 without one). `hasPartial`: there is text while speaking, or it is kept.
    static func width(mode: VoiceOverlayMode, hasPartial: Bool, textWidth: CGFloat) -> CGFloat {
        if mode == .message {
            let wanted = sideGap + button + 12 + textWidth + 22
            return ceil(min(messageMaxWidth, max(messageMinWidth, wanted)))
        }
        if mode == .recognizing {
            if hasPartial { return partialBarWidth }
            if textWidth > 0 {
                return ceil(min(partialBarWidth, max(barWidth, sideGap + button + 14 + textWidth + 50)))
            }
        }
        return mode == .listening && hasPartial ? partialBarWidth : barWidth
    }

    /// Where the kept text starts and ends while recognizing: after the label and its three dots.
    static func keptText(width: CGFloat, labelWidth: CGFloat) -> (from: CGFloat, to: CGFloat) {
        (microphoneCenter.x + button / 2 + 14 + labelWidth + 9 + 3 * 8 + 8, width - sideGap)
    }

    /// Where a message's text starts and ends.
    static func messageText(width: CGFloat) -> (from: CGFloat, to: CGFloat) {
        (microphoneCenter.x + button / 2 + 12, width - 16)
    }

    /// The waveform: newest on the right. `short`: with text or the seconds left.
    static func waveform(width: CGFloat, short: Bool) -> (from: CGFloat, to: CGFloat, bars: Int) {
        let from = microphoneCenter.x + button / 2 + 14
        if short { return (from, from + 7 * CGFloat(partialWaveBars), partialWaveBars) }
        return (from, stopCenter(width: width).x - button / 2 - 14, waveBars)
    }

    /// The rectangles of the waveform's bars for `levels` (voiceOverlayLevelCount of them).
    static func waveBarRects(width: CGFloat, short: Bool, levels: [Float]) -> [CGRect] {
        let wave = waveform(width: width, short: short)
        let step = (wave.to - wave.from) / CGFloat(wave.bars)
        return (0..<wave.bars).map { i in
            let x = wave.from + step * (CGFloat(i) + 0.5)
            let level = CGFloat(levels[levels.count - wave.bars + i])
            let height = 3 + level * (barHeight - 22)
            return CGRect(x: x - 1.5, y: middle - height / 2, width: 3, height: height)
        }
    }

    /// Where the seconds left start and end: before the stop button. `timeWidth`: their room.
    static func timeText(width: CGFloat, timeWidth: CGFloat) -> (from: CGFloat, to: CGFloat) {
        let to = stopCenter(width: width).x - button / 2 - 12
        return (to - timeWidth, to)
    }

    /// Where the text while speaking starts and ends: between the waveform and the stop button, or
    /// the seconds left when they are shown (`timeWidth` over 0).
    static func partialText(width: CGFloat, timeWidth: CGFloat = 0) -> (from: CGFloat, to: CGFloat) {
        (waveform(width: width, short: true).to + 10,
         timeText(width: width, timeWidth: timeWidth).from - (timeWidth > 0 ? 12 : 0))
    }
}

/// Bars rise at once and fall back slowly.
func voiceOverlaySmoothedLevels(wanted: [Float], shown: [Float]) -> [Float] {
    zip(wanted, shown).map { max($0, $1 * 0.82) }
}

struct VoiceOverlayScreen: Equatable, Sendable {
    var frame: CGRect
    var visibleFrame: CGRect
}

/// The screen of the caret: the one it overlaps most (a caret on no screen: the nearest). Without
/// a caret, `focused` (the screen with the keyboard focus), else the first.
func voiceOverlayScreenIndex(caret: CGRect?, screens: [VoiceOverlayScreen], focused: Int?) -> Int? {
    guard !screens.isEmpty else { return nil }
    guard let caret else {
        if let focused, screens.indices.contains(focused) { return focused }
        return 0
    }
    // A caret has no width; give it one so that it has an area.
    let area = CGRect(x: caret.minX, y: caret.minY, width: max(caret.width, 1), height: max(caret.height, 1))
    var best = 0
    var bestOverlap: CGFloat = 0
    var bestDistance = CGFloat.greatestFiniteMagnitude
    for (i, screen) in screens.enumerated() {
        let common = screen.frame.intersection(area)
        let overlap = common.isNull ? 0 : common.width * common.height
        let dx = max(screen.frame.minX - area.midX, 0, area.midX - screen.frame.maxX)
        let dy = max(screen.frame.minY - area.midY, 0, area.midY - screen.frame.maxY)
        let distance = dx * dx + dy * dy
        if overlap > bestOverlap || (bestOverlap == 0 && overlap == 0 && distance < bestDistance) {
            best = i
            bestOverlap = overlap
            bestDistance = distance
        }
    }
    return best
}

/// The window's frame (screen coordinates, y up): centred at the bottom of the visible area of the
/// screen, `bottomGap` above it.
func voiceOverlayFrame(width: CGFloat, visibleFrame: CGRect) -> CGRect {
    let height = VoiceOverlayMetrics.barHeight
    let x = (visibleFrame.minX + (visibleFrame.width - width) / 2).rounded(.down)
    // A very low screen: as high as the bar still fits.
    let gap = max(0, min(VoiceOverlayMetrics.bottomGap, visibleFrame.height - height))
    return CGRect(x: x, y: (visibleFrame.minY + gap).rounded(.down), width: width, height: height)
}
