// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The custom phrase files, ported from engine/src/custom_phrases.cc (format and limits:
// engine/include/cxxime/custom_phrases.h): the phrases.ini of Sogou Pinyin's format that the input
// method reads, and Rime's custom_phrase.txt. The settings program links no C++, so the rules are
// written again here; Tests/PhraseOracleTests.swift compares every function with the C++ one on the
// same bytes. A change of custom_phrases.cc must be made here too.
//
// Everything works on bytes, as the C++ does: a Swift String would join "\r\n" into one character
// and would call two differently composed texts equal.

import Foundation

struct CustomPhrase: Hashable, Sendable {
    /// Lowercase letters, then "/" (CustomPhrases.gatherMark) or nothing.
    var code: String
    /// 1 ... CustomPhrases.maxPosition.
    var position: Int
    /// UTF-8, lines joined by "\n"; "#" first: filled with the date and time. Of a template: its shared
    /// definitions.
    var textBytes: [UInt8]
    /// The outputs of a template (PhraseTemplates.swift); empty: an ordinary phrase.
    var outputs: [[UInt8]]

    var text: String { String(decoding: textBytes, as: UTF8.self) }
    var isTemplate: Bool { !outputs.isEmpty }

    init(code: String, position: Int, textBytes: [UInt8], outputs: [[UInt8]] = []) {
        self.code = code
        self.position = position
        self.textBytes = textBytes
        self.outputs = outputs
    }

    init(code: String, position: Int, text: String) {
        self.init(code: code, position: position, textBytes: Array(text.utf8))
    }
}

/// The entries of a phrase file that were not read, by reason (PhraseSkips; Windows 1.9.3, issue
/// #97: an import says so).
struct PhraseSkips: Equatable, Sendable {
    /// Not in the format: no code column, text before any entry.
    var badRow = 0
    /// CustomPhrases.isValidCode refuses the code.
    var badCode = 0
    /// Empty, or longer than CustomPhrases.maxPhraseBytes.
    var badText = 0
    /// Past CustomPhrases.maxPhrases.
    var overLimit = 0

    var total: Int { badRow + badCode + badText + overLimit }
}

enum CustomPhrases {
    static let maxPosition = 9
    static let maxPhrases = 100_000
    static let maxPhraseBytes = 30_000 * 3
    static let maxCodeBytes = 32
    /// A code's last character: the gather key pressed ("jmzz/", issue #97).
    static let gatherMark = UInt8(ascii: "/")
    /// The line after which a "\" that begins a line of a phrase is no part of it: the line belongs
    /// to the phrase above as it stands after it (kPhraseEscapeLine).
    static let escapeLine = "; escape=1  行首的 \\ 不算短语内容，表示这一行照原样属于上面的短语"
    /// How a file the programs wrote begins (kPhraseFileHeading).
    static let fileHeading = "; 知意输入法快捷短语"

    fileprivate static let backslash = UInt8(ascii: "\\")
    fileprivate static let lf = UInt8(ascii: "\n")
    private static let cr = UInt8(ascii: "\r")
    private static let space = UInt8(ascii: " ")
    private static let tab = UInt8(ascii: "\t")

    // MARK: Parsing

    /// The lines without their "\n" and one "\r" before it (split_lines).
    static func splitLines(_ text: [UInt8]) -> [ArraySlice<UInt8>] {
        text.split(separator: lf, maxSplits: .max, omittingEmptySubsequences: false).map {
            $0.last == cr ? $0.dropLast() : $0
        }
    }

    private static func isLetter(_ byte: UInt8) -> Bool {
        (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z")) || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
    }

    private static func isDigit(_ byte: UInt8) -> Bool { byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9") }

    private static func lowerASCII(_ bytes: some Sequence<UInt8>) -> String {
        String(decoding: bytes.map { $0 >= UInt8(ascii: "A") && $0 <= UInt8(ascii: "Z") ? $0 + 32 : $0 }, as: UTF8.self)
    }

    private static func trimSpaces(_ text: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        var text = text.drop { $0 == space }
        while text.last == space { text.removeLast() }
        return text
    }

    /// Letters in either case, then at most one gatherMark (a code of any length).
    private static func isLetterCode(_ code: ArraySlice<UInt8>) -> Bool {
        let letters = code.last == gatherMark ? code.dropLast() : code
        return !letters.isEmpty && letters.allSatisfy(isLetter)
    }

    /// "code,place=rest": the code (lowercase), the place and the rest; nil for any other line.
    /// `anyCode`: the code may be one we cannot have (ab1, ab;, ;b) and spaces may stand around the
    /// "," and the "=".
    static func parseHeader(_ line: ArraySlice<UInt8>, anyCode: Bool = false) -> (code: String, position: Int, rest: [UInt8])? {
        guard let comma = line.firstIndex(of: UInt8(ascii: ",")), let equals = line.firstIndex(of: UInt8(ascii: "=")),
              equals > comma else { return nil }
        var written = line[..<comma]
        var place = line[(comma + 1)..<equals]
        var rest = line[(equals + 1)...]
        if anyCode {
            written = trimSpaces(written)
            if place.last == space { rest = rest.drop { $0 == space } }
            place = trimSpaces(place)
            if written.isEmpty || !written.allSatisfy({ $0 > space && $0 <= UInt8(ascii: "~") }) { return nil }
        } else if !isLetterCode(written) {
            return nil
        }
        if place.isEmpty || !place.allSatisfy(isDigit) { return nil }
        var number = 0
        for digit in place { number = min(number * 10 + Int(digit - UInt8(ascii: "0")), 1000) }
        return (lowerASCII(written), min(max(number, 1), maxPosition), Array(rest))
    }

    static func isComment(_ line: ArraySlice<UInt8>) -> Bool { line.first == UInt8(ascii: ";") }

    static func isEscapeLine(_ line: ArraySlice<UInt8>) -> Bool { line.elementsEqual(escapeLine.utf8) }

    static func isValidCode(_ code: String) -> Bool {
        let bytes = code.utf8
        if bytes.count > maxCodeBytes { return false }
        let letters = bytes.last == gatherMark ? bytes.dropLast() : bytes[...]
        return !letters.isEmpty && letters.allSatisfy { $0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "z") }
    }

    /// Nothing but spaces and line ends: no phrase (is_blank_custom_phrase).
    static func isBlank(_ text: [UInt8]) -> Bool { text.allSatisfy { $0 == space || $0 == cr || $0 == lf } }

    /// The phrase as it is kept, nil when it is not one (finish_phrase without the limit of the
    /// count). Empty lines at the end only separate entries; a space there belongs to the phrase.
    static func finished(_ phrase: CustomPhrase) -> CustomPhrase? {
        var phrase = phrase
        while phrase.textBytes.last == lf { phrase.textBytes.removeLast() }
        return isValidCode(phrase.code) && !isBlank(phrase.textBytes) && phrase.textBytes.count <= maxPhraseBytes ? phrase : nil
    }

    /// Adds the phrase to `out`; false (counted in `skips`) when it is not one.
    @discardableResult
    private static func finish(_ phrase: CustomPhrase, into out: inout [CustomPhrase], _ skips: inout PhraseSkips) -> Bool {
        guard let kept = finished(phrase) else {
            if isValidCode(phrase.code) { skips.badText += 1 } else { skips.badCode += 1 }
            return false
        }
        if out.count >= maxPhrases {
            skips.overLimit += 1
            return false
        }
        out.append(kept)
        return true
    }

    /// The entry being read: "code,place=" and the lines below it.
    struct OpenEntry {
        private(set) var phrase: CustomPhrase
        /// Lines of the text so far.
        private var lines: Int

        init(_ header: (code: String, position: Int, rest: [UInt8])) {
            phrase = CustomPhrase(code: header.code, position: header.position, textBytes: header.rest)
            lines = header.rest.isEmpty ? 0 : 1
        }

        /// A further line of the text. `escaped`: the file has escapeLine above it.
        mutating func add(_ line: ArraySlice<UInt8>, escaped: Bool) {
            if line.isEmpty && lines == 0 { return }
            if lines > 0 { phrase.textBytes.append(CustomPhrases.lf) }
            phrase.textBytes += escaped && line.first == CustomPhrases.backslash ? line.dropFirst() : line
            lines += 1
        }
    }

    /// Sogou's phrases.ini in any encoding of ImportText; entries that do not parse are skipped
    /// (parse_custom_phrases). `imported`: another program's file, where a line "code,place=" with a
    /// code we cannot have is an entry left out; in the user's own file it stays a line of the
    /// phrase above it.
    static func parse(_ bytes: [UInt8], imported: Bool = false) -> [CustomPhrase] {
        parseCounting(bytes, imported: imported).phrases
    }

    static func parseCounting(_ bytes: [UInt8], imported: Bool = false) -> (phrases: [CustomPhrase], skips: PhraseSkips) {
        var imported = imported
        var skips = PhraseSkips()
        var out: [CustomPhrase] = []
        var open: OpenEntry?
        var escaped = false
        var native = false
        for line in splitLines(ImportText.decode(bytes).bytes) {
            escaped = escaped || isEscapeLine(line)
            if isHeading(line) { (native, imported) = (true, false) }  // written by us
            if native && isTemplateRecord(line) {
                if let entry = open { finish(entry.phrase, into: &out, &skips) }
                open = nil
                if out.count >= maxPhrases {
                    skips.overLimit += 1
                    continue
                }
                switch parseTemplate(line) {
                case let .phrase(phrase): out.append(phrase)
                case .damaged: skips.badText += 1
                case .badCode: skips.badCode += 1
                }
                continue
            }
            if let header = parseHeader(line, anyCode: imported && !escaped) {
                if let entry = open { finish(entry.phrase, into: &out, &skips) }
                open = OpenEntry(header)
                continue
            }
            if isComment(line) { continue }
            if line.elementsEqual(ImportText.unreadable) {  // it may have been an entry: what follows is not this phrase's
                if let entry = open { finish(entry.phrase, into: &out, &skips) }
                open = nil
            }
            if open == nil {  // before any entry
                if !line.isEmpty { skips.badRow += 1 }
                continue
            }
            open!.add(line, escaped: escaped)
        }
        if let entry = open { finish(entry.phrase, into: &out, &skips) }
        return (out, skips)
    }

    /// Rime's custom_phrase.txt (text<Tab>code<Tab>weight): each code's phrases placed 1, 2, ... by
    /// weight, highest first (parse_rime_custom_phrases).
    static func parseRime(_ bytes: [UInt8]) -> [CustomPhrase] { parseRimeCounting(bytes).phrases }

    static func parseRimeCounting(_ bytes: [UInt8]) -> (phrases: [CustomPhrase], skips: PhraseSkips) {
        var skips = PhraseSkips()
        var codes: [String] = []
        var rows: [String: [(weight: Double, order: Int, text: [UInt8])]] = [:]
        var order = 0
        for line in splitLines(ImportText.decode(bytes).bytes) {
            // Blank lines, comments and YAML's document marks are no rows.
            if line.isEmpty || line.first == UInt8(ascii: "#") || line.elementsEqual("---".utf8) || line.elementsEqual("...".utf8) {
                continue
            }
            guard let first = line.firstIndex(of: tab) else {
                skips.badRow += 1
                continue
            }
            let second = line[(first + 1)...].firstIndex(of: tab)
            let field = line[(first + 1)..<(second ?? line.endIndex)].filter { $0 != space }
            let code = lowerASCII(field)
            if !isValidCode(code) {
                skips.badCode += 1
                continue
            }
            var weight = second.map { strtod((line[($0 + 1)...] + [0]).map { CChar(bitPattern: $0) }, nil) } ?? 0
            if weight.isNaN { weight = 0 }  // sorting needs numbers
            if rows[code] == nil { codes.append(code) }
            order += 1
            rows[code, default: []].append((weight, order, Array(line[..<first])))
        }
        var out: [CustomPhrase] = []
        for code in codes {
            var place = 0
            for row in rows[code]!.sorted(by: { $0.weight != $1.weight ? $0.weight > $1.weight : $0.order < $1.order }) {
                // A skipped row takes no place.
                if finish(CustomPhrase(code: code, position: min(place + 1, maxPosition), textBytes: row.text), into: &out, &skips) {
                    place += 1
                }
            }
        }
        return (out, skips)
    }

    /// A file to import (parse_any_phrase_file of settings/lists_view_model.cc): Rime's when that
    /// reading finds more phrases, or as many with fewer rows out of its format; else Sogou's.
    static func parseAny(_ bytes: [UInt8]) -> (phrases: [CustomPhrase], skips: PhraseSkips) {
        let sogou = parseCounting(bytes, imported: true)
        let rime = parseRimeCounting(bytes)
        let isRime = rime.phrases.count != sogou.phrases.count ? rime.phrases.count > sogou.phrases.count
            : rime.skips.badRow < sogou.skips.badRow
        return isRime ? rime : sogou
    }

    // MARK: Writing

    /// The two comment lines at the head of a phrases.ini the programs write.
    static let headerLines = [
        fileHeading + "，格式同搜狗输入法：编码,位置=短语",
        "; 位置 1-9；短语写在多行时，等号后换行；# 开头的短语填入日期时间，如 #$year年$month月$day日",
    ]

    /// A line inside a phrase that would not be read back as one (needs_escape).
    static func needsEscape(_ line: ArraySlice<UInt8>, first: Bool) -> Bool {
        if line.isEmpty { return first }
        return isComment(line) || line.first == backslash || line.elementsEqual(ImportText.unreadable)
            || parseHeader(line, anyCode: true) != nil
    }

    /// The lines of one entry, without line ends: "code,place=text", or for a phrase of several
    /// lines "code,place=" and the lines below it. `escaped`: one of them begins with an escape, so
    /// escapeLine must stand above.
    static func entryLines(_ phrase: CustomPhrase) -> (lines: [[UInt8]], escaped: Bool) {
        if phrase.isTemplate { return ([templateLine(phrase)], false) }
        let head = Array("\(phrase.code),\(phrase.position)=".utf8)
        let lines = phrase.textBytes.split(separator: lf, omittingEmptySubsequences: false)
        if lines.count <= 1 { return ([head + phrase.textBytes], false) }
        var escaped = false
        return ([head] + lines.enumerated().map { index, line in
            if !needsEscape(line, first: index == 0) { return Array(line) }
            escaped = true
            return [backslash] + line
        }, escaped)
    }

    /// phrases.ini text (UTF-8, CRLF), the entries in order (serialize_custom_phrases).
    static func serialize(_ phrases: [CustomPhrase]) -> [UInt8] {
        var entries: [UInt8] = []
        var escaped = false
        for var phrase in phrases {
            // (split_lines: a line's own "\r" before the line break is dropped)
            if !phrase.isTemplate && phrase.textBytes.contains(lf) { phrase.textBytes = Array(splitLines(phrase.textBytes).joined(separator: [lf])) }
            let entry = entryLines(phrase)
            escaped = escaped || entry.escaped
            for line in entry.lines { entries += line + [cr, lf] }
        }
        var out: [UInt8] = []
        for line in headerLines + (escaped ? [escapeLine] : []) { out += Array(line.utf8) + [cr, lf] }
        return out + entries
    }

    /// The export in Sogou's way: UTF-16LE with its BOM (as Sogou writes it, so Sogou reads it back).
    static func sogouExport(_ phrases: [CustomPhrase]) -> [UInt8] {
        var out: [UInt8] = [0xFF, 0xFE]
        for unit in String(decoding: serialize(phrases), as: UTF8.self).utf16 {
            out.append(UInt8(unit & 0xFF))
            out.append(UInt8(unit >> 8))
        }
        return out
    }

    /// Rime's custom_phrase.txt (serialize_rime_custom_phrases): a place's weight is 10 - place.
    /// Rime has no multi-line phrases, date variables or templates: those are left out and counted.
    static func serializeRime(_ phrases: [CustomPhrase]) -> (bytes: [UInt8], skipped: Int) {
        var out = Array(("# Rime table\n# coding: utf-8\n#@/db_name\tcustom_phrase.txt\n#@/db_type\ttabledb\n#\n"
                         + "# 知意输入法导出的快捷短语：短语<Tab>编码<Tab>权重\n").utf8)
        var skipped = 0
        for phrase in phrases {
            if phrase.isTemplate || phrase.textBytes.contains(lf) || phrase.textBytes.contains(tab) || phrase.textBytes.first == UInt8(ascii: "#") {
                skipped += 1
                continue
            }
            out += phrase.textBytes + [tab] + Array("\(phrase.code)\t\(10 - phrase.position)\n".utf8)
        }
        return (out, skipped)
    }
}
