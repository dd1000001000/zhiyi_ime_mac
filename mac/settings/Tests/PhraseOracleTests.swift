// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Swift port of the phrase files against engine/src/custom_phrases.cc itself, on the same bytes:
// the fixtures, made files in every encoding (made by a generator with a fixed seed, so a failure
// repeats), every GBK pair, and the limits. And the other way round: every file the settings program
// writes is read by the C++ parser as the phrases that were meant.
// build_settings.sh builds the C++ side (Tests/interop/phrase_oracle.cc).

import Foundation

private struct OracleResult {
    var decoded: [UInt8] = []
    var sogou: [CustomPhrase] = []
    var rime: [CustomPhrase] = []
    var serialized: [UInt8] = []
    var serializedRime: [UInt8] = []
    var skipped = 0
}

private func record(_ bytes: [UInt8]) -> [UInt8] {
    let n = UInt32(bytes.count)
    return [UInt8(n & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n >> 16 & 0xFF), UInt8(n >> 24 & 0xFF)] + bytes
}

private func runOracle(_ program: String, _ inputs: [[UInt8]]) -> [OracleResult] {
    let folder = makeTemporaryDirectory("oracle")
    let input = folder.appendingPathComponent("in"), output = folder.appendingPathComponent("out")
    var all: [UInt8] = []
    for bytes in inputs { all += record(bytes) }
    try? Data(all).write(to: input)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: program)
    process.arguments = [input.path, output.path]
    do { try process.run() } catch { return [] }
    process.waitUntilExit()
    guard process.terminationStatus == 0, let data = try? Data(contentsOf: output) else { return [] }
    let bytes = Array(data)
    var at = 0
    func number() -> Int {
        guard at + 4 <= bytes.count else { return 0 }
        defer { at += 4 }
        return Int(bytes[at]) | Int(bytes[at + 1]) << 8 | Int(bytes[at + 2]) << 16 | Int(bytes[at + 3]) << 24
    }
    func string() -> [UInt8] {
        let count = number()
        guard at + count <= bytes.count else { return [] }
        defer { at += count }
        return Array(bytes[at..<(at + count)])
    }
    func phrases() -> [CustomPhrase] {
        (0..<number()).map { _ in
            let code = String(decoding: string(), as: UTF8.self)
            let position = number()
            return CustomPhrase(code: code, position: position, textBytes: string())
        }
    }
    var results: [OracleResult] = []
    while at < bytes.count {
        var result = OracleResult()
        result.decoded = string()
        result.sogou = phrases()
        result.rime = phrases()
        result.serialized = string()
        result.serializedRime = string()
        result.skipped = number()
        results.append(result)
    }
    return results
}

/// SplitMix64: the same made files every run.
private struct Random {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    mutating func pick<T>(_ items: [T]) -> T { items[below(items.count)] }
}

private let fragments = [
    "a", "Ab", "dh", "uv", "z", "abcdefghijklmnopqrstuvwxyzabcdef", "abcdefghijklmnopqrstuvwxyzabcdefg", "a1", "中",
    ",", ",1=", ",2=", ",0=", ",9=", ",10=", ",99999999999999999999=", ",=", ", 1=", ",-1=", "=",
    " ", " ", "  ", "\t", "\t", "\t", ";", "#", "$year", "\r", "", "★", "知意", "é", "e\u{301}", "😀", "€", "\u{feff}",
    "\u{2028}", "\u{0}", "3", "-5", "+7", "99999999999999999999", "-99999999999999999999", "2147483648", "x y",
]

private func madeText(_ random: inout Random) -> String {
    var text = ""
    for _ in 0..<random.below(14) {
        switch random.below(5) {
        case 0:  // an entry of Sogou's
            text += random.pick(["a", "bc", "DH", "z"]) + random.pick([",1=", ",3=", ",12=", ",1="]) + random.pick(fragments)
        case 1:  // a row of Rime's
            text += random.pick(fragments) + "\t" + random.pick(["a", "bc", "B C", "q1", "z"])
            if random.below(3) > 0 { text += "\t" + random.pick(["", " 3", "1", "9", "-2", "abc", "\t4", "2147483647", "2147483648", "-2147483649", "99999999999999999999", "5\t1"]) }
        case 2: text += "; " + random.pick(fragments)
        default:
            for _ in 0..<random.below(5) { text += random.pick(fragments) }
        }
        text += random.pick(["\n", "\r\n", "\n", "\r\n", "\n\n", "", "\r"])
    }
    return text
}

private func gbk(_ text: String) -> [UInt8] {
    let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.dosChineseSimplif.rawValue)))
    var out: [UInt8] = []
    for character in text {
        if let data = String(character).data(using: encoding) { out += data } else { out += Array(String(character).utf8) }
    }
    return out
}

private func madeFile(_ random: inout Random) -> [UInt8] {
    let text = madeText(&random)
    var bytes: [UInt8]
    switch random.below(5) {
    case 0: bytes = utf8(text)
    case 1: bytes = [0xEF, 0xBB, 0xBF] + utf8(text)
    case 2:
        var units = Array(text.utf16)
        if random.below(4) == 0 && !units.isEmpty { units[random.below(units.count)] = random.pick([0xD800, 0xDC00, 0xDBFF]) }
        bytes = [0xFF, 0xFE] + units.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
    case 3: bytes = gbk(text)
    default:
        bytes = utf8(text)
        for _ in 0..<(1 + random.below(6)) {
            bytes.insert(random.pick([0x80, 0x81, 0xA1, 0xAA, 0xF8, 0xFE, 0xFF, 0x40, 0x7F, 0xA0, 0xC0, 0xED, 0x00, 0x30]),
                         at: random.below(bytes.count + 1))
        }
    }
    // A damaged end, now and then.
    if random.below(8) == 0 && !bytes.isEmpty { bytes.removeLast(1 + random.below(min(3, bytes.count))) }
    return bytes
}

/// Every pair a lead byte of GBK can begin, a line each.
private func allPairs() -> [[UInt8]] {
    var files: [[UInt8]] = []
    for lead in 0x80...0xFF {
        var bytes = utf8("a,1=") + [0xD6, 0xD0, 10]
        for trail in 0...0xFF where trail != 10 {
            bytes += utf8("b,1=x") + [UInt8(lead), UInt8(trail), 10]
        }
        files.append(bytes)
    }
    return files
}

@MainActor
func registerPhraseOracleTests(oracle: String) {
    func limits() -> [[UInt8]] {
        let long = String(repeating: "x", count: CustomPhrases.maxPhraseBytes)
        let many = (0..<(CustomPhrases.maxPhrases + 3)).map { "a,1=\($0)\n" }.joined()
        let rimeMany = (0..<(CustomPhrases.maxPhrases + 3)).map { "\($0)\ta\n" }.joined()
        return [utf8("a,1=\(long)\nb,1=\(long)x\nc,1=\(long)   \n\n"), utf8(many), utf8(rimeMany), [], [0xFF, 0xFE], [0xEF, 0xBB, 0xBF]]
    }

    func compare(_ inputs: [[UInt8]], _ what: String) {
        let results = runOracle(oracle, inputs)
        guard results.count == inputs.count else {
            TestKit.fail("\(what): the C++ side answered \(results.count) of \(inputs.count)")
            return
        }
        var failures = 0
        func check<T: Equatable>(_ mine: T, _ theirs: T, _ name: String, _ index: Int) {
            if mine == theirs { TestKit.expect(true); return }
            failures += 1
            if failures <= 3 {
                TestKit.fail("\(what) #\(index) \(name) of \(inputs[index].prefix(200)): \(String("\(mine)".prefix(300))) != C++ \(String("\(theirs)".prefix(300)))")
            }
        }
        for (index, (input, result)) in zip(inputs, results).enumerated() {
            check(CustomPhrases.decode(input).bytes, result.decoded, "decode", index)
            check(CustomPhrases.parse(input), result.sogou, "parse", index)
            check(CustomPhrases.parseRime(input), result.rime, "parseRime", index)
            check(PhraseDocument(file: input).phrases, result.sogou, "the document", index)
            // The one case where the writer differs on purpose: a first line that reads as a
            // comment or an entry (the C++ would lose it).
            let special = result.sogou.contains {
                let lines = CustomPhrases.entryLines($0)
                return lines.count > 1 && lines[0] != utf8("\($0.code),\($0.position)=")
            }
            if !special { check(CustomPhrases.serialize(result.sogou), result.serialized, "serialize", index) }
            let rime = CustomPhrases.serializeRime(result.sogou)
            check(rime.bytes, result.serializedRime, "serializeRime", index)
            check(rime.skipped, result.skipped, "skipped", index)
        }
        TestKit.expectEqual(failures, 0, "\(what): differences")
    }

    TestKit.test("phrase oracle: the fixtures and the limits") {
        compare(phraseFixtureNames.map { phraseFixture($0) }, "fixtures")
        compare(limits(), "limits")
        TestKit.expectEqual(runOracle(oracle, limits())[1].sogou.count, CustomPhrases.maxPhrases)
    }

    TestKit.test("phrase oracle: 6000 made files in every encoding") {
        var random = Random(state: 20261208)
        let inputs = (0..<6000).map { _ in madeFile(&random) }
        compare(inputs, "made")
        // The made files do reach the parsers.
        let results = runOracle(oracle, inputs)
        TestKit.expect(results.filter { !$0.sogou.isEmpty }.count > 1000, "Sogou entries: \(results.filter { !$0.sogou.isEmpty }.count)")
        TestKit.expect(results.filter { !$0.rime.isEmpty }.count > 500, "Rime rows: \(results.filter { !$0.rime.isEmpty }.count)")
    }

    TestKit.test("phrase oracle: every GBK pair") {
        compare(allPairs(), "pairs")
    }

    TestKit.test("phrase oracle: what the settings program writes, the C++ parser reads as meant") {
        var random = Random(state: 77)
        var files: [[UInt8]] = []
        var meant: [[CustomPhrase]] = []
        func random_phrase() -> CustomPhrase? {
            var draft = PhraseDraft(original: nil)
            draft.code = random.pick(["a", "bc", "dz"])
            draft.position = 1 + random.below(9)
            draft.text = (0..<(1 + random.below(3))).map { _ in random.pick(fragments) + random.pick(fragments) }
                .joined(separator: random.pick(["\n", "\r\n", "\n\n"]))
            return try? draft.phrase()
        }
        var refused = 0
        for _ in 0..<3000 {
            // Some file there already, then an edit of each kind.
            let existing = random.below(2) == 0 ? madeFile(&random) : CustomPhrases.serialize([phrase("k", 1, "v")])
            var document = PhraseDocument(file: existing)
            if !document.lossless { continue }
            var wanted = document.phrases
            for _ in 0..<(1 + random.below(4)) {
                switch random.below(7) {
                case 0 where !wanted.isEmpty:
                    let at = random.below(wanted.count)
                    wanted.remove(at: at)
                    document.remove(at: at)
                case 1 where !wanted.isEmpty:
                    if let new = random_phrase() {
                        let at = random.below(wanted.count)
                        wanted[at] = new
                        document.replace(at: at, with: new)
                    }
                case 2:
                    wanted = []
                    document.removeAll()
                default:
                    if let new = random_phrase() {
                        wanted.append(new)
                        document.append(new)
                    } else {
                        refused += 1
                    }
                }
            }
            files.append(document.bytes())
            meant.append(wanted)
            files.append(CustomPhrases.sogouExport(wanted))
            meant.append(wanted)
        }
        // And the phrases the C++ reads from made files, exported again (with the special first lines).
        for first in [";)", "cd,2=x", "  ", "#"] {
            let item = phrase("k", 3, "\(first)\nsecond")
            files.append(CustomPhrases.serialize([item]))
            meant.append([item])
        }
        let results = runOracle(oracle, files)
        guard results.count == files.count else {
            TestKit.fail("the C++ side answered \(results.count) of \(files.count)")
            return
        }
        var failures = 0
        for (index, result) in results.enumerated() where result.sogou != meant[index] {
            failures += 1
            if failures <= 3 {
                TestKit.fail("#\(index) \(String(decoding: files[index].prefix(300), as: UTF8.self).debugDescription): meant \(meant[index]), C++ read \(result.sogou)")
            }
        }
        TestKit.expectEqual(failures, 0)
        TestKit.expect(files.count > 3000, "\(files.count) files")
    }
}
