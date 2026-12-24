// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Playground page (Core/PlaygroundLogic.swift, Core/SchemaPlayground.swift): its keys against
// settings/mcp_methods.cc and data/default.json, the request over the real socket, the changes shown,
// the words of a change, and what an AI app is given to connect with.

import Foundation

@MainActor
private enum PlaygroundTest {
    static func change(_ number: Int) -> JSONValue {
        SocketTest.json("""
            {"time":"2026-12-20 10:00:\(String(format: "%02d", number))","client":"c","method":"use_skin",
             "items":[{"page":"skin","name":"theme","title":"T","old":"a","new":"b","old_text":"A","new_text":"B"}]}
            """)
    }

    /// The changes with these numbers.
    static func answer(_ numbers: [Int], more: Int, last: String? = nil) -> JSONValue {
        var object: [String: JSONValue] = ["changes": .array(numbers.map(change)), "more": .int(more)]
        if let last { object["last_connection"] = .object(["time": .string(last), "client": .string("c")]) }
        return .object(object)
    }

    static func seconds(_ playground: PlaygroundController) -> [Int] {
        (playground.history?.changes ?? []).compactMap { Int($0.time.suffix(2)) }
    }

    static func make(_ config: JSONValue = ConfigSchema.defaultDocument()) async -> (Fixture, PlaygroundController) {
        let f = await Fixture.make(initial: config)
        return (f, PlaygroundController(requester: f.backend, model: f.model, program: McpProgram.samplePath))
    }

    static func requests(_ fake: FakeBackend) async -> [String] {
        await fake.requests.filter { $0.kind == .mcp }.map { $0.value.serialized() }
    }

    /// Waits until `count` requests were made.
    static func reached(_ fake: FakeBackend, _ count: Int) async -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while await requests(fake).count < count {
            if Date() > deadline { return false }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return true
    }

    static func text(_ language: String, today: String = "2026-12-22") -> McpText {
        McpText(strings: UIStrings.load(language: language, from: URL(fileURLWithPath: TestKit.stagedStringsDirectory)),
                today: ProfileDays.parse(today)!)
    }
}

@MainActor
func registerPlaygroundTests() {
    TestKit.test("playground: the methods are mcp_methods.cc's, in its order, and on as data/default.json has them") {
        let source = readText(TestKit.repositoryRoot + "/settings/mcp_methods.cc")
        let listed = source.matches(of: /\{"([a-z_]+)", (true|false), "([a-z_.]+)"\}/)
        TestKit.expectEqual(listed.map { String($0.1) }, ConfigSchema.mcpMethods.map(\.name))
        TestKit.expectEqual(listed.map { $0.2 == "true" }, ConfigSchema.mcpMethods.map(\.write))
        TestKit.expectEqual(listed.map { String($0.3) }, ConfigSchema.mcpMethods.map(\.titleKey))
        guard let defaults = try? JSONValue.parse(Data(contentsOf: URL(fileURLWithPath: TestKit.repositoryRoot + "/data/default.json"))),
              let mcp = defaults.value(at: ["playground", "mcp"]) else { return TestKit.fail("no playground.mcp in default.json") }
        TestKit.expectEqual(mcp.value(at: ["enable"]), .bool(false))
        TestKit.expectEqual(mcp.value(at: ["methods"])?.objectValue,
                            Dictionary(uniqueKeysWithValues: ConfigSchema.mcpMethods.map { ($0.name, JSONValue.bool($0.onByDefault)) }))
        // An AI app must not reach these keys: they are in no table of the catalog.
        for file in ["settings/settings_tables.h", "data/settings_catalog.json"] {
            let path = TestKit.repositoryRoot + "/" + file
            guard FileManager.default.fileExists(atPath: path) else { TestKit.fail("no " + file); continue }
            TestKit.expect(!readText(path).contains("\"playground.mcp.enable\""), file)
            TestKit.expect(!readText(path).contains("\"playground.mcp.methods"), file)
        }
    }

    TestKit.test("playground: the methods' switches need the switch above them") {
        let f = await Fixture.make()
        let key = "playground.mcp.methods.list_settings"
        TestKit.expect(f.model.bool(key), "on by default")
        TestKit.expect(!f.model.isEnabled(key), "nothing is open to AI apps")
        TestKit.expect(f.model.set("playground.mcp.enable", .bool(true)))
        TestKit.expect(f.model.isEnabled(key))
        f.model.boolBinding(key).wrappedValue = false
        f.model.boolBinding("playground.mcp.methods.change_system").wrappedValue = true
        await f.settle()
        TestKit.expectEqual(await f.patches(),
                            [#"{"playground":{"mcp":{"enable":true,"methods":{"change_system":true,"list_settings":false}}}}"#])
    }

    TestKit.test("playground: the history request over the socket, its answer, and answers that are none") {
        guard let (directory, server, backend) = FilesSocket.session() else { return }
        defer { backend.stop(); server.shutdownListener(); removeSocketDirectory(directory) }
        let asked = Task { try await backend.mcpHistory(skip: 5, limit: 20) }
        guard let taken = await FilesSocket.take(server) else { return TestKit.fail("no request") }
        TestKit.expectEqual(taken.type, 14)
        TestKit.expect(FilesSocket.same(taken.object, ["operation": "history", "skip": 5, "limit": 20]), taken.text)
        await FilesSocket.answer(taken, #"""
            {"changes":[{"time":"2026-12-22 14:02:31","client":"claude-ai","method":"change_typing",
                         "items":[{"page":"input","name":"methods.zh_hans.full.fuzzy_groups","title":"模糊音:","old":[],"new":["n_l"],
                                   "old_text":"关","new_text":"n = l"},{"page":"general"}]}],
             "more":3,"last_connection":{"time":"2026-12-22 14:01:05","client":""}}
            """#)
        TestKit.expectEqual(try? await asked.value, McpHistory(
            changes: [McpChange(time: "2026-12-22 14:02:31", client: "claude-ai", method: "change_typing", items: [
                McpChangeItem(page: "input", name: "methods.zh_hans.full.fuzzy_groups", title: "模糊音:", oldText: "关", newText: "n = l"),
                McpChangeItem(page: "general", name: "", title: "", oldText: "", newText: ""),
            ])],
            more: 3, lastConnection: McpConnection(time: "2026-12-22 14:01:05", client: "")))
        // Nothing yet: no last connection.
        let empty = Task { try await backend.mcpHistory(skip: 0, limit: 5) }
        guard let second = await FilesSocket.take(server) else { return TestKit.fail("no request") }
        await FilesSocket.answer(second, #"{"changes":[],"more":0}"#)
        TestKit.expectEqual(try? await empty.value, McpHistory(changes: [], more: 0, lastConnection: nil))
        for answer in ["{}", #"{"changes":{}}"#, "[]", "no json"] {
            let bad = Task { try await backend.mcpHistory(skip: 0, limit: 5) }
            guard let third = await FilesSocket.take(server) else { return TestKit.fail("no request") }
            await FilesSocket.answer(third, answer)
            guard case .failure(let error) = await bad.result, case .malformedReply? = error as? SettingsError else {
                TestKit.fail("accepted: " + answer)
                continue
            }
        }
    }

    TestKit.test("playground: the sample's seven changes: five, then all of them, then five again") {
        let (f, playground) = await PlaygroundTest.make()
        TestKit.expect(playground.history == nil && !playground.unread)
        await playground.load()
        TestKit.expectEqual(playground.history?.changes.map(\.time).first, "2026-12-22 14:07:31")
        TestKit.expectEqual(playground.history?.changes.count, 5)
        TestKit.expectEqual(playground.moreCount, 2)
        TestKit.expect(!playground.canShowLess)
        await playground.more()
        TestKit.expectEqual(playground.history?.changes.count, 7)
        TestKit.expectEqual(playground.history?.changes.last?.time, "2026-12-22 14:01:31")
        TestKit.expect(playground.moreCount == nil && playground.canShowLess)
        // Read again (the app came to the front): what is shown stays.
        await playground.load()
        TestKit.expectEqual(playground.history?.changes.count, 7)
        playground.less()
        TestKit.expectEqual(playground.history?.changes.count, 5)
        TestKit.expectEqual(playground.moreCount, 2)
        TestKit.expect(!playground.canShowLess)
        TestKit.expectEqual(await PlaygroundTest.requests(f.backend), [
            #"{"limit":5,"operation":"history","skip":0}"#, #"{"limit":20,"operation":"history","skip":5}"#,
            #"{"limit":5,"operation":"history","skip":0}"#,
        ], "only the history is ever asked for")
    }

    TestKit.test("playground: a new change replaces the list; nothing new changes the last connection only") {
        let (f, playground) = await PlaygroundTest.make()
        await f.backend.scriptAnswer(.mcp, PlaygroundTest.answer([9, 8, 7, 6, 5], more: 30, last: "2026-12-20 09:00:00"))
        await playground.load()
        TestKit.expectEqual(playground.moreCount, 20, "no more than one answer gives")
        await f.backend.scriptAnswer(.mcp, PlaygroundTest.answer([4, 3], more: 28))
        await playground.more()
        TestKit.expectEqual(PlaygroundTest.seconds(playground), [9, 8, 7, 6, 5, 4, 3])
        await f.backend.scriptAnswer(.mcp, PlaygroundTest.answer([9, 8, 7, 6, 5], more: 30, last: "2026-12-20 11:00:00"))
        await playground.load()
        TestKit.expectEqual(PlaygroundTest.seconds(playground), [9, 8, 7, 6, 5, 4, 3])
        TestKit.expectEqual(playground.history?.lastConnection?.time, "2026-12-20 11:00:00")
        await f.backend.scriptAnswer(.mcp, PlaygroundTest.answer([10, 9, 8, 7, 6], more: 31))
        await playground.load()
        TestKit.expectEqual(PlaygroundTest.seconds(playground), [10, 9, 8, 7, 6])
        TestKit.expectEqual(playground.moreCount, 20)
        // The records were deleted.
        await f.backend.scriptAnswer(.mcp, PlaygroundTest.answer([], more: 0))
        await playground.load()
        TestKit.expectEqual(playground.history?.changes, [])
        TestKit.expect(playground.moreCount == nil && !playground.canShowLess && !playground.unread)
    }

    TestKit.test("playground: no answer says so, and the next answer shows the changes again; an old answer is dropped") {
        let (f, playground) = await PlaygroundTest.make()
        await playground.load()
        await f.backend.failNextRequests([.serverUnavailable])
        await playground.load()
        TestKit.expect(playground.unread && playground.history == nil)
        await playground.more()
        TestKit.expect(playground.unread, "nothing to ask for")
        await playground.load()
        TestKit.expect(!playground.unread && playground.history?.changes.count == 5)
        // Two at a time: the first one's answer is not taken, whatever it is.
        await f.backend.holdRequests()
        let before = await PlaygroundTest.requests(f.backend).count
        let first = Task { await playground.more() }
        TestKit.expect(await PlaygroundTest.reached(f.backend, before + 1))
        let second = Task { await playground.load() }
        TestKit.expect(await PlaygroundTest.reached(f.backend, before + 2))
        await f.backend.releaseRequests()
        await first.value
        await second.value
        TestKit.expectEqual(playground.history?.changes.count, 5)
        // A page that went away: its cancelled request is not the input method failing.
        await f.backend.holdRequests()
        let gone = Task { await playground.load() }
        TestKit.expect(await PlaygroundTest.reached(f.backend, before + 3))
        gone.cancel()
        await gone.value
        TestKit.expect(!playground.unread && playground.history?.changes.count == 5)
        await f.backend.releaseRequests()
    }

    TestKit.test("playground: how many changes are shown is the configuration's, within 1 to 100") {
        let set = SocketTest.json(#"{"playground":{"mcp":{"history_shown":2,"changes_per_reply":3}}}"#)
        let (_, playground) = await PlaygroundTest.make(MergePatch.apply(set, to: ConfigSchema.defaultDocument()))
        TestKit.expectEqual([playground.shown, playground.step], [2, 3])
        await playground.load()
        TestKit.expectEqual(playground.history?.changes.count, 2)
        TestKit.expectEqual(playground.moreCount, 3)
        await playground.more()
        TestKit.expectEqual(playground.history?.changes.count, 5)
        TestKit.expectEqual(playground.moreCount, 2)
        let odd = SocketTest.json(#"{"playground":{"mcp":{"history_shown":0,"changes_per_reply":5000}}}"#)
        let (_, other) = await PlaygroundTest.make(MergePatch.apply(odd, to: ConfigSchema.defaultDocument()))
        TestKit.expectEqual([other.shown, other.step], [1, 100])
        let (_, plain) = await PlaygroundTest.make()
        TestKit.expectEqual([plain.shown, plain.step], [5, 20])
    }

    TestKit.test("playground: a change in words") {
        let en = PlaygroundTest.text("en-US"), zh = PlaygroundTest.text("zh-CN")
        let item = McpChangeItem(page: "skin", name: "style.layout", title: "Layout:", oldText: "Horizontal", newText: "Vertical")
        TestKit.expectEqual(en.line(item), en.strings.format("playground.mcp.change",
                                                             [en.strings("nav.skin"), "Layout", "Horizontal", "Vertical"]))
        for part in [en.strings("nav.skin"), "Layout", "Horizontal", "Vertical"] { TestKit.expect(en.line(item).contains(part), part) }
        TestKit.expect(!en.line(item).contains("{") && !en.line(item).contains("::"), en.line(item))
        TestKit.expectEqual(McpText.clean(" 排列： "), "排列")
        TestKit.expectEqual(McpText.clean("a:b"), "a:b")
        TestKit.expectEqual(en.pageName("later"), "later", "a page of a newer version")
        // The times.
        TestKit.expectEqual(en.when("2026-12-22 14:02:31"), en.strings.format("playground.mcp.today", ["14:02"]))
        TestKit.expectEqual(zh.when("2026-12-21 08:00:00"), zh.strings.format("playground.mcp.yesterday", ["08:00"]))
        TestKit.expectEqual(en.when("2026-12-09 08:05:00"), "Dec 9 08:05")
        TestKit.expectEqual(zh.when("2026-12-09 08:05:00"), "12月9日 08:05")
        TestKit.expectEqual(en.when("2025-12-09 08:05:00"), "Dec 9, 2025 08:05")
        TestKit.expectEqual(zh.when("2025-12-09 08:05:00"), "2025年12月9日 08:05")
        for odd in ["", "soon", "2026-13-40 14:02:31", "2026-12-22", "2026-12-22 xx"] { TestKit.expectEqual(en.when(odd), odd) }
        // Under a change, and the last connection.
        var change = McpChange(time: "2026-12-09 08:05:00", client: "claude-ai", method: "use_skin", items: [])
        TestKit.expectEqual(en.under(change), "claude-ai · Dec 9 08:05")
        change.client = ""
        TestKit.expectEqual(en.under(change), "Dec 9 08:05")
        TestKit.expectEqual(en.connection(McpConnection(time: "2026-12-09 08:05:00", client: "claude-ai")),
                            en.strings.format("playground.mcp.last_connection", ["claude-ai", "Dec 9 08:05"]))
        TestKit.expectEqual(en.connection(McpConnection(time: "2026-12-09 08:05:00", client: "")),
                            en.strings.format("playground.mcp.last_connection_unnamed", ["Dec 9 08:05"]))
    }

    TestKit.test("playground: what an AI app is given to connect with") {
        let app = URL(fileURLWithPath: "/Users/a/Library/Input Methods/Zhiyi.app")
        let path = McpProgram.path(inInputMethodAt: app)
        TestKit.expectEqual(path, "/Users/a/Library/Input Methods/Zhiyi.app/Contents/Helpers/zhiyi-mcp")
        TestKit.expect(McpProgram.samplePath.hasSuffix("/Contents/Helpers/zhiyi-mcp"))
        TestKit.expectEqual(McpProgram.json(path), """
            {
              "mcpServers": {
                "zhiyi": {
                  "type": "stdio",
                  "command": "/Users/a/Library/Input Methods/Zhiyi.app/Contents/Helpers/zhiyi-mcp",
                  "args": []
                }
              }
            }
            """)
        // A name with a quote is still JSON of the same path.
        let odd = "/Users/a \"b\" 知/zhiyi-mcp"
        let read = try? JSONSerialization.jsonObject(with: Data(McpProgram.json(odd).utf8)) as? [String: [String: [String: Any]]]
        TestKit.expectEqual(read?["mcpServers"]?["zhiyi"]?["command"] as? String, odd)
    }

    TestKit.test("playground: every text is there in each language, and fits macOS") {
        for language in ["zh-CN", "zh-TW", "en-US"] {
            let strings = PlaygroundTest.text(language).strings
            for method in ConfigSchema.mcpMethods {
                for key in [method.titleKey, method.descKey] { TestKit.expect(strings.resolution(of: key).layer != nil, "\(language) \(key)") }
            }
            for tab in PlaygroundController.Tab.allCases { TestKit.expect(strings.resolution(of: tab.titleKey).layer != nil, tab.titleKey) }
            TestKit.expect(strings("playground.mcp.change_privacy_desc").contains("Mac"), language)
            TestKit.expect(!strings("playground.mcp.change_keys_desc").contains("Caps"), language)
        }
        // What the page says is sent, word for word where it matters: the typed text is not.
        TestKit.expect(PlaygroundTest.text("en-US").strings("playground.mcp.sent").contains("does not give it what you type"))
        TestKit.expect(PlaygroundTest.text("zh-CN").strings("playground.mcp.sent").contains("不会通过 MCP 给它你打的字"))
        // It is always on the page, not only while the switch is on.
        let page = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/PlaygroundPage.swift")
        TestKit.expect(page.contains(#"HintText(text.tr("playground.mcp.sent"))"#) && !page.contains("if model."))
        let views = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/PlaygroundViews.swift")
        TestKit.expect(views.contains("Toggle(isOn: model.boolBinding(key))") && views.contains(".disabled(!model.isEnabled(key))"))
    }

    TestKit.test("playground: a search result shows the tab its row is in") {
        let (_, playground) = await PlaygroundTest.make()
        TestKit.expectEqual(playground.tab, .methods)
        playground.reveal("mcp-changes")
        TestKit.expectEqual(playground.tab, .changes)
        playground.reveal("mcp-server")
        TestKit.expectEqual(playground.tab, .changes, "a row above the tabs")
        playground.reveal("mcp-methods")
        TestKit.expectEqual(playground.tab, .methods)
    }
}
