// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The star of a recommended candidate: its shape at rest and during the short animation it plays
// when the recommendation appears, and when that animation plays. Port of ui/src/sparkle.h
// (sparkle_star) and of CandidateWindow::update_sparkle / tick_sparkle (ui/src/candidate_window.cc):
// for 0.9 seconds the star pops in with a turn and twinkles once, then stays still.

import CoreGraphics
import Foundation

/// kSparkleDurationMs and kSparkleFrameMs.
let sparkleDuration: TimeInterval = 0.9
let sparkleFrameInterval: TimeInterval = 0.03

struct SparkleStar: Equatable {
    var center: CGPoint
    /// The radius of the tips.
    var radius: CGFloat
    /// Rotation in radians (clockwise on screen: y is down).
    var angle: CGFloat
}

/// The star in `mark` at `time` seconds into the animation; nil: at rest.
func sparkleStar(in mark: CGRect, time: TimeInterval?) -> SparkleStar {
    let width = mark.width, height = mark.height
    let radius = min(width * 0.56, height * 0.27)
    var scale: CGFloat = 1
    var angle: CGFloat = 0
    if let time, time >= 0 {
        // Pop in (ease-out-back) while turning, then one soft twinkle.
        let pop = 0.42
        let p = CGFloat(min(time / pop, 1) - 1)
        scale = 0.25 + 0.75 * (1 + 2.70158 * p * p * p + 1.70158 * p * p)
        angle = p * (CGFloat.pi / 2) * 0.5
        if time > pop {
            let q = CGFloat(min((time - pop) / (sparkleDuration - pop), 1))
            scale *= 1 + 0.12 * sin(CGFloat.pi * q)
        }
    }
    let center = CGPoint(x: mark.minX + width * 0.5, y: mark.minY + radius + height * 0.04)
    return SparkleStar(center: center, radius: radius * scale, angle: angle)
}

/// When the animation plays: it starts when the page shows another recommended word than the last
/// one did. A page with the same word goes on as it is (also after the window was hidden in
/// between), and a page without a recommendation ends it, so that the next one plays again.
struct SparkleClock {
    private var text = ""
    private var start: TimeInterval?

    var isRunning: Bool { start != nil }

    /// A new page. `reducesMotion`: the system asks for less motion, the star is at rest at once.
    mutating func show(_ items: [CandidateItem], now: TimeInterval, reducesMotion: Bool) {
        let recommended = items.first { $0.recommended }?.text ?? ""
        guard recommended != text else { return }
        text = recommended
        start = recommended.isEmpty || reducesMotion ? nil : now
    }

    /// How far into the animation `now` is; nil: at rest. Past the end the animation is over.
    mutating func time(at now: TimeInterval) -> TimeInterval? {
        guard let started = start else { return nil }
        let elapsed = now - started
        guard elapsed < sparkleDuration else {
            start = nil
            return nil
        }
        return max(elapsed, 0)
    }
}
