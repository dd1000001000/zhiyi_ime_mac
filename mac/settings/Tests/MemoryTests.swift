// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The notes of 高级模型 (kMemoryRequest, ipc/include/cxxime/memory_control.h) and their sub-page.

import Foundation

/// Answers kMemoryRequest from a list of answers, or through the fake after `turn` has run.
private actor MemoryAnswers: ControlRequester {
    private var answers: [String]
    private(set) var asked: [String] = []
    init(_ answers: [String]) { self.answers = answers }

    func requestJSON(_ kind: ControlRequestKind, _ value: JSONValue, timeout: TimeInterval?) async throws -> JSONValue {
        guard kind == .memory, !answers.isEmpty else { throw SettingsError.serverUnavailable }
        asked.append(value.serialized())
        return try JSONValue.parse(Data(answers.removeFirst().utf8))
    }
}

private func note(_ id: Int, _ text: String, global: Bool = false) -> MemoryNote {
    MemoryNote(id: id, text: text, global: global, auto: false, changed: 1_700_000_000 + id)
}

@MainActor
func registerMemoryTests() {
    func opened(_ change: @escaping @Sendable (inout FakeMemoryStore) -> Void = { _ in }) async -> (MemoryController, FakeBackend) {
        let backend = FakeBackend()
        await backend.changeMemory(change)
        let memory = MemoryController(requester: backend)
        await memory.opened()
        return (memory, backend)
    }

    TestKit.test("memory client: the requests are those of memory_control.h") {
        TestKit.expectEqual(ControlRequestKind.memory.requestType, .memoryRequest)
        TestKit.expectEqual(ControlRequestKind.memory.responseType, .memoryResult)
        let edits: [(MemoryEdit, String)] = [
            (.add(text: "a", global: false), #"{"operation":"add","text":"a","global":false}"#),
            (.edit(id: 3, old: "a", text: "b"), #"{"operation":"edit","id":3,"old":"a","text":"b"}"#),
            (.setGlobal(id: 3, old: "a", global: true), #"{"operation":"set_global","id":3,"old":"a","global":true}"#),
            (.delete(id: 3, old: "a"), #"{"operation":"delete","id":3,"old":"a"}"#), (.clear, #"{"operation":"clear"}"#),
        ]
        for (edit, text) in edits { TestKit.expectEqual(edit.request, SocketTest.json(text)) }
    }

    TestKit.test("memory client: every page is read, and another revision starts again") {
        func page(_ revision: Int, _ ids: [Int], next: String) -> String {
            let notes = ids.map { #"{"id":\#($0),"text":"n\#($0)","global":false,"auto":true,"changed":5}"# }.joined(separator: ",")
            return #"{"ok":true,"revision":\#(revision),"notes":[\#(notes)],"next":\#(next),"total":3,"limits":{"notes":10,"chars":20,"global":2},"broken":"/x"}"#
        }
        let changes = #"{"ok":true,"revision":8,"changes":[{"time":9,"kind":"change","old":"a","new":"b"},{"time":9,"kind":"later"}],"next":null}"#
        let answers = MemoryAnswers([page(7, [1, 2], next: "2"), page(8, [3], next: "null"),
                                     page(8, [1, 2], next: "2"), page(8, [3], next: "null"), changes])
        let list = try? await answers.memoryList()
        TestKit.expectEqual(list?.notes.map(\.id), [1, 2, 3])
        TestKit.expectEqual(list?.changes, [MemoryChange(time: 9, kind: .change, old: "a", new: "b")])
        TestKit.expectEqual(list?.limits, MemoryLimits(notes: 10, chars: 20, global: 2))
        TestKit.expectEqual(list?.broken, "/x")
        let asked = await answers.asked
        TestKit.expectEqual(asked.map { SocketTest.json($0) }, ["list 0", "list 2", "list 0", "list 2", "changes 0"].map {
            let parts = $0.split(separator: " ")
            return .object(["operation": .string(String(parts[0])), "from": .int(Int(parts[1])!)])
        })
        for bad in [["{}"], [#"{"ok":true,"revision":1}"#], [page(1, [1], next: "0")],
                    (0..<10).map { page($0, [1], next: "1") }] {
            var threw = false
            do { _ = try await MemoryAnswers(bad).memoryList() } catch { threw = true }
            TestKit.expect(threw, bad[0])
        }
    }

    TestKit.test("memory: the notes, those used every time first, search and pages of rows") {
        let (memory, backend) = await opened { store in
            store.notes = [note(1, "Alpha", global: true)] + (2...260).map { note($0, "Note \($0)") }
            store.page = 40
        }
        TestKit.expectEqual(memory.globals.map(\.id), [1])
        TestKit.expectEqual(memory.others.count, 100)
        TestKit.expectEqual(memory.hiddenOthers, 159)
        memory.showMoreRows()
        TestKit.expectEqual(memory.others.count, 200)
        memory.search = " alpha "
        TestKit.expect(memory.globals.count == 1 && memory.others.isEmpty && memory.emptyKey == nil)
        memory.search = "nothing"
        TestKit.expectEqual(memory.emptyKey, "playground.uni.memory_no_match")
        await backend.changeMemory { $0.notes = [] }
        await memory.opened()
        TestKit.expectEqual(memory.search, "")
        TestKit.expectEqual(memory.emptyKey, "playground.uni.memory_empty")
        TestKit.expect(memory.canClear, "the changes can still be cleared")
    }

    TestKit.test("memory: add, edit, make global, delete and clear act at once") {
        let (memory, _) = await opened()
        let count = memory.list!.notes.count
        memory.startAdding()
        TestKit.expect(!memory.canSaveDraft, "nothing written yet")
        memory.draft?.text = "Lives by the sea"
        memory.saveDraft()
        TestKit.expect(memory.working && !memory.canAdd)
        await memory.edit?.value
        TestKit.expect(memory.draft == nil && memory.list?.notes.count == count + 1)
        let added = memory.others[0]
        TestKit.expect(added.text == "Lives by the sea" && !added.auto)
        memory.startEditing(added)
        memory.draft?.text = "Lives in the hills"
        memory.saveDraft()
        await memory.edit?.value
        TestKit.expectEqual(memory.others.first?.text, "Lives in the hills")
        memory.setGlobal(memory.others[0], true)
        await memory.edit?.value
        TestKit.expect(memory.globals.contains { $0.id == added.id })
        memory.delete(memory.globals.first { $0.id == added.id }!)
        await memory.edit?.value
        TestKit.expectEqual(memory.list?.notes.count, count)
        memory.askClear()
        TestKit.expect(memory.confirmingClear)
        memory.clear()
        await memory.edit?.value
        TestKit.expect(memory.list?.notes.isEmpty == true && memory.list?.changes.isEmpty == true && !memory.canClear)
    }

    TestKit.test("memory: the limits, and what the input method refuses") {
        let (memory, backend) = await opened { $0.limits = MemoryLimits(notes: 6, chars: 10, global: 2) }
        TestKit.expect(memory.globalFull && !memory.isFull)
        memory.setGlobal(memory.others[0], true)
        TestKit.expect(!memory.working, "not even asked")
        memory.startAdding()
        memory.draft?.text = "12345678901"
        TestKit.expect(!memory.canSaveDraft, "too long")
        memory.draft?.text = "1234567\u{1F600}"
        TestKit.expect(memory.canSaveDraft, "counted in characters, not in bytes")
        // Another window filled the list meanwhile: the sheet stays with the reason.
        await backend.changeMemory { $0.limits.notes = 5 }
        memory.saveDraft()
        await memory.edit?.value
        TestKit.expectEqual(memory.draft?.error?.key, "playground.uni.memory_full")
        TestKit.expect(memory.isFull && !memory.canAdd)
        memory.cancelDraft()
        // A note changed elsewhere: said, and the list is read again.
        let stale = memory.others[0]
        await backend.changeMemory { store in
            store.notes[store.notes.firstIndex { $0.id == stale.id }!].text = "Other"
        }
        memory.delete(stale)
        await memory.edit?.value
        TestKit.expectEqual(memory.notice?.text.key, "playground.uni.memory_stale")
        TestKit.expect(memory.others.contains { $0.id == stale.id && $0.text == "Other" })
        let texts = ["changed": "memory_stale", "full": "memory_full", "too_long": "memory_too_long", "global_full": "memory_global_full",
                     "global_long": "memory_global_long", "not_written": "memory_not_written", "unreadable": "memory_unreadable"]
        for (code, key) in texts { TestKit.expectEqual(MemoryRefusal(code: code).text(MemoryLimits()).key, "playground.uni." + key) }
        TestKit.expectEqual(MemoryRefusal(code: "later").text(MemoryLimits()).key, "web.invalid_value")
    }

    TestKit.test("memory: an input method that does not answer is said, and it recovers") {
        let backend = FakeBackend()
        await backend.failNextRequests([.serverUnavailable])
        let memory = MemoryController(requester: backend)
        await memory.load()
        TestKit.expect(memory.list == nil && memory.problem != nil && !memory.canAdd)
        await memory.load()
        TestKit.expect(memory.list != nil && memory.problem == nil)
    }

    TestKit.test("memory: the changes 自动记忆 made, five first") {
        let (memory, _) = await opened()
        TestKit.expectEqual(memory.changes.count, 5)
        TestKit.expectEqual(memory.hiddenChanges, 2)
        memory.toggleChanges()
        TestKit.expectEqual(memory.changes.count, 7)
        TestKit.expectEqual(MemoryController.text(MemoryChange(time: 0, kind: .change, old: "a", new: "b")),
                            .key("playground.uni.memory_changed", args: ["a", "b"]))
        let strings = UIStrings.load(language: "en-US", from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
        let day = 20_000
        let text = McpText(strings: strings, today: day)
        let zone = TimeZone(identifier: "UTC")!
        TestKit.expectEqual(MemoryController.when(day * 86400 + 3600 * 14 + 120, text, zone: zone),
                            strings.format("playground.mcp.today", ["14:02"]))
    }

    TestKit.test("memory views: the parts are wired to the controller, and no text is logged") {
        let views = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/MemoryViews.swift")
        for part in ["advanced.setModelAccess($0)", "memory.startAdding()", "memory.setGlobal(note, !note.global)", "memory.startEditing(note)",
                     "memory.delete(note)", "memory.askClear()", "memory.clear()", "memory.saveDraft()", "memory.opened()", "memory.load()"] {
            TestKit.expect(views.contains(part), part)
        }
        for file in ["App/MemoryViews.swift", "Core/MemoryLogic.swift", "Core/MemoryClient.swift"] {
            let source = readText(TestKit.repositoryRoot + "/mac/settings/Sources/" + file)
            for word in ["print(", "NSLog", "os_log", "Logger("] { TestKit.expect(!source.contains(word), "\(file): \(word)") }
        }
    }
}
