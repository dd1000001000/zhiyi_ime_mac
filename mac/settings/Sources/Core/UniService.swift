// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the settings program asks the input method about 高级模型 (kUniRequest, mac/bridge/ZYBUni.mm):
// ending the server that runs before its files change, and the speed test. The input method has the
// program and the prompts, so the test runs there.
//
//   {"op":"status","large":B} {"op":"unload"} {"op":"cancel"}
//   {"op":"test","large":B,"device":"metal"|"cpu","threads":4,"context_tokens":N}
//     -> {"ok":true,"installed":B,"version":N,"loaded":B,"test":"none"|"running"|"done"|"failed"|
//         "cancelled","device":"metal","device_ms":N,"cpu_ms":N}
//      | {"ok":false,"error":"invalid"|"not_installed"|"busy"|"stopped"}
//
// "large": the 1.7B; "context_tokens" is of the 1.7B only (playground.uni.large.context_tokens). "unload"
// and "cancel" end whichever model runs. A test answers "running" at once; "status" is asked until it is over.

import Foundation

/// How a test ended. The times are of converting one sentence; device_ms is 0 for the processor.
struct UniTrial: Equatable, Sendable {
    var works = false
    var deviceMs = 0
    var cpuMs = 0
}

/// What a test runs, and how.
struct UniTestRequest: Equatable, Sendable {
    var kind = UniModelKind.small
    var device: String
    var threads: Int
    /// The 1.7B's; the 0.5B is loaded by its slots.
    var contextTokens = 6144

    var json: [String: JSONValue] {
        var request: [String: JSONValue] = ["large": .bool(kind == .large), "device": .string(device), "threads": .int(threads)]
        if kind == .large { request["context_tokens"] = .int(contextTokens) }
        return request
    }
}

struct UniService: Sendable {
    /// Ends the server that runs, also a test's; returns when it is gone or after a moment. An input
    /// method that does not answer runs none.
    var endServers: @Sendable () async -> Void
    /// Throws when the input method does not answer or the test was cancelled.
    var test: @Sendable (UniTestRequest) async throws -> UniTrial

    /// Over the control channel.
    static func control(_ requester: any ControlRequester, poll: Duration = .milliseconds(200),
                        testLimit: Duration = .seconds(300)) -> UniService {
        let client = UniClient(requester: requester, poll: poll, testLimit: testLimit)
        return UniService(endServers: { await client.endServers() }, test: { try await client.test($0) })
    }
}

struct UniClient: Sendable {
    var requester: any ControlRequester
    var poll: Duration
    var testLimit: Duration
    var timeout: TimeInterval = 5

    struct Status: Equatable, Sendable {
        var loaded: Bool
        var test: String
        var deviceMs: Int
        var cpuMs: Int
    }

    struct Refusal: Error, Equatable { var error: String }

    private func ask(_ op: String, _ more: [String: JSONValue] = [:]) async throws -> Status {
        let request = JSONValue.object(more.merging(["op": .string(op)]) { $1 })
        let answer = try await requester.requestJSON(.uni, request, timeout: timeout)
        guard let ok = answer.value(at: ["ok"])?.boolValue else { throw SettingsError.malformedReply("uni " + op) }
        guard ok else { throw Refusal(error: answer.value(at: ["error"])?.stringValue ?? "") }
        guard let loaded = answer.value(at: ["loaded"])?.boolValue, let test = answer.value(at: ["test"])?.stringValue else {
            throw SettingsError.malformedReply("uni " + op)
        }
        return Status(loaded: loaded, test: test, deviceMs: answer.value(at: ["device_ms"])?.intValue ?? 0,
                      cpuMs: answer.value(at: ["cpu_ms"])?.intValue ?? 0)
    }

    func endServers() async {
        guard var now = try? await ask("cancel") else { return }
        guard let asked = try? await ask("unload") else { return }
        now = asked
        for _ in 0..<25 where now.loaded || now.test == "running" {
            try? await Task.sleep(for: poll)
            guard let next = try? await ask("status") else { return }
            now = next
        }
    }

    func test(_ asked: UniTestRequest) async throws -> UniTrial {
        let deadline = ContinuousClock.now + testLimit
        let request = asked.json
        let large: [String: JSONValue] = ["large": .bool(asked.kind == .large)]
        var now: Status?
        while now == nil {
            do {
                now = try await ask("test", request)
            } catch let refusal as Refusal {
                // Another window's test: this one follows it.
                guard refusal.error == "busy", ContinuousClock.now < deadline else {
                    if refusal.error == "not_installed" { return UniTrial() }
                    throw SettingsError.malformedReply("uni test: " + refusal.error)
                }
                try await Task.sleep(for: poll)
            }
        }
        while now?.test == "running" {
            guard ContinuousClock.now < deadline else {
                _ = try? await ask("cancel")
                return UniTrial()
            }
            try await Task.sleep(for: poll)
            now = try await ask("status", large)
        }
        guard let ended = now, ended.test != "cancelled", ended.test != "none" else { throw CancellationError() }
        return UniTrial(works: ended.test == "done", deviceMs: ended.deviceMs, cpuMs: ended.cpuMs)
    }
}
