// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

import Foundation

/// A small deterministic generator (the tests must give the same documents on every run).
struct SeededGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state >> 33
    }
    mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
}

func randomDocument(_ rng: inout SeededGenerator, depth: Int = 0) -> JSONValue {
    let keys = ["a", "b", "c", "d"]
    switch rng.below(depth >= 3 ? 5 : 7) {
    case 0: return .bool(rng.below(2) == 0)
    case 1: return .int(rng.below(20) - 5)
    case 2: return .string(["", "x", "y z", "中"][rng.below(4)])
    case 3: return .array((0..<rng.below(3)).map { _ in .int(rng.below(5)) })
    case 4: return .double(Double(rng.below(8)) + 0.5)
    default:
        var members: [String: JSONValue] = [:]
        for key in keys where rng.below(2) == 0 { members[key] = randomDocument(&rng, depth: depth + 1) }
        return .object(members)
    }
}

@MainActor
func registerJSONTests() {
    TestKit.test("json: scalars keep their type (true is not 1)") {
        TestKit.expectEqual(try? JSONValue.parse("true"), .bool(true))
        TestKit.expect((try? JSONValue.parse("1")) != .bool(true))
        TestKit.expect(JSONValue.int(1) == JSONValue.double(1.0), "numbers compare by value")
        TestKit.expect(JSONValue.int(1) != JSONValue.bool(true))
        TestKit.expectEqual(try? JSONValue.parse("-12"), .int(-12))
        TestKit.expectEqual(try? JSONValue.parse("1.5e2"), .double(150))
        TestKit.expectEqual(try? JSONValue.parse("0"), .int(0))
        TestKit.expectEqual(try? JSONValue.parse("9223372036854775808"), .double(9223372036854775808.0), "beyond Int")
    }

    TestKit.test("json: strings, escapes and surrogate pairs") {
        TestKit.expectEqual(try? JSONValue.parse(#""a\n\t\"\\\/A""#), .string("a\n\t\"\\/A"))
        TestKit.expectEqual(try? JSONValue.parse(#""😄""#), .string("😄"))
        TestKit.expectEqual(try? JSONValue.parse("\"知意\""), .string("知意"))
        TestKit.expect((try? JSONValue.parse(#""\ud83d""#)) == nil, "lone high surrogate")
        TestKit.expect((try? JSONValue.parse(#""\ude04""#)) == nil, "lone low surrogate")
        TestKit.expect((try? JSONValue.parse(#""\ud83dx""#)) == nil)
        TestKit.expect((try? JSONValue.parse("\"a\u{01}b\"")) == nil, "raw control character")
        TestKit.expect((try? JSONValue.parse(#""\x""#)) == nil, "bad escape")
        TestKit.expect((try? JSONValue.parse(#""\u12G4""#)) == nil, "bad hex")
        TestKit.expect((try? JSONValue.parse(Data([0x22, 0xC3, 0x28, 0x22]))) == nil, "invalid UTF-8")
    }

    TestKit.test("json: what is not JSON is refused") {
        for bad in ["", " ", "{", "[1,]", "{\"a\":1,}", "{\"a\" 1}", "01", "1.", ".5", "+1", "-", "1e", "tru", "nul",
                    "[1] x", "{} {}", "// c\n1", "'a'", "NaN", "Infinity", "{a:1}", "[1 2]"] {
            TestKit.expect((try? JSONValue.parse(bad)) == nil, "should be refused: \(bad)")
        }
        let deep = String(repeating: "[", count: 200) + String(repeating: "]", count: 200)
        TestKit.expect((try? JSONValue.parse(deep)) == nil, "nesting limit")
        let ok = String(repeating: "[", count: 60) + String(repeating: "]", count: 60)
        TestKit.expect((try? JSONValue.parse(ok)) != nil, "60 levels are fine")
    }

    TestKit.test("json: BOM, whitespace, duplicate keys") {
        TestKit.expectEqual(try? JSONValue.parse(Data([0xEF, 0xBB, 0xBF] + Array("{\"a\":1}".utf8))), .object(["a": .int(1)]))
        TestKit.expectEqual(try? JSONValue.parse(" \n\t{ \"a\" : [ 1 , 2 ] }\r\n"), .object(["a": .array([.int(1), .int(2)])]))
        TestKit.expectEqual(try? JSONValue.parse(#"{"a":1,"a":2}"#), .object(["a": .int(2)]), "the last one wins")
        // U+FEFF at the start of a string, or of what follows an escape in it, is part of it.
        for text in ["\"\u{FEFF}a\"", "\"\\n\u{FEFF}a\"", #""\ufeffa""#] {
            let scalars = (try? JSONValue.parse(text))?.stringValue?.unicodeScalars.map(\.value)
            TestKit.expectEqual(scalars?.suffix(2), [0xFEFF, 0x61], text)
        }
    }

    TestKit.test("json: writer output parses back to the same value") {
        var rng = SeededGenerator(state: 7)
        for _ in 0..<300 {
            let value = randomDocument(&rng)
            let text = value.serialized()
            TestKit.expectEqual(try? JSONValue.parse(text), value, text)
        }
        let tricky = JSONValue.object(["q\"\\": .string("line\nbreak\ttab \u{01}\u{7f} 😄 中文"), "n": .null])
        TestKit.expectEqual(try? JSONValue.parse(tricky.serialized()), tricky)
        TestKit.expectEqual(JSONValue.object(["b": .int(1), "a": .bool(true)]).serialized(), #"{"a":true,"b":1}"#, "sorted keys")
        TestKit.expectEqual(JSONValue.string("中").serialized(), "\"中\"", "UTF-8 as it is")
    }

    TestKit.test("json: path access, setting and removing") {
        let doc = try! JSONValue.parse(#"{"a":{"b":1,"c":{"d":2}},"e":[1]}"#)
        TestKit.expectEqual(doc.value(at: ["a", "c", "d"]), .int(2))
        TestKit.expectEqual(doc.value(at: ["a", "x"]), nil)
        TestKit.expectEqual(doc.value(at: ["e", "0"]), nil, "arrays are not paths")
        TestKit.expectEqual(doc.setting(["a", "c", "d"], to: .int(3)).value(at: ["a", "c", "d"]), .int(3))
        TestKit.expectEqual(doc.setting(["n", "m"], to: .bool(true)).value(at: ["n", "m"]), .bool(true), "creates objects")
        TestKit.expectEqual(doc.setting(["e", "m"], to: .int(1)).value(at: ["e", "m"]), .int(1), "replaces a non-object")
        TestKit.expectEqual(doc.removing(["a", "c", "d"]).value(at: ["a", "c"]), nil, "empty parents are pruned")
        TestKit.expectEqual(doc.removing(["a", "c", "d"], pruneEmptyParents: false).value(at: ["a", "c"]), .object([:]))
        TestKit.expectEqual(doc.removing(["zz", "y"]), doc, "missing path")
        TestKit.expectEqual(doc, doc.setting(["a", "b"], to: .int(1)), "setting the same value changes nothing")
    }

    TestKit.test("json: strippingNulls") {
        let doc = try! JSONValue.parse(#"{"a":null,"b":{"c":null,"d":1},"e":[null,{"f":null}]}"#)
        TestKit.expectEqual(doc.strippingNulls().serialized(), #"{"b":{"d":1},"e":[null,{}]}"#, "array items stay")
    }
}
