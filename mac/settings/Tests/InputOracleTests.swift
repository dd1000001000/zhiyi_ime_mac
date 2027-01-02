// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Core/InputMethods.swift and Core/InputRules.swift against the Windows program's rules
// (settings/input_view_model.cc of v1.9.1) and the engine's own reading of the configuration, on
// made user files and edits (a generator with a fixed seed, so a failure repeats). For each edit:
// the same answer (done, or which refusal), the same values and grayed rows afterwards, and the
// patch the settings program would send, applied to the user file and read by the engine, gives
// what the Windows program has in memory: a partial "methods" patch would reset other methods.
// build_settings.sh builds the C++ side (Tests/interop/input_oracle.cc).

import Foundation

@MainActor
private func inputOracle(_ program: String, _ requests: [JSONValue]) -> [JSONValue] {
    let folder = makeTemporaryDirectory("input-oracle")
    let input = folder.appendingPathComponent("in"), output = folder.appendingPathComponent("out")
    var all: [UInt8] = []
    for request in requests {
        let bytes = Array(request.serialized().utf8)
        let n = UInt32(bytes.count)
        all += [UInt8(n & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n >> 16 & 0xFF), UInt8(n >> 24 & 0xFF)] + bytes
    }
    try? Data(all).write(to: input)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: program)
    process.arguments = [TestKit.repositoryRoot + "/data/default.json", input.path, output.path]
    do { try process.run() } catch { return [] }
    process.waitUntilExit()
    guard process.terminationStatus == 0, let data = try? Data(contentsOf: output) else { return [] }
    let bytes = Array(data)
    var at = 0
    var results: [JSONValue] = []
    while at + 4 <= bytes.count {
        let count = Int(bytes[at]) | Int(bytes[at + 1]) << 8 | Int(bytes[at + 2]) << 16 | Int(bytes[at + 3]) << 24
        at += 4
        guard at + count <= bytes.count, let json = try? JSONValue.parse(Data(bytes[at..<(at + count)])) else { return [] }
        results.append(json)
        at += count
    }
    return results
}

/// The C++ side shows fuzzy_groups as the bits (basic::); the Swift side keeps the names.
private func fuzzyMask(_ names: [String]) -> Int {
    var mask = 0
    for (bit, name) in ConfigSchema.fuzzyGroups.enumerated() where names.contains(name) { mask |= 1 << bit }
    return mask
}

private func swiftValue(_ path: String, _ value: JSONValue?) -> JSONValue? {
    guard path.hasSuffix(".fuzzy_groups"), let items = value?.arrayValue else { return value }
    return .int(fuzzyMask(items.compactMap(\.stringValue)))
}

/// What the Swift side is given for a value the C++ side is given.
private func swiftInput(_ path: String, _ value: JSONValue) -> JSONValue {
    guard path.hasSuffix(".fuzzy_groups") else { return value }
    guard case .int(let mask) = value else { return .bool(true) }  // not a number: the wrong type
    guard mask > 0 && mask <= 1023 else { return .array([]) }  // none: refused as the C++ refuses it
    return .array(ConfigSchema.fuzzyGroups.enumerated().filter { mask & (1 << $0.offset) != 0 }.map { .string($0.element) })
}

private func errorText(_ error: InputSetError?) -> String {
    switch error {
    case nil: return "none"
    case .unknownPath?: return "unknown_path"
    case .wrongType?: return "wrong_type"
    case .badValue?: return "bad_value"
    case .disabled?: return "disabled"
    }
}

/// Made user files: none, flat keys of 1.8, the sections of 1.9, odd values.
private func madeUserFile(_ rng: inout SeededGenerator) -> JSONValue {
    var file = JSONValue.object([:])
    func pick<T>(_ items: [T]) -> T { items[rng.below(items.count)] }
    if rng.below(2) == 0 {
        file = file.setting(["engine", "fuzzy_pinyin"], to: .bool(rng.below(2) == 0))
        file = file.setting(["engine", "fuzzy_groups"], to: .array((0..<rng.below(4)).map { _ in .string(pick(ConfigSchema.fuzzyGroups)) }))
        file = file.setting(["engine", "input_style"], to: .string(pick(["full", "shuangpin", "wubi"])))
        file = file.setting(["engine", "shuangpin_scheme"], to: .string(pick(["xiaohe_shuangpin", "ziranma_shuangpin", "custom:moqi"])))
        file = file.setting(["advanced", "aux_code"], to: .bool(rng.below(2) == 0))
        file = file.setting(["advanced", "aux_code_scheme"], to: .string(pick(["components", "wubi", "strokes"])))
        file = file.setting(["english", "word_mode"], to: .bool(rng.below(3) != 0))
        file = file.setting(["english", "correction"], to: .bool(rng.below(2) == 0))
        file = file.setting(["engine", "auto_space"], to: .bool(rng.below(2) == 0))
        file = file.setting(["engine", "wubi_auto_commit"], to: .bool(rng.below(2) == 0))
        if rng.below(2) == 0 {
            // Issue #93's old keys, the gather key also the lead key or no key at all. Not
            // advanced.aux_direct = true: the engine copies it to full pinyin, whose pinyin_json leaves
            // it out, so the first file with "methods" (Windows' as this program's) reads it as false
            // where the Windows program held true. Only shuangpin uses it, and the setup guide test
            // checks that shuangpin's is kept.
            file = file.setting(["advanced", "aux_code_key"], to: .string(pick(["`", "/", "x"])))
            file = file.setting(["advanced", "aux_direct"], to: .bool(false))
            // aux_direct_sentence (#96) false and no "," as the old gather key (#97) for the same reason:
            // full pinyin's copy reads as "/" from the first file with "methods". Shuangpin's own are below.
            file = file.setting(["advanced", "aux_direct_sentence"], to: .bool(false))
            // aux_direct_first (#116) too.
            file = file.setting(["advanced", "aux_direct_first"], to: .bool(false))
            file = file.setting(["advanced", "aux_gather_key"], to: .string(pick(["/", "`", "x"])))
        }
    }
    if rng.below(2) == 0 {
        let langs = ["zh_hans", "en", "zh_hant"]
        var order = langs
        if rng.below(2) == 0 { order.swapAt(0, rng.below(3)) }
        file = file.setting(["languages", "order"], to: .array(order.map(JSONValue.string)))
        let cycle = [["zh_hans", "en"], ["zh_hant"], ["en"], ["zh_hans", "zh_hant"], [], ["mixed", "zh_hans"], ["mixed"]][rng.below(7)]
        file = file.setting(["languages", "cycle"], to: .array(cycle.map(JSONValue.string)))
        if rng.below(2) == 0 {
            file = file.setting(["languages", "zh_hans", "methods"], to: .array([.string(pick(["full", "wubi", "shuangpin"]))]))
        }
        if rng.below(2) == 0 {
            file = file.setting(["languages", "zh_hant", "methods"], to: .array(["full", "zhuyin", "jyutping"].filter { _ in rng.below(2) == 0 }.map(JSONValue.string)))
            file = file.setting(["languages", "zh_hant", "input_style"], to: .string(pick(["full", "zhuyin", "jyutping", "wubi"])))
            file = file.setting(["languages", "zh_hant", "variant"], to: .string(pick(["auto", "tw", "hk", "nope"])))
        }
        if rng.below(2) == 0 {
            file = file.setting(["methods", "zh_hans", "full", "fuzzy_groups"], to: .array([.string(pick(ConfigSchema.fuzzyGroups))]))
            file = file.setting(["methods", "zh_hans", "full", "aux_code"], to: .bool(rng.below(2) == 0))
        }
        if rng.below(2) == 0 {
            file = file.setting(["methods", "zh_hant", "zhuyin", "tone"], to: .string(pick(["optional", "required", "x"])))
            file = file.setting(["methods", "zh_hant", "jyutping", "lazy"], to: .bool(rng.below(2) == 0))
            file = file.setting(["methods", "zh_hant", "jyutping", "lazy_pairs"], to: .array([.string("ng_m"), .string("n_l")]))
        }
        if rng.below(2) == 0 {
            // Issue #93: shuangpin's direct aux codes, of either language.
            let language = pick(["zh_hans", "zh_hant"])
            file = file.setting(["methods", language, "shuangpin", "aux_code"], to: .bool(rng.below(4) != 0))
            file = file.setting(["methods", language, "shuangpin", "aux_direct"], to: .bool(rng.below(3) != 0))
            file = file.setting(["methods", language, "shuangpin", "aux_code_key"], to: .string(pick(["`", "/"])))
            file = file.setting(["methods", language, "shuangpin", "aux_gather_key"], to: .string(pick(["/", "`", ",", "?"])))
            file = file.setting(["methods", language, "shuangpin", "aux_direct_sentence"], to: .bool(rng.below(2) == 0))
            file = file.setting(["methods", language, "shuangpin", "aux_direct_first"], to: .bool(rng.below(2) == 0))
            if rng.below(3) == 0 {
                file = file.setting(["methods", language, "full", "aux_direct"], to: .bool(true))
                file = file.setting(["methods", language, "full", "aux_gather_key"], to: .string("`"))
            }
        }
        if rng.below(2) == 0 {
            // Issue #96: the Tab key of the pinyin methods and of jyutping.
            let (language, method) = pick([("zh_hans", "full"), ("zh_hans", "shuangpin"), ("zh_hant", "full"),
                                           ("zh_hant", "shuangpin"), ("zh_hant", "jyutping")])
            file = file.setting(["methods", language, method, "tab_key"], to: .string(pick(["cycle", "lock", "x"])))
        }
        if rng.below(2) == 0 {
            // 混输's own settings.
            file = file.setting(["methods", "mixed", "hans"], to: .string(pick(["full", "shuangpin", "x"])))
            file = file.setting(["methods", "mixed", "hant"], to: .string(pick(["full", "zhuyin", "jyutping", "x"])))
            file = file.setting(["methods", "mixed", pick(["en", "space", "expand_on_down"])], to: .bool(rng.below(2) == 0))
            file = file.setting(["languages", "mixed", "input_style"], to: .string(pick(["zh_hans", "zh_hant", "x"])))
            file = file.setting(["style", "layout"], to: .string(pick(["horizontal", "vertical"])))
        }
        // Windows 1.9.6, from numbers of their own, so that the cases above stay the ones they were. One
        // of them would differ by nothing that matters: "aux_direct" of full pinyin, which only a
        // hand-made file has and nothing uses, is reset in memory but stays in the file, on Windows too.
        var more = SeededGenerator(state: rng.state ^ 0x196)
        if more.below(2) == 0 {
            // A state per application; whole sentences with Wubi 86 (of Traditional: never).
            file = file.setting(["languages", "memory_scope"], to: .string(["app", "global", "x"][more.below(3)]))
            file = file.setting(["methods", ["zh_hans", "zh_hant"][more.below(2)], "wubi", "sentence_input"], to: .bool(more.below(3) != 0))
        }
        if more.below(2) == 0 {
            // 混输's key, which may be one it cannot have.
            file = file.setting(["shortcuts", "mixed"], to: .string(["Ctrl+Alt+M", "disabled", "Ctrl+;", "F8"][more.below(4)]))
        }
        if rng.below(3) == 0 {
            file = file.setting(["methods", "zh_hans", "shuangpin", "shuangpin_scheme"], to: .string("ziranma_shuangpin"))
            file = file.setting(["methods", "en", "words", "auto_space"], to: .bool(false))
        }
    }
    return file
}

/// Made edits of `path`: good values and some that must be refused.
private func madeValues(_ path: String, _ current: JSONValue?, _ rng: inout SeededGenerator) -> [JSONValue] {
    func strings(_ items: [String]) -> JSONValue { .array(items.map(JSONValue.string)) }
    let field = path.split(separator: ".").last.map(String.init) ?? ""
    var out: [JSONValue] = [.int(3), .string("nope")]
    if let current { out.append(current) }
    switch current {
    case .bool(let on)?: out.append(.bool(!on))
    case .array(let items)?:
        var shuffled = items
        if shuffled.count > 1 { shuffled.swapAt(0, rng.below(shuffled.count)) }
        out += [.array(shuffled), .array(Array(items.prefix(1))), .array([]), .array(items + items.prefix(1))]
        if path == "languages.cycle" || path == "languages.order" {
            out += [strings(["zh_hant"]), strings(["en", "zh_hans", "zh_hant"]), strings(["en", "zh_hans"])]
        }
        if path.hasSuffix(".methods") { out += [strings(["zhuyin"]), strings(["full", "jyutping"])] }
        if field == "lazy_pairs" { out += [strings(["ng_m", "n_l"]), strings(["bad"])] }
    default: break
    }
    switch field {
    case "fuzzy_groups": out += [.int(1), .int(1023), .int(0), .int(1024), .int(rng.below(1023) + 1), .bool(true)]
    case "shuangpin_scheme": out += [.string("ziranma_shuangpin"), .string("custom:abc"), .string(""), .string("user")]
    case "aux_code_scheme": out += [.string("strokes"), .string("user"), .string("custom:auxone")]
    case "aux_code_key": out += [.string("/"), .string("`"), .string("x")]
    case "aux_gather_key": out += [.string("/"), .string("`"), .string(","), .string("x")]
    case "tab_key": out += [.string("lock"), .string("cycle")]
    case "aux_code_match": out += [.string("any")]
    case "shift_letter": out += [.string("capital"), .string("english")]
    case "layout": out += [.string("hsu"), .string("eten26")]
    case "tone": out += [.string("required"), .string("optional")]
    case "mode": out += [.string("char")]
    case "select_from": out += [.string("after")]
    case "space": out += [.string("commit")]
    case "esc": out += [.string("close")]
    case "memory_scope": out += [.string("app"), .string("global")]
    case "variant": out += [.string("tw"), .string("hk"), .string("auto")]
    case "input_style": out += [.string("full"), .string("shuangpin"), .string("wubi"), .string("zhuyin"), .string("jyutping"),
                                .string("table:cangjie5"), .string("table:x")]
    case "hans": out += [.string("full"), .string("shuangpin"), .string("zhuyin")]
    case "hant": out += [.string("full"), .string("zhuyin"), .string("jyutping"), .string("shuangpin")]
    case "word_mode": out += [.bool(true), .bool(false)]
    case "max_code_len": out += [.int(5), .int(7), .double(4.5)]
    case "empty_code": out += [.string("keep"), .string("clear")]
    case "select_keys": out += [.string("custom"), .string("space_digits")]
    case "select_keys_custom": out += [.string("asdf"), .string("aa"), .string("")]
    case "pinyin_lookup_key": out += [.string(";"), .string("ab"), .string("a")]
    case "words": out += [.string("chars")]
    default: break
    }
    return out
}

@MainActor
func registerInputOracleTests(oracle: String) {
    let schemes = JSONValue.object(["shuangpin": .array(ConfigSchema.shuangpinSchemes.map(JSONValue.string)),
                                    "aux": .array(ConfigSchema.auxSchemes.map(JSONValue.string))])

    func request(_ user: JSONValue, _ op: String, hantReady: Bool, _ more: [String: JSONValue] = [:]) -> JSONValue {
        var members: [String: JSONValue] = ["user": user, "op": .string(op), "hant_ready": .bool(hantReady), "schemes": schemes]
        for (key, value) in more { members[key] = value }
        return .object(members)
    }

    /// The Swift side's values after `state`, as the oracle shows them.
    func swiftValues(_ state: InputState, hantReady: Bool) -> (values: JSONValue, enabled: JSONValue) {
        var values: [String: JSONValue] = [:], enabled: [String: JSONValue] = [:]
        for path in InputRules.paths(state, hantReady: hantReady) {
            values[path] = swiftValue(path, InputRules.value(state, path, hantReady: hantReady)) ?? .null
            enabled[path] = .bool(InputRules.enabled(state, path))
        }
        return (.object(values), .object(enabled))
    }

    /// The first difference between two objects of paths, for a failure message.
    func firstDifference(_ a: JSONValue?, _ b: JSONValue?) -> String {
        let left = a?.objectValue ?? [:], right = b?.objectValue ?? [:]
        for key in Set(left.keys).union(right.keys).sorted() where left[key] != right[key] {
            return "\(key): C++ \(left[key]?.serialized() ?? "-"), Swift \(right[key]?.serialized() ?? "-")"
        }
        return "(none)"
    }

    /// The patch the settings program sends for going from `before` to `after` (ConfigModel.pendingPatch).
    func patch(_ before: JSONValue, _ after: JSONValue) -> JSONValue? {
        MergePatch.diff(from: before, to: after).map { InputMethods.completing($0, from: after) }
    }

    TestKit.test("input oracle: the setup guide keeps an upgrading user's old settings, as the engine reads them") {
        // 1.8 user files: flat keys only, none of them the default.
        let users = [
            SocketTest.json(#"""
                {"engine":{"fuzzy_pinyin":true,"fuzzy_groups":["z_zh","an_ang","in_ing"],"shuangpin_scheme":"ziranma_shuangpin",
                           "auto_space":false,"wubi_auto_commit":false,"wubi_code_hint":true,"wubi_pinyin_lookup":false,
                           "wubi_commit_first_on_fifth_key":false,"wubi_restart_on_fifth_after_miss":false},
                 "advanced":{"aux_code":true,"aux_code_scheme":"strokes","aux_code_key":"/","aux_code_match":"any","aux_code_show":true,
                             "aux_direct":true,"aux_gather_key":"`","aux_direct_sentence":true,"aux_direct_first":true},
                 "english":{"correction":false,"mixed_in_chinese":false,"mixed_in_sentence":true}}
                """#),
            SocketTest.json(#"{"engine":{"fuzzy_pinyin":true,"fuzzy_groups":["n_l"],"input_style":"shuangpin"},"advanced":{"aux_code":true}}"#),
        ]
        for (number, user) in users.enumerated() {
            for (interface, hantReady) in [("zh-CN", true), ("zh-TW", true), ("zh-TW", false), ("en-US", false)] {
                let label = "user \(number), \(interface), Traditional \(hantReady)"
                let first = inputOracle(oracle, [request(user, "load", hantReady: hantReady)])
                guard let loaded = first.first, let runtime = loaded.value(at: ["runtime"]),
                      let valuesBefore = loaded.value(at: ["values"])?.objectValue else {
                    TestKit.fail("\(label): the oracle did not read the file")
                    continue
                }
                // The guide as the window opens it, applied as ConfigModel.writeFirstRun does, sent
                // as the window's patch and merged into the user file.
                let choice = FirstRunLanguages.preselected(interfaceLanguage: interface, autoVariant: "generic",
                                                           withHant: hantReady, document: runtime)
                guard let after = FirstRunLanguages.applying(choice, withHant: hantReady, to: runtime),
                      let sent = patch(runtime, after) else {
                    TestKit.fail("\(label): nothing written")
                    continue
                }
                let written = MergePatch.apply(sent, to: user)
                TestKit.expect(written.value(at: ["methods"]) != nil && written.value(at: ["languages"]) != nil, label)
                // The engine (C++) reads the methods' values as before the guide.
                let second = inputOracle(oracle, [request(written, "load", hantReady: hantReady)])
                guard let valuesAfter = second.first?.value(at: ["values"])?.objectValue,
                      let runtimeAfter = second.first?.value(at: ["runtime"]) else {
                    TestKit.fail("\(label): the oracle did not read the written file")
                    continue
                }
                var compared = 0
                for (path, value) in valuesBefore where path.hasPrefix("methods.") {
                    compared += 1
                    TestKit.expectEqual(valuesAfter[path], value, "\(label): \(path)")
                }
                TestKit.expect(compared > 20, "\(label): \(compared) values compared")
                // And the old keys the engine keeps for Simplified's methods.
                for key in ["fuzzy_pinyin", "fuzzy_groups", "shuangpin_scheme", "auto_space", "wubi_auto_commit", "wubi_code_hint"] {
                    TestKit.expectEqual(runtimeAfter.value(at: ["engine", key]), runtime.value(at: ["engine", key]), "\(label): engine.\(key)")
                }
                // Not advanced.aux_direct, aux_direct_sentence and aux_direct_first (see madeUserFile): shuangpin's is checked below.
                for key in ["aux_code", "aux_code_scheme", "aux_code_key", "aux_code_match", "aux_code_show", "aux_gather_key"] {
                    TestKit.expectEqual(runtimeAfter.value(at: ["advanced", key]), runtime.value(at: ["advanced", key]), "\(label): advanced.\(key)")
                }
                if number == 0 {
                    // The old key of direct aux codes is shuangpin's now, in both languages (#93).
                    for language in ["zh_hans", "zh_hant"] where hantReady || language == "zh_hans" {
                        TestKit.expectEqual(valuesAfter["methods.\(language).shuangpin.aux_direct"], .bool(true), "\(label): \(language)")
                        TestKit.expectEqual(valuesAfter["methods.\(language).shuangpin.aux_gather_key"], .string("`"), "\(label): \(language)")
                        TestKit.expectEqual(valuesAfter["methods.\(language).shuangpin.aux_direct_sentence"], .bool(true), "\(label): \(language)")
                        TestKit.expectEqual(valuesAfter["methods.\(language).shuangpin.aux_direct_first"], .bool(true), "\(label): \(language)")
                    }
                }
                for key in ["correction", "mixed_in_chinese", "mixed_in_sentence"] {
                    TestKit.expectEqual(runtimeAfter.value(at: ["english", key]), runtime.value(at: ["english", key]), "\(label): english.\(key)")
                }
                // A cycle with a Chinese language, also in a zh-TW window without Traditional's data.
                let cycle = valuesAfter["languages.cycle"]?.arrayValue ?? []
                TestKit.expect(cycle.contains(.string("zh_hans")) || cycle.contains(.string("zh_hant")), "\(label): cycle \(cycle)")
                // The check sees the trap: the installer's partial patch merged as it is loses them.
                if number == 0, let partial = FirstRunLanguages.patch(choice, withHant: hantReady) {
                    let lost = inputOracle(oracle, [request(MergePatch.apply(partial, to: user), "load", hantReady: hantReady)])
                    let lostValues = lost.first?.value(at: ["values"])?.objectValue ?? [:]
                    TestKit.expect(valuesBefore.contains { $0.key.hasPrefix("methods.") && lostValues[$0.key] != $0.value },
                                   "\(label): a partial \"methods\" would reset the old settings")
                }
            }
        }
    }

    TestKit.test("input oracle: the Zhuyin panel's keyboard is the Windows program's") {
        let text = readText(TestKit.repositoryRoot + "/data/zhuyin_layouts.json")
        let layouts = try? JSONValue.parse(text)
        TestKit.expect(layouts != nil, "data/zhuyin_layouts.json")
        let ids = ZhuyinMethodSettings.layouts + ["nope", ""]
        let answers = inputOracle(oracle, ids.map {
            request(.object([:]), "zhuyin_keys", hantReady: true, ["layouts": .string(text), "layout": .string($0)])
        })
        TestKit.expectEqual(answers.count, ids.count)
        for (id, answer) in zip(ids, answers) {
            TestKit.expectEqual(ZhuyinKeyboard.json(layouts: layouts, layout: id), answer.value(at: ["zhuyin"]), "layout \(id)")
        }
        // 许氏: j carries ㄓ and ㄐ and the fourth tone; dachen's 6 the second tone.
        let hsu = ZhuyinKeyboard.keyboard(layouts: layouts, layout: "hsu")
        TestKit.expectEqual(hsu.keys["j"]?.tones, ["\u{02CB}"])
        TestKit.expect(hsu.keys["j"]?.initials.contains("\u{3110}") == true)
        TestKit.expectEqual(ZhuyinKeyboard.keyboard(layouts: layouts, layout: "dachen").keys["6"]?.tones, ["\u{02CA}"])
        TestKit.expect(ZhuyinKeyboard.keyboard(layouts: nil, layout: "dachen").keys.isEmpty, "no file: no legends")
    }

    TestKit.test("input oracle: made user files read as the engine reads them") {
        var rng = SeededGenerator(state: 62)
        var requests: [JSONValue] = []
        for _ in 0..<120 { requests.append(request(madeUserFile(&rng), "load", hantReady: rng.below(3) != 0)) }
        let answers = inputOracle(oracle, requests)
        TestKit.expectEqual(answers.count, requests.count, "the oracle answered every file")
        for (request, answer) in zip(requests, answers) {
            guard answer.value(at: ["ok"]) == .bool(true), let runtime = answer.value(at: ["runtime"]) else {
                TestKit.fail("the oracle refused \(request.serialized())")
                continue
            }
            let hantReady = request.value(at: ["hant_ready"]) == .bool(true)
            let state = InputState(document: runtime)
            let (values, enabled) = swiftValues(state, hantReady: hantReady)
            TestKit.expect(values == answer.value(at: ["values"]),
                           "values of \(request.value(at: ["user"])!.serialized()): \(firstDifference(answer.value(at: ["values"]), values))")
            TestKit.expect(enabled == answer.value(at: ["enabled"]),
                           "grayed rows of \(request.value(at: ["user"])!.serialized()): \(firstDifference(answer.value(at: ["enabled"]), enabled))")
            // Written back whole, the methods read the same (the runtime has them only from the file).
            let written = state.methods.writing(to: runtime)
            TestKit.expect(InputMethods(config: written).sameAs(state.methods), "written and read again: \(request.serialized())")
        }
    }

    TestKit.test("input oracle: every edit is answered, applied and saved as the Windows program does") {
        var rng = SeededGenerator(state: 190)
        // The files first, read by the engine: the window's document is its runtime configuration.
        var files: [(user: JSONValue, hantReady: Bool)] = []
        for _ in 0..<40 { files.append((madeUserFile(&rng), rng.below(4) != 0)) }
        let loaded = inputOracle(oracle, files.map { request($0.user, "load", hantReady: $0.hantReady) })
        TestKit.expectEqual(loaded.count, files.count, "the oracle read every file")
        var edits: [(user: JSONValue, hantReady: Bool, runtime: JSONValue, path: String, value: JSONValue)] = []
        for (file, answer) in zip(files, loaded) {
            guard let runtime = answer.value(at: ["runtime"]) else { continue }
            let state = InputState(document: runtime)
            let paths = InputRules.paths(state, hantReady: file.hantReady) + ["methods.zh_hans.letters.x", "languages.nope"]
            for path in paths where rng.below(3) == 0 || path.hasPrefix("languages") || path.contains("input_style") {
                let current = answer.value(at: ["values", path])
                for value in madeValues(path, current, &rng) where rng.below(2) == 0 {
                    edits.append((file.user, file.hantReady, runtime, path, value))
                }
            }
        }
        TestKit.expect(edits.count > 1000, "enough edits (\(edits.count))")
        let answers = inputOracle(oracle, edits.map {
            request($0.user, "set", hantReady: $0.hantReady, ["path": .string($0.path), "value": $0.value])
        })
        TestKit.expectEqual(answers.count, edits.count, "the oracle answered every edit")
        // What the Swift side's patch makes of the user file, read by the engine.
        var saved: [JSONValue] = []
        var swiftStates: [(InputState, String)] = []
        var failures = 0
        for (edit, answer) in zip(edits, answers) {
            let before = InputState(document: edit.runtime)
            var after = before
            var context = InputRules.SetContext()
            context.hantReady = edit.hantReady
            // The oracle's list (input_oracle.cc): the lists, the value configured, any "custom:" id.
            context.schemeOK = { kind, value, configured in
                value == configured || value.hasPrefix("custom:")
                    || (kind == .shuangpin ? ConfigSchema.shuangpinSchemes : ConfigSchema.auxSchemes).contains(value)
            }
            let error = InputRules.set(&after, edit.path, swiftInput(edit.path, edit.value), context: context)
            let what = "\(edit.path) = \(edit.value.serialized()) over \(edit.user.serialized())"
            if errorText(error) != answer.value(at: ["error"])?.stringValue {
                failures += 1
                if failures <= 10 {
                    TestKit.fail("answer to \(what): C++ \(answer.value(at: ["error"])?.serialized() ?? "-"), Swift \(errorText(error))")
                }
            }
            let (values, enabled) = swiftValues(after, hantReady: edit.hantReady)
            if values != answer.value(at: ["values"]) || enabled != answer.value(at: ["enabled"]) {
                failures += 1
                if failures <= 10 {
                    TestKit.fail("after \(what): \(firstDifference(answer.value(at: ["values"]), values)) \(firstDifference(answer.value(at: ["enabled"]), enabled))")
                }
            }
            let document = after.writing(to: edit.runtime, comparedWith: before)
            let user = patch(edit.runtime, document).map { MergePatch.apply($0, to: edit.user) } ?? edit.user
            saved.append(request(user, "load", hantReady: edit.hantReady))
            swiftStates.append((after, what))
            // The document the window shows has what the engine has in memory, for every key it changed.
            if let runtime = answer.value(at: ["runtime"]), let changes = MergePatch.diff(from: edit.runtime, to: document) {
                for leaf in MergePatch.leafPaths(of: changes) where document.value(at: leaf) != runtime.value(at: leaf) {
                    failures += 1
                    if failures <= 10 {
                        TestKit.fail("\(leaf.joined(separator: ".")) after \(what): C++ \(runtime.value(at: leaf)?.serialized() ?? "-"), Swift \(document.value(at: leaf)?.serialized() ?? "-")")
                    }
                    break
                }
            }
        }
        let reread = inputOracle(oracle, saved)
        TestKit.expectEqual(reread.count, saved.count, "the oracle read every saved file")
        for ((answer, again), (_, what)) in zip(zip(answers, reread), swiftStates) {
            if again.value(at: ["runtime"]) != answer.value(at: ["runtime"]) {
                failures += 1
                if failures <= 10 {
                    TestKit.fail("the saved file after \(what) reads otherwise: \(firstDifference(answer.value(at: ["values"]), again.value(at: ["values"])))")
                }
            }
        }
        TestKit.expectEqual(failures, 0, "differences in \(edits.count) edits")
    }

    TestKit.test("input oracle: copy settings from, restore defaults and the method in use") {
        var rng = SeededGenerator(state: 76)
        let methods: [(InputLanguage, String)] = [(.hans, "full"), (.hans, "shuangpin"), (.hans, "wubi"), (.hant, "full"),
                                                  (.hant, "shuangpin"), (.hant, "zhuyin"), (.hant, "jyutping"), (.hant, "wubi"),
                                                  (.hant, "table:cangjie5"), (.english, "words"), (.english, "letters")]
        var requests: [JSONValue] = []
        var cases: [(JSONValue, String, (inout InputState) -> Bool, Bool)] = []
        for _ in 0..<30 {
            var user = madeUserFile(&rng)
            // Something to copy and to restore.
            user = user.setting(["methods", "zh_hans", "shuangpin", "fuzzy_pinyin"], to: .bool(false))
                .setting(["methods", "zh_hant", "full", "mixed_space"], to: .bool(false))
                .setting(["methods", "zh_hant", "zhuyin", "layout"], to: .string("hsu"))
            let hantReady = rng.below(4) != 0
            for _ in 0..<6 {
                let (language, method) = methods[rng.below(methods.count)]
                let (fromLanguage, fromMethod) = methods[rng.below(methods.count)]
                requests.append(request(user, "copy", hantReady: hantReady, [
                    "language": .string(language.id), "method": .string(method),
                    "from_language": .string(fromLanguage.id), "from_method": .string(fromMethod)]))
                cases.append((user, "copy \(fromLanguage.id).\(fromMethod) to \(language.id).\(method)", {
                    InputRules.copyFrom(&$0, language, method, from: fromLanguage, fromMethod)
                }, hantReady))
                requests.append(request(user, "reset", hantReady: hantReady, ["language": .string(language.id), "method": .string(method)]))
                cases.append((user, "reset \(language.id).\(method)", {
                    InputRules.reset(&$0, language, method, defaults: .packageDefaults)
                }, hantReady))
            }
        }
        let loaded = inputOracle(oracle, cases.map { request($0.0, "load", hantReady: $0.3) })
        let answers = inputOracle(oracle, requests)
        TestKit.expectEqual(answers.count, requests.count, "the oracle answered every request")
        var saved: [JSONValue] = [], savedWhat: [String] = []
        for ((answer, start), (user, what, run, hantReady)) in zip(zip(answers, loaded), cases) {
            guard let runtime = start.value(at: ["runtime"]) else { continue }
            let before = InputState(document: runtime)
            var after = before
            let done = run(&after)
            TestKit.expectEqual(done ? "none" : "refused", answer.value(at: ["error"])?.stringValue ?? "", "\(what) over \(user.serialized())")
            let (values, _) = swiftValues(after, hantReady: hantReady)
            TestKit.expect(values == answer.value(at: ["values"]),
                           "\(what) over \(user.serialized()): \(firstDifference(answer.value(at: ["values"]), values))")
            // Saved as a patch, the engine reads what the Windows program has.
            let document = after.writing(to: runtime, comparedWith: before)
            let file = patch(runtime, document).map { MergePatch.apply($0, to: user) } ?? user
            saved.append(request(file, "load", hantReady: hantReady))
            savedWhat.append("\(what) over \(user.serialized())")
        }
        let expected = zip(answers, loaded).filter { $0.1.value(at: ["runtime"]) != nil }.map(\.0)
        let again = inputOracle(oracle, saved)
        TestKit.expectEqual(again.count, saved.count, "the oracle read every saved file")
        for ((reread, answer), what) in zip(zip(again, expected), savedWhat) {
            let mine = reread.value(at: ["runtime"]) ?? .null, theirs = answer.value(at: ["runtime"]) ?? .null
            let paths = MergePatch.diff(from: theirs, to: mine).map { MergePatch.leafPaths(of: $0) } ?? []
            TestKit.expect(mine == theirs, "\(what): the saved file reads otherwise: "
                + paths.map { "\($0.joined(separator: ".")) C++ \(theirs.value(at: $0)?.serialized() ?? "-"), Swift \(mine.value(at: $0)?.serialized() ?? "-")" }
                    .joined(separator: "; "))
        }

        // The method in use, from input_state.json as the input method writes it.
        let states: [JSONValue] = [.null, .object(["language": .string("zh_hant")]), .object(["language": .string("en")]),
                                   .object(["chinese_mode": .bool(false)]), .object(["chinese_mode": .bool(true)]),
                                   .object(["language": .string("mixed")]), .object(["language": .string("xx")]), .string("bad"),
                                   // 混输 with the state it was entered from, whole and not.
                                   SocketTest.json(#"{"language":"mixed","mixed_return":{"language":"en","full_shape":false,"chinese_punct":true}}"#),
                                   SocketTest.json(#"{"language":"mixed","mixed_return":{"language":"zh_hant","full_shape":true,"chinese_punct":true}}"#),
                                   SocketTest.json(#"{"language":"mixed","mixed_return":{"language":"en"}}"#)]
        var nowRequests: [JSONValue] = []
        for _ in 0..<20 {
            let user = madeUserFile(&rng)
            for state in states {
                nowRequests.append(request(user, "now", hantReady: rng.below(3) != 0, ["state": state, "mixed_ready": .bool(rng.below(3) != 0)]))
            }
        }
        let nows = inputOracle(oracle, nowRequests)
        TestKit.expectEqual(nows.count, nowRequests.count)
        for (request, answer) in zip(nowRequests, nows) {
            guard let runtime = answer.value(at: ["runtime"]) else { continue }
            let now = InputRules.now(InputState(document: runtime), saved: request.value(at: ["state"]),
                                     hantReady: request.value(at: ["hant_ready"]) == .bool(true),
                                     mixedReady: request.value(at: ["mixed_ready"]) == .bool(true))
            TestKit.expectEqual(JSONValue.object(["language": .string(now.language.id), "method": .string(now.method), "mixed": .bool(now.mixed)]),
                                answer.value(at: ["now"]) ?? .null, request.serialized())
        }
    }

    TestKit.test("input oracle: 混输 is ticked and unticked as the Windows program does") {
        var rng = SeededGenerator(state: 193)
        var requests: [JSONValue] = []
        for _ in 0..<60 {
            requests.append(request(madeUserFile(&rng), "tick_mixed", hantReady: rng.below(3) != 0, ["on": .bool(rng.below(2) == 0)]))
        }
        let answers = inputOracle(oracle, requests)
        let loaded = inputOracle(oracle, requests.map { request($0.value(at: ["user"])!, "load", hantReady: true) })
        TestKit.expectEqual(answers.count, requests.count)
        TestKit.expectEqual(loaded.count, requests.count)
        var saved: [JSONValue] = []
        for (asked, start) in zip(requests, loaded) {
            let runtime = start.value(at: ["runtime"]) ?? .object([:]), user = asked.value(at: ["user"])!
            let before = InputState(document: runtime)
            var after = before
            InputRules.tickMixed(&after, asked.value(at: ["on"]) == .bool(true))
            let file = patch(runtime, after.writing(to: runtime, comparedWith: before)).map { MergePatch.apply($0, to: user) } ?? user
            saved.append(request(file, "load", hantReady: true))
        }
        let again = inputOracle(oracle, saved)
        TestKit.expectEqual(again.count, answers.count)
        for ((answer, reread), asked) in zip(zip(answers, again), requests) {
            TestKit.expect(answer.value(at: ["runtime"]) == reread.value(at: ["runtime"]), asked.serialized())
        }
    }

    TestKit.test("input oracle: restore defaults restores the package's settings") {
        // InputMethods.packageDefaults against data/default.json as the engine reads it.
        guard let answer = inputOracle(oracle, [request(.object([:]), "load", hantReady: true)]).first,
              let runtime = answer.value(at: ["runtime"]) else {
            TestKit.fail("the oracle did not read an empty file")
            return
        }
        // The input method reports the numbers behind the advice of 高级模型 (AdvancedLogic.swift).
        TestKit.expectEqual(runtime.value(at: AdvancedKeys.correctSlow.path), .int(1000))
        TestKit.expectEqual(runtime.value(at: AdvancedKeys.choiceSlow.path), .int(400))
        let read = InputMethods(config: runtime)
        TestKit.expectEqual(InputMethods.packageDefaults.hansPinyin, read.hansPinyin)
        TestKit.expectEqual(InputMethods.packageDefaults.hantPinyin, read.hantPinyin)
        TestKit.expectEqual(InputMethods.packageDefaults.hansWubi, read.hansWubi)
        TestKit.expectEqual(InputMethods.packageDefaults.zhuyin, read.zhuyin)
        TestKit.expectEqual(InputMethods.packageDefaults.jyutping, read.jyutping)
        TestKit.expectEqual(InputMethods.packageDefaults.mixed, read.mixed)
        TestKit.expectEqual(InputMethods.packageDefaults.wordsCorrection, read.wordsCorrection)
        TestKit.expectEqual(InputMethods.packageDefaults.wordsAutoSpace, read.wordsAutoSpace)
    }
}
