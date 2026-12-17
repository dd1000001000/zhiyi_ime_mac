// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Skins page (Core/SkinLogic.swift) over FakeSkinTool and FakeBackend: the list and its texts,
// choosing, the patches around replacing and removing the skin in use (mac/bridge/README.md "User
// skins"), importing, renaming and deleting; and the helper's runner (Core/HelperTool.swift) with a
// stand-in program.

import Foundation

@MainActor
private final class SkinBench {
    let fixture: Fixture
    let tool: FakeSkinTool
    let data = PackFolder()
    let staging: StagingArea
    let skins: SkinController
    var opened: [String] = []

    var model: ConfigModel { fixture.model }

    /// What the system appearance is, as the controller reads it.
    var dark: Bool

    private init(fixture: Fixture, tool: FakeSkinTool, dark: Bool) {
        self.dark = dark
        self.fixture = fixture
        self.tool = tool
        staging = StagingArea(root: makeTemporaryDirectory("skinstaging").appendingPathComponent("staging"))
        var record: (@MainActor (URL) -> Bool)?
        var appearance: (@MainActor () -> Bool)?
        skins = SkinController(model: fixture.model, tool: tool, staging: staging, locator: data,
                               openFolder: { record?($0) ?? false }, systemIsDark: { appearance?() ?? false })
        appearance = { [unowned self] in self.dark }
        record = { [unowned self] url in
            opened.append(url.path)
            return true
        }
    }

    static func make(_ list: [FakeSkinTool.Skin] = [], settings: [String: JSONValue] = [:], dark: Bool = false) async -> SkinBench {
        var initial = ConfigSchema.defaultDocument()
        for (key, value) in settings { initial = initial.setting(ConfigKey(key).path, to: value) }
        let tool = FakeSkinTool(folder: makeTemporaryDirectory("skins").appendingPathComponent("skins").path)
        await tool.set(skins: list, configured: settings["skin"]?.stringValue ?? "")
        let bench = SkinBench(fixture: await Fixture.make(initial: initial), tool: tool, dark: dark)
        await bench.skins.load()
        return bench
    }

    func commands() async -> [String] {
        await tool.commands.filter { !["list", "validate"].contains($0[0]) }.map(\.[0])
    }

    func sent() async -> [String] {
        await fixture.settle()
        return await fixture.patches()
    }
}

private func skin(_ id: String, _ name: String = "", ok: Bool = true, builtIn: Bool = false) -> FakeSkinTool.Skin {
    FakeSkinTool.Skin(id: id, name: name.isEmpty ? id : name, englishName: name.isEmpty ? id : name + " EN", ok: ok, builtIn: builtIn)
}

@MainActor
func registerSkinTests() {
    func strings(_ language: String) -> UIStrings {
        UIStrings.load(language: language, from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
    }

    TestKit.test("skins: the list, its names, tags and details") {
        var author = skin("sakura", "樱花")
        author.author = "someone"
        author.version = "2"
        author.summary = "pink\nand white"
        let bench = await SkinBench.make([author, skin("twin", "樱花"), skin("bad", ok: false), skin("shipped", builtIn: true)])
        let rows = bench.skins.rows(strings("zh-CN"))
        TestKit.expectEqual(rows.map(\.id), ["@light", "@dark", "sakura", "twin", "bad", "shipped"])
        TestKit.expectEqual(rows.map(\.name), ["知意浅色", "知意深色", "樱花 (sakura)", "樱花 (twin)", "bad", "shipped"])
        TestKit.expectEqual(rows[0].tags.map(\.text), ["使用中", "内置"])
        TestKit.expectEqual(rows[2].detail, "someone · v2 · pink and white")
        TestKit.expect(rows[4].isError && !rows[4].canUse && rows[4].canDelete && rows[4].tags.map(\.text) == ["无法使用"])
        TestKit.expect(!rows[5].canDelete && !rows[5].canRename && rows[5].tags.map(\.text) == ["随程序安装"])
        TestKit.expect(!rows[0].canDelete && !rows[0].canRename && rows[0].canUse)
        TestKit.expectEqual(bench.skins.rows(strings("en-US")).map(\.name)[2], "樱花 EN (sakura)")
        TestKit.expectEqual(bench.skins.chosen, "@light", "the one in use")
        TestKit.expectEqual(bench.skins.statusLine(strings("en-US")), strings("en-US")("skin.status_builtin"))
        // Following the appearance, no row is "in use": each mode's look says which mode it is
        // for (lists_view_model.cc skin_rows, Windows 1.8.3).
        bench.model.chooseSkin(.object(["theme_follow_system": .bool(true)]))
        var following = bench.skins.rows(strings("zh-CN"))
        TestKit.expectEqual(following[0].tags.map(\.text), ["浅色时", "内置"])
        TestKit.expectEqual(following[1].tags.map(\.text), ["深色时", "内置"])
        TestKit.expect(following[0].canLight && !following[0].canDark && !following[1].canLight && following[1].canDark,
                       "a built-in look is the look of its own mode only")
        TestKit.expect(following[2].canLight && following[2].canDark && !following[4].canLight)
        TestKit.expectEqual(bench.skins.statusLine(strings("zh-CN")), strings("zh-CN")("skin.status_builtin_mode"))
        bench.model.chooseSkin(.object(["skin_dark": .string("sakura")]))
        following = bench.skins.rows(strings("zh-CN"))
        TestKit.expectEqual(following[1].tags.map(\.text), ["内置"])
        TestKit.expectEqual(following[2].tags.map(\.text), ["深色时"])
        TestKit.expect(following[2].forDark && !following[2].inUse)
        bench.skins.select("sakura")
        TestKit.expectEqual(bench.skins.statusLine(strings("zh-CN")), strings("zh-CN")("skin.status_mode_in_use"))
        bench.skins.select("twin")
        TestKit.expectEqual(bench.skins.statusLine(strings("zh-CN")), strings("zh-CN")("skin.status_pick_mode"))
    }

    TestKit.test("skins: the switch follows the appearance, and off keeps the look of the present one") {
        let bench = await SkinBench.make([skin("sakura"), skin("night")], settings: ["skin": .string("sakura")], dark: true)
        TestKit.expect(!bench.skins.following)
        await bench.skins.setFollowing(true)
        TestKit.expect(bench.skins.following)
        TestKit.expectEqual(await bench.sent(), [#"{"skin":"","theme_follow_system":true}"#], "skin.follow on")
        // "For light" / "for dark" (skin.useFor).
        await bench.skins.use("night", dark: true)
        await bench.skins.use("@light", dark: false)
        await bench.skins.use("@dark", dark: false)
        TestKit.expectEqual(await bench.sent().dropFirst(), [#"{"skin_dark":"night"}"#],
                            "the built-in light is light's already; the built-in dark is never light's")
        await bench.skins.use("@dark", dark: true)
        TestKit.expectEqual(bench.model.string("skin_dark"), "", "a built-in look is written as \"\"")
        await bench.skins.use("night", dark: true)
        // Off in the dark appearance: the dark mode's skin, written as "Use" writes it.
        await bench.skins.setFollowing(false)
        TestKit.expect(!bench.skins.following)
        TestKit.expectEqual(bench.model.string("skin"), "night")
        TestKit.expectEqual(await bench.sent().last, #"{"skin":"night","theme_follow_system":false}"#)
        // Off in the light appearance with the light mode's skin gone: the built-in light.
        await bench.skins.setFollowing(true)
        bench.model.chooseSkin(.object(["skin_light": .string("gone")]))
        bench.dark = false
        TestKit.expect(bench.skins.listed.map(\.id).contains("gone"), "the configured light skin stays listed")
        await bench.skins.setFollowing(false)
        TestKit.expectEqual(bench.model.string("skin"), "")
        TestKit.expectEqual(bench.model.string("theme"), "moon_light")
        TestKit.expect(!bench.model.bool("theme_follow_system"))
        // "Use" always ends following.
        await bench.skins.setFollowing(true)
        await bench.skins.use("sakura")
        TestKit.expectEqual(await bench.sent().last, #"{"skin":"sakura","theme_follow_system":false}"#)
        TestKit.expect(!bench.model.chooseSkin(.object(["skin_dark": .string("../x")])))
    }

    TestKit.test("skins: deleting a skin a mode uses lets go of it first, and names it again when it stays") {
        let bench = await SkinBench.make([skin("night")], settings: ["theme_follow_system": .bool(true),
                                                                     "skin_light": .string("night"), "skin_dark": .string("night")])
        bench.skins.askDelete("night", strings: strings("en-US"))
        TestKit.expect(bench.skins.question?.text.resolve(strings("en-US")).contains("It is in use") == true)
        await bench.tool.script([HelperOutput(status: 1, output: Data(#"{"ok":false,"error":{"zh":"忙","en":"busy"}}"#.utf8), message: "")])
        await bench.skins.answerDelete(true)?.value
        TestKit.expectEqual(await bench.sent(), [#"{"skin_dark":"","skin_light":""}"#, #"{"skin_dark":"night","skin_light":"night"}"#],
                            "let go of, then written back (web_api_lists.cc skin.delete)")
        TestKit.expect(bench.skins.failure != nil)
        bench.skins.askDelete("night", strings: strings("en-US"))
        await bench.skins.answerDelete(true)?.value
        TestKit.expectEqual(await bench.sent().last, #"{"skin_dark":"","skin_light":""}"#)
        TestKit.expectEqual(bench.skins.listed.map(\.id), ["@light", "@dark"])
    }

    // As Windows (web_api_lists.cc skin rows): the question says "in use" for the skin in use, or
    // while following for either mode's look; a mode's skin kept while following is off is let go of
    // without it.
    TestKit.test("skins: the delete question says in use as the Windows page does") {
        let kept = await SkinBench.make([skin("sakura")], settings: ["theme_follow_system": .bool(false), "skin": .string(""),
                                                                     "skin_light": .string("sakura")])
        kept.skins.askDelete("sakura", strings: strings("en-US"))
        let text = kept.skins.question?.text.resolve(strings("en-US")) ?? ""
        TestKit.expect(text.contains("Trash") && !text.contains("It is in use"), text)
        await kept.skins.answerDelete(true)?.value
        TestKit.expectEqual(await kept.sent(), [#"{"skin_light":""}"#], "let go of all the same")
        let dark = await SkinBench.make([skin("night")], settings: ["theme_follow_system": .bool(true), "skin_dark": .string("night")])
        dark.skins.askDelete("night", strings: strings("en-US"))
        TestKit.expect(dark.skins.question?.text.resolve(strings("en-US")).contains("It is in use") == true)
    }

    TestKit.test("skins: replacing the skin of a mode has the input method read it again") {
        let bench = await SkinBench.make([skin("night")], settings: ["theme_follow_system": .bool(true), "skin_dark": .string("night")])
        let folder = makeTemporaryDirectory("skinreplace").appendingPathComponent("night")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        await bench.skins.importSkin(folder)
        await bench.skins.answerExists("--replace")?.value
        TestKit.expectEqual(await bench.sent(), ["{}"])
    }

    TestKit.test("skins: a configured skin whose folder is gone stays listed and says so") {
        let bench = await SkinBench.make(settings: ["skin": .string("gone")])
        let rows = bench.skins.rows(strings("en-US"))
        TestKit.expectEqual(rows.map(\.id), ["@light", "@dark", "gone"])
        TestKit.expect(rows[2].isError && !rows[2].canUse && !rows[2].canDelete && rows[2].inUse)
        TestKit.expectEqual(bench.skins.statusLine(strings("en-US")), strings("en-US")("skin.status_missing"))
    }

    TestKit.test("skins: using one writes its patch, and the box color waits") {
        var warned = skin("sakura")
        warned.warnings = [("多了一项", "one unknown key", "/x")]
        let bench = await SkinBench.make([warned])
        await bench.skins.use("sakura")
        TestKit.expectEqual(bench.model.string("skin"), "sakura")
        let patches = await bench.sent()
        TestKit.expectEqual(patches, [#"{"skin":"sakura"}"#], "theme_follow_system is not written to say false")
        await bench.skins.select("sakura").value
        TestKit.expectEqual(bench.skins.statusLine(strings("en-US")), "Note: one unknown key (/x)")
        // A built-in look takes the skin away, and ends following the system.
        bench.model.chooseSkin(.object(["theme_follow_system": .bool(true)]))
        await bench.skins.use("@dark")
        TestKit.expectEqual(bench.model.string("skin"), "")
        TestKit.expectEqual(bench.model.string("theme"), "moon_dark")
        TestKit.expect(!bench.model.bool("theme_follow_system"))
        TestKit.expect(!bench.model.chooseSkin(.object(["skin": .string("../x")])))
        TestKit.expect(!bench.model.chooseSkin(.object(["voice": .object([:])])), "only what choosing a skin writes")
    }

    TestKit.test("skins: what the input method made of the skin") {
        let bench = await SkinBench.make([skin("sakura", ok: false)], settings: ["skin": .string("sakura")])
        writeData(Data(#"{"id":"sakura","using_last_good":true,"warnings":[]}"#.utf8),
                  to: bench.data.current.appendingPathComponent("local/skin_status.json"))
        await bench.skins.load()
        TestKit.expectEqual(bench.skins.statusLine(strings("en-US")),
                            "The files have errors; the version from before stays in use: skin.json cannot be read")
    }

    TestKit.test("skins: importing a zip works on a copy, and asks when the name is taken") {
        let bench = await SkinBench.make()
        let zip = makeTemporaryDirectory("picked").appendingPathComponent("sakura.zip")
        writeData(Data("zip".utf8), to: zip)
        await bench.skins.importSkin(zip)
        let first = await bench.tool.commands.first { $0[0] == "import" } ?? []
        TestKit.expect(first.count == 3 && first[1] != zip.path && first[1].hasSuffix("/sakura.zip") && first[2] == "--json", "\(first)")
        TestKit.expect(!FileManager.default.fileExists(atPath: first.count > 1 ? first[1] : zip.path), "the copy goes")
        TestKit.expectEqual(bench.skins.selected, "sakura")
        TestKit.expectEqual(bench.skins.statusLine(strings("en-US")), "Imported \"sakura\". Press Use to switch to it.")
        // Taken: neither, both, replace.
        await bench.skins.importSkin(zip)
        TestKit.expectEqual(bench.skins.question?.kind, .exists)
        TestKit.expect(bench.skins.question?.text.resolve(strings("en-US")).contains("sakura-2") == true)
        await bench.skins.answerExists(nil)?.value
        TestKit.expectEqual(bench.skins.listed.count, 3)
        await bench.skins.importSkin(zip)
        await bench.skins.answerExists("--rename")?.value
        TestKit.expectEqual(bench.skins.listed.map(\.id), ["@light", "@dark", "sakura", "sakura-2"])
        await bench.skins.use("sakura")
        _ = await bench.sent()
        await bench.skins.importSkin(zip)
        await bench.skins.answerExists("--replace")?.value
        let patches = await bench.sent()
        TestKit.expectEqual(patches.last, "{}", "the skin in use was replaced: it is read again")
        // A folder is read where it is.
        let folder = makeTemporaryDirectory("picked").appendingPathComponent("plum", isDirectory: true)
        writeData(Data("{}".utf8), to: folder.appendingPathComponent("skin.json"))
        await bench.skins.importSkin(folder)
        let last = await bench.tool.commands.last { $0[0] == "import" }
        TestKit.expectEqual(last?[1], folder.path)
    }

    TestKit.test("skins: what the tool says went wrong is passed on") {
        let bench = await SkinBench.make([skin("sakura")])
        let refused = #"{"ok":false,"errors":[{"zh":"坏了","en":"broken","pointer":"/colors"}]}"#
        await bench.tool.script([HelperOutput(status: 1, output: Data(refused.utf8), message: "")])
        await bench.skins.importSkin(makeTemporaryDirectory("picked"))
        TestKit.expectEqual(bench.skins.failure?.resolve(strings("en-US")), "This skin could not be imported:\nbroken (/colors)")
        await bench.tool.script([HelperOutput(status: 2, output: Data(), message: "usage")])
        await bench.skins.rename("sakura", to: "x")
        TestKit.expectEqual(bench.skins.failure?.resolve(strings("zh-CN")), "名字没能保存。")
        await bench.tool.script([nil])
        await bench.skins.load()
        TestKit.expectEqual(bench.skins.problem?.key, "mac.skin.list_failed")
        let none = SkinController(model: bench.model, tool: nil, staging: bench.staging, locator: bench.data)
        await none.load()
        TestKit.expectEqual(none.problem?.key, "mac.skin.no_tool")
    }

    TestKit.test("skins: renaming") {
        let bench = await SkinBench.make([skin("sakura", "樱花"), skin("twin", "樱花")])
        bench.skins.startRename("sakura", strings: strings("zh-CN"))
        TestKit.expectEqual(bench.skins.renaming, SkinRename(id: "sakura", name: "樱花"))
        await bench.skins.rename("sakura", to: "  Plum  ")
        TestKit.expectEqual(bench.skins.rows(strings("zh-CN"))[2].name, "Plum")
        await bench.skins.rename("sakura", to: "--json")
        TestKit.expectEqual(bench.skins.failure?.key, "skin.rename_failed_unknown")
        await bench.skins.rename("sakura", to: "   ")
        let commands = await bench.commands()
        TestKit.expectEqual(commands, ["rename"], "an option's name and a blank are not passed on")
    }

    TestKit.test("skins: deleting the skin in use switches back first") {
        let bench = await SkinBench.make([skin("sakura")], settings: ["skin": .string("sakura")])
        bench.skins.askDelete("sakura", strings: strings("en-US"))
        let text = bench.skins.question?.text.resolve(strings("en-US")) ?? ""
        TestKit.expect(text.contains("Trash") && text.contains("It is in use"), text)
        await bench.skins.answerDelete(false)?.value
        var commands = await bench.commands()
        TestKit.expectEqual(commands, [])
        bench.skins.askDelete("sakura", strings: strings("en-US"))
        await bench.skins.answerDelete(true)?.value
        let patches = await bench.sent()
        TestKit.expectEqual(patches, [#"{"skin":""}"#])
        commands = await bench.commands()
        TestKit.expectEqual(commands, ["remove"])
        TestKit.expectEqual(bench.skins.listed.map(\.id), ["@light", "@dark"])
    }

    TestKit.test("skins: nothing is removed when the settings could not be saved") {
        let bench = await SkinBench.make([skin("sakura")], settings: ["skin": .string("sakura")])
        await bench.fixture.backend.failNextPatches([.serverError(EIO)])
        bench.skins.askDelete("sakura", strings: strings("en-US"))
        await bench.skins.answerDelete(true)?.value
        let commands = await bench.commands()
        TestKit.expectEqual(commands, [])
        TestKit.expect(bench.model.failure != nil)
    }

    TestKit.test("skins: the folder the tool names is made and opened") {
        let bench = await SkinBench.make()
        await bench.skins.openSkinsFolder()
        TestKit.expectEqual(bench.opened.count, 1)
        TestKit.expect(FileManager.default.fileExists(atPath: bench.opened.first ?? "/nonexistent"))
    }

    TestKit.test("skins: the helper is run with its arguments, and one that hangs is ended") {
        let folder = makeTemporaryDirectory("skintool")
        let script = folder.appendingPathComponent("tool.sh")
        writeData(Data("#!/bin/sh\nif [ \"$1\" = hang ]; then exec /bin/sleep 60; fi\nprintf '%s;' \"$@\"\necho trouble >&2\nexit 2\n".utf8),
                  to: script)
        chmod(script.path, 0o755)
        let tool = ProcessHelperTool(url: script)
        let answer = await tool.run(["a b", "--json"])
        TestKit.expectEqual(answer?.status, 2)
        TestKit.expectEqual(answer.map { String(decoding: $0.output, as: UTF8.self) }, "a b;--json;")
        TestKit.expectEqual(answer?.message.trimmingCharacters(in: .whitespacesAndNewlines), "trouble")
        let hung = await ProcessHelperTool(url: script, timeout: 0.2).run(["hang"])
        TestKit.expect(hung == nil, "\(String(describing: hung))")
        let missing = await ProcessHelperTool(url: folder.appendingPathComponent("none")).run([])
        TestKit.expect(missing == nil)
        TestKit.expect(ProcessHelperTool.skin(inputMethod: folder) == nil)
        // The tool's own commands and options, as this program uses them.
        let source = readText(TestKit.repositoryRoot + "/tools/zhiyi_skin/skin_tool.cc")
        for word in ["list", "validate", "import", "rename", "remove", "where", "--json", "--replace", "--rename"] {
            TestKit.expect(source.contains("\"\(word)\""), word)
        }
        TestKit.expect(readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/SettingsApp.swift")
            .contains("ProcessHelperTool.skin(inputMethod: $0.url)"))
    }

    TestKit.test("skin views: the buttons and questions are the controller's") {
        let views = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/SkinViews.swift")
        for call in ["skins.setFollowing(on)", "skins.use(chosen)", "skins.use(chosen, dark: false)", "skins.use(chosen, dark: true)",
"skins.startRename(chosen, strings: text.strings)", "skins.askDelete(chosen, strings: text.strings)",
                     "skins.openSkinsFolder()", "skins.importSkin(url)", "skins.answerExists(\"--replace\")", "skins.answerExists(\"--rename\")",
                     "skins.answerExists(nil)", "skins.answerDelete(true)", "skins.answerDelete(false)"] {
            TestKit.expectEqual(views.components(separatedBy: call).count, 2, call)
        }
        let page = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/SkinPage.swift")
        for part in ["SkinList()", ".modifier(SkinDialogs())", ".task { await skins.load() }"] {
            TestKit.expect(page.contains(part), part)
        }
        TestKit.expect(readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/RootView.swift").contains(".environmentObject(files.skins)"))
    }
}
