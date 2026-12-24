// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Managing and importing scheme packs (Core/SchemeLogic.swift) over FakeSchemeTool and
// FakeBackend: the list and its texts, importing, replacing, exporting, checking, viewing and
// deleting, and what is saved around them. The tool's own side is tested in C++
// (mac/core/tests/schemes).

import Foundation

@MainActor
private final class SchemeBench {
    let fixture: Fixture
    let tool: FakeSchemeTool
    let data = PackFolder()
    let staging: StagingArea
    let catalog: SchemeCatalog
    let schemes: SchemeController
    var opened: [String] = []

    var model: ConfigModel { fixture.model }

    private init(fixture: Fixture, tool: FakeSchemeTool, withTool: Bool) {
        self.fixture = fixture
        self.tool = tool
        staging = StagingArea(root: makeTemporaryDirectory("schemestaging").appendingPathComponent("staging"))
        catalog = SchemeCatalog(locator: data, builtInAuxFolder: nil, tool: withTool ? tool : nil, openFolder: { _ in false })
        var record: (@MainActor (URL) -> Bool)?
        schemes = SchemeController(model: fixture.model, catalog: catalog, tool: withTool ? tool : nil, staging: staging,
                                   openFolder: { record?($0) ?? false })
        record = { [unowned self] url in
            opened.append(url.path)
            return true
        }
    }

    static func make(_ packs: [FakeSchemeTool.Pack] = [], settings: [String: JSONValue] = [:],
                     withTool: Bool = true) async -> SchemeBench {
        var initial = ConfigSchema.defaultDocument()
        for (key, value) in settings { initial = initial.setting(ConfigKey(key).path, to: value) }
        let bench = SchemeBench(fixture: await Fixture.make(initial: initial), tool: FakeSchemeTool(packs: packs),
                                withTool: withTool)
        await bench.catalog.load()
        return bench
    }

    /// The commands that change or read a pack (`list` aside).
    func commands() async -> [[String]] { await tool.commands.filter { $0[0] != "list" } }
    func verbs() async -> [String] { await commands().map { $0[0] } }

    func sent() async -> [String] {
        await fixture.settle()
        return await fixture.patches()
    }

    /// A zip as the file panel gives one; the fake takes the id from its name.
    func zip(_ name: String) -> URL { file(name + ".zip", "PK") }

    /// Any file as the file panel gives one (a table: .txt, .csv, ...).
    func file(_ name: String, _ content: String = "张=gc\n") -> URL {
        let url = makeTemporaryDirectory("picked").appendingPathComponent(name)
        writeFile(content, to: url)
        return url
    }
}

private func pack(_ id: String, _ kind: SchemeKind = .shuangpin, state: String = "ok", warnings: Int = 0,
                  error: String = "") -> FakeSchemeTool.Pack {
    FakeSchemeTool.Pack(kind: kind, id: id, name: "方案 " + id, englishName: "Scheme " + id, state: state,
                        warnings: warnings, error: error)
}

@MainActor
func registerSchemeManagerTests() {
    func strings(_ language: String) -> UIStrings {
        UIStrings.load(language: language, from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
    }

    TestKit.test("scheme manager: the rows, their states and the box under them") {
        var moqi = pack("moqi", state: "warnings", warnings: 2)
        moqi.version = "1.2"
        moqi.author = "某人\n第二行"
        moqi.license = "MIT"
        moqi.format = "Rime"
        let bench = await SchemeBench.make([moqi, pack("broken", state: "failed", error: "scheme.err_zip: bad entry")],
                                           settings: ["engine.shuangpin_scheme": .string("custom:moqi")])
        await bench.schemes.open(.shuangpin).value
        TestKit.expect(bench.schemes.managing)
        let english = strings("en-US")
        let rows = bench.schemes.rows(english)
        TestKit.expectEqual(rows.count, SchemeKind.shuangpin.builtIn.count + 2)
        TestKit.expectEqual(rows.filter(\.inUse).map(\.id), ["custom:moqi"])
        let row = rows.first { $0.id == "custom:moqi" }!
        TestKit.expectEqual(row.name, "Scheme moqi")
        TestKit.expectEqual(row.source, "Imported (Rime)")
        TestKit.expectEqual(row.facts, "Version 1.2 · Author 某人 第二行 · License MIT", "kept to one line")
        TestKit.expectEqual(row.state, "Warnings: 2")
        TestKit.expectEqual(row.tone, .warning)
        let broken = rows.first { $0.id == "custom:broken" }!
        TestKit.expectEqual(broken.tone, .error)
        TestKit.expect(broken.state.hasPrefix("Cannot be used: The zip file has a problem: bad entry"), broken.state)
        TestKit.expectEqual(bench.schemes.rows(strings("zh-CN")).first { $0.id == "custom:moqi" }?.name, "方案 moqi")
        TestKit.expectEqual(bench.schemes.chosen?.ref, "custom:moqi", "the one in use")
        TestKit.expect(bench.schemes.details(english).text.hasPrefix("Scheme moqi  (custom:moqi)\nWarnings: 2"))
        bench.schemes.select("xiaohe_shuangpin")
        TestKit.expect(bench.schemes.details(english).text.contains(english("scheme.builtin_note")))
        // The pickers offer what can be used.
        TestKit.expectEqual(bench.catalog.found?.listed?.imported(.shuangpin).map(\.id), ["moqi"])
        TestKit.expect(bench.catalog.choices(.shuangpin, configured: "custom:moqi", language: "en-US")
            .contains { $0.value == "custom:moqi" })
        TestKit.expect(!bench.catalog.choices(.shuangpin, configured: "custom:moqi", language: "en-US")
            .contains { $0.value == "custom:broken" })
        bench.schemes.show(tab: .aux)
        TestKit.expectEqual(bench.schemes.rows(english).first { $0.id == "user" }?.state, english("scheme.state_no_user_table"))
        bench.schemes.openChosenFolder()
        TestKit.expectEqual(bench.opened, ["/fake/aux/components"])
    }

    TestKit.test("scheme manager: an import chooses the scheme, and asks when the id is taken") {
        let bench = await SchemeBench.make()
        let english = strings("en-US")
        await bench.schemes.importPack(bench.zip("moqi"))
        TestKit.expectEqual(bench.model.string("engine.shuangpin_scheme"), "custom:moqi")
        TestKit.expect(bench.schemes.message?.resolve(english).hasPrefix("Scheme \"moqi\" imported") == true)
        let patches = await bench.sent()
        TestKit.expectEqual(patches, [#"{"engine":{"shuangpin_scheme":"custom:moqi"}}"#])
        let first = await bench.commands()
        TestKit.expect(first.first?[1].hasSuffix("/moqi.zip") == true && first.first?[1].contains("staging") == true,
                       "the tool reads a copy: \(first)")

        bench.schemes.message = nil
        await bench.schemes.importPack(bench.zip("moqi"))
        TestKit.expectEqual(bench.schemes.question?.kind, .exists)
        TestKit.expect(bench.schemes.question?.text.resolve(english).contains("moqi-2") == true)
        await bench.schemes.answerExists(nil)?.value
        TestKit.expect(bench.schemes.question == nil && bench.schemes.message == nil)
        TestKit.expectEqual(bench.catalog.found?.listed?.imported(.shuangpin).count, 1)

        await bench.schemes.importPack(bench.zip("moqi"))
        await bench.schemes.answerExists("--rename")?.value
        TestKit.expectEqual(bench.model.string("engine.shuangpin_scheme"), "custom:moqi-2")

        // Replacing the one in use has the input method read it again.
        await bench.schemes.importPack(bench.zip("moqi-2"))
        await bench.schemes.answerExists("--replace")?.value
        let after = await bench.sent()
        TestKit.expectEqual(after.last, "{}")
        let modes = await bench.commands().map { $0.count > 2 ? $0[2] : "" }
        TestKit.expectEqual(modes, ["", "", "", "--rename", "", "--replace"])

        // An aux-code pack goes to the aux picker.
        await bench.schemes.importPack(bench.zip("auxone"))
        TestKit.expectEqual(bench.model.string("advanced.aux_code_scheme"), "custom:auxone")
    }

    TestKit.test("scheme manager: a pack goes to the setting of its own kind, whichever button imported it") {
        // web_api_lists.cc choose_scheme.
        let bench = await SchemeBench.make()
        let input = InputController(model: bench.model)
        bench.schemes.input = input
        let english = strings("en-US")
        let shuangpin = "methods.zh_hans.shuangpin.shuangpin_scheme"
        let aux = "methods.zh_hans.shuangpin.aux_code_scheme", fullAux = "methods.zh_hans.full.aux_code_scheme"
        let builtIn = JSONValue.string("components")
        TestKit.expect(input.value(aux) == builtIn && input.value(fullAux) == builtIn)
        @MainActor func run(_ name: String, beside path: String) async -> String {
            bench.schemes.importPath = path
            await bench.schemes.importPack(bench.zip(name))
            return bench.schemes.message?.resolve(english) ?? ""
        }
        // An aux-code pack beside the shuangpin scheme while shuangpin's aux codes are off: imported,
        // not chosen, and it says so. The shuangpin scheme never takes it.
        let before = input.value(shuangpin)
        var said = await run("auxone", beside: shuangpin)
        TestKit.expectEqual(said, english.format("scheme.import_done_off", ["auxone"]))
        TestKit.expectEqual(input.value(shuangpin), before)
        TestKit.expect(input.value(aux) == builtIn && input.value(fullAux) == builtIn)
        // With them on: that method's aux codes.
        TestKit.expect(input.set("methods.zh_hans.shuangpin.aux_code", .bool(true)))
        said = await run("auxtwo", beside: shuangpin)
        TestKit.expect(said.hasPrefix(english.format("scheme.import_done", ["auxtwo"])), said)
        TestKit.expect(input.value(shuangpin) == before && input.value(aux) == .string("custom:auxtwo") && input.value(fullAux) == builtIn)
        // A shuangpin pack beside full pinyin's aux codes: full pinyin has no such setting, shuangpin takes it.
        TestKit.expect(input.set("methods.zh_hans.full.aux_code", .bool(true)))
        said = await run("moqi", beside: fullAux)
        TestKit.expect(input.value(shuangpin) == .string("custom:moqi") && input.value(fullAux) == builtIn, said)
        // The kind of the button: that very setting.
        _ = await run("auxthree", beside: fullAux)
        TestKit.expect(input.value(fullAux) == .string("custom:auxthree") && input.value(aux) == .string("custom:auxtwo"))
    }

    TestKit.test("scheme manager: a plain table is converted, a CSV of several asks which, the answer goes on to replace or keep both") {
        let english = strings("en-US"), chinese = strings("zh-CN")
        let bench = await SchemeBench.make()
        bench.schemes.importPath = nil
        await bench.schemes.importPack(bench.file("myaux.txt"))
        TestKit.expectEqual(bench.model.string("advanced.aux_code_scheme"), "custom:myaux")
        // lists_view_model.cc scheme_import_done_text: the head, how it read, a line it skipped.
        TestKit.expectEqual(bench.schemes.message?.resolve(english),
                            "Scheme \"myaux\" imported and chosen.\n\u{2022} "
                                + english.format("aux_import.done", ["txt", "UTF-8", "3", "1"]) + "\n\u{2022} "
                                + english.format("aux_import.skipped_example", ["4: # x"]))
        TestKit.expect(bench.schemes.message?.resolve(chinese).contains("从码表转换（txt，UTF-8）：3 字，跳过 1 行") == true,
                       bench.schemes.message?.resolve(chinese) ?? "")
        bench.schemes.message = nil
        // What was left out of lines that were read, and the reading taken off the codes (Windows 1.9.3).
        await bench.schemes.importPack(bench.file("yinxing.txt"))
        TestKit.expectEqual(bench.schemes.message?.resolve(english).components(separatedBy: "\n\u{2022} ").dropFirst(3).map { $0 }, [
            english.format("aux_import.dropped", ["2", "5: x9"]),
            english.format("aux_import.reading_removed", [english("general.shuangpin_xiaohe")]),
            english.format("aux_import.no_aux", ["7"])])
        bench.schemes.message = nil
        // Every text the import can answer with is there.
        for key in ["aux_import.err_only_reading", "aux_import.err_part_reading", "scheme.warn_codes_dropped", "scheme.warn_filled",
                    "scheme.warn_missing"] {
            for strings in [english, chinese] { TestKit.expect(strings(key) != key, key) }
        }

        // Two schemes in one CSV: which one; none leaves nothing behind and asks the tool nothing more.
        await bench.schemes.importPack(bench.file("wanxiang.csv", "字,xhxm,zrm\n张,gc,zh\n"))
        TestKit.expectEqual(bench.schemes.question?.kind, .column(["xhxm", "zrm"]))
        TestKit.expectEqual(bench.schemes.question?.text.resolve(english), english("aux_import.pick_column"))
        TestKit.expect(bench.schemes.message == nil)
        await bench.schemes.answerColumn(nil)?.value
        TestKit.expect(bench.schemes.question == nil && bench.schemes.message == nil)
        var commands = await bench.commands()
        TestKit.expectEqual(commands.count, 3)
        TestKit.expect(bench.schemes.answerExists("--replace") == nil, "not that question")

        await bench.schemes.importPack(bench.file("wanxiang.csv"))
        await bench.schemes.answerColumn(1)?.value
        TestKit.expectEqual(bench.model.string("advanced.aux_code_scheme"), "custom:wanxiang")
        commands = await bench.commands()
        TestKit.expectEqual(Array(commands.last?.dropFirst(2) ?? []), ["--column", "1"])
        bench.schemes.message = nil

        // Again: the id is taken, and the answer keeps the column.
        await bench.schemes.importPack(bench.file("wanxiang.csv"))
        await bench.schemes.answerColumn(0)?.value
        TestKit.expectEqual(bench.schemes.question?.kind, .exists)
        await bench.schemes.answerExists("--rename")?.value
        commands = await bench.commands()
        TestKit.expectEqual(Array(commands.last?.dropFirst(2) ?? []), ["--rename", "--column", "0"])
        TestKit.expectEqual(bench.model.string("advanced.aux_code_scheme"), "custom:wanxiang-2")
        bench.schemes.message = nil

        // A table the tool refuses: its aux_import.err_* text with the arguments.
        await bench.schemes.importPack(bench.file("bad.txt"))
        TestKit.expectEqual(bench.schemes.message?.resolve(english),
                            english.format("scheme.import_failed", [english.format("aux_import.err_bad_lines", ["9", "10", "3: x y z"])]))
    }

    TestKit.test("scheme manager: what a refused import says, and a tool that is not there or says nothing") {
        let english = strings("en-US")
        let bench = await SchemeBench.make()
        await bench.tool.script([FakeSchemeTool.answer(.object([
            "ok": .bool(false), "error_key": .string("scheme.err_not_package"), "error_args": .array([]),
            "issues": .array([.object(["error": .bool(true), "key": .string("scheme.err_encoding"),
                                       "args": .array([.string("a.txt"), .string("3")]), "where": .string("")])]),
        ]), status: 1)])
        await bench.schemes.importPack(bench.zip("bad"))
        TestKit.expectEqual(bench.schemes.message?.resolve(english), "Import failed: a.txt line 3 is not UTF-8.")
        await bench.tool.script([nil])
        await bench.schemes.importPack(bench.zip("bad"))
        TestKit.expectEqual(bench.schemes.message?.resolve(english), "Import failed: ?")
        let patches = await bench.sent()
        TestKit.expectEqual(patches, [])
        await bench.tool.script([HelperOutput(status: 1, output: Data(), message: "no such command")])
        await bench.schemes.view()
        TestKit.expect(bench.schemes.message?.resolve(english).contains("no such command") == true)

        let none = await SchemeBench.make(withTool: false)
        await none.schemes.importPack(none.zip("moqi"))
        TestKit.expectEqual(none.schemes.message?.resolve(english), english("mac.scheme.no_tool"))
    }

    TestKit.test("scheme manager: deleting the one in use saves the default first, and nothing without that") {
        let english = strings("en-US")
        let bench = await SchemeBench.make([pack("moqi"), pack("other")],
                                           settings: ["engine.shuangpin_scheme": .string("custom:moqi")])
        await bench.schemes.open(.shuangpin).value
        bench.schemes.select("xiaohe_shuangpin")
        bench.schemes.askDelete()
        TestKit.expect(bench.schemes.question == nil, "a built-in one is not deleted")

        bench.schemes.select("custom:other")
        bench.schemes.askDelete()
        TestKit.expectEqual(bench.schemes.question?.text.resolve(english),
                            "Move the imported scheme \"Scheme other\" to the Trash?")
        await bench.schemes.answerDelete(false)?.value
        var verbs = await bench.verbs()
        TestKit.expectEqual(verbs, [])

        bench.schemes.select("custom:moqi")
        bench.schemes.askDelete()
        TestKit.expect(bench.schemes.question?.text.resolve(english).contains("is in use") == true)
        await bench.fixture.backend.failNextPatches([.serverError(EIO)])
        await bench.schemes.answerDelete(true)?.value
        verbs = await bench.verbs()
        TestKit.expectEqual(verbs, [], "nothing is removed when the setting was not saved")

        // The failed edit is kept and saved later; asked again, the delete goes through.
        _ = await bench.sent()
        bench.model.set("engine.shuangpin_scheme", .string("custom:moqi"))
        _ = await bench.sent()
        bench.schemes.select("custom:moqi")
        bench.schemes.askDelete()
        await bench.schemes.answerDelete(true)?.value
        let patches = await bench.sent()
        TestKit.expectEqual(patches.last, #"{"engine":{"shuangpin_scheme":"xiaohe_shuangpin"}}"#)
        let commands = await bench.commands()
        TestKit.expectEqual(commands, [["remove", "shuangpin", "custom:moqi"]])
        TestKit.expectEqual(bench.schemes.entries(.shuangpin).filter { !$0.builtin }.map(\.ref), ["custom:other"])
        TestKit.expect(bench.schemes.message?.resolve(english).contains("Deleted \"Scheme moqi\"") == true)
    }

    TestKit.test("scheme manager: export, re-check, key map and table") {
        let english = strings("en-US")
        let bench = await SchemeBench.make([pack("moqi", state: "changed", warnings: 1)])
        await bench.schemes.open(.shuangpin).value
        bench.schemes.select("custom:moqi")
        let destination = makeTemporaryDirectory("export").appendingPathComponent("out.zip")
        TestKit.expectEqual(bench.schemes.exportName, "moqi.zip")
        await bench.schemes.export("custom:moqi", to: destination)
        TestKit.expectEqual(readText(destination.path), "PK")
        TestKit.expect(bench.schemes.message?.resolve(english).contains(destination.path) == true)
        let export = await bench.commands()
        TestKit.expect(export.first?.last?.hasSuffix("/pack.zip") == true, "the tool writes into the staging area")

        await bench.schemes.recheck()
        TestKit.expect(bench.schemes.details(english).text.hasPrefix(english.format("scheme.recheck_warnings", ["1"])),
                       bench.schemes.details(english).text)
        await bench.schemes.view()
        let map = bench.schemes.details(english)
        TestKit.expect(map.table && map.text.contains("U   \(english("scheme.keys_initials")) sh"), map.text)
        TestKit.expect(map.text.contains("ai = ai ad"), map.text)
        bench.schemes.select("custom:moqi")
        TestKit.expect(!bench.schemes.details(english).table, "picking a row shows its details again")

        bench.schemes.show(tab: .aux)
        await bench.schemes.view()
        let table = bench.schemes.details(strings("zh-CN"))
        TestKit.expect(table.table && table.text.contains("张 gc") && table.text.contains("3465"), table.text)
        // No pack files to export for your own table.
        bench.schemes.select("user")
        await bench.schemes.export("user", to: destination)
        let verbs = await bench.verbs()
        TestKit.expectEqual(verbs, ["export", "check", "view", "view"])
    }

    TestKit.test("scheme manager: the tool's words are this program's, and the window has them") {
        let source = readText(TestKit.repositoryRoot + "/tools/zhiyi_scheme/manage_mac.cc")
        for word in ["list", "import", "export", "remove", "check", "view", "--replace", "--rename", "--column", "shuangpin", "aux"] {
            TestKit.expect(source.contains("\"\(word)\""), word)
        }
        for field in ["ref", "id", "builtin", "label_key", "name", "name_en", "version", "author", "license", "format",
                      "folder", "state", "warnings", "error", "can_delete", "can_export", "selectable", "id_taken", "free_id",
                      "replaced", "issues", "ignored_files", "error_key", "error_args", "keys", "initials", "finals",
                      "zero_initials", "exceptions", "single_key_codes", "erhua_key", "lines_read", "skipped", "characters",
                      "common_total", "common_covered", "max_code_len", "samples", "converted", "encoding", "chars",
                      "skipped_examples", "dropped", "dropped_examples", "reading", "no_aux", "needs_column", "columns"] {
            TestKit.expect(source.contains("\"\(field)\""), field)
        }
        TestKit.expect(ProcessHelperTool.scheme(inputMethod: makeTemporaryDirectory("noscheme")) == nil)
        let app = makeTemporaryDirectory("hostapp")
        let helper = app.appendingPathComponent("Contents/Helpers/zhiyi-scheme")
        try? FileManager.default.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        writeFile("#!/bin/sh\n", to: helper)
        chmod(helper.path, 0o755)
        TestKit.expect(ProcessHelperTool.scheme(inputMethod: app) != nil)

        let root = TestKit.repositoryRoot + "/mac/settings/Sources/App/"
        TestKit.expect(readText(root + "SettingsApp.swift").contains("ProcessHelperTool.scheme(inputMethod: $0.url)"))
        TestKit.expect(readText(root + "RootView.swift").contains(".environmentObject(files.schemeManager)"))
        let views = readText(root + "SchemeViews.swift")
        for call in ["manager.open(kind)", "manager.importPack(url)", "manager.answerExists(\"--replace\")",
                     "manager.answerExists(\"--rename\")", "manager.answerExists(nil)", "manager.answerDelete(true)",
                     "manager.answerDelete(false)", "manager.askDelete()", "manager.recheck()", "manager.view()",
                     "manager.openChosenFolder()", "manager.export(", "manager.answerColumn(index)", "manager.answerColumn(nil)",
                     "scheme.pick_aux", "scheme.aux_file_type", "wordlists.filter_any"] {
            TestKit.expect(views.contains(call), call)
        }
        // On each pinyin method's panel (Windows 1.9.0): an import is for that method's path.
        let panels = readText(root + "InputPanels.swift")
        for part in [#"SchemeButtons(kind: .shuangpin, path: p + "shuangpin_scheme")"#, #"SchemeButtons(kind: .aux, path: p + "aux_code_scheme")"#] {
            TestKit.expect(panels.contains(part), part)
        }
        TestKit.expect(readText(root + "InputPage.swift").contains(".modifier(SchemeDialogs())"))
    }
}
