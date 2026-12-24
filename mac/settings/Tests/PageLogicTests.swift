// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Core/PageLogic.swift: what the controls of the pages do (greying out, confirmations, list
// toggles, font sizes, buttons, the save before quitting), and the Localizer.

import Foundation

@MainActor
func registerPageLogicTests() {
    TestKit.test("page logic: which controls are greyed out, and by which switch of their own page") {
        // Windows 1.9.1 (issue #95): "exact pinyin first" needs word choice or sentences, where the
        // pick goes needs word choice; next words has no master switch any more.
        let guarded: [String: [String]] = [
            "engine.shuangpin_scheme": ["engine.input_style"], "english.correction": ["english.word_mode"],
            "engine.fuzzy_groups": ["engine.fuzzy_pinyin"], "phrases.builtin_date": ["phrases.enable"],
            "phrases.builtin_time": ["phrases.enable"], "phrases.builtin_week": ["phrases.enable"],
            "laya.exact_pinyin_first": ["laya.rank", "laya.compose"], "laya.promote_position": ["laya.rank"],
            "learning.translator_device": ["learning.translator"],
            "style.expand_on_down": ["style.layout"],
        ]
        for spec in ConfigSchema.specs {
            // Windows 1.9.3: every method an AI app may call, by the switch above them.
            let mcp = spec.key.description.hasPrefix("playground.mcp.methods.") ? ["playground.mcp.enable"] : []
            TestKit.expectEqual(ControlRules.guardKeys(of: spec.key).map(\.description), guarded[spec.key.description] ?? mcp,
                                "guard of \(spec.key)")
            for guarding in ControlRules.guardKeys(of: spec.key) {
                TestKit.expectEqual(PageRegistry.page(editing: guarding), PageRegistry.page(editing: spec.key),
                                    "\(spec.key) is greyed out by a key of another page")
            }
        }
        let f = await Fixture.make()
        // The defaults: full pinyin, words, fuzzy on, phrases on.
        TestKit.expect(!f.model.isEnabled("engine.shuangpin_scheme"), "the scheme only matters for shuangpin")
        for key in ["english.correction", "engine.fuzzy_groups", "phrases.builtin_date", "phrases.builtin_time",
                    "phrases.builtin_week", "theme", "engine.input_style", "phrases.enable"] {
            TestKit.expect(f.model.isEnabled(key), "\(key) usable with the defaults")
        }
        f.model.set("engine.input_style", .string("shuangpin"))
        TestKit.expect(f.model.isEnabled("engine.shuangpin_scheme"))
        f.model.set("engine.input_style", .string("wubi"))
        TestKit.expect(!f.model.isEnabled("engine.shuangpin_scheme"))
        f.model.set("english.word_mode", .bool(false))
        TestKit.expect(!f.model.isEnabled("english.correction"))
        f.model.set("engine.fuzzy_pinyin", .bool(false))
        TestKit.expect(!f.model.isEnabled("engine.fuzzy_groups"))
        f.model.set("phrases.enable", .bool(false))
        for key in ["phrases.builtin_date", "phrases.builtin_time", "phrases.builtin_week"] {
            TestKit.expect(!f.model.isEnabled(key), "\(key) greyed out while phrases are off")
        }
        TestKit.expect(f.model.isEnabled("phrases.enable"), "the switch itself never is")
        TestKit.expect(f.model.isEnabled("engine.fuzzy_pinyin"))
        TestKit.expect(f.model.isEnabled("english.word_mode"))
        f.model.set("phrases.enable", .bool(true))
        TestKit.expect(f.model.isEnabled("phrases.builtin_week"))
        // Aux codes are off by default: nothing to show then (their switch is on the General page).
        TestKit.expect(!f.model.isEnabled("advanced.aux_code_show"))
        for key in ["advanced.aux_code_key", "advanced.aux_code_match"] {
            TestKit.expect(f.model.isEnabled(key), "\(key) can be set before aux codes are on")
        }
        f.model.set("advanced.aux_code", .bool(true))
        TestKit.expect(f.model.isEnabled("advanced.aux_code_show"))
        // Down opens the panel of the horizontal box only; the vertical box keeps the value, greyed
        // (lists_view_model.cc enabled).
        TestKit.expect(!f.model.isEnabled("style.expand_on_down"), "vertical by default")
        TestKit.expect(f.model.bool("style.expand_on_down"))
        f.model.set("style.layout", .string("horizontal"))
        TestKit.expect(f.model.isEnabled("style.expand_on_down"))
        f.model.set("style.expand_on_down", .bool(false))
        f.model.set("style.layout", .string("vertical"))
        TestKit.expect(!f.model.isEnabled("style.expand_on_down") && !f.model.bool("style.expand_on_down"), "the value stays")
    }

    TestKit.test("page logic: allowing the input log asks first and changes nothing until it is confirmed") {
        for spec in ConfigSchema.specs {
            for value in [JSONValue.bool(true), .bool(false)] {
                TestKit.expectEqual(ControlRules.needsConfirmation(spec.key, to: value),
                                    spec.key.description == "privacy.collect_input" && value == .bool(true),
                                    "\(spec.key) = \(value)")
            }
        }
        let unloaded = await Fixture.make(load: false)
        TestKit.expectEqual(unloaded.model.request("privacy.collect_input", .bool(true)), .refused, "nothing loaded")
        let f = await Fixture.make()
        let before = f.model.document
        TestKit.expectEqual(f.model.request("privacy.collect_input", .bool(true)), .needsConfirmation)
        TestKit.expectEqual(f.model.document, before, "nothing changed")
        TestKit.expect(!f.model.hasUnsavedChanges)
        TestKit.expectEqual(f.clock.pendingCount, 0)
        TestKit.expectEqual(f.model.request("privacy.collect_input", .int(1)), .refused, "not a value of the key")
        TestKit.expectEqual(f.model.request("privacy.collect_input", .bool(false)), .done, "off never asks")
        await f.settle()
        TestKit.expectEqual(await f.patchCount(), 0, "nothing was sent")
        // The confirmation dialog sets it (and joins the program).
        TestKit.expect(f.model.set("privacy.collect_input", .bool(true)))
        TestKit.expect(f.model.bool("privacy.collect_input") && f.model.bool("privacy.experience_program"))
        TestKit.expectEqual(f.model.request("privacy.collect_input", .bool(true)), .done, "already on: nothing to ask")
        TestKit.expectEqual(f.model.request("privacy.collect_input", .bool(false)), .done)
        TestKit.expect(!f.model.bool("privacy.collect_input"))
        // Every other edit is made at once.
        TestKit.expectEqual(f.model.request("privacy.experience_program", .bool(false)), .done)
        TestKit.expectEqual(f.model.request("theme", .string("moon_dark")), .done)
        TestKit.expectEqual(f.model.string("theme"), "moon_dark")
        TestKit.expectEqual(f.model.request("theme", .string("nope")), .refused)
        TestKit.expectEqual(f.model.request("laya.threads", .int(2)), .refused, "a key no page edits")
    }

    TestKit.test("page logic: the fuzzy regions are those of fuzzy_regions.h, and the last pair is not unchecked") {
        // The masks of kFuzzyRegions (z_zh 0x01 ... wang_huang 0x200, config.h FuzzyGroup).
        func mask(_ groups: [String]) -> Int {
            groups.reduce(0) { $0 | (1 << ConfigSchema.fuzzyGroups.firstIndex(of: $1)!) }
        }
        TestKit.expectEqual(FuzzyRules.regions.map { mask($0.groups) }, [367, 360, 119, 359, 111])
        let header = readText(TestKit.repositoryRoot + "/settings/fuzzy_regions.h")
        for region in FuzzyRules.regions { TestKit.expect(header.contains("\"\(region.titleKey)\""), region.titleKey) }
        TestKit.expect(header.contains("kRetroflexPairs | kFuzzyNL | kFuzzyFH | kNasalPairs"), "southwest")
        let f = await Fixture.make()
        TestKit.expect(f.model.setMember("engine.fuzzy_groups", "n_l", isOn: true))
        TestKit.expect(!f.model.setMember("engine.fuzzy_groups", "n_l", isOn: false),
                       "no pair at all is refused (basic_view_model.cc, Windows 1.8.3): the switch turns fuzzy off")
        TestKit.expectEqual(f.model.stringList("engine.fuzzy_groups"), ["n_l"])
    }

    TestKit.test("page logic: the fuzzy list shows a region or a saved preset, keeps Custom, and saves and deletes presets") {
        let mine = FuzzyPreset(name: "我的", groups: ["n_l", "l_r"])
        let southwest = FuzzyRules.regions[0].groups
        TestKit.expectEqual(FuzzyRules.choice(for: [], presets: [mine]), .custom, "empty settings open as Custom")
        TestKit.expectEqual(FuzzyRules.choice(for: southwest.reversed(), presets: [mine]), .region(0))
        TestKit.expectEqual(FuzzyRules.choice(for: ["l_r", "n_l"], presets: [mine]), .preset("我的"))
        TestKit.expectEqual(FuzzyRules.choice(for: ["z_zh"], presets: [mine]), .custom)
        let selection = FuzzySelection()
        TestKit.expectEqual(selection.shown(groups: ["z_zh"], presets: [mine]), .custom)
        TestKit.expectEqual(selection.choose(.region(1), groups: ["z_zh"], presets: [mine]), FuzzyRules.regions[1].groups)
        TestKit.expectEqual(selection.shown(groups: FuzzyRules.regions[1].groups, presets: [mine]), .region(1))
        TestKit.expectEqual(selection.choose(.custom, groups: FuzzyRules.regions[1].groups, presets: [mine]), ["z_zh"],
                            "Custom brings back the checks it stood for")
        // A change from elsewhere starts again from what has the pairs.
        TestKit.expectEqual(selection.shown(groups: ["n_l", "l_r"], presets: [mine]), .preset("我的"))
        selection.deleted(keeping: ["n_l", "l_r"])
        TestKit.expectEqual(selection.shown(groups: ["n_l", "l_r"], presets: []), .custom, "a deleted preset keeps its checks as Custom")
        // The save row (fuzzy.js noteName / savePreset).
        TestKit.expectEqual(FuzzyRules.saveNote(name: "x", groups: [], presets: []).noteKey, "fuzzy.preset_empty")
        TestKit.expect(!FuzzyRules.saveNote(name: "x", groups: [], presets: []).canSave)
        TestKit.expect(!FuzzyRules.saveNote(name: " \u{3000}", groups: ["z_zh"], presets: []).canSave, "a blank name")
        TestKit.expectEqual(FuzzyRules.saveNote(name: " 我的 ", groups: ["z_zh"], presets: [mine]).noteKey, "fuzzy.preset_replace")
        let full = (1...ConfigSchema.maxFuzzyPresets).map { FuzzyPreset(name: "p\($0)", groups: ["z_zh"]) }
        TestKit.expectEqual(FuzzyRules.saveNote(name: "new", groups: ["z_zh"], presets: full).noteKey, "fuzzy.preset_full")
        TestKit.expect(FuzzyRules.saveNote(name: "p3", groups: ["c_ch"], presets: full).canSave, "replacing needs no room")
        TestKit.expectEqual(FuzzyRules.saving(name: " 我的", groups: ["z_zh"], presets: [mine, FuzzyPreset(name: "b", groups: ["f_h"])])?.map(\.groups),
                            [["z_zh"], ["f_h"]], "replaced in its place")
        TestKit.expectEqual(FuzzyRules.saving(name: "b", groups: ["s_sh", "c_ch"], presets: [mine])?.last,
                            FuzzyPreset(name: "b", groups: ["c_ch", "s_sh"]))
        // What is saved is what the engine takes.
        let f = await Fixture.make()
        let list = FuzzyRules.saving(name: "b", groups: ["s_sh"], presets: [mine])!
        TestKit.expect(f.model.set("engine.fuzzy_presets", FuzzyRules.json(list)))
        TestKit.expectEqual(FuzzyPreset.list(f.model.value(ConfigKey("engine.fuzzy_presets"))), list)
    }

    TestKit.test("page logic: a fuzzy pair toggle keeps the engine's order, whatever order the clicks come in") {
        let f = await Fixture.make()
        for group in ConfigSchema.fuzzyGroups.reversed() { TestKit.expect(f.model.setMember("engine.fuzzy_groups", group, isOn: true)) }
        TestKit.expectEqual(f.model.stringList("engine.fuzzy_groups"), ConfigSchema.fuzzyGroups)
        f.model.setMember("engine.fuzzy_groups", "n_l", isOn: false)
        f.model.setMember("engine.fuzzy_groups", "z_zh", isOn: false)
        TestKit.expectEqual(f.model.stringList("engine.fuzzy_groups"),
                            ConfigSchema.fuzzyGroups.filter { $0 != "n_l" && $0 != "z_zh" })
        f.model.setMember("engine.fuzzy_groups", "z_zh", isOn: true)
        TestKit.expectEqual(f.model.stringList("engine.fuzzy_groups").first, "z_zh", "back in its place")
        TestKit.expect(f.model.setMember("engine.fuzzy_groups", "z_zh", isOn: true), "twice is once")
        TestKit.expectEqual(f.model.stringList("engine.fuzzy_groups").filter { $0 == "z_zh" }.count, 1)
        TestKit.expect(!f.model.setMember("engine.fuzzy_groups", "zz_zh", isOn: true), "not a pair")
        TestKit.expect(!f.model.setMember("theme", "moon_dark", isOn: true), "not a list")
        let bare = await Fixture.make()
        bare.model.setMember("engine.fuzzy_groups", "wang_huang", isOn: true)
        bare.model.setMember("engine.fuzzy_groups", "c_ch", isOn: true)
        bare.model.setMember("engine.fuzzy_groups", "an_ang", isOn: true)
        await bare.settle()
        TestKit.expectEqual(await bare.backend.config.value(at: ["engine", "fuzzy_groups"]),
                            .array(["c_ch", "an_ang", "wang_huang"].map(JSONValue.string)))
    }

    TestKit.test("page logic: each font size choice writes its own point size") {
        let f = await Fixture.make()
        for choice in FontSizeChoice.allCases {
            TestKit.expect(f.model.setFontSize("style.font_point", choice))
            TestKit.expectEqual(f.model.int("style.font_point"), choice.point, "\(choice)")
            TestKit.expectEqual(f.model.fontSize("style.font_point"), choice)
        }
        TestKit.expectEqual(Set(FontSizeChoice.allCases.map(\.point)).count, 6, "six different sizes")
        let odd = await Fixture.make(initial: ConfigSchema.defaultDocument().setting(["style", "font_point"], to: .int(13)))
        TestKit.expectEqual(odd.model.fontSize("style.font_point"), .medium, "a stored 13 lights medium")
        await f.settle()
        TestKit.expectEqual(await f.backend.config.value(at: ["style", "font_point"]), .int(FontSizeChoice.xxlarge.point), "the last one written")
    }

    TestKit.test("page logic: a button performs its action, and a failure is reported") {
        let f = await Fixture.make()
        TestKit.expect(await f.model.perform(.clearLearningData))
        TestKit.expect(f.model.failure == nil)
        await f.backend.failNextAction(.errno(EIO, path: "/x"))
        TestKit.expect(!(await f.model.perform(.deleteExperienceRecords)))
        TestKit.expectEqual(f.model.failure?.error, .errno(EIO, path: "/x"))
        TestKit.expectEqual(await f.backend.performedActions, [.clearLearningData, .deleteExperienceRecords])
        TestKit.expectEqual(await f.patchCount(), 0, "an action is not a configuration value")
    }

    TestKit.test("page logic: quitting saves what is not saved first, and quits at once when nothing is") {
        let f = await Fixture.make()
        var done = 0
        TestKit.expect(!f.model.finishBeforeQuit { done += 1 }, "nothing to save: quit now")
        await f.yieldALot()
        TestKit.expectEqual(done, 0, "and nothing is called later")
        await f.backend.hold()
        f.model.set("theme", .string("moon_dark"))
        TestKit.expect(f.model.finishBeforeQuit { done += 1 }, "an edit the debounce has not sent: quit later")
        await f.waitForPatches(1)
        await f.yieldALot()
        TestKit.expectEqual(done, 0, "not before the save ended")
        f.model.set("engine.page_size", .int(9))   // and one more while the quit waits
        await f.backend.release()
        TestKit.expect(await eventually { done == 1 }, "the quit goes on after the save")
        TestKit.expectEqual(await f.backend.config.value(at: ["theme"]), .string("moon_dark"))
        TestKit.expectEqual(await f.backend.config.value(at: ["engine", "page_size"]), .int(9))
        TestKit.expect(!f.model.hasUnsavedChanges && !f.model.isSaving)
        // A save in flight with nothing unsaved also waits: the user undid the edit it carries, so
        // the window equals what the backend confirmed last, but the save will confirm the edit.
        await f.backend.hold()
        f.model.set("theme", .string("moon_light"))
        f.clock.advance(by: 0.3)
        await f.waitForPatches(3)
        f.model.set("theme", .string("moon_dark"))   // undone while the save is out
        TestKit.expect(f.model.isSaving && !f.model.hasUnsavedChanges, "precondition: in flight, nothing unsaved")
        TestKit.expect(f.model.finishBeforeQuit { done += 1 }, "quit later: a save is in flight")
        await f.yieldALot()
        TestKit.expectEqual(done, 1, "not before the save in flight ended")
        await f.backend.release()
        TestKit.expect(await eventually { done == 2 }, "the quit goes on after the save and the undo")
        TestKit.expectEqual(await f.backend.config.value(at: ["theme"]), .string("moon_dark"),
                            "the backend has the user's final choice (the undo) at quit")
        TestKit.expectEqual(await f.patchCount(), 4, "the undo went out after the save in flight")
        TestKit.expect(!f.model.hasUnsavedChanges && !f.model.isSaving)
    }

    TestKit.test("page logic: quitting during a save whose edit was undone waits and sends the undo") {
        let f = await Fixture.make()
        await f.backend.hold()
        f.model.set("theme", .string("moon_dark"))
        f.clock.advance(by: 0.3)
        await f.waitForPatches(1)
        f.model.set("theme", .string("moon_light"))   // back to the default while the save is out
        TestKit.expect(f.model.isSaving && !f.model.hasUnsavedChanges, "precondition: in flight, nothing unsaved")
        var done = 0
        TestKit.expect(f.model.finishBeforeQuit { done += 1 }, "quit later: a save is in flight")
        await f.yieldALot()
        TestKit.expectEqual(done, 0, "not before the save in flight ended")
        // The first save ends and the undo goes out at once; it is held in its turn.
        await f.backend.releaseHeld()
        await f.waitForPatches(2)
        await f.yieldALot()
        TestKit.expectEqual(done, 0, "not before the undo's save ended")
        await f.backend.release()
        TestKit.expect(await eventually { done == 1 }, "the quit goes on after the save and the undo")
        TestKit.expectEqual(await f.backend.config.value(at: ["theme"]), .string("moon_light"),
                            "the backend has the user's final choice at quit")
        TestKit.expect(!f.model.hasUnsavedChanges && !f.model.isSaving)
    }

    TestKit.test("schema: a language code is at most 16 letters, digits and dashes") {
        let spec = ConfigSchema.spec(for: ConfigKey("ui.language"))!
        TestKit.expect(spec.accepts(.string("zh-CN")))
        TestKit.expect(spec.accepts(.string("auto")))
        TestKit.expect(spec.accepts(.string(String(repeating: "a", count: 16))), "16")
        TestKit.expect(!spec.accepts(.string(String(repeating: "a", count: 17))), "17")
        TestKit.expect(!spec.accepts(.string("zh-Hans-CN-x-private")), "20")
        TestKit.expect(!spec.accepts(.string("")))
        TestKit.expect(!spec.accepts(.string("zh_CN")))
        TestKit.expect(!spec.accepts(.string("../x")))
        TestKit.expect(!spec.accepts(.string("中文")))
    }

    TestKit.test("strings: the Localizer follows the interface language setting") {
        let directory = URL(fileURLWithPath: TestKit.stagedStringsDirectory)
        let localizer = Localizer(directory: directory, setting: "zh-CN", systemLanguages: ["en-GB"])
        TestKit.expectEqual(localizer.strings.language, "zh-CN")
        TestKit.expectEqual(localizer.tr("nav.wordlists"), "自定义词表")
        localizer.update(setting: "en-US")
        TestKit.expectEqual(localizer.strings.language, "en-US")
        TestKit.expectEqual(localizer.tr("nav.wordlists"), "Word lists")
        localizer.update(setting: "zh-CN")
        TestKit.expectEqual(localizer.strings.language, "zh-CN")
        localizer.update(setting: UIStrings.autoLanguage)
        TestKit.expectEqual(localizer.strings.language, "en-US", "auto follows the system (en-GB)")
        TestKit.expect(localizer.languages.map(\.code).contains("zh-CN"))
    }

    TestKit.test("strings: the Localizer follows the model's ui.language, also a configuration that arrives by itself") {
        let directory = URL(fileURLWithPath: TestKit.stagedStringsDirectory)
        let localizer = Localizer(directory: directory, systemLanguages: ["en-GB"])
        let model = ConfigModel(backend: StreamBackend(config: .object([:])), scheduler: ManualScheduler())
        localizer.follow(model)
        TestKit.expectEqual(localizer.strings.language, "en-US", "auto: the system's")
        // Not loaded (the input method was not running), then its first snapshot is the load.
        model.receive(external: ConfigSchema.defaultDocument().setting(["ui", "language"], to: .string("zh-CN")))
        TestKit.expectEqual(model.loadState, .ready)
        TestKit.expectEqual(localizer.strings.language, "zh-CN", "the snapshot that loaded the window")
        TestKit.expect(model.set("ui.language", .string("en-US")))
        TestKit.expectEqual(localizer.strings.language, "en-US", "an edit")
        model.receive(external: ConfigSchema.defaultDocument().setting(["ui", "language"], to: .string("zh-CN")))
        TestKit.expectEqual(localizer.strings.language, "en-US", "the unsaved edit stays on top of an outside change")
        TestKit.expect(model.set("ui.language", .string("zh-CN")))
        TestKit.expectEqual(localizer.strings.language, "zh-CN")
        _ = model.reset(ConfigKey("ui.language"))
        TestKit.expectEqual(localizer.strings.language, "en-US", "reset: the default, auto")
    }
}
