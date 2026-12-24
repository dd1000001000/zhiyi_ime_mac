// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The rules of Core/Punctuation.swift: which values count, how the list is read, how an edit goes
// into it without losing anything, and when the user's file is left alone. The same rules against
// the C++ code: PunctuationOracleTests.swift.

import Foundation

/// A punctuation.keys list written as JSON.
func punctItems(_ json: String) -> [JSONValue] {
    guard let items = (try? JSONValue.parse(json))?.arrayValue else {
        fatalError("not a list: \(json)")
    }
    return items
}

private func key(_ character: Character) -> UInt8 { character.asciiValue! }

@MainActor
func repositoryPunctTable() -> PunctTable {
    let bytes = FileManager.default.contents(atPath: TestKit.repositoryRoot + "/data/punctuation.json") ?? Data()
    guard let table = PunctTable.parse(bytes) else {
        TestKit.fail("data/punctuation.json does not parse")
        return PunctTable()
    }
    return table
}

@MainActor
func registerPunctuationTests() {
    TestKit.test("punct: the keys are the engine's, / is not one") {
        let header = readText(TestKit.repositoryRoot + "/engine/include/cxxime/punctuation.h")
        let written = #"kCustomPunctuationKeys = "`~!@#$%^&*()-_=+[]{}\\|;:'\",.<>?";"#
        TestKit.expect(header.contains(written), "the engine's list changed")
        TestKit.expectEqual(String(decoding: Punctuation.customKeys, as: UTF8.self), "`~!@#$%^&*()-_=+[]{}\\|;:'\",.<>?")
        TestKit.expectEqual(Punctuation.customKeys.count, 31)
        TestKit.expect(!Punctuation.customKeys.contains(key("/")))
        let types = readText(TestKit.repositoryRoot + "/engine/include/cxxime/punct_types.h")
        TestKit.expect(types.contains("kDefaultJoinCodeKeys[] = \"\(Punctuation.defaultJoinCodeKeys)\""))
    }

    TestKit.test("punct: a value is 1 to 8 characters without control characters") {
        for good in ["a", "。", "12345678", "𠮷𠮷𠮷𠮷𠮷𠮷𠮷𠮷", " ", "a b", "\u{A0}", "\u{3000}"] {
            TestKit.expect(Punctuation.validText(good), "valid: \(good.debugDescription)")
        }
        for bad in ["", "123456789", "a\u{0}", "\n", "\t", "\u{1F}", "\u{7F}", "\u{80}", "\u{9F}"] {
            TestKit.expect(!Punctuation.validText(bad), "not valid: \(bad.debugDescription)")
        }
        // Characters are code points: e and a combining accent are two.
        TestKit.expect(!Punctuation.validText(String(repeating: "e\u{301}", count: 5)))
    }

    TestKit.test("punct: a cell is one value or a pair, as the Windows table reads it") {
        TestKit.expectEqual(PunctEntry.parseCell("「"), .commit("「"))
        TestKit.expectEqual(PunctEntry.parseCell("  「 」 "), .pair("「", "」"))
        TestKit.expectEqual(PunctEntry.parseCell("「\u{3000}」"), .pair("「", "」"))
        TestKit.expectEqual(PunctEntry.parseCell("a\t\tb"), .pair("a", "b"))
        TestKit.expectEqual(PunctEntry.parseCell("——"), .commit("——"))
        TestKit.expectEqual(PunctEntry.parseCell("a b c"), nil)
        TestKit.expectEqual(PunctEntry.parseCell("123456789"), nil)
        TestKit.expectEqual(PunctEntry.parseCell("a 123456789"), nil)
        TestKit.expectEqual(PunctEntry.parseCell("   "), nil)
        TestKit.expectEqual(PunctEntry.parseCell("a\nb"), nil)
        TestKit.expectEqual(PunctEntry.pair("“", "”").display, "“ ”")
        TestKit.expectEqual(PunctEntry.pair("“", "”").json, .array([.string("“"), .string("”")]))
        TestKit.expectEqual(PunctEntry.commit("`").json, .string("`"))
        TestKit.expect(PunctEntry.commit("\u{37E}") != .commit(";"), "compared by code points, as the engine compares bytes")
        TestKit.expect(JSONValue.string("\u{37E}") != .string(";"), "so is the document")
        TestKit.expect(MergePatch.diff(from: .object(["a": .string("\u{2126}")]), to: .object(["a": .string("\u{3A9}")])) != nil)
    }

    TestKit.test("punct: the list is read as load_punctuation reads it") {
        let items = punctItems(#"""
            [{"key": ",", "half": ","},
             5, "x", [], {"half": "a"}, {"key": 3, "half": "a"}, {"key": "/", "half": "a"}, {"key": "ab", "half": "a"},
             {"key": "a", "half": "a"}, {"key": "。", "half": "a"},
             {"key": ".", "half": 5, "full": "123456789", "join_code": "yes"},
             {"key": "[", "half": ["「", "」"], "full": ["x"], "join_code": false},
             {"key": ",", "full": "F"},
             {"key": ",", "half": ""},
             {"key": "]", "half": "」", "note": "kept"}]
            """#)
        let read = PunctList.read(items)
        TestKit.expectEqual(read.count, 3)
        // The last item of "," with a setting counts as a whole; the one after it has none.
        TestKit.expectEqual(read[key(",")], PunctSetting(half: nil, full: .commit("F"), join: nil))
        TestKit.expectEqual(read[key("[")], PunctSetting(half: .pair("「", "」"), full: nil, join: false))
        TestKit.expectEqual(read[key("]")], PunctSetting(half: .commit("」")))
        TestKit.expectEqual(read[key(".")], nil)
    }

    TestKit.test("punct: an edit changes only the edited cells; the rest of the list stays where it is") {
        let comma = key(",")
        func apply(_ list: String, _ key: UInt8, _ cells: [PunctChange]) -> [JSONValue] {
            PunctList.applying([(key, cells)], to: punctItems(list))
        }
        @MainActor func expect(_ actual: [JSONValue], _ json: String, _ what: String) {
            TestKit.expectEqual(JSONValue.array(actual).serialized(), JSONValue.array(punctItems(json)).serialized(), what)
        }
        let kept = #"7, {"key": "/", "half": "keep"}, {"key": ".", "half": "。。", "mine": [null, {"x": null}]}, {"odd": 1}"#
        expect(apply("[\(kept)]", comma, [.half(.commit("x"))]), #"[\#(kept), {"key": ",", "half": "x"}]"#,
               "a new key goes to the end, the others stay as they are")
        expect(apply(#"[{"key": ",", "half": "a", "full": 5, "mine": 1}, 7]"#, comma, [.half(.commit("b")), .join(true)]),
               #"[{"key": ",", "half": "b", "full": 5, "mine": 1, "join_code": true}, 7]"#,
               "unknown members and unreadable cells that were not edited stay")
        expect(apply(#"[{"key": ",", "half": "a", "full": "b"}]"#, comma, [.half(nil)]), #"[{"key": ",", "full": "b"}]"#,
               "one cell back to the default")
        expect(apply(#"[{"key": ",", "half": "a"}, {"key": ".", "half": "c"}]"#, comma, [.half(nil)]),
               #"[{"key": ".", "half": "c"}]"#, "nothing left: the item goes")
        expect(apply(#"[{"key": ",", "half": "a", "mine": 1}]"#, comma, [.half(nil)]), #"[{"key": ",", "mine": 1}]"#,
               "an unknown member keeps the item")
        expect(apply(#"[{"key": ",", "mine": 1}]"#, comma, [.half(.commit("x"))]), #"[{"key": ",", "mine": 1, "half": "x"}]"#,
               "an item without any cell takes them")
        expect(apply(#"[{"key": ",", "half": 5}]"#, comma, [.full(.commit("x"))]),
               #"[{"key": ",", "half": 5}, {"key": ",", "full": "x"}]"#, "an item the engine skips is left alone")
        // Duplicates: the last that counts is edited; the earlier ones go only when they would count again.
        let twice = #"[{"key": ",", "half": "old"}, {"key": ".", "half": "c"}, {"key": ",", "half": "new"}, {"key": ",", "half": ""}]"#
        expect(apply(twice, comma, [.half(.commit("z"))]),
               #"[{"key": ",", "half": "old"}, {"key": ".", "half": "c"}, {"key": ",", "half": "z"}, {"key": ",", "half": ""}]"#,
               "the item that counts takes the value")
        let reset = apply(twice, comma, [.half(nil)])
        expect(reset, #"[{"key": ".", "half": "c"}, {"key": ",", "half": ""}]"#, "an older value must not come back")
        TestKit.expectEqual(PunctList.read(reset)[comma], nil)
        expect(apply(#"[{"key": ".", "half": "c"}]"#, comma, [.half(nil)]), #"[{"key": ".", "half": "c"}]"#,
               "resetting a key that is not there")
    }

    TestKit.test("punct: random edits read back as meant, and untouched keys read as before") {
        var random = SystemRandomNumberGeneratorSeeded(seed: 11)
        for round in 0..<3000 {
            let items = punctRandomList(&random)
            let before = PunctList.read(items)
            var after = before
            for _ in 0..<(1 + random.below(4)) {
                let key = punctRandomKeys[random.below(punctRandomKeys.count)]
                var setting = after[key] ?? PunctSetting()
                switch random.below(7) {
                case 0: setting.half = .commit("h\(random.below(3))")
                case 1: setting.full = .pair("<", ">\(random.below(3))")
                case 2: setting.join = random.below(2) == 0
                case 3: setting.half = nil
                case 4: setting.full = nil
                case 5: setting.join = nil
                default: setting = PunctSetting()
                }
                after[key] = setting.isEmpty ? nil : setting
            }
            let changes = PunctList.changes(from: before, to: after)
            let written = PunctList.applying(changes, to: items)
            let read = PunctList.read(written)
            if read != after {
                TestKit.fail("round \(round): \(JSONValue.array(items).serialized()) wrote \(JSONValue.array(written).serialized())")
                return
            }
            // What is not about a changed key is still there, in order.
            let changed = Set(changes.map(\.key))
            func others(_ list: [JSONValue]) -> [String] {
                list.filter { item in PunctList.key(of: item).map { !changed.contains($0) } ?? true }.map { $0.serialized() }
            }
            if others(written) != others(items) {
                TestKit.fail("round \(round): an unedited item changed: \(JSONValue.array(items).serialized())")
                return
            }
        }
        TestKit.expect(true)
    }

    TestKit.test("punct: the package's table") {
        let table = repositoryPunctTable()
        TestKit.expectEqual(table.entry(key("."), fullWidth: false), .commit("。"))
        TestKit.expectEqual(table.entry(key("\""), fullWidth: false), .pair("“", "”"))
        TestKit.expectEqual(table.entry(key("\\"), fullWidth: false), .commit("、"))
        TestKit.expectEqual(table.entry(key("@"), fullWidth: false), .commit("@"), "not in the table: the key itself")
        TestKit.expectEqual(table.entry(key("."), fullWidth: true), .commit("．"))
        TestKit.expectEqual(table.entry(key("["), fullWidth: true), .commit("［"))
        TestKit.expectEqual(table.entry(key("~"), fullWidth: true), .commit("～"))
        TestKit.expect(table.joins(key("@")) && table.joins(key("+")) && !table.joins(key(".")) && !table.joins(key("`")))
        TestKit.expectEqual(PunctTable.parse(Data("[]".utf8)), nil)
        TestKit.expectEqual(PunctTable.parse(Data("{".utf8)), nil)
        let changed = table.applying([key("."): PunctSetting(half: .commit("."), join: true), key("@"): PunctSetting(join: false)])
        TestKit.expectEqual(changed.entry(key("."), fullWidth: false), .commit("."))
        TestKit.expectEqual(changed.entry(key("."), fullWidth: true), .commit("．"), "not set: the package's")
        TestKit.expect(changed.joins(key(".")) && !changed.joins(key("@")))
    }

    TestKit.test("punct: the list a change starts from, and the files that are left alone") {
        let snapshot = punctItems(#"[{"key": ",", "half": "x"}]"#)
        func list(_ file: String?) -> Result<[JSONValue], PunctError> {
            do {
                return .success(try PunctUserFile.list(file: file.map { Array($0.utf8) }, path: "p", snapshot: snapshot))
            } catch {
                return .failure(error as! PunctError)
            }
        }
        for none in [nil, "{}", #"{"punctuation": null}"#, #"{"punctuation": {}}"#, #"{"punctuation": {"keys": null, "x": 1}}"#,
                     #"{"theme": "moon_dark"}"#] {
            TestKit.expectEqual(list(none), .success(snapshot), "no list of the user's: \(none ?? "no file")")
        }
        let raw = #"[{"key": ",", "half": "x", "mine": 1}, 7]"#
        TestKit.expectEqual(list(#"{"punctuation": {"keys": \#(raw)}}"#), .success(punctItems(raw)), "the file's, with what only it holds")
        for bad in ["", "{", "[]", "5", #"{"a": 1,}"#, #"// c\n{}"#] {
            TestKit.expectEqual(list(bad), .failure(.unreadable(path: "p")), bad)
        }
        TestKit.expectEqual(list(#"{"punctuation": "text"}"#), .failure(.notAList(path: "p")))
        TestKit.expectEqual(list(#"{"punctuation": []}"#), .failure(.notAList(path: "p")))
        TestKit.expectEqual(list(#"{"punctuation": {"keys": {"key": ","}}}"#), .failure(.notAList(path: "p")))
        TestKit.expectEqual(list(#"{"punctuation": {"keys": [{"key": ",", "half": "y"}]}}"#), .failure(.differs(path: "p")))
        TestKit.expectEqual(list(#"{"punctuation": {"keys": []}}"#), .failure(.differs(path: "p")))
        let huge = "{\"a\": \"" + String(repeating: "a", count: PunctUserFile.maxBytes) + "\"}"
        TestKit.expectEqual(list(huge), .failure(.unreadable(path: "p")), "too large")
    }

    TestKit.test("punct: the card says how many keys the engine has changed") {
        @MainActor func status(_ json: String) -> LocalText { PunctuationController.status(of: try! JSONValue.parse(json)) }
        TestKit.expectEqual(status("{}"), .key("mac.punct.all_default"))
        TestKit.expectEqual(status(#"{"punctuation": {"keys": []}}"#), .key("mac.punct.all_default"))
        TestKit.expectEqual(status(#"{"punctuation": {"keys": [{"key": "/", "half": "a"}]}}"#), .key("mac.punct.all_default"))
        TestKit.expectEqual(status(#"{"punctuation": {"keys": [{"key": ",", "half": "a"}, {"key": ".", "join_code": true}, {"key": ",", "full": "b"}]}}"#),
                            .key("mac.punct.changed", named: ["count": .literal("2")]))
        let strings = UIStrings.load(language: "zh-CN", from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
        TestKit.expectEqual(LocalText.key("mac.punct.changed", named: ["count": .literal("2")]).resolve(strings), "已修改 2 个键")
    }

    TestKit.test("punct: setPunctuationKeys saves the list and nothing else; not before a load") {
        let backend = FakeBackend(config: try! JSONValue.parse(#"{"punctuation": {"other": 1}, "theme": "moon_dark"}"#))
        let model = ConfigModel(backend: backend, scheduler: ManualScheduler())
        TestKit.expect(!model.setPunctuationKeys([]), "nothing is loaded")
        await model.load()
        TestKit.expect(model.setPunctuationKeys(punctItems(#"[{"key": ",", "half": "x"}]"#)))
        await model.flush()
        let patches = await backend.receivedPatches
        TestKit.expectEqual(patches.map { $0.serialized() }, [#"{"punctuation":{"keys":[{"half":"x","key":","}]}}"#])
        let config = await backend.config
        TestKit.expectEqual(config.value(at: ["punctuation", "other"]), .int(1))
        TestKit.expect(model.setPunctuationKeys(punctItems(#"[{"key": ",", "half": "x"}]"#)), "the same list")
        TestKit.expect(!model.hasUnsavedChanges)
    }
}

/// A repeatable generator (splitmix64).
struct SystemRandomNumberGeneratorSeeded {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func below(_ bound: Int) -> Int { Int(next() % UInt64(bound)) }
}

/// Few keys, so that duplicates are common.
let punctRandomKeys: [UInt8] = Array(",.\"\\".utf8)

/// A list with the odd things a hand-edited file may hold.
func punctRandomList(_ random: inout SystemRandomNumberGeneratorSeeded) -> [JSONValue] {
    let texts = ["a", "。", "「」", "12345678", "123456789", "", " ", "\u{1}", "\u{7F}", "\u{85}", "\u{A0}", "𠮷", "e\u{301}",
                 "\u{37E}", ";", "\"", "\\"]
    func value(_ random: inout SystemRandomNumberGeneratorSeeded) -> JSONValue {
        let text = { (r: inout SystemRandomNumberGeneratorSeeded) in JSONValue.string(texts[r.below(texts.count)]) }
        switch random.below(8) {
        case 0: return .int(random.below(3))
        case 1: return .array([text(&random), text(&random)])
        case 2: return .array([text(&random)])
        case 3: return .bool(random.below(2) == 0)
        default: return text(&random)
        }
    }
    return (0..<random.below(6)).map { _ in
        if random.below(10) == 0 { return value(&random) }
        var members: [String: JSONValue] = [:]
        switch random.below(12) {
        case 0: members["key"] = .string("/")
        case 1: members["key"] = .string("ab")
        case 2: members["key"] = .int(1)
        case 3: break
        default: members["key"] = .string(Punctuation.keyText(punctRandomKeys[random.below(punctRandomKeys.count)]))
        }
        if random.below(3) == 0 { members["half"] = value(&random) }
        if random.below(3) == 0 { members["full"] = value(&random) }
        if random.below(3) == 0 { members["join_code"] = value(&random) }
        if random.below(6) == 0 { members["mine"] = value(&random) }
        return .object(members)
    }
}
