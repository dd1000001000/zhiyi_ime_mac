// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The settings model: apply-immediately editing, debounce and coalescing, one save in flight,
// rollback on errors, the engine's normalisation, external changes. Time is a ManualScheduler and
// the backend is held and released by the test, so nothing here sleeps or races.

import Foundation

@MainActor
struct Fixture {
    let model: ConfigModel
    let backend: FakeBackend
    let clock: ManualScheduler

    static func make(timing: ConfigModel.Timing = ConfigModel.Timing(), load: Bool = true,
                     initial: JSONValue = ConfigSchema.defaultDocument()) async -> Fixture {
        let backend = FakeBackend(config: initial)
        let clock = ManualScheduler()
        let model = ConfigModel(backend: backend, scheduler: clock, timing: timing)
        if load { await model.load() }
        return Fixture(model: model, backend: backend, clock: clock)
    }

    /// Lets the debounce pass and waits until nothing is in flight.
    func settle() async {
        clock.advance(by: model.timing.maxWait + model.timing.debounce)
        await model.flush()
    }

    func patches() async -> [String] { await backend.receivedPatches.map { $0.serialized() } }
    func patchCount() async -> Int { await backend.receivedPatches.count }
    /// Waits until `count` patches reached the backend; a test fails (instead of hanging) when they do not.
    func waitForPatches(_ count: Int, timeout: TimeInterval = 3) async {
        let deadline = Date().addingTimeInterval(timeout)
        while await patchCount() < count {
            if Date() > deadline {
                TestKit.fail("only \(await patchCount()) of \(count) patches reached the backend")
                return
            }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
    }
    /// Gives tasks that were started a chance to run (to show that something does NOT happen).
    func yieldALot() async { for _ in 0..<50 { await Task.yield() } }
}

@MainActor
func registerConfigModelTests() {
    TestKit.test("model: loading shows the backend's configuration; editing before it is loaded is refused") {
        let f = await Fixture.make(load: false)
        TestKit.expect(!f.model.set("theme", .string("moon_dark")), "not loaded")
        TestKit.expectEqual(f.model.loadState, .notLoaded)
        await f.model.load()
        TestKit.expectEqual(f.model.loadState, .ready)
        TestKit.expectEqual(f.model.document, ConfigSchema.defaultDocument())
        TestKit.expectEqual(f.model.info.version, "0.0.0-fake")
        TestKit.expect(f.model.set("theme", .string("moon_dark")))
        TestKit.expectEqual(await f.patchCount(), 0)
    }

    TestKit.test("model: an edit shows at once and is saved after the debounce, as one merge patch") {
        let f = await Fixture.make()
        TestKit.expect(f.model.set("theme", .string("moon_dark")))
        TestKit.expectEqual(f.model.string("theme"), "moon_dark", "the page shows it before anything is sent")
        TestKit.expect(f.model.hasUnsavedChanges)
        TestKit.expectEqual(f.model.pendingPatch, .object(["theme": .string("moon_dark")]))
        f.clock.advance(by: 0.24)
        TestKit.expectEqual(await f.patchCount(), 0, "still inside the debounce")
        f.clock.advance(by: 0.02)
        await f.waitForPatches(1)
        await f.model.flush()
        TestKit.expectEqual(await f.patches(), [#"{"theme":"moon_dark"}"#])
        TestKit.expect(!f.model.hasUnsavedChanges)
        TestKit.expect(!f.model.isSaving)
        TestKit.expectEqual(await f.backend.config.value(at: ["theme"]), .string("moon_dark"))
        TestKit.expectEqual(f.clock.pendingCount, 0, "no timer is left")
    }

    TestKit.test("model: edits within the debounce are one patch, the last value of a key wins") {
        let f = await Fixture.make()
        f.model.set("theme", .string("moon_dark"))
        f.clock.advance(by: 0.2)
        f.model.set("style.layout", .string("horizontal"))
        f.clock.advance(by: 0.2)
        TestKit.expectEqual(await f.patchCount(), 0, "each edit restarts the quiet time")
        f.model.set("engine.page_size", .int(5))
        f.model.set("engine.page_size", .int(9))
        f.model.set("advanced.u_mode", .bool(false))
        f.clock.advance(by: 0.3)
        await f.waitForPatches(1)
        await f.model.flush()
        TestKit.expectEqual(await f.patches(), [#"{"advanced":{"u_mode":false},"engine":{"page_size":9},"style":{"layout":"horizontal"},"theme":"moon_dark"}"#])
    }

    TestKit.test("model: a key that is dragged on cannot hold the save back for more than maxWait") {
        // Times are multiples of 0.25 so the clock is exact. The quiet time (0.5 s) never comes.
        let f = await Fixture.make(timing: ConfigModel.Timing(debounce: 0.5, maxWait: 2.0))
        for size in [4, 5, 6, 8, 9, 10, 4, 5] {
            f.model.set("engine.page_size", .int(size))
            f.clock.advance(by: 0.25)
        }
        // 2.0 s after the first edit the save starts although edits keep coming.
        await f.waitForPatches(1)
        await f.model.flush()
        TestKit.expectEqual(await f.backend.receivedPatches.first, .object(["engine": .object(["page_size": .int(5)])]),
                            "with the value of that moment")
        TestKit.expectEqual(await f.patchCount(), 1)
        f.model.set("engine.page_size", .int(10))
        await f.settle()
        TestKit.expectEqual(await f.backend.config.value(at: ["engine", "page_size"]), .int(10), "and the rest follows")
    }

    TestKit.test("model: an edit restarts the quiet time, but never past maxWait") {
        let f = await Fixture.make(timing: ConfigModel.Timing(debounce: 0.5, maxWait: 1.0))
        f.model.set("engine.page_size", .int(4))
        TestKit.expectEqual(f.clock.nextDelay ?? -1, 0.5, accuracy: 0)
        f.clock.advance(by: 0.25)
        f.model.set("engine.page_size", .int(5))
        TestKit.expectEqual(f.clock.nextDelay ?? -1, 0.5, accuracy: 0, "restarted")
        f.clock.advance(by: 0.25)
        f.model.set("engine.page_size", .int(6))   // 0.5 s after the first edit
        TestKit.expectEqual(f.clock.nextDelay ?? -1, 0.5, accuracy: 0, "restarted, 0.5 s is still within maxWait")
        f.clock.advance(by: 0.25)
        f.model.set("engine.page_size", .int(8))   // 0.75 s after the first edit
        TestKit.expectEqual(f.clock.nextDelay ?? -1, 0.25, accuracy: 0, "capped: 1.0 s after the first edit")
        TestKit.expectEqual(f.clock.pendingCount, 1)
    }

    TestKit.test("model: an edit that is undone before the save sends nothing") {
        let f = await Fixture.make()
        f.model.set("theme", .string("moon_dark"))
        f.model.set("theme", .string("moon_light"))
        TestKit.expect(!f.model.hasUnsavedChanges)
        TestKit.expectEqual(f.clock.pendingCount, 0, "the timer is cancelled")
        f.clock.advance(by: 5)
        await f.model.flush()
        TestKit.expectEqual(await f.patchCount(), 0)
    }

    TestKit.test("model: setting the value a key already has changes nothing") {
        let f = await Fixture.make()
        TestKit.expect(f.model.set("theme", .string("moon_light")))
        TestKit.expect(!f.model.hasUnsavedChanges)
        TestKit.expectEqual(f.clock.pendingCount, 0)
        f.model.set("engine.page_size", .int(7))
        TestKit.expectEqual(f.clock.pendingCount, 0)
    }

    TestKit.test("model: values the page may not write are refused and nothing is sent") {
        let f = await Fixture.make()
        let before = f.model.document
        TestKit.expect(!f.model.set("engine.page_size", .int(99)))
        TestKit.expect(!f.model.set("engine.page_size", .string("7")))
        TestKit.expect(!f.model.set("theme", .string("nope")))
        TestKit.expect(!f.model.set("advanced.u_mode", .int(1)))
        TestKit.expect(!f.model.set("engine.fuzzy_groups", .array([.string("zz")])))
        TestKit.expect(!f.model.set("laya.threads", .int(2)), "a key no page edits")
        TestKit.expect(!f.model.set("engine.max_pinyin_length", .int(10)), "another key no page edits")
        TestKit.expect(!f.model.set(ConfigKey(""), .bool(true)))
        TestKit.expectEqual(f.model.document, before)
        TestKit.expectEqual(f.clock.pendingCount, 0)
        await f.settle()
        TestKit.expectEqual(await f.patchCount(), 0)
    }

    TestKit.test("model: one save at a time, in the order of the edits") {
        let f = await Fixture.make()
        await f.backend.hold()
        f.model.set("theme", .string("moon_dark"))
        f.clock.advance(by: 0.3)
        await f.waitForPatches(1)
        TestKit.expect(f.model.isSaving)
        f.model.set("style.layout", .string("horizontal"))
        f.clock.advance(by: 0.3)  // the debounce of the second edit is over while the first save is out
        await f.yieldALot()
        TestKit.expectEqual(await f.patchCount(), 1, "the second save waits for the first")
        await f.backend.release()
        await f.waitForPatches(2)
        await f.model.flush()
        TestKit.expectEqual(await f.patches(), [#"{"theme":"moon_dark"}"#, #"{"style":{"layout":"horizontal"}}"#],
                            "the second patch carries only what the first did not")
        TestKit.expect(!f.model.hasUnsavedChanges)
    }

    TestKit.test("model: an edit made while a save is out is saved right after it, without waiting again") {
        let f = await Fixture.make()
        await f.backend.hold()
        f.model.set("theme", .string("moon_dark"))
        f.clock.advance(by: 0.3)
        await f.waitForPatches(1)
        f.model.set("advanced.v_mode", .bool(false))
        f.clock.advance(by: 0.01)
        TestKit.expectEqual(await f.patchCount(), 1)
        await f.backend.release()
        await f.model.flush()
        TestKit.expectEqual(await f.patchCount(), 2, "flush() sends what is left")
        TestKit.expectEqual(await f.backend.config.value(at: ["advanced", "v_mode"]), .bool(false))
        TestKit.expect(!f.model.isSaving && !f.model.hasUnsavedChanges, "flush() returns when everything is saved")
        TestKit.expectEqual(f.model.document, await f.backend.config)
    }

    /// After flush(): nothing in flight, nothing unsaved, no timer, and the backend has the window's document.
    func expectFlushed(_ f: Fixture, patches: Int, file: StaticString = #filePath, line: UInt = #line) async {
        TestKit.expect(!f.model.isSaving, "a save is still in flight after flush()", file: file, line: line)
        TestKit.expect(!f.model.hasUnsavedChanges, "edits are unsaved after flush()", file: file, line: line)
        TestKit.expectEqual(f.clock.pendingCount, 0, "a timer is left after flush()", file: file, line: line)
        TestKit.expectEqual(f.model.document, await f.backend.config, "the backend does not have the window's document", file: file, line: line)
        TestKit.expectEqual(await f.patchCount(), patches, "patches", file: file, line: line)
    }

    TestKit.test("model: flush() waits for the save that the save in flight chains (an edit made while it was out)") {
        let f = await Fixture.make()
        await f.backend.hold()
        f.model.set("theme", .string("moon_dark"))
        f.clock.advance(by: 0.3)
        await f.waitForPatches(1)
        f.model.set("advanced.v_mode", .bool(false))
        // flush() starts while the first save is held: it cancels the timer of the second edit, so the
        // first save, when it ends, starts the second at once (chained), and flush() must wait for it too.
        var returned = false
        let flushing = Task { @MainActor in
            await f.model.flush()
            returned = true
        }
        await f.yieldALot()
        TestKit.expect(f.model.isSaving)
        // The first save ends; the chained second save is held in its turn.
        await f.backend.releaseHeld()
        await f.waitForPatches(2)
        await f.yieldALot()
        TestKit.expect(!returned, "flush() returned while the chained save was still in flight")
        TestKit.expect(f.model.isSaving)
        await f.backend.release()
        await flushing.value
        TestKit.expect(returned)
        await expectFlushed(f, patches: 2)
        TestKit.expectEqual(await f.backend.config.value(at: ["advanced", "v_mode"]), .bool(false))
        TestKit.expectEqual(await f.backend.config.value(at: ["theme"]), .string("moon_dark"))
    }

    TestKit.test("model: flush() also sends an edit made during the flush, whose timer is still running when the save ends") {
        let f = await Fixture.make()
        await f.backend.hold()
        f.model.set("theme", .string("moon_dark"))
        f.clock.advance(by: 0.3)
        await f.waitForPatches(1)
        let flushing = Task { @MainActor in await f.model.flush() }
        await f.yieldALot()   // flush() waits for the held save now
        f.model.set("engine.page_size", .int(9))
        TestKit.expectEqual(f.clock.pendingCount, 1, "the edit's timer runs (the clock never moves in this test)")
        await f.backend.release()
        await flushing.value
        await expectFlushed(f, patches: 2)
        TestKit.expectEqual(await f.backend.config.value(at: ["engine", "page_size"]), .int(9))
    }

    TestKit.test("model: flush() waits for a save in flight even when nothing is unsaved (the user undid the edit it carries)") {
        let f = await Fixture.make()
        TestKit.expectEqual(f.model.document.value(at: ["theme"]), .string("moon_light"), "precondition: the default theme")
        await f.backend.hold()
        f.model.set("theme", .string("moon_dark"))
        f.clock.advance(by: 0.3)
        await f.waitForPatches(1)
        f.model.set("theme", .string("moon_light"))   // undone while the save is out
        // The window equals what the backend confirmed last, so nothing is unsaved, but the save
        // in flight will confirm moon_dark: flush() must wait for it and then send the undo.
        TestKit.expect(f.model.isSaving && !f.model.hasUnsavedChanges, "precondition: in flight, nothing unsaved")
        var returned = false
        let flushing = Task { @MainActor in
            await f.model.flush()
            returned = true
        }
        await f.yieldALot()
        TestKit.expect(!returned, "flush() returned while a save was in flight")
        // The first save ends and the undo goes out at once; it is held in its turn.
        await f.backend.releaseHeld()
        await f.waitForPatches(2)
        await f.yieldALot()
        TestKit.expect(!returned, "flush() returned while the undo's save was still in flight")
        await f.backend.release()
        await flushing.value
        TestKit.expect(returned)
        await expectFlushed(f, patches: 2)
        TestKit.expectEqual(await f.backend.config.value(at: ["theme"]), .string("moon_light"),
                            "the backend has the user's final choice (the undo)")
    }

    TestKit.test("model: flush() has no limit on the saves it waits for while the user keeps editing") {
        let f = await Fixture.make()
        await f.backend.hold()
        f.model.set("engine.page_size", .int(3))
        let flushing = Task { @MainActor in await f.model.flush() }
        let rounds = 70   // more than any fixed number of passes a flush() might stop after
        for round in 1...rounds {
            await f.waitForPatches(round)
            guard await f.patchCount() >= round else { break }
            // An edit while save `round` is held: its value differs from the one in flight.
            f.model.set("engine.page_size", .int(3 + round % 8))
            await f.backend.releaseHeld()
        }
        await f.waitForPatches(rounds + 1)
        await f.backend.release()
        await flushing.value
        await expectFlushed(f, patches: rounds + 1)
        TestKit.expectEqual(await f.backend.config.value(at: ["engine", "page_size"]), .int(3 + rounds % 8))
    }

    TestKit.test("model: an edit made while a save is out gets its own quiet time, not the rest of the saved edit's maxWait") {
        let f = await Fixture.make(timing: ConfigModel.Timing(debounce: 0.5, maxWait: 1.0))
        await f.backend.hold()
        f.model.set("theme", .string("moon_dark"))
        f.clock.advance(by: 0.5)          // the save starts after the quiet time
        await f.waitForPatches(1)
        f.clock.advance(by: 0.25)         // 0.75 s after the first edit
        f.model.set("style.layout", .string("horizontal"))
        TestKit.expectEqual(f.clock.nextDelay ?? -1, 0.5, accuracy: 0,
                            "a full quiet time: the first edit's maxWait (0.25 s left) ended when its save started")
        await f.backend.release()
        await f.settle()
        await expectFlushed(f, patches: 2)
    }

    TestKit.test("model: a cancelled follower applies no snapshot, not even one already handed to it") {
        let backend = StreamBackend(config: ConfigSchema.defaultDocument())
        let model = ConfigModel(backend: backend, scheduler: ManualScheduler())
        await model.load()
        let follower = Task { @MainActor in await model.observeBackend() }
        backend.continuation.yield(ConfigSchema.defaultDocument().setting(["theme"], to: .string("moon_dark")))
        TestKit.expect(await eventually { model.string("theme") == "moon_dark" }, "the follower follows")
        for _ in 0..<50 { await Task.yield() }   // it waits for the next snapshot
        // Handed over and cancelled in the same turn of the main actor: the follower wakes up
        // cancelled, with a snapshot in hand.
        backend.continuation.yield(ConfigSchema.defaultDocument().setting(["style", "layout"], to: .string("horizontal")))
        backend.continuation.yield(ConfigSchema.defaultDocument().setting(["engine", "page_size"], to: .int(3)))
        follower.cancel()
        await follower.value
        TestKit.expectEqual(model.string("style.layout"), "vertical", "a snapshot after the cancel was applied")
        TestKit.expectEqual(model.int("engine.page_size"), 7, "a buffered snapshot after the cancel was applied")
        TestKit.expectEqual(model.string("theme"), "moon_dark")
    }

    TestKit.test("model: a refused save puts the keys back and says why") {
        let f = await Fixture.make()
        await f.backend.failNextPatches([.errno(ENOSPC, path: "/Users/x/default.json")])
        f.model.set("theme", .string("moon_dark"))
        f.model.set("engine.fuzzy_groups", .array([.string("z_zh")]))
        TestKit.expectEqual(f.model.string("theme"), "moon_dark")
        await f.settle()
        TestKit.expectEqual(f.model.string("theme"), "moon_light", "rolled back")
        TestKit.expectEqual(f.model.stringList("engine.fuzzy_groups"), [], "every key of the patch")
        TestKit.expectEqual(f.model.document, ConfigSchema.defaultDocument())
        TestKit.expect(!f.model.hasUnsavedChanges)
        TestKit.expectEqual(f.model.failure?.id, 1, "the first failure")
        TestKit.expectEqual(f.model.failure?.error, .errno(ENOSPC, path: "/Users/x/default.json"))
        TestKit.expectEqual(f.model.failure?.keys, ["engine.fuzzy_groups", "theme"])
        TestKit.expectEqual(await f.patchCount(), 1, "no retry of a refused patch")
        TestKit.expectEqual(await f.backend.config, ConfigSchema.defaultDocument(), "the backend did not change")
        TestKit.expect(!f.model.isSaving)
        f.model.dismissFailure()
        TestKit.expect(f.model.failure == nil)
        await f.backend.failNextPatches([.timedOut])
        f.model.set("advanced.u_mode", .bool(false))
        await f.settle()
        TestKit.expectEqual(f.model.failure?.id, 2, "the next failure is a new one")
        f.model.dismissFailure()
        // The window works again.
        f.model.set("theme", .string("moon_dark"))
        await f.settle()
        TestKit.expectEqual(await f.backend.config.value(at: ["theme"]), .string("moon_dark"))
        TestKit.expect(f.model.failure == nil)
    }

    TestKit.test("model: a newer edit of a key survives the refusal of the older one and is sent next") {
        let f = await Fixture.make()
        await f.backend.hold()
        await f.backend.failNextPatches([.timedOut])
        f.model.set("engine.page_size", .int(5))
        f.model.set("theme", .string("moon_dark"))
        f.clock.advance(by: 0.3)
        await f.waitForPatches(1)
        f.model.set("engine.page_size", .int(9))       // the same key, again, while the first save is out
        f.model.set("advanced.u_mode", .bool(false))   // a key of no save yet
        await f.backend.release()
        await f.model.flush()
        TestKit.expectEqual(await f.patches(), [#"{"engine":{"page_size":5},"theme":"moon_dark"}"#,
                                                #"{"advanced":{"u_mode":false},"engine":{"page_size":9}}"#],
                            "the second save has the newer edits only")
        TestKit.expectEqual(f.model.string("theme"), "moon_light", "an untouched key of the refused patch is back")
        TestKit.expectEqual(f.model.int("engine.page_size"), 9)
        TestKit.expectEqual(await f.backend.config.value(at: ["engine", "page_size"]), .int(9))
        TestKit.expectEqual(f.model.failure?.error, .timedOut)
        TestKit.expect(!f.model.hasUnsavedChanges)
    }

    TestKit.test("model: refusing a patch does not undo what other saves wrote") {
        let f = await Fixture.make()
        f.model.set("theme", .string("moon_dark"))
        await f.settle()
        await f.backend.failNextPatches([.rejected])
        f.model.set("style.layout", .string("horizontal"))
        await f.settle()
        TestKit.expectEqual(f.model.string("theme"), "moon_dark", "the saved key stays")
        TestKit.expectEqual(f.model.string("style.layout"), "vertical")
        TestKit.expectEqual(f.model.failure?.error, .rejected)
    }

    TestKit.test("model: the value the engine reports is what the page shows") {
        let f = await Fixture.make()
        await f.backend.setNormalizer { document in
            // An engine that keeps the page size at 8 at most.
            if let size = document.value(at: ["engine", "page_size"])?.intValue, size > 8 {
                return document.setting(["engine", "page_size"], to: .int(8))
            }
            return document
        }
        f.model.set("engine.page_size", .int(10))
        TestKit.expectEqual(f.model.int("engine.page_size"), 10, "first what the user chose")
        await f.settle()
        TestKit.expectEqual(f.model.int("engine.page_size"), 8, "then what the engine uses")
        TestKit.expect(!f.model.hasUnsavedChanges, "and it is not sent again")
        TestKit.expectEqual(await f.patchCount(), 1)
    }

    TestKit.test("model: the engine's value does not overwrite an edit made after the save started") {
        let f = await Fixture.make()
        await f.backend.setNormalizer { $0.setting(["engine", "page_size"], to: .int(8)) }
        await f.backend.hold()
        f.model.set("engine.page_size", .int(10))
        f.clock.advance(by: 0.3)
        await f.waitForPatches(1)
        f.model.set("engine.page_size", .int(4))
        await f.backend.release()
        await f.backend.setNormalizer(nil)
        await f.model.flush()
        TestKit.expectEqual(f.model.int("engine.page_size"), 4)
        TestKit.expectEqual(await f.backend.config.value(at: ["engine", "page_size"]), .int(4))
    }

    TestKit.test("model: flush() sends at once and waits for the save") {
        let f = await Fixture.make()
        f.model.set("theme", .string("moon_dark"))
        TestKit.expectEqual(await f.patchCount(), 0)
        await f.model.flush()  // no time has passed
        TestKit.expectEqual(await f.patchCount(), 1)
        TestKit.expect(!f.model.hasUnsavedChanges && !f.model.isSaving)
        TestKit.expectEqual(f.clock.pendingCount, 0)
        await f.model.flush()  // nothing to do
        TestKit.expectEqual(await f.patchCount(), 1)
    }

    TestKit.test("model: flush() ends when every save is refused") {
        let f = await Fixture.make()
        await f.backend.failNextPatches(Array(repeating: .serverUnavailable, count: 10))
        f.model.set("theme", .string("moon_dark"))
        await f.model.flush()
        TestKit.expectEqual(f.model.document, ConfigSchema.defaultDocument())
        TestKit.expectEqual(await f.patchCount(), 1, "a refused patch is not sent again")
    }

    TestKit.test("model: implied keys are written explicitly") {
        let f = await Fixture.make()
        // Allowing the input log joins the program.
        f.model.set("privacy.collect_input", .bool(true))
        TestKit.expect(f.model.bool("privacy.experience_program"))
        await f.settle()
        TestKit.expectEqual(await f.patches(), [#"{"privacy":{"collect_input":true,"experience_program":true}}"#])
        // Leaving the program ends the input log.
        f.model.set("privacy.experience_program", .bool(false))
        TestKit.expect(!f.model.bool("privacy.collect_input"))
        await f.settle()
        TestKit.expectEqual(await f.patches().last, #"{"privacy":{"collect_input":false,"experience_program":false}}"#)
        // Leaving it while the log is off writes only the one key (the user's file has no such key).
        let bare = await Fixture.make(initial: .object([:]))
        bare.model.set("privacy.experience_program", .bool(true))
        await bare.settle()
        bare.model.set("privacy.experience_program", .bool(false))
        await bare.settle()
        TestKit.expectEqual(await bare.patches().last, #"{"privacy":{"experience_program":false}}"#)
        TestKit.expectEqual(await bare.backend.config.value(at: ["privacy", "collect_input"]), nil)
        // Joining the program alone does not turn the log on.
        f.model.set("privacy.experience_program", .bool(true))
        TestKit.expect(!f.model.bool("privacy.collect_input"))
    }

    TestKit.test("model: reset removes the user's value and the default shows again") {
        let f = await Fixture.make()
        f.model.set("engine.page_size", .int(9))
        await f.settle()
        TestKit.expect(f.model.reset(ConfigKey("engine.page_size")))
        TestKit.expectEqual(f.model.int("engine.page_size"), 7, "the default")
        await f.settle()
        TestKit.expectEqual(await f.patches().last, #"{"engine":{"page_size":null}}"#)
        TestKit.expectEqual(await f.backend.config.value(at: ["engine", "page_size"]), nil)
        TestKit.expect(!f.model.reset(ConfigKey("engine.max_pinyin_length")), "not a key of a page")
        // A refused reset puts the value back.
        f.model.set("engine.page_size", .int(9))
        await f.settle()
        await f.backend.failNextPatches([.rejected])
        f.model.reset(ConfigKey("engine.page_size"))
        await f.settle()
        TestKit.expectEqual(f.model.int("engine.page_size"), 9)
        TestKit.expectEqual(await f.backend.config.value(at: ["engine", "page_size"]), .int(9))
    }

    TestKit.test("model: resetting the improvement program also ends the input log") {
        let f = await Fixture.make()
        f.model.set("privacy.collect_input", .bool(true))
        await f.settle()
        TestKit.expect(f.model.reset(ConfigKey("privacy.experience_program")))
        TestKit.expect(!f.model.bool("privacy.experience_program") && !f.model.bool("privacy.collect_input"))
        await f.settle()
        TestKit.expectEqual(await f.backend.config.value(at: ["privacy", "experience_program"]), nil)
        TestKit.expectEqual(await f.backend.config.value(at: ["privacy", "collect_input"]), .bool(false))
    }

    TestKit.test("model: a change from outside keeps the edits that are not saved yet") {
        let f = await Fixture.make()
        f.model.set("theme", .string("moon_dark"))
        let outside = ConfigSchema.defaultDocument().setting(["style", "layout"], to: .string("horizontal"))
        await f.backend.pushExternalChange(outside)
        f.model.receive(external: outside)
        TestKit.expectEqual(f.model.string("style.layout"), "horizontal", "what changed elsewhere")
        TestKit.expectEqual(f.model.string("theme"), "moon_dark", "my edit stays on top")
        TestKit.expectEqual(f.model.pendingPatch, .object(["theme": .string("moon_dark")]), "only my edit is sent")
        await f.settle()
        TestKit.expectEqual(await f.patches(), [#"{"theme":"moon_dark"}"#])
        TestKit.expectEqual(f.model.string("style.layout"), "horizontal")
        TestKit.expectEqual(f.model.document, await f.backend.config)
    }

    TestKit.test("model: a change from outside while a save is out is not sent back") {
        let f = await Fixture.make()
        await f.backend.hold()
        f.model.set("theme", .string("moon_dark"))
        f.clock.advance(by: 0.3)
        await f.waitForPatches(1)
        let outside = ConfigSchema.defaultDocument().setting(["style", "layout"], to: .string("horizontal"))
        await f.backend.pushExternalChange(outside)   // the backend's configuration, without the held save
        f.model.receive(external: outside)
        await f.backend.release()
        await f.model.flush()
        TestKit.expectEqual(await f.patchCount(), 1, "the outside change is not an edit of mine")
        TestKit.expectEqual(f.model.string("style.layout"), "horizontal")
        TestKit.expectEqual(f.model.string("theme"), "moon_dark")
        TestKit.expectEqual(f.model.document, await f.backend.config)
    }

    TestKit.test("model: the reply of a save beats an older outside snapshot, which is not sent back either") {
        let f = await Fixture.make()
        await f.backend.hold()
        f.model.set("theme", .string("moon_dark"))
        f.clock.advance(by: 0.3)
        await f.waitForPatches(1)
        // A snapshot the backend does not have any more by the time it answers.
        f.model.receive(external: ConfigSchema.defaultDocument().setting(["style", "layout"], to: .string("horizontal")))
        TestKit.expectEqual(f.model.string("style.layout"), "horizontal")
        await f.backend.release()
        await f.model.flush()
        TestKit.expectEqual(await f.patchCount(), 1, "what came from outside is never an edit of mine")
        TestKit.expectEqual(f.model.string("style.layout"), "vertical", "the backend's answer is the truth")
        TestKit.expectEqual(f.model.document, await f.backend.config)
    }

    TestKit.test("model: an outside change that equals the edit cancels the save") {
        let f = await Fixture.make()
        f.model.set("theme", .string("moon_dark"))
        TestKit.expectEqual(f.clock.pendingCount, 1)
        f.model.receive(external: ConfigSchema.defaultDocument().setting(["theme"], to: .string("moon_dark")))
        TestKit.expect(!f.model.hasUnsavedChanges)
        TestKit.expectEqual(f.clock.pendingCount, 0)
        await f.settle()
        TestKit.expectEqual(await f.patchCount(), 0)
    }

    TestKit.test("model: the stream of outside changes is followed") {
        let f = await Fixture.make()
        let follower = Task { @MainActor in await f.model.observeBackend() }
        await Task.yield()
        // The stream is registered when the follower has started: push until it shows.
        await f.backend.pushExternalChange(ConfigSchema.defaultDocument().setting(["theme"], to: .string("moon_dark")))
        var shown = await eventually { f.model.string("theme") == "moon_dark" }
        if !shown {
            await f.backend.pushExternalChange(ConfigSchema.defaultDocument().setting(["theme"], to: .string("moon_dark")))
            shown = await eventually { f.model.string("theme") == "moon_dark" }
        }
        TestKit.expect(shown, "the window follows the backend")
        TestKit.expect(!f.model.hasUnsavedChanges)
        follower.cancel()
    }

    TestKit.test("model: nulls in what the backend reports are not part of the document") {
        let backend = FakeBackend(config: try! JSONValue.parse(#"{"theme":"moon_dark","x":null,"engine":{"page_size":null}}"#))
        let model = ConfigModel(backend: backend, scheduler: ManualScheduler())
        await model.load()
        TestKit.expectEqual(model.document, try! JSONValue.parse(#"{"theme":"moon_dark","engine":{}}"#))
        TestKit.expect(!model.hasUnsavedChanges)
    }

    TestKit.test("model: what was changed by hand before the window opened stays when a group is saved whole") {
        let start = try! JSONValue.parse(#"{"languages":{"cycle":["zh_hans","en","zh_hant"],"zh_hans":{"methods":["full"]},"zh_hant":{"methods":["zhuyin"],"input_style":"zhuyin"}},"methods":{"zh_hans":{"full":{"fuzzy_pinyin":false}},"zh_hant":{"zhuyin":{"layout":"dachen"}}},"engine":{"page_size":5,"input_style":"full"}}"#)
        let f = await Fixture.make(load: false, initial: start)
        await f.backend.editFile(try! JSONValue.parse(#"{"methods":{"zh_hant":{"zhuyin":{"layout":"eten"}}}}"#))
        await f.model.load()
        TestKit.expectEqual(f.model.document.value(at: ["methods", "zh_hant", "zhuyin", "layout"]), .string("dachen"), "in force")
        await f.model.takeHandEdits()
        TestKit.expectEqual(await f.patches(), ["{}"])
        TestKit.expectEqual(f.model.document.value(at: ["methods", "zh_hant", "zhuyin", "layout"]), .string("eten"))
        TestKit.expect(!f.model.hasUnsavedChanges)
        let before = InputState(document: f.model.document)
        var after = before
        after.methods.hansPinyin["full"]?.fuzzyPinyin = true
        TestKit.expect(f.model.writeInput(after, before: before))
        await f.settle()
        let saved = await f.backend.config
        TestKit.expectEqual(saved.value(at: ["methods", "zh_hans", "full", "fuzzy_pinyin"]), .bool(true))
        TestKit.expectEqual(saved.value(at: ["methods", "zh_hant", "zhuyin", "layout"]), .string("eten"))
    }

    TestKit.test("model: hand edits that cannot be asked for change nothing and show no error") {
        let f = await Fixture.make(load: false)
        await f.model.takeHandEdits()
        TestKit.expectEqual(await f.patchCount(), 0, "nothing is loaded")
        await f.model.load()
        await f.backend.failNextPatches([.serverUnavailable])
        await f.model.takeHandEdits()
        TestKit.expectEqual(f.model.document, ConfigSchema.defaultDocument())
        TestKit.expect(f.model.failure == nil && f.model.loadState == .ready)
    }

    TestKit.test("model: a configuration that cannot be loaded says why, and loading again works") {
        let f = await Fixture.make(load: false)
        await f.backend.failLoad(.serverUnavailable)
        await f.model.load()
        TestKit.expectEqual(f.model.loadState, .failed(.serverUnavailable))
        TestKit.expect(!f.model.set("theme", .string("moon_dark")))
        await f.backend.failLoad(nil)
        await f.model.load()
        TestKit.expectEqual(f.model.loadState, .ready)
        TestKit.expect(f.model.set("theme", .string("moon_dark")))
    }

    TestKit.test("model: errors of other kinds are reported as they are") {
        let f = await Fixture.make()
        f.model.report(SettingsError.errno(EACCES, path: "/x"), keys: ["a"])
        TestKit.expectEqual(f.model.failure?.error, .errno(EACCES, path: "/x"))
        let first = f.model.failure!.id
        f.model.report(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)))
        TestKit.expectEqual(f.model.failure?.error, .errno(ENOSPC, path: nil))
        TestKit.expect(f.model.failure!.id > first, "every failure has its own id (the window shows each again)")
        f.model.report(CancellationError())
        TestKit.expectEqual(f.model.failure?.error, .timedOut)
    }

    TestKit.test("model: reading values falls back to the default of the key") {
        let f = await Fixture.make(initial: .object([:]))
        TestKit.expectEqual(f.model.int("engine.page_size"), 7)
        TestKit.expectEqual(f.model.bool("advanced.u_mode"), true)
        TestKit.expectEqual(f.model.string("theme"), "moon_light")
        TestKit.expectEqual(f.model.stringList("engine.fuzzy_groups"), [])
        TestKit.expectEqual(f.model.bool("not.a.key"), false)
        f.model.set("advanced.u_mode", .bool(false))
        TestKit.expectEqual(f.model.bool("advanced.u_mode"), false)
        // A value the user's file has beats the default; a key set to its default is still written.
        f.model.set("advanced.v_mode", .bool(true))
        await f.settle()
        TestKit.expectEqual(await f.backend.config.value(at: ["advanced", "v_mode"]), .bool(true))
    }

    TestKit.test("model: random edits, refusals, outside changes and flushes always end in agreement") {
        var rng = SeededGenerator(state: 2026)
        let keys: [(String, [JSONValue])] = [
            ("theme", [.string("moon_light"), .string("moon_dark")]),
            ("engine.page_size", [.int(3), .int(5), .int(7), .int(10)]),
            ("advanced.u_mode", [.bool(true), .bool(false)]),
            ("engine.fuzzy_groups", [.array([]), .array([.string("z_zh")]), .array([.string("z_zh"), .string("n_l")])]),
            ("privacy.collect_input", [.bool(true), .bool(false)]),
            ("privacy.experience_program", [.bool(true), .bool(false)]),
        ]
        for round in 0..<60 {
            let f = await Fixture.make()
            for _ in 0..<(5 + rng.below(25)) {
                switch rng.below(10) {
                case 0, 1, 2, 3, 4:
                    let (key, values) = keys[rng.below(keys.count)]
                    f.model.set(key, values[rng.below(values.count)])
                case 5:
                    f.clock.advance(by: [0.1, 0.3, 1.2][rng.below(3)])
                case 6:
                    await f.backend.failNextPatches([.errno(EIO, path: "/x")])
                case 7:
                    await f.model.flush()
                case 8:
                    let (key, _) = keys[rng.below(keys.count)]
                    f.model.reset(ConfigKey(key))
                case 9 where rng.below(3) == 0:
                    // Another window changed a key: the backend has it, the model is told.
                    await f.model.flush()  // nothing in flight: the backend's configuration is settled
                    var outside = await f.backend.config
                    let (key, values) = keys[rng.below(keys.count)]
                    if key.hasPrefix("privacy") { continue }
                    outside = outside.setting(ConfigKey(key).path, to: values[rng.below(values.count)])
                    await f.backend.pushExternalChange(outside)
                    f.model.receive(external: outside)
                default:
                    await f.yieldALot()
                }
            }
            await f.backend.failNextPatches([])
            await f.settle()
            let backendConfig = await f.backend.config
            TestKit.expect(!f.model.hasUnsavedChanges, "round \(round): unsaved changes after flush")
            TestKit.expect(!f.model.isSaving, "round \(round): still saving")
            TestKit.expectEqual(f.model.document, backendConfig, "round \(round): the window and the backend agree")
            TestKit.expectEqual(f.clock.pendingCount, 0, "round \(round): timers left")
            // The engine's rule holds in everything the backend ever got.
            let finalLog = backendConfig.value(at: ["privacy", "collect_input"]) == .bool(true)
            let finalProgram = backendConfig.value(at: ["privacy", "experience_program"]) == .bool(true)
            TestKit.expect(!finalLog || finalProgram, "round \(round): input log without the program")
        }
    }
}
