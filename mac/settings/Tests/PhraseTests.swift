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
            phrase("dz", 1, "北京\n\n1号院"), phrase("spaces", 2, "a b"), phrase("abcdefghijklmnopqrstuvwxyzabcdef", 1, "32"),
        ])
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

    TestKit.test("phrases: UTF-8, UTF-16LE and GBK, and what would be lost is noticed") {
        func decoded(_ bytes: [UInt8]) -> (String, DecodedPhraseFile.Encoding, Bool) {
            let d = CustomPhrases.decode(bytes)
            return (String(decoding: d.bytes, as: UTF8.self), d.encoding, d.lossless)
        }
        @MainActor func check(_ bytes: [UInt8], _ text: String, _ encoding: DecodedPhraseFile.Encoding, _ lossless: Bool, _ what: String) {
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
        check([0xD6, 0xD0], "中", .gbk, true, "GBK")
        check([0x80, 0x31], "€1", .gbk, true, "the euro of code page 936")
        check([0xAA, 0xA1], "\u{e000}", .gbk, true, "a user-defined pair")
        check([0x61, 0xFF], "a?", .gbk, false, "a byte that is nothing")
        // A dropped bom of GBK or UTF-16BE: not readable, so never written over.
        TestKit.expect(!CustomPhrases.decode([0xFE, 0xFF, 0x00, 0x61]).lossless)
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
            TestKit.expectEqual(body(document.bytes()), body(CustomPhrases.decode(file).bytes), name)
            TestKit.expect(document.bytes().starts(with: bom), name)
            TestKit.expectEqual(CustomPhrases.parse(CustomPhrases.serialize(expected)), expected, name)
            TestKit.expectEqual(CustomPhrases.parse(CustomPhrases.sogouExport(expected)), expected, name)
        }
        let windows = phraseFixture("phrases_windows_crlf.ini")
        TestKit.expectEqual(CustomPhrases.serialize(expected), windows, "the serializer writes the Windows bytes")
        TestKit.expectEqual(CustomPhrases.decode(CustomPhrases.sogouExport(expected)).encoding, .utf16LE)
        // Rime: the phrases on one line without variables, with their places where Rime can keep them.
        let rime = CustomPhrases.serializeRime(expected)
        TestKit.expectEqual(rime.skipped, 3, "the address and the two with date variables")
        TestKit.expectEqual(CustomPhrases.parseRime(rime.bytes).map { "\($0.code) \($0.text)" },
                            ["dh 13800000000", "wjx ★", "wjx ☆", "yx name@example.com", "zhi 知意"])
        TestKit.expectEqual(CustomPhrases.parseRime(rime.bytes).filter { $0.code == "wjx" }.map(\.position), [1, 2])
        TestKit.expectEqual(CustomPhrases.parseAny(rime.bytes).count, 5, "an import tells the formats apart")
        TestKit.expectEqual(CustomPhrases.parseAny(windows), expected)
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

    TestKit.test("phrases: a new text of several lines may not begin with what a backup would lose") {
        func failure(_ draft: PhraseDraft) -> PhraseError? {
            do { _ = try draft.phrase() } catch { return error as? PhraseError }
            return nil
        }
        for first in [";)", "ab,1=x", "ab,1="] {
            var added = PhraseDraft(original: nil)
            added.code = "k"
            added.text = "\(first)\nsecond"
            TestKit.expectEqual(failure(added), .firstLine, first)
            added.text = first
            TestKit.expectEqual(failure(added), nil, "\(first): one line is safe")

            let old = phrase("k", 1, "\(first)\nsecond")
            var edited = PhraseDraft(original: PhraseTarget(index: 0, phrase: old))
            edited.code = "other"
            edited.position = 3
            TestKit.expectEqual(failure(edited), nil, "\(first): the letters and place of one that is there")
            edited.text += " changed"
            TestKit.expectEqual(failure(edited), .firstLine, first)
        }
    }

    TestKit.test("phrases: a first line that reads as a comment or an entry stays after the equals sign") {
        for first in [";)", "ab,1=x"] {
            let item = phrase("k", 1, "\(first)\nsecond")
            let file = CustomPhrases.serialize([item])
            TestKit.expectEqual(CustomPhrases.parse(file), [item], first)
            TestKit.expectEqual(PhraseDocument(file: file).phrases, [item], first)
        }
    }

    TestKit.test("phrases: the dialog's rules (letters, text, what the format cannot hold)") {
        for code in ["a", "dh", String(repeating: "a", count: 32), "au"] {
            TestKit.expect(PhraseDraft.isAllowedCode(code), code)
        }
        for code in ["", "u", "uab", "v", "vx", "a1", "a b", "A", "中", String(repeating: "a", count: 33)] {
            TestKit.expect(!PhraseDraft.isAllowedCode(code), code)
        }
        TestKit.expectEqual(PhraseDraft.lowercased("AbÉ1"), "abÉ1")
        TestKit.expectEqual(PhraseDraft.fileText("\r\n\nx\r\ny\rz  \n\n"), utf8("x\ny\nz"))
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
        for text in ["x\n;lost", "x\ncd,2=y"] {
            draft.text = text
            TestKit.expectEqual(failure(), .unstorable, text)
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
