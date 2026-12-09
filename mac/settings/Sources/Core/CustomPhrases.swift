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
    /// Lowercase letters.
    var code: String
    /// 1 ... CustomPhrases.maxPosition.
    var position: Int
    /// UTF-8, lines joined by "\n"; "#" first: filled with the date and time.
    var textBytes: [UInt8]

    var text: String { String(decoding: textBytes, as: UTF8.self) }

    init(code: String, position: Int, textBytes: [UInt8]) {
        self.code = code
        self.position = position
        self.textBytes = textBytes
    }

    init(code: String, position: Int, text: String) {
        self.init(code: code, position: position, textBytes: Array(text.utf8))
    }
}

/// The bytes of a phrase file as UTF-8, and what they were.
struct DecodedPhraseFile: Equatable, Sendable {
    enum Encoding: Equatable, Sendable { case utf8, utf8BOM, utf16LE, gbk }

    var bytes: [UInt8]
    var encoding: Encoding
    /// False: something in the file stands for no character in its encoding (it became "?" or
    /// U+FFFD, or the bytes are not valid UTF-8), so writing `bytes` back would lose it.
    var lossless: Bool
}

enum CustomPhrases {
    static let maxPosition = 9
    static let maxPhrases = 100_000
    static let maxPhraseBytes = 30_000 * 3
    static let maxCodeBytes = 32

    private static let lf = UInt8(ascii: "\n")
    private static let cr = UInt8(ascii: "\r")
    private static let space = UInt8(ascii: " ")
    private static let tab = UInt8(ascii: "\t")

    // MARK: Encodings

    /// UTF-8 (with or without a BOM), UTF-16LE with its BOM (as Sogou writes it), else GBK
    /// (decode_phrase_file).
    static func decode(_ bytes: [UInt8]) -> DecodedPhraseFile {
        if bytes.count >= 2, bytes[0] == 0xFF, bytes[1] == 0xFE {
            var units: [UInt16] = []
            units.reserveCapacity((bytes.count - 2) / 2)
            var i = 2
            while i + 1 < bytes.count {
                units.append(UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8)
                i += 2
            }
            let text = String(decoding: units, as: UTF16.self)
            return DecodedPhraseFile(bytes: Array(text.utf8), encoding: .utf16LE,
                                     lossless: bytes.count % 2 == 0 && text.utf16.elementsEqual(units))
        }
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
            let rest = Array(bytes.dropFirst(3))
            return DecodedPhraseFile(bytes: rest, encoding: .utf8BOM, lossless: isUTF8(rest))
        }
        if isUTF8(bytes) { return DecodedPhraseFile(bytes: bytes, encoding: .utf8, lossless: true) }
        let (text, complete) = decodeGBK(bytes)
        return DecodedPhraseFile(bytes: text, encoding: .gbk, lossless: complete)
    }

    static func isUTF8(_ bytes: [UInt8]) -> Bool {
        String(decoding: bytes, as: UTF8.self).utf8.elementsEqual(bytes)
    }

    // Code page 936 as platform/macos/unicode.cc decodes it (decode_gbk): what CoreFoundation
    // decodes, plus the euro sign (the byte 0x80) and the user-defined areas; a pair that stands
    // for no character, or a stray byte, becomes one "?" (then `complete` is false).

    private static func isGBKLead(_ byte: UInt8) -> Bool { byte >= 0x81 && byte <= 0xFE }
    private static func isGBKTrail(_ byte: UInt8) -> Bool { byte >= 0x40 && byte <= 0xFE && byte != 0x7F }

    private static func userDefined(_ lead: UInt8, _ trail: UInt8) -> UInt32 {
        let l = UInt32(lead), t = UInt32(trail)
        if t >= 0xA1 && t <= 0xFE {
            if l >= 0xAA && l <= 0xAF { return 0xE000 + (l - 0xAA) * 94 + (t - 0xA1) }
            if l >= 0xF8 && l <= 0xFE { return 0xE234 + (l - 0xF8) * 94 + (t - 0xA1) }
        }
        if l >= 0xA1 && l <= 0xA7 && t >= 0x40 && t <= 0xA0 && t != 0x7F {
            return 0xE4C6 + (l - 0xA1) * 96 + (t - 0x40) - (t > 0x7F ? 1 : 0)
        }
        return 0
    }

    private static func systemGBK(_ run: ArraySlice<UInt8>) -> [UInt8]? {
        if run.isEmpty { return [] }
        let encoding = CFStringEncoding(CFStringEncodings.dosChineseSimplif.rawValue)
        let string = run.withUnsafeBufferPointer {
            CFStringCreateWithBytes(kCFAllocatorDefault, $0.baseAddress, $0.count, encoding, false)
        }
        guard let string else { return nil }
        let all = CFRange(location: 0, length: CFStringGetLength(string))
        let utf8 = CFStringBuiltInEncodings.UTF8.rawValue
        var needed: CFIndex = 0
        CFStringGetBytes(string, all, utf8, 0, false, nil, 0, &needed)
        var out = [UInt8](repeating: 0, count: needed)
        let converted = out.withUnsafeMutableBufferPointer {
            CFStringGetBytes(string, all, utf8, 0, false, $0.baseAddress, needed, nil)
        }
        return converted == all.length ? out : nil
    }

    private static func appendGBKRun(_ run: ArraySlice<UInt8>, to out: inout [UInt8], complete: inout Bool) {
        if let part = systemGBK(run) {
            out += part
            return
        }
        var i = run.startIndex
        while i < run.endIndex {
            let lead = run[i]
            let pair = isGBKLead(lead) && i + 1 < run.endIndex && isGBKTrail(run[i + 1])
            let length = pair ? 2 : 1
            if lead < 0x80 {
                out.append(lead)
            } else if let part = systemGBK(run[i..<(i + length)]) {
                out += part
            } else {
                out.append(UInt8(ascii: "?"))
                complete = false
            }
            i += length
        }
    }

    static func decodeGBK(_ bytes: [UInt8]) -> (utf8: [UInt8], complete: Bool) {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count * 3 / 2)
        var complete = true
        var run = 0  // where the stretch left for CoreFoundation begins
        var i = 0
        while i < bytes.count {
            let lead = bytes[i]
            let trail: UInt8 = i + 1 < bytes.count ? bytes[i + 1] : 0
            let pair = isGBKLead(lead) && isGBKTrail(trail)
            let length = pair ? 2 : 1
            let own: UInt32 = lead == 0x80 ? 0x20AC : pair ? userDefined(lead, trail) : 0
            if own != 0, let scalar = Unicode.Scalar(own) {
                appendGBKRun(bytes[run..<i], to: &out, complete: &complete)
                out += Array(String(Character(scalar)).utf8)
                run = i + length
            }
            i += length
        }
        appendGBKRun(bytes[run...], to: &out, complete: &complete)
        return (out, complete)
    }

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

    /// "code,place=rest": the code (lowercase), the place and the rest; nil for any other line.
    static func parseHeader(_ line: ArraySlice<UInt8>) -> (code: String, position: Int, rest: [UInt8])? {
        var i = line.startIndex
        while i < line.endIndex && isLetter(line[i]) { i += 1 }
        if i == line.startIndex || i >= line.endIndex || line[i] != UInt8(ascii: ",") { return nil }
        var j = i + 1
        var number = 0
        while j < line.endIndex && isDigit(line[j]) {
            number = min(number * 10 + Int(line[j] - UInt8(ascii: "0")), 1000)
            j += 1
        }
        if j == i + 1 || j >= line.endIndex || line[j] != UInt8(ascii: "=") { return nil }
        return (lowerASCII(line[line.startIndex..<i]), min(max(number, 1), maxPosition), Array(line[(j + 1)...]))
    }

    static func isComment(_ line: ArraySlice<UInt8>) -> Bool { line.first == UInt8(ascii: ";") }

    static func isValidCode(_ code: String) -> Bool {
        let bytes = code.utf8
        return !bytes.isEmpty && bytes.count <= maxCodeBytes
            && bytes.allSatisfy { $0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "z") }
    }

    /// The phrase as it is kept (trailing line breaks and spaces dropped), nil when it is not one
    /// (finish_phrase without the limit of the count).
    static func finished(_ phrase: CustomPhrase) -> CustomPhrase? {
        var phrase = phrase
        while let last = phrase.textBytes.last, last == lf || last == space { phrase.textBytes.removeLast() }
        if phrase.textBytes.isEmpty || phrase.textBytes.count > maxPhraseBytes || !isValidCode(phrase.code) { return nil }
        return phrase
    }

    private static func finish(_ phrase: CustomPhrase, into out: inout [CustomPhrase]) {
        if out.count < maxPhrases, let phrase = finished(phrase) { out.append(phrase) }
    }

    /// A further line of a phrase written on several: after "code,place=" or the lines before it.
    static func append(line: ArraySlice<UInt8>, to text: inout [UInt8]) {
        if !text.isEmpty || !line.isEmpty {
            if !text.isEmpty { text.append(lf) }
            text += line
        }
    }

    /// Sogou's phrases.ini, decoded or not; entries that do not parse are skipped
    /// (parse_custom_phrases).
    static func parse(_ bytes: [UInt8]) -> [CustomPhrase] {
        var out: [CustomPhrase] = []
        var open: CustomPhrase?
        for line in splitLines(decode(bytes).bytes) {
            if isComment(line) { continue }
            if let header = parseHeader(line) {
                if let phrase = open { finish(phrase, into: &out) }
                open = CustomPhrase(code: header.code, position: header.position, textBytes: header.rest)
                continue
            }
            if open == nil { continue }  // before any entry
            append(line: line, to: &open!.textBytes)
        }
        if let phrase = open { finish(phrase, into: &out) }
        return out
    }

    /// strtol(..., 10) held to 32 bits, as on Windows.
    private static func weight(_ bytes: ArraySlice<UInt8>) -> Int {
        var i = bytes.startIndex
        while i < bytes.endIndex && (bytes[i] == space || (bytes[i] >= 9 && bytes[i] <= 13)) { i += 1 }
        var negative = false
        if i < bytes.endIndex && (bytes[i] == UInt8(ascii: "+") || bytes[i] == UInt8(ascii: "-")) {
            negative = bytes[i] == UInt8(ascii: "-")
            i += 1
        }
        var value = 0
        while i < bytes.endIndex && isDigit(bytes[i]) {
            value = min(value * 10 + Int(bytes[i] - UInt8(ascii: "0")), Int(Int32.max) + 1)
            i += 1
        }
        return negative ? -value : min(value, Int(Int32.max))
    }

    /// Rime's custom_phrase.txt (text<Tab>code<Tab>weight): each code's phrases placed 1, 2, ... by
    /// weight, highest first (parse_rime_custom_phrases).
    static func parseRime(_ bytes: [UInt8]) -> [CustomPhrase] {
        var codes: [String] = []
        var rows: [String: [(weight: Int, order: Int, text: [UInt8])]] = [:]
        var order = 0
        for line in splitLines(decode(bytes).bytes) {
            if line.isEmpty || line.first == UInt8(ascii: "#") { continue }
            guard let first = line.firstIndex(of: tab), first != line.startIndex else { continue }
            let second = line[(first + 1)...].firstIndex(of: tab)
            let field = line[(first + 1)..<(second ?? line.endIndex)].filter { $0 != space }
            let code = lowerASCII(field)
            // The bytes, not the String: a byte that is no UTF-8 must not pass as one that is.
            if !isValidCode(code) { continue }
            let value = second.map { weight(line[($0 + 1)...]) } ?? 0
            if rows[code] == nil { codes.append(code) }
            order += 1
            rows[code, default: []].append((value, order, Array(line[line.startIndex..<first])))
        }
        var out: [CustomPhrase] = []
        for code in codes {
            let list = rows[code]!.sorted { $0.weight != $1.weight ? $0.weight > $1.weight : $0.order < $1.order }
            for (index, row) in list.enumerated() {
                finish(CustomPhrase(code: code, position: min(index + 1, maxPosition), textBytes: row.text), into: &out)
            }
        }
        return out
    }

    /// What a file to import is (parse_any_phrase_file of editor_phrase_panel.cc): Rime's when that
    /// reading finds more phrases, else Sogou's.
    static func parseAny(_ bytes: [UInt8]) -> [CustomPhrase] {
        let sogou = parse(bytes)
        let rime = parseRime(bytes)
        return rime.count > sogou.count ? rime : sogou
    }

    // MARK: Writing

    /// The two comment lines at the head of a phrases.ini the programs write.
    static let headerLines = [
        "; 知意输入法快捷短语，格式同搜狗输入法：编码,位置=短语",
        "; 位置 1-9；短语写在多行时，等号后换行；# 开头的短语填入日期时间，如 #$year年$month月$day日",
    ]

    /// A text of several lines whose first line cannot stand on a line of its own: it would be read
    /// as a comment or as the next entry.
    static func firstLineNeedsHead(_ textBytes: [UInt8]) -> Bool {
        guard let end = textBytes.firstIndex(of: lf), end > textBytes.startIndex else { return false }
        let first = textBytes[..<end]
        return isComment(first) || parseHeader(first.last == cr ? first.dropLast() : first) != nil
    }

    /// The lines of one entry, without line ends: "code,place=text", or for a phrase of several
    /// lines "code,place=" and the lines below it. When a first line could not stand on its own
    /// (it would be read as a comment or as the next entry) it stays after the "=", which the
    /// parser reads the same way; serialize_custom_phrases has no such case and would lose it.
    static func entryLines(_ phrase: CustomPhrase) -> [[UInt8]] {
        let head = Array("\(phrase.code),\(phrase.position)=".utf8)
        let lines = phrase.textBytes.split(separator: lf, maxSplits: .max, omittingEmptySubsequences: false).map(Array.init)
        if lines.count <= 1 { return [head + phrase.textBytes] }
        if firstLineNeedsHead(phrase.textBytes) { return [head + lines[0]] + lines.dropFirst() }
        return [head] + lines
    }

    /// phrases.ini text (UTF-8, CRLF), the entries in order (serialize_custom_phrases).
    static func serialize(_ phrases: [CustomPhrase]) -> [UInt8] {
        var out: [UInt8] = []
        for line in headerLines { out += Array(line.utf8) + [cr, lf] }
        for phrase in phrases {
            for line in entryLines(phrase) { out += line + [cr, lf] }
        }
        return out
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
    /// Rime has no multi-line phrases nor date variables: those are left out and counted.
    static func serializeRime(_ phrases: [CustomPhrase]) -> (bytes: [UInt8], skipped: Int) {
        var out = Array(("# Rime table\n# coding: utf-8\n#@/db_name\tcustom_phrase.txt\n#@/db_type\ttabledb\n#\n"
                         + "# 知意输入法导出的快捷短语：短语<Tab>编码<Tab>权重\n").utf8)
        var skipped = 0
        for phrase in phrases {
            if phrase.textBytes.contains(lf) || phrase.textBytes.contains(tab) || phrase.textBytes.first == UInt8(ascii: "#") {
                skipped += 1
                continue
            }
            out += phrase.textBytes + [tab] + Array("\(phrase.code)\t\(10 - phrase.position)\n".utf8)
        }
        return (out, skipped)
    }
}
