// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Core/SchemeChoices.swift (the schemes offered, the imported ones found in the data folder, the
// user's aux-code tables) and the General and Advanced settings that go with them: the candidate
// box's colors, the window's own look, and the switches a model plugin keeps usable.

import Foundation

private struct MovingFolder: PhraseFolderLocator {
    func dataFolder() async throws -> URL { throw PhraseError.moving }
}

/// zhiyi-scheme answering `view shuangpin <ref>` with the key map given for the ref (any other ref
/// is not found), and keeping the refs asked for.
private actor KeyMapTool: HelperTool {
    let maps: [String: String]
    var asked: [String] = []

    init(_ maps: [String: String]) { self.maps = maps }

    func run(_ arguments: [String]) async -> HelperOutput? {
        guard arguments.count == 3, arguments[0] == "view", arguments[1] == "shuangpin" else { return nil }
        asked.append(arguments[2])
        let answer = maps[arguments[2]] ?? #"{"ok":false,"error":"scheme.err_not_found"}"#
        return HelperOutput(status: 0, output: Data(answer.utf8), message: "")
    }
}

/// The folders the catalog asked to have opened, and the answer to the next request.
@MainActor private final class Opener {
    var opened: [URL] = []
    var opens = true
}

private func makeFolder(_ name: String) -> URL {
    let folder = temporaryBase().appendingPathComponent("zhiyi-schemes-\(name)-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private func write(_ text: String, to url: URL) {
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! Data(text.utf8).write(to: url)
}

private func manifest(kind: String, id: String? = nil, name: String = "A", extra: String = "") -> String {
    let idMember = id.map { #""id": "\#($0)", "# } ?? ""
    return #"{"schema_version": 1, "kind": "\#(kind)", \#(idMember)"name": "\#(name)"\#(extra)}"#
}

@MainActor private func strings(_ language: String) -> UIStrings {
    UIStrings.load(language: language, from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
}

@MainActor
func registerSchemeTests() {
    TestKit.test("schemes: an id is what the engine accepts, and a setting may name an imported one") {
        for id in ["a", "moqi", "x.y_z-1", "0", String(repeating: "a", count: 64), "common", "com10"] {
            TestKit.expect(SchemeID.isValid(id), id)
        }
        for id in ["", "-a", ".a", "a.", "A", "a b", "a/b", "..", String(repeating: "a", count: 65), "con", "aux.v2",
                   "com1", "lpt9", "中"] {
            TestKit.expect(!SchemeID.isValid(id), id)
        }
        TestKit.expectEqual(SchemeID.custom("custom:moqi"), "moqi")
        for value in ["moqi", "custom:", "custom:Moqi", "custom:../x", "Custom:moqi"] {
            TestKit.expectEqual(SchemeID.custom(value), nil, value)
        }
        for key in ["engine.shuangpin_scheme", "advanced.aux_code_scheme"] {
            let spec = ConfigSchema.spec(for: ConfigKey(key))!
            TestKit.expect(spec.accepts(.string("custom:moqi")), key)
            TestKit.expect(!spec.accepts(.string("custom:")) && !spec.accepts(.string("moqi")) && !spec.accepts(.bool(true)), key)
        }
        TestKit.expect(ConfigSchema.spec(for: ConfigKey("advanced.aux_code_scheme"))!.accepts(.string("user")))
        TestKit.expect(!ConfigSchema.spec(for: ConfigKey("engine.shuangpin_scheme"))!.accepts(.string("user")))
    }

    TestKit.test("schemes: the built-in aux schemes are the engine's, and the new values are those the settings write") {
        let engine = readText(TestKit.repositoryRoot + "/engine/src/aux_code.cc")
        for scheme in ConfigSchema.auxSchemes {
            TestKit.expect(engine.contains("{\"\(scheme)\", AuxScheme::"), "the engine knows the aux scheme \(scheme)")
        }
        TestKit.expectEqual(AuxUserTables.ownTable, "aux_user.tsv")
        let header = readText(TestKit.repositoryRoot + "/engine/include/cxxime/aux_code.h")
        for name in [AuxUserTables.ownTable] + AuxUserTables.supplements {
            TestKit.expect(header.contains("\"\(name)\""), "the engine reads \(name)")
        }
        TestKit.expect(engine.contains("kMaxUserCodeLength = \(AuxUserTables.maxCodeLength);"))
        let loader = readText(TestKit.repositoryRoot + "/engine/src/config.cc")
        for name in ["theme_follow_system", "skin"] {
            TestKit.expect(loader.contains("\"\(name)\""), "config.cc reads \(name)")
        }
        let defaults = try? JSONValue.parse(Data(contentsOf: URL(fileURLWithPath: TestKit.repositoryRoot + "/data/default.json")))
        TestKit.expectEqual(defaults?.value(at: ["theme_follow_system"]), .bool(false), "what no value means")
    }

    TestKit.test("schemes: the built-in ones first, the imported ones by name, and the chosen one that is not there") {
        let imported = [ImportedScheme(id: "b", name: "乙", nameEnglish: "Alpha"), ImportedScheme(id: "a", name: "甲", nameEnglish: "Beta"),
                        ImportedScheme(id: "c", name: "丙")]
        let en = strings("en-US"), zh = strings("zh-CN")
        let list = SchemeList.choices(.aux, configured: "wubi", imported: imported, chinese: false)
        TestKit.expectEqual(list.map(\.value), ["components", "wubi", "strokes", "user", "custom:b", "custom:a", "custom:c"],
                            "by the English name, or the name where there is none")
        TestKit.expectEqual(list[4].title.resolve(en), "Alpha (imported)")
        TestKit.expectEqual(SchemeList.choices(.aux, configured: "wubi", imported: imported, chinese: true).map(\.value),
                            ["components", "wubi", "strokes", "user", "custom:c", "custom:b", "custom:a"], "丙 乙 甲 by their bytes")
        for kind in SchemeKind.allCases {
            for choice in SchemeList.choices(kind, configured: "", imported: [], chinese: false) {
                for table in [en, zh] {
                    TestKit.expect(choice.title.resolve(table) != kind.titleKey(for: choice.value), "a text for \(choice.value)")
                }
            }
            TestKit.expectEqual(SchemeList.choices(kind, configured: kind.builtIn[1], imported: [], chinese: false).count,
                                kind.builtIn.count, "nothing missing")
        }
        let missing = SchemeList.choices(.aux, configured: "custom:gone", imported: [], chinese: true)
        TestKit.expectEqual(missing.last?.value, "custom:gone", "it stays chosen")
        TestKit.expectEqual(missing.last?.title.resolve(zh), "找不到：gone（暂用不用辅助码）")
        let shuangpin = SchemeList.choices(.shuangpin, configured: "custom:gone", imported: [], chinese: false)
        TestKit.expectEqual(shuangpin.last?.title.resolve(en), "Not found: gone (using Xiaohe for now)")
        let unread = SchemeList.choices(.shuangpin, configured: "custom:mine", imported: nil, chinese: false)
        TestKit.expectEqual(unread.last?.title.resolve(en), "mine (imported)", "not called missing before the folder is read")
        TestKit.expectEqual(SchemeList.choices(.shuangpin, configured: "full_pinyin", imported: nil, chinese: false).last?.title.resolve(en),
                            "Not found: full_pinyin (using Xiaohe for now)")
    }

    TestKit.test("schemes: only plain, well-formed packs of the kind are found in the data folder") {
        let data = makeFolder("scan")
        defer { try? FileManager.default.removeItem(at: data) }
        let aux = data.appendingPathComponent("schemes/aux_code")
        write(manifest(kind: "aux_code", id: "good", name: "好", extra: #", "name_en": "Good""#), to: aux.appendingPathComponent("good/scheme.json"))
        write("x", to: aux.appendingPathComponent("good/chars.tsv"))
        write(manifest(kind: "aux_code"), to: aux.appendingPathComponent("nodata/scheme.json"))
        write(manifest(kind: "shuangpin"), to: aux.appendingPathComponent("wrongkind/scheme.json"))
        write(manifest(kind: "aux_code", id: "other"), to: aux.appendingPathComponent("wrongid/scheme.json"))
        write(manifest(kind: "aux_code"), to: aux.appendingPathComponent(".staging-1/scheme.json"))
        write("{", to: aux.appendingPathComponent("broken/scheme.json"))
        write(#"{"schema_version": 2, "kind": "aux_code", "name": "A"}"#, to: aux.appendingPathComponent("newer/scheme.json"))
        write(manifest(kind: "aux_code", name: ""), to: aux.appendingPathComponent("noname/scheme.json"))
        write(manifest(kind: "aux_code") + String(repeating: " ", count: SchemeFolders.manifestMaxBytes),
              to: aux.appendingPathComponent("toobig/scheme.json"))
        let manager = FileManager.default
        try! manager.createSymbolicLink(at: aux.appendingPathComponent("linked"), withDestinationURL: aux.appendingPathComponent("good"))
        try! manager.createDirectory(at: aux.appendingPathComponent("linkedfile"), withIntermediateDirectories: true)
        try! manager.createSymbolicLink(at: aux.appendingPathComponent("linkedfile/scheme.json"),
                                        withDestinationURL: aux.appendingPathComponent("nodata/scheme.json"))
        let found = SchemeFolders.imported(.aux, dataFolder: data).sorted { $0.id < $1.id }
        TestKit.expectEqual(found, [ImportedScheme(id: "good", name: "好", nameEnglish: "Good"),
                                    ImportedScheme(id: "nodata", name: "A", hasData: false)])
        TestKit.expectEqual(SchemeFolders.imported(.shuangpin, dataFolder: data), [], "no such folder yet")
        // The program's own shuangpin packs have the shape that is looked for.
        for id in ConfigSchema.shuangpinSchemes {
            let source = TestKit.repositoryRoot + "/data/schemes/shuangpin/\(id)/scheme.json"
            write(readText(source), to: data.appendingPathComponent("schemes/shuangpin/\(id)/scheme.json"))
        }
        TestKit.expectEqual(Set(SchemeFolders.imported(.shuangpin, dataFolder: data).map(\.id)), Set(ConfigSchema.shuangpinSchemes))
    }

    TestKit.test("schemes: the lines of the user's aux tables are counted as the engine reads them") {
        func counted(_ text: String, supplement: Bool = false) -> [Int] {
            var tables = AuxUserTables()
            tables.count(Array(text.utf8), supplement: supplement)
            return [tables.characters, tables.skipped]
        }
        TestKit.expectEqual(counted(""), [0, 0])
        TestKit.expectEqual(counted("\u{FEFF}# a comment\r\n\r\n   \r\n张\tgc\r\n章\tlz, lx\n"), [2, 0])
        TestKit.expectEqual(counted(" 张 \tgc\textra"), [1, 0], "the character is trimmed, more fields are ignored")
        TestKit.expectEqual(counted("张\tabcdef"), [1, 0])
        for bad in ["张", "张\t", "张章\tgc", "a\tgc", "\tgc", "张 gc", "张\tGC", "张\tg1", "张\tabcdefg", "张\tgc,,lz", "张\tgc,",
                    "张\t-gc"] {
            TestKit.expectEqual(counted(bad), [0, 1], bad)
        }
        TestKit.expectEqual(counted("张\t-gc,lz", supplement: true), [1, 0], "a supplement may take a code away")
        TestKit.expectEqual(counted("张\t-", supplement: true), [0, 1])
        TestKit.expectEqual(counted("\r# not a comment: a return is trimmed from the end of a line only"), [0, 1])
        TestKit.expectEqual(counted("#\n\u{FEFF}\tgc"), [1, 0], "a mark in the middle of a file is a character to the engine")
        var broken = AuxUserTables()
        broken.count([0xE5, 0xBC, 0x09, 0x67, 0x63], supplement: false)  // half a character
        TestKit.expectEqual(broken.skipped, 1)

        let folder = makeFolder("tables")
        defer { try? FileManager.default.removeItem(at: folder) }
        TestKit.expectEqual(AuxUserTables.read(in: folder), AuxUserTables(), "no files")
        write("张\t-gc\nx\n", to: folder.appendingPathComponent("aux_user.wubi.tsv"))
        TestKit.expectEqual(AuxUserTables.read(in: folder), AuxUserTables(hasOwnTable: false, characters: 1, skipped: 1))
        write("张\tgc\n王\tw\n", to: folder.appendingPathComponent("aux_user.tsv"))
        TestKit.expectEqual(AuxUserTables.read(in: folder), AuxUserTables(hasOwnTable: true, characters: 3, skipped: 1))
        write(String(repeating: "#\n", count: AuxUserTables.maxBytes / 2) + "张\tgc\n", to: folder.appendingPathComponent("aux_user.tsv"))
        TestKit.expectEqual(AuxUserTables.read(in: folder), AuxUserTables(hasOwnTable: true, characters: 1, skipped: 1),
                            "a larger file is there but not read")
    }

    TestKit.test("schemes: the catalog says what the data of the chosen aux scheme is, and opens the tables' folder") {
        let data = makeFolder("catalog"), program = makeFolder("program")
        defer {
            try? FileManager.default.removeItem(at: data)
            try? FileManager.default.removeItem(at: program)
        }
        write("x", to: program.appendingPathComponent("wubi.scheme.json"))
        write("x", to: program.appendingPathComponent("wubi.chars.tsv"))
        let opener = Opener()
        let catalog = SchemeCatalog(locator: FixedPhraseFolder(folder: data), builtInAuxFolder: program) {
            opener.opened.append($0)
            return opener.opens
        }
        let en = strings("en-US")
        @MainActor func status(_ scheme: String) -> String? { catalog.auxStatus(configured: scheme)?.resolve(en) }
        TestKit.expectEqual(status("wubi"), nil, "nothing is said before the folder is read")
        TestKit.expectEqual(catalog.userTableStatus, nil)
        await catalog.load()
        TestKit.expectEqual(status("wubi"), "Data: Comes with the program")
        TestKit.expectEqual(status("strokes"), "Data: The built-in data is missing; reinstall Zhiyi IME")
        TestKit.expectEqual(status("user"), "Data: No table of your own yet (aux_user.tsv)")
        TestKit.expectEqual(status("custom:mine"), "Data: The scheme's files are not there")
        TestKit.expectEqual(catalog.userTableStatus?.resolve(en), "Characters read: 0; lines skipped: 0")

        await catalog.openUserTableFolder()
        let tables = data.appendingPathComponent("auxcode", isDirectory: true)
        TestKit.expectEqual(opener.opened.map(\.path), [tables.path])
        TestKit.expect(FileManager.default.fileExists(atPath: tables.path), "made first")
        TestKit.expectEqual(catalog.openFailure, nil)
        opener.opens = false
        await catalog.openUserTableFolder()
        TestKit.expectEqual(catalog.openFailure?.key, "mac.aux.open_failed")

        write("张\tgc\n", to: tables.appendingPathComponent("aux_user.tsv"))
        write(manifest(kind: "aux_code"), to: data.appendingPathComponent("schemes/aux_code/mine/scheme.json"))
        write("x", to: data.appendingPathComponent("schemes/aux_code/mine/chars.tsv"))
        await catalog.load()
        TestKit.expectEqual(status("user"), "Data: Your table is ready")
        TestKit.expectEqual(status("custom:mine"), "Data: Ready (the imported scheme brings its codes)")
        TestKit.expectEqual(catalog.userTableStatus?.resolve(en), "Characters read: 1; lines skipped: 0")
        TestKit.expectEqual(catalog.choices(.aux, configured: "custom:mine", language: "zh-CN").last?.value, "custom:mine")

        // Outside an input method nothing is known of the built-in data.
        let alone = SchemeCatalog(locator: FixedPhraseFolder(folder: data), builtInAuxFolder: nil) { _ in true }
        await alone.load()
        TestKit.expectEqual(alone.auxStatus(configured: "wubi"), nil)
        // While the data folder is moving nothing is read or made.
        let moving = SchemeCatalog(locator: MovingFolder(), builtInAuxFolder: program) { _ in true }
        await moving.load()
        TestKit.expectEqual(moving.found, nil)
        await moving.openUserTableFolder()
        TestKit.expectEqual(moving.openFailure?.key, "general.data_moving")
    }

    // Windows 1.8.3 took the "candidate box colors" choice off the Skins page: the built-in light
    // and dark are rows of the skin list, and following the appearance is the list's switch
    // (SkinTests). What is left of the old choice is how choosing writes the two keys.
    TestKit.test("candidate box colors: no control of their own; choosing a look writes them, as the Windows Skins page") {
        TestKit.expect(!ControlRules.canBeGreyed(ConfigKey("theme")), "nothing greys a control that is gone")
        TestKit.expectEqual(PageRegistry.page(editing: ConfigKey("theme")), .skin, "its list writes it")
        let others: JSONValue = .object(["context": .object(["rank": .int(64)]), "future": .string("kept")])
        let initial = MergePatch.apply(others, to: ConfigSchema.defaultDocument())
        let f = await Fixture.make(initial: initial)
        TestKit.expect(f.model.chooseSkin(.object(["skin": .string(""), "theme": .string("moon_dark"),
                                                   "theme_follow_system": .bool(false)])))
        await f.settle()
        TestKit.expectEqual(await f.patches(), [#"{"theme":"moon_dark"}"#], "nothing about following: it never did")
        TestKit.expect(f.model.chooseSkin(.object(["theme_follow_system": .bool(true), "skin": .string("")])))
        await f.settle()
        TestKit.expectEqual(f.model.string("theme"), "moon_dark", "kept for when following ends")
        TestKit.expectEqual(await f.patches().last, #"{"theme_follow_system":true}"#)
        TestKit.expect(f.model.chooseSkin(.object(["theme": .string("moon_dark"), "theme_follow_system": .bool(false)])))
        await f.settle()
        TestKit.expectEqual(await f.patches().last, #"{"theme_follow_system":false}"#, "picking one ends following")
        TestKit.expectEqual(f.model.document.value(at: ["future"]), .string("kept"), "what the window does not know stays")
        TestKit.expectEqual(f.model.document.value(at: ["context", "rank"]), .int(64))
        let unloaded = await Fixture.make(load: false)
        TestKit.expect(!unloaded.model.chooseSkin(.object(["theme_follow_system": .bool(true)])), "nothing loaded")
    }

    TestKit.test("window look: a file that never chose follows the system, and a choice is written") {
        let f = await Fixture.make()
        let binding = f.model.settingsThemeBinding("ui.settings_theme")
        TestKit.expectEqual(binding.wrappedValue, .system)
        binding.wrappedValue = .dark
        await f.settle()
        TestKit.expectEqual(await f.patches(), [#"{"ui":{"settings_theme":"dark"}}"#])
        binding.wrappedValue = .system
        await f.settle()
        TestKit.expectEqual(await f.patches().last, #"{"ui":{"settings_theme":"system"}}"#, "never the empty value again")
        f.model.receive(external: ConfigSchema.defaultDocument().setting(["ui", "settings_theme"], to: .string("sepia")))
        TestKit.expectEqual(binding.wrappedValue, .system, "a value of a newer version")
    }

    TestKit.test("recommendations: a chosen model plugin keeps its switch usable without the built-in model") {
        @MainActor func model(_ plugins: [String: JSONValue], laya: [String: JSONValue] = [:], hasModel: Bool = false) async -> ConfigModel {
            var document = ConfigSchema.defaultDocument().setting(["plugins"], to: .object(plugins))
            for (key, value) in laya { document = document.setting(["laya", key], to: value) }
            let f = await Fixture.make(initial: document)
            f.model.contextModelCheck = { _, _ in hasModel }
            return f.model
        }
        let keys = ["laya.rank", "laya.promote_position", "laya.compose", "laya.exact_pinyin_first", "laya.next_words"]
        @MainActor func usable(_ model: ConfigModel) -> [Bool] { keys.map { model.isEnabled($0) } }
        let allOn: [String: JSONValue] = ["rank": .bool(true), "compose": .bool(true), "next_words": .bool(true)]
        TestKit.expectEqual(usable(await model([:], laya: allOn)), [false, false, false, false, false])
        // Each plugin keeps its own scenario's controls; the switches still grey their rows (issue #95).
        TestKit.expectEqual(usable(await model(["enable": .bool(true), "rank": .string("my-rank")], laya: allOn)),
                            [true, true, false, true, false])
        TestKit.expectEqual(usable(await model(["enable": .bool(true), "compose": .string("x")], laya: allOn)),
                            [false, false, true, true, false])
        TestKit.expectEqual(usable(await model(["enable": .bool(true), "next": .string("x")], laya: allOn)),
                            [false, false, false, false, true])
        TestKit.expectEqual(usable(await model(["enable": .bool(true), "translate": .string("x")], laya: allOn)),
                            [false, false, false, false, false])
        TestKit.expectEqual(usable(await model(["enable": .bool(false), "next": .string("x")], laya: allOn)),
                            [false, false, false, false, false])
        TestKit.expectEqual(usable(await model(["enable": .bool(true), "next": .string("Not An Id")], laya: allOn)),
                            [false, false, false, false, false])
        // A plugin no longer keeps a row usable while its switch is off (settings_view_model.cc general::enabled).
        TestKit.expectEqual(usable(await model(["enable": .bool(true), "rank": .string("my-rank")],
                                               laya: ["rank": .bool(false), "compose": .bool(false)])),
                            [true, false, false, false, false])
        // With the model, the switches never grey; what they guard follows them.
        TestKit.expectEqual(usable(await model([:], laya: ["rank": .bool(false), "compose": .bool(false), "next_words": .bool(false)],
                                               hasModel: true)), [true, false, true, false, true])
        TestKit.expectEqual(usable(await model([:], laya: ["rank": .bool(false), "compose": .bool(true)], hasModel: true)),
                            [true, false, true, true, true])
    }

    // ST03, Windows 1.8.2 (scheme_keyboard_json, general.js): the General page's shuangpin keyboard.
    TestKit.test("shuangpin keyboard: a key's own letter is left out, ü for v, and the zero-initial key") {
        func map(_ cells: String, zero: String = "[]") -> JSONValue {
            (try? JSONValue.parse(#"{"ok":true,"error":"","keys":["# + cells + #"],"zero_initials":"# + zero + "}")) ?? .object([:])
        }
        // b types the initial b (its own letter: no legend) and the final in; v types zh, ui and üe.
        let keyboard = SchemeKeyboard(keyMap: map(#"""
            {"key":"b","initials":["b"],"finals":["in"]},{"key":"v","initials":["zh"],"finals":["ui","v","ve"]},
            {"key":"l","initials":["l"],"finals":["uai","vai"]},{"key":"a","initials":[],"finals":["a"]},
            {"key":"x","initials":["x"],"finals":["ie"]},{"key":"o","initials":[],"finals":["o","uo"]}
            """#, zero: #"[["a",["oa"]],["ai",["ol"]],["e",["oe"]],["o",["oo"]],["i",["i"]]]"#))
        TestKit.expectEqual(keyboard?.keys["b"], .init(initials: [], finals: ["in"]))
        TestKit.expectEqual(keyboard?.keys["v"], .init(initials: ["zh"], finals: ["ui", "üe"]), "v itself is the key's own letter")
        TestKit.expectEqual(keyboard?.keys["l"], .init(initials: [], finals: ["uai"]), "the ü form beside its u form is left out")
        TestKit.expect(keyboard?.keys["a"] == nil, "nothing but its own letter")
        TestKit.expectEqual(keyboard?.keys["o"], .init(initials: [], finals: ["uo"]))
        // Every zero-initial syllable with a, e or o is typed with o, and not only o: the zero key.
        TestKit.expectEqual(keyboard?.zeroKey, "o")
        // Xiaohe: a, e, o are typed doubled or with their own key: no zero-initial key.
        let xiaohe = SchemeKeyboard(keyMap: map(#"{"key":"a","initials":[],"finals":["a"]}"#,
                                                zero: #"[["a",["aa"]],["ai",["ai"]],["e",["ee"]],["o",["oo"]]]"#))
        TestKit.expectEqual(xiaohe?.zeroKey, "")
        TestKit.expectEqual(SchemeKeyboard(keyMap: map(#"{"key":"a","initials":[],"finals":["a"]}"#))?.zeroKey, "", "no zero initials")
        TestKit.expect(SchemeKeyboard(keyMap: .object(["ok": .bool(false)])) == nil)
        // The rows: a MacBook's main block, each 14.5 keys wide; every letter and ; is a key.
        for row in SchemeKeyboard.rows {
            let width = row.reduce(0.0) { sum, key in
                if case let .other(_, width) = key { return sum + width }
                return sum + 1
            }
            TestKit.expectEqual(width, 14.5)
        }
        let characters = SchemeKeyboard.rows.joined().compactMap { key -> String? in
            if case let .character(c) = key { return c }
            return nil
        }
        TestKit.expect("abcdefghijklmnopqrstuvwxyz;".allSatisfy { characters.contains(String($0)) })
    }

    TestKit.test("shuangpin keyboard: asked once per scheme, Xiaohe's when the scheme cannot be read") {
        let cell = #"{"ok":true,"keys":[{"key":"q","initials":["q"],"finals":["iu"]}],"zero_initials":[]}"#
        let other = #"{"ok":true,"keys":[{"key":"w","initials":["w"],"finals":["ei"]}],"zero_initials":[]}"#
        let tool = KeyMapTool(["xiaohe_shuangpin": cell, "custom:mine": other])
        let data = makeFolder("keyboard")
        let catalog = SchemeCatalog(locator: FixedPhraseFolder(folder: data), builtInAuxFolder: nil, tool: tool) { _ in true }
        TestKit.expectEqual(catalog.keyboard, SchemeKeyboard(), "plain keys at first")
        await catalog.loadKeyboard("custom:mine")
        TestKit.expectEqual(catalog.keyboard.keys["w"]?.finals, ["ei"])
        await catalog.loadKeyboard("custom:mine")
        TestKit.expectEqual(await tool.asked, ["custom:mine"], "once per scheme")
        await catalog.loadKeyboard("custom:gone")
        TestKit.expectEqual(catalog.keyboard.keys["q"]?.finals, ["iu"], "Xiaohe's, as the input method uses it then")
        TestKit.expectEqual(await tool.asked, ["custom:mine", "custom:gone", "xiaohe_shuangpin"])
        catalog.forgetKeyboard()
        await catalog.loadKeyboard("custom:gone")
        TestKit.expectEqual(await tool.asked.count, 5, "asked again after forgetKeyboard")
        // Without the tool: plain keys.
        let alone = SchemeCatalog(locator: FixedPhraseFolder(folder: data), builtInAuxFolder: nil) { _ in true }
        await alone.loadKeyboard("microsoft_shuangpin")
        TestKit.expectEqual(alone.keyboard, SchemeKeyboard())
        // A shuangpin method's panel shows it under the scheme (Windows 1.9.0), and asks per scheme.
        let page = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/InputPanels.swift")
        TestKit.expect(page.contains(#"if panel.method == "shuangpin" {"#))
        TestKit.expect(page.contains("ShuangpinKeyboardView(keyboard: schemes.keyboard)"))
        TestKit.expect(page.contains(".task(id: scheme) { await schemes.loadKeyboard(scheme) }"))
        let view = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/ShuangpinKeyboardView.swift")
        // Its name is the shuangpin keyboard's unless a panel gives another (the Zhuyin keyboard).
        TestKit.expect(view.contains(#"text.tr("general.shuangpin_zero_key")"#) && view.contains(#"var labelKey = "general.shuangpin_keyboard""#)
                       && view.contains(".accessibilityLabel(text.tr(labelKey))"))
    }

}
