// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Swift port of the phrase files and of the reader of other programs' text files against
// engine/src/custom_phrases.cc and import_text.cc themselves, on the same bytes: the fixtures, made
// files in every encoding (made by a generator with a fixed seed, so a failure repeats), every pair of
// GBK, and the limits. And the other way round: every file the settings program
// writes is read by the C++ parser as the phrases that were meant.
// build_settings.sh builds the C++ side (Tests/interop/phrase_oracle.cc).

import Foundation

private struct OracleResult {
    var decoded: [UInt8] = []
    var sogou: [CustomPhrase] = []
    var sogouSkips = PhraseSkips()
    /// As another program's file.
    var imported: [CustomPhrase] = []
    var importedSkips = PhraseSkips()
    var rime: [CustomPhrase] = []
    var rimeSkips = PhraseSkips()
    var serialized: [UInt8] = []
    var serializedRime: [UInt8] = []
    var skipped = 0
}

private func record(_ bytes: [UInt8]) -> [UInt8] {
    let n = UInt32(bytes.count)
    return [UInt8(n & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n >> 16 & 0xFF), UInt8(n >> 24 & 0xFF)] + bytes
}

/// Before the bytes of an input of which only the decoded text is asked.
private let decodeOnly = utf8("decode-only:")
/// Before the moment and the phrase of an input of which what it types is asked (`serialized`; `skipped`: filled).
private let expandAsked = utf8("expand:")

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
    func phrases() -> ([CustomPhrase], PhraseSkips) {
        let skips = PhraseSkips(badRow: number(), badCode: number(), badText: number(), overLimit: number())
        return ((0..<number()).map { _ in
            let code = String(decoding: string(), as: UTF8.self)
            let position = number()
            let text = string()
            return CustomPhrase(code: code, position: position, textBytes: text, outputs: (0..<number()).map { _ in string() })
        }, skips)
    }
    var results: [OracleResult] = []
    for input in inputs where at < bytes.count {
        var result = OracleResult()
        result.decoded = string()
        if input.starts(with: decodeOnly) {
            results.append(result)
            continue
        }
        if input.starts(with: expandAsked) {
            result.serialized = result.decoded
            result.skipped = number()
            results.append(result)
            continue
        }
        (result.sogou, result.sogouSkips) = phrases()
        (result.imported, result.importedSkips) = phrases()
        (result.rime, result.rimeSkips) = phrases()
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
    "/", "a/", "\\", "\\;", "\\\\x", "ab1,2=", "ab; , 3 = x", ";b,1=x", "\u{fffd}", "\n\u{fffd}\n", "\n" + CustomPhrases.escapeLine + "\n",
    "\n" + CustomPhrases.fileHeading + "\n", "---", "1.5", "nan", "inf", "1e3", "0x10", "爺學臺", "的一是",
]

private func madeText(_ random: inout Random) -> String {
    var text = ""
    for _ in 0..<random.below(14) {
        switch random.below(5) {
        case 0:  // an entry of Sogou's
            text += random.pick(["a", "bc", "DH", "z", "bc/", "a//", "x1", " a ", "a;"]) + random.pick([",1=", ",3=", ",12=", ",1="]) + random.pick(fragments)
        case 1:  // a row of Rime's
            text += random.pick(fragments) + "\t" + random.pick(["a", "bc", "B C", "q1", "z", "z/", "/"])
            if random.below(3) > 0 { text += "\t" + random.pick(["", " 3", "1", "9", "-2", "abc", "\t4", "2147483647", "2147483648", "-2147483649", "99999999999999999999", "5\t1", "2.5", "nan", "-inf", "1e2"]) }
        case 2: text += "; " + random.pick(fragments)
        default:
            for _ in 0..<random.below(5) { text += random.pick(fragments) }
        }
        text += random.pick(["\n", "\r\n", "\n", "\r\n", "\n\n", "", "\r"])
    }
    return text
}

private func gbk(_ text: String, as system: CFStringEncodings = .GB_18030_2000) -> [UInt8] {
    let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(system.rawValue)))
    var out: [UInt8] = []
    for character in text {
        if let data = String(character).data(using: encoding) { out += data } else { out += Array(String(character).utf8) }
    }
    return out
}

private func madeFile(_ random: inout Random) -> [UInt8] {
    let text = madeText(&random)
    var bytes: [UInt8]
    switch random.below(7) {
    case 0: bytes = utf8(text)
    case 1: bytes = [0xEF, 0xBB, 0xBF] + utf8(text)
    case 4: bytes = gbk(text, as: random.below(2) == 0 ? .dosChineseTrad : .dosChineseSimplif)
    case 5:  // UTF-16, big endian or without a BOM; an old Mac file
        switch random.below(4) {
        case 0: bytes = [0xFE, 0xFF] + text.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
        case 1: bytes = text.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
        case 2: bytes = text.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
        default: bytes = utf8(text).filter { $0 != 13 }.map { $0 == 10 ? 13 : $0 }
        }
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
        return [utf8("a,1=\(long)\nb,1=\(long)x\nc,1=\(long)   \n\nd,1=\n\(long)\n\n"), utf8(many), utf8(rimeMany), [], [0xFF, 0xFE], [0xEF, 0xBB, 0xBF]]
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
            check(ImportText.decode(input).bytes, result.decoded, "decode", index)
            let own = CustomPhrases.parseCounting(input), imported = CustomPhrases.parseCounting(input, imported: true)
            check(own.phrases, result.sogou, "parse", index)
            check(own.skips, result.sogouSkips, "what parse skipped", index)
            check(imported.phrases, result.imported, "parse as another program's", index)
            check(imported.skips, result.importedSkips, "what that skipped", index)
            let table = CustomPhrases.parseRimeCounting(input)
            check(table.phrases, result.rime, "parseRime", index)
            check(table.skips, result.rimeSkips, "what parseRime skipped", index)
            check(PhraseDocument(file: input).phrases, result.sogou, "the document", index)
            check(CustomPhrases.serialize(result.sogou), result.serialized, "serialize", index)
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

    TestKit.test("phrase oracle: what a phrase with date variables types (Windows 1.9.5: the week number)") {
        var random = Random(state: 195)
        let names = ["year_yy_cn", "year_cn", "year_yy", "year", "month_mm", "month_cn", "month", "day_dd", "day_cn", "day",
                     "weekday_cn", "weekday", "week_cn", "week", "fullhour_cn", "fullhour", "halfhour_cn", "halfhour",
                     "ampm_cn", "ampm", "minute_cn", "minute", "second_cn", "second"].map { "$" + $0 }
        let starts = ["#", "#", "#", "", "#[+1]", "#[-1]", "#[+400]", "#[-99999]", "#[+3650]", "#[+3651]", "#[+]", "#[1]", "#[+1", " #"]
        let between = ["", "", "年", " ", "$", "_", "$we", "\n", "x", "[+1]", "#"]
        var asked: [(time: PhraseTime, text: [UInt8])] = []
        // Every day around the turns of 30 years, for the weeks.
        for year in 2015..<2045 {
            for day in 0..<16 {
                asked.append((PhraseTime(year: year, month: 12, day: 24).shifted(by: day), utf8("#$week $week_cn $weekday_cn $year")))
            }
        }
        for _ in 0..<4000 {
            let time = PhraseTime(year: 1901 + random.below(300), month: 1 + random.below(12), day: 1 + random.below(28),
                                  hour: random.below(24), minute: random.below(60), second: random.below(60))
            let body = (0..<random.below(6)).map { _ in random.pick(names) + random.pick(between) }.joined()
            asked.append((time, utf8(random.pick(starts) + body)))
        }
        let results = runOracle(oracle, asked.map { time, text in
            expandAsked + utf8("\(time.year) \(time.month) \(time.day) \(time.hour) \(time.minute) \(time.second) \(time.weekday)\n") + text
        })
        guard results.count == asked.count else { return TestKit.fail("the C++ side answered \(results.count) of \(asked.count)") }
        for ((time, text), result) in zip(asked, results) {
            let mine = PhraseDates.expand(text, at: time)
            let same = mine.text == result.serialized && mine.filled == (result.skipped == 1)
            TestKit.expect(same, same ? "" : "\(String(decoding: text, as: UTF8.self)) at \(time): \(String(decoding: mine.text, as: UTF8.self)) != C++ \(String(decoding: result.serialized, as: UTF8.self))")
        }
        TestKit.expect(results.filter { $0.skipped == 1 }.count > 2000, "variables were filled")
    }

    TestKit.test("phrase oracle: templates, whole and damaged, in files of ours and of other programs (Windows 1.9.6)") {
        var random = Random(state: 196)
        // Of the forms the date editor writes: an expression the engine does not compile is listed here all
        // the same, to be corrected (CustomPhrases.templateRecord), and by the engine not at all.
        func madeTemplate() -> CustomPhrase {
            var day = TemplateDay()
            day.kind = random.pick([.week, .days])
            (day.week, day.weekday, day.offset) = (random.below(3) - 1, 1 + random.below(7), String(random.below(60) - 30))
            let outputs = (0..<(1 + random.below(3))).map { _ in
                utf8(TemplateSource.output(.init(format: random.pick(["YYYY-MM-DD", "M月D日", "[a \"b\" \\] MM", "dddd"]),
                                                 before: TemplateSource.literal(random.pick(["", "见 $5\t", "\n二", "é😀 \\"])),
                                                 after: random.pick(["", "$$", "\r\n/", "}"]))))
            }
            return CustomPhrase(code: random.pick(["xqe", "a", "dz/", "abcdefghijklmnopqrstuvwxyzabcdef"]), position: 1 + random.below(9),
                                textBytes: utf8(TemplateSource.text(day)!), outputs: outputs)
        }
        var inputs: [[UInt8]] = []
        for _ in 0..<1500 {
            var bytes = random.below(4) == 0 ? [] : utf8(CustomPhrases.fileHeading + "\r\n")
            for _ in 0..<(1 + random.below(5)) {
                if random.below(3) == 0 { bytes += utf8(madeText(&random)) }
                var line = CustomPhrases.templateLine(madeTemplate())
                switch random.below(8) {
                case 0: line.removeLast(1 + random.below(20))
                case 1: line = utf8(String(decoding: line, as: UTF8.self).replacingOccurrences(of: "\"position\":", with: random.pick(["\"position\":1", "\"position\":-", "\"p\":"])))
                case 2: line = utf8(String(decoding: line, as: UTF8.self).replacingOccurrences(of: "\"code\":\"", with: random.pick(["\"code\":\"u", "\"code\":\"1", "\"code\":\""])))
                default: break
                }
                bytes += line + random.pick([[10], [13, 10], [10, 10]])
            }
            inputs.append(bytes)
        }
        compare(inputs, "templates")
        let read = runOracle(oracle, inputs).flatMap(\.sogou).filter(\.isTemplate).count
        TestKit.expect(read > 1500, "\(read) templates read")
    }

    TestKit.test("phrase oracle: every GBK pair") {
        compare(allPairs(), "pairs")
    }

    TestKit.test("phrase oracle: other programs' text is decoded as the engine decodes it (GB18030 or Big5, damaged lines)") {
        var random = Random(state: 193)
        let simplified = "的一是在不了有和人这中大为上个国我以要他时来用们生到作地于出就分对成会可主发年动同工也能下过子说产种面而方后多定行学法所民得经"
        let traditional = "的一是在不了有和人這中大為上個國我以要他時來用們生到作地於出就分對成會可主發年動同工也能下過子說產種面而方後多定行學法所民得經"
        var inputs: [[UInt8]] = []
        var guesses = Set<String>()
        for _ in 0..<1500 {
            let source = Array(random.below(2) == 0 ? simplified : traditional)
            var bytes: [UInt8] = []
            let kind = random.below(3)
            for _ in 0..<(1 + random.below(random.below(10) == 0 ? 250 : 6)) {
                let line = String((0..<(1 + random.below(8))).map { _ in random.pick(source) })
                switch kind {
                case 0: bytes += gbk(line)
                case 1: bytes += gbk(line, as: .dosChineseTrad)
                default: bytes += utf8(line)
                }
                bytes += random.pick([[10], [13, 10], [13]])
            }
            for _ in 0..<random.below(4) {
                bytes.insert(random.pick([0x80, 0x81, 0xA1, 0xC7, 0xF9, 0xFF, 0x30, 0x0A]), at: random.below(bytes.count + 1))
            }
            inputs.append(bytes)
        }
        let results = runOracle(oracle, inputs.map { decodeOnly + $0 })
        guard results.count == inputs.count else { return TestKit.fail("the C++ side answered \(results.count) of \(inputs.count)") }
        for (input, result) in zip(inputs, results) {
            let decoded = ImportText.decode(input)
            guesses.insert("\(decoded.encoding) \(decoded.lossless)")
            TestKit.expect(decoded.bytes == result.decoded, "\(input.prefix(120)): \(decoded.encoding)")
        }
        for wanted in ["utf8 true", "utf8 false", "gb18030 true", "gb18030 false", "big5 true", "big5 false"] {
            TestKit.expect(guesses.contains(wanted), "no file read as \(wanted)")
        }
    }

    TestKit.test("phrase oracle: what the settings program writes, the C++ parser reads as meant") {
        var random = Random(state: 77)
        var files: [[UInt8]] = []
        var meant: [[CustomPhrase]] = []
        var refused: [String] = []
        func random_phrase() -> CustomPhrase? {
            var draft = PhraseDraft(original: nil)
            draft.code = random.pick(["a", "bc", "dz", "dz/"])
            draft.position = 1 + random.below(9)
            draft.text = (0..<(1 + random.below(3))).map { _ in random.pick(fragments) + random.pick(fragments) }
                .joined(separator: random.pick(["\n", "\r\n", "\n\n"]))
            do { return try draft.phrase() } catch {
                if !CustomPhrases.isBlank(PhraseDraft.fileText(draft.text)) { refused.append(draft.text) }
                return nil
            }
        }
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
                    // Typed, or read from another file.
                    if random.below(3) == 0, let new = CustomPhrases.parseAny(madeFile(&random)).phrases.last {
                        wanted.append(new)
                        document.append(new)
                    } else if let new = random_phrase() {
                        wanted.append(new)
                        document.append(new)
                    }
                }
            }
            files.append(document.bytes())
            meant.append(wanted)
            // The export drops a "\r" that ends a line inside a phrase, as the C++ does.
            if !wanted.contains(where: { String(decoding: $0.textBytes, as: UTF8.self).utf8.contains(13) }) {
                files.append(CustomPhrases.sogouExport(wanted))
                meant.append(wanted)
            }
        }
        // And the phrases the C++ reads from made files, exported again (with first lines that need an escape).
        for first in [";)", "cd,2=x", "  ", "#", "", "\\", "ab1 , 2 = x", "\u{fffd}"] {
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
        TestKit.expectEqual(refused, [], "every text that is not blank can be stored")
        TestKit.expect(files.count > 3000, "\(files.count) files")
    }
}
