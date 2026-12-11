// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

import Foundation

@MainActor
func registerPageTests() {
    func strings(_ language: String) -> UIStrings {
        UIStrings.load(language: language, from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
    }

    TestKit.test("pages: the sidebar has the thirteen pages in the order of the Windows window, and the setup guide before About") {
        TestKit.expectEqual(PageRegistry.sidebar.map(\.page),
                            [.general, .skin, .fuzzy, .keys, .dictionary, .wordlists, .phrases, .learning, .models, .advanced, .privacy,
                             .update, .guide, .about])
        TestKit.expectEqual(PageRegistry.all.filter { !$0.isShown }.map(\.page), [])
        TestKit.expectEqual(PageRegistry.all.count, SettingsPage.allCases.count, "every page has an entry")
        TestKit.expectEqual(Set(PageRegistry.all.map(\.page)).count, PageRegistry.all.count, "no page twice")
    }

    TestKit.test("pages: every title resolves in both languages") {
        for language in ["zh-CN", "en-US"] {
            let strings = strings(language)
            for info in PageRegistry.all {
                TestKit.expect(strings.resolution(of: info.titleKey).layer != nil, "\(info.titleKey) in \(language)")
            }
        }
        TestKit.expectEqual(strings("zh-CN")("nav.wordlists"), "自定义词表")
        TestKit.expectEqual(strings("en-US")("nav.fuzzy"), "Fuzzy pinyin")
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
        TestKit.expectEqual(PageRegistry.page(editing: ConfigKey("engine.fuzzy_groups")), .fuzzy)
        TestKit.expectEqual(PageRegistry.page(editing: ConfigKey("privacy.collect_input")), .privacy)
    }

    TestKit.test("pages: the views use exactly the keys their page owns") {
        let structs: [SettingsPage: String] = [.general: "GeneralPage", .fuzzy: "FuzzyPage", .keys: "KeysPage",
                                               .dictionary: "DictionaryPage", .wordlists: "WordListsPage",
                                               .phrases: "PhrasesPage", .advanced: "AdvancedPage",
                                               .privacy: "PrivacyPage", .about: "AboutPage", .learning: "LearningPage",
                                               .skin: "SkinPage", .models: "ModelsPage", .update: "UpdatePage",
                                               .guide: "GuidePage"]
        let bodies = pageBodies()
        // A page writes a key through a binding or `model.set`; it may also read others to enable controls.
        let writes = try! NSRegularExpression(pattern: #"(?:boolBinding|choiceBinding|intBinding|memberBinding|fontSizeBinding|boxLookBinding|settingsThemeBinding|roleBinding|model\.set)\("([A-Za-z_.]+)""#)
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
            // A row of the Models page writes more than its menu's key (ModelRules.changes), and its
            // number box is a view of its own.
            let byRows = page != .models ? [] : Set(["plugins.enable", "learning.translator", "voice.enable", "voice.model"]
                + ModelRole.allCases.compactMap { $0.contextKey?.description })
            TestKit.expectEqual(keys(writes, in: body).union(byRows), owned, "configuration keys written by \(name)")
            TestKit.expect(keys(reads, in: body).isSubset(of: owned), "\(name) reads a key of another page: \(keys(reads, in: body).subtracting(owned))")
        }
        // The window shows every sidebar page.
        let root = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/RootView.swift")
        for (page, name) in structs { TestKit.expect(root.contains(": \(name)()"), "RootView does not show \(name) for \(page)") }
    }

    TestKit.test("pages: every choice the pages offer has a text") {
        for language in ["zh-CN", "en-US"] {
            let strings = strings(language)
            var keys: [String] = []
            keys += ConfigSchema.inputStyles.map(InputStyleChoice.titleKey)
            keys += ConfigSchema.shuangpinSchemes.map(ShuangpinChoice.titleKey)
            keys += ConfigSchema.pageUpKeys.map(PageKeyChoice.titleKey)
            keys += ConfigSchema.pageDownKeys.map(PageKeyChoice.titleKey)
            keys += FontSizeChoice.allCases.map(\.titleKey)
            for key in keys { TestKit.expect(strings.resolution(of: key).layer != nil, "\(key) in \(language)") }
        }
        TestKit.expectEqual(Set(ConfigSchema.inputStyles.map(InputStyleChoice.titleKey)).count, 4, "four styles, four texts")
        TestKit.expectEqual(Set(ConfigSchema.shuangpinSchemes.map(ShuangpinChoice.titleKey)).count, 5)
        TestKit.expectEqual(Set(ConfigSchema.pageUpKeys.map(PageKeyChoice.titleKey)).count, 4)
        TestKit.expectEqual(Set(ConfigSchema.pageDownKeys.map(PageKeyChoice.titleKey)).count, 4)
    }

    TestKit.test("pages: font sizes and fuzzy pairs") {
        TestKit.expectEqual(FontSizeChoice.allCases.map(\.point), ConfigSchema.fontPoints)
        TestKit.expectEqual(FontSizeChoice.choice(forPoint: 12), .small)
        TestKit.expectEqual(FontSizeChoice.choice(forPoint: 8), .small)
        TestKit.expectEqual(FontSizeChoice.choice(forPoint: 13), .medium)
        TestKit.expectEqual(FontSizeChoice.choice(forPoint: 14), .medium)
        TestKit.expectEqual(FontSizeChoice.choice(forPoint: 16), .medium)
        TestKit.expectEqual(FontSizeChoice.choice(forPoint: 17), .large)
        TestKit.expectEqual(FontSizeChoice.choice(forPoint: 40), .large)
        for choice in FontSizeChoice.allCases { TestKit.expectEqual(FontSizeChoice.choice(forPoint: choice.point), choice) }
        let shown = FuzzyLayout.initials + FuzzyLayout.finals
        TestKit.expectEqual(Set(shown), Set(ConfigSchema.fuzzyGroups), "every pair is on the page once")
        TestKit.expectEqual(shown.count, ConfigSchema.fuzzyGroups.count)
        TestKit.expectEqual(FuzzyLayout.label(for: "z_zh"), "z = zh")
        TestKit.expectEqual(FuzzyLayout.label(for: "wang_huang"), "wang = huang")
    }

    TestKit.test("pages: the router shows the pages of the sidebar") {
        let router = Router()
        TestKit.expectEqual(router.selection, .general)
        TestKit.expect(router.select(.privacy))
        TestKit.expectEqual(router.selection, .privacy)
        TestKit.expect(router.select(id: "fuzzy"))
        TestKit.expectEqual(router.selection, .fuzzy)
        TestKit.expect(!router.select(id: "nope"))
        TestKit.expect(!router.select(id: ""))
        TestKit.expectEqual(router.selection, .fuzzy)
        TestKit.expectEqual(Router(initial: .update).selection, .update)
        TestKit.expectEqual(Router(initial: .about).selection, .about)
        for page in PageRegistry.sidebar.map(\.page) {
            TestKit.expect(router.select(id: page.rawValue), "\(page) by its id")
            TestKit.expectEqual(router.selection, page)
        }
    }

    TestKit.test("pages: the --page argument") {
        TestKit.expectEqual(Router.initialPage(arguments: ["app", "--page", "keys"]), .keys)
        TestKit.expectEqual(Router.initialPage(arguments: ["app"]), .general)
        TestKit.expectEqual(Router.initialPage(arguments: ["app", "--page"]), .general)
        TestKit.expectEqual(Router.initialPage(arguments: ["app", "--page", "bogus"]), .general)
        TestKit.expectEqual(Router.initialPage(arguments: ["app", "--page", "update"]), .update)
        TestKit.expectEqual(Router.initialPage(arguments: ["app", "--page", "models"]), .models)
        TestKit.expectEqual(Router.initialPage(arguments: ["app", "--page", "skin"]), .skin)
        TestKit.expectEqual(Router.initialPage(arguments: ["--page", "about", "--page", "keys"]), .about, "the first one")
    }
}
