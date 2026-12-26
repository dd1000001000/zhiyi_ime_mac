// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The user's notes of 高级模型 (记忆), which the input method keeps: one JSON request per operation
// (kMemoryRequest, ipc/include/cxxime/memory_control.h). The texts are never logged.

import Foundation

struct MemoryNote: Equatable, Sendable, Identifiable {
    var id: Int
    var text: String
    /// Used every time; the model cannot change it.
    var global: Bool
    /// Written by 自动记忆.
    var auto: Bool
    /// Unix seconds.
    var changed: Int
}

/// A change 自动记忆 made.
struct MemoryChange: Equatable, Sendable {
    enum Kind: String, Sendable { case add, change, delete }
    var time: Int
    var kind: Kind
    var old: String
    var new: String
}

struct MemoryLimits: Equatable, Sendable {
    var notes = 1000
    var chars = 256
    var global = 5
}

struct MemoryList: Equatable, Sendable {
    var notes: [MemoryNote]
    var changes: [MemoryChange]
    var limits: MemoryLimits
    /// Where the old file is when it could not be read; empty: nothing happened.
    var broken: String
}

/// Why the input method did not do it.
struct MemoryRefusal: Error, Equatable, Sendable {
    /// changed, full, too_long, global_full, global_long, not_written, unreadable, invalid.
    var code: String

    func text(_ limits: MemoryLimits) -> LocalText {
        switch code {
        case "changed": return .key("playground.uni.memory_stale")
        case "full": return .key("playground.uni.memory_full", args: [String(limits.notes)])
        case "too_long": return .key("playground.uni.memory_too_long", args: [String(limits.chars)])
        case "global_full": return .key("playground.uni.memory_global_full", args: [String(limits.global)])
        case "global_long": return .key("playground.uni.memory_global_long")
        case "not_written": return .key("playground.uni.memory_not_written")
        case "unreadable": return .key("playground.uni.memory_unreadable")
        default: return .key("web.invalid_value")
        }
    }
}

enum MemoryEdit: Equatable, Sendable {
    case add(text: String, global: Bool)
    case edit(id: Int, old: String, text: String)
    case setGlobal(id: Int, old: String, global: Bool)
    case delete(id: Int, old: String)
    case clear

    var request: JSONValue {
        switch self {
        case let .add(text, global):
            return .object(["operation": .string("add"), "text": .string(text), "global": .bool(global)])
        case let .edit(id, old, text):
            return .object(["operation": .string("edit"), "id": .int(id), "old": .string(old), "text": .string(text)])
        case let .setGlobal(id, old, global):
            return .object(["operation": .string("set_global"), "id": .int(id), "old": .string(old), "global": .bool(global)])
        case let .delete(id, old):
            return .object(["operation": .string("delete"), "id": .int(id), "old": .string(old)])
        case .clear:
            return .object(["operation": .string("clear")])
        }
    }
}

extension ControlRequester {
    private func memoryRequest(_ request: JSONValue) async throws -> JSONValue {
        let answer = try await requestJSON(.memory, request, timeout: nil)
        guard let ok = answer.value(at: ["ok"])?.boolValue else { throw SettingsError.malformedReply("memory: no \"ok\"") }
        guard ok else { throw MemoryRefusal(code: answer.value(at: ["error"])?.stringValue ?? "invalid") }
        return answer
    }

    func editMemory(_ edit: MemoryEdit) async throws { _ = try await memoryRequest(edit.request) }

    /// Every page of the notes and of the changes. Another revision on the way: something was edited
    /// in between, and it starts again.
    func memoryList() async throws -> MemoryList {
        for _ in 0..<5 {
            var revision: Int?
            var list = MemoryList(notes: [], changes: [], limits: MemoryLimits(), broken: "")
            var same = true
            func read(_ operation: String, _ take: (JSONValue) throws -> Void) async throws {
                var from: Int? = 0
                while same, let start = from {
                    let page = try await memoryRequest(.object(["operation": .string(operation), "from": .int(start)]))
                    guard let now = page.value(at: ["revision"])?.intValue else {
                        throw SettingsError.malformedReply("memory: no \"revision\"")
                    }
                    if let revision, revision != now { same = false; return }
                    revision = now
                    try take(page)
                    from = page.value(at: ["next"])?.intValue
                    // A page always goes on; anything else would ask for ever.
                    if let next = from, next <= start { throw SettingsError.malformedReply("memory: \"next\"") }
                }
            }
            try await read("list") { page in
                guard let notes = page.value(at: ["notes"])?.arrayValue else {
                    throw SettingsError.malformedReply("memory: no \"notes\"")
                }
                list.notes += notes.compactMap(Self.memoryNote)
                func limit(_ name: String, _ fallback: Int) -> Int { page.value(at: ["limits", name])?.intValue ?? fallback }
                list.limits = MemoryLimits(notes: limit("notes", 1000), chars: limit("chars", 256), global: limit("global", 5))
                list.broken = page.value(at: ["broken"])?.stringValue ?? ""
            }
            try await read("changes") { page in
                guard let changes = page.value(at: ["changes"])?.arrayValue else {
                    throw SettingsError.malformedReply("memory: no \"changes\"")
                }
                list.changes += changes.compactMap(Self.memoryChange)
            }
            if same { return list }
        }
        throw SettingsError.serverUnavailable
    }

    private static func memoryNote(_ value: JSONValue) -> MemoryNote? {
        guard let id = value.value(at: ["id"])?.intValue, let text = value.value(at: ["text"])?.stringValue else { return nil }
        return MemoryNote(id: id, text: text, global: value.value(at: ["global"])?.boolValue ?? false,
                          auto: value.value(at: ["auto"])?.boolValue ?? false, changed: value.value(at: ["changed"])?.intValue ?? 0)
    }

    private static func memoryChange(_ value: JSONValue) -> MemoryChange? {
        guard let kind = value.value(at: ["kind"])?.stringValue.flatMap(MemoryChange.Kind.init(rawValue:)) else { return nil }
        return MemoryChange(time: value.value(at: ["time"])?.intValue ?? 0, kind: kind,
                            old: value.value(at: ["old"])?.stringValue ?? "", new: value.value(at: ["new"])?.stringValue ?? "")
    }
}
