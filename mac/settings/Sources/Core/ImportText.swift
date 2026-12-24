// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The text of a file made by another program (a quick phrase file, a list of my words), ported from
// engine/src/import_text.cc decode_import_text and engine/src/table_source.cc decode_cjk_text: UTF-8
// with or without a BOM, UTF-16 with or without one, GB18030 (which contains GBK) or Big5. A file in
// none of them is read line by line and a line that cannot be read becomes U+FFFD, so one damaged
// line does not cost the file. The settings program links no C++; Tests/PhraseOracleTests.swift
// compares this with the C++ on the same bytes. A change there must be made here too.

import Foundation

/// The bytes of a file as UTF-8, and what they were.
struct DecodedText: Equatable, Sendable {
    enum Encoding: Equatable, Sendable {
        case utf8, utf8BOM, utf16LE, utf16BE, gb18030, big5

        /// Told by which reading gives more common characters, not by what the bytes are.
        var isGuess: Bool { self == .gb18030 || self == .big5 }
    }

    var bytes: [UInt8]
    var encoding: Encoding
    /// False: something in the file could not be read (it became U+FFFD, or a last odd byte was
    /// dropped), so writing `bytes` back would lose it.
    var lossless: Bool
}

enum ImportText {
    /// What a line that cannot be read becomes (kUnreadableText).
    static let unreadable: [UInt8] = [0xEF, 0xBF, 0xBD]
    /// UTF-8 with a smaller share of broken lines stays UTF-8 (decode_cjk_text's own default).
    static let utf8BadRatio = 0.01

    private static let lf = UInt8(ascii: "\n")
    private static let cr = UInt8(ascii: "\r")

    static func decode(_ bytes: [UInt8]) -> DecodedText {
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        var out = decodeBytes(bytes.starts(with: bom) ? Array(bytes.dropFirst(3)) : bytes)
        if bytes.starts(with: bom) && out.encoding == .utf8 { out.encoding = .utf8BOM }
        // Old Mac files end their lines with CR alone.
        if !out.bytes.contains(lf) { out.bytes = out.bytes.map { $0 == cr ? lf : $0 } }
        return out
    }

    static func isUTF8(_ bytes: some Collection<UInt8>) -> Bool {
        String(decoding: bytes, as: UTF8.self).utf8.elementsEqual(bytes)
    }

    private static func utf16(_ bytes: ArraySlice<UInt8>, bigEndian: Bool) -> DecodedText {
        var units: [UInt16] = []
        units.reserveCapacity(bytes.count / 2)
        var i = bytes.startIndex
        while i + 1 < bytes.endIndex {
            let first = UInt16(bytes[i]), second = UInt16(bytes[i + 1])
            units.append(bigEndian ? first << 8 | second : first | second << 8)
            i += 2
        }
        let text = String(decoding: units, as: UTF16.self)
        return DecodedText(bytes: Array(text.utf8), encoding: bigEndian ? .utf16BE : .utf16LE,
                           lossless: bytes.count % 2 == 0 && text.utf16.elementsEqual(units))
    }

    private static func decodeBytes(_ bytes: [UInt8]) -> DecodedText {
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            let rest = Array(bytes.dropFirst(3))
            return DecodedText(bytes: rest, encoding: .utf8BOM, lossless: isUTF8(rest))
        }
        if bytes.starts(with: [0xFF, 0xFE]) { return utf16(bytes[2...], bigEndian: false) }
        if bytes.starts(with: [0xFE, 0xFF]) { return utf16(bytes[2...], bigEndian: true) }
        // UTF-16 without a BOM: ASCII text has every other byte zero. A Chinese character can have
        // a zero byte too, so one side only needs far more zeros than the other.
        if bytes.count >= 4 {
            var oddZero = 0, evenZero = 0
            let sample = min(bytes.count & ~1, 4096)
            for i in stride(from: 0, to: sample, by: 2) {
                if bytes[i] == 0 { evenZero += 1 }
                if bytes[i + 1] == 0 { oddZero += 1 }
            }
            let pairs = sample / 2
            if oddZero * 4 > pairs && evenZero * 8 < oddZero { return utf16(bytes[...], bigEndian: false) }
            if evenZero * 4 > pairs && oddZero * 8 < evenZero { return utf16(bytes[...], bigEndian: true) }
        }
        if isUTF8(bytes) { return DecodedText(bytes: bytes, encoding: .utf8, lossless: true) }
        // UTF-8 with a few broken lines stays UTF-8. Else the reading with more common characters
        // (a wrong one gives rare ones), then the one with fewer unreadable lines, then the first.
        let utf8 = readLines(bytes) { isUTF8($0) ? Array($0) : nil }
        var chosen = (encoding: DecodedText.Encoding.utf8, reading: utf8)
        if Double(utf8.failed) >= Double(utf8.lines) * utf8BadRatio {
            let others: [(DecodedText.Encoding, Reading)] = [
                (.gb18030, readLines(bytes) { system($0, .GB_18030_2000) }),
                (.big5, readLines(bytes) { line in system(line, .dosChineseTrad).flatMap { hasPrivateUse($0) ? nil : $0 } }),
            ]
            for (encoding, reading) in others
            where reading.common > chosen.reading.common
                || (reading.common == chosen.reading.common && reading.failed < chosen.reading.failed) {
                chosen = (encoding, reading)
            }
        }
        return DecodedText(bytes: chosen.reading.text, encoding: chosen.encoding, lossless: chosen.reading.failed == 0)
    }

    /// One encoding's reading of the whole file (read_code_page).
    private struct Reading {
        var text: [UInt8] = []
        /// Characters in the lists of common ones.
        var common = 0
        /// Lines it could not read.
        var failed = 0
        /// Lines that are not empty.
        var lines = 0
    }

    private static func readLines(_ bytes: [UInt8], _ decode: (ArraySlice<UInt8>) -> [UInt8]?) -> Reading {
        var reading = Reading()
        let lineEnd = bytes.contains(lf) ? lf : cr
        for (index, line) in bytes.split(separator: lineEnd, omittingEmptySubsequences: false).enumerated() {
            if index > 0 { reading.text.append(lf) }
            if line.isEmpty { continue }
            reading.lines += 1
            if let text = decode(line), !text.isEmpty {
                for scalar in String(decoding: text, as: UTF8.self).unicodeScalars
                where scalar.value < 0x10000 && CommonCharacters.isCommon[Int(scalar.value)] {
                    reading.common += 1
                }
                reading.text += text
            } else {
                reading.text += unreadable
                reading.failed += 1
            }
        }
        return reading
    }

    /// Code page 950 reads the Hong Kong characters of Big5-HKSCS as private-use ones, which would
    /// show as blanks.
    private static func hasPrivateUse(_ text: [UInt8]) -> Bool {
        String(decoding: text, as: UTF8.self).unicodeScalars.contains { $0.value >= 0xE000 && $0.value <= 0xF8FF }
    }

    /// The line as CoreFoundation decodes it, nil when a byte cannot be read (decode_encoding of
    /// platform/macos/unicode.cc).
    private static func system(_ line: ArraySlice<UInt8>, _ encoding: CFStringEncodings) -> [UInt8]? {
        let string = line.withUnsafeBufferPointer {
            CFStringCreateWithBytes(kCFAllocatorDefault, $0.baseAddress, $0.count, CFStringEncoding(encoding.rawValue), false)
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
}
