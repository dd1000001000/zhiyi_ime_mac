// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Models page: what a row shows and writes (Core/ModelRules.swift), the numbers of the text
// before the caret, what the page asks of the input method for a plugin (the consent is the input
// method's own window: nothing here can answer it), the rules of Windows 1.8.2 (notes 19: the rows
// only choose, R1-R8), and importing, replacing and deleting plugins (Core/ModelsLogic.swift), over
// FakeBackend.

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

    // Windows 1.8.2: the translation and voice rows show the choice (choice_value), not the switch;
    // there is no "Not used" any more.
    TestKit.test("models: what a row shows") {
        var document = ConfigSchema.defaultDocument()
        for role in [ModelRole.rank, .compose, .next] { TestKit.expectEqual(ModelRules.value(role, in: document), "") }
        TestKit.expectEqual(ModelRules.value(.translate, in: document), RoleValue.translator, "the choice while it is off")
        TestKit.expectEqual(ModelRules.value(.voice, in: document), RoleValue.senseVoice)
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
        // A paused plugin is the choice while its switch is off.
        let paused = ConfigSchema.defaultDocument().setting(["plugins", "translate_paused"], to: .string("tr"))
        TestKit.expectEqual(ModelRules.value(.translate, in: paused), "tr")
        for id in ["a", "a.b_c-1", String(repeating: "x", count: 64)] { TestKit.expect(ModelRules.isPluginID(id), id) }
        for id in ["", "A", ".a", "a b", "é", String(repeating: "x", count: 65)] { TestKit.expect(!ModelRules.isPluginID(id), id) }
    }

    TestKit.test("models: a word row writes every plugins key as the rows show them") {
        let off = ConfigSchema.defaultDocument().setting(["plugins", "rank"], to: .string("stale"))
        func written(_ value: String, _ role: ModelRole, _ document: JSONValue) -> [String: JSONValue] {
            Dictionary(uniqueKeysWithValues: ModelRules.wordRowChanges(choosing: value, for: role, in: document)
                .map { ($0.0.description, $0.1) })
        }
        let chosen = written("mine", .next, off)
        TestKit.expectEqual(chosen["plugins.next"], .string("mine"))
        TestKit.expectEqual(chosen["plugins.rank"], .string(""), "an id that showed as nothing does not come back")
        TestKit.expectEqual(chosen["plugins.enable"], .bool(true))
        TestKit.expectEqual(written("", .next, off)["plugins.enable"], nil, "nothing on: it stays off")
        TestKit.expect(chosen.keys.allSatisfy { $0.hasPrefix("plugins.") }, "\(chosen.keys)")
        // Taking a plugin away (a replaced one not confirmed again) clears it everywhere, the paused
        // keys too, and leaves the switches.
        let kept = ConfigSchema.defaultDocument().setting(["plugins", "enable"], to: .bool(true))
            .setting(["plugins", "rank"], to: .string("mine")).setting(["plugins", "voice_paused"], to: .string("mine"))
        let cleared = Dictionary(uniqueKeysWithValues: ModelRules.clearing("mine", in: kept).map { ($0.0.description, $0.1) })
        TestKit.expectEqual(cleared["plugins.rank"], .string(""))
        TestKit.expectEqual(cleared["plugins.voice_paused"], .string(""))
        TestKit.expectEqual(cleared["plugins.enable"], .bool(false))
        TestKit.expectEqual(cleared["voice.enable"], nil)
    }

    TestKit.test("models: the switch moves a plugin to and from the paused key, and plugins.enable follows") {
        func apply(_ edits: [(ConfigKey, JSONValue)], to document: JSONValue) -> JSONValue {
            edits.reduce(document) { $0.setting($1.0.path, to: $1.1) }
        }
        let using = ConfigSchema.defaultDocument().setting(["plugins", "enable"], to: .bool(true))
            .setting(["plugins", "translate"], to: .string("tr"))
        TestKit.expect(ModelRules.featureOn(.translate, in: using))
        TestKit.expectEqual(ModelRules.choiceValue(.translate, in: using), "tr")
        let switchedOff = ModelRules.settingFeature(.translate, on: false, in: using)
        let off = apply(switchedOff.edits, to: using)
        TestKit.expectEqual(off.value(at: ["plugins", "translate"]), .string(""))
        TestKit.expectEqual(off.value(at: ["plugins", "translate_paused"]), .string("tr"))
        TestKit.expectEqual(off.value(at: ["plugins", "enable"]), .bool(false))
        TestKit.expect(!ModelRules.featureOn(.translate, in: off))
        TestKit.expectEqual(ModelRules.choiceValue(.translate, in: off), "tr", "the choice is not the switch")
        let switchedOn = ModelRules.settingFeature(.translate, on: true, in: off, defaultDevice: "metal")
        TestKit.expect(!switchedOn.startsTranslator, "the plugin translates")
        let on = apply(switchedOn.edits, to: off)
        TestKit.expectEqual(on.value(at: ["plugins", "translate"]), .string("tr"))
        TestKit.expectEqual(on.value(at: ["plugins", "translate_paused"]), .string(""))
        TestKit.expectEqual(on.value(at: ["plugins", "enable"]), .bool(true))
        // The built-in translator: a device is named with it (R4), and the caller tries it.
        let builtin = ModelRules.settingFeature(.translate, on: true, in: ConfigSchema.defaultDocument(), defaultDevice: "metal")
        TestKit.expect(builtin.startsTranslator)
        let named = apply(builtin.edits, to: ConfigSchema.defaultDocument())
        TestKit.expectEqual(named.value(at: ["learning", "translator"]), .bool(true))
        TestKit.expectEqual(named.value(at: ["learning", "translator_device"]), .string("metal"))
        // An old file kept ids under a switched-off plugins.enable: the switch does not wake them.
        let old = ConfigSchema.defaultDocument().setting(["plugins", "voice"], to: .string("ear")).setting(["plugins", "rank"], to: .string("r"))
        let woken = apply(ModelRules.settingFeature(.voice, on: true, in: old).edits, to: old)
        TestKit.expectEqual(woken.value(at: ["plugins", "voice"]), .string(""))
        TestKit.expectEqual(woken.value(at: ["plugins", "rank"]), .string(""))
        TestKit.expectEqual(woken.value(at: ["plugins", "enable"]), .bool(false))
        TestKit.expectEqual(woken.value(at: ["voice", "enable"]), .bool(true))
        // Only the keys of R8.
        let allowed = Set(ModelRole.allCases.map(\.pluginKey) + ModelFeature.allCases.map(\.pausedKey)
            + [ModelRules.enable, LearningKeys.translator, LearningKeys.device, VoiceKeys.enable, VoiceKeys.model])
        for edits in [switchedOff.edits, switchedOn.edits, builtin.edits] {
            TestKit.expect(edits.allSatisfy { allowed.contains($0.0) }, "\(edits.map(\.0))")
        }
    }

    TestKit.test("models: choosing writes only the choice, and R6 falls back to a downloaded built-in model") {
        func apply(_ edits: [(ConfigKey, JSONValue)], to document: JSONValue) -> JSONValue {
            edits.reduce(document) { $0.setting($1.0.path, to: $1.1) }
        }
        let start = ConfigSchema.defaultDocument()
        // Off: a plugin goes to the paused key and the switch stays off.
        let pausedChoice = apply(ModelRules.writingChoice(.voice, "ear", in: start).edits, to: start)
        TestKit.expectEqual(pausedChoice.value(at: ["plugins", "voice_paused"]), .string("ear"))
        TestKit.expectEqual(pausedChoice.value(at: ["plugins", "voice"]), .string(""))
        TestKit.expect(!ModelRules.featureOn(.voice, in: pausedChoice))
        TestKit.expectEqual(ModelRules.choiceValue(.voice, in: pausedChoice), "ear")
        // A built-in model clears both, and names the voice model.
        let qwen = apply(ModelRules.writingChoice(.voice, RoleValue.qwen, in: pausedChoice).edits, to: pausedChoice)
        TestKit.expectEqual(qwen.value(at: ["plugins", "voice_paused"]), .string(""))
        TestKit.expectEqual(qwen.value(at: ["voice", "model"]), .string("qwen3-asr"))
        TestKit.expectEqual(ModelRules.choiceValue(.voice, in: qwen), RoleValue.qwen)
        // On: the built-in translator chosen turns learning.translator on; a plugin turns it off.
        let translating = apply(ModelRules.settingFeature(.translate, on: true, in: start, defaultDevice: "metal").edits, to: start)
        let plugin = apply(ModelRules.writingChoice(.translate, "tr", in: translating).edits, to: translating)
        TestKit.expectEqual(plugin.value(at: ["plugins", "translate"]), .string("tr"))
        TestKit.expectEqual(plugin.value(at: ["learning", "translator"]), .bool(false))
        TestKit.expect(ModelRules.featureOn(.translate, in: plugin))
        let back = ModelRules.writingChoice(.translate, RoleValue.translator, in: plugin, defaultDevice: "metal")
        TestKit.expect(back.startsTranslator)
        TestKit.expectEqual(apply(back.edits, to: plugin).value(at: ["learning", "translator"]), .bool(true))
        // R6, voice: the one voice.model names first, then the other; the switch as it was.
        let voiceOn = apply(ModelRules.settingFeature(.voice, on: true, in: qwen).edits, to: qwen)
        let toQwen = ModelRules.fallingBack(.voice, in: voiceOn) { $0 == RoleValue.qwen || $0 == RoleValue.senseVoice }
        TestKit.expectEqual(toQwen.to, RoleValue.qwen)
        let toOther = ModelRules.fallingBack(.voice, in: voiceOn) { $0 == RoleValue.senseVoice }
        TestKit.expectEqual(toOther.to, RoleValue.senseVoice)
        let other = apply(toOther.edits, to: voiceOn)
        TestKit.expectEqual(other.value(at: ["voice", "model"]), .string("sensevoice"))
        TestKit.expectEqual(other.value(at: ["voice", "enable"]), .bool(true))
        let none = ModelRules.fallingBack(.voice, in: voiceOn) { _ in false }
        TestKit.expectEqual(none.to, "")
        TestKit.expectEqual(apply(none.edits, to: voiceOn).value(at: ["voice", "enable"]), .bool(false), "nothing to fall back to: off")
        // A delete takes a plugin out of the paused keys too.
        TestKit.expect(ModelRules.names("ear", in: pausedChoice))
        TestKit.expect(!ModelRules.names("ear", in: qwen))
    }

    TestKit.test("models: the built-in translator taking over gets a device Mac knows (R4)") {
        func apply(_ edits: [(ConfigKey, JSONValue)], to document: JSONValue) -> JSONValue {
            edits.reduce(document) { $0.setting($1.0.path, to: $1.1) }
        }
        // R6, translation: a plugin in use with no device named (only a plugin ever used) is gone;
        // the downloaded built-in translator takes over, with the default device, and is on.
        let pluginOnly = ConfigSchema.defaultDocument().setting(["plugins", "enable"], to: .bool(true))
            .setting(["plugins", "translate"], to: .string("tr"))
        TestKit.expect(ModelRules.featureOn(.translate, in: pluginOnly))
        let fixed = ModelRules.fallingBack(.translate, in: pluginOnly, defaultDevice: "metal") { $0 == RoleValue.translator }
        TestKit.expectEqual(fixed.to, RoleValue.translator)
        let after = apply(fixed.edits, to: pluginOnly)
        TestKit.expectEqual(after.value(at: ["learning", "translator"]), .bool(true))
        TestKit.expectEqual(after.value(at: ["learning", "translator_device"]), .string("metal"))
        TestKit.expect(ModelRules.featureOn(.translate, in: after), "translation stays on")
        // A device from a Windows backup (a GPU name) starts nothing on Mac: the switch is off,
        // and turning it on or choosing the built-in translator writes a device Mac knows.
        let windows = ConfigSchema.defaultDocument().setting(["learning", "translator_device"], to: .string("NVIDIA X"))
        let windowsOn = windows.setting(["learning", "translator"], to: .bool(true))
        TestKit.expect(!ModelRules.featureOn(.translate, in: windowsOn), "a device Mac does not know translates nothing")
        let switched = apply(ModelRules.settingFeature(.translate, on: true, in: windows, defaultDevice: "metal").edits, to: windows)
        TestKit.expectEqual(switched.value(at: ["learning", "translator_device"]), .string("metal"))
        TestKit.expect(ModelRules.featureOn(.translate, in: switched))
        let viaPlugin = windows.setting(["plugins", "enable"], to: .bool(true)).setting(["plugins", "translate"], to: .string("tr"))
        let chosen = apply(ModelRules.writingChoice(.translate, RoleValue.translator, in: viaPlugin, defaultDevice: "metal").edits,
                           to: viaPlugin)
        TestKit.expectEqual(chosen.value(at: ["learning", "translator_device"]), .string("metal"))
        // Kept when Mac knows it.
        let cpu = ConfigSchema.defaultDocument().setting(["learning", "translator_device"], to: .string("cpu"))
        let cpuOn = apply(ModelRules.settingFeature(.translate, on: true, in: cpu, defaultDevice: "metal").edits, to: cpu)
        TestKit.expectEqual(cpuOn.value(at: ["learning", "translator_device"]), .string("cpu"))
    }

    // Windows 1.9.4: a menu with the engine's steps, shown only for a plugin.
    TestKit.test("models: the text before the caret is chosen in steps") {
        // The engine's own.
        let budget = readText(TestKit.repositoryRoot + "/engine/include/cxxime/context_budget.h")
        let list = ModelRules.contextSteps.dropLast().map(String.init).joined(separator: ", ")
        TestKit.expect(budget.contains("kContextSteps[] = {\(list), kMaxContextChars};"), "kContextSteps")
        TestKit.expect(budget.contains("kMaxContextChars = \(ModelRules.contextSteps.last!);"), "the most the engine takes")
        for (number, step) in [(-1, 0), (0, 0), (31, 0), (32, 32), (170, 128), (255, 128), (256, 256), (1023, 512), (1024, 1024), (9999, 1024)] {
            TestKit.expectEqual(ModelRules.contextStep(number), step, "\(number)")
        }
        TestKit.expectEqual(ModelRules.contextTitle(0), .key("models.context_none"))
        TestKit.expectEqual(ModelRules.contextTitle(64), .key("models.context_chars", args: ["64"]))

        // A number of an older file shows on its step and stays in the file until one is chosen.
        let bench = await ModelsBench.make([plugin("one", recorded: true), plugin("ear", ["voice"])], settings: ["context.rank": .int(200)])
        TestKit.expect(!bench.models.choosesContext(.rank), "the built-in model's is fixed")
        TestKit.expectEqual(bench.models.rowNotes(.rank), [.key("models.rank_hint")])
        await bench.choose(.rank, "one")
        TestKit.expect(bench.models.choosesContext(.rank) && !bench.models.choosesContext(.compose))
        let binding = bench.model.contextBinding(ConfigKey("context.rank"))
        TestKit.expectEqual(binding.wrappedValue, 128)
        TestKit.expectEqual(bench.model.int("context.rank"), 200)
        TestKit.expectEqual(bench.models.rowNotes(.rank).last, .key("models.context_plugin", args: ["128"]))
        binding.wrappedValue = 0
        TestKit.expectEqual(bench.model.int("context.rank"), 0)
        TestKit.expectEqual(bench.models.rowNotes(.rank).last, .key("models.context_plugin_none"))
        await bench.choose(.voice, "ear")
        TestKit.expect(!bench.models.choosesContext(.voice), "voice reads no text")
    }

    TestKit.test("models: a changed number is saved with all four") {
        let bench = await ModelsBench.make()
        bench.model.contextBinding(ConfigKey("context.rank")).wrappedValue = 512
        let sent = await bench.sent()
        TestKit.expectEqual(sent, .object(["context": .object(["rank": .int(512), "compose": .int(128), "next": .int(256),
                                                              "translate": .int(32)])]))
        TestKit.expectEqual(bench.model.request("context.rank", .int(2000)), .refused)
    }

    TestKit.test("models: a plugin is chosen after the input method confirmed it") {
        let bench = await ModelsBench.make([plugin("one"), plugin("ear", ["voice"])])
        TestKit.expectEqual(bench.titles(.rank), ["", "one"])
        // R1: what can be used, then the chosen built-in model that is not downloaded ("Not chosen").
        TestKit.expectEqual(bench.titles(.voice), ["ear", RoleValue.senseVoice])
        TestKit.expect(bench.models.items(.voice).last?.placeholder == true)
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
        // R7: the choice only; voice input is off, so the plugin waits in plugins.voice_paused.
        TestKit.expect(!bench.bool("voice.enable"))
        TestKit.expectEqual(bench.string("plugins.voice_paused"), "ear")
        TestKit.expect(!bench.models.needsVoiceConfirmation)
        // Back to the built-in: written at once, nothing asked.
        await bench.choose(.rank, "")
        let after = await bench.operations()
        TestKit.expectEqual(after.count, 3)
        TestKit.expectEqual(bench.shown(.rank), "")
        TestKit.expect(!bench.bool("plugins.enable"), "a paused plugin runs nothing")
        // The switch of the Voice input page puts it back.
        TestKit.expect(bench.models.setFeature(.voice, on: true))
        TestKit.expect(bench.bool("voice.enable") && bench.bool("plugins.enable"))
        TestKit.expectEqual(bench.string("plugins.voice"), "ear")
    }

    // ST04, Windows 1.8.2 (general.js): the General page says which model serves each of the three,
    // and that a plugin ranking or composing is not covered by the switches there.
    TestKit.test("models: the General page's now-using line and the plugin note") {
        let bench = await ModelsBench.make([plugin("one"), plugin("two")])
        let strings = english()
        @MainActor func line() -> String { bench.models.usingLaya.resolve(strings) }
        let builtin = strings("models.builtin")
        TestKit.expectEqual(line(), strings("models.now_using_laya").replacingOccurrences(of: "{0}", with: builtin)
            .replacingOccurrences(of: "{1}", with: builtin).replacingOccurrences(of: "{2}", with: builtin))
        TestKit.expect(bench.models.pluginOwnsLaya == nil, "nothing to say with the built-in model")
        await bench.choose(.next, "two")
        TestKit.expect(line().contains("Two") && bench.models.pluginOwnsLaya == nil, "next words are not the switches' concern")
        await bench.choose(.rank, "one")
        await bench.choose(.compose, "one")
        TestKit.expectEqual(bench.models.pluginOwnsLaya, .filled("models.plugin_owns_laya", [.joined([.literal("One")], separator: "")]),
                            "one plugin named once")
        await bench.choose(.compose, "two")
        TestKit.expectEqual(bench.models.pluginOwnsLaya?.resolve(strings),
                            strings("models.plugin_owns_laya").replacingOccurrences(of: "{0}", with: "One" + strings("models.name_sep") + "Two"))
        let page = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/GeneralPage.swift")
        TestKit.expect(page.contains("LayaUsingLine()"))
        let views = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/ModelsViews.swift")
        TestKit.expect(views.contains("router.show(.models, anchor: \"model-rank\")"))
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
        TestKit.expectEqual(bench.shown(.voice), RoleValue.senseVoice)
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

    // R1, R5 (notes 19): a model that is not downloaded is not offered and nothing asks to download
    // it; a download chooses nothing and turns nothing on, and the page says what is left to do.
    TestKit.test("models: only downloaded models are offered, and a download chooses nothing") {
        let bench = await ModelsBench.make()
        TestKit.expectEqual(bench.titles(.voice), [RoleValue.senseVoice])
        let row = bench.models.row(.voice)
        // Nothing can serve (paintRow: none before notChosen): no menu, and the way to the models.
        TestKit.expect(row.notChosen && !row.usable && row.usableCount == 0 && row.none && !row.plain)
        TestKit.expectEqual(bench.models.rowWarnings(.voice).map(\.text), [.key("models.none_usable_voice")])
        TestKit.expectEqual(bench.models.rowWarnings(.voice).first?.action, .go(.voice, anchor: "voice-models"))
        TestKit.expectEqual(bench.models.usingText(.voice),
                            .joined([.filled("models.now_using", [.shortName(.key("models.row_sensevoice"))]),
                                     .key("models.not_downloaded_mark")], separator: ""))
        TestKit.expectEqual(bench.models.usingHints(.voice).map(\.text), [.key("models.need_download_voice")])
        // R3: the switch waits for the model.
        TestKit.expect(!bench.models.canSwitchOn(.voice) && !bench.model.isEnabled("voice.enable"))
        TestKit.expect(!bench.models.setFeature(.voice, on: true))
        bench.model.featureBinding("voice.enable").wrappedValue = true
        TestKit.expect(!bench.bool("voice.enable"), "the switch of the page does the same")
        await bench.choose(.voice, RoleValue.qwen)
        TestKit.expect(bench.models.question == nil, "no download question")
        var sent = await bench.sent()
        TestKit.expectEqual(sent, .object([:]))
        // Qwen arrives: offered, not chosen; the page says to choose it and to switch on.
        bench.publishVoice(.qwen)
        await bench.packs.press(.voice(.qwen))?.value
        await bench.fixture.settle()
        TestKit.expectEqual(bench.titles(.voice), [RoleValue.qwen, RoleValue.senseVoice])
        TestKit.expectEqual(bench.shown(.voice), RoleValue.senseVoice)
        TestKit.expect(!bench.bool("voice.enable"))
        // Two usable entries now... one: Qwen offered, SenseVoice "Not chosen" (a menu, R1).
        TestKit.expect(!bench.models.row(.voice).none && !bench.models.row(.voice).plain)
        TestKit.expectEqual(bench.models.rowWarnings(.voice).map(\.text), [.key("models.builtin_not_downloaded"), .key("models.feature_off_voice")])
        TestKit.expectEqual(bench.models.featureNotes[.voice],
                            ModelRowNote(text: .joined([.key("models.downloaded_choose"), .key("models.downloaded_switch_on")], separator: ""),
                                         action: .go(.models, anchor: "model-voice")))
        sent = await bench.sent()
        TestKit.expectEqual(sent, .object([:]), "a download writes nothing")
        // "Use this" changes the choice only (R7); then the switch can be turned on.
        bench.models.useVoiceModel(.qwen)
        TestKit.expectEqual(bench.shown(.voice), RoleValue.qwen)
        TestKit.expect(!bench.bool("voice.enable"))
        TestKit.expect(bench.model.isEnabled("voice.enable"))
        bench.model.featureBinding("voice.enable").wrappedValue = true
        TestKit.expect(bench.model.featureBinding("voice.enable").wrappedValue && bench.bool("voice.enable"))
        sent = await bench.sent()
        TestKit.expectEqual(sent.value(at: ["voice"]), .object(["enable": .bool(true), "model": .string("qwen3-asr")]))
        // The chosen model arriving while the switch is off: only "turn it on".
        let chosen = await ModelsBench.make(settings: ["voice.model": .string("qwen3-asr")])
        chosen.publishVoice(.qwen)
        await chosen.packs.press(.voice(.qwen))?.value
        TestKit.expectEqual(chosen.models.featureNotes[.voice]?.text, .key("models.downloaded_switch_on_only"))
    }

    // R6 (fall_back): a chosen built-in model that is removed hands over to the other downloaded one,
    // or turns its feature off; a plugin that is gone keeps its place with "Fix".
    TestKit.test("models: a removed or missing choice falls back, and says so") {
        let bench = await ModelsBench.make(settings: ["voice.enable": .bool(true), "voice.model": .string("qwen3-asr")],
                                           voiceInstalled: [.senseVoice, .qwen])
        TestKit.expectEqual(bench.titles(.voice), [RoleValue.senseVoice, RoleValue.qwen])
        TestKit.expect(bench.voice.inUse(.qwen) && bench.voice.canUse(.senseVoice) && !bench.voice.canUse(.qwen))
        bench.packs.askRemove(.voice(.qwen))
        TestKit.expectEqual(bench.packs.question?.text,
                            .filled("voice.remove_model_confirm", [.shortName(.key("models.row_qwen"))]))
        await bench.packs.answer(true)?.value
        await bench.fixture.settle()
        TestKit.expectEqual(bench.shown(.voice), RoleValue.senseVoice)
        TestKit.expect(bench.bool("voice.enable"))
        TestKit.expectEqual(bench.models.featureNotes[.voice]?.text,
                            .joined([.filled("models.switched_to", [.shortName(.key("models.row_sensevoice"))]),
                                     .key("models.switched_no_live")], separator: ""))
        bench.packs.askRemove(.voice(.senseVoice))
        await bench.packs.answer(true)?.value
        await bench.fixture.settle()
        TestKit.expect(!bench.bool("voice.enable"), "nothing to fall back to: off")
        TestKit.expectEqual(bench.models.featureNotes[.voice]?.text, .key("models.fallback_off_voice"))
        // The translator removed while translation is on: off.
        let translating = await ModelsBench.make(settings: ["learning.translator": .bool(true),
                                                            "learning.translator_device": .string("metal")])
        translating.packs.events?(.removed(.translator))
        TestKit.expect(!translating.bool("learning.translator"))
        TestKit.expectEqual(translating.models.featureNotes[.translate]?.text, .key("models.fallback_off_translate"))
        // A chosen plugin that is gone stays listed, marked, with "Fix".
        let gone = await ModelsBench.make(settings: ["plugins.enable": .bool(true), "plugins.voice": .string("ear"),
                                                     "voice.enable": .bool(true)], voiceInstalled: [.senseVoice])
        TestKit.expect(gone.models.row(.voice).gone)
        TestKit.expectEqual(gone.models.items(.voice).last?.gone, true)
        TestKit.expectEqual(gone.models.rowWarnings(.voice).first, ModelRowNote(text: .key("models.gone_hint"), action: .fix))
        gone.models.fix(.voice)
        await gone.fixture.settle()
        TestKit.expectEqual(gone.shown(.voice), RoleValue.senseVoice)
        TestKit.expect(gone.bool("voice.enable"))
        TestKit.expectEqual(gone.string("plugins.voice"), "")
    }

    // plugins.missing says it already: no "(missing)" after it.
    TestKit.test("models: a chosen plugin that cannot be used is marked once") {
        var broken = plugin("broken")
        broken.error = "bad_json"
        let bench = await ModelsBench.make([broken, plugin("other", ["next"])],
                                           settings: ["plugins.enable": .bool(true), "plugins.voice": .string("ear"),
                                                      "voice.enable": .bool(true)])
        let strings = english()
        for role in [ModelRole.rank, .convert, .correct, .remember, .advancedRank, .advancedNext] {
            for id in ["ghost", "broken", "other"] where !(id == "other" && role == .advancedNext) {
                bench.model.set(role.pluginKey, .string(id))
                let last = bench.models.items(role).last
                TestKit.expect(last?.value == id && last?.gone == true, "\(role) \(id)")
                TestKit.expectEqual(last?.title.resolve(strings), "\(id) (unavailable)", "\(role)")
            }
        }
        // "Now using" has its own mark: with it, the id alone, or the name of one that is there.
        TestKit.expectEqual(bench.models.usingText(.voice).resolve(strings), "Now using: ear (missing)")
        bench.model.set(ModelRole.voice.pluginKey, .string("other"))
        TestKit.expectEqual(bench.models.usingText(.voice).resolve(strings), "Now using: Other (missing)")
    }

    TestKit.test("models: without the program a built-in model is not offered") {
        let bench = await ModelsBench.make(translator: false, recognizer: false, voiceInstalled: [.senseVoice])
        TestKit.expectEqual(bench.titles(.translate), [RoleValue.translator])
        TestKit.expect(bench.models.items(.translate)[0].placeholder, "shown, not offered")
        TestKit.expectEqual(bench.titles(.voice), [RoleValue.senseVoice])
        TestKit.expect(!bench.models.row(.voice).usable)
        TestKit.expect(keys(bench.models.rowNotes(.translate)).contains("mac.learning.no_translator"))
        TestKit.expect(keys(bench.models.rowNotes(.voice)).contains("mac.voice.no_recognizer"))
        TestKit.expect(!bench.models.canSwitchOn(.translate) && !bench.models.canSwitchOn(.voice))
        // A switch that is on stays as it is: it can be turned off.
        let stored = await ModelsBench.make(settings: ["learning.translator": .bool(true), "learning.translator_device": .string("metal")],
                                            translator: false)
        TestKit.expect(stored.models.canSwitchOn(.translate))
        TestKit.expect(stored.models.setFeature(.translate, on: false) && !stored.bool("learning.translator"))
    }

    // Windows 1.8.2 (translator_view, voice_model_view): the built-in models' cards are managed whatever
    // is chosen; an arriving model changes nothing (R5).
    TestKit.test("models: with a plugin for translation or voice the built-in models stay managed") {
        let bench = await ModelsBench.make([plugin("tr", ["translate"], recorded: true), plugin("ear", ["voice"], recorded: true)],
                                           settings: ["voice.enable": .bool(true)], voiceInstalled: [.senseVoice])
        await bench.choose(.translate, "tr")
        await bench.choose(.voice, "ear")
        TestKit.expectEqual(bench.models.translateProvider, nil, "translation is off: the plugin waits")
        TestKit.expectEqual(bench.string("plugins.translate_paused"), "tr")
        TestKit.expectEqual(bench.models.voiceProvider?.key, "models.plugin_provides_voice")
        TestKit.expect(bench.learning.canPressTranslator && bench.learning.canImport && bench.learning.translatorNotUsed)
        TestKit.expect(bench.voice.canPress(.senseVoice) && bench.voice.canRemove(.senseVoice) && bench.voice.canImport)
        TestKit.expect(bench.voice.canUse(.senseVoice), "the built-in model can be chosen back")
        bench.packs.events?(.installed(.translator))
        bench.packs.events?(.installed(.voice(.senseVoice)))
        TestKit.expect(!bench.bool("learning.translator"))
        TestKit.expectEqual(bench.shown(.voice), "ear")
        TestKit.expect(bench.voice.notes.isEmpty)
        TestKit.expectEqual(bench.models.usingHints(.voice).map(\.text), [.key("models.plugin_private_voice")])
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
        // Chosen while translation is off: its languages are offered, marked (learning.target_translate_off).
        TestKit.expectEqual(bench.learning.pluginTargets(of: "zh"), ["ja", "en"])
        let off = LearningMenus.languages(source: "zh", selected: "ja", installed: [], ready: true,
                                          byPlugin: bench.learning.pluginTargets(of: "zh"), translationOff: true)
        TestKit.expectEqual(off[2].title, .joined([.key("lang.ja"), .key("learning.by_plugin"), .key("learning.target_translate_off")],
                                                  separator: ""))
        TestKit.expect(bench.models.setFeature(.translate, on: true))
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
        // Back to no plugin (translation off, the plugin taken out): only installed packs.
        TestKit.expect(bench.models.setFeature(.translate, on: false))
        bench.model.writeModelChoice(ModelRules.clearing("tr", in: bench.model.document))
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
        // The plugin stays chosen (R5).
        TestKit.expectEqual(bench.shown(.voice), "ear")
        // Where nothing can recognize there is nothing to download.
        let without = await ModelsBench.make([plugin("ear", ["voice"], recorded: true)], recognizer: false)
        await without.choose(.voice, "ear")
        TestKit.expectEqual(keys(without.voice.notes), ["mac.voice.no_recognizer"])
        TestKit.expect(!without.voice.canPress(.senseVoice) && !without.voice.canImport)
    }

    TestKit.test("models: the voice plugin's line says how it recognizes and how long it listens") {
        let strings = english()
        @MainActor func line(stream: Bool, longest: Int, limit: Int? = 60) async -> String {
            var ear = plugin("ear", ["voice"], recorded: true)
            ear.voiceStream = stream
            ear.voiceMaxSeconds = longest
            let bench = await ModelsBench.make([ear], settings: limit.map { ["voice.max_seconds": .int($0)] } ?? [:])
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
        // Nothing in the document: the engine's default, 120 since Windows 1.9.4.
        TestKit.expectEqual((try? JSONValue.parse(readText(TestKit.repositoryRoot + "/data/default.json")))?.value(at: ["voice", "max_seconds"]), .int(120))
        let unset = await line(stream: false, longest: 90, limit: nil), whole = await line(stream: false, longest: 120, limit: nil)
        TestKit.expect(unset.hasSuffix(strings.format("models.voice_plugin_max", ["90"])), unset)
        TestKit.expect(!whole.contains("at most"), whole)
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

    // Windows 1.9.1 (issue #95, web_api_models.cc row_off, builtin_running): each word row follows its
    // General page switch, which holds the built-in model and the row's plugin alike.
    TestKit.test("models: the word rows follow their General page switches") {
        let bench = await ModelsBench.make([plugin("mine", recorded: true)])
        let strings = english()
        @MainActor func set(_ key: String, _ on: Bool) async {
            TestKit.expect(bench.model.set(ConfigKey(key), .bool(on)), key)
            await bench.fixture.settle()
        }
        @MainActor func builtin() -> InstalledModelRow { bench.models.installedRows[0] }
        @MainActor func lines() -> [String] { bench.models.statusLines.map { $0.resolve(strings) } }
        let off = { (role: ModelRole) in LocalText.filled("models.used_off", [.key(role.titleKey)]) }
        // The word rows of a "used for" list (the translation and voice rows depend on the models installed).
        let words = { (uses: [LocalText]) in
            uses.filter { use in ![ModelRole.translate, .voice].contains { use == .key($0.titleKey) || use == off($0) } }
        }
        // A build without the model has the three switches off (default.mac.json): the built-in model is idle.
        TestKit.expect(!ModelRules.builtinWordModelRunning(in: bench.model.document))
        TestKit.expectEqual(builtin().unused, .key("models.used_not_running"))
        TestKit.expectEqual(words(builtin().usedFor), [off(.rank), off(.compose), off(.next)],
                            "the rows are listed, switched off")
        TestKit.expectEqual(bench.models.statusLines.first,
                            .joined([.key("models.status_builtin"), .key("models.builtin_not_running")], separator: " "))
        // Next words alone runs it (the engine loads the model for next words alone).
        await set("laya.next_words", true)
        TestKit.expect(ModelRules.builtinWordModelRunning(in: bench.model.document))
        TestKit.expectEqual(builtin().unused, .literal("—"))
        TestKit.expectEqual(words(builtin().usedFor), [off(.rank), off(.compose), .key(ModelRole.next.titleKey)])
        TestKit.expectEqual(bench.models.statusLines.first, .joined([.key("models.status_builtin")], separator: " "))
        // A plugin for word choice: with the switch off it is not asked, and the page says so.
        await set("laya.next_words", false)
        await set("laya.rank", true)
        await bench.choose(.rank, "mine")
        TestKit.expectEqual(bench.shown(.rank), "mine")
        TestKit.expect(!ModelRules.builtinWordModelRunning(in: bench.model.document), "the plugin serves the only row on")
        TestKit.expect(bench.models.fallbackText != nil, "the plugin serves word choice")
        TestKit.expect(!lines().contains(strings("plugins.rank_off")))
        TestKit.expectEqual(bench.models.installedRows[1].usedFor, [.key(ModelRole.rank.titleKey)])
        await set("laya.rank", false)
        TestKit.expect(lines().contains(strings("plugins.rank_off")), "\(lines())")
        TestKit.expect(!lines().contains(strings("plugins.compose_off")) && !lines().contains(strings("plugins.next_words_off")))
        TestKit.expectEqual(bench.models.installedRows[1].usedFor, [off(.rank)])
        TestKit.expect(bench.models.fallbackText == nil, "a row switched off is served by nothing")
        await bench.choose(.compose, "mine")
        await bench.choose(.next, "mine")
        for key in ["plugins.rank_off", "plugins.compose_off", "plugins.next_words_off"] {
            TestKit.expect(lines().contains(strings(key)), key)
        }
        await set("laya.compose", true)
        TestKit.expect(!lines().contains(strings("plugins.compose_off")) && bench.models.fallbackText != nil)
        TestKit.expectEqual(words(builtin().usedFor), [], "every word row has the plugin")
        TestKit.expectEqual(builtin().unused, .key("models.used_not_running"))
    }

    TestKit.test("models: the status lines") {
        let bench = await ModelsBench.make([plugin("mine", recorded: true), plugin("new")])
        TestKit.expect(bench.models.statusLines.first.map { $0.resolve(english()) }?.hasPrefix("Zhiyi built-in") == true)
        await bench.choose(.rank, "mine")
        await bench.backend.changePlugins { store in
            store.states = ["mine": .object(["state": .string("running"), "calls": .int(7), "p50_ms": .double(12.6),
                                             "p95_ms": .int(40)])]
        }
        await bench.models.refresh()
        bench.models.select("new")
        let lines = bench.models.statusLines.map { $0.resolve(english()) }
        TestKit.expectEqual(lines.first, "new: " + english()("models.state_not_used"))
        // The median and the 95th percentile, as the Windows 1.9.0 line (plugins.status_calls).
        TestKit.expectEqual(lines.dropFirst().first, "mine: running, 7 requests, median 13 ms, 95% 40 ms")
        await bench.backend.changePlugins { store in
            store.states = ["mine": .object(["state": .string("running"), "calls": .int(2), "p50_ms": .int(5)])]
        }
        await bench.models.refresh()
        TestKit.expectEqual(bench.models.statusLines.map { $0.resolve(english()) }.dropFirst().first,
                            "mine: running, 2 requests, median 5 ms, 95% 0 ms", "an older input method without p95_ms")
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

    // MARK: The functions of 高级模型 (Windows 1.9.4)

    TestKit.test("models: a function's row offers the plugins that can do it, and not the Models page's again") {
        let bench = await ModelsBench.make([plugin("all", ["rank", "next", "convert", "correct", "remember"], recorded: true),
                                            plugin("words", ["rank", "next"], recorded: true)],
                                           settings: ["playground.uni.enable": .bool(true)])
        for role in [ModelRole.convert, .correct, .remember] { TestKit.expectEqual(bench.titles(role), ["", "all"], role.rawValue) }
        TestKit.expectEqual(bench.titles(.advancedRank), ["", "all", "words"])
        TestKit.expect(bench.models.ownRow(.convert).shown && bench.models.ownRow(.advancedNext).shown)
        await bench.choose(.rank, "words")
        TestKit.expectEqual(bench.titles(.advancedRank), ["", "all"], "it is asked already")
        TestKit.expectEqual(bench.titles(.advancedNext), ["", "all", "words"], "only for word choice")
        await bench.choose(.advancedRank, "all")
        TestKit.expect(bench.models.ownRow(.advancedRank).note == nil && bench.models.choosesContext(.advancedRank))
        // The Models page takes the same plugin later.
        await bench.choose(.rank, "all")
        TestKit.expectEqual(bench.titles(.advancedRank), ["", "all", "words"])
        TestKit.expectEqual(bench.models.ownRow(.advancedRank).note, .key("playground.uni.same_model"))
        TestKit.expect(!bench.models.choosesContext(.advancedRank), "asked once, with the Models page's number")
        // Nothing to choose: no row. A chosen plugin that is gone keeps it.
        await bench.backend.setPlugins([])
        await bench.models.refresh()
        TestKit.expect(!bench.models.ownRow(.convert).shown && bench.models.ownRow(.advancedRank).shown)
        // Windows 1.9.5 says that it is gone, not only that it cannot be used.
        TestKit.expectEqual(bench.models.ownProblem(.advancedRank), .key("playground.uni.own_missing"))
        // Refused while the main switch is off.
        await bench.backend.setPlugins([plugin("all", ["convert"], recorded: true)])
        await bench.models.refresh()
        bench.model.set("playground.uni.enable", .bool(false))
        await bench.choose(.convert, "all")
        TestKit.expectEqual(bench.shown(.convert), "")
    }

    TestKit.test("models: 高级选词 and 高级联想 need a consent that names the text after the caret") {
        var old = plugin("mine", ["rank", "next", "convert"], recorded: true)
        old.afterRecorded = false
        let bench = await ModelsBench.make([old], settings: ["playground.uni.enable": .bool(true)])
        await bench.backend.changePlugins { $0.refuses = true }
        await bench.choose(.convert, "mine")
        TestKit.expectEqual(bench.shown(.convert), "mine", "the old consent covers it")
        TestKit.expectEqual(bench.models.ownProblem(.convert), nil)
        await bench.choose(.advancedRank, "mine")
        TestKit.expectEqual(bench.shown(.advancedRank), "", "asked again, and refused")
        // Set by hand or by an earlier version: the page says so, and "Reload" asks.
        bench.model.set("plugins.advanced_next", .string("mine"))
        TestKit.expectEqual(bench.models.ownProblem(.advancedNext), .key("playground.uni.own_unconfirmed"))
        await bench.backend.changePlugins { $0.refuses = false }
        await bench.models.reloadPlugins()
        TestKit.expectEqual(bench.models.ownProblem(.advancedNext), nil)
        await bench.choose(.advancedRank, "mine")
        TestKit.expectEqual(bench.shown(.advancedRank), "mine")
        let after = await bench.backend.requests.filter { $0.kind == .plugin && $0.value.value(at: ["op"]) == .string("confirm") }
            .map { $0.value.value(at: ["after"]) == .bool(true) }
        TestKit.expectEqual(after, [false, true, true, true])
    }

    TestKit.test("models: a plugin's trouble and unused answers are said, on its line and for the function") {
        let bench = await ModelsBench.make([plugin("mine", ["rank", "convert", "correct"], recorded: true)],
                                           settings: ["playground.uni.enable": .bool(true)])
        await bench.choose(.convert, "mine")
        await bench.choose(.correct, "mine")
        let strings = english()
        @MainActor func say(_ entry: String) async -> String {
            let state = SocketTest.json(entry)
            await bench.backend.changePlugins { $0.states = ["mine": state] }
            await bench.models.refresh()
            return bench.models.statusLines.map { $0.resolve(strings) }.first { $0.hasPrefix("mine: ") } ?? ""
        }
        var line = await say(#"{"state":"running","calls":3,"p50_ms":5,"p95_ms":9,"last_error":"HTTP 401","trouble":{"convert":"key","correct":"key"},"unused":{"convert":{"count":2,"reason":"x"},"correct":{"count":1}}}"#)
        TestKit.expectEqual(line, "mine: running, 3 requests, median 5 ms, 95% 9 ms, 3 answers not used (wrong key: HTTP 401)")
        TestKit.expectEqual(bench.models.ownProblem(.convert), .key("plugins.error_key"))
        line = await say(#"{"state":"running","trouble":{"convert":"timeout","rank":"new_reason"}}"#)
        TestKit.expectEqual(line, "mine: running (error, timed out)", "in the rows' order; a reason of a later version is an error")
        TestKit.expectEqual(bench.models.ownProblem(.correct), nil, "only what fails says so")
        _ = await say(#"{"state":"disabled","trouble":{"convert":"stopped"}}"#)
        TestKit.expectEqual(bench.models.ownProblem(.convert), .key("playground.uni.own_stopped"))
        _ = await say(#"{"state":"needs_consent"}"#)
        TestKit.expectEqual(bench.models.ownProblem(.convert), .key("playground.uni.own_unconfirmed"))
        // The host's names (server/src/plugin_host).
        for reason in ModelRules.troubleReasons { TestKit.expect(strings.resolution(of: "plugins.error_" + reason).layer != nil, reason) }
    }

    TestKit.test("models: the list says a plugin's functions of 高级模型, and that they are off") {
        let bench = await ModelsBench.make([plugin("mine", ["rank", "next", "correct", "convert"], recorded: true)],
                                           settings: ["playground.uni.enable": .bool(true), "languages.cycle": .array([.string("zh-Hans")])])
        let row = { @MainActor in bench.models.installedRows[1] }
        TestKit.expectEqual(row().capabilities, [.key("models.rank"), .key("models.next"), .key("playground.uni.mixed"), .key("playground.uni.correct")],
                            "高级选词 is word choice again")
        TestKit.expectEqual(bench.models.installedRows[0].capabilities.count, 5)
        await bench.choose(.correct, "mine")
        await bench.choose(.convert, "mine")
        TestKit.expectEqual(row().usedFor, [.filled("models.used_off", [.key("playground.uni.mixed")]),
                                            .filled("models.used_off", [.key("playground.uni.correct")])])
        bench.model.set("playground.uni.correct.enable", .bool(true))
        TestKit.expectEqual(row().usedFor.last, .key("playground.uni.correct"))
        TestKit.expect(bench.models.fallbackText == nil, "the Models page's rows only")
        // Deleted: out of these rows too.
        bench.models.select("mine")
        bench.models.askDelete()
        await bench.models.answerDelete(true)?.value
        TestKit.expect(bench.shown(.correct) == "" && bench.shown(.convert) == "" && !bench.bool("plugins.enable"))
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
        for call in ["models.askDelete()", "models.reloadPlugins()", "models.confirmVoice()",
                     "models.showDetails()", "models.openPluginsFolder()", "models.openDataFolder()", "models.importPlugin(url)",
                     "models.answerExists(\"replace\")", "models.answerExists(\"keep_both\")", "models.answerDelete(true)",
                     "models.fix(role)", "router.show(page, anchor: anchor)"] {
            TestKit.expectEqual(views.components(separatedBy: call).count, 2, call)
        }
        for rule in [".disabled(!models.canImport)", ".disabled(!models.canDelete)", ".disabled(!models.canReload)",
                     ".disabled(!models.canInspect)", ".disabled(!models.canOpenData)"] {
            TestKit.expectEqual(views.components(separatedBy: rule).count, 2, rule)
        }
        // Windows 1.8.2: no download question; the built-in models and the microphone are on the
        // Learning and Voice input pages.
        TestKit.expect(!views.contains("answerDownload") && !views.contains("takeDownload"))
        let page = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/ModelsPage.swift")
        for part in ["ModelsIntro()", "InstalledModels()", "ModelRoleRow(role: .translate).searchAnchor(\"model-translate\")", ".modifier(ModelsDialogs())",
                     "await models.refresh()"] {
            TestKit.expect(page.contains(part), part)
        }
        TestKit.expect(!page.contains("MicrophoneSection()") && !page.contains("VoiceModelRows()"))
        let voicePage = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/VoicePage.swift")
        for part in ["MicrophoneSection()", "VoiceModelRows()", "model.featureBinding(\"voice.enable\")", ".disabled(!model.isEnabled(\"voice.enable\"))",
                     "SwitchKeysCard(page: .voice)", "ModelUsingLine(role: .voice)"] {
            TestKit.expect(voicePage.contains(part), part)
        }
        let app = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/RootView.swift")
        TestKit.expect(app.contains(".environmentObject(files.models)"))
        TestKit.expect(app.contains("case .voice: VoicePage()"))
    }
}
