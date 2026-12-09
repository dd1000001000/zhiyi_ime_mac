// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Core/Punctuation.swift against engine/src/config.cc and punctuation.cc themselves, on the same
// made lists (a generator with a fixed seed, so a failure repeats), and what the table writes put
// through the input method's settings store (server/src/config_store.cc): the engine must read
// what was meant, and the file must keep what the engine does not read.
// build_settings.sh builds the C++ side (Tests/interop/punctuation_oracle.cc).

import Foundation

private func punctOracle(_ program: String, _ arguments: [String], _ inputs: [String]) -> [JSONValue] {
    let folder = makeTemporaryDirectory("punct-oracle")
    let input = folder.appendingPathComponent("in"), output = folder.appendingPathComponent("out")
    var all: [UInt8] = []
    for text in inputs {
        let bytes = Array(text.utf8)
        let n = UInt32(bytes.count)
        all += [UInt8(n & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n >> 16 & 0xFF), UInt8(n >> 24 & 0xFF)] + bytes
    }
    try? Data(all).write(to: input)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: program)
    process.arguments = arguments + [input.path, output.path]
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

private func entryJSON(_ entry: PunctEntry) -> JSONValue {
    let kind: String
    switch entry.kind {
    case .commit: kind = "commit"
    case .pair: kind = "pair"
    case .alternatives: kind = "alternatives"
    }
    return .array(([kind] + entry.texts).map(JSONValue.string))
}

/// The oracle's description of a table, from the Swift side.
private func tableJSON(_ table: PunctTable) -> [String: JSONValue] {
    func column(_ entries: [UInt8: PunctEntry]) -> JSONValue {
        .object(Dictionary(uniqueKeysWithValues: entries.map { (Punctuation.keyText($0.key), entryJSON($0.value)) }))
    }
    return ["half": column(table.half), "full": column(table.full),
            "join": .string(String(decoding: table.joinCode.sorted(), as: UTF8.self))]
}

private func userFile(_ items: [JSONValue]) -> String {
    JSONValue.object([:]).setting(["punctuation", "keys"], to: .array(items)).serialized()
}

@MainActor
func registerPunctuationOracleTests(oracle: String) {
    var data: String { TestKit.repositoryRoot + "/data" }

    /// What differs between the C++ side's description and the settings program's for `items`.
    func difference(_ answer: JSONValue, _ items: [JSONValue], _ defaults: PunctTable) -> String? {
        guard answer.value(at: ["ok"]) == .bool(true) else { return "the oracle refused \(userFile(items))" }
        let keys = JSONValue.array(punctEngineKeys(items)).serialized()
        let engineKeys = answer.value(at: ["keys"])?.serialized() ?? ""
        if keys != engineKeys { return "keys: engine \(engineKeys), settings \(keys) for \(userFile(items))" }
        let table = tableJSON(defaults.applying(PunctList.read(items)))
        for (name, value) in table where answer.value(at: [name]) != value {
            return "\(name): engine \(answer.value(at: [name])?.serialized() ?? ""), settings \(value.serialized()) for \(userFile(items))"
        }
        return nil
    }

    TestKit.test("punct oracle: the engine reads made lists as the settings program does") {
        let defaults = repositoryPunctTable()
        var random = SystemRandomNumberGeneratorSeeded(seed: 5)
        var lists: [[JSONValue]] = [[]]
        // Every key, with values of every length around the limit and every kind of character.
        for key in Punctuation.customKeys {
            lists.append([.object(["key": .string(Punctuation.keyText(key)), "half": .string("12345678"),
                                   "full": .array([.string("a"), .string("b")]), "join_code": .bool(!defaults.joins(key))])])
        }
        for scalar in [0x1F, 0x20, 0x7E, 0x7F, 0x80, 0x9F, 0xA0, 0x301, 0xD7FF, 0xE000, 0xFEFF, 0xFFFF, 0x10000, 0x10FFFF] {
            let text = "x" + String(UnicodeScalar(scalar)!)
            lists.append([.object(["key": .string(","), "half": .string(text), "full": .string(String(repeating: text, count: 4))])])
            lists.append([.object(["key": .string("."), "half": .string(text + String(repeating: "y", count: 7))])])
        }
        for _ in 0..<1500 { lists.append(punctRandomList(&random)) }
        let answers = punctOracle(oracle, ["load", data], lists.map(userFile))
        TestKit.expectEqual(answers.count, lists.count, "the oracle's answers")
        var compared = 0, changed = 0
        for (items, answer) in zip(lists, answers) {
            if let problem = difference(answer, items, defaults) {
                TestKit.fail(problem)
                return
            }
            compared += 1
            if !PunctList.read(items).isEmpty { changed += 1 }
        }
        TestKit.expect(compared == lists.count && changed > 500, "\(compared) compared, \(changed) with settings")
    }

    TestKit.test("punct oracle: the comparison sees a difference (it is not vacuous)") {
        let items = punctItems(#"[{"key": ",", "half": "x"}]"#)
        let answers = punctOracle(oracle, ["load", data], [userFile(items)])
        guard let answer = answers.first else {
            TestKit.fail("no answer")
            return
        }
        let defaults = repositoryPunctTable()
        TestKit.expectEqual(difference(answer, items, defaults), nil)
        TestKit.expect(difference(answer, punctItems(#"[{"key": ",", "half": "y"}]"#), defaults) != nil)
        TestKit.expect(difference(answer, [], defaults) != nil)
        var other = defaults
        other.joinCode.remove(UInt8(ascii: "@"))
        TestKit.expect(difference(answer, items, other) != nil)
    }

    TestKit.test("punct oracle: what the table writes, through the input method's store, is read as meant") {
        let folder = makeTemporaryDirectory("punct-store")
        let file = folder.appendingPathComponent("default.json")
        let original = #"""
            {"theme": "moon_dark", "mine": {"a": [1, null]},
             "punctuation": {"other": true, "keys": [{"key": "/", "half": "keep"}, 7,
               {"key": ".", "half": "。。", "note": "n"}, {"key": ",", "half": "old"}, {"key": ",", "half": "new", "full": 5}]}}
            """#
        try? Data(original.utf8).write(to: file)
        let defaults = repositoryPunctTable()
        let start = (try! JSONValue.parse(original)).value(at: ["punctuation", "keys"])!.arrayValue!
        var settings = PunctList.read(start)
        var items = start
        var steps: [(items: [JSONValue], patch: String)] = []
        func step(_ edit: (inout PunctSettings) -> Void) {
            var next = settings
            edit(&next)
            items = PunctList.applying(PunctList.changes(from: settings, to: next), to: items)
            settings = next
            steps.append((items, userFile(items)))
        }
        step { $0[UInt8(ascii: "\"")] = PunctSetting(half: .pair("「", "」"), full: .pair("『", "』")) }
        step { $0[UInt8(ascii: "`")] = PunctSetting(half: .commit("`")) }
        step { $0[UInt8(ascii: "*")] = PunctSetting(join: false) }
        step { $0[UInt8(ascii: "\\")] = PunctSetting(half: .commit("\\"), join: true) }
        step { $0[UInt8(ascii: ",")] = nil }
        step { $0[UInt8(ascii: ".")]?.full = .commit("\u{37E}") }
        step { $0 = [:] }
        let answers = punctOracle(oracle, ["store", data, file.path], steps.map(\.patch))
        TestKit.expectEqual(answers.count, steps.count, "the store's answers")
        for (index, (step, answer)) in zip(steps, answers).enumerated() {
            if let problem = difference(answer, step.items, defaults) {
                TestKit.fail("step \(index): \(problem)")
                return
            }
        }
        // After "reset all" the engine has no key, and the file still has what it never read (the
        // "full": 5 of "," was never a value of the table).
        TestKit.expectEqual(answers.last?.value(at: ["keys"])?.arrayValue?.count, 0)
        let written = (try? Data(contentsOf: file)).flatMap { try? JSONValue.parse($0) }
        TestKit.expectEqual(written?.value(at: ["theme"]), .string("moon_dark"))
        TestKit.expectEqual(written?.value(at: ["mine", "a"]), .array([.int(1), .null]))
        TestKit.expectEqual(written?.value(at: ["punctuation", "other"]), .bool(true))
        TestKit.expectEqual(written?.value(at: ["punctuation", "keys"])?.serialized(),
                            #"[{"half":"keep","key":"/"},7,{"key":".","note":"n"},{"full":5,"key":","}]"#)
        // The file the store wrote is one the table can start from.
        let bytes = (try? Data(contentsOf: file)).map(Array.init)
        TestKit.expectEqual((try? PunctUserFile.list(file: bytes, path: file.path, snapshot: []))?.count, 4)
    }
}
