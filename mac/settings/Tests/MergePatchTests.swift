// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

import Foundation

@MainActor
func registerMergePatchTests() {
    func j(_ text: String) -> JSONValue { try! JSONValue.parse(text) }

    TestKit.test("mergepatch: the test vectors of RFC 7386 appendix A") {
        let vectors: [(String, String, String)] = [
            (#"{"a":"b"}"#, #"{"a":"c"}"#, #"{"a":"c"}"#),
            (#"{"a":"b"}"#, #"{"b":"c"}"#, #"{"a":"b","b":"c"}"#),
            (#"{"a":"b"}"#, #"{"a":null}"#, #"{}"#),
            (#"{"a":"b","b":"c"}"#, #"{"a":null}"#, #"{"b":"c"}"#),
            (#"{"a":["b"]}"#, #"{"a":"c"}"#, #"{"a":"c"}"#),
            (#"{"a":"c"}"#, #"{"a":["b"]}"#, #"{"a":["b"]}"#),
            (#"{"a":{"b":"c"}}"#, #"{"a":{"b":"d","c":null}}"#, #"{"a":{"b":"d"}}"#),
            (#"{"a":[{"b":"c"}]}"#, #"{"a":[1]}"#, #"{"a":[1]}"#),
            (#"["a","b"]"#, #"["c","d"]"#, #"["c","d"]"#),
            (#"{"a":"b"}"#, #"["c"]"#, #"["c"]"#),
            (#"{"a":"foo"}"#, "null", "null"),
            (#"{"a":"foo"}"#, #""bar""#, #""bar""#),
            (#"{"e":null}"#, #"{"a":1}"#, #"{"a":1,"e":null}"#),
            (#"[1,2]"#, #"{"a":"b","c":null}"#, #"{"a":"b"}"#),
            (#"{}"#, #"{"a":{"bb":{"ccc":null}}}"#, #"{"a":{"bb":{}}}"#),
        ]
        for (target, patch, expected) in vectors {
            TestKit.expectEqual(MergePatch.apply(j(patch), to: j(target)), j(expected), "\(target) + \(patch)")
        }
    }

    TestKit.test("mergepatch: diff is the smallest patch and applying it gives the target") {
        var rng = SeededGenerator(state: 99)
        for _ in 0..<500 {
            let a = JSONValue.object(["a": randomDocument(&rng), "b": randomDocument(&rng), "c": randomDocument(&rng)])
            let b = JSONValue.object(["a": randomDocument(&rng), "b": a.value(at: ["b"]) ?? .int(0), "d": randomDocument(&rng)])
            let sa = a.strippingNulls(), sb = b.strippingNulls()
            if let patch = MergePatch.diff(from: sa, to: sb) {
                TestKit.expectEqual(MergePatch.apply(patch, to: sa), sb, "\(sa.serialized()) -> \(sb.serialized())")
            } else {
                TestKit.expectEqual(sa, sb)
            }
        }
        TestKit.expectEqual(MergePatch.diff(from: j(#"{"a":{"b":1,"c":2}}"#), to: j(#"{"a":{"b":1,"c":3}}"#)), j(#"{"a":{"c":3}}"#), "nested, only what differs")
        TestKit.expectEqual(MergePatch.diff(from: j(#"{"a":1,"b":2}"#), to: j(#"{"a":1}"#)), j(#"{"b":null}"#), "removal is null")
        TestKit.expectEqual(MergePatch.diff(from: j(#"{"a":[1,2]}"#), to: j(#"{"a":[1,3]}"#)), j(#"{"a":[1,3]}"#), "arrays replace")
        TestKit.expectEqual(MergePatch.diff(from: j(#"{"a":1}"#), to: j(#"{"a":1.0}"#)), nil, "1 and 1.0 are the same value")
        TestKit.expect(MergePatch.diff(from: j(#"{"a":1}"#), to: j(#"{"a":1}"#)) == nil)
    }

    TestKit.test("mergepatch: leaf paths") {
        let paths = MergePatch.leafPaths(of: j(#"{"a":{"b":1,"c":{"d":null}},"e":[1],"f":{}}"#))
        TestKit.expectEqual(paths.map { $0.joined(separator: ".") }, ["a.b", "a.c.d", "e", "f"])
        TestKit.expectEqual(MergePatch.leafPaths(of: j("{}")).count, 0)
    }
}
