// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The phrase files: the parser and the writers ported from engine/src/custom_phrases.cc (compared
// with the C++ itself in PhraseOracleTests.swift), the document that keeps what it does not change
// (PhraseDocument.swift), and the fixtures of the headless input method tests.

import Foundation

func phrase(_ code: String, _ position: Int, _ text: String) -> CustomPhrase {
    CustomPhrase(code: code, position: position, text: text)
}

func utf8(_ text: String) -> [UInt8] { Array(text.utf8) }

private let bom: [UInt8] = [0xEF, 0xBB, 0xBF]

@MainActor
func phraseFixture(_ name: String) -> [UInt8] {
    let path = TestKit.repositoryRoot + "/mac/ime/Tests/headless/fixtures/" + name
    let data = (try? Data(contentsOf: URL(fileURLWithPath: path))) ?? Data()
    TestKit.expect(!data.isEmpty, "the fixture \(name) cannot be read")
    return Array(data)
}

let phraseFixtureNames = ["key_checklist_m3.phrases.ini", "phrases_gbk_crlf.ini", "phrases_utf16le_crlf.ini",
                          "phrases_utf8_bom_crlf.ini", "phrases_windows_crlf.ini"]

/// The body of a phrase file after the BOM, as text (so that a failure is readable).
private func body(_ bytes: [UInt8]) -> String {
    String(decoding: bytes.starts(with: bom) ? Array(bytes.dropFirst(3)) : bytes, as: UTF8.self)
}

@MainActor
func registerPhraseTests() {
    TestKit.test("phrases: entries, places, codes, comments and lines are read as the engine reads them") {
        let file = utf8("junk before\n; note\nDH,1=1380\nwjx,12=★\nwjx,0=☆\nbad,=x\nno1,1=x\n"
                        + "dz,1=\n\n北京\n; inside\n\n1号院\n\nempty,1=\nspaces,2=a b  \n"
                        + "abcdefghijklmnopqrstuvwxyzabcdefg,1=33 letters\nabcdefghijklmnopqrstuvwxyzabcdef,1=32\n")
        TestKit.expectEqual(CustomPhrases.parse(file), [
            phrase("dh", 1, "1380"), phrase("wjx", 9, "★"), phrase("wjx", 1, "☆\nbad,=x\nno1,1=x"),
            phrase("dz", 1, "北京\n\n1号院"), phrase("spaces", 2, "a b  "), phrase("abcdefghijklmnopqrstuvwxyzabcdef", 1, "32"),
        ])
        // A code may end in one "/": the gather key (issue #97).
        TestKit.expectEqual(CustomPhrases.parse(utf8("jmzz/,1=踺\nAB/,2=x\nab//,1=y\n/,1=z\n")),
                            [phrase("jmzz/", 1, "踺"), phrase("ab/", 2, "x\nab//,1=y\n/,1=z")])
        // The escape line: a "\\" that begins a line is dropped from there on.
        TestKit.expectEqual(CustomPhrases.parse(utf8("a,1=\n\\x\n\(CustomPhrases.escapeLine)\nb,1=\n\\\n\\;y\n\\c,1=z\n\\\\\n")),
                            [phrase("a", 1, "\\x"), phrase("b", 1, "\n;y\nc,1=z\n\\")])
        let long = String(repeating: "a", count: CustomPhrases.maxPhraseBytes)
        TestKit.expectEqual(CustomPhrases.parse(utf8("a,1=\(long)\n")).count, 1)
        TestKit.expectEqual(CustomPhrases.parse(utf8("a,1=\(long)x\n")).count, 0, "too long")
        // "\r\n" is a line end; a Swift String would not have split it.
        TestKit.expectEqual(CustomPhrases.parse(utf8("a,1=x\r\nb,2=y\r\n")), [phrase("a", 1, "x"), phrase("b", 2, "y")])
        // Two ways of writing é are two texts, as in the engine.
        TestKit.expect(phrase("a", 1, "\u{e9}") != phrase("a", 1, "e\u{301}"))
    }

    TestKit.test("phrases: Rime's table is placed by weight, highest first, ties in the file's order") {
        let file = utf8("# head\nlow\tab\t1\nhigh\tAB\t9\ntie1\tab\t3\ntie2\ta b\t3\nnoweight\tcd\n\tcd\t1\nbad\tc1\t1\n"
                        + "big1\tef\t99999999999\nbig2\tef\t2147483647\nneg\tef\t -5\n")
        TestKit.expectEqual(CustomPhrases.parseRime(file), [
            phrase("ab", 1, "high"), phrase("ab", 2, "tie1"), phrase("ab", 3, "tie2"), phrase("ab", 4, "low"),
            phrase("cd", 1, "noweight"), phrase("ef", 1, "big1"), phrase("ef", 2, "big2"), phrase("ef", 3, "neg"),
        ])
        let many = (0..<12).map { "p\($0)\tzz\t\(100 - $0)\n" }.joined()
        TestKit.expectEqual(CustomPhrases.parseRime(utf8(many)).map(\.position), [1, 2, 3, 4, 5, 6, 7, 8, 9, 9, 9, 9])
    }

    TestKit.test("phrases: what a file has that is not read is counted by reason") {
        let sogou = CustomPhrases.parseCounting(utf8("junk\nab1,1=x\nmore\nab;, 2 = y\nok,1=z\nempty,1=\n\(String(repeating: "q", count: 33)),1=x\n"),
                                                imported: true)
        TestKit.expectEqual(sogou.phrases, [phrase("ok", 1, "z")])
        TestKit.expectEqual(sogou.skips, PhraseSkips(badRow: 1, badCode: 3, badText: 1, overLimit: 0))
        // The user's own file: a line with a code that cannot be is a line of the phrase above it.
        TestKit.expectEqual(CustomPhrases.parse(utf8("ok,1=z\nab1,1=x\n")), [phrase("ok", 1, "z\nab1,1=x")])
        TestKit.expectEqual(CustomPhrases.parseCounting(utf8("\(CustomPhrases.fileHeading)\nok,1=z\nab1,1=x\n"), imported: true).phrases,
                            [phrase("ok", 1, "z\nab1,1=x")], "so in a file written by the programs, imported")
        // A line that cannot be read ends the phrase above it.
        let damaged = CustomPhrases.parseCounting(utf8("a,1=x\n") + [0xFF] + utf8("\nmore\nb,1=y\n"))
        TestKit.expectEqual(damaged.phrases, [phrase("a", 1, "x"), phrase("b", 1, "y")])
        TestKit.expectEqual(damaged.skips, PhraseSkips(badRow: 2))
        let rime = CustomPhrases.parseRimeCounting(utf8("---\n...\n# c\nno tab\nx\ta1\n\tab\t9\ny\tab\t1.5\nz\tab/\n"))
        TestKit.expectEqual(rime.phrases, [phrase("ab", 1, "y"), phrase("ab/", 1, "z")], "a skipped row takes no place")
        TestKit.expectEqual(rime.skips, PhraseSkips(badRow: 1, badCode: 1, badText: 1))
        TestKit.expectEqual(CustomPhrases.parseAny(utf8("x\ta1\n")).skips, PhraseSkips(badCode: 1), "the reading with more lines right")
    }

    TestKit.test("import text: the common characters are the engine's two lists") {
        var wanted = Set<UInt32>()
        for name in ["common_characters.inc", "common_characters_hant.inc"] {
            let text = readText(TestKit.repositoryRoot + "/engine/src/" + name)
            let list = text.split(separator: "{", maxSplits: 1).last ?? ""
            for word in list.split(whereSeparator: { ", \n};".contains($0) }) where word.hasPrefix("0x") {
                wanted.insert(UInt32(word.dropFirst(2), radix: 16) ?? 0)
            }
        }
        TestKit.expect(wanted.count > 5000)
        TestKit.expect(CommonCharacters.all.unicodeScalars.map(\.value) == wanted.sorted(), "generate CommonCharacters.swift again")
    }

    TestKit.test("phrases: every encoding of ImportText, and what would be lost is noticed") {
        func decoded(_ bytes: [UInt8]) -> (String, DecodedText.Encoding, Bool) {
            let d = ImportText.decode(bytes)
            return (String(decoding: d.bytes, as: UTF8.self), d.encoding, d.lossless)
        }
        @MainActor func check(_ bytes: [UInt8], _ text: String, _ encoding: DecodedText.Encoding, _ lossless: Bool, _ what: String) {
            let got = decoded(bytes)
            TestKit.expectEqual(got.0, text, what)
            TestKit.expectEqual(got.1, encoding, what)
            TestKit.expectEqual(got.2, lossless, what)
        }
        check(utf8("中"), "中", .utf8, true, "UTF-8")
        check(bom + utf8("中"), "中", .utf8BOM, true, "with a BOM")
        check(bom + [0xD6], "\u{fffd}", .utf8BOM, false, "a cut character after the BOM")
        check([0xFF, 0xFE, 0x2D, 0x4E], "中", .utf16LE, true, "UTF-16")
        check([0xFF, 0xFE, 0x2D, 0x4E, 0x61], "中", .utf16LE, false, "an odd byte is dropped")
        check([0xFF, 0xFE, 0x00, 0xD8, 0x61, 0x00], "\u{fffd}a", .utf16LE, false, "half a pair")
        check([0xFE, 0xFF, 0x4E, 0x2D], "中", .utf16BE, true, "big endian")
        check([0x61, 0, 0x2C, 0, 0x31, 0], "a,1", .utf16LE, true, "UTF-16 without a BOM")
        check([0, 0x61, 0, 0x2C, 0, 0x31], "a,1", .utf16BE, true, "big endian without a BOM")
        check([0xD6, 0xD0], "中", .gb18030, true, "GBK")
        check([0xA4, 0xA4, 0xA4, 0xE5], "中文", .big5, true, "Big5")
        check([0x61, 0xFF], "\u{fffd}", .utf8, false, "a byte that is nothing: the line is lost")
        check(utf8("a\n") + [0xD6, 0xD0, 10, 0xFF, 10], "a\n中\n\u{fffd}\n", .gb18030, false, "one damaged line")
        check(utf8("a\rb"), "a\nb", .utf8, true, "an old Mac file")
    }

    TestKit.test("phrases: the fixtures read the same in all encodings, and the Windows file is written back byte for byte") {
        let expected = CustomPhrases.parse(phraseFixture("phrases_windows_crlf.ini"))
        TestKit.expectEqual(expected.count, 8)
        TestKit.expectEqual(expected.map(\.code), ["dh", "wjx", "wjx", "yx", "dz", "rq", "sj", "zhi"])
        TestKit.expectEqual(expected[4].text, "北京市某区\n1号院")
        for name in phraseFixtureNames {
            let file = phraseFixture(name)
            TestKit.expectEqual(CustomPhrases.parse(file), expected, name)
            let document = PhraseDocument(file: file)
            TestKit.expectEqual(document.phrases, expected, name)
            TestKit.expect(document.lossless, name)
            // Written back: the same text in UTF-8 with a BOM, nothing added or dropped.
            TestKit.expectEqual(body(document.bytes()), body(ImportText.decode(file).bytes), name)
            TestKit.expect(document.bytes().starts(with: bom), name)
            TestKit.expectEqual(CustomPhrases.parse(CustomPhrases.serialize(expected)), expected, name)
            TestKit.expectEqual(CustomPhrases.parse(CustomPhrases.sogouExport(expected)), expected, name)
        }
        let windows = phraseFixture("phrases_windows_crlf.ini")
        TestKit.expectEqual(CustomPhrases.serialize(expected), windows, "the serializer writes the Windows bytes")
        TestKit.expectEqual(ImportText.decode(CustomPhrases.sogouExport(expected)).encoding, .utf16LE)
        // Rime: the phrases on one line without variables, with their places where Rime can keep them.
        let rime = CustomPhrases.serializeRime(expected)
        TestKit.expectEqual(rime.skipped, 3, "the address and the two with date variables")
        TestKit.expectEqual(CustomPhrases.parseRime(rime.bytes).map { "\($0.code) \($0.text)" },
                            ["dh 13800000000", "wjx ★", "wjx ☆", "yx name@example.com", "zhi 知意"])
        TestKit.expectEqual(CustomPhrases.parseRime(rime.bytes).filter { $0.code == "wjx" }.map(\.position), [1, 2])
        TestKit.expectEqual(CustomPhrases.parseAny(rime.bytes).phrases.count, 5, "an import tells the formats apart")
        TestKit.expectEqual(CustomPhrases.parseAny(windows).phrases, expected)
    }

    TestKit.test("phrases: editing a file the programs wrote gives what the Windows editor writes") {
        var phrases = [phrase("a", 1, "one"), phrase("b", 2, "two\nlines"), phrase("c", 9, "three")]
        var document = PhraseDocument(file: nil)
        for item in phrases { document.append(item) }
        TestKit.expectEqual(document.bytes(), bom + CustomPhrases.serialize(phrases), "a new file")
        document = PhraseDocument(file: document.bytes())
        phrases[1] = phrase("bb", 3, "2")
        document.replace(at: 1, with: phrases[1])
        TestKit.expectEqual(document.bytes(), bom + CustomPhrases.serialize(phrases), "an edit")
        phrases.remove(at: 0)
        document.remove(at: 0)
        TestKit.expectEqual(document.bytes(), bom + CustomPhrases.serialize(phrases), "a removal")
        phrases.append(phrase("d", 1, "a\n\nb"))
        document.append(phrases[2])
        TestKit.expectEqual(document.bytes(), bom + CustomPhrases.serialize(phrases), "an addition")
        document.removeAll()
        TestKit.expectEqual(document.bytes(), bom + CustomPhrases.serialize([]), "Clear")
    }

    TestKit.test("phrases: comments, unknown lines and entries the input method skips stay in the file") {
        let toolong = String(repeating: "q", count: 33)
        let file = utf8("not an entry\r\n; head\r\n\(toolong),1=kept\r\nmore of it\r\na,1=one\n; about b\n\nb,1=\n"
                        + "line\n; between the lines\nline 2\n\n; section\nempty,3=\nc,1=last")
        var document = PhraseDocument(file: file)
        TestKit.expectEqual(document.phrases, CustomPhrases.parse(file))
        TestKit.expectEqual(document.phrases, [phrase("a", 1, "one"), phrase("b", 1, "line\nline 2"), phrase("c", 1, "last")])
        TestKit.expectEqual(body(document.bytes()), String(decoding: file, as: UTF8.self), "untouched: as it was")

        document.replace(at: 1, with: phrase("b", 2, "new"))
        TestKit.expectEqual(body(document.bytes()),
                            "not an entry\r\n; head\r\n\(toolong),1=kept\r\nmore of it\r\na,1=one\n; about b\n\n"
                            + "b,2=new\r\n; between the lines\n\n; section\nempty,3=\nc,1=last")
        document.remove(at: 1)
        TestKit.expectEqual(body(document.bytes()),
                            "not an entry\r\n; head\r\n\(toolong),1=kept\r\nmore of it\r\na,1=one\n; about b\n\n"
                            + "; between the lines\n\n; section\nempty,3=\nc,1=last")
        document.append(phrase("d", 1, "added"))
        TestKit.expect(body(document.bytes()).hasSuffix("c,1=last\r\nd,1=added\r\n"), "a line end before the new entry")
        TestKit.expectEqual(CustomPhrases.parse(document.bytes()),
                            [phrase("a", 1, "one"), phrase("c", 1, "last"), phrase("d", 1, "added")])
        document.removeAll()
        TestKit.expectEqual(body(document.bytes()),
                            "not an entry\r\n; head\r\n\(toolong),1=kept\r\nmore of it\r\n; about b\n\n"
                            + "; between the lines\n\n; section\nempty,3=\n")
        TestKit.expectEqual(CustomPhrases.parse(document.bytes()), [])
    }

    TestKit.test("phrases: clearing leaves the same lines as removing one by one, and is one pass") {
        func file(_ count: Int, skipped: Bool) -> [UInt8] {
            var text = "; head\r\n"
            for i in 0..<count {
                text += "a,1=x\(i)\r\n"
                // Blank lines and comments between the entries, and now and then an entry that is skipped.
                text += ["\r\n", "; note \(i)\r\n", "\r\n; section\r\n\r\n", ""][i % 4]
                if skipped && i % 7 == 3 { text += "skipped,1=\r\n" }
            }
            return utf8(text)
        }
        var oneByOne = PhraseDocument(file: file(60, skipped: true))
        while !oneByOne.phrases.isEmpty { oneByOne.remove(at: oneByOne.phrases.count - 1) }
        var all = PhraseDocument(file: file(60, skipped: true))
        all.removeAll()
        TestKit.expectEqual(body(all.bytes()), body(oneByOne.bytes()))
        TestKit.expect(body(all.bytes()).contains("; note 5\r\n") && body(all.bytes()).contains("skipped,1=\r\n"))

        // With no entry between that stays: the lines kept of all of them collect in one place.
        // (Removing them one by one takes tens of seconds for this many in the test's build.)
        var large = PhraseDocument(file: file(8_000, skipped: false))
        TestKit.expectEqual(large.phrases.count, 8_000)
        let start = Date()
        large.removeAll()
        let seconds = Date().timeIntervalSince(start)
        TestKit.expect(seconds < 3, "Clear of 8,000 phrases took \(seconds) s")
        TestKit.expectEqual(CustomPhrases.parse(large.bytes()), [])
    }

    TestKit.test("phrases: the letters field takes no more than 32 characters, and keeps what was there") {
        let a = String(repeating: "a", count: 32)
        TestKit.expectEqual(PhraseDraft.edited("", to: "Ab"), "ab")
        TestKit.expectEqual(PhraseDraft.edited("", to: a), a)
        TestKit.expectEqual(PhraseDraft.edited(a, to: a + "b"), a, "typed at the end")
        TestKit.expectEqual(PhraseDraft.edited(a, to: "b" + a), a, "typed at the start")
        TestKit.expectEqual(PhraseDraft.edited(a, to: String(a.prefix(10)) + "b" + String(a.suffix(22))), a, "typed within")
        let some = String(repeating: "a", count: 28) + "yz"
        TestKit.expectEqual(PhraseDraft.edited(some, to: String(repeating: "a", count: 28) + "BCDEF" + "yz"),
                            String(repeating: "a", count: 28) + "bc" + "yz", "pasted within: cut, the end stays")
        TestKit.expectEqual(PhraseDraft.edited("xx", to: String(repeating: "q", count: 50)),
                            String(repeating: "q", count: 32), "pasted over all of it")
        TestKit.expectEqual(PhraseDraft.edited(a, to: String(a.dropLast())), String(a.dropLast()), "deleting")
    }

    TestKit.test("phrases: any text of several lines can be stored (Windows 1.9.3's escape line)") {
        for text in [";)\nsecond", "ab,1=x\nsecond", "ab,1=\nsecond", "x\n;kept", "x\ncd,2=y", "x\nab1 , 2 = y", "\n second", "\\\n\\x", "x\n\u{fffd}"] {
            var draft = PhraseDraft(original: nil)
            draft.code = "k"
            draft.text = text
            TestKit.expectEqual(try? draft.phrase(), phrase("k", 1, text), text)
            let item = phrase("k", 1, text)
            TestKit.expect(CustomPhrases.entryLines(item).escaped, text)
            let file = CustomPhrases.serialize([item])
            TestKit.expect(String(decoding: file, as: UTF8.self).contains("\r\n" + CustomPhrases.escapeLine + "\r\n"), text)
            TestKit.expectEqual(CustomPhrases.parse(file), [item], text)
            TestKit.expectEqual(PhraseDocument(file: file).phrases, [item], text)
            // Added to a file without the line: it comes in, and the other phrases read as before.
            let before = utf8("; mine\na,1=\nx\n\\y\nb,1=z")
            var document = PhraseDocument(file: before)
            let others = document.phrases
            TestKit.expectEqual(others, [phrase("a", 1, "x\n\\y"), phrase("b", 1, "z")])
            document.append(item)
            TestKit.expect(body(document.bytes()).hasPrefix("; mine\n\(CustomPhrases.escapeLine)\r\na,1=\nx\n\\\\y\nb,1=z\r\nk,1=\r\n"), text)
            TestKit.expectEqual(CustomPhrases.parse(document.bytes()), others + [item], text)
            document.replace(at: 1, with: item)
            TestKit.expectEqual(CustomPhrases.parse(document.bytes()), [others[0], item, item], text)
            // A new file of the programs is what the C++ writes.
            var new = PhraseDocument(file: nil)
            new.append(item)
            TestKit.expectEqual(new.bytes(), bom + file, text)
        }
        // The line stands in the middle of the file: only what is above it needs the change.
        var document = PhraseDocument(file: utf8("a,1=\n\\x\n\(CustomPhrases.escapeLine)\nb,1=\n\\;y\n"))
        document.append(phrase("c", 1, "x\n;z"))
        TestKit.expectEqual(CustomPhrases.parse(document.bytes()), [phrase("a", 1, "\\x"), phrase("b", 1, ";y"), phrase("c", 1, "x\n;z")])
    }

    TestKit.test("phrases: the dialog's rules (letters, text, length)") {
        for code in ["a", "dh", "jmzz/", String(repeating: "a", count: 32), "au"] {
            TestKit.expect(PhraseDraft.isAllowedCode(code), code)
        }
        for code in ["", "/", "a//", "a/b", "u/", String(repeating: "a", count: 32) + "/", "u", "uab", "v", "vx", "a1", "a b", "A", "中", String(repeating: "a", count: 33)] {
            TestKit.expect(!PhraseDraft.isAllowedCode(code), code)
        }
        TestKit.expect(PhraseDraft.isAllowedCode("uab", before: "uab"), "the code of the phrase edited stays allowed")
        TestKit.expect(!PhraseDraft.isAllowedCode("uac", before: "uab"))
        TestKit.expectEqual(PhraseDraft.lowercased("AbÉ1"), "abÉ1")
        TestKit.expectEqual(PhraseDraft.fileText("\r\n\nx\r\ny\rz  \n\n"), utf8("\n\nx\ny\nz"))
        TestKit.expectEqual(PhraseDraft.fileText("  x\n y"), utf8("  x\n y"))
        var draft = PhraseDraft(original: nil)
        TestKit.expect(!draft.canSave)
        draft.code = "ab"
        TestKit.expect(!draft.canSave, "no text")
        draft.text = " \n "
        TestKit.expect(!draft.canSave, "only blanks")
        draft.text = ";x"
        TestKit.expect(draft.canSave)
        TestKit.expectEqual(try? draft.phrase(), phrase("ab", 1, ";x"))
        func failure() -> PhraseError? {
            do { _ = try draft.phrase() } catch { return error as? PhraseError }
            return nil
        }
        draft.text = String(repeating: "中", count: 30_001)
        TestKit.expectEqual(failure(), .tooLong)
        draft.text = String(repeating: "中", count: 30_000)
        TestKit.expectEqual(failure(), nil)
        let edited = PhraseDraft(original: PhraseTarget(index: 0, phrase: phrase("dz", 4, "a\nb")))
        TestKit.expect(edited.multiline && edited.code == "dz" && edited.position == 4 && edited.text == "a\nb")
        TestKit.expect(!PhraseDraft(original: PhraseTarget(index: 0, phrase: phrase("a", 1, "b"))).multiline)
    }

    TestKit.test("phrases: the row of the list") {
        let strings = UIStrings.load(language: "zh-CN", from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
        func row(_ text: String) -> String { PhraseMessages.row(phrase("dh", 2, text)).resolve(strings) }
        TestKit.expectEqual(row("13800000000"), "dh    第 2 位    13800000000")
        TestKit.expectEqual(row("北京\n1号"), "dh    第 2 位    北京…")
        TestKit.expectEqual(row(String(repeating: "字", count: 40)), "dh    第 2 位    " + String(repeating: "字", count: 40))
        TestKit.expectEqual(row(String(repeating: "字", count: 41)), "dh    第 2 位    " + String(repeating: "字", count: 40) + "…")
    }
}
