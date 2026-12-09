// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The recommendation star (Sources/Layout/Sparkle.swift) against ui/src/sparkle.h: the numbers
// below are what sparkle_star gives for the same mark rectangle, and the clock follows
// CandidateWindow::update_sparkle / tick_sparkle.

import CoreGraphics
import Foundation

@MainActor
func registerSparkleTests() {
    typealias T = TestKit

    T.test("sparkle: the star at rest and during the animation, as sparkle_star") {
        let mark = CGRect(x: 100, y: 10, width: 14, height: 28)
        // time (nil: at rest), tip radius, angle
        let expected: [(TimeInterval?, CGFloat, CGFloat)] = [
            (nil, 7.56, 0), (0, 1.89, -0.78540), (0.1, 6.38573, -0.59840), (0.21, 8.05725, -0.39270),
            (0.42, 7.56, 0), (0.66, 8.46720, 0), (0.89, 7.61933, 0), (0.9, 7.56, 0),
        ]
        for (time, radius, angle) in expected {
            let star = sparkleStar(in: mark, time: time)
            T.expectEqual(star.center.x, 107, accuracy: 0.001)
            T.expectEqual(star.center.y, 18.68, accuracy: 0.001)
            T.expectEqual(star.radius, radius, accuracy: 0.001)
            T.expectEqual(star.angle, angle, accuracy: 0.001)
        }
        // A wide mark: the height limits the radius.
        let wide = sparkleStar(in: CGRect(x: 0, y: 0, width: 40, height: 20), time: nil)
        T.expectEqual(wide.radius, 5.4, accuracy: 0.001)
        T.expectEqual(wide.center.y, 6.2, accuracy: 0.001)
    }

    func page(_ recommended: String?) -> [CandidateItem] {
        [CandidateItem(text: "好"), CandidateItem(text: recommended ?? "号", recommended: recommended != nil)]
    }

    T.test("sparkle: a newly recommended word plays once, 0.9 s, and then is at rest") {
        var clock = SparkleClock()
        T.expect(!clock.isRunning)
        clock.show(page("好的"), now: 100, reducesMotion: false)
        T.expect(clock.isRunning)
        T.expectEqual(CGFloat(clock.time(at: 100) ?? -1), 0)
        T.expectEqual(CGFloat(clock.time(at: 100.5) ?? -1), 0.5, accuracy: 0.0001)
        T.expect(clock.time(at: 100.9) == nil, "over after 0.9 s")
        T.expect(!clock.isRunning)
    }

    T.test("sparkle: the same word goes on, another word starts again, no recommendation forgets") {
        var clock = SparkleClock()
        clock.show(page("好的"), now: 100, reducesMotion: false)
        clock.show(page("好的"), now: 100.3, reducesMotion: false)
        T.expectEqual(CGFloat(clock.time(at: 100.4) ?? -1), 0.4, accuracy: 0.0001)
        // Over, and the same word again: it stays still.
        _ = clock.time(at: 101)
        clock.show(page("好的"), now: 102, reducesMotion: false)
        T.expect(!clock.isRunning)
        clock.show(page("好得"), now: 103, reducesMotion: false)
        T.expectEqual(CGFloat(clock.time(at: 103) ?? -1), 0)
        clock.show(page(nil), now: 103.1, reducesMotion: false)
        T.expect(!clock.isRunning, "a page without a recommendation ends it")
        clock.show(page("好得"), now: 104, reducesMotion: false)
        T.expect(clock.isRunning, "and the word plays again after it")
    }

    T.test("sparkle: with reduced motion the star is at rest at once") {
        var clock = SparkleClock()
        clock.show(page("好的"), now: 100, reducesMotion: true)
        T.expect(!clock.isRunning)
        T.expect(clock.time(at: 100) == nil)
        // The word counts as shown: turning the setting off does not replay it.
        clock.show(page("好的"), now: 101, reducesMotion: false)
        T.expect(!clock.isRunning)
    }
}
