// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Settings search (Core/SettingsSearch.swift): the entries and their texts, matching in both
// languages and by pinyin (with the readings of data/uv_chars.tsv), ranking, the box's keys, and
// that every row an entry names is on its page.

import Foundation

@MainActor
func registerSearchTests() {
    let directory = URL(fileURLWithPath: TestKit.stagedStringsDirectory)
    func strings(_ language: String) -> UIStrings { UIStrings.load(language: language, from: directory) }
    let readings = URL(fileURLWithPath: TestKit.repositoryRoot + "/data/uv_chars.tsv")
    let table = PinyinTable.load(readings, wanted: SearchIndex.characters(of: strings("zh-CN")))
    func index(_ language: String, pinyin: PinyinTable? = nil) -> SearchIndex {
        SearchIndex(shown: strings(language), chinese: strings("zh-CN"), traditional: strings("zh-TW"), english: strings("en-US"),
                    pinyin: pinyin ?? table)
    }
    func found(_ language: String, _ query: String) -> [String] { index(language).query(query).map(\.id) }

    TestKit.test("search: every entry's keys have a text in both languages, and every title's characters a reading") {
        for entry in SettingsSearch.entries {
            for key in [entry.title] + [entry.desc].compactMap({ $0 }) + entry.options {
                TestKit.expect(strings("zh-CN")(key) != key, key + " (zh)")
                TestKit.expect(strings("en-US")(key) != key, key + " (en)")
            }
        }
        let missing = SearchIndex.characters(of: strings("zh-CN")).filter { table.readings[$0] == nil }
        TestKit.expect(missing.isEmpty, "\(missing)")
        TestKit.expectEqual(Set(SettingsSearch.entries.map { $0.page.rawValue + "/" + $0.anchor }).count,
                            SettingsSearch.entries.count, "no entry twice")
        for page in PageRegistry.sidebar {
            TestKit.expect(SettingsSearch.entries.contains { $0.page == page.page && $0.isPage }, page.page.rawValue)
        }
    }

    TestKit.test("search: every row is on a view, once") {
        let folder = TestKit.repositoryRoot + "/mac/settings/Sources/App/"
        let sources = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])
            .filter { $0.hasSuffix(".swift") }.map { readText(folder + $0) }.joined()
        // .searchAnchor("name")
        let literal = Set(sources.matches(of: /\.searchAnchor\("([a-z0-9-]+)"\)/).map { String($0.1) })
        let switches = Set(SwitchSlot.allCases.map(\.searchAnchor))
        TestKit.expect(sources.contains(".searchAnchor(slot.searchAnchor)"))
        let rows = Set(SettingsSearch.rows.map(\.anchor))
        TestKit.expectEqual(rows.subtracting(literal.union(switches)).sorted(), [], "rows without a view")
        TestKit.expectEqual(literal.union(switches).subtracting(rows).sorted(), [], "views no result names")
        TestKit.expectEqual(sources.components(separatedBy: ".searchAnchor(\"").count - 1, literal.count, "named twice")
        for (row, other) in SettingsSearch.standIn {
            TestKit.expect(rows.contains(row) && rows.contains(other), row)
        }
    }

    TestKit.test("search: Traditional Chinese, and from it the other languages") {
        TestKit.expectEqual(SearchIndex.clean(strings("zh-TW")("general.aux_code")), "輔助碼", "the Traditional table is there")
        TestKit.expect(found("zh-TW", "輔助碼").contains("input/aux-code"))
        TestKit.expect(found("zh-CN", "輔助碼").contains("input/aux-code"), "Traditional text from a Simplified interface")
        TestKit.expect(found("zh-TW", "辅助码").contains("input/aux-code"), "Simplified text from a Traditional interface")
        TestKit.expect(found("zh-TW", "fzm").contains("input/aux-code"), "pinyin too")
        TestKit.expect(found("zh-TW", "aux").contains("input/aux-code"), "English too")
        // Results are shown in the interface language.
        TestKit.expectEqual(index("zh-TW").query("輔助碼").first?.title, SearchIndex.clean(strings("zh-TW")("general.aux_code")))
    }

    TestKit.test("search: Chinese, English and pinyin, whatever the interface language") {
        TestKit.expectEqual(found("zh-CN", "辅助码").first, "input/aux-code")
        TestKit.expect(found("zh-CN", "fuzhuma").contains("input/aux-code"))
        TestKit.expectEqual(found("zh-CN", "fzm").first, "input/aux-code")
        TestKit.expect(found("en-US", "fzm").contains("input/aux-code"))
        TestKit.expect(found("en-US", "辅助码").contains("input/aux-code"))
        TestKit.expect(found("zh-CN", "shuangpin").contains("input/shuangpin-scheme"))
        TestKit.expect(found("zh-CN", "Fuzzy").contains("input/fuzzy-enable"), "case does not matter")
        // A character with several readings is found by each (重 zhong, chong).
        TestKit.expect(found("zh-CN", "chongzhi").contains("keys/keys-restore")
                       || found("zh-CN", "huifu").contains("keys/keys-restore"))
        // Several words: all of them.
        TestKit.expect(found("zh-CN", "声母 翘舌").contains("input/fuzzy-initials"))
        TestKit.expectEqual(found("zh-CN", "模糊 皮肤"), [])
        // Keywords and the config key.
        TestKit.expect(found("en-US", "modelscope").isEmpty == false || found("en-US", "download").contains("learning/packs"))
        TestKit.expect(found("zh-CN", "page_down").contains("keys/page-down"))
        TestKit.expectEqual(found("zh-CN", "ui").contains("general/language"), false, "a short word does not match config keys")
        TestKit.expectEqual(found("zh-CN", "   "), [])
        TestKit.expectEqual(found("zh-CN", "qqqqqq"), [])
        TestKit.expect(index("zh-CN").query("e").count == SettingsSearch.mostResults)
        // The offline packages of the Learning and Voice input pages, and the voice key (search.js,
        // Windows 1.8.2: they moved from the Models page).
        for query in ["离线包", "offline package"] {
            for row in ["learning/translator-offline", "voice/voice-offline"] {
                TestKit.expect(found("zh-CN", query).contains(row), query + " " + row)
                TestKit.expect(found("en-US", query).contains(row), query + " " + row)
            }
        }
        TestKit.expect(found("zh-CN", "语音键").contains("voice/voice-key"))
        TestKit.expect(found("en-US", "语音键").contains("voice/voice-key"))
        // Windows 1.9.4 (#98, #116, #117).
        for (query, row) in [("选词键", "keys/select-keys"), ("右 Control", "keys/select-keys"), ("semicolon", "keys/select-keys"),
                             ("带辅码", "input/aux-direct-first"), ("边说边出字", "voice/voice-text-in-box"),
                             ("text_in_box", "voice/voice-text-in-box")] {
            TestKit.expect(found("zh-CN", query).contains(row), query)
        }
    }

    TestKit.test("search: what a result shows and how they rank") {
        let chinese = index("zh-CN")
        let first = chinese.query("皮肤")
        TestKit.expectEqual(first.first?.id, "skin/", "the page before its rows")
        TestKit.expect(first.first?.isPage == true)
        TestKit.expectEqual(first.first?.marked, [0, 1])
        TestKit.expect(first.first?.snippet == nil)
        TestKit.expect(zip(first, first.dropFirst()).allSatisfy { $0.score >= $1.score })
        // Pinyin marks the characters it spells.
        let pinyin = chinese.query("mhy").first { $0.id == "input/fuzzy-enable" }
        TestKit.expect(pinyin?.marked.isEmpty == false, "\(String(describing: pinyin))")
        // Matched elsewhere: the line under it shows what, in the interface's language only.
        let keyword = chinese.query("telemetry").first { $0.id == "privacy/experience" }
        TestKit.expectEqual(keyword?.snippet?.match, "telemetry")
        TestKit.expectEqual(keyword?.snippet?.before, "")
        TestKit.expectEqual(keyword?.snippet?.after, "", "only the keyword that matched")
        for result in index("en-US").query("词") {
            TestKit.expect(!(result.title + (result.snippet?.match ?? "")).contains(where: PinyinTable.isHan)
                           && result.snippet?.before.contains(where: PinyinTable.isHan) != true, result.id)
        }
        TestKit.expect(chinese.query("page_down").first { $0.id == "keys/page-down" }?.snippet == nil, "the key is never shown")
        TestKit.expectEqual(SearchIndex.clean("导入…"), "导入")
        TestKit.expectEqual(SearchIndex.clean("名称： "), "名称")
    }

    TestKit.test("search: the readings table, and the search without it") {
        let data = Data("# comment\n重\t9\tzhong4,chong2\tzhong,chong\t5\t\n绿\t11\tlv4\tlv,lu\t4\t\nx\t1\ta\ta\t1\t\n".utf8)
        let parsed = PinyinTable.parse(data, wanted: ["重", "绿"])
        TestKit.expectEqual(parsed.readings["重"], ["zhong", "chong"])
        TestKit.expectEqual(parsed.readings["绿"], ["lv", "lu"])
        TestKit.expectEqual(parsed.spellings("重a绿").map { String($0.full) },
                            ["zhongalv", "zhongalu", "chongalv", "chongalu"])
        TestKit.expectEqual(parsed.spellings("重a绿").map { String($0.initials) }.first, "zal")
        TestKit.expect(parsed.spellings(String(repeating: "重", count: 10)).count <= PinyinTable.mostSpellings)
        TestKit.expect(index("zh-CN", pinyin: .empty).query("fzm").isEmpty)
        TestKit.expect(index("zh-CN", pinyin: .empty).query("辅助码").isEmpty == false)
    }

    TestKit.test("search: the box keeps the results, the arrows go round, and choosing shows the row") {
        let search = SearchController(readings: readings)
        search.follow(strings("zh-CN"), from: directory)
        search.query = "辅助码"
        TestKit.expect(search.searching && search.results.count > 3)
        search.move(-1)
        TestKit.expectEqual(search.active, search.results.count - 1)
        search.move(1)
        TestKit.expectEqual(search.active, 0)
        search.move(1)
        search.query = "辅助码方案"
        TestKit.expectEqual(search.active, 0, "new results start at the first")
        let router = Router(initial: .general)
        let number = search.results.firstIndex { $0.id == "input/aux-scheme" }!
        search.choose(number, router: router, hidden: [])
        TestKit.expectEqual(router.selection, .input)
        TestKit.expectEqual(router.target?.anchor, "aux-scheme")
        TestKit.expect(!search.searching && search.results.isEmpty)
        // A row of Traditional's zhuyin while its data is not installed: the page, no row.
        search.query = "注音 声调"
        let zhuyin = search.results.firstIndex { $0.id == "input/zy-tone" }!
        search.choose(zhuyin, router: router,
                      hidden: InputPlaces.hiddenAnchors(InputDataAvailability(hantReady: false, hantMissing: [])))
        TestKit.expectEqual(router.selection, .input)
        TestKit.expect(router.target == nil, "the page itself")
        let before = router.target
        search.query = "fzm"
        search.choose(0, router: router, hidden: [])
        TestKit.expectEqual(router.target?.anchor, "aux-code")
        TestKit.expect(router.target != before, "the same row again is a new target")
        search.query = "皮肤"
        search.choose(0, router: router, hidden: [])
        TestKit.expectEqual(router.selection, .skin)
        TestKit.expect(router.target == nil, "a page has no row")
        // The language changes under what is typed.
        search.query = "skin"
        search.follow(strings("en-US"), from: directory)
        TestKit.expect(search.results.first?.title == strings("en-US")("nav.skin"), "\(search.results)")
        search.cancel()
        TestKit.expectEqual(search.query, "")
        let requests = search.focusRequests
        search.focus()
        TestKit.expectEqual(search.focusRequests, requests + 1)
    }

    // search.js PAGE_ALIASES and ALIASES (Windows 1.9.0): the old places of the rows that moved.
    TestKit.test("search: an old page or row is found where it is now") {
        func place(_ page: String, _ anchor: String) -> String {
            SettingsSearch.resolve(page: page, anchor: anchor).map { $0.page.rawValue + "/" + $0.anchor } ?? "-"
        }
        TestKit.expectEqual(place("fuzzy", ""), "input/")
        TestKit.expectEqual(place("fuzzy", "fuzzy-region"), "input/fuzzy-region", "an old anchor keeps its name")
        TestKit.expectEqual(place("general", "input-style"), "input/languages")
        TestKit.expectEqual(place("general", "english-input"), "input/languages")
        TestKit.expectEqual(place("general", "aux-code"), "input/aux-code")
        TestKit.expectEqual(place("advanced", "aux-key"), "input/aux-key")
        TestKit.expectEqual(place("advanced", "punctuation"), "input/punctuation")
        TestKit.expectEqual(place("advanced", "auto-pair"), "general/auto-pair")
        TestKit.expectEqual(place("general", "emoji"), "general/emoji")
        TestKit.expectEqual(place("nope", ""), "-")
        let rows = Set(SettingsSearch.rows.map { $0.page.rawValue + "/" + $0.anchor })
        for (_, to) in SettingsSearch.aliases {
            TestKit.expect(rows.contains(to.page.rawValue + "/" + to.anchor), "\(to) is a row")
        }
        // Every anchor of the Languages & input page is in a panel or on the list (InputPlaces).
        for row in SettingsSearch.rows where row.page == .input {
            TestKit.expect(InputPlaces.places[row.anchor] != nil, row.anchor)
        }
    }

    TestKit.test("search: the mark goes after a moment") {
        let router = Router()
        router.show(.keys, anchor: "page-up")
        TestKit.expectEqual(router.target?.anchor, "page-up")
        let gone = await eventually { router.target == nil }
        TestKit.expect(gone)
    }
}
