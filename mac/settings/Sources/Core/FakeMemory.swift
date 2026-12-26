// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The notes and the model server of the fake backend: made-up notes in memory, answered as the input
// method does (server/src/memory_store.h), and a server that always runs well.

import Foundation

struct FakeMemoryStore: Sendable {
    var notes: [MemoryNote]
    var changes: [MemoryChange]
    var limits = MemoryLimits()
    var broken = ""
    var revision = 1
    var nextID = 100
    /// Entries of one answer.
    var page = 50

    init() {
        let now = Int(Date().timeIntervalSince1970)
        func note(_ id: Int, _ text: String, _ global: Bool, _ auto: Bool, _ days: Int) -> MemoryNote {
            MemoryNote(id: id, text: text, global: global, auto: auto, changed: now - days * 86400)
        }
        notes = [note(1, "我叫林晓，在杭州做设计。", true, false, 4), note(2, "英文产品名保留原来的大小写。", true, false, 3),
                 note(3, "同事叫陈予安。", false, true, 0), note(4, "周三下午开组会。", false, true, 1),
                 note(5, "Weekly report is due on Friday.", false, false, 6)]
        func change(_ kind: MemoryChange.Kind, _ old: String, _ new: String, _ days: Int) -> MemoryChange {
            MemoryChange(time: now - days * 86400, kind: kind, old: old, new: new)
        }
        changes = [change(.add, "", "同事叫陈予安。", 0), change(.change, "周二下午开组会。", "周三下午开组会。", 1),
                   change(.delete, "喜欢喝绿茶。", "", 3), change(.add, "", "周二下午开组会。", 5),
                   change(.add, "", "喜欢喝绿茶。", 8), change(.add, "", "在学日语。", 9), change(.delete, "在学日语。", "", 10)]
    }

    mutating func answer(_ request: JSONValue) -> JSONValue {
        func text(_ key: String) -> String { request.value(at: [key])?.stringValue ?? "" }
        func refused(_ code: String) -> JSONValue { .object(["ok": .bool(false), "error": .string(code)]) }
        func pages(_ name: String, _ all: [JSONValue], _ more: [String: JSONValue]) -> JSONValue {
            let from = max(0, request.value(at: ["from"])?.intValue ?? 0)
            let end = min(all.count, from + page)
            var answer = more
            answer["ok"] = .bool(true)
            answer["revision"] = .int(revision)
            answer[name] = .array(from < end ? Array(all[from..<end]) : [])
            answer["next"] = end < all.count ? .int(end) : .null
            return .object(answer)
        }
        let operation = text("operation")
        switch operation {
        case "list":
            return pages("notes", notes.map { .object(["id": .int($0.id), "text": .string($0.text), "global": .bool($0.global),
                                                       "auto": .bool($0.auto), "changed": .int($0.changed)]) },
                         ["total": .int(notes.count), "broken": .string(broken),
                          "limits": .object(["notes": .int(limits.notes), "chars": .int(limits.chars), "global": .int(limits.global)])])
        case "changes":
            return pages("changes", changes.map { .object(["time": .int($0.time), "kind": .string($0.kind.rawValue),
                                                           "old": .string($0.old), "new": .string($0.new)]) }, [:])
        case "clear":
            notes = []
            changes = []
        case "add":
            if notes.count >= limits.notes { return refused("full") }
            if text("text").unicodeScalars.count > limits.chars { return refused("too_long") }
            notes.insert(MemoryNote(id: nextID, text: text("text"), global: false, auto: false,
                                    changed: Int(Date().timeIntervalSince1970)), at: 0)
            nextID += 1
        case "edit", "set_global", "delete":
            guard let index = notes.firstIndex(where: { $0.id == request.value(at: ["id"])?.intValue && $0.text == text("old") })
            else { return refused("changed") }
            var note = notes[index]
            if operation == "edit" {
                if text("text").unicodeScalars.count > limits.chars { return refused("too_long") }
                note.text = text("text")
                note.auto = false
                note.changed = Int(Date().timeIntervalSince1970)
            } else if operation == "set_global" {
                let global = request.value(at: ["global"])?.boolValue ?? false
                if global && notes.filter(\.global).count >= limits.global { return refused("global_full") }
                note.global = global
            }
            notes.remove(at: index)
            if operation != "delete" { notes.insert(note, at: 0) }
        default:
            return refused("invalid")
        }
        revision += 1
        return .object(["ok": .bool(true), "revision": .int(revision)])
    }
}

extension FakeBackend {
    func changeMemory(_ change: @Sendable (inout FakeMemoryStore) -> Void) { change(&memoryStore) }

    /// The answers of mac/bridge/ZYBUni.mm; a test is over at once.
    func uniAnswer(_ request: JSONValue) -> JSONValue {
        let test = request.value(at: ["op"])?.stringValue == "test"
        let cpu = request.value(at: ["device"])?.stringValue == "cpu"
        return .object(["ok": .bool(true), "installed": .bool(true), "version": .int(1), "loaded": .bool(false),
                        "test": .string(test ? "done" : "none"), "device": .string(cpu ? "cpu" : "metal"),
                        "device_ms": .int(test && !cpu ? 180 : 0), "cpu_ms": .int(test ? 620 : 0)])
    }
}
