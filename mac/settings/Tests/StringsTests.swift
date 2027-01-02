// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The strings loader (fallback chain, overlay precedence, languages) with files made for the test,
// and the real files: data/ui.*.json with the overlays in mac/settings/Resources.

import Foundation

private func regexMatches(_ pattern: String, in text: String) -> [[String]] {
    guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { return [] }
    return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
        (0..<match.numberOfRanges).map { index in
            let range = match.range(at: index)
            return range.location == NSNotFound ? "" : String(text[Range(range, in: text)!])
        }
    }
}

/// The placeholders of a text: {0}, {count}.
func placeholders(of text: String) -> Set<String> {
    Set(regexMatches(#"\{[A-Za-z0-9_]+\}"#, in: text).map { $0[0] })
}

/// A folder with a few strings files for the loader tests.
private func syntheticDirectory() -> URL {
    let directory = makeTemporaryDirectory("strings")
    func file(_ name: String, _ text: String) { writeFile(text, to: directory.appendingPathComponent(name)) }
    file("ui.en-US.json", #"{"_language_name":"English","a":"A-en","b":"B-en","c":"C-en","d":"D-en","only_en":"E","e":"E-en","n":5}"#)
    file("ui.zh-CN.json", #"{"_language_name":"简体中文","a":"A-zh","b":"B-zh","d":"D-zh","e":"E-zh"}"#)
    file("ui.mac.zh-CN.json", #"{"a":"A-mac-zh","e":""}"#)
    file("ui.mac.en-US.json", #"{"a":"A-mac-en","c":"C-mac-en","d":"D-mac-en"}"#)
    file("ui.fr-FR.json", #"{"_language_name":"Français","b":"B-fr"}"#)
    file("ui.broken.json", "{not json")
    file("ui.list.json", "[1,2]")
    file("ui.xx.yy.json", #"{"_language_name":"dotted"}"#)
    file("ui.json", #"{"_language_name":"short"}"#)
    return directory
}

@MainActor
func registerStringsTests() {
    TestKit.test("strings: lookup order is overlay(lang), base(lang), overlay(en), base(en), the key") {
        let directory = syntheticDirectory()
        let zh = UIStrings.load(language: "zh-CN", from: directory)
        TestKit.expectEqual(zh.resolution(of: "a").text, "A-mac-zh")
        TestKit.expectEqual(zh.resolution(of: "a").layer, "ui.mac.zh-CN", "the overlay beats the same language's base")
        TestKit.expectEqual(zh.resolution(of: "b").text, "B-zh")
        TestKit.expectEqual(zh.resolution(of: "b").layer, "ui.zh-CN")
        TestKit.expectEqual(zh.resolution(of: "c").text, "C-mac-en", "missing in zh: the English overlay comes before the English base")
        TestKit.expectEqual(zh.resolution(of: "d").text, "D-zh", "a key the language has beats the English overlay")
        TestKit.expectEqual(zh.resolution(of: "only_en").text, "E")
        TestKit.expectEqual(zh.resolution(of: "e").text, "", "an empty text is a text, not a gap")
        TestKit.expectEqual(zh.resolution(of: "nope").text, "nope", "a missing key shows itself")
        TestKit.expectEqual(zh.resolution(of: "nope").layer, nil)
        TestKit.expectEqual(zh("n"), "n", "values that are not strings are not texts")
        TestKit.expectEqual(zh("_language_name"), "简体中文")
        let en = UIStrings.load(language: "en-US", from: directory)
        TestKit.expectEqual(en("a"), "A-mac-en")
        TestKit.expectEqual(en("b"), "B-en")
        TestKit.expectEqual(en("d"), "D-mac-en")
        TestKit.expectEqual(en.layers.map(\.name), ["ui.mac.en-US", "ui.en-US"], "English has two layers, not four")
    }

    TestKit.test("strings: a language without files falls back to English; broken files are skipped") {
        let directory = syntheticDirectory()
        let ja = UIStrings.load(language: "ja-JP", from: directory)
        TestKit.expectEqual(ja("a"), "A-mac-en")
        TestKit.expectEqual(ja("b"), "B-en")
        TestKit.expectEqual(ja.language, "ja-JP")
        let fr = UIStrings.load(language: "fr-FR", from: directory)
        TestKit.expectEqual(fr("b"), "B-fr")
        TestKit.expectEqual(fr("a"), "A-mac-en", "French has no overlay: the English overlay")
        // Files of the language that do not parse count as empty.
        let broken = UIStrings.load(language: "broken", from: directory)
        TestKit.expectEqual(broken("a"), "A-mac-en")
        // No files at all: every key is its own text.
        let empty = UIStrings.load(language: "zh-CN", from: makeTemporaryDirectory("empty"))
        TestKit.expectEqual(empty("general.theme"), "general.theme")
    }

    TestKit.test("strings: overlay files are not languages; broken and odd files are not either") {
        let languages = UIStrings.availableLanguages(in: syntheticDirectory())
        TestKit.expectEqual(languages.map(\.code), ["zh-CN", "en-US", "fr-FR"], "the default first, then by code")
        TestKit.expectEqual(languages.first?.name, "简体中文")
        TestKit.expectEqual(languages.last?.name, "Français")
        TestKit.expect(UIStrings.availableLanguages(in: makeTemporaryDirectory("nothing")).isEmpty)
        TestKit.expect(UIStrings.isLanguageCode("zh-CN") && UIStrings.isLanguageCode("en"))
        TestKit.expect(!UIStrings.isLanguageCode("mac.zh-CN") && !UIStrings.isLanguageCode("") && !UIStrings.isLanguageCode("../x"))
    }

    TestKit.test("strings: language resolution") {
        let both = [UILanguage(code: "zh-CN", name: "a"), UILanguage(code: "en-US", name: "b")]
        func resolve(_ setting: String, _ system: [String], _ available: [UILanguage] = both) -> String {
            UIStrings.resolveLanguage(setting: setting, available: available, systemLanguages: system)
        }
        TestKit.expectEqual(resolve("zh-CN", ["en-US"]), "zh-CN", "an explicit choice wins over the system")
        TestKit.expectEqual(resolve("en-US", ["zh-Hans-CN"]), "en-US")
        TestKit.expectEqual(resolve("auto", ["zh-Hans-CN", "en-US"]), "zh-CN", "zh-Hans-CN is the same language")
        TestKit.expectEqual(resolve("auto", ["zh-TW"]), "zh-CN")
        TestKit.expectEqual(resolve("auto", ["en-GB"]), "en-US")
        TestKit.expectEqual(resolve("auto", ["fr-FR", "en-US"]), "en-US", "the first language that has a file")
        TestKit.expectEqual(resolve("auto", ["fr-FR"]), "en-US", "nothing matches: English")
        TestKit.expectEqual(resolve("auto", []), "en-US")
        TestKit.expectEqual(resolve("ja-JP", ["zh-Hans-CN"]), "zh-CN", "a code without a file is like auto")
        TestKit.expectEqual(resolve("auto", ["zh-CN"], [UILanguage(code: "en-US", name: "b")]), "en-US")
        TestKit.expectEqual(resolve("ZH-cn", ["en-US"]), "en-US", "codes are matched exactly, as the Windows program does")
        // With Traditional Chinese: by script or region, as the Windows program's ui_table_for_locale.
        let three = both + [UILanguage(code: "zh-TW", name: "c")]
        TestKit.expectEqual(resolve("auto", ["zh-Hant-TW"], three), "zh-TW")
        TestKit.expectEqual(resolve("auto", ["zh-Hant-HK"], three), "zh-TW")
        TestKit.expectEqual(resolve("auto", ["zh-HK"], three), "zh-TW")
        TestKit.expectEqual(resolve("auto", ["zh-MO"], three), "zh-TW")
        TestKit.expectEqual(resolve("auto", ["zh-TW"], three), "zh-TW")
        TestKit.expectEqual(resolve("auto", ["zh-Hans-CN"], three), "zh-CN")
        TestKit.expectEqual(resolve("auto", ["zh-SG"], three), "zh-CN", "Singapore writes Simplified")
        TestKit.expectEqual(resolve("auto", ["zh-Hans-SG"], three), "zh-CN")
        TestKit.expectEqual(resolve("auto", ["zh"], three), "zh-CN")
        TestKit.expectEqual(resolve("auto", ["yue-Hant-HK"], three), "zh-TW", "Cantonese reads Traditional")
        TestKit.expectEqual(resolve("auto", ["yue-Hans-CN"], three), "zh-CN")
        TestKit.expectEqual(resolve("auto", ["yue-Hant-HK"]), "en-US", "no Traditional file: not guessed as Simplified")
        TestKit.expectEqual(resolve("auto", ["zh-Hant-TW"]), "zh-CN", "no Traditional file: the same language")
        TestKit.expectEqual(resolve("zh-TW", ["en-US"], three), "zh-TW")
        TestKit.expectEqual(UIStrings.chineseTable(for: "en-US"), nil)
        TestKit.expectEqual(UIStrings.chineseTable(for: "zhx"), nil)
    }

    TestKit.test("strings: placeholders are replaced in one pass") {
        func sub(_ text: String, _ args: [String] = [], _ named: [String: String] = [:]) -> String {
            UIStrings.substitute(text, args: args, named: named)
        }
        TestKit.expectEqual(sub("{0} of {1}", ["3", "9"]), "3 of 9")
        TestKit.expectEqual(sub("{1}{0}", ["a", "b"]), "ba")
        TestKit.expectEqual(sub("{0} and {0}", ["x"]), "x and x")
        TestKit.expectEqual(sub("{0} {1}", ["{1}", "B"]), "{1} B", "a value is never replaced again")
        TestKit.expectEqual(sub("{count} phrases", [], ["count": "5"]), "5 phrases")
        TestKit.expectEqual(sub("{path}", [], ["path": "{path}"]), "{path}")
        TestKit.expectEqual(sub("{2} left", ["a"]), "{2} left", "no value: as written")
        TestKit.expectEqual(sub("{name} left", [], [:]), "{name} left")
        TestKit.expectEqual(sub("{01}", ["a", "b"]), "{01}", "only plain numbers are positions")
        TestKit.expectEqual(sub("{-1}", ["a"]), "{-1}")
        TestKit.expectEqual(sub("a { b } c } {", ["x"]), "a { b } c } {")
        TestKit.expectEqual(sub("{0", ["x"]), "{0")
        TestKit.expectEqual(sub("中{0}文", ["知意"]), "中知意文")
        let directory = syntheticDirectory()
        writeFile(#"{"msg":"{0}:{k}"}"#, to: directory.appendingPathComponent("ui.mac.en-US.json"))
        TestKit.expectEqual(UIStrings.load(language: "en-US", from: directory).format("msg", ["1"], named: ["k": "v"]), "1:v")
    }

    // ---- the real files ----

    func realTable(_ name: String) -> UIStrings.Table {
        UIStrings.readTable(at: URL(fileURLWithPath: TestKit.stagedStringsDirectory + "/" + name))
    }

    TestKit.test("strings: the staged folder has the Windows files and the overlays") {
        for name in ["ui.zh-CN.json", "ui.en-US.json", "ui.zh-TW.json", "ui.mac.zh-CN.json", "ui.mac.en-US.json", "ui.mac.zh-TW.json"] {
            TestKit.expect(!realTable(name).isEmpty, "\(name) is missing or empty in \(TestKit.stagedStringsDirectory)")
        }
        // The files read are the ones of the repository, not stale copies.
        for code in ["zh-CN", "en-US", "zh-TW"] {
            let original = UIStrings.readTable(at: URL(fileURLWithPath: TestKit.repositoryRoot + "/data/ui.\(code).json"))
            TestKit.expectEqual(realTable("ui.\(code).json"), original)
            let overlay = UIStrings.readTable(at: URL(fileURLWithPath: TestKit.repositoryRoot + "/mac/settings/Resources/ui.mac.\(code).json"))
            TestKit.expectEqual(realTable("ui.mac.\(code).json"), overlay)
        }
        let languages = UIStrings.availableLanguages(in: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
        // The default first, then by code, as the Windows settings list them.
        TestKit.expectEqual(languages.map(\.code), ["zh-CN", "en-US", "zh-TW"], "overlays are not languages")
        TestKit.expectEqual(languages.map(\.name), ["简体中文", "English", "繁體中文"])
    }

    TestKit.test("strings: the overlay replaces existing keys or adds mac.* keys, in both languages alike") {
        let baseZh = realTable("ui.zh-CN.json"), baseEn = realTable("ui.en-US.json")
        let overlayZh = realTable("ui.mac.zh-CN.json"), overlayEn = realTable("ui.mac.en-US.json")
        TestKit.expectEqual(Set(overlayZh.keys), Set(overlayEn.keys), "the same keys in both overlays")
        TestKit.expectEqual(Set(baseZh.keys), Set(baseEn.keys), "the Windows files have the same keys")
        for key in Set(overlayEn.keys).union(overlayZh.keys).sorted() {
            guard let textEn = overlayEn[key], let textZh = overlayZh[key] else {
                TestKit.fail("\(key) is in only one of the overlays")
                continue
            }
            if let baseText = baseEn[key] {
                // A replacement: it must say something else, and keep what the code fills in.
                TestKit.expect(baseText != textEn, "\(key): the English overlay is the same as the Windows text")
                TestKit.expect(baseZh[key] != textZh, "\(key): the Chinese overlay is the same as the Windows text")
                TestKit.expectEqual(placeholders(of: textEn), placeholders(of: baseText), "placeholders of \(key) (en)")
                TestKit.expectEqual(placeholders(of: textZh), placeholders(of: baseZh[key] ?? ""), "placeholders of \(key) (zh)")
            } else {
                TestKit.expect(key.hasPrefix("mac."), "\(key): a new key must be named mac.*")
                TestKit.expect(baseZh[key] == nil)
            }
            TestKit.expectEqual(placeholders(of: textEn), placeholders(of: textZh), "\(key): same placeholders in both languages")
        }
    }

    TestKit.test("strings: the Traditional overlay has the keys of the others, converted and checked") {
        let baseTw = realTable("ui.zh-TW.json"), baseEn = realTable("ui.en-US.json")
        let overlayTw = realTable("ui.mac.zh-TW.json"), overlayZh = realTable("ui.mac.zh-CN.json")
        TestKit.expectEqual(Set(overlayTw.keys), Set(overlayZh.keys), "the same keys as the Simplified overlay")
        // Windows 1.9.0 dropped a few keys no page uses any more from its Traditional file.
        TestKit.expect(Set(baseTw.keys).isSubset(of: Set(baseEn.keys)), "the Windows Traditional file has no keys of its own")
        for key in overlayTw.keys.sorted() {
            guard let textTw = overlayTw[key], let textZh = overlayZh[key] else { continue }
            if let baseText = baseTw[key] {
                TestKit.expect(baseText != textTw, "\(key): the Traditional overlay is the same as the Windows text")
                TestKit.expectEqual(placeholders(of: textTw), placeholders(of: baseText), "placeholders of \(key) (zh-TW)")
            }
            TestKit.expectEqual(placeholders(of: textTw), placeholders(of: textZh), "\(key): same placeholders as Simplified")
            // Written in Taiwan's terms (ui.zh-TW.json), not converted character by character.
            for (mainland, taiwan) in [("设置", "設定"), ("設置", "設定"), ("導入", "匯入"), ("導出", "匯出"), ("文件夾", "資料夾"),
                                       ("插件", "外掛"), ("快捷鍵", "快速鍵"), ("短語", "片語"), ("“", "「"), ("”", "」"),
                                       ("數據", "資料"), ("程序", "程式"), ("默認", "預設"), ("用戶", "使用者"), ("界面", "介面")] {
                TestKit.expect(!textTw.contains(mainland), "\(key): \(mainland) is written \(taiwan) in Taiwan: \(textTw)")
            }
            // Nothing is left in Simplified characters (they differ from the Traditional ones).
            TestKit.expect(textTw == textZh || textTw.unicodeScalars.contains { $0.value > 0x2E80 } || !textZh.unicodeScalars.contains { $0.value > 0x2E80 },
                           "\(key) is not converted")
        }
    }

    TestKit.test("strings: the documents opened from the app are the Mac repository's") {
        let directory = URL(fileURLWithPath: TestKit.stagedStringsDirectory)
        let base = "https://github.com/dd1000001000/zhiyi_ime_mac/blob/main/"
        for (language, suffix) in [("zh-CN", ".md"), ("en-US", ".en.md"), ("zh-TW", ".md")] {
            let strings = UIStrings.load(language: language, from: directory)
            for (key, document) in [("privacy.doc_url", "docs/privacy"), ("plugins.doc_url", "docs/model-plugins")] {
                TestKit.expectEqual(strings(key), base + document + suffix, "\(key) (\(language))")
                TestKit.expect(FileManager.default.fileExists(atPath: TestKit.repositoryRoot + "/" + document + suffix),
                               "\(document + suffix) is not in the repository")
            }
        }
        // Any other *.doc_url key must be replaced the same way.
        for key in realTable("ui.en-US.json").keys where key.hasSuffix(".doc_url") {
            for overlay in ["ui.mac.zh-CN.json", "ui.mac.en-US.json", "ui.mac.zh-TW.json"] {
                TestKit.expect(realTable(overlay)[key]?.hasPrefix(base) == true, "\(key) in \(overlay)")
            }
        }
    }

    TestKit.test("strings: a package of the wrong kind sends people to pages this app has") {
        let directory = URL(fileURLWithPath: TestKit.stagedStringsDirectory)
        for language in ["zh-CN", "en-US", "zh-TW"] {
            let strings = UIStrings.load(language: language, from: directory)
            let pageSuffix = ["zh-CN": "”页", "zh-TW": "」頁"][language] ?? " page"
            // Windows 1.8.2: the translator's card is on the Learning page, the voice models' on the
            // Voice input page (offline.place_*_web, with the page's name put in).
            for (kind, page) in [(PackImportPlace.translator, "nav.learning"), (.voice, "nav.voice"), (.glossary, "nav.learning"),
                                 (.uni, "nav.playground")] {
                let text = PackController.place(of: kind).resolve(strings)
                TestKit.expect(text.contains(strings(page)) && !text.contains("{"), "\(language) \(kind): \(text)")
                // The page named is that one, not the Models page.
                TestKit.expect(!text.contains(strings("nav.models") + pageSuffix),
                               "\(language) \(kind): not the Models page")
            }
            // The same pages for a pack given to the scheme import (Windows 1.8.2 moved the imports).
            let offline = strings("scheme.err_is_offline_pack")
            TestKit.expect(offline.contains(strings("nav.learning")) && offline.contains(strings("nav.voice")), "\(language): \(offline)")
            TestKit.expect(!offline.contains(strings("nav.models") + pageSuffix),
                           "\(language): not the Models page: \(offline)")
        }
    }

    /// The first parts of the keys of the strings files (nav, general, ...).
    let keyGroups = Set((Array(realTable("ui.en-US.json").keys) + Array(realTable("ui.mac.en-US.json").keys))
        .compactMap { $0.contains(".") ? $0.split(separator: ".").first.map(String.init) : nil })

    /// The text of every string literal in the sources that is a key of the strings files.
    func keysUsedBySources() -> Set<String> {
        // And three numbers of the file that are read and have no control.
        let configKeys = Set(ConfigSchema.specs.map { $0.key.description } + [AdvancedKeys.correctSlow, AdvancedKeys.choiceSlow, AdvancedKeys.contextTokens].map(\.description))
        let pattern = #""((?:"# + keyGroups.sorted().joined(separator: "|") + #")\.[a-z0-9_.]+)""#
        var used = Set<String>()
        for folder in ["Core", "App"] {
            let directory = TestKit.repositoryRoot + "/mac/settings/Sources/" + folder
            for file in (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [] where file.hasSuffix(".swift") {
                let source = readText(directory + "/" + file)
                for match in regexMatches(pattern, in: source) {
                    // A literal that ends in "_" or "." is the first part of a key the code puts together,
                    // one that ends in ".json" is a file's name.
                    if !configKeys.contains(match[1]), !match[1].hasSuffix(".json"),
                       let last = match[1].last, last != "_", last != "." { used.insert(match[1]) }
                }
            }
        }
        return used
    }

    TestKit.test("strings: every key the sources use resolves, in both languages") {
        let directory = URL(fileURLWithPath: TestKit.stagedStringsDirectory)
        let used = keysUsedBySources()
        TestKit.expect(used.count > 60, "the scan found only \(used.count) keys: the pattern is wrong?")
        for language in ["zh-CN", "en-US", "zh-TW"] {
            let strings = UIStrings.load(language: language, from: directory)
            for key in used.sorted() {
                TestKit.expect(strings.resolution(of: key).layer != nil, "\(key) has no text in \(language)")
            }
        }
        // Keys written in sources must also not be misspelled versions of overlay-only keys.
        let overlay = realTable("ui.mac.en-US.json")
        for key in overlay.keys where !(realTable("ui.en-US.json")[key] != nil) {
            TestKit.expect(used.contains(key), "overlay key \(key) is not used by any source (dead text)")
        }
    }

    TestKit.test("strings: every key the code puts together has a text of its own in every language") {
        // The first part of such a key in the sources, and all it is completed with.
        var made: [String: [String]] = [
            "advanced.aux_code_scheme_": ConfigSchema.auxSchemes,
            "fuzzy.region_": FirstRunLanguages.fuzzyRegions.filter { $0 != "off" } + [FirstRunLanguages.fuzzyKept],
            "general.": FontSizeChoice.allCases.map(\.rawValue),
            "input.m_": ["pinyin", "shuangpin", "zhuyin", "jyutping"],
            "input.variant_": FirstRunLanguages.variants,
            "jyutping.pair_": JyutpingMethodSettings.allLazyPairs.flatMap { [$0, $0 + "_hint"] },
            "lang.": Array(Set(["zh", "en"].flatMap { [$0] + GlossaryCatalog.targets(of: $0) })),
            "models.": ModelRole.modelsPage.map(\.rawValue)
                + ModelRole.modelsPage.map { String($0.hintKey.dropFirst("models.".count)) },
            "models.fallback_": ModelRole.modelsPage.map(\.rawValue) + ["head", "sep", "end"],
            "models.feature_off_": ["translate", "voice"],
            "models.none_usable_": ["translate", "voice"],
            "offline.kind_": [PackImportPlace.glossary, .translator, .voice, .uni].map(\.rawValue),
            "playground.mcp.": ConfigSchema.mcpMethods.flatMap { [$0.name, $0.name + "_desc"] },
            "playground.uni.": AdvancedFunction.allCases.flatMap { [$0.titleKey, $0.descriptionKey] }
                .map { String($0.dropFirst("playground.uni.".count)) } + ["title", "mixed", "memory"],
            "playground.mcp.tab_": PlaygroundController.Tab.allCases.map(\.rawValue),
            "plugins.error_": ModelRules.troubleReasons,
            "plugins.state_": ["idle", "starting", "running", "stopping", "restarting", "disabled", "none"],
            "profile.lang_": ["hans", "hant", "en"],
            "profile.scene_": ProfileScene.allCases.map(\.rawValue),
            "profile.view_": ProfileHeatView.allCases.map(\.rawValue),
            // The reasons of the helpers (tools/zhiyi_table, the word list import).
            "tables.bad_": ["columns", "code_chars", "code_length", "code_keys", "text", "unreadable", "case", "selkey", "shift"],
            "tables.warn_": ["use_preset_vocabulary", "lowered_codes", "uncoded_rows", "outside_rows", "command_rows",
                             "punctuation_rows", "lookup_rows", "extra_columns", "algebra"],
            "mixedimport.": MixedChoice.allCases.map(\.rawValue),
            "wordlists.skip_": ["format", "unreadable", "language", "no_pinyin", "code", "text", "repeated"],
            "zhuyin.layout_": ZhuyinMethodSettings.layouts,
        ]
        // The codes TableToolError.text names (it says something else for any other).
        let codes = regexMatches(#""([a-z_]+)""#, in: firstMatch(#"(?s)case "case_sensitive".*?:\n"#,
            in: readText(TestKit.repositoryRoot + "/mac/settings/Sources/Core/TableTool.swift"))?[0] ?? "").map { $0[1] }
        TestKit.expect(codes.count > 20, "the codes of TableToolError: \(codes)")
        made["tables.err_"] = codes
        // Configuration keys, put together the same way.
        let configuration: Set<String> = ["plugins."]

        let pattern = #""((?:"# + keyGroups.sorted().joined(separator: "|") + #")\.[a-z0-9_.]*)(?:\\\(|" \+)"#
        var found = Set<String>()
        for folder in ["Core", "App"] {
            let directory = TestKit.repositoryRoot + "/mac/settings/Sources/" + folder
            for file in (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [] where file.hasSuffix(".swift") {
                for match in regexMatches(pattern, in: readText(directory + "/" + file)) where !configuration.contains(match[1]) {
                    found.insert(match[1])
                }
            }
        }
        // McpKeys and McpMethod: the one beginning, kept in a constant as well.
        TestKit.expectEqual(found.sorted(), made.keys.sorted(), "the beginnings in the sources and the ones checked here")
        for code in ["zh-CN", "en-US", "zh-TW"] {
            let base = realTable("ui.\(code).json"), overlay = realTable("ui.mac.\(code).json")
            for (beginning, ends) in made {
                TestKit.expect(!ends.isEmpty, beginning)
                for key in ends.map({ beginning + $0 }) {
                    TestKit.expect(base[key] != nil || overlay[key] != nil, "\(key) has no text in \(code)")
                }
            }
        }
    }

    TestKit.test("strings: no text the sources use falls back to English in Traditional Chinese") {
        let baseEn = realTable("ui.en-US.json"), baseTw = realTable("ui.zh-TW.json"), overlayTw = realTable("ui.mac.zh-TW.json")
        for key in keysUsedBySources().sorted() where baseEn[key] != nil {
            TestKit.expect(baseTw[key] != nil || overlayTw[key] != nil, "\(key) would be shown in English in Traditional Chinese")
        }
    }

    // What only makes sense on Windows. Case-insensitive; `\\` is a path separator.
    let windowsisms = #"資源回收筒|工作列|系統匣|登錄檔|開始功能表|未套用|重新啟動電腦|Windows|\.exe\b|tray|托盘|taskbar|任务栏|Explorer|资源管理器|registry|注册表|\\|\bCtrl\b|\bAlt\b|开机|sign in|重启电脑|after a restart|Start menu|开始菜单|AppData|C:|\bWin\b|PageUp|PageDown|OK or Apply|not applied yet|未应用|回收站|Recycle Bin"#
    /// Keys the pages never show on macOS and that still carry Windows wording. Each one is
    /// here with the reason; anything else with such wording must be replaced by the overlay.
    let notShownOnMac: [String: String] = [
        "general.autostart": "startup.autostart does not exist as a control on macOS: the system starts the input method",
    ]

    TestKit.test("strings: no Windows wording is left on the pages' texts (after the overlay)") {
        let directory = URL(fileURLWithPath: TestKit.stagedStringsDirectory)
        let pages = Set(["general", "fuzzy", "keys", "dictionary", "backup", "wordlists", "words", "phrases", "advanced",
                         "privacy", "about", "punct", "error", "nav", "button", "window", "app", "mac", "learning", "offline", "lang", "voice", "update",
                         "skin", "scheme", "models", "plugins", "playground"])
        let regex = try! NSRegularExpression(pattern: windowsisms, options: [.caseInsensitive])
        var checked = 0
        for language in ["zh-CN", "en-US", "zh-TW"] {
            let strings = UIStrings.load(language: language, from: directory)
            for key in Set(realTable("ui.en-US.json").keys).union(realTable("ui.mac.en-US.json").keys).sorted()
            where pages.contains(String(key.split(separator: ".")[0])) {
                checked += 1
                let text = strings(key)
                let hit = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
                if hit && notShownOnMac[key] == nil {
                    TestKit.fail("\(language) \(key) still has Windows wording: \(text.replacingOccurrences(of: "\n", with: " ").prefix(100))")
                }
            }
        }
        TestKit.expect(checked > 750, "checked \(checked) texts")
        // The allowlist is not a place to forget things: every entry must really need it.
        let english = UIStrings.load(language: "en-US", from: directory)
        let chinese = UIStrings.load(language: "zh-CN", from: directory)
        for key in notShownOnMac.keys {
            let texts = [english(key), chinese(key)]
            let hit = texts.contains { regex.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
            TestKit.expect(hit, "\(key) is allowlisted but has no Windows wording any more")
        }
        // The keys the sources use are never on the allowlist.
        for key in keysUsedBySources() {
            TestKit.expect(notShownOnMac[key] == nil, "\(key) is shown on a page but allowlisted as not shown")
        }
    }

    TestKit.test("strings: the texts say what the Mac does (at once, no background service, this window's names)") {
        let directory = URL(fileURLWithPath: TestKit.stagedStringsDirectory)
        // What the Windows texts say of Apply, the service, graphics cards, dragging and the Enter key.
        let foreign = #"按应用|按套用|Apply or OK|后台服务|输入法后台|背景服務|IME service|background service|显卡|顯示卡|graphics card|This card|拖动|拖動|Drag to|\bEnter\b(?! (?:a|one) )"#
        let regex = try! NSRegularExpression(pattern: foreign)
        func hit(_ text: String) -> Bool { regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
        // "Enter a base word" (Windows 1.9.6) is the verb, not the key.
        TestKit.expect(hit("Press Enter to add") && hit("Enter adds") && hit("Enter: add") && !hit("Enter a base word first."))
        let used = keysUsedBySources()
        for language in ["zh-CN", "en-US", "zh-TW"] {
            let strings = UIStrings.load(language: language, from: directory)
            for key in used.sorted() where hit(strings(key)) {
                TestKit.fail("\(language) \(key): \(strings(key).prefix(100))")
            }
            // The question names the rows as the page does.
            let restore = strings("keys.restore_confirm")
            for row in ["keys.switch", "keys.style", "keys.punct", "keys.shape"] {
                let name = strings(row).trimmingCharacters(in: CharacterSet(charactersIn: ":："))
                TestKit.expect(restore.contains("\n" + name), "\(language): \(name) is not in the restore question")
            }
            // An imported table joins the cycle of "Switch input method", not of "Switch language".
            let style = strings("keys.style").trimmingCharacters(in: CharacterSet(charactersIn: ":："))
            for key in ["tables.imported", "tables.import_link_hint"] {
                TestKit.expect(strings(key).contains(style), "\(language) \(key): \(strings(key))")
            }
            // The guide's third switch is on by default: the text names it.
            TestKit.expect(strings("mac.guide.privacy_intro").contains(strings("profile.enabled")), "\(language): the guide's privacy text")
        }
        TestKit.expect(hit("按应用或确定才会保存") && hit("Nothing is saved until Apply or OK.") && !hit("Return commits it"))
    }

    TestKit.test("strings: the Windows-wording check does catch Windows wording (it is not vacuous)") {
        let regex = try! NSRegularExpression(pattern: windowsisms, options: [.caseInsensitive])
        for text in ["Press Ctrl + Space", "the Windows folder", "wordlists\\index.json", "按 Alt 键", "托盘图标", "Click OK or Apply", "There are changes not applied yet",
                     "Page: PageUp / PageDown"] {
            TestKit.expect(regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil, text)
        }
        for text in ["Control + ;", "Option", "Page Up", "~/Library/Application Support"] {
            TestKit.expect(regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) == nil, text)
        }
    }
}
