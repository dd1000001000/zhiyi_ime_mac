// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

import Foundation

@MainActor
func registerBackendTests() {
    TestKit.test("backend: the fake merges patches like the engine's file does and returns the result") {
        let backend = FakeBackend(config: try! JSONValue.parse(#"{"a":{"b":1,"c":2},"d":[1]}"#))
        let result = try? await backend.applyPatch(try! JSONValue.parse(#"{"a":{"b":null,"e":3},"d":[2]}"#))
        TestKit.expectEqual(result, try! JSONValue.parse(#"{"a":{"c":2,"e":3},"d":[2]}"#))
        TestKit.expectEqual(await backend.config, result)
        TestKit.expectEqual(await backend.receivedPatches.count, 1)
    }

    TestKit.test("backend: scripted failures leave the configuration alone and are used up in order") {
        let backend = FakeBackend(config: .object([:]))
        await backend.failNextPatches([.timedOut, .rejected])
        for expected in [SettingsError.timedOut, .rejected] {
            do {
                _ = try await backend.applyPatch(.object(["a": .int(1)]))
                TestKit.fail("should have failed")
            } catch {
                TestKit.expectEqual(error as? SettingsError, expected)
            }
        }
        TestKit.expectEqual(await backend.config, .object([:]))
        _ = try? await backend.applyPatch(.object(["a": .int(1)]))
        TestKit.expectEqual(await backend.config, .object(["a": .int(1)]))
        TestKit.expectEqual(await backend.receivedPatches.count, 3, "failed requests are recorded too")
    }

    TestKit.test("backend: an action is recorded and can fail") {
        let backend = FakeBackend()
        try? await backend.perform(.clearLearningData)
        await backend.failNextAction(.errno(EIO, path: "/x"))
        do {
            try await backend.perform(.deleteExperienceRecords)
            TestKit.fail("should have failed")
        } catch {
            TestKit.expectEqual(error as? SettingsError, .errno(EIO, path: "/x"))
        }
        TestKit.expectEqual(await backend.performedActions, [.clearLearningData, .deleteExperienceRecords])
    }

    TestKit.test("backend: hold() keeps a request until release()") {
        let backend = FakeBackend(config: .object([:]))
        await backend.hold()
        let request = Task { try? await backend.applyPatch(.object(["a": .int(1)])) }
        await backend.waitForPatches(1)
        for _ in 0..<50 { await Task.yield() }
        TestKit.expectEqual(await backend.config, .object([:]), "not applied while held")
        await backend.release()
        _ = await request.value
        TestKit.expectEqual(await backend.config, .object(["a": .int(1)]))
    }

    TestKit.test("backend: the default document has every key the pages edit, with its default") {
        let document = ConfigSchema.defaultDocument()
        for spec in ConfigSchema.specs {
            TestKit.expectEqual(document.value(at: spec.key.path), spec.defaultValue, spec.key.description)
        }
    }
}
