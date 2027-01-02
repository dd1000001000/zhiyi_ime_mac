// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

import Foundation

@MainActor
func registerPageTests() {
    func strings(_ language: String) -> UIStrings {
        UIStrings.load(language: language, from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
    }

    // Windows 1.8.2 added the Voice input page between Phrases and Learning (kWebPageIds); 1.9.0 made
    // Languages & input the first page, with the Fuzzy pinyin page in it.
    TestKit.test("pages: the sidebar has the sixteen pages in the order of the Windows window, and the setup guide before About") {
        // Windows 1.9.0 put the Profile page (#78) before Privacy, 1.9.3 the Playground after Advanced.
        TestKit.expectEqual(PageRegistry.sidebar.map(\.page),
                            [.input, .general, .skin, .keys, .dictionary, .wordlists, .phrases, .voice, .learning, .models, .advanced,
                             .playground, .profile, .privacy, .update, .guide, .about])
        TestKit.expectEqual(PageRegistry.all.filter { !$0.isShown }.map(\.page), [])
        TestKit.expectEqual(PageRegistry.all.count, SettingsPage.allCases.count, "every page has an entry")
        TestKit.expectEqual(Set(PageRegistry.all.map(\.page)).count, PageRegistry.all.count, "no page twice")
    }

    TestKit.test("pages: every title resolves in both languages") {
        for language in ["zh-CN", "en-US", "zh-TW"] {
            let strings = strings(language)
            for info in PageRegistry.all {
                TestKit.expect(strings.resolution(of: info.titleKey).layer != nil, "\(info.titleKey) in \(language)")
            }
        }
        TestKit.expectEqual(strings("zh-CN")("nav.wordlists"), "自定义词表")
        TestKit.expectEqual(strings("en-US")("nav.input"), "Languages & input")
        let titles = PageRegistry.sidebar.map { strings("en-US")($0.titleKey) }
        TestKit.expectEqual(Set(titles).count, titles.count, "titles differ")
    }

    TestKit.test("pages: every configuration key belongs to one page and has a schema entry, and the other way round") {
        var owner: [ConfigKey: SettingsPage] = [:]
        for info in PageRegistry.all {
            for key in info.configKeys {
                TestKit.expect(owner[key] == nil, "\(key) is edited by two pages")
                owner[key] = info.page
                TestKit.expect(ConfigSchema.spec(for: key) != nil, "\(key) of \(info.page) has no schema entry")
                TestKit.expect(info.isShown, "a hidden page edits \(key)")
            }
        }
        for spec in ConfigSchema.specs {
            TestKit.expect(owner[spec.key] != nil, "\(spec.key) is in the schema but no page edits it")
            TestKit.expectEqual(PageRegistry.page(editing: spec.key), owner[spec.key])
        }
        TestKit.expectEqual(ConfigSchema.specs.count, Set(ConfigSchema.specs.map(\.key)).count, "no key twice in the schema")
        TestKit.expectEqual(PageRegistry.page(editing: ConfigKey("engine.fuzzy_groups")), .input)
        TestKit.expectEqual(PageRegistry.page(editing: ConfigKey("advanced.aux_code_key")), .input)
        TestKit.expectEqual(PageRegistry.page(editing: ConfigKey("punctuation.auto_pair")), .general)
        TestKit.expectEqual(PageRegistry.page(editing: ConfigKey("privacy.collect_input")), .privacy)
    }

    TestKit.test("pages: the views use exactly the keys their page owns") {
        let structs: [SettingsPage: String] = [.input: "InputPage", .general: "GeneralPage", .keys: "KeysPage",
                                               .dictionary: "DictionaryPage", .wordlists: "WordListsPage",
                                               .phrases: "PhrasesPage", .advanced: "AdvancedPage",
                                               .privacy: "PrivacyPage", .about: "AboutPage", .learning: "LearningPage",
                                               .skin: "SkinPage", .models: "ModelsPage", .update: "UpdatePage",
                                               .guide: "GuidePage", .voice: "VoicePage", .playground: "PlaygroundPage"]
        // With the section views of its own keys (ViewWiringTests pageSections).
        let bodies = pageControlBodies()
        // A page writes a key through a binding or `model.set`; it may also read others to enable controls.
        let writes = try! NSRegularExpression(pattern: #"(?:boolBinding|choiceBinding|inputStyleBinding|fuzzyRegionBinding|intBinding|memberBinding|fontSizeBinding|settingsThemeBinding|roleBinding|featureBinding|translatorOnlyBinding|traceBinding|model\.set)\("([A-Za-z_.]+)""#)
        let reads = try! NSRegularExpression(pattern: #"model\.(?:bool|string|int|stringList)\("([A-Za-z_.]+)""#)
        func keys(_ expression: NSRegularExpression, in body: String) -> Set<String> {
            Set(expression.matches(in: body, range: NSRange(body.startIndex..., in: body)).map {
                String(body[Range($0.range(at: 1), in: body)!])
            })
        }
        for (page, name) in structs {
            guard let body = bodies[name] else {
                TestKit.fail("no struct \(name) in \(name).swift")
                continue
            }
            let owned = Set(PageRegistry.info(for: page).configKeys.map(\.description))
            // The rows of the Models page are a view of their own (ModelRoleRow, over plugins.<role>)
            // and write more than their key (plugins.enable, the paused keys); the context menu is a
            // view of its own. "Use this" of a voice model writes voice.model. The skin list writes
            // `theme` when a built-in look is chosen (SkinLogic.swift); Windows 1.8.3 has no control
            // of its own for it any more.
            // The Languages & input page writes its keys through its rules (InputController,
            // ConfigModel.writeInput), never one by one: its bindings are the rules' paths.
            if page == .input {
                TestKit.expectEqual(keys(writes, in: body), [], "InputPage writes no key by itself")
                TestKit.expect(body.contains("InputSwitchCard()") && body.contains("InputPanelView(panel: panel)"), "InputPage shows its parts")
                continue
            }
            // The methods' switches of the Advanced page (Windows 1.9.6) are a view of their own (McpMethodRow), and
            // 高级模型 writes its keys through its rules (AdvancedController, AdvancedTests).
            let byRows: Set<String> = page == .advanced ? Set(ConfigSchema.mcpMethods.map(\.key.description)) : page == .playground ? Set(ConfigSchema.uniSpecs.map(\.key.description)) : page == .skin ? ["theme"] : page == .voice ? ["voice.model"] : page != .models ? [] :
                Set(["plugins.enable", "plugins.translate_paused", "plugins.voice_paused"]
                    + ModelRole.allCases.map(\.pluginKey.description) + ModelRole.modelsPage.compactMap { $0.contextKey?.description })
            TestKit.expectEqual(keys(writes, in: body).union(byRows), owned, "configuration keys written by \(name)")
            TestKit.expect(keys(reads, in: body).isSubset(of: owned), "\(name) reads a key of another page: \(keys(reads, in: body).subtracting(owned))")
        }
        // The window shows every sidebar page.
        let root = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/RootView.swift")
        for (page, name) in structs { TestKit.expect(root.contains(": \(name)()"), "RootView does not show \(name) for \(page)") }
    }

    TestKit.test("pages: every choice the pages offer has a text") {
        for language in ["zh-CN", "en-US", "zh-TW"] {
            let strings = strings(language)
            var keys: [String] = []
            keys += ConfigSchema.inputStyles.map(InputStyleChoice.titleKey)
            keys += ConfigSchema.shuangpinSchemes.map(ShuangpinChoice.titleKey)
            keys += ConfigSchema.pageUpKeys.map(PageKeyChoice.titleKey)
            keys += ConfigSchema.pageDownKeys.map(PageKeyChoice.titleKey)
            keys += FontSizeChoice.allCases.map(\.titleKey)
            for key in keys { TestKit.expect(strings.resolution(of: key).layer != nil, "\(key) in \(language)") }
        }
        // Windows 1.8.3 retired the initials style (it is full pinyin now) and added the Shoudao scheme
        // (settings_view_model.cc fields, scheme_choices.cc kShuangpinLabels).
        TestKit.expectEqual(Set(ConfigSchema.inputStyles.map(InputStyleChoice.titleKey)).count, 3, "three styles, three texts")
        TestKit.expectEqual(Set(ConfigSchema.shuangpinSchemes.map(ShuangpinChoice.titleKey)).count, 6)
        TestKit.expectEqual(Set(ConfigSchema.pageUpKeys.map(PageKeyChoice.titleKey)).count, 4)
        TestKit.expectEqual(Set(ConfigSchema.pageDownKeys.map(PageKeyChoice.titleKey)).count, 4)
    }

    TestKit.test("pages: font sizes and fuzzy pairs") {
        TestKit.expectEqual(FontSizeChoice.allCases.map(\.point), ConfigSchema.fontPoints)
        TestKit.expectEqual(FontSizeChoice.choice(forPoint: 8), .xsmall)
        TestKit.expectEqual(FontSizeChoice.choice(forPoint: 10), .xsmall)
        TestKit.expectEqual(FontSizeChoice.choice(forPoint: 11), .small)
        TestKit.expectEqual(FontSizeChoice.choice(forPoint: 12), .small)
        TestKit.expectEqual(FontSizeChoice.choice(forPoint: 13), .medium)
        TestKit.expectEqual(FontSizeChoice.choice(forPoint: 14), .medium)
        TestKit.expectEqual(FontSizeChoice.choice(forPoint: 16), .medium)
        TestKit.expectEqual(FontSizeChoice.choice(forPoint: 17), .large)
        TestKit.expectEqual(FontSizeChoice.choice(forPoint: 19), .large)
        TestKit.expectEqual(FontSizeChoice.choice(forPoint: 20), .xlarge)
        TestKit.expectEqual(FontSizeChoice.choice(forPoint: 24), .xlarge)
        TestKit.expectEqual(FontSizeChoice.choice(forPoint: 25), .xxlarge)
        TestKit.expectEqual(FontSizeChoice.choice(forPoint: 40), .xxlarge)
        for choice in FontSizeChoice.allCases { TestKit.expectEqual(FontSizeChoice.choice(forPoint: choice.point), choice) }
        let shown = FuzzyLayout.initials + FuzzyLayout.finals
        TestKit.expectEqual(Set(shown), Set(ConfigSchema.fuzzyGroups), "every pair is on the page once")
        TestKit.expectEqual(shown.count, ConfigSchema.fuzzyGroups.count)
        TestKit.expectEqual(FuzzyLayout.label(for: "z_zh"), "z = zh")
        TestKit.expectEqual(FuzzyLayout.label(for: "wang_huang"), "wang = huang")
    }

    TestKit.test("pages: the router shows the pages of the sidebar") {
        let router = Router()
        TestKit.expectEqual(router.selection, .input, "Languages & input first (Windows 1.9.0)")
        TestKit.expect(router.select(.privacy))
        TestKit.expectEqual(router.selection, .privacy)
        // The old Fuzzy pinyin page is in Languages & input (settings_pages.h web_page_index).
        TestKit.expect(router.select(id: "fuzzy"))
        TestKit.expectEqual(router.selection, .input)
        TestKit.expect(!router.select(id: "nope"))
        TestKit.expect(!router.select(id: ""))
        TestKit.expectEqual(router.selection, .input)
        TestKit.expectEqual(Router(initial: .update).selection, .update)
        TestKit.expectEqual(Router(initial: .about).selection, .about)
        for page in PageRegistry.sidebar.map(\.page) {
            TestKit.expect(router.select(id: page.rawValue), "\(page) by its id")
            TestKit.expectEqual(router.selection, page)
        }
    }

    TestKit.test("pages: the --page argument") {
        TestKit.expectEqual(Router.initialPage(arguments: ["app", "--page", "keys"]), .keys)
        TestKit.expectEqual(Router.initialPage(arguments: ["app"]), .input)
        TestKit.expectEqual(Router.initialPage(arguments: ["app", "--page"]), .input)
        TestKit.expectEqual(Router.initialPage(arguments: ["app", "--page", "bogus"]), .input)
        TestKit.expectEqual(Router.initialPage(arguments: ["app", "--page", "fuzzy"]), .input, "an old page id")
        TestKit.expectEqual(Router.initialPage(arguments: ["app", "--page", "general"]), .general)
        TestKit.expectEqual(Router.initialPage(arguments: ["app", "--page", "update"]), .update)
        TestKit.expectEqual(Router.initialPage(arguments: ["app", "--page", "models"]), .models)
        TestKit.expectEqual(Router.initialPage(arguments: ["app", "--page", "skin"]), .skin)
        TestKit.expectEqual(Router.initialPage(arguments: ["--page", "about", "--page", "keys"]), .about, "the first one")
    }
}
