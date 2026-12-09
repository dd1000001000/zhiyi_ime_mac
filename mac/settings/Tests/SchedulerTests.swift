// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// MainScheduler, the clock the shipping app uses (every other model test runs on the
// ManualScheduler). These tests use the real clock with short delays. They only check lower
// bounds ("not before"), which a busy machine cannot break, and wait for upper bounds with a
// deadline of seconds; where a test must act before a delay is over it measures that it did and
// says so instead of guessing.

import Foundation

@MainActor
func registerSchedulerTests() {
    TestKit.test("scheduler: the real clock never goes back and moves with the time") {
        let clock = MainScheduler()
        var last = clock.now
        var wentBack = 0
        for _ in 0..<20_000 {
            let now = clock.now
            if now < last { wentBack += 1 }
            last = now
        }
        TestKit.expectEqual(wentBack, 0, "readings that went back")
        let before = clock.now
        try? await Task.sleep(nanoseconds: 20_000_000)
        let after = clock.now
        TestKit.expect(after - before >= 0.019, "20 ms of sleep moved the clock by \(after - before) s")
        TestKit.expect(after - before < 30, "and not by minutes")
    }

    TestKit.test("scheduler: work on the real clock runs once, and never before its delay") {
        let clock = MainScheduler()
        for delay in [0.0, 0.02, 0.05, 0.12] {
            var runs: [TimeInterval] = []
            let start = clock.now
            let work = clock.schedule(after: delay) { runs.append(clock.now) }
            let ran = await eventually(timeout: 10) { !runs.isEmpty }
            TestKit.expect(ran, "work after \(delay) s did not run within 10 s")
            try? await Task.sleep(nanoseconds: 30_000_000)
            TestKit.expectEqual(runs.count, 1, "work after \(delay) s ran once")
            if let first = runs.first {
                TestKit.expect(first - start >= delay - 0.001, "work after \(delay) s ran after \(first - start) s")
            }
            work.cancel()  // after it ran: harmless
            TestKit.expectEqual(runs.count, 1)
        }
        // A negative delay is no delay.
        var ranNegative = false
        _ = clock.schedule(after: -1) { ranNegative = true }
        TestKit.expect(await eventually(timeout: 10) { ranNegative }, "a negative delay runs at once")
    }

    TestKit.test("scheduler: cancelled work on the real clock never runs") {
        let clock = MainScheduler()
        var ran: [String] = []
        let start = clock.now
        let atOnce = clock.schedule(after: 0.03) { ran.append("cancelled at once") }
        atOnce.cancel()
        let zero = clock.schedule(after: 0) { ran.append("zero delay, cancelled at once") }
        zero.cancel()
        let waiting = clock.schedule(after: 0.6) { ran.append("cancelled while waiting") }
        let sentinel = clock.schedule(after: 0.7) { ran.append("sentinel") }
        try? await Task.sleep(nanoseconds: 20_000_000)
        let cancelledAt = clock.now - start
        waiting.cancel()
        TestKit.expect(cancelledAt < 0.5, "the cancel came \(cancelledAt) s after scheduling: the machine is too busy for this test")
        let done = await eventually(timeout: 10) { ran.contains("sentinel") }
        TestKit.expect(done, "the sentinel never ran")
        while clock.now - start < 0.8 { try? await Task.sleep(nanoseconds: 10_000_000) }  // past every delay
        await Task.yield()
        TestKit.expectEqual(ran, ["sentinel"])
        atOnce.cancel()  // twice: harmless
        _ = sentinel
    }

    TestKit.test("scheduler: with the real clock the model saves once, a quiet time after the last edit") {
        let backend = FakeBackend()
        let clock = MainScheduler()
        let model = ConfigModel(backend: backend, scheduler: clock, timing: ConfigModel.Timing(debounce: 0.3, maxWait: 5))
        await model.load()
        let firstEdit = clock.now
        model.set("theme", .string("moon_dark"))
        try? await Task.sleep(nanoseconds: 20_000_000)
        model.set("style.layout", .string("horizontal"))  // supersedes the timer of the first edit
        let lastEdit = clock.now
        TestKit.expect(lastEdit - firstEdit < 0.25, "the second edit came \(lastEdit - firstEdit) s after the first: too busy")
        let deadline = Date().addingTimeInterval(10)
        while await backend.receivedPatches.isEmpty && Date() < deadline {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        let sentAt = clock.now
        TestKit.expect(sentAt - lastEdit >= 0.3 - 0.001, "the save started \(sentAt - lastEdit) s after the last edit")
        await model.flush()
        TestKit.expectEqual(await backend.receivedPatches.map { $0.serialized() },
                            [#"{"style":{"layout":"horizontal"},"theme":"moon_dark"}"#], "one patch with both edits")
        TestKit.expect(!model.hasUnsavedChanges && !model.isSaving)
    }
}
