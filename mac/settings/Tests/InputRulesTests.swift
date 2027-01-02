// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Languages & input page without the C++ (InputOracleTests compares the rules with it): what is
// saved, which data the input method has, where a search result goes, the language in use, the
// key tapped alone, and the page's files.

import Foundation

@MainActor
func registerInputRulesTests() {
    TestKit.test("input: an edit saves the languages and methods whole, and the old keys with them") {
        let f = await Fixture.make()
        let input = InputController(model: f.model)
        TestKit.expect(input.set("methods.zh_hant.zhuyin.layout", .string("hsu")))
        TestKit.expect(input.set("methods.zh_hans.full.fuzzy_groups", .array([.string("n_l")])))
        await f.settle()
        let patches = await f.patches()
        TestKit.expectEqual(patches.count, 1)
        guard let patch = patches.first.flatMap({ try? JSONValue.parse($0) }) else { return }
        // A partial "methods" would leave the others to the file's older values: all of them go.
        for section in ["languages", "methods"] { TestKit.expect(patch.value(at: [section]) != nil, section) }
        TestKit.expect(patch.value(at: ["methods", "zh_hans", "shuangpin"]) != nil, "an unchanged method is sent too")
        TestKit.expect(patch.value(at: ["methods", "en", "words"]) != nil)
        TestKit.expectEqual(patch.value(at: ["methods", "zh_hant", "zhuyin", "layout"]), .string("hsu"))
        // Simplified full pinyin's settings are the old keys too (flat_from_input_methods).
        TestKit.expectEqual(patch.value(at: ["engine", "fuzzy_groups"]), .array([.string("n_l")]))
        TestKit.expectEqual(f.model.stringList("engine.fuzzy_groups"), ["n_l"])
    }

    TestKit.test("input: choosing the method in use alone writes the old key only") {
        let f = await Fixture.make()
        let input = InputController(model: f.model)
        TestKit.expect(input.makeCurrent(.hans, "shuangpin"))
        await f.settle()
        TestKit.expectEqual(await f.patches(), [#"{"engine":{"input_style":"shuangpin"}}"#])
        TestKit.expect(input.makeCurrent(.english, "letters"))
        await f.settle()
        TestKit.expectEqual(await f.patches().last, #"{"english":{"word_mode":false}}"#)
    }

    TestKit.test("input: a state per application, and its records cleared after a question (Windows 1.9.6)") {
        let backend = FakeBackend()
        let model = ConfigModel(backend: backend, scheduler: ManualScheduler())
        await model.load()
        let input = InputController(model: model)
        TestKit.expect(!input.perApplication)
        TestKit.expect(input.set(InputRules.memoryScope, .string("app")) && input.perApplication)
        TestKit.expect(!input.set(InputRules.memoryScope, .string("window")), "no such scope")
        await model.flush()
        let saved = await backend.config
        TestKit.expectEqual(saved.value(at: ["languages", "memory_scope"]), .string("app"))
        await input.clearApplications()
        TestKit.expectEqual(await backend.performedActions, [.clearAppLanguages])
        TestKit.expect(input.clearResult?.key == "input.memory_cleared" && input.clearResult?.failed == false && !input.clearing)
        let views = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/InputPanels.swift")
        TestKit.expectEqual(views.components(separatedBy: "clearApplications()").count, 2, "one place clears")
        TestKit.expect(views.contains("isPresented: $input.confirmingClear"), "and it is asked first")
    }

    TestKit.test("input: whole sentences with Wubi 86 suspend what commits or drops a code by itself (Windows 1.9.6)") {
        let f = await Fixture.make()
        let input = InputController(model: f.model)
        let wubi = "methods.zh_hans.wubi."
        for field in InputRules.suspendedBySentence { TestKit.expect(input.enabled(wubi + field), field) }
        TestKit.expect(input.set(wubi + "sentence_input", .bool(true)))
        for field in InputRules.suspendedBySentence { TestKit.expect(!input.enabled(wubi + field), field) }
        TestKit.expect(input.enabled(wubi + "code_hint") && input.enabled(wubi + "sentence_input"))
        let paths = InputRules.paths(input.state, hantReady: true).filter { $0.hasSuffix("sentence_input") }
        TestKit.expectEqual(paths, [wubi + "sentence_input"], "no other table has it")
        let views = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/TableViews.swift")
        TestKit.expect(views.contains("sentence_input") && views.contains(#""wubi-sentence""#))
    }

    TestKit.test("input: the last tick stays, and the method in use follows the ticks") {
        let f = await Fixture.make()
        let input = InputController(model: f.model)
        let state = input.state
        TestKit.expectEqual(input.cycle(state), [.hans, .english])
        TestKit.expect(input.toggleLanguage(.english))
        TestKit.expect(!input.toggleLanguage(.hans), "one language stays ticked")
        TestKit.expectEqual(input.cycle(input.state), [.hans])
        TestKit.expect(input.toggleMethod(.hans, "full"))
        TestKit.expectEqual(InputRules.currentMethod(input.state, .hans), "wubi", "the first ticked one is in use")
        TestKit.expect(input.toggleMethod(.hans, "wubi"))
        TestKit.expect(!input.toggleMethod(.hans, "shuangpin"), "one method stays ticked")
        TestKit.expectEqual(input.state.methods.list(.hans).methods, ["shuangpin"])
        // The dot on an unticked method ticks it.
        TestKit.expect(input.makeCurrent(.hans, "full"))
        TestKit.expectEqual(input.state.methods.list(.hans).methods, ["full", "shuangpin"])
        TestKit.expect(input.move(.hans, from: 0, to: 2))
        TestKit.expectEqual(input.state.methods.list(.hans).order, ["wubi", "shuangpin", "full"])
        TestKit.expectEqual(input.state.methods.list(.hans).methods, ["shuangpin", "full"], "the ticks keep the list's order")
        TestKit.expect(input.move(nil, from: 0, to: 1))
        TestKit.expectEqual(input.languages(input.state), [.english, .hans, .hant])
        TestKit.expect(!input.move(nil, from: 0, to: 9))
    }

    TestKit.test("input: copy settings from, restore defaults") {
        let f = await Fixture.make()
        let input = InputController(model: f.model)
        let full = InputPanel(language: .hans, method: "full"), shuangpin = InputPanel(language: .hans, method: "shuangpin")
        TestKit.expect(input.set("methods.zh_hans.shuangpin.shuangpin_scheme", .string("ziranma_shuangpin")))
        TestKit.expect(input.set("methods.zh_hans.full.mixed_space", .bool(false)))
        TestKit.expect(input.copy(to: shuangpin, from: full))
        TestKit.expectEqual(input.value("methods.zh_hans.shuangpin.mixed_space"), .bool(false))
        TestKit.expectEqual(input.value("methods.zh_hans.shuangpin.shuangpin_scheme"), .string("ziranma_shuangpin"), "its own scheme stays")
        TestKit.expect(!input.copy(to: shuangpin, from: InputPanel(language: .hant, method: "zhuyin")), "not between kinds")
        TestKit.expectEqual(input.copySources(shuangpin).map { "\($0.language.id)/\($0.method ?? "")" },
                            ["zh_hans/full", "zh_hant/full", "zh_hant/shuangpin"])
        TestKit.expect(input.reset(shuangpin))
        TestKit.expectEqual(input.value("methods.zh_hans.shuangpin.mixed_space"), .bool(true))
        TestKit.expectEqual(input.value("methods.zh_hans.shuangpin.shuangpin_scheme"), .string("ziranma_shuangpin"), "the scheme is kept")
        TestKit.expectEqual(input.value("methods.zh_hans.shuangpin.fuzzy_pinyin"), .bool(true), "the package's default")
        TestKit.expect(!input.reset(InputPanel(language: .english, method: "letters")), "nothing to restore")
        TestKit.expect(!InputRules.canReset(.english, "letters") && InputRules.canReset(.hant, "zhuyin"))
    }

    TestKit.test("input: which Traditional data the input method has, from its manifest") {
        let folder = makeTemporaryDirectory("input-manifest")
        func file(_ name: String, _ size: Int) -> String {
            try? Data(count: size).write(to: folder.appendingPathComponent(name))
            return #"{"role":"\#(name)","path":"\#(name)","sha256":"","size":\#(size),"required":false}"#
        }
        func read(_ roles: [String]) -> InputDataAvailability {
            let text = #"{"schema":1,"generation":1,"files":["# + roles.joined(separator: ",") + "]}"
            return InputDataAvailability.read(manifest: Data(text.utf8), folder: folder)
        }
        let pinyin = [file("pinyin_hant_dict", 10), file("pinyin_hant_idx", 3), file("pinyin_hant_topn", 4)]
        TestKit.expectEqual(read([]), InputDataAvailability(hantReady: false, hantMissing: InputMethods.hantBuiltin.filter {
            $0 != "full" && $0 != "shuangpin" && $0 != "zhuyin"
        }))
        let all = read(pinyin)
        TestKit.expect(all.hantReady)
        TestKit.expect(all.hantMissing.contains("jyutping") && all.hantMissing.contains("wubi") && !all.hantMissing.contains("zhuyin"))
        let jyutping = read(pinyin + [file("jyutping_dict", 1), file("jyutping_idx", 1), file("jyutping_spellings", 1)])
        TestKit.expect(!jyutping.hantMissing.contains("jyutping"))
        // A file of another size than the manifest says: Traditional is not ready.
        try? Data(count: 2).write(to: folder.appendingPathComponent("pinyin_hant_idx"))
        TestKit.expect(!read(pinyin).hantReady)
        TestKit.expect(!InputDataAvailability.read(manifest: Data("nope".utf8), folder: folder).hantReady)
        TestKit.expect(!InputDataAvailability.read(manifest: nil, folder: folder).hantReady)
        // Not installed: Traditional's rows are on no panel, and its methods have no row.
        let hidden = InputPlaces.hiddenAnchors(InputDataAvailability(hantReady: true, hantMissing: ["jyutping"]))
        TestKit.expect(hidden.contains("jp-lazy") && !hidden.contains("zy-tone") && !hidden.contains("hant-variant"))
        TestKit.expect(InputPlaces.hiddenAnchors(.everything).isEmpty)
        let f = await Fixture.make()
        let input = InputController(model: f.model, availability: { InputDataAvailability(hantReady: true, hantMissing: ["jyutping"]) })
        await input.load()
        TestKit.expect(!input.rows(input.state, .hant).contains("jyutping"))
        TestKit.expect(!input.show(InputPanel(language: .hant, method: "jyutping")), "no sub-page for it")
        let none = InputController(model: f.model, availability: { InputDataAvailability(hantReady: false, hantMissing: []) })
        await none.load()
        TestKit.expectEqual(none.languages(none.state), [.hans, .english])
        TestKit.expect(!none.set("languages.zh_hant.variant", .string("tw")), "not a path while Traditional is not there")
    }

    TestKit.test("input: shuangpin's direct aux codes and the gather key, never the lead key (Windows 1.9.1)") {
        let f = await Fixture.make()
        let input = InputController(model: f.model)
        let p = "methods.zh_hans.shuangpin."
        TestKit.expectEqual(input.value(p + "aux_direct"), .bool(false))
        TestKit.expectEqual(input.value(p + "aux_gather_key"), .string("/"))
        TestKit.expect(input.value("methods.zh_hans.full.aux_direct") == nil, "full pinyin has no such row")
        TestKit.expect(!input.enabled(p + "aux_direct") && !input.enabled(p + "aux_gather_key"), "aux codes off")
        TestKit.expect(!input.set(p + "aux_direct", .bool(true)), "refused while aux codes are off")
        TestKit.expect(input.set(p + "aux_code", .bool(true)))
        TestKit.expect(input.enabled(p + "aux_direct") && !input.enabled(p + "aux_gather_key"))
        TestKit.expect(input.set(p + "aux_direct", .bool(true)))
        TestKit.expect(input.enabled(p + "aux_gather_key"))
        // The lead key is "`": the gather key is offered the others ("," since Windows 1.9.3, #97), and
        // "`" is refused.
        TestKit.expectEqual(InputRules.gatherKeyChoices(lead: "`"), ["/", ","])
        TestKit.expect(!input.set(p + "aux_gather_key", .string("`")))
        TestKit.expect(!input.set(p + "aux_gather_key", .string(";")))
        // A lead key the gather key had moves the gather key to the other one.
        TestKit.expect(input.set(p + "aux_code_key", .string("/")))
        TestKit.expectEqual(input.value(p + "aux_gather_key"), .string("`"))
        TestKit.expectEqual(InputRules.gatherKeyChoices(lead: "/"), ["`", ","])
        await f.settle()
        guard let patch = await f.patches().last.flatMap({ try? JSONValue.parse($0) }) else { return TestKit.fail("nothing saved") }
        TestKit.expectEqual(patch.value(at: ["methods", "zh_hans", "shuangpin", "aux_direct"]), .bool(true))
        TestKit.expectEqual(patch.value(at: ["methods", "zh_hans", "shuangpin", "aux_gather_key"]), .string("`"))
        // Copied from full pinyin, shuangpin keeps its own; the gather key moves off full's lead key.
        TestKit.expect(input.set("methods.zh_hans.full.aux_code", .bool(true)))
        TestKit.expect(input.set("methods.zh_hans.full.aux_code_key", .string("`")))
        TestKit.expect(input.copy(to: InputPanel(language: .hans, method: "shuangpin"), from: InputPanel(language: .hans, method: "full")))
        TestKit.expectEqual(input.value(p + "aux_direct"), .bool(true))
        TestKit.expectEqual(input.value(p + "aux_code_key"), .string("`"))
        TestKit.expectEqual(input.value(p + "aux_gather_key"), .string("/"))
        // Its search rows open a shuangpin panel.
        TestKit.expect(input.reveal("aux-gather"))
        TestKit.expectEqual(input.open, InputPanel(language: .hans, method: "shuangpin"))
    }

    TestKit.test("input: the comma gathers, never leads; direct aux codes in sentences (Windows 1.9.3, #96, #97)") {
        let f = await Fixture.make()
        let input = InputController(model: f.model)
        let p = "methods.zh_hans.shuangpin."
        TestKit.expectEqual(input.value(p + "aux_direct_sentence"), .bool(false))
        TestKit.expect(input.value("methods.zh_hans.full.aux_direct_sentence") == nil, "shuangpin only")
        TestKit.expect(input.set(p + "aux_code", .bool(true)))
        TestKit.expect(!input.enabled(p + "aux_direct_sentence"), "needs direct aux codes")
        TestKit.expect(!input.set(p + "aux_direct_sentence", .bool(true)))
        TestKit.expect(input.set(p + "aux_direct", .bool(true)))
        TestKit.expect(input.set(p + "aux_direct_sentence", .bool(true)))
        TestKit.expect(!input.set(p + "aux_code_key", .string(",")), "the comma is no lead key")
        TestKit.expect(input.set(p + "aux_gather_key", .string(",")))
        // No lead key takes the comma's place.
        TestKit.expect(input.set(p + "aux_code_key", .string("/")))
        TestKit.expectEqual(input.value(p + "aux_gather_key"), .string(","))
        await f.settle()
        let patch = await f.patches().last.flatMap { try? JSONValue.parse($0) }
        TestKit.expectEqual(patch?.value(at: ["methods", "zh_hans", "shuangpin", "aux_gather_key"]), .string(","))
        TestKit.expectEqual(patch?.value(at: ["methods", "zh_hans", "shuangpin", "aux_direct_sentence"]), .bool(true))
        TestKit.expect(patch?.value(at: ["methods", "zh_hans", "full", "aux_direct_sentence"]) == nil, "not full pinyin's")
        // A copy from full pinyin keeps it, a copy to the other shuangpin takes it, a reset turns it off.
        let shuangpin = InputPanel(language: .hans, method: "shuangpin"), other = InputPanel(language: .hant, method: "shuangpin")
        TestKit.expect(input.copy(to: shuangpin, from: InputPanel(language: .hans, method: "full")))
        TestKit.expectEqual(input.value(p + "aux_direct_sentence"), .bool(true))
        TestKit.expect(input.copy(to: other, from: shuangpin))
        TestKit.expectEqual(input.value("methods.zh_hant.shuangpin.aux_direct_sentence"), .bool(true))
        TestKit.expect(input.reset(shuangpin))
        TestKit.expectEqual(input.value(p + "aux_direct_sentence"), .bool(false))
        TestKit.expect(input.reveal("aux-direct-sentence"))
        TestKit.expectEqual(input.open, shuangpin)
        // Each key of the lists has its own name.
        TestKit.expectEqual(ConfigSchema.auxGatherKeys.map(InputNames.auxKey),
                            ["advanced.aux_code_key_backtick", "advanced.aux_code_key_slash", "advanced.aux_code_key_comma"])
    }

    TestKit.test("input: words with an aux code first (Windows 1.9.4, #116)") {
        let f = await Fixture.make()
        let input = InputController(model: f.model)
        let p = "methods.zh_hans.shuangpin.", first = p + "aux_direct_first"
        TestKit.expectEqual(input.value(first), .bool(false))
        TestKit.expect(input.value("methods.zh_hans.full.aux_direct_first") == nil, "shuangpin only")
        // Grey until the two switches above it are on, and again, its value kept, while one is off. Since
        // Windows 1.9.5 it needs no direct aux codes in a sentence: it includes them.
        let needs = ["aux_code", "aux_direct"]
        for needed in needs {
            TestKit.expect(!input.enabled(first) && !input.set(first, .bool(true)), "without \(needed)")
            TestKit.expect(input.set(p + needed, .bool(true)), needed)
        }
        TestKit.expect(input.enabled(first) && input.set(first, .bool(true)))
        for needed in needs {
            TestKit.expect(input.set(p + needed, .bool(false)), needed)
            TestKit.expect(!input.enabled(first), "without \(needed)")
            TestKit.expectEqual(input.value(first), .bool(true), "kept without \(needed)")
            TestKit.expect(input.set(p + needed, .bool(true)), needed)
        }
        await f.settle()
        let patch = await f.patches().last.flatMap { try? JSONValue.parse($0) }
        TestKit.expectEqual(patch?.value(at: ["methods", "zh_hans", "shuangpin", "aux_direct_first"]), .bool(true))
        TestKit.expect(patch?.value(at: ["methods", "zh_hans", "full", "aux_direct_first"]) == nil, "not full pinyin's")
        // A copy from full pinyin keeps it, a copy to the other shuangpin takes it, a reset turns it off.
        let shuangpin = InputPanel(language: .hans, method: "shuangpin"), other = InputPanel(language: .hant, method: "shuangpin")
        TestKit.expect(input.copy(to: shuangpin, from: InputPanel(language: .hans, method: "full")))
        TestKit.expectEqual(input.value(first), .bool(true))
        TestKit.expect(input.copy(to: other, from: shuangpin))
        TestKit.expectEqual(input.value("methods.zh_hant.shuangpin.aux_direct_first"), .bool(true))
        TestKit.expect(input.reset(shuangpin))
        TestKit.expectEqual(input.value(first), .bool(false))
        TestKit.expect(input.reveal("aux-direct-first"))
        TestKit.expectEqual(input.open, shuangpin)
        // The row of the switch it includes is hidden while it is on: a search for that shows this one.
        TestKit.expect(input.reveal("aux-direct-sentence"))
        TestKit.expectEqual(input.pendingAnchor, "aux-direct-sentence")
        for needed in needs + ["aux_direct_first"] { TestKit.expect(input.set(p + needed, .bool(true)), needed) }
        TestKit.expect(input.enabled(p + "aux_direct_sentence"), "kept and settable")
        TestKit.expect(input.reveal("aux-direct-sentence"))
        TestKit.expectEqual(input.pendingAnchor, "aux-direct-first")
        let panels = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/InputPanels.swift")
        TestKit.expect(firstMatch(#"if input\.value\(p \+ "aux_direct_first"\) != \.bool\(true\) \{\s*HintedToggle\(title: text\.tr\("input\.aux_direct_sentence"\)"#, in: panels) != nil)
    }

    TestKit.test("input: the Tab key of the pinyin methods and of jyutping (Windows 1.9.3, #96)") {
        let f = await Fixture.make()
        let input = InputController(model: f.model)
        let paths = InputRules.paths(input.state, hantReady: true).filter { $0.hasSuffix(".tab_key") }
        TestKit.expectEqual(Set(paths), ["methods.zh_hans.full.tab_key", "methods.zh_hans.shuangpin.tab_key",
                                         "methods.zh_hant.full.tab_key", "methods.zh_hant.shuangpin.tab_key",
                                         "methods.zh_hant.jyutping.tab_key"], "not zhuyin, not the tables")
        for path in paths {
            TestKit.expectEqual(input.value(path), .string("cycle"), path)
            TestKit.expect(!input.set(path, .string("next")), path)
            TestKit.expect(input.set(path, .string("lock")), path)
        }
        await f.settle()
        let patch = await f.patches().last.flatMap { try? JSONValue.parse($0) }
        for path in paths { TestKit.expectEqual(patch?.value(at: ConfigKey(path).path), .string("lock"), path) }
        // Restoring the defaults and copying another method's settings take it along.
        let full = InputPanel(language: .hans, method: "full"), jyutping = InputPanel(language: .hant, method: "jyutping")
        TestKit.expect(input.reset(full) && input.reset(jyutping))
        TestKit.expectEqual(input.value("methods.zh_hans.full.tab_key"), .string("cycle"))
        TestKit.expectEqual(input.value("methods.zh_hant.jyutping.tab_key"), .string("cycle"))
        TestKit.expect(input.copy(to: full, from: InputPanel(language: .hans, method: "shuangpin")))
        TestKit.expectEqual(input.value("methods.zh_hans.full.tab_key"), .string("lock"))
        // A value of a newer version, or a mistake, reads as the default.
        let odd = SocketTest.json(#"{"methods":{"zh_hans":{"full":{"tab_key":"x"}},"zh_hant":{"jyutping":{"tab_key":3}}}}"#)
        TestKit.expectEqual(InputMethods(config: odd).hansPinyin["full"]?.tabKey, "cycle")
        TestKit.expectEqual(InputMethods(config: odd).jyutping.tabKey, "cycle")
        TestKit.expect(input.reveal("tab-key"))
        TestKit.expect(input.open?.kind?.isPinyin == true)
        TestKit.expect(input.reveal("jp-tab-key"))
        TestKit.expectEqual(input.open, jyutping)
    }

    TestKit.test("input: Traditional's glyph forms can be put back to automatic (Windows 1.9.3)") {
        let f = await Fixture.make()
        let input = InputController(model: f.model)
        let path = "languages.zh_hant.variant"
        TestKit.expect(input.set(path, .string("hk")) && input.set(path, .string("auto")))
        TestKit.expectEqual(input.value(path), .string("auto"))
        TestKit.expect(!input.set(path, .string("cn")))
    }

    TestKit.test("input: a search result opens the panel its row is in") {
        let f = await Fixture.make()
        let input = InputController(model: f.model)
        TestKit.expect(input.reveal("fuzzy-region"))
        TestKit.expectEqual(input.open, InputPanel(language: .hans, method: "full"), "the method in use has it")
        TestKit.expectEqual(input.pendingAnchor, "fuzzy-region")
        TestKit.expect(input.reveal("zy-tone"))
        TestKit.expectEqual(input.open, InputPanel(language: .hant, method: "zhuyin"))
        TestKit.expect(input.reveal("shuangpin-scheme"))
        TestKit.expectEqual(input.open, InputPanel(language: .hans, method: "shuangpin"))
        TestKit.expect(input.reveal("aux-key"), "a shuangpin panel has the pinyin rows")
        TestKit.expectEqual(input.open, InputPanel(language: .hans, method: "shuangpin"))
        TestKit.expect(input.reveal("auto-space"))
        TestKit.expectEqual(input.open, InputPanel(language: .english, method: "words"))
        TestKit.expect(input.reveal("punctuation"))
        TestKit.expectEqual(input.open, InputPanel(language: .hans, method: nil))
        TestKit.expect(input.reveal("languages"))
        TestKit.expectEqual(input.open, nil, "the list's own rows close the sub-page")
        TestKit.expect(!input.reveal("page-up"), "another page's row")
        // A pinyin row with Traditional's pinyin in use opens that one.
        TestKit.expect(input.makeCurrent(.hant, "shuangpin"))
        let panel = InputPlaces.panel(for: "fuzzy-enable", open: nil, inUse: InputPanel(language: .hant, method: "shuangpin"),
                                      rows: { input.rows(input.state, $0) })
        TestKit.expectEqual(panel, .some(InputPanel(language: .hant, method: "shuangpin")))
    }

    TestKit.test("input: the language in use, from input_state.json, and the switch's notification") {
        let f = await Fixture.make()
        let folder = makeTemporaryDirectory("input-state")
        let input = InputController(model: f.model, locator: FixedPhraseFolder(folder: folder))
        await input.load()
        TestKit.expectEqual(input.now(input.state).language, .hans)
        try? Data(#"{"language":"en"}"#.utf8).write(to: folder.appendingPathComponent("input_state.json"))
        let center = NotificationCenter()
        input.follow(inputMethod: "io.github.dd1000001000.inputmethod.zhiyi", center: center)
        center.post(name: InputController.notificationName(inputMethod: "io.github.dd1000001000.inputmethod.zhiyi"), object: nil)
        let moved = await eventually { input.now(input.state).language == .english }
        TestKit.expect(moved, "the switch read again")
        TestKit.expectEqual(InputController.notificationName(inputMethod: "io.github.dd1000001000.inputmethod.zhiyi").rawValue,
                            "io.github.dd1000001000.inputmethod.zhiyi.inputStateChanged")
        // Before 1.9 the input method kept {"chinese_mode": ...}.
        let state = InputState(document: f.model.document)
        TestKit.expectEqual(InputRules.now(state, saved: .object(["chinese_mode": .bool(false)]), hantReady: true).language, .english)
        TestKit.expectEqual(InputRules.now(state, saved: .object(["language": .string("zh_hant")]), hantReady: true).language, .hans,
                            "a language not ticked reads as the first ticked one")
    }

    TestKit.test("input: a key tapped alone keeps the letters as the page says, on each language tap key") {
        var document = ConfigSchema.defaultDocument()
        document = document.setting(["ascii_composer", "switch_key"], to: .object([
            "Shift_L": .string("code"), "Shift_R": .string("code"), "Control_L": .string("toggle_style"),
            "Control_R": .string("noop"), "Alt_L": .string("noop"), "Alt_R": .string("noop")]))
        let keys = SwitchKeys(document: document)
        TestKit.expectEqual(keys.languageTapKeys, ["Shift_L", "Shift_R"])
        TestKit.expectEqual(keys.shiftAction, "code")
        let cleared = keys.settingShiftAction("clear")
        TestKit.expectEqual(cleared?.shiftAction, "clear")
        TestKit.expectEqual(cleared?.choice(.chineseEnglish), .tap(.shift, .either), "still the language switch")
        TestKit.expectEqual(cleared?.choice(.inputStyle), keys.choice(.inputStyle), "the other switch keeps its key")
        TestKit.expect(keys.settingShiftAction("custom") == nil, "custom is shown, never chosen")
        let written = cleared!.writing(to: document)
        TestKit.expectEqual(written.value(at: ["ascii_composer", "switch_key", "Shift_R"]), .string("clear"))
        TestKit.expectEqual(written.value(at: ["ascii_composer", "switch_key", "Control_L"]), .string("toggle_style"))
        let custom = document.setting(["ascii_composer", "switch_key", "Shift_R"], to: .string("set_ascii_mode"))
        TestKit.expectEqual(SwitchKeys(document: custom).shiftAction, "custom")
        let none = document.setting(["ascii_composer", "switch_key", "Shift_L"], to: .string("noop"))
            .setting(["ascii_composer", "switch_key", "Shift_R"], to: .string("noop"))
        TestKit.expectEqual(SwitchKeys(document: none).shiftAction, "code")
        TestKit.expect(SwitchKeys(document: none).languageTapKeys.isEmpty, "the card is greyed")
    }

    TestKit.test("input: a deleted scheme in use falls back in every method that uses it") {
        let f = await Fixture.make()
        let input = InputController(model: f.model)
        TestKit.expect(input.set("methods.zh_hant.shuangpin.shuangpin_scheme", .string("custom:moqi")))
        TestKit.expect(f.model.schemeRefs(.shuangpin).contains("custom:moqi"))
        TestKit.expect(f.model.replaceScheme(.shuangpin, from: "custom:moqi", to: "xiaohe_shuangpin"))
        TestKit.expect(!f.model.schemeRefs(.shuangpin).contains("custom:moqi"))
        TestKit.expectEqual(input.value("methods.zh_hant.shuangpin.shuangpin_scheme"), .string("xiaohe_shuangpin"))
    }

    TestKit.test("input: the page's files") {
        let app = TestKit.repositoryRoot + "/mac/settings/Sources/App/"
        let page = readText(app + "InputPage.swift")
        TestKit.expect(page.contains(".onExitCommand { if input.open != nil { input.show(nil) } }"), "Esc goes back")
        TestKit.expect(page.contains("input.reveal(target.anchor)"), "a search result opens its panel")
        let panels = readText(app + "InputPanels.swift")
        TestKit.expect(panels.contains(#".keyboardShortcut("[", modifiers: .command)"#), "⌘[ goes back")
        TestKit.expect(panels.contains(#"Button(text.tr("input.reset")) { confirming = true }"#), "restore defaults asks first")
        TestKit.expect(panels.contains("SchemeButtons(kind: .shuangpin, path: p + \"shuangpin_scheme\")"), "an import is for the panel's method")
        let general = readText(app + "GeneralPage.swift"), advanced = readText(app + "AdvancedPage.swift")
        for gone in ["engine.input_style", "advanced.aux_code", "english.word_mode", "engine.shuangpin_scheme"] {
            TestKit.expect(!general.contains(gone), "General has no \(gone)")
        }
        TestKit.expect(!advanced.contains("aux_code") && !advanced.contains("PunctuationSection"), "Advanced: U and V mode only")
        let keys = readText(app + "SwitchKeyViews.swift")
        TestKit.expect(!keys.contains("keys.voice_moved") && !keys.contains("caps_action"), "no voice line, no Caps Lock row on the Mac")
    }

    TestKit.test("input: Traditional's forms \"auto\" show what they give now, from the strings") {
        var m = InputMethods(config: ConfigSchema.defaultDocument())
        TestKit.expectEqual(m.hantVariant, "auto")
        m.hantAutoVariant = "hk"
        TestKit.expectEqual(InputNames.automaticVariant(m), "hk", "pinyin: the region's")
        m.hantInputStyle = "zhuyin"
        TestKit.expectEqual(InputNames.automaticVariant(m), "tw", "zhuyin: Taiwan's (hant_variant_for)")
        m.hantInputStyle = "jyutping"
        TestKit.expectEqual(InputNames.automaticVariant(m), "hk")
        m.hantInputStyle = "table:cangjie5"
        m.hantAutoVariant = "tw"
        TestKit.expectEqual(InputNames.automaticVariant(m), "tw")
        m.hantVariant = "generic"
        TestKit.expectEqual(InputNames.automaticVariant(m), "generic", "chosen: that one")
        m.hantVariant = "auto"
        m.hantInputStyle = "zhuyin"
        let folder = URL(fileURLWithPath: TestKit.stagedStringsDirectory)
        for (language, wanted) in [("zh-CN", "自动（台湾）"), ("zh-TW", "自動（台灣）"), ("en-US", "Automatic (Taiwan)")] {
            TestKit.expectEqual(InputNames.automaticVariantText(m, strings: UIStrings.load(language: language, from: folder)), wanted)
        }
        let panels = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/InputPanels.swift")
        TestKit.expect(!panels.contains("(auto)"), "no fixed text")
        TestKit.expect(panels.contains("InputNames.automaticVariantText(input.state.methods, strings: text.strings)"))
    }

    TestKit.test("input: the Zhuyin and Jyutping panels' data lines link their sources") {
        let zhuyin = AboutLinks.dataLine("台湾词库：{0}（LGPL-2.1+）", sources: [0])
        TestKit.expectEqual(zhuyin.map(\.text), ["台湾词库：", "libchewing-data", "（LGPL-2.1+）"])
        TestKit.expectEqual(zhuyin.map(\.link), [nil, URL(string: "https://github.com/chewing/libchewing-data/"), nil])
        let folder = URL(fileURLWithPath: TestKit.stagedStringsDirectory)
        for language in ["zh-CN", "zh-TW", "en-US"] {
            let strings = UIStrings.load(language: language, from: folder)
            let jyutping = AboutLinks.dataLine(strings.format("jyutping.data_line", []), sources: [1, 2])
            TestKit.expectEqual(jyutping.compactMap(\.link), [URL(string: AboutLinks.dataSources[1].address)!,
                                                              URL(string: AboutLinks.dataSources[2].address)!], language)
            TestKit.expectEqual(jyutping.filter { $0.link != nil }.map(\.text), ["rime-cantonese", "words" + ".hk"], language)
            TestKit.expect(!jyutping.contains { $0.text.contains("{") }, language)
        }
        TestKit.expectEqual(AboutLinks.dataLine("a {x} b {9}", sources: [0]).map(\.text), ["a {x} b "], "no such source: left out")
        let panels = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/InputPanels.swift")
        TestKit.expect(panels.contains(#"AboutLinks.dataLineText(text.tr("zhuyin.data_line"), sources: [0])"#))
        TestKit.expect(panels.contains(#"AboutLinks.dataLineText(text.tr("jyutping.data_line"), sources: [1, 2])"#))
        TestKit.expect(panels.contains("ShuangpinKeyboardView(keyboard: input.zhuyinKeyboard(layout)"), "the Zhuyin keyboard")
    }
}
