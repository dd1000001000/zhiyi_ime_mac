// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

import Foundation

/// A backend whose stream of outside changes the test feeds synchronously (`continuation.yield`),
/// so that a test can hand a snapshot over and cancel the follower without the main actor being
/// let go in between. The FakeBackend's stream needs an `await` (it is an actor).
final class StreamBackend: SettingsBackend {
    let config: JSONValue
    let stream: AsyncStream<JSONValue>
    let continuation: AsyncStream<JSONValue>.Continuation

    init(config: JSONValue) {
        self.config = config
        (stream, continuation) = AsyncStream<JSONValue>.makeStream()
    }

    func loadConfig() async throws -> JSONValue { config }
    func applyPatch(_ patch: JSONValue) async throws -> JSONValue { MergePatch.apply(patch, to: config) }
    func info() async throws -> BackendInfo { BackendInfo(version: "stream", build: "") }
    func perform(_ action: SettingsAction) async throws {}
    func changes() async -> AsyncStream<JSONValue> { stream }
}
