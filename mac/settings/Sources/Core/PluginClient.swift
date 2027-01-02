// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The settings program's side of kPluginRequest / kPluginResult (mac/bridge/README.md "Model
// plugins"; server/src/plugin_admin.cc). The input method imports, confirms and deletes plugins:
// this program asks, and watches the job. There is no request that answers a question; the input
// method asks the person in a window of its own.

import Foundation

/// A request the input method refused, or a job that failed.
struct PluginError: Error, Equatable, Sendable {
    var code: String
    var detail: String = ""
}

/// A row of "list".
struct PluginRow: Identifiable, Equatable, Sendable {
    var id: String
    var valid: Bool
    var name: String
    var version: String
    var summary: String
    /// "next", "rank", "compose", "translate", "voice", "convert", "correct", "remember".
    var declares: Set<String>
    /// A consent is on record for it ("inspect" tells whether it still covers the files).
    var recorded: Bool
    /// That consent also says that 高级选词 and 高级联想 send the text after the caret (Windows 1.9.4).
    var afterRecorded: Bool
    var voiceRecorded: Bool
    /// Of a voice plugin: it recognizes while the person speaks, and the longest recording it
    /// takes in seconds (nil: not said).
    var voiceStream: Bool
    var voiceMaxSeconds: Int?
    /// Of a translation plugin: whose candidates it translates ("zh", "en") and into which
    /// languages (its manifest's translate.sources and translate.targets).
    var translateSources: [String]
    var translateTargets: [String]
    /// Why plugin.json does not load.
    var error: String

    init?(_ value: JSONValue) {
        func text(_ key: String) -> String { value.value(at: [key])?.stringValue ?? "" }
        id = text("id")
        guard !id.isEmpty else { return nil }
        valid = value.value(at: ["valid"])?.boolValue ?? false
        name = text("name")
        version = text("version")
        summary = text("description")
        declares = Set((value.value(at: ["declares"])?.arrayValue ?? []).compactMap(\.stringValue))
        recorded = value.value(at: ["recorded"])?.boolValue ?? false
        afterRecorded = value.value(at: ["after_recorded"])?.boolValue ?? false
        voiceRecorded = value.value(at: ["voice_recorded"])?.boolValue ?? false
        voiceStream = value.value(at: ["voice_stream"])?.boolValue ?? false
        voiceMaxSeconds = value.value(at: ["voice_max_seconds"])?.intValue
        func codes(_ key: String) -> [String] { (value.value(at: [key])?.arrayValue ?? []).compactMap(\.stringValue) }
        translateSources = codes("translate_sources")
        translateTargets = codes("translate_targets")
        error = text("error")
    }
}

/// "status": whether this input method runs plugins, and what its host says of each.
struct PluginService: Equatable, Sendable {
    var available: Bool
    /// Why not ("disclaim_unavailable", "not_hardened", "guard_missing").
    var reason: String
    /// {id: {"state", "calls", "p50_ms", "last_error", "consent_withdrawn"?, "needs_voice_ack"?,
    /// "trouble"?: {role: reason}, "unused"?: {capability: {"count", "reason"}}}}
    var plugins: JSONValue

    static let unknown = PluginService(available: true, reason: "", plugins: .object([:]))
}

/// What "inspect" found.
struct PluginDetails: Equatable, Sendable {
    var id: String
    var name: String
    var version: String
    var summary: String
    var command: String
    var environment: [String]
    var folder: String
    var files: Int
    var bytes: Int
    var signatureState: String
    var signer: String
    var team: String
    var quarantined: Bool
    /// The consent on record covers the files as they are.
    var granted: Bool

    init(_ value: JSONValue) {
        func text(_ path: [String]) -> String { value.value(at: path)?.stringValue ?? "" }
        id = text(["id"])
        name = text(["name"])
        version = text(["version"])
        summary = text(["description"])
        command = text(["command"])
        environment = (value.value(at: ["env"])?.objectValue ?? [:]).map { "\($0.key)=\($0.value.stringValue ?? "")" }.sorted()
        folder = text(["folder"])
        files = value.value(at: ["files"])?.intValue ?? 0
        bytes = value.value(at: ["bytes"])?.intValue ?? 0
        signatureState = text(["signature", "state"])
        signer = text(["signature", "signer"])
        team = text(["signature", "team"])
        quarantined = value.value(at: ["signature", "quarantined"])?.boolValue ?? false
        granted = text(["consent"]) == "granted"
    }
}

struct PluginJob: Equatable, Sendable {
    /// "running", "waiting" (a question is on screen), "exists", "done" or "failed".
    var state: String
    var result: JSONValue
    var error: PluginError?
    var doneBytes: Int
    var totalBytes: Int
}

struct PluginClient: Sendable {
    let requester: any ControlRequester

    /// The reply of `request`; throws PluginError when it says it did not.
    @discardableResult
    func ask(_ op: String, _ fields: [String: JSONValue] = [:]) async throws -> JSONValue {
        var request = fields
        request["op"] = .string(op)
        let reply = try await requester.requestJSON(.plugin, .object(request), timeout: nil)
        guard let ok = reply.value(at: ["ok"])?.boolValue else { throw SettingsError.malformedReply("no \"ok\" in the answer") }
        guard ok else {
            throw PluginError(code: reply.value(at: ["error"])?.stringValue ?? "failed",
                              detail: reply.value(at: ["detail"])?.stringValue ?? "")
        }
        return reply
    }

    func status() async throws -> PluginService {
        let reply = try await ask("status")
        return PluginService(available: reply.value(at: ["available"])?.boolValue ?? false,
                             reason: reply.value(at: ["reason"])?.stringValue ?? "",
                             plugins: reply.value(at: ["plugins"]) ?? .object([:]))
    }

    /// Every installed plugin (a reply holds as many as fit; "next" is where the following one starts).
    func list() async throws -> [PluginRow] {
        var rows: [PluginRow] = []
        var offset = 0
        for _ in 0..<1000 {
            let reply = try await ask("list", ["offset": .int(offset)])
            rows += (reply.value(at: ["plugins"])?.arrayValue ?? []).compactMap(PluginRow.init)
            let next = reply.value(at: ["next"])?.intValue ?? 0
            guard reply.value(at: ["more"]) == .bool(true), next > offset else { break }
            offset = next
        }
        return rows
    }

    /// The number of the job a request started.
    func start(_ op: String, _ fields: [String: JSONValue]) async throws -> Int {
        let reply = try await ask(op, fields)
        guard let number = reply.value(at: ["job"])?.intValue else { throw SettingsError.malformedReply("no job in the answer") }
        return number
    }

    func job(_ number: Int) async throws -> PluginJob {
        let reply = try await ask("job", ["job": .int(number)])
        let code = reply.value(at: ["error"])?.stringValue ?? ""
        return PluginJob(state: reply.value(at: ["state"])?.stringValue ?? "",
                         result: reply.value(at: ["result"]) ?? .object([:]),
                         error: code.isEmpty ? nil : PluginError(code: code, detail: reply.value(at: ["detail"])?.stringValue ?? ""),
                         doneBytes: reply.value(at: ["done_bytes"])?.intValue ?? 0,
                         totalBytes: reply.value(at: ["total_bytes"])?.intValue ?? 0)
    }
}
