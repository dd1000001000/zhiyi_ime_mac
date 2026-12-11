// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Models page: what a row shows and writes (Core/ModelRules.swift), the numbers of the text
// before the caret, what the page asks of the input method for a plugin (the consent is the input
// method's own window: nothing here can answer it), a built-in model that is downloaded first, and
// importing, replacing and deleting plugins (Core/ModelsLogic.swift), over FakeBackend.

import Foundation

@MainActor
private final class ModelsBench {
    let fixture: Fixture
    let release = TestRelease()
    let data: PackFolder
    let packs: PackController
    let learning: LearningController
    let voice: VoiceController
    let models: ModelsController
    /// The folders the page asked the system to open.
    var opened: [String] = []

    var model: ConfigModel { fixture.model }
    var backend: FakeBackend { fixture.backend }

    private init(fixture: Fixture, data: PackFolder, translator: Bool, recognizer: Bool) {
        self.fixture = fixture
        self.data = data
        packs = PackController(folder: data, application: PackApplication(), appVersion: "1.8.0", trust: release.trust)
        packs.downloader.retryDelay = .milliseconds(1)
        packs.downloader.idleTimeout = 5
        learning = LearningController(model: fixture.model, packs: packs, hasTranslator: translator)
        voice = VoiceController(model: fixture.model, packs: packs, available: recognizer)
        var record: (@MainActor (URL) -> Bool)?
        models = ModelsController(model: fixture.model, packs: packs, voice: voice, hasTranslator: translator,
                                  requester: fixture.backend, locator: data, openFolder: { record?($0) ?? false },
                                  pollInterval: .milliseconds(1))
        record = { [unowned self] url in
            opened.append(url.path)
            return true
        }
    }

    deinit { release.server.stop() }

    static func make(_ plugins: [FakePlugin] = [], settings: [String: JSONValue] = [:], translator: Bool = true,
                     recognizer: Bool = true, voiceInstalled: [VoiceModelKind] = []) async -> ModelsBench {
        var initial = ConfigSchema.defaultDocument()
        for (key, value) in settings { initial = initial.setting(ConfigKey(key).path, to: value) }
        let fixture = await Fixture.make(initial: initial)
        await fixture.backend.setPlugins(plugins)
        let data = PackFolder()
        for kind in voiceInstalled {
            let folder = data.current.appendingPathComponent("local/\(kind.folderName)", isDirectory: true)
            for (name, bytes) in voiceFiles(kind, size: 20) { writeData(bytes, to: folder.appendingPathComponent("v1/\(name)")) }
            writeData(Data(#"{"version":1,"dir":"v1"}"#.utf8), to: folder.appendingPathComponent("voice.json"))
        }
        let bench = ModelsBench(fixture: fixture, data: data, translator: translator, recognizer: recognizer)
        await bench.packs.load()
        await bench.models.refresh()
        return bench
    }

    func publishVoice(_ kind: VoiceModelKind) {
        let files = voiceFiles(kind, size: 100)
        release.publish(voiceManifest(version: 2, files: files.map { packFile($0.0, $0.1) }), at: "voice/" + kind.manifestName)
        for (name, bytes) in files { release.server.put("voice/" + name, bytes) }
    }

    func choose(_ role: ModelRole, _ value: String) async {
        model.roleBinding("plugins." + role.rawValue).wrappedValue = value
        await models.work?.value
        await fixture.settle()
    }

    func shown(_ role: ModelRole) -> String { models.shown(role) }
    func string(_ key: String) -> String { model.string(key) }
    func bool(_ key: String) -> Bool { model.bool(key) }

    func operations() async -> [String] {
        await backend.requests.filter { $0.kind == .plugin }.compactMap { $0.value.value(at: ["op"])?.stringValue }
            .filter { !["status", "list", "job"].contains($0) }
    }

    /// The patches sent so far, together: what the input method's file got.
    func sent() async -> JSONValue {
        await fixture.settle()
        return await backend.receivedPatches.reduce(JSONValue.object([:])) { MergePatch.apply($1, to: $0) }
    }

    func titles(_ role: ModelRole) -> [String] { models.items(role).map(\.value) }
}

private func plugin(_ id: String, _ declares: [String] = ["rank", "compose", "next"], recorded: Bool = false) -> FakePlugin {
    FakePlugin(id: id, name: id.capitalized, version: "1.0", declares: declares, recorded: recorded)
}

private func keys(_ texts: [LocalText]) -> [String] { texts.compactMap(\.key) }

@MainActor
func registerModelsTests() {
    func english() -> UIStrings { UIStrings.load(language: "en-US", from: URL(fileURLWithPath: TestKit.stagedStringsDirectory)) }

    TestKit.test("models: what a row shows") {
        var document = ConfigSchema.defaultDocument()
        for role in [ModelRole.rank, .compose, .next] { TestKit.expectEqual(ModelRules.value(role, in: document), "") }
        TestKit.expectEqual(ModelRules.value(.translate, in: document), RoleValue.off)
        TestKit.expectEqual(ModelRules.value(.voice, in: document), RoleValue.off)
        document = document.setting(["learning", "translator"], to: .bool(true)).setting(["voice", "enable"], to: .bool(true))
        TestKit.expectEqual(ModelRules.value(.translate, in: document), RoleValue.translator)
        TestKit.expectEqual(ModelRules.value(.voice, in: document), RoleValue.senseVoice)
        document = document.setting(["voice", "model"], to: .string("qwen3-asr"))
        TestKit.expectEqual(ModelRules.value(.voice, in: document), RoleValue.qwen)
        // A plugin only with plugins on and an id that is one.
        document = document.setting(["plugins", "rank"], to: .string("good")).setting(["plugins", "voice"], to: .string("ear"))
        TestKit.expectEqual(ModelRules.value(.rank, in: document), "", "plugins are off")
        document = document.setting(["plugins", "enable"], to: .bool(true))
        TestKit.expectEqual(ModelRules.value(.rank, in: document), "good")
        TestKit.expectEqual(ModelRules.value(.voice, in: document), "ear", "the plugin, not the built-in model")
        document = document.setting(["plugins", "rank"], to: .string("../x"))
        TestKit.expectEqual(ModelRules.value(.rank, in: document), "")
        for id in ["a", "a.b_c-1", String(repeating: "x", count: 64)] { TestKit.expect(ModelRules.isPluginID(id), id) }
        for id in ["", "A", ".a", "a b", "é", String(repeating: "x", count: 65)] { TestKit.expect(!ModelRules.isPluginID(id), id) }
    }

    TestKit.test("models: choosing writes every plugins key as the rows show them, and the built-in switches") {
        let off = ConfigSchema.defaultDocument().setting(["plugins", "rank"], to: .string("stale"))
        func written(_ value: String, _ role: ModelRole, _ document: JSONValue, installed: Bool = true) -> [String: JSONValue] {
            Dictionary(uniqueKeysWithValues: ModelRules.changes(choosing: value, for: role, in: document, installed: installed)
                .map { ($0.0.description, $0.1) })
        }
        let chosen = written("mine", .next, off)
        TestKit.expectEqual(chosen["plugins.next"], .string("mine"))
        TestKit.expectEqual(chosen["plugins.rank"], .string(""), "an id that showed as nothing does not come back")
        TestKit.expectEqual(chosen["plugins.enable"], .bool(true))
        TestKit.expectEqual(written("", .next, off)["plugins.enable"], .bool(false))
        let translator = written(RoleValue.translator, .translate, off)
        TestKit.expectEqual(translator["learning.translator"], .bool(true))
        TestKit.expectEqual(translator["learning.translator_device"], .string("metal"), "a device is named with it")
        let onCPU = off.setting(["learning", "translator_device"], to: .string("cpu"))
        TestKit.expectEqual(written(RoleValue.translator, .translate, onCPU)["learning.translator_device"], nil, "its device stays")
        TestKit.expectEqual(written(RoleValue.translator, .translate, off, installed: false)["learning.translator"], .bool(false))
        TestKit.expectEqual(written("tr", .translate, off)["learning.translator"], .bool(false), "a plugin translates instead")
        let qwen = written(RoleValue.qwen, .voice, off)
        TestKit.expectEqual(qwen["voice.model"], .string("qwen3-asr"))
        TestKit.expectEqual(qwen["voice.enable"], .bool(true))
        TestKit.expectEqual(written(RoleValue.off, .voice, off)["voice.enable"], .bool(false))
        let heard = written("ear", .voice, off, installed: false)
        TestKit.expectEqual(heard["voice.enable"], .bool(true))
        TestKit.expectEqual(heard["voice.model"], nil)
    }

    TestKit.test("models: the number of characters before the caret") {
        let cases: [(String, Int)] = [("200", 200), (" 7 ", 7), ("０１２", 12), ("", 128), ("  ", 128), ("-1", 128), ("12a", 128),
                                      ("1.5", 128), ("1024", 1024), ("1025", 1024), ("999999999999999999999999", 1024), ("0", 0)]
        for (typed, number) in cases { TestKit.expectEqual(ModelRules.contextValue(typed, previous: 128), number, typed) }
        TestKit.expectEqual(ModelRules.contextNote(.rank, number: 170, hasPlugin: false), nil)
        TestKit.expectEqual(ModelRules.contextNote(.rank, number: 171, hasPlugin: false), .key("models.context_builtin_cap", args: ["170"]))
        TestKit.expectEqual(ModelRules.contextNote(.translate, number: 0, hasPlugin: true), .key("models.context_plugin_none"))
        TestKit.expectEqual(ModelRules.contextNote(.compose, number: 900, hasPlugin: true), .key("models.context_plugin", args: ["900"]))
        // The engine's own numbers.
        let budget = readText(TestKit.repositoryRoot + "/engine/include/cxxime/context_budget.h")
        TestKit.expect(budget.contains("kMaxContextChars = \(ModelRules.mostContext)"), "the most the engine takes")
        for number in ModelRules.builtinChars.values { TestKit.expect(budget.contains("\(number)"), "\(number)") }
    }

    TestKit.test("models: a changed number is saved with all four") {
        let bench = await ModelsBench.make()
        TestKit.expectEqual(bench.model.request("context.rank", .int(300)), .done)
        let sent = await bench.sent()
        TestKit.expectEqual(sent, .object(["context": .object(["rank": .int(300), "compose": .int(128), "next": .int(256),
                                                              "translate": .int(32)])]))
        TestKit.expectEqual(bench.model.request("context.rank", .int(2000)), .refused)
    }

    TestKit.test("models: a plugin is chosen after the input method confirmed it") {
        let bench = await ModelsBench.make([plugin("one"), plugin("ear", ["voice"])])
        TestKit.expectEqual(bench.titles(.rank), ["", "one"])
        TestKit.expectEqual(bench.titles(.voice), [RoleValue.off, RoleValue.senseVoice, RoleValue.qwen, "ear"])
        await bench.backend.changePlugins { $0.waits = 2 }
        await bench.choose(.rank, "one")
        let asked = await bench.operations()
        TestKit.expectEqual(asked, ["confirm"], "no voice question for a plugin that is not the voice's")
        TestKit.expectEqual(bench.shown(.rank), "one")
        TestKit.expect(bench.bool("plugins.enable") && !bench.models.busy && !bench.models.waiting)
        let sent = await bench.sent()
        TestKit.expectEqual(sent.value(at: ["plugins"]), .object(["enable": .bool(true), "rank": .string("one")]))
        // The voice row asks the second question too.
        await bench.choose(.voice, "ear")
        let more = await bench.operations()
        TestKit.expectEqual(more, ["confirm", "confirm", "confirm_voice"])
        TestKit.expectEqual(bench.shown(.voice), "ear")
        TestKit.expect(bench.bool("voice.enable"))
        TestKit.expect(!bench.models.needsVoiceConfirmation)
        // Back to the built-in: written at once, nothing asked.
        await bench.choose(.rank, "")
        let after = await bench.operations()
        TestKit.expectEqual(after.count, 3)
        TestKit.expectEqual(bench.shown(.rank), "")
        TestKit.expect(bench.bool("plugins.enable"), "the voice plugin is still chosen")
    }

    TestKit.test("models: a no keeps the previous choice, and no request answers the question") {
        let bench = await ModelsBench.make([plugin("one"), plugin("ear", ["voice"])])
        await bench.backend.changePlugins { $0.refuses = true }
        await bench.choose(.rank, "one")
        TestKit.expectEqual(bench.shown(.rank), "")
        TestKit.expect(bench.models.failure == nil, "the person said no: nothing to add")
        let sent = await bench.sent()
        TestKit.expectEqual(sent, .object([:]))
        // The operations of the page are the input method's list, none of which answers a question.
        let admin = readText(TestKit.repositoryRoot + "/server/src/plugin_admin.cc")
        let client = readText(TestKit.repositoryRoot + "/mac/settings/Sources/Core/ModelsLogic.swift")
        let used = Set(allMatches(#"(?:client\.(?:start|ask)|finish\(client\.start)\("([a-z_]+)""#, in: client).map { $0[1] })
        TestKit.expect(used.count >= 6, "\(used)")
        for operation in used { TestKit.expect(admin.contains("\"\(operation)\""), operation) }
        for word in ["allow", "agree", "answer", "grant"] { TestKit.expect(!used.contains(word)) }
    }

    TestKit.test("models: a voice question that is refused leaves voice input as it was") {
        let bench = await ModelsBench.make([plugin("ear", ["voice"], recorded: true)])
        await bench.backend.changePlugins { $0.refuses = true }
        await bench.choose(.voice, "ear")
        let asked = await bench.operations()
        TestKit.expectEqual(asked, ["confirm", "confirm_voice"])
        TestKit.expectEqual(bench.shown(.voice), RoleValue.off)
        TestKit.expect(!bench.bool("voice.enable"))
    }

    TestKit.test("models: an input method that runs no plugins says why and offers none") {
        let bench = await ModelsBench.make([plugin("one")])
        await bench.backend.changePlugins { $0.unavailable = "not_hardened" }
        await bench.models.refresh()
        TestKit.expectEqual(bench.titles(.rank), [""])
        TestKit.expect(!bench.models.canImport)
        TestKit.expectEqual(ModelRules.unavailable(bench.models.service.reason).key, "mac.models.unavailable_unsigned")
        for (reason, key) in [("disclaim_unavailable", "mac.models.unavailable_system"), ("guard_missing", "mac.models.unavailable_guard"),
                              ("?", "mac.models.unavailable_other")] {
            TestKit.expectEqual(ModelRules.unavailable(reason).key, key)
        }
        // A chosen one stays listed.
        bench.model.receive(external: bench.model.document.setting(["plugins", "rank"], to: .string("one"))
            .setting(["plugins", "enable"], to: .bool(true)))
        TestKit.expectEqual(bench.titles(.rank), ["", "one"])
    }

    TestKit.test("models: a built-in model that is not downloaded is asked about, and used when it is here") {
        let bench = await ModelsBench.make()
        bench.publishVoice(.qwen)
        await bench.choose(.voice, RoleValue.qwen)
        TestKit.expectEqual(bench.models.question?.kind, .download(.voice, RoleValue.qwen))
        TestKit.expectEqual(bench.shown(.voice), RoleValue.off)
        TestKit.expect(bench.models.answerDownload(download: false) == nil)
        TestKit.expectEqual(bench.shown(.voice), RoleValue.off)
        var sent = await bench.sent()
        TestKit.expectEqual(sent, .object([:]), "no means no change")
        await bench.choose(.voice, RoleValue.qwen)
        let task = bench.models.answerDownload(download: true)
        TestKit.expectEqual(bench.shown(.voice), RoleValue.qwen, "shown while it is fetched")
        TestKit.expectEqual(bench.voice.shownModels, [.qwen])
        TestKit.expectEqual(bench.string("voice.model"), "sensevoice", "not written before it is here")
        await task?.value
        await bench.fixture.settle()
        TestKit.expectEqual(bench.string("voice.model"), "qwen3-asr")
        TestKit.expect(bench.bool("voice.enable") && bench.models.pending.isEmpty && bench.voice.pending == nil)
        sent = await bench.sent()
        TestKit.expectEqual(sent.value(at: ["voice"]), .object(["enable": .bool(true), "model": .string("qwen3-asr")]))
    }

    TestKit.test("models: a package picked instead of the download turns the model on when it is imported") {
        let bench = await ModelsBench.make()
        let files = voiceFiles(.senseVoice, size: 100)
        let package = bench.release.package(voiceManifest(version: 2, files: files.map { packFile($0.0, $0.1) }),
                                            name: VoiceModelKind.senseVoice.manifestName, files: files)
        await bench.choose(.voice, RoleValue.senseVoice)
        guard let asked = bench.models.takeDownload() else { return TestKit.fail("no question") }
        TestKit.expect(bench.models.question == nil, "the alert is gone before the file panel")
        let task = bench.models.fetch(asked.role, asked.value, file: package)
        await task?.value
        await bench.fixture.settle()
        TestKit.expectEqual(bench.shown(.voice), RoleValue.senseVoice)
        TestKit.expect(bench.bool("voice.enable") && bench.models.pending.isEmpty)
    }

    TestKit.test("models: choosing something else while a model is fetched means it is not turned on") {
        let bench = await ModelsBench.make()
        bench.publishVoice(.senseVoice)
        await bench.choose(.voice, RoleValue.senseVoice)
        let task = bench.models.answerDownload(download: true)
        await bench.choose(.voice, RoleValue.off)
        await task?.value
        await bench.fixture.settle()
        TestKit.expectEqual(bench.shown(.voice), RoleValue.off)
        TestKit.expect(!bench.bool("voice.enable") && bench.packs.voices[.senseVoice]?.installed != nil)
    }

    TestKit.test("models: a download that fails leaves the previous choice") {
        let bench = await ModelsBench.make(settings: ["voice.enable": .bool(true)], voiceInstalled: [.senseVoice])
        await bench.choose(.voice, RoleValue.qwen)  // nothing is published
        let task = bench.models.answerDownload(download: true)
        await task?.value
        TestKit.expectEqual(bench.shown(.voice), RoleValue.senseVoice)
        TestKit.expect(bench.models.pending.isEmpty)
    }

    TestKit.test("models: without the program a built-in model is not offered") {
        let bench = await ModelsBench.make(translator: false, recognizer: false)
        TestKit.expectEqual(bench.titles(.translate), [RoleValue.off])
        TestKit.expectEqual(bench.titles(.voice), [RoleValue.off])
        TestKit.expect(keys(bench.models.rowNotes(.translate)).contains("mac.learning.no_translator"))
        TestKit.expect(keys(bench.models.rowNotes(.voice)).contains("mac.voice.no_recognizer"))
        await bench.choose(.translate, RoleValue.translator)
        TestKit.expect(bench.models.question == nil && !bench.bool("learning.translator"))
        let stored = await ModelsBench.make(settings: ["learning.translator": .bool(true)], translator: false)
        TestKit.expectEqual(stored.titles(.translate), [RoleValue.off, RoleValue.translator], "the stored choice stays listed")
    }

    TestKit.test("models: with a plugin for translation or voice the built-in model waits") {
        let bench = await ModelsBench.make([plugin("tr", ["translate"], recorded: true), plugin("ear", ["voice"], recorded: true)],
                                           voiceInstalled: [.senseVoice])
        await bench.choose(.translate, "tr")
        await bench.choose(.voice, "ear")
        TestKit.expectEqual(bench.models.translateProvider?.key, "models.plugin_provides_translate")
        TestKit.expectEqual(bench.models.voiceProvider?.key, "models.plugin_provides_voice")
        TestKit.expect(!bench.learning.canPressTranslator && !bench.learning.canImportTranslator)
        TestKit.expect(!bench.voice.canPress(.senseVoice) && !bench.voice.canRemove(.senseVoice) && !bench.voice.canImport)
        // An arriving model changes nothing then.
        bench.packs.events?(.installed(.translator))
        bench.packs.events?(.installed(.voice(.senseVoice)))
        TestKit.expect(!bench.bool("learning.translator"))
        TestKit.expectEqual(bench.shown(.voice), "ear")
        TestKit.expect(bench.voice.notes.isEmpty)
    }

    TestKit.test("models: the Learning page offers the translation plugin's languages, pack or not") {
        var translating = plugin("tr", ["translate"], recorded: true)
        translating.translateSources = ["zh"]
        translating.translateTargets = ["ja", "en"]
        let bench = await ModelsBench.make([translating], settings: ["learning.chinese_target": .string("ja")])
        bench.learning.follow(bench.models.$plugins)
        TestKit.expectEqual(bench.learning.pluginTargets(of: "zh"), [], "not chosen yet")
        TestKit.expect(!bench.learning.missingPacks.isEmpty, "Japanese has no pack and no plugin yet")
        await bench.choose(.translate, "tr")
        TestKit.expectEqual(bench.learning.pluginTargets(of: "zh"), ["ja", "en"], "the manifest's, from the plugin list")
        TestKit.expectEqual(bench.learning.pluginTargets(of: "en"), [], "it does not translate English candidates")
        let menu = LearningMenus.languages(source: "zh", selected: "ja", installed: [], ready: true,
                                           byPlugin: bench.learning.pluginTargets(of: "zh"))
        TestKit.expectEqual(menu.map { "\($0.code)\($0.enabled ? "+" : "-")" },
                            ["+", "en+", "ja+", "ko-", "fr-", "de-", "es-", "ru-"])
        TestKit.expectEqual(menu[2].title, .joined([.key("lang.ja"), .key("learning.by_plugin")], separator: ""))
        TestKit.expectEqual(menu[3].title, .joined([.key("lang.ko"), .key("learning.not_downloaded")], separator: ""))
        TestKit.expect(bench.learning.missingPacks.isEmpty, "nothing is missing: the plugin translates into it")
        // A removed pack leaves a language the plugin has; another falls back to Off.
        bench.learning.handle(.removed(.glossary("zh-ja")))
        TestKit.expectEqual(bench.string("learning.chinese_target"), "ja")
        TestKit.expectEqual(bench.model.request("learning.chinese_target", .string("ko")), .done)
        bench.learning.handle(.removed(.glossary("zh-ko")))
        TestKit.expectEqual(bench.string("learning.chinese_target"), "")
        // Back to no plugin: only installed packs.
        await bench.choose(.translate, RoleValue.off)
        TestKit.expectEqual(bench.learning.pluginTargets(of: "zh"), [])
    }

    TestKit.test("models: a voice plugin with no voice model installed can still be given one") {
        // The input method records through the speech detector of a built-in model's download.
        let bench = await ModelsBench.make([plugin("ear", ["voice"], recorded: true)])
        TestKit.expect(!bench.voice.needsDetector, "no plugin chosen")
        await bench.choose(.voice, "ear")
        bench.publishVoice(.senseVoice)
        TestKit.expect(bench.voice.needsDetector)
        TestKit.expectEqual(keys(bench.voice.notes), ["mac.voice.plugin_no_detector"])
        TestKit.expect(bench.voice.canPress(.senseVoice) && bench.voice.canImport)
        await bench.packs.press(.voice(.senseVoice))?.value
        await bench.fixture.settle()
        TestKit.expect(bench.packs.voices[.senseVoice]?.installed != nil && !bench.voice.needsDetector)
        TestKit.expect(bench.voice.notes.isEmpty)
        // With one installed the models wait for the plugin again; the plugin stays chosen.
        TestKit.expect(!bench.voice.canPress(.senseVoice) && !bench.voice.canImport && !bench.voice.canRemove(.senseVoice))
        TestKit.expectEqual(bench.shown(.voice), "ear")
        // Where nothing can recognize there is nothing to download.
        let without = await ModelsBench.make([plugin("ear", ["voice"], recorded: true)], recognizer: false)
        await without.choose(.voice, "ear")
        TestKit.expect(without.voice.notes.isEmpty && !without.voice.canPress(.senseVoice) && !without.voice.canImport)
    }

    TestKit.test("models: the voice plugin's line says how it recognizes and how long it listens") {
        let strings = english()
        @MainActor func line(stream: Bool, longest: Int, limit: Int = 60) async -> String {
            var ear = plugin("ear", ["voice"], recorded: true)
            ear.voiceStream = stream
            ear.voiceMaxSeconds = longest
            let bench = await ModelsBench.make([ear], settings: ["voice.max_seconds": .int(limit)])
            await bench.choose(.voice, "ear")
            return bench.models.voiceProvider?.resolve(strings) ?? ""
        }
        let final = await line(stream: false, longest: 300)
        TestKit.expect(final.contains("\"Ear\"") && final.contains(strings("models.voice_mode_final")), final)
        TestKit.expect(!final.contains("at most"), final)
        let stream = await line(stream: true, longest: 30)
        TestKit.expect(stream.contains(strings("models.voice_mode_stream")), stream)
        TestKit.expect(stream.hasSuffix(strings.format("models.voice_plugin_max", ["30"])), stream)
        let same = await line(stream: false, longest: 60)
        TestKit.expect(!same.contains("at most"), same)
        let longer = await line(stream: false, longest: 90, limit: 120)
        TestKit.expect(longer.hasSuffix(strings.format("models.voice_plugin_max", ["90"])), longer)
    }

    TestKit.test("models: importing copies the zip into plugins/.incoming and says what happened") {
        let bench = await ModelsBench.make()
        let picked = makeTemporaryDirectory("picked").appendingPathComponent("mine.zip")
        writeData(Data("zip".utf8), to: picked)
        await bench.models.importPlugin(picked)
        let request = await bench.backend.requests.last { $0.value.value(at: ["op"]) == .string("import") }
        TestKit.expectEqual(request?.value.value(at: ["file"]), .string("mine.zip"))
        let copy = bench.data.current.appendingPathComponent("plugins/.incoming/mine.zip")
        TestKit.expectEqual(readData(copy), Data("zip".utf8), "the fake input method leaves it there")
        TestKit.expectEqual(bench.models.note?.key, "models.imported_note")
        TestKit.expectEqual(bench.models.selected, "mine")
        TestKit.expect(!bench.models.busy && bench.models.importing == nil)
        TestKit.expectEqual(bench.models.installedRows.map(\.id), [ModelsController.builtinID, "mine"])
        // The same name again: replace, keep both, or neither.
        await bench.models.importPlugin(picked)
        guard case .exists? = bench.models.question?.kind else { return TestKit.fail("no question") }
        TestKit.expect(!bench.models.canImport)
        await bench.models.answerExists(nil)?.value
        TestKit.expectEqual(bench.models.installedRows.count, 2)
        await bench.models.importPlugin(picked)
        await bench.models.answerExists("keep_both")?.value
        TestKit.expectEqual(bench.models.installedRows.map(\.id), [ModelsController.builtinID, "mine", "mine-2"])
        await bench.models.importPlugin(picked)
        await bench.models.answerExists("replace")?.value
        TestKit.expectEqual(bench.models.note?.key, "models.replaced_note")
        let operations = await bench.operations()
        TestKit.expectEqual(operations, ["import", "import", "import_cancel", "import", "import_commit", "import", "import_commit"])
        // A leading dot is not given to the input method; a long name is cut.
        TestKit.expectEqual(ModelsController.incomingName("..x.zip"), "x.zip")
        TestKit.expect(ModelsController.incomingName(String(repeating: "长", count: 200) + ".zip").utf8.count <= 255)
    }

    TestKit.test("models: replacing a plugin in use asks again, and a no goes back to the built-in model") {
        let bench = await ModelsBench.make([plugin("mine", recorded: true)])
        await bench.choose(.rank, "mine")
        let picked = makeTemporaryDirectory("picked").appendingPathComponent("mine.zip")
        writeData(Data("zip".utf8), to: picked)
        await bench.models.importPlugin(picked)
        await bench.backend.changePlugins { $0.refuses = true }
        await bench.models.answerExists("replace")?.value
        await bench.fixture.settle()
        TestKit.expectEqual(bench.shown(.rank), "")
        TestKit.expectEqual(bench.models.note?.key, "models.replaced_declined")
        TestKit.expect(bench.models.noteIsError)
    }

    TestKit.test("models: deleting asks first, then the input method takes it out of the settings") {
        let bench = await ModelsBench.make([plugin("mine", recorded: true)])
        await bench.choose(.rank, "mine")
        bench.models.select("mine")
        writeData(Data("x".utf8), to: bench.data.current.appendingPathComponent("local/plugin-data/mine/plugin.log"))
        await bench.models.refresh()
        TestKit.expect(bench.models.canOpenData)
        bench.models.openDataFolder()
        TestKit.expectEqual(bench.opened.count, 1)
        bench.models.askDelete()
        let text = bench.models.question?.text.resolve(english()) ?? ""
        TestKit.expect(text.contains("Delete the plugin \"Mine\"") && text.contains("plugin-data/mine"), text)
        await bench.models.answerDelete(false)?.value
        let before = await bench.operations()
        TestKit.expectEqual(before, ["confirm"])
        bench.models.askDelete()
        await bench.models.answerDelete(true)?.value
        TestKit.expectEqual(bench.shown(.rank), "")
        TestKit.expectEqual(bench.models.note?.key, "models.deleted_note")
        TestKit.expectEqual(bench.models.selected, ModelsController.builtinID)
        TestKit.expectEqual(bench.models.installedRows.count, 1)
    }

    TestKit.test("models: reload asks about the chosen plugins and then has them read again") {
        let bench = await ModelsBench.make([plugin("mine", recorded: true), plugin("other")])
        await bench.choose(.next, "mine")
        await bench.models.reloadPlugins()
        let operations = await bench.operations()
        TestKit.expectEqual(operations, ["confirm", "confirm", "reload"])
    }

    TestKit.test("models: the status lines") {
        let bench = await ModelsBench.make([plugin("mine", recorded: true), plugin("new")])
        TestKit.expect(bench.models.statusLines.first.map { $0.resolve(english()) }?.hasPrefix("Zhiyi built-in") == true)
        await bench.choose(.rank, "mine")
        await bench.backend.changePlugins { store in
            store.states = ["mine": .object(["state": .string("running"), "calls": .int(7), "p50_ms": .double(12.6)])]
        }
        await bench.models.refresh()
        bench.models.select("new")
        let lines = bench.models.statusLines.map { $0.resolve(english()) }
        TestKit.expectEqual(lines.first, "new: " + english()("models.state_not_used"))
        TestKit.expectEqual(lines.dropFirst().first, "mine: running, 7 requests, median 13 ms")
        for (args, expected) in [
            ((false, true, true, false, "", false), ModelRules.LineState.invalid),
            ((true, false, false, false, "", false), .notUsed),
            ((true, false, true, false, "", false), .needsConsent),
            ((true, true, true, false, "needs_consent", false), .needsConsent),
            ((true, true, true, false, "idle", true), .needsVoiceAck),
            ((true, false, true, true, "running", false), .consentWithdrawn),
            ((true, true, true, false, "disabled", false), .host("disabled")),
        ] {
            TestKit.expectEqual(ModelRules.lineState(valid: args.0, granted: args.1, chosen: args.2, withdrawn: args.3,
                                                     hostState: args.4, needsVoiceAck: args.5), expected, "\(args)")
        }
    }

    TestKit.test("models: errors are said in words") {
        let strings = english()
        for code in ["busy", "unavailable", "bad_file", "zip", "no_manifest", "invalid", "io", "not_found", "bad_id", "unreadable",
                     "unusable", "too_long", "changed", "no_confirmation", "not_saved", "needs_consent", "not_voice",
                     "replace_failed", "trash_failed", "patch_failed", "stopped", "failed", "something_new"] {
            for operation in ["import", "confirm", "delete", "reload"] {
                let message = ModelRules.message(for: PluginError(code: code, detail: "D"), operation: operation, name: "N")
                guard let text = message?.resolve(strings) else { TestKit.fail("\(code) says nothing"); continue }
                TestKit.expect(!text.isEmpty && !text.contains("models.") && !text.contains("{"), "\(code)/\(operation): \(text)")
            }
        }
        for code in ["declined", "cancelled"] {
            TestKit.expect(ModelRules.message(for: PluginError(code: code), operation: "confirm", name: "N") == nil)
        }
    }

    TestKit.test("models: the code signature is said as the input method's question says it") {
        let question = readText(TestKit.repositoryRoot + "/mac/ime/App/PluginConfirmation.swift")
        let directory = URL(fileURLWithPath: TestKit.stagedStringsDirectory)
        for state in ["apple", "untrusted", "adhoc", "unsigned", "invalid"] {
            var details = PluginDetails(.object(["signature": .object(["state": .string(state)])]))
            for language in ["zh-CN", "en-US"] {
                let strings = UIStrings.load(language: language, from: directory)
                let line = ModelRules.signature(details)[0].resolve(strings)
                TestKit.expect(question.contains("\"\(line)\""), "\(state) in \(language): \(line)")
            }
            details.quarantined = true
            TestKit.expect(keys(ModelRules.signature(details)).contains("mac.models.signature_downloaded"))
        }
        let signed = PluginDetails(.object(["signature": .object(["state": .string("signed"), "signer": .string("A B"),
                                                                  "team": .string("T1")])]))
        TestKit.expectEqual(ModelRules.signature(signed)[0].resolve(english()), "Code signature: A B (team T1)")
        TestKit.expectEqual(ModelRules.sizeText(48_000), "47 KB")
        TestKit.expectEqual(ModelRules.sizeText(3_000_000), "3 MB")
    }

    TestKit.test("models views: the questions are the controller's, and none of them allows a plugin") {
        let views = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/ModelsViews.swift")
        for call in ["models.answerDownload(download: true)", "models.askDelete()", "models.reloadPlugins()", "models.confirmVoice()",
                     "models.showDetails()", "models.openPluginsFolder()", "models.openDataFolder()", "models.importPlugin(url)",
                     "models.answerExists(\"replace\")", "models.answerExists(\"keep_both\")", "models.answerDelete(true)",
                     "models.takeDownload()", "models.fetch(asked.role, asked.value, file: url)"] {
            TestKit.expectEqual(views.components(separatedBy: call).count, 2, call)
        }
        for rule in [".disabled(!models.canImport)", ".disabled(!models.canDelete)", ".disabled(!models.canReload)",
                     ".disabled(!models.canInspect)", ".disabled(!models.canOpenData)"] {
            TestKit.expectEqual(views.components(separatedBy: rule).count, 2, rule)
        }
        let page = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/ModelsPage.swift")
        for part in ["ModelsIntro()", "InstalledModels()", "MicrophoneSection()", ".modifier(ModelsDialogs())",
                     "await models.refresh()"] {
            TestKit.expect(page.contains(part), part)
        }
        let app = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/RootView.swift")
        TestKit.expect(app.contains(".environmentObject(files.models)"))
    }
}
