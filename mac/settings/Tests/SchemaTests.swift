// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The keys the pages edit, checked against what the engine really has: data/default.json,
// mac/package/default.mac.json, engine/include/cxxime/config.h and engine/src/config.cc.

import Foundation

@MainActor private func repoPath(_ relative: String) -> String { TestKit.repositoryRoot + "/" + relative }

@MainActor private func readJSON(_ relative: String) -> JSONValue? {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: repoPath(relative))) else { return nil }
    return try? JSONValue.parse(data)
}

private func regexMatches(_ pattern: String, in text: String) -> [[String]] {
    guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { return [] }
    let whole = NSRange(text.startIndex..., in: text)
    return regex.matches(in: text, range: whole).map { match in
        (0..<match.numberOfRanges).map { index in
            let range = match.range(at: index)
            return range.location == NSNotFound ? "" : String(text[Range(range, in: text)!])
        }
    }
}

/// The C++ default of `member` in cxxime::Config (structName nil, members at 4 spaces) or in one
/// of its nested structs (members at 8 spaces), as JSON. nil when the member is not found.
func engineCodeDefault(header: String, structName: String?, member: String) -> JSONValue? {
    var body = header
    var indent = "    "
    if let structName {
        guard let start = body.range(of: "struct \(structName) {") else { return nil }
        body = String(body[start.upperBound...])
        guard let end = body.range(of: "\n    };") else { return nil }
        body = String(body[..<end.lowerBound])
        indent = "        "
    } else {
        guard let start = body.range(of: "struct Config {") else { return nil }
        body = String(body[start.upperBound...])
    }
    // A std::string without an initializer starts empty.
    if !regexMatches("^\(indent)std::string \(member)\\s*;", in: body).isEmpty { return .string("") }
    let pattern = "^\(indent)[A-Za-z_][A-Za-z0-9_:<>]*(?: [A-Za-z_][A-Za-z0-9_:<>]*)* \(member)\\s*=\\s*([^;]+?)\\s*;"
    guard let match = regexMatches(pattern, in: body).first, match.count > 1 else { return nil }
    let literal = match[1]
    if literal == "true" { return .bool(true) }
    if literal == "false" { return .bool(false) }
    if let number = Int(literal) { return .int(number) }
    if literal.hasPrefix("\""), literal.hasSuffix("\""), literal.count >= 2 { return .string(String(literal.dropFirst().dropLast())) }
    return nil
}

@MainActor
func registerSchemaTests() {
    TestKit.test("schema: every key a page edits has the engine's real default") {
        guard let defaults = readJSON("data/default.json"), let overlay = readJSON("mac/package/default.mac.json") else {
            TestKit.fail("data/default.json or mac/package/default.mac.json cannot be read")
            return
        }
        let header = readText(repoPath("engine/include/cxxime/config.h"))
        TestKit.expect(header.contains("struct Config {"), "config.h is readable")
        for spec in ConfigSchema.specs {
            let name = spec.key.description
            let fromOverlay = overlay.value(at: spec.key.path)
            let fromFile = defaults.value(at: spec.key.path)
            let expected: JSONValue?
            let source: DefaultSource
            if let fromOverlay {
                (expected, source) = (fromOverlay, .macOverlay)
            } else if let fromFile {
                (expected, source) = (fromFile, .defaultsFile)
            } else {
                switch spec.source {
                case let .engineCode(structName, member):
                    (expected, source) = (engineCodeDefault(header: header, structName: structName, member: member), spec.source)
                default:
                    (expected, source) = (nil, spec.source)
                }
            }
            guard let expected else {
                TestKit.fail("\(name): no default anywhere (declared source \(spec.source))")
                continue
            }
            TestKit.expectEqual(spec.defaultValue, expected, "default of \(name)")
            TestKit.expectEqual(spec.source, source, "where the default of \(name) comes from")
            TestKit.expect(spec.accepts(spec.defaultValue), "\(name): the default must be a value the page may write")
        }
    }

    TestKit.test("schema: the code-default reader reads the header (it finds known members, and not others)") {
        let header = readText(repoPath("engine/include/cxxime/config.h"))
        TestKit.expectEqual(engineCodeDefault(header: header, structName: nil, member: "shuangpin_scheme"), .string("xiaohe_shuangpin"))
        TestKit.expectEqual(engineCodeDefault(header: header, structName: nil, member: "fuzzy_pinyin"), .bool(false), "not the default.json value")
        TestKit.expectEqual(engineCodeDefault(header: header, structName: "PhrasesConfig", member: "enable"), .bool(true))
        TestKit.expectEqual(engineCodeDefault(header: header, structName: "EnglishConfig", member: "min_score"), .int(300))
        TestKit.expectEqual(engineCodeDefault(header: header, structName: "PhrasesConfig", member: "no_such_member"), nil)
        TestKit.expectEqual(engineCodeDefault(header: header, structName: "NoSuchConfig", member: "enable"), nil)
        TestKit.expectEqual(engineCodeDefault(header: header, structName: nil, member: "mt_device"), .string(""),
                            "a std::string without an initializer")
        TestKit.expectEqual(engineCodeDefault(header: "struct Config {\n    int count;\n};", structName: nil, member: "count"), nil,
                            "another type without an initializer has no known value")
    }

    TestKit.test("schema: keys of default.json that pages edit are a section the engine loads") {
        let loader = readText(repoPath("engine/src/config.cc"))
        TestKit.expect(loader.contains("apply_config_json"), "config.cc is readable")
        for spec in ConfigSchema.specs {
            let path = spec.key.path
            if McpKeys.isMethod(spec.key) {
                // config.cc reads every name under "methods"; which there are, and in which order, is
                // settings/mcp_methods.cc's (PlaygroundTests).
                TestKit.expect(loader.contains("j[\"playground\"][\"mcp\"]") && loader.contains("m[\"methods\"].items()"),
                               "config.cc reads the switches of the methods")
                continue
            }
            TestKit.expect(loader.contains("\"\(path.last!)\""), "config.cc has no \"\(path.last!)\" (\(spec.key))")
            if path.count > 1 {
                TestKit.expect(loader.contains("\"\(path[0])\""), "config.cc has no section \"\(path[0])\" (\(spec.key))")
            }
        }
    }

    TestKit.test("schema: options are what the engine accepts") {
        let loader = readText(repoPath("engine/src/config.cc"))
        // Fuzzy groups: the names and their order.
        let names = regexMatches(#"\{0x[0-9a-f]+, "([a-z_]+)"\}"#, in: loader).map { $0[1] }
        TestKit.expectEqual(names, ConfigSchema.fuzzyGroups, "fuzzy groups of kFuzzyGroupNames")
        // Page keys.
        TestKit.expect(loader.contains(#"load_page_key(shortcuts, "page_up", "-,[", config.page_up_key)"#), "page up keys")
        TestKit.expect(loader.contains(#"load_page_key(shortcuts, "page_down", "=.]", config.page_down_key)"#), "page down keys")
        TestKit.expectEqual(Set(ConfigSchema.pageUpKeys.filter { !$0.isEmpty }), Set("-,[".map(String.init)))
        TestKit.expect(ConfigSchema.pageUpKeys.contains(""), "none is a choice")
        TestKit.expectEqual(Set(ConfigSchema.pageDownKeys.filter { !$0.isEmpty }), Set("=.]".map(String.init)))
        // The second and third candidate's keys: what config.cc keeps, "" for the rest.
        let pairs = ConfigSchema.selectKeyPairs.filter { !$0.isEmpty }.map { "select != \"\($0)\"" }.joined(separator: " && ")
        TestKit.expect(loader.contains("if (\(pairs)) config.select_second_third.clear();"), pairs)
        TestKit.expect(ConfigSchema.selectKeyPairs.contains(""), "off is a choice")
        // Input styles.
        // 1.9.0 (issue #76): the engine reads a table style ("wubi", "table:<id>") with
        // is_table_method(style) and the pinyin styles by name; the same check against that source.
        let methods = readText(repoPath("engine/src/input_methods.cc"))
        TestKit.expect(loader.contains("if (is_table_method(style))"), "config.cc reads table styles with is_table_method")
        TestKit.expect(methods.contains(#"return method == "wubi" || !table_id_of(method).empty();"#),
                       "is_table_method takes \"wubi\" and table:<id>")
        for style in ConfigSchema.inputStyles {
            if InputMethods.isTableMethod(style) {
                TestKit.expect(style == "wubi", "the engine does not know input_style \(style)")
            } else {
                TestKit.expect(loader.contains("style == \"\(style)\""), "the engine does not know input_style \(style)")
            }
        }
        // Ranges the engine clamps to.
        TestKit.expect(loader.contains("config.page_size < 1"), "page size lower bound")
        TestKit.expect(loader.contains("config.page_size > 100"), "page size upper bound")
        TestKit.expect(ConfigSchema.pageSizes.lowerBound >= 1 && ConfigSchema.pageSizes.upperBound <= 100)
        TestKit.expect(loader.contains("config.font_size < 8") && loader.contains("config.font_size > 72"), "font point bounds")
        if let spec = ConfigSchema.spec(for: ConfigKey("style.font_point")), case let .int(range) = spec.kind {
            TestKit.expectEqual(range, 8...72)
        } else {
            TestKit.fail("style.font_point is not an int")
        }
        for point in ConfigSchema.fontPoints { TestKit.expect((8...72).contains(point)) }
        TestKit.expect(ConfigSchema.fontPoints.contains(14), "the default size is one of them")
        // Layout values: the engine only tests for "horizontal"; vertical is its default.
        TestKit.expect(ConfigSchema.layouts.contains("vertical") && ConfigSchema.layouts.contains("horizontal"))
    }

    TestKit.test("schema: shuangpin schemes are the packs of data/schemes, themes those of themes.json") {
        var ids: [String] = []
        let directory = repoPath("data/schemes/shuangpin")
        for folder in (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [] {
            if let json = readJSON("data/schemes/shuangpin/" + folder + "/scheme.json"), let id = json.value(at: ["id"])?.stringValue {
                TestKit.expectEqual(id, folder, "the id of a built-in scheme is its folder")
                ids.append(id)
            }
        }
        TestKit.expectEqual(Set(ids), Set(ConfigSchema.shuangpinSchemes))
        TestKit.expectEqual(ids.count, ConfigSchema.shuangpinSchemes.count)
        if let themes = readJSON("data/themes.json")?.value(at: ["preset_color_schemes"])?.objectValue {
            TestKit.expectEqual(Set(themes.keys), Set(ConfigSchema.themes))
        } else {
            TestKit.fail("data/themes.json has no preset_color_schemes")
        }
    }

    TestKit.test("schema: accepts is strict about type and range") {
        func spec(_ key: String) -> ConfigKeySpec { ConfigSchema.spec(for: ConfigKey(key))! }
        TestKit.expect(spec("advanced.u_mode").accepts(.bool(false)))
        TestKit.expect(!spec("advanced.u_mode").accepts(.int(1)), "1 is not a bool")
        TestKit.expect(!spec("advanced.u_mode").accepts(.string("true")))
        TestKit.expect(spec("engine.page_size").accepts(.int(3)) && spec("engine.page_size").accepts(.int(10)))
        TestKit.expect(!spec("engine.page_size").accepts(.int(2)) && !spec("engine.page_size").accepts(.int(11)))
        TestKit.expect(!spec("engine.page_size").accepts(.double(7.5)))
        TestKit.expect(!spec("engine.page_size").accepts(.double(7.0)), "7.0 would be written as 7.0, not as an integer")
        TestKit.expect(!spec("engine.page_size").accepts(.bool(true)))
        TestKit.expect(spec("theme").accepts(.string("moon_dark")) && !spec("theme").accepts(.string("moon_blue")))
        TestKit.expect(spec("shortcuts.page_up").accepts(.string("")) && spec("shortcuts.page_up").accepts(.string("[")))
        TestKit.expect(!spec("shortcuts.page_up").accepts(.string("=")), "= is a page-down key")
        TestKit.expect(spec("shortcuts.select_second_third").accepts(.string("ctrl")) && spec("shortcuts.select_second_third").accepts(.string("")))
        TestKit.expect(!spec("shortcuts.select_second_third").accepts(.string("alt")) && !spec("shortcuts.select_second_third").accepts(.string("off")))
        TestKit.expect(spec("voice.text_in_box").accepts(.bool(true)) && !spec("voice.text_in_box").accepts(.string("true")))
        TestKit.expect(spec("engine.fuzzy_groups").accepts(.array([.string("z_zh"), .string("n_l")])))
        TestKit.expect(spec("engine.fuzzy_groups").accepts(.array([])))
        TestKit.expect(!spec("engine.fuzzy_groups").accepts(.array([.string("z_zh"), .string("z_zh")])), "duplicate")
        TestKit.expect(!spec("engine.fuzzy_groups").accepts(.array([.string("x_y")])))
        TestKit.expect(!spec("engine.fuzzy_groups").accepts(.string("z_zh")))
        TestKit.expect(spec("ui.language").accepts(.string("auto")) && spec("ui.language").accepts(.string("zh-CN")))
        TestKit.expect(!spec("ui.language").accepts(.string("")) && !spec("ui.language").accepts(.string("../x")))
        TestKit.expect(spec("style.font_point").accepts(.int(8)) && !spec("style.font_point").accepts(.int(7)))
        TestKit.expect(spec("plugins.voice_paused").accepts(.string("")) && spec("plugins.voice_paused").accepts(.string("asr-x")))
        TestKit.expect(!spec("plugins.translate_paused").accepts(.string("@translator")), "a built-in value is no plugin id")
    }

    TestKit.test("schema: the initials style is retired, Shoudao is a built-in scheme (Windows 1.8.3)") {
        TestKit.expectEqual(ConfigSchema.inputStyles, ["full", "wubi", "shuangpin"])
        TestKit.expect(!ConfigSchema.spec(for: ConfigKey("engine.input_style"))!.accepts(.string("initials")),
                       "the page never writes the retired style")
        TestKit.expectEqual(InputStyleChoice.shown("initials"), "full", "an old file's initials shows as full pinyin")
        TestKit.expectEqual(InputStyleChoice.shown("wubi"), "wubi")
        TestKit.expectEqual(ConfigSchema.shuangpinSchemes.last, "shoudao_shuangpin", "after ABC, as kShuangpinLabels")
        // The engine reads the old value as full pinyin (config.cc).
        let loader = readText(repoPath("engine/src/config.cc"))
        TestKit.expect(loader.contains(#"style == "full" || style == "initials" || style == "shuangpin""#),
                       "config.cc still reads initials as a pinyin style")
    }

    TestKit.test("schema: fuzzy presets follow the engine's rules (config.h, config.cc)") {
        let header = readText(repoPath("engine/include/cxxime/config.h"))
        TestKit.expect(header.contains("inline constexpr size_t kMaxFuzzyPresets = \(ConfigSchema.maxFuzzyPresets);"), "kMaxFuzzyPresets")
        TestKit.expect(header.contains("inline constexpr size_t kMaxFuzzyPresetNameChars = \(ConfigSchema.maxFuzzyPresetNameChars);"),
                       "kMaxFuzzyPresetNameChars")
        let loader = readText(repoPath("engine/src/config.cc"))
        TestKit.expect(loader.contains(#"const std::string space = "\xE3\x80\x80";"#), "the name trims U+3000 too")
        TestKit.expect(loader.contains("if (trimmed.empty() || groups == 0 || presets.size() >= kMaxFuzzyPresets) return false;"),
                       "an empty preset or a full list is refused")
        TestKit.expect(loader.contains("if (preset.name == trimmed) return false;"), "names are distinct")

        TestKit.expectEqual(FuzzyPreset.savedName("\u{3000}Home \t"), "Home")
        TestKit.expectEqual(FuzzyPreset.savedName("   "), nil)
        TestKit.expectEqual(FuzzyPreset.savedName(String(repeating: "川", count: 20)), String(repeating: "川", count: 20))
        TestKit.expectEqual(FuzzyPreset.savedName(String(repeating: "川", count: 21)), nil, "21 characters")
        let spec = ConfigSchema.spec(for: ConfigKey("engine.fuzzy_presets"))!
        func preset(_ name: String, _ groups: [String]) -> JSONValue {
            .object(["name": .string(name), "groups": .array(groups.map(JSONValue.string))])
        }
        TestKit.expect(spec.accepts(.array([])))
        TestKit.expect(spec.accepts(.array([preset("A", ["z_zh"]), preset("B", ["n_l", "f_h"])])))
        TestKit.expect(!spec.accepts(.array([preset("A", ["z_zh"]), preset("A", ["n_l"])])), "a name twice")
        TestKit.expect(!spec.accepts(.array([preset("A", [])])), "no pair")
        TestKit.expect(!spec.accepts(.array([preset("A", ["x_y"])])), "an unknown pair")
        TestKit.expect(!spec.accepts(.array([preset("A", ["z_zh", "z_zh"])])), "a pair twice")
        TestKit.expect(!spec.accepts(.array([preset(" A", ["z_zh"])])), "a name that is not trimmed")
        TestKit.expect(!spec.accepts(.array([preset(String(repeating: "x", count: 21), ["z_zh"])])), "a long name")
        TestKit.expect(!spec.accepts(.array((0...20).map { preset("p\($0)", ["z_zh"]) })), "21 presets")
        TestKit.expect(spec.accepts(.array((0..<20).map { preset("p\($0)", ["z_zh"]) })), "20 presets")
        TestKit.expectEqual(FuzzyPreset.list(.array([preset("A", ["n_l", "z_zh"]), preset("A", ["f_h"]), .string("x")])),
                            [FuzzyPreset(name: "A", groups: ["z_zh", "n_l"])], "a repeated or bad entry is skipped, pairs in order")
    }
}
