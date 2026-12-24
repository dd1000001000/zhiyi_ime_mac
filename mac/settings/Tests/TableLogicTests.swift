// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The tables' panel and import (Core/TableLogic.swift) over a stand-in for zhiyi-table that
// answers as tools/zhiyi_table does, and the client of the helper (Core/TableTool.swift).
// TableToolTests.swift runs the real helper.

import Foundation

/// A stand-in for zhiyi-table: scripted answers by command, every command kept.
actor FakeTableTool: HelperTool {
    private(set) var commands: [[String]] = []
    /// The answer of a command, by its first words ("info zh_hant table:cangjie5", "import").
    private var answers: [String: HelperOutput?] = [:]
    /// Commands (their first word) that take this long before they answer.
    private var delays: [String: UInt64] = [:]

    func delay(_ command: String, milliseconds: UInt64) { delays[command] = milliseconds * 1_000_000 }

    func answer(_ command: String, _ value: JSONValue, status: Int32 = 0) {
        answers[command] = HelperOutput(status: status, output: Data(value.serialized().utf8), message: "")
    }

    func silence(_ command: String) { answers[command] = .some(nil) }

    func run(_ arguments: [String]) async -> HelperOutput? {
        commands.append(arguments)
        if let first = arguments.first, let wait = delays[first] { try? await Task.sleep(nanoseconds: wait) }
        for count in stride(from: min(arguments.count, 3), through: 1, by: -1) {
            if let answer = answers[arguments.prefix(count).joined(separator: " ")] { return answer }
        }
        return HelperOutput(status: 1, output: Data(#"{"ok":false,"error":"bad_request","detail":""}"#.utf8), message: "")
    }
}

/// The helper's options of a table (options_json).
func tableOptionsJSON(maxCodeLen: Int, selectKeys: String = "digits", custom: String = "", shortFirst: Bool = true) -> JSONValue {
    .object(["max_code_len": .int(maxCodeLen), "auto_commit_unique": .bool(false), "commit_on_overflow": .bool(false),
             "commit_before_empty_code": .bool(false), "empty_code": .string("hint"), "select_keys": .string(selectKeys),
             "select_keys_custom": .string(custom), "short_code_first": .bool(shortFirst), "words": .string("words"),
             "code_hint": .bool(false), "pinyin_lookup": .bool(true), "pinyin_lookup_key": .string("`"), "mix_pinyin": .bool(false)])
}

@MainActor
struct TableWindow {
    let f: Fixture
    let input: InputController
    let tool: FakeTableTool
    let tables: TableController

    static func make(initial: JSONValue = ConfigSchema.defaultDocument()) async -> TableWindow {
        let f = await Fixture.make(initial: initial)
        let input = InputController(model: f.model)
        let tool = FakeTableTool()
        await tool.answer("info zh_hant table:cangjie5", .object([
            "ok": .bool(true), "builtin": .bool(true), "missing": .bool(false), "format": .string("rime"), "entries": .int(79262),
            "words": .int(0), "hasRule": .bool(true), "warnings": .array([]), "options": tableOptionsJSON(maxCodeLen: 5)]))
        await tool.answer("reset zh_hant table:cangjie5", .object(["ok": .bool(true), "options": tableOptionsJSON(maxCodeLen: 5)]))
        await tool.answer("info zh_hans wubi", .object(["ok": .bool(true), "builtin": .bool(true), "missing": .bool(false),
                                                         "hasRule": .bool(true), "words": .int(0), "options": .null]))
        return TableWindow(f: f, input: input, tool: tool, tables: TableController(model: f.model, input: input, tool: TableTool(tool: tool)))
    }

    func lastPatch() async -> JSONValue? {
        await f.patches().last.flatMap { try? JSONValue.parse($0) }
    }
}

/// A document with an imported Simplified table "mine" (tick and order as add_table makes them).
func documentWithImportedTable() -> JSONValue {
    var m = InputMethods(config: ConfigSchema.defaultDocument())
    TableController.add(TableTool.Imported(id: "mine", name: "我的码表",
                                           entry: .object(["id": .string("mine"), "name": .string("我的码表"), "lang": .string("zh_hans"),
                                                           "file": .string("tables/mine/source/mine.txt")]),
                                           options: TableTool.options(tableOptionsJSON(maxCodeLen: 3)), entries: 5),
                        language: .hans, to: &m)
    return m.writing(to: ConfigSchema.defaultDocument())
}

@MainActor
func registerTableLogicTests() {
    let cangjie = InputPanel(language: .hant, method: "table:cangjie5")
    let mine = InputPanel(language: .hans, method: "table:mine")

    TestKit.test("tables: a built-in table without settings shows its file's options and keeps them on a change") {
        let w = await TableWindow.make()
        TestKit.expect(!TableController.hasOptions(w.input.state.methods, .hant, "table:cangjie5"), "the settings have none")
        // Before its facts are read: nothing shown, nothing to change (Windows 1.9.0 shows the struct
        // defaults, 4 codes for Cangjie 5, and its first change writes them: not here).
        TestKit.expect(w.tables.waitsForFileOptions(cangjie))
        TestKit.expectEqual(w.tables.value(cangjie, "max_code_len"), nil)
        TestKit.expect(!w.tables.enabled(cangjie, "max_code_len") && !w.tables.enabled(cangjie, "code_hint"))
        TestKit.expect(!w.tables.set(cangjie, "code_hint", .bool(true)), "not written before the file's options are known")
        TestKit.expect(!w.tables.copy(to: cangjie, from: InputPanel(language: .hans, method: "wubi")))
        await w.f.settle()
        TestKit.expectEqual(await w.f.patchCount(), 0, "nothing sent")
        // The helper does not answer: still nothing to change.
        await w.tool.silence("info zh_hant table:cangjie3")
        let cangjie3 = InputPanel(language: .hant, method: "table:cangjie3")
        await w.tables.load(cangjie3)
        TestKit.expect(w.tables.infoFailures[TableController.key(.hant, "table:cangjie3")] != nil)
        TestKit.expect(w.tables.waitsForFileOptions(cangjie3) && !w.tables.enabled(cangjie3, "max_code_len"))
        TestKit.expect(!w.tables.waitsForFileOptions(InputPanel(language: .hans, method: "wubi")), "Wubi 86 has the package's")
        await w.tables.load(cangjie)
        TestKit.expect(!w.tables.waitsForFileOptions(cangjie))
        TestKit.expectEqual(w.tables.infos[TableController.key(.hant, "table:cangjie5")]?.entries, 79262)
        TestKit.expectEqual(w.tables.value(cangjie, "max_code_len"), .int(5), "its file's five codes")
        TestKit.expectEqual(w.tables.value(cangjie, "auto_commit_unique"), .bool(false))
        TestKit.expect(w.tables.set(cangjie, "code_hint", .bool(true)))
        await w.f.settle()
        let options = await w.lastPatch()?.value(at: ["methods", "zh_hant", "table:cangjie5"])
        TestKit.expectEqual(options?.value(at: ["max_code_len"]), .int(5), "written whole, with the file's length")
        TestKit.expectEqual(options?.value(at: ["auto_commit_unique"]), .bool(false))
        TestKit.expectEqual(options?.value(at: ["code_hint"]), .bool(true))
        TestKit.expectEqual(w.tables.value(cangjie, "code_hint"), .bool(true))
    }

    TestKit.test("tables: a built-in table keeps its order of short codes; Wubi 86 its length") {
        let w = await TableWindow.make(initial: documentWithImportedTable())
        await w.tables.load(cangjie)
        TestKit.expect(!w.tables.enabled(cangjie, "short_code_first"))
        TestKit.expect(!w.tables.set(cangjie, "short_code_first", .bool(false)), "a greyed row is not written")
        TestKit.expect(w.tables.enabled(cangjie, "max_code_len"))
        TestKit.expect(!w.tables.enabled(InputPanel(language: .hans, method: "wubi"), "max_code_len"))
        TestKit.expect(w.tables.enabled(mine, "short_code_first"))
        TestKit.expect(w.tables.enabled(mine, "name") && !w.tables.enabled(cangjie, "name"))
        // Copying another table's settings onto Cangjie 5 keeps its own length and order.
        TestKit.expect(w.tables.set(mine, "short_code_first", .bool(false)))
        TestKit.expect(w.tables.copy(to: cangjie, from: mine))
        TestKit.expectEqual(w.tables.value(cangjie, "max_code_len"), .int(5))
        TestKit.expectEqual(w.tables.value(cangjie, "short_code_first"), .bool(true))
    }

    TestKit.test("tables: Restore defaults of a table writes its file's options; of Wubi 86 the package's") {
        let w = await TableWindow.make()
        await w.tables.load(cangjie)
        TestKit.expect(w.tables.set(cangjie, "max_code_len", .int(3)))
        TestKit.expect(w.tables.canReset(cangjie))
        await w.tables.reset(cangjie)
        TestKit.expectEqual(w.tables.notice, nil)
        TestKit.expectEqual(w.tables.value(cangjie, "max_code_len"), .int(5))
        await w.f.settle()
        TestKit.expectEqual(await w.lastPatch()?.value(at: ["methods", "zh_hant", "table:cangjie5", "max_code_len"]), .int(5))
        TestKit.expect(await w.tool.commands.contains(["reset", "zh_hant", "table:cangjie5"]))
        let wubi = InputPanel(language: .hans, method: "wubi")
        TestKit.expect(w.tables.set(wubi, "code_hint", .bool(true)))
        await w.tables.reset(wubi)
        TestKit.expectEqual(w.tables.value(wubi, "code_hint"), .bool(false))
        // Without the helper an imported or built-in table has nothing to go back to.
        let bare = TableController(model: w.f.model, input: w.input, tool: nil)
        TestKit.expect(!bare.canReset(cangjie) && bare.canReset(wubi))
    }

    TestKit.test("tables: an import is previewed, made by the helper and added last in its language, ticked") {
        let w = await TableWindow.make()
        await w.tool.answer("preview", .object([
            "ok": .bool(true), "sha256": .string("abc"),
            "preview": .object(["format": .string("cin"), "encoding": .string("utf-8"), "name": .string("测试码"),
                                "alphabet": .string("ab"), "maxCodeLen": .int(2), "entries": .int(3), "selkey": .string("123"),
                                "extraSelect": .array([.array([.string(";"), .int(2)]), .array([.string("'"), .int(3)])]),
                                "hasRule": .bool(false), "headLines": .array([.string("a\t日")]),
                                "badLines": .object(["count": .int(1), "first": .array([.object(["file": .string("t.cin"),
                                    "line": .int(9), "reason": .string("code_chars")])])]),
                                "unreadableLines": .int(0), "warnings": .array([.object(["code": .string("lowered_codes"), "count": .int(4)])]),
                                "scriptGuess": .object(["lang": .string("zh_hant"), "percent": .int(80)])])]))
        await w.tool.answer("import", .object([
            "ok": .bool(true), "options": tableOptionsJSON(maxCodeLen: 2, selectKeys: "custom", custom: "123"),
            "table": .object(["id": .string("t"), "name": .string("测试码"), "lang": .string("zh_hans"),
                              "file": .string("tables/t/source/t.cin"), "entries": .int(3), "sha256": .string("abc")])]))
        w.tables.startImport(.hans)
        TestKit.expectEqual(w.tables.importDraft?.language, .hans)
        await w.tables.pick(URL(fileURLWithPath: "/tmp/t.cin"))
        let preview = w.tables.importDraft?.preview
        TestKit.expectEqual(preview?.format, "cin")
        TestKit.expectEqual(preview?.skipped.badCount, 1)
        TestKit.expectEqual(preview?.skipped.badLines.first?.line, 9)
        TestKit.expectEqual(preview?.scriptLanguage, "zh_hant")
        TestKit.expectEqual(preview?.skipped.warnings, [TableSkipped.Warning(code: "lowered_codes", count: 4)])
        // [[key, candidate], ...] shown as input_tables.js does: k[0] + " → " + k[1].
        TestKit.expectEqual(preview?.extraSelect, ["; \u{2192} 2", "' \u{2192} 3"])
        await w.tables.confirmImport(defaultName: "导入的码表 {0}")
        TestKit.expectEqual(w.tables.importDraft, nil, "the sheet closes")
        let made = await w.tool.commands.last
        TestKit.expectEqual(made, ["import", "/tmp/t.cin", "--lang", "zh_hans", "--name", "", "--default-name", "导入的码表 {0}",
                                   "--number", "1", "--taken", "", "--sha256", "abc"])
        let state = w.input.state
        TestKit.expectEqual(state.methods.hans.order.last, "table:t")
        TestKit.expect(state.methods.hans.methods.contains("table:t"), "ticked")
        TestKit.expectEqual(TableController.entry(state, .hans, "table:t")?.value(at: ["file"]), .string("tables/t/source/t.cin"))
        TestKit.expectEqual(w.tables.value(InputPanel(language: .hans, method: "table:t"), "max_code_len"), .int(2))
        TestKit.expectEqual(w.input.open, InputPanel(language: .hans, method: "table:t"), "its panel opens")
        TestKit.expectEqual(w.tables.notice, .filled("tables.imported", [.literal("测试码"), .key("input.lang_zh_hans")]))
        let patch = await w.lastPatch()
        TestKit.expectEqual(patch?.value(at: ["shape_tables"])?.arrayValue?.count, 1)
        TestKit.expectEqual(patch?.value(at: ["methods", "zh_hans", "table:t", "select_keys"]), .string("custom"))
        // The entry as shape_tables_json writes it: every member, "entries" too.
        TestKit.expectEqual(patch?.value(at: ["shape_tables"])?.arrayValue?.first, .object([
            "id": .string("t"), "name": .string("测试码"), "lang": .string("zh_hans"), "file": .string("tables/t/source/t.cin"),
            "schema": .string(""), "entries": .int(3), "sha256": .string("abc")]))
    }

    TestKit.test("tables: an import that is not saved, or closed meanwhile, leaves no files behind") {
        let w = await TableWindow.make()
        await w.tool.answer("preview", .object(["ok": .bool(true), "sha256": .string("s"), "preview": .object(["format": .string("plain")])]))
        await w.tool.answer("import", .object([
            "ok": .bool(true), "options": tableOptionsJSON(maxCodeLen: 4),
            "table": .object(["id": .string("u"), "name": .string("U"), "lang": .string("zh_hans"), "file": .string("tables/u/source/u.txt")])]))
        await w.tool.answer("discard", .object(["ok": .bool(true), "filesRemoved": .bool(true)]))
        await w.f.backend.failNextPatches([.serverUnavailable])
        w.tables.startImport(.hans)
        await w.tables.pick(URL(fileURLWithPath: "/tmp/u.txt"))
        await w.tables.confirmImport(defaultName: "{0}")
        TestKit.expectEqual(w.tables.importDraft?.failure, .key("tables.err_apply_failed"))
        TestKit.expectEqual(w.tables.importDraft?.running, false, "it can be tried again")
        TestKit.expect(await w.tool.commands.contains(["discard", "u"]), "the copy is removed for good")
        TestKit.expect(!TableController.isImported(w.input.state, .hans, "table:u"))

        // The settings went away while the helper made it (writeInput refuses): removed for good too.
        let gone = await TableWindow.make()
        await gone.tool.answer("preview", .object(["ok": .bool(true), "sha256": .string("s"), "preview": .object(["format": .string("plain")])]))
        await gone.tool.answer("import", .object([
            "ok": .bool(true), "options": tableOptionsJSON(maxCodeLen: 4),
            "table": .object(["id": .string("v"), "name": .string("V"), "lang": .string("zh_hans"), "file": .string("tables/v/source/v.txt")])]))
        await gone.tool.answer("discard", .object(["ok": .bool(true), "filesRemoved": .bool(true)]))
        await gone.tool.delay("import", milliseconds: 300)
        gone.tables.startImport(.hans)
        await gone.tables.pick(URL(fileURLWithPath: "/tmp/v.txt"))
        let running = Task { @MainActor in await gone.tables.confirmImport(defaultName: "{0}") }
        try? await Task.sleep(nanoseconds: 50_000_000)
        await gone.f.backend.failLoad(.serverUnavailable)
        await gone.f.model.load()
        TestKit.expect(gone.f.model.loadState != .ready, "the settings are not loaded now")
        await running.value
        TestKit.expectEqual(gone.tables.importDraft?.failure, .key("tables.err_apply_failed"))
        TestKit.expect(await gone.tool.commands.contains(["discard", "v"]), "the table made is removed for good")

        // A preview that is no table: its reason, and no import.
        await w.tool.answer("preview", .object(["ok": .bool(true), "preview": .object(["error": .object(["code": .string("pinyin")])])]))
        await w.tables.pick(URL(fileURLWithPath: "/tmp/p.txt"))
        TestKit.expectEqual(w.tables.importDraft?.failure, .key("tables.err_pinyin"))
        TestKit.expectEqual(w.tables.importDraft?.preview, nil)
        w.tables.cancelImport()
        TestKit.expectEqual(w.tables.importDraft, nil)
    }

    TestKit.test("tables: importing again follows the file's longest code and says what was left out (Windows 1.9.3)") {
        func answer(_ length: Int, old: Int, skipped: JSONValue = .object([:])) -> JSONValue {
            .object(["ok": .bool(true), "options": tableOptionsJSON(maxCodeLen: length), "oldMaxCodeLen": .int(old), "skipped": skipped,
                     "table": .object(["id": .string("mine"), "name": .string("我的码表"), "lang": .string("zh_hans"),
                                       "file": .string("tables/mine/source/new.txt"), "entries": .int(9), "sha256": .string("n")])])
        }
        let done = LocalText.filled("tables.reimported", [.filled("tables.entries", [.literal("9")])])
        let file = URL(fileURLWithPath: "/tmp/new.txt")
        // The setting is the old file's: it follows the new one, nothing else to say.
        let w = await TableWindow.make(initial: documentWithImportedTable())
        await w.tool.answer("reimport", answer(5, old: 3))
        await w.tables.reimport(mine, file: file)
        TestKit.expectEqual(w.tables.notice, done)
        TestKit.expectEqual(w.tables.value(mine, "max_code_len"), .int(5))
        TestKit.expectEqual(TableController.entry(w.input.state, .hans, "table:mine")?.value(at: ["file"]), .string("tables/mine/source/new.txt"))
        TestKit.expectEqual(await w.lastPatch()?.value(at: ["methods", "zh_hans", "table:mine", "max_code_len"]), .int(5))
        // Changed by the user: it stays, and the longer codes are said first, then what was left out.
        TestKit.expect(w.tables.set(mine, "max_code_len", .int(4)))
        let left = JSONValue.object([
            "badLines": .object(["count": .int(7), "first": .array([
                .object(["file": .string("new.txt"), "line": .int(2), "reason": .string("shift")]),
                .object(["file": .string("new.txt"), "line": .int(9), "reason": .string("columns")])])]),
            "unreadableLines": .int(1),
            "warnings": .array([.object(["code": .string("command_rows"), "count": .int(3)])])])
        await w.tool.answer("reimport", answer(6, old: 5, skipped: left))
        await w.tables.reimport(mine, file: file)
        TestKit.expectEqual(w.tables.value(mine, "max_code_len"), .int(4))
        let strings = UIStrings.load(language: "en-US", from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
        let bad = "line 2 (" + strings("tables.bad_shift") + "), line 9 (" + strings("tables.bad_columns") + ")"
        TestKit.expectEqual(w.tables.notice?.resolve(strings), [
            done.resolve(strings), strings.format("tables.reimported_longer", ["6", "4"]), strings.format("tables.pv_bad", ["7", bad]),
            strings.format("tables.pv_unreadable", ["1"]), strings.format("tables.warn_command_rows", ["3"])].joined(separator: "\n"))
        // Refused: the reason and the lines, in the words of a file that was not taken.
        await w.tool.answer("reimport", .object(["ok": .bool(false), "error": .string("too_many_bad_lines"), "detail": .string(""),
                                                 "skipped": left]), status: 1)
        let sent = await w.f.patchCount()
        await w.tables.reimport(mine, file: file)
        let refused = w.tables.notice?.resolve(strings) ?? ""
        TestKit.expect(refused.hasPrefix(strings("tables.err_too_many_bad_lines") + "\n" + strings.format("tables.pv_bad_refused", ["7", bad])), refused)
        TestKit.expectEqual(await w.f.patchCount(), sent, "the settings stay")
        // The import sheet shows them too, until another file is picked.
        var preview = left.objectValue ?? [:]
        preview["error"] = .object(["code": .string("too_many_bad_lines"), "detail": .string("")])
        await w.tool.answer("preview", .object(["ok": .bool(true), "preview": .object(preview)]))
        w.tables.startImport(.hans)
        await w.tables.pick(file)
        TestKit.expectEqual(w.tables.importDraft?.failure, .key("tables.err_too_many_bad_lines"))
        TestKit.expectEqual(w.tables.importDraft?.failureNotes.count, 3)
        await w.tool.answer("preview", .object(["ok": .bool(true), "preview": .object(["error": .object(["code": .string("read")])])]))
        await w.tables.pick(file)
        TestKit.expectEqual(w.tables.importDraft?.failureNotes, [])
    }

    TestKit.test("tables: every format, bad line and warning the reader names has its text") {
        let reader = readText(TestKit.repositoryRoot + "/engine/src/table_source.cc")
        let helper = readText(TestKit.repositoryRoot + "/tools/zhiyi_table/table_tool.cc")
        let strings = UIStrings.load(language: "en-US", from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
        let views = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/TableViews.swift")
        let formats = allMatches(#"case TableFormat::k[A-Za-z]+: return "([a-z]+)";"#, in: reader).map { $0[1] }
        TestKit.expectEqual(formats.count, 7)
        for format in formats { TestKit.expect(views.contains("\"\(format)\": \"tables.format_\(format)\""), "TableViews.swift: \(format)") }
        let warnings = allMatches(#"warn\("([a-z_]+)","#, in: helper).map { $0[1] }
        TestKit.expectEqual(warnings.count, 9)
        for code in warnings { TestKit.expect(strings("tables.warn_" + code) != "tables.warn_" + code, code) }
        for reason in ["columns", "code_chars", "code_length", "text", "unreadable", "case", "selkey", "shift"] {
            TestKit.expect(strings("tables.bad_" + reason) != "tables.bad_" + reason && reader.contains("\"\(reason)\""), reason)
        }
    }

    TestKit.test("tables: delete takes the table out of the settings first, then its files to the Trash") {
        var initial = documentWithImportedTable()
        initial = initial.setting(["engine", "input_style"], to: .string("table:mine"))
        let w = await TableWindow.make(initial: initial)
        await w.tool.answer("delete", .object(["ok": .bool(true), "filesRemoved": .bool(false)]))
        w.input.show(mine)
        TestKit.expectEqual(w.input.open, mine)
        await w.tables.delete(mine)
        let state = w.input.state
        TestKit.expect(!state.methods.hans.order.contains("table:mine") && state.methods.shapeTables.isEmpty)
        // 1.9.0 (Windows normalize): Simplified's table style goes back to Wubi 86, which is ticked.
        TestKit.expectEqual(state.hansStyle, "wubi", "the method in use goes back to Wubi 86")
        TestKit.expectEqual(await w.tool.commands.last, ["delete", "mine"])
        TestKit.expectEqual(w.tables.notice, .filled("tables.deleted_files_left", [.literal("我的码表")]))
        TestKit.expectEqual(w.input.open, nil, "its panel closes")
        // Its options leave the user's file too (tables_service.cc config_patch writes null for them).
        let sent = await w.lastPatch()
        TestKit.expectEqual(sent?.value(at: ["methods", "zh_hans", "table:mine"]), .null)
        TestKit.expect(sent?.value(at: ["methods", "zh_hans", "full"])?.isObject == true, "the rest whole")
        TestKit.expectEqual(MergePatch.apply(sent ?? .null, to: initial).value(at: ["methods", "zh_hans", "table:mine"]), nil)
        // The settings refused: the files stay.
        let v = await TableWindow.make(initial: documentWithImportedTable())
        await v.f.backend.failNextPatches([.serverUnavailable])
        await v.tables.delete(mine)
        TestKit.expectEqual(v.tables.notice, .key("tables.err_apply_failed"))
        let deleted = await v.tool.commands.contains { $0.first == "delete" }
        TestKit.expect(!deleted, "no file is touched")
    }

    TestKit.test("tables: deleting Simplified's table in use goes back to Wubi 86, still a table") {
        // As Windows: hans_table_style back to "wubi" (input_methods.cc normalize), the table mode
        // stays; only when Wubi 86 is not ticked the first ticked method is used.
        var initial = documentWithImportedTable()
        initial = initial.setting(["engine", "input_style"], to: .string("table:mine"))
        let w = await TableWindow.make(initial: initial)
        await w.tool.answer("delete", .object(["ok": .bool(true), "filesRemoved": .bool(true)]))
        await w.tables.delete(mine)
        TestKit.expectEqual(w.input.state.hansStyle, "wubi")
        await w.f.settle()
        TestKit.expectEqual(w.f.model.document.value(at: ["engine", "input_style"]), .string("wubi"))
        // Wubi 86 not ticked: the first ticked one.
        var m = InputMethods(config: documentWithImportedTable())
        m.hans.methods = ["shuangpin", "table:mine"]
        var noWubi = m.writing(to: ConfigSchema.defaultDocument())
        noWubi = noWubi.setting(["engine", "input_style"], to: .string("table:mine"))
        let v = await TableWindow.make(initial: noWubi)
        await v.tool.answer("delete", .object(["ok": .bool(true), "filesRemoved": .bool(true)]))
        await v.tables.delete(mine)
        TestKit.expectEqual(v.input.state.hansStyle, "shuangpin")
        // The same rule without the window.
        var state = InputState(document: initial)
        TableController.remove("mine", language: .hans, from: &state)
        TestKit.expectEqual(state.hansStyle, "wubi")
        // Another method in use stays.
        var other = InputState(document: documentWithImportedTable().setting(["engine", "input_style"], to: .string("full")))
        TableController.remove("mine", language: .hans, from: &other)
        TestKit.expectEqual(other.hansStyle, "full")
    }

    TestKit.test("tables: an import whose sheet was closed never writes into the settings or a later sheet") {
        let w = await TableWindow.make()
        await w.tool.answer("preview", .object(["ok": .bool(true), "sha256": .string("s"), "preview": .object(["format": .string("plain")])]))
        await w.tool.answer("import", .object([
            "ok": .bool(true), "options": tableOptionsJSON(maxCodeLen: 4),
            "table": .object(["id": .string("late"), "name": .string("Late"), "lang": .string("zh_hans"),
                              "file": .string("tables/late/source/late.txt"), "entries": .int(2)])]))
        await w.tool.answer("discard", .object(["ok": .bool(true), "filesRemoved": .bool(true)]))
        w.tables.startImport(.hans)
        await w.tables.pick(URL(fileURLWithPath: "/tmp/late.txt"))
        await w.tool.delay("import", milliseconds: 300)
        let running = Task { await w.tables.confirmImport(defaultName: "{0}") }
        while w.tables.importDraft?.running != true { await Task.yield() }
        w.tables.cancelImport()
        // A new sheet waits until the old import is done.
        w.tables.startImport(.hans)
        TestKit.expectEqual(w.tables.importDraft, nil, "no new sheet while the old import runs")
        await running.value
        TestKit.expect(!TableController.isImported(w.input.state, .hans, "table:late"), "not added")
        TestKit.expect(await w.tool.commands.contains(["discard", "late"]), "its copy removed")
        await w.f.settle()
        TestKit.expectEqual(await w.f.patchCount(), 0, "nothing sent")
        // An old preview does not land in a newer sheet either.
        await w.tool.delay("preview", milliseconds: 300)
        w.tables.startImport(.hans)
        let first = w.tables.importDraft?.serial
        let picking = Task { await w.tables.pick(URL(fileURLWithPath: "/tmp/old.txt")) }
        while w.tables.importDraft?.running != true { await Task.yield() }
        w.tables.cancelImport()
        w.tables.startImport(.hant)
        TestKit.expect(w.tables.importDraft?.serial != first, "a new sheet")
        await picking.value
        TestKit.expectEqual(w.tables.importDraft?.preview, nil, "the old file's preview is not this sheet's")
        TestKit.expectEqual(w.tables.importDraft?.file, nil)
        TestKit.expectEqual(w.tables.importDraft?.language, .hant)
    }

    TestKit.test("tables: rename, words, export and the helper's refusals") {
        let w = await TableWindow.make(initial: documentWithImportedTable())
        TestKit.expect(w.tables.set(mine, "name", .string("新名字")))
        TestKit.expectEqual(InputRules.importedName(w.input.state.methods, .hans, "table:mine"), "新名字")
        TestKit.expect(!w.tables.set(mine, "name", .string("")), "an empty name is refused")
        await w.tool.answer("words", .object(["ok": .bool(true), "words": .array([.object(["code": .string("ab"), "text": .string("日月")])])]))
        await w.tool.answer("add-word", .object(["ok": .bool(true)]))
        await w.tables.loadWords(mine)
        TestKit.expectEqual(w.tables.words[TableController.key(.hans, "table:mine")], [TableWord(code: "ab", text: "日月")])
        TestKit.expectEqual(await w.tables.addWord(mine, text: "日月", code: ""), nil)
        TestKit.expectEqual(await w.tool.commands.last, ["words", "zh_hans", "table:mine"])
        TestKit.expect(await w.tool.commands.contains(["add-word", "zh_hans", "table:mine", "--", "日月"]), "no code: the rule's")
        // A word that starts with "--" is a word ("--" ends the options).
        TestKit.expectEqual(await w.tables.addWord(mine, text: "--日", code: "ab"), nil)
        TestKit.expect(await w.tool.commands.contains(["add-word", "zh_hans", "table:mine", "--code", "ab", "--", "--日"]))
        await w.tool.answer("delete-word", .object(["ok": .bool(true)]))
        await w.tables.deleteWord(mine, TableWord(code: "ab", text: "--日"))
        TestKit.expect(await w.tool.commands.contains(["delete-word", "zh_hans", "table:mine", "--", "--日", "ab"]))
        _ = await w.tables.ruleCode(mine, text: "--x")
        TestKit.expect(await w.tool.commands.contains(["word-code", "zh_hans", "table:mine", "--", "--x"]))
        await w.tool.answer("add-word", .object(["ok": .bool(false), "error": .string("no_rule")]), status: 1)
        TestKit.expectEqual(await w.tables.addWord(mine, text: "日月", code: ""), .key("tables.err_no_rule"))
        await w.tool.silence("word-code")
        TestKit.expectEqual(await w.tables.ruleCode(mine, text: "日"), "")
        TestKit.expectEqual(w.tables.exportName(mine, original: true), "mine.txt")
        TestKit.expectEqual(w.tables.exportName(mine, original: false), "mine.tsv")
        TestKit.expectEqual(w.tables.exportName(InputPanel(language: .hans, method: "wubi"), original: false), "wubi86.tsv")
        await w.tables.export(mine, original: false, to: URL(fileURLWithPath: "/tmp/x.tsv"))
        TestKit.expectEqual(w.tables.notice, .key("tables.err_bad_request"), "the stand-in refuses what it was not told")
        // The client's reading of the helper's answers.
        let client = TableTool(tool: w.tool)
        await w.tool.silence("info")
        if case .failure(let error) = await client.call(["info", "zh_hans", "table:gone"]) {
            TestKit.expectEqual(error, .noAnswer)
            TestKit.expectEqual(error.text, .key("mac.tables.err_no_tool"))
        } else {
            TestKit.fail("no answer is a failure")
        }
        TestKit.expectEqual(TableToolError(code: "changed").text, .key("mac.tables.err_changed"))
        TestKit.expectEqual(TableToolError(code: "weird").text, .filled("mac.tables.err_other", [.literal("weird")]))
    }

    TestKit.test("tables: the import flow ignores a second pick or confirm while one runs") {
        let w = await TableWindow.make()
        TestKit.expect(w.tables.importDraft == nil)
        await w.tables.confirmImport(defaultName: "{0}")
        TestKit.expectEqual(await w.tool.commands.count, 0, "nothing without a draft")
        w.tables.startImport(.english)
        TestKit.expectEqual(w.tables.importDraft, nil, "English has no tables")
        let bare = TableController(model: w.f.model, input: w.input, tool: nil)
        bare.startImport(.hans)
        TestKit.expectEqual(bare.importDraft, nil, "no helper, no import")
    }

    TestKit.test("views: the table panel, its import sheet and their wiring") {
        @MainActor func source(_ name: String) -> String { readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/" + name) }
        let panels = source("InputPanels.swift")
        TestKit.expect(panels.contains("case .table?: TablePanel(panel: panel)"))
        TestKit.expect(!panels.contains("mac.input.tables_later"), "no placeholder is left")
        TestKit.expect(panels.contains("TableImportLink(language: language)"))
        TestKit.expect(panels.contains("isTable ? tables.copy(to: panel, from: source) : input.copy(to: panel, from: source)"))
        TestKit.expect(panels.contains("await tables.reset(panel)"))
        TestKit.expect(source("InputPage.swift").contains(".modifier(TableImportDialogs())"))
        TestKit.expect(source("RootView.swift").contains(".environmentObject(files.tables)"))
        TestKit.expect(source("SettingsApp.swift").contains("ProcessHelperTool.table(inputMethod: $0.url)"))
        let views = source("TableViews.swift")
        for wanted in [
            #"panel.allowsOtherFileTypes = true"#,
            #"Task { await tables.confirmImport(defaultName: name) }"#,
            #"Button(text.tr("button.cancel"), role: .cancel) { tables.cancelImport() }"#,
            #"Button(text.tr("tables.delete_ok"), role: .destructive) { Task { await tables.delete(panel) } }"#,
            #"Task { await tables.reimport(panel, file: url) }"#,
            #"Task { await tables.export(panel, original: original, to: url) }"#,
            #".disabled(!tables.enabled(panel, "short_code_first"))"#,
            #".disabled(!tables.enabled(panel, "max_code_len"))"#,
            #"Task { await tables.deleteWord(panel, word) }"#,
        ] {
            TestKit.expect(views.contains(wanted), "TableViews.swift: \(wanted)")
        }
        // Every row of the panel has the anchor a search result names.
        for (anchor, place) in InputPlaces.places where place == .table {
            TestKit.expect(views.contains(#".searchAnchor(""# + anchor + #"")"#), "the anchor \(anchor)")
        }
        for word in ["FileManager", "Process(", "setPunctuationKeys"] {
            TestKit.expect(!views.contains(word), "TableViews.swift uses \(word)")
        }
    }
}
