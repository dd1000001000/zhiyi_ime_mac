// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The setup guide's languages and input methods (Core/FirstRunLanguages.swift): the preselection,
// Traditional's glyph forms by region, what is written (as the Windows installer's set-languages
// writes it), that it is written once, and that the page has the card.

import Foundation

@MainActor
func registerFirstRunTests() {
    func strings(_ items: [String]) -> JSONValue { .array(items.map(JSONValue.string)) }

    TestKit.test("first run: Traditional's glyph forms follow the Mac's region, then its first language") {
        let auto = FirstRunLanguages.autoVariant
        TestKit.expectEqual(auto("TW", ["en-US"]), "tw")
        TestKit.expectEqual(auto("HK", ["zh-Hans-CN"]), "hk")
        TestKit.expectEqual(auto("MO", []), "hk")
        TestKit.expectEqual(auto("CN", ["zh-Hant-TW"]), "tw", "the region gives nothing: the language")
        TestKit.expectEqual(auto(nil, ["zh-Hant-HK", "en-US"]), "hk")
        TestKit.expectEqual(auto("US", ["yue-Hant-HK"]), "hk")
        TestKit.expectEqual(auto("US", ["zh-TW"]), "tw")
        TestKit.expectEqual(auto("SG", ["zh-Hans-SG"]), "generic")
        TestKit.expectEqual(auto("US", ["en-US", "zh-Hant-TW"]), "generic", "only the first language counts")
        TestKit.expectEqual(auto(nil, []), "generic")
    }

    TestKit.test("first run: the preselection follows the window's language") {
        let hans = FirstRunLanguages.preselected(interfaceLanguage: "zh-CN", autoVariant: "generic")
        TestKit.expectEqual(hans.languages, ["zh_hans", "en"])
        TestKit.expectEqual(hans.hans, ["full", "wubi", "shuangpin"])
        TestKit.expectEqual(hans.en, ["words", "letters"])
        TestKit.expectEqual(hans.hant, ["full"], "Traditional's pinyin stays ticked though the language is not")
        TestKit.expect(!hans.hantFirst)
        TestKit.expectEqual(FirstRunLanguages.preselected(interfaceLanguage: "en-US", autoVariant: "generic"), hans)
        let hant = FirstRunLanguages.preselected(interfaceLanguage: "zh-TW", autoVariant: "hk")
        TestKit.expectEqual(hant.languages, ["zh_hant", "en"])
        TestKit.expect(hant.hantFirst)
        TestKit.expectEqual(hant.hantVariant, "hk", "the region's forms are chosen")
        TestKit.expectEqual(FirstRunLanguages.preselected(interfaceLanguage: "zh-TW", autoVariant: "x").autoVariant, "generic")
    }

    TestKit.test("first run: the preselection writes what the Windows installer writes") {
        let choice = FirstRunLanguages.preselected(interfaceLanguage: "zh-CN", autoVariant: "generic")
        let patch = FirstRunLanguages.patch(choice, withHant: true)
        let expected = SocketTest.json(#"""
            {"languages":{"order":["zh_hans","en","zh_hant"],"cycle":["zh_hans","en"],
              "zh_hans":{"order":["full","wubi","shuangpin"],"methods":["full","wubi","shuangpin"]},
              "en":{"order":["words","letters"],"methods":["words","letters"]},
              "zh_hant":{"order":["full","shuangpin","zhuyin","jyutping"],"methods":["full"],"input_style":"full","auto_variant":"generic"}},
             "engine":{"input_style":"full"},"english":{"word_mode":true}}
            """#)
        TestKit.expectEqual(patch, expected)
        // Traditional first: its order, and Simplified unticked keeps its methods.
        let hant = FirstRunLanguages.preselected(interfaceLanguage: "zh-TW", autoVariant: "tw")
        let written = FirstRunLanguages.patch(hant, withHant: true)
        TestKit.expectEqual(written?.value(at: ["languages", "order"]), strings(["zh_hant", "en", "zh_hans"]))
        TestKit.expectEqual(written?.value(at: ["languages", "cycle"]), strings(["zh_hant", "en"]))
        TestKit.expectEqual(written?.value(at: ["languages", "zh_hans", "methods"]), strings(["full", "wubi", "shuangpin"]))
        TestKit.expectEqual(written?.value(at: ["languages", "zh_hant", "auto_variant"]), .string("tw"))
        TestKit.expectEqual(written?.value(at: ["languages", "zh_hant", "variant"]), nil, "the region's forms: not written")
        TestKit.expectEqual(written?.value(at: ["engine", "input_style"]), .string("full"))
        // Without Traditional's data nothing of it is written, and its order is the usual one. The
        // Windows helper would write a cycle of English alone here; the Mac guide never writes a
        // cycle without a Chinese language because the data is missing (the review's decision):
        // Simplified takes Traditional's place.
        let plain = FirstRunLanguages.patch(hant, withHant: false)
        TestKit.expectEqual(plain?.value(at: ["languages", "zh_hant"]), nil)
        TestKit.expectEqual(plain?.value(at: ["languages", "order"]), strings(["zh_hans", "en", "zh_hant"]))
        TestKit.expectEqual(plain?.value(at: ["languages", "cycle"]), strings(["zh_hans", "en"]))
    }

    TestKit.test("first run: the simple settings are written for a ticked language and method, when not the default") {
        var choice = FirstRunLanguages.preselected(interfaceLanguage: "zh-CN", autoVariant: "generic")
        choice.languages.insert("zh_hant")
        choice.hant = ["shuangpin", "zhuyin"]
        choice.hans = ["shuangpin"]
        choice.hansScheme = "microsoft_shuangpin"
        choice.fuzzyRegion = "east"
        choice.hantVariant = "tw"
        choice.hantPunct = "curly"
        choice.hantScheme = "abc_shuangpin"
        choice.zhuyinLayout = "eten"
        choice.enCorrection = false
        guard let patch = FirstRunLanguages.patch(choice, withHant: true) else { return TestKit.fail("no patch") }
        TestKit.expectEqual(patch.value(at: ["methods", "zh_hans", "shuangpin", "shuangpin_scheme"]), .string("microsoft_shuangpin"))
        TestKit.expectEqual(patch.value(at: ["methods", "zh_hans", "shuangpin", "fuzzy_groups"]),
                            strings(["z_zh", "c_ch", "s_sh", "an_ang", "en_eng", "in_ing"]))
        TestKit.expectEqual(patch.value(at: ["methods", "zh_hans", "shuangpin", "fuzzy_pinyin"]), .bool(true))
        TestKit.expectEqual(patch.value(at: ["methods", "zh_hans", "full"]), nil, "full pinyin not ticked")
        TestKit.expectEqual(patch.value(at: ["engine", "input_style"]), .string("shuangpin"), "the only ticked one is used at once")
        TestKit.expectEqual(patch.value(at: ["languages", "zh_hant", "variant"]), .string("tw"))
        TestKit.expectEqual(patch.value(at: ["languages", "zh_hant", "input_style"]), .string("shuangpin"))
        TestKit.expectEqual(patch.value(at: ["methods", "zh_hant", "shuangpin", "shuangpin_scheme"]), .string("abc_shuangpin"))
        TestKit.expectEqual(patch.value(at: ["methods", "zh_hant", "zhuyin", "layout"]), .string("eten"))
        TestKit.expectEqual(patch.value(at: ["methods", "en", "words", "correction"]), .bool(false))
        TestKit.expectEqual(patch.value(at: ["methods", "en", "words", "auto_space"]), nil)
        // The curly quotes are Traditional's "curly" preset as this app reads it.
        let table = PunctTable.parse(FileManager.default.contents(atPath: TestKit.repositoryRoot + "/data/punctuation.json") ?? Data())
        guard let table else { return TestKit.fail("data/punctuation.json") }
        let list = patch.value(at: Punctuation.path(.hant))?.arrayValue ?? []
        TestKit.expectEqual(Punctuation.hantPreset(of: PunctList.read(list), file: table), "curly")
        TestKit.expectEqual(Punctuation.hantPreset(of: PunctList.read([]), file: table), "corner", "the default")
        // Settings of a language or method not ticked are not written.
        choice.languages.remove("zh_hant")
        choice.languages.remove("zh_hans")
        let fewer = FirstRunLanguages.patch(choice, withHant: true)
        TestKit.expectEqual(fewer?.value(at: ["methods", "zh_hans"]), nil)
        TestKit.expectEqual(fewer?.value(at: ["methods", "zh_hant"]), nil)
        TestKit.expectEqual(fewer?.value(at: ["punctuation"]), nil)
        TestKit.expectEqual(fewer?.value(at: ["languages", "zh_hant", "variant"]), nil)
        TestKit.expectEqual(fewer?.value(at: ["languages", "cycle"]), strings(["en"]))
        // An unknown value is left at the default.
        choice.languages = ["zh_hans"]
        choice.hans = ["full", "shuangpin"]
        choice.hansScheme = "nope"
        choice.fuzzyRegion = "nowhere"
        let odd = FirstRunLanguages.patch(choice, withHant: true)
        TestKit.expectEqual(odd?.value(at: ["methods"]), nil)
        // The regions are the Fuzzy page's (in another order).
        for (index, region) in FirstRunLanguages.fuzzyRegions.dropFirst().enumerated() {
            TestKit.expectEqual(Set(FirstRunLanguages.fuzzyPairs(region) ?? []), Set(FuzzyRules.regions[index].groups), region)
        }
    }

    TestKit.test("first run: nothing ticked, or a ticked language without a method, is not written") {
        var choice = FirstRunLanguages.preselected(interfaceLanguage: "zh-CN", autoVariant: "generic")
        choice.languages = []
        TestKit.expect(FirstRunLanguages.incomplete(choice, withHant: true))
        TestKit.expectEqual(FirstRunLanguages.patch(choice, withHant: true), nil)
        choice.languages = ["zh_hans"]
        choice.hans = []
        TestKit.expect(FirstRunLanguages.incomplete(choice, withHant: true))
        choice.languages = ["zh_hant"]
        choice.hant = ["zhuyin"]
        TestKit.expect(!FirstRunLanguages.incomplete(choice, withHant: true))
        // Traditional cannot be used: Simplified in its place (with all of its methods, none being
        // ticked), not an incomplete choice (the guide keeps a Chinese language).
        TestKit.expect(!FirstRunLanguages.incomplete(choice, withHant: false), "Traditional cannot be used: Simplified instead")
        TestKit.expectEqual(FirstRunLanguages.patch(choice, withHant: false)?.value(at: ["languages", "cycle"]), strings(["zh_hans"]))
        choice.languages = ["en"]
        choice.en = []
        TestKit.expect(FirstRunLanguages.incomplete(choice, withHant: true))
    }

    TestKit.test("first run: written once, only while the settings have no languages") {
        let fake = FakeBackend(config: ConfigSchema.defaultDocument())
        let model = ConfigModel(backend: fake, scheduler: ManualScheduler())
        let choice = FirstRunLanguages.preselected(interfaceLanguage: "zh-CN", autoVariant: "generic")
        TestKit.expect(!model.writeFirstRun(choice, withHant: true), "nothing loaded")
        await model.load()
        TestKit.expect(FirstRunLanguages.needed(document: model.document), "the defaults have no languages")
        var none = choice
        none.languages = []
        TestKit.expect(!model.writeFirstRun(none, withHant: true), "an incomplete choice")
        TestKit.expect(model.writeFirstRun(choice, withHant: true))
        TestKit.expectEqual(model.document.value(at: ["languages", "cycle"]), strings(["zh_hans", "en"]))
        TestKit.expect(!FirstRunLanguages.needed(document: model.document))
        await model.flush()
        let sent = await fake.receivedPatches
        TestKit.expectEqual(sent.last?.value(at: ["languages", "order"]), strings(["zh_hans", "en", "zh_hant", "mixed"]))
        // The blocks go whole (a partial "methods" would end the engine's reading of the old keys).
        TestKit.expect(sent.last?.value(at: ["methods", "zh_hans", "full", "aux_code_scheme"]) != nil, "methods whole")
        TestKit.expect(sent.last?.value(at: ["methods", "zh_hant", "zhuyin", "layout"]) != nil, "methods whole")
        TestKit.expect(sent.last?.value(at: ["shape_tables"]) != nil)
        TestKit.expect(!model.writeFirstRun(choice, withHant: true), "the second time: left alone")
        // The settings already have languages (set in Settings): never asked.
        let configured = FakeBackend(config: MergePatch.apply(SocketTest.json(#"{"languages":{"cycle":["en"]}}"#), to: ConfigSchema.defaultDocument()))
        let other = ConfigModel(backend: configured, scheduler: ManualScheduler())
        await other.load()
        TestKit.expect(!FirstRunLanguages.needed(document: other.document))
        TestKit.expect(!other.writeFirstRun(choice, withHant: true))
    }

    TestKit.test("first run: the choices written whole agree with the installer's patch") {
        // Over the defaults the whole blocks read as the installer's patch says (each choice).
        var choices: [FirstRunChoice] = [FirstRunLanguages.preselected(interfaceLanguage: "zh-CN", autoVariant: "generic"),
                                         FirstRunLanguages.preselected(interfaceLanguage: "zh-TW", autoVariant: "hk")]
        var rich = choices[0]
        rich.languages = ["zh_hans", "en", "zh_hant"]
        rich.hans = ["shuangpin", "wubi"]
        rich.hant = ["zhuyin", "jyutping", "shuangpin"]
        rich.hansScheme = "sogou_shuangpin"
        rich.hantScheme = "abc_shuangpin"
        rich.fuzzyRegion = "guangdong"
        rich.hantVariant = "tw"
        rich.hantPunct = "curly"
        rich.zhuyinLayout = "hsu"
        rich.jyutpingColloquial = true
        rich.enCorrection = false
        rich.enAutoSpace = false
        rich.en = ["letters", "words"]
        choices.append(rich)
        let defaults = ConfigSchema.defaultDocument()
        for (index, choice) in choices.enumerated() {
            for withHant in [true, false] {
                guard let patch = FirstRunLanguages.patch(choice, withHant: withHant),
                      let whole = FirstRunLanguages.applying(choice, withHant: withHant, to: defaults) else {
                    TestKit.fail("choice \(index)")
                    continue
                }
                let written = InputState(document: whole)
                // What the patch merged into the defaults gives, for what the patch has.
                for leaf in MergePatch.leafPaths(of: patch) {
                    guard leaf.first != "punctuation" else {
                        TestKit.expectEqual(whole.value(at: leaf), patch.value(at: leaf), "\(index): \(leaf)")
                        continue
                    }
                    let expected = patch.value(at: leaf)
                    var got = whole.value(at: leaf)
                    // The lists keep the methods the guide does not offer after its own (normalize_list), and
                    // the order 混输.
                    if leaf.count == 3 || leaf == ["languages", "order"], leaf[0] == "languages", let items = got?.arrayValue, let wanted = expected?.arrayValue {
                        got = .array(Array(items.prefix(wanted.count)))
                    }
                    if leaf.last == "fuzzy_groups" {
                        TestKit.expectEqual(Set((got?.arrayValue ?? []).compactMap(\.stringValue)), Set((expected?.arrayValue ?? []).compactMap(\.stringValue)), "\(index): \(leaf)")
                    } else {
                        TestKit.expectEqual(got, expected, "\(index) hant \(withHant): \(leaf)")
                    }
                }
                TestKit.expect(written.methods.inUserFile)
                if !withHant { TestKit.expectEqual(whole.value(at: ["punctuation"]), defaults.value(at: ["punctuation"])) }
            }
        }
    }

    TestKit.test("first run: an upgrade from 1.8 keeps its old settings, and the guide starts from them") {
        // A 1.8 user: flat keys only (the window's document is the engine's reading of them).
        let old = MergePatch.apply(SocketTest.json(#"""
            {"engine":{"fuzzy_pinyin":true,"fuzzy_groups":["z_zh","an_ang"],"shuangpin_scheme":"ziranma_shuangpin",
                       "auto_space":false,"wubi_auto_commit":false,"wubi_code_hint":true},
             "advanced":{"aux_code":true,"aux_code_scheme":"strokes","aux_code_key":"/","aux_code_match":"any"},
             "english":{"correction":false,"mixed_in_sentence":true}}
            """#), to: ConfigSchema.defaultDocument())
        let before = InputMethods(config: old)
        let choice = FirstRunLanguages.preselected(interfaceLanguage: "zh-CN", autoVariant: "generic", document: old)
        TestKit.expectEqual(choice.hansScheme, "ziranma_shuangpin", "the scheme the user has")
        TestKit.expect(!choice.enCorrection && !choice.enAutoSpace, "the English settings the user has")
        guard let whole = FirstRunLanguages.applying(choice, withHant: true, to: old) else { return TestKit.fail("not written") }
        let after = InputMethods(config: whole)
        TestKit.expect(after.inUserFile)
        TestKit.expectEqual(after.hansPinyin, before.hansPinyin, "aux code, fuzzy, mixed, scheme")
        TestKit.expectEqual(after.hansWubi, before.hansWubi)
        // Traditional's pinyin, Simplified's copies. (Full pinyin's object has no shuangpin_scheme,
        // as the engine writes it: read back, that unused field is the default, in the C++ too.)
        var hantBefore = before.hantPinyin, hantAfter = after.hantPinyin
        hantBefore["full"]?.shuangpinScheme = ""
        hantAfter["full"]?.shuangpinScheme = ""
        TestKit.expectEqual(hantAfter, hantBefore, "Traditional's pinyin, Simplified's copies")
        TestKit.expect(!after.wordsCorrection && !after.wordsAutoSpace)
        TestKit.expectEqual(whole.value(at: ["methods", "zh_hans", "full", "aux_code"]), .bool(true), "in the file's blocks")
        TestKit.expectEqual(whole.value(at: ["methods", "en", "words", "correction"]), .bool(false))
    }

    TestKit.test("first run: fuzzy pinyin starts as the user's settings have it, and \"off\" turns it off") {
        func upgrade(_ groups: String) -> JSONValue {
            MergePatch.apply(try! JSONValue.parse(#"{"engine":{"fuzzy_pinyin":true,"fuzzy_groups":\#(groups)}}"#),
                             to: ConfigSchema.defaultDocument())
        }
        func fuzzy(_ document: JSONValue?) -> [Bool] {
            let m = InputMethods(config: document ?? .null)
            return ["full", "shuangpin"].map { m.hansPinyin[$0]?.fuzzyPinyin ?? false }
        }
        // Nothing on: "off", and "custom" is not offered.
        let fresh = FirstRunLanguages.preselected(interfaceLanguage: "zh-CN", autoVariant: "generic",
                                                  document: ConfigSchema.defaultDocument())
        TestKit.expectEqual(fresh.fuzzyRegion, "off")
        TestKit.expectEqual(FirstRunLanguages.fuzzyOptions(fresh), FirstRunLanguages.fuzzyRegions)
        // A region's pairs (any order): that region is shown, and what is written keeps it on.
        let east = upgrade(#"["in_ing","z_zh","c_ch","s_sh","an_ang","en_eng"]"#)
        TestKit.expectEqual(fuzzy(east), [true, true], "the 1.8 keys read")
        var choice = FirstRunLanguages.preselected(interfaceLanguage: "zh-CN", autoVariant: "generic", document: east)
        TestKit.expectEqual(choice.fuzzyRegion, "east")
        TestKit.expect(!FirstRunLanguages.fuzzyOptions(choice).contains(FirstRunLanguages.fuzzyKept))
        TestKit.expectEqual(fuzzy(FirstRunLanguages.applying(choice, withHant: true, to: east)), [true, true])
        // "Off" chosen: off in effect, for both ticked methods.
        choice.fuzzyRegion = "off"
        TestKit.expectEqual(fuzzy(FirstRunLanguages.applying(choice, withHant: true, to: east)), [false, false])
        // Pairs of no region: "custom" is shown and offered, and keeps them; "off" turns them off.
        let odd = upgrade(#"["z_zh","an_ang"]"#)
        var custom = FirstRunLanguages.preselected(interfaceLanguage: "zh-CN", autoVariant: "generic", document: odd)
        TestKit.expectEqual(custom.fuzzyRegion, FirstRunLanguages.fuzzyKept)
        TestKit.expectEqual(FirstRunLanguages.fuzzyOptions(custom).last, FirstRunLanguages.fuzzyKept)
        let kept = FirstRunLanguages.applying(custom, withHant: true, to: odd)
        TestKit.expectEqual(fuzzy(kept), [true, true])
        TestKit.expectEqual(InputMethods(config: kept ?? .null).hansPinyin["full"]?.fuzzyGroups,
                            InputMethods(config: odd).hansPinyin["full"]?.fuzzyGroups)
        custom.fuzzyRegion = "off"
        TestKit.expect(FirstRunLanguages.fuzzyOptions(custom).contains(FirstRunLanguages.fuzzyKept), "still offered")
        TestKit.expectEqual(fuzzy(FirstRunLanguages.applying(custom, withHant: true, to: odd)), [false, false])
        // Full pinyin and shuangpin not alike: "custom".
        let eastWhole = FirstRunLanguages.applying(FirstRunLanguages.preselected(interfaceLanguage: "zh-CN", autoVariant: "generic",
                                                                                 document: east), withHant: true, to: east) ?? .null
        let mixed = eastWhole.setting(["methods", "zh_hans", "shuangpin", "fuzzy_pinyin"], to: .bool(false))
        TestKit.expectEqual(fuzzy(mixed), [true, false])
        TestKit.expectEqual(FirstRunLanguages.fuzzyRegion(of: InputMethods(config: mixed)), FirstRunLanguages.fuzzyKept)
        // Through the model: the guide's "off" reaches the settings sent.
        let fake = FakeBackend(config: east)
        let model = ConfigModel(backend: fake, scheduler: ManualScheduler())
        await model.load()
        TestKit.expect(model.writeFirstRun(choice, withHant: true))
        await model.flush()
        TestKit.expectEqual(await fake.receivedPatches.last?.value(at: ["methods", "zh_hans", "full", "fuzzy_pinyin"]), .bool(false))
    }

    TestKit.test("first run: without Traditional's data a zh-TW window still writes a Chinese language") {
        // A real-like input method: its manifest lists Traditional's pinyin, whose files are missing.
        let host = makeTemporaryDirectory("first-run-host")
        let data = host.appendingPathComponent("Contents/Resources/data", isDirectory: true)
        try? FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let manifest = #"{"schema":1,"generation":1,"files":[{"role":"pinyin_hant_dict","path":"hant/pinyin.dict","size":10},"#
            + #"{"role":"pinyin_hant_idx","path":"hant/pinyin.idx","size":3},{"role":"pinyin_hant_topn","path":"hant/pinyin.topn","size":4}]}"#
        try? Data(manifest.utf8).write(to: data.appendingPathComponent("dictionary_manifest.json"))
        let f = await Fixture.make()
        let input = InputController(model: f.model, availability: { InputDataAvailability.of(inputMethodAt: host) })
        TestKit.expect(!input.availabilityKnown, "not read yet: the guide waits")
        await input.loadAvailability()
        TestKit.expect(input.availabilityKnown)
        TestKit.expect(!input.availability.hantReady, "the files are missing")
        let withHant = input.availability.hantReady
        let choice = FirstRunLanguages.preselected(interfaceLanguage: "zh-TW", autoVariant: "tw", withHant: withHant,
                                                   document: f.model.document)
        TestKit.expectEqual(choice.languages, ["zh_hans", "en"], "Simplified, as Traditional cannot be used")
        TestKit.expect(!choice.hantFirst)
        TestKit.expect(f.model.writeFirstRun(choice, withHant: withHant))
        let cycle = f.model.document.value(at: ["languages", "cycle"])?.arrayValue ?? []
        TestKit.expect(cycle.contains(.string("zh_hans")), "a Chinese language in the cycle: \(cycle)")
        // A choice made before the data was known (Traditional ticked) is written with Simplified.
        var early = FirstRunLanguages.preselected(interfaceLanguage: "zh-TW", autoVariant: "tw")
        TestKit.expectEqual(early.languages, ["zh_hant", "en"])
        for withHant in [false] {
            let written = FirstRunLanguages.applying(early, withHant: withHant, to: ConfigSchema.defaultDocument())
            let cycle = written?.value(at: ["languages", "cycle"])?.arrayValue ?? []
            TestKit.expect(cycle.contains(.string("zh_hans")), "never a cycle without Chinese: \(cycle)")
            TestKit.expectEqual(FirstRunLanguages.patch(early, withHant: withHant)?.value(at: ["languages", "cycle"]),
                                strings(["zh_hans", "en"]))
        }
        early.hans = []
        TestKit.expect(!FirstRunLanguages.incomplete(early, withHant: false), "Simplified with all of its methods")
        // The files there: Traditional is offered, first.
        for (role, path, size) in [("pinyin_hant_dict", "hant/pinyin.dict", 10), ("pinyin_hant_idx", "hant/pinyin.idx", 3),
                                   ("pinyin_hant_topn", "hant/pinyin.topn", 4)] {
            _ = role
            try? FileManager.default.createDirectory(at: data.appendingPathComponent("hant"), withIntermediateDirectories: true)
            try? Data(count: size).write(to: data.appendingPathComponent(path))
        }
        let ready = InputController(model: f.model, availability: { InputDataAvailability.of(inputMethodAt: host) })
        await ready.loadAvailability()
        TestKit.expect(ready.availability.hantReady)
        let hant = FirstRunLanguages.preselected(interfaceLanguage: "zh-TW", autoVariant: "tw", withHant: ready.availability.hantReady)
        TestKit.expectEqual(hant.languages, ["zh_hant", "en"])
        // The window reads it at its start, not only on the Languages & input page.
        let root = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/RootView.swift")
        TestKit.expect(root.contains(".task { await files.input.loadAvailability() }"))
    }

    TestKit.test("first run: the guide shows the card, wired to this logic") {
        let views = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/GuideLanguagesView.swift")
        let privacy = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/GuideViews.swift")
        let page = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/GuidePage.swift")
        TestKit.expect(page.contains("GuideLanguagesSection()"))
        TestKit.expect(views.contains("FirstRunLanguages.needed(document: model.document)"))
        TestKit.expect(views.contains("model.writeFirstRun(choice, withHant: withHant)"))
        TestKit.expect(views.contains("input.availabilityKnown"), "the card waits for the data to be known")
        TestKit.expect(views.contains("withHant: withHant, document: model.document"))
        // The installer's page: colloquial Cantonese first, English correction and automatic spaces.
        for key in ["jyutping.colloquial_first", "general.english_correction", "general.auto_space"] {
            TestKit.expect(views.contains(#"text.tr(""# + key + #"")"#), key)
        }
        TestKit.expect(views.contains("FirstRunLanguages.autoVariant(region: Locale.current.region?.identifier"))
        TestKit.expect(views.contains("preselected(interfaceLanguage: text.strings.language"))
        TestKit.expect(privacy.contains(#"model.boolBinding("profile.enabled")"#), "the statistics question")
        // The card only writes through the model, once.
        TestKit.expect(!views.contains("model.set(") && !views.contains("backend."))
        var keys = ["mac.guide.card_languages", "mac.guide.languages_intro", "mac.guide.languages_apply", "mac.guide.languages_done",
                    "mac.guide.languages_need_one", "mac.guide.fuzzy", "mac.guide.fuzzy_off"]
        keys += FirstRunLanguages.zhuyinLayouts.map { layout in "zhuyin.layout_" + layout }
        keys += FirstRunLanguages.variants.map { variant in "input.variant_" + variant }
        keys += FirstRunLanguages.fuzzyRegions.dropFirst().map { region in "fuzzy.region_" + region }
        for language in ["zh-CN", "en-US", "zh-TW"] {
            let table = UIStrings.load(language: language, from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
            for key in keys {
                TestKit.expect(table.resolution(of: key).layer != nil, "\(key) in \(language)")
            }
        }
    }
}
