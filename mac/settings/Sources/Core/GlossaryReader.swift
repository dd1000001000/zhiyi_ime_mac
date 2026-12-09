// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Looking a word up in a language pack, for the Learning page's preview: a port of cxxime::Glossary
// (engine/src/glossary.cc; the file layout is described in engine/include/cxxime/glossary.h).
// Tests/PackOracleTests.swift compares it with the engine's own code. The whole file is read, so a
// pack that is replaced or removed meanwhile changes nothing here.

import Foundation

struct GlossSense: Equatable, Sendable {
    var pos: UInt8  // GlossPos
    var text: String

    private static let labels = ["", "n.", "v.", "adj.", "num.", "mw.", "pron.", "adv.", "prep.", "conj.", "part.",
                                 "int.", "onom.", "det."]
    /// "n.", "v.", ...; "" for none (gloss_pos_label).
    var label: String { Int(pos) < Self.labels.count ? Self.labels[Int(pos)] : "" }

    /// The senses as the preview writes them: "n. time · v. ..." (sense_line of
    /// editor_learning_panel.cc).
    static func line(_ senses: [GlossSense]) -> String {
        senses.map { $0.label.isEmpty ? $0.text : $0.label + " " + $0.text }.joined(separator: " · ")
    }
}

struct GlossaryReader: Sendable {
    static let maxSenses = 3
    /// Far above any pack; more is not read.
    static let maxBytes: UInt64 = 1 << 26

    let source: String
    let target: String
    private let bytes: [UInt8]
    private let count: Int
    private let index: Int
    private let blob: Int
    private let blobSize: Int

    /// nil when this is not a pack this program reads (Glossary::open).
    init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= GlossaryHeader.size, bytes.starts(with: Array("ZYGLOSS\0".utf8)),
              UInt16(bytes[8]) | UInt16(bytes[9]) << 8 == GlossaryCatalog.formatVersion else { return nil }
        func u32(_ at: Int) -> UInt64 { (0..<4).reduce(0) { $0 | UInt64(bytes[at + $1]) << (8 * $1) } }
        func code(_ at: Int) -> String { String(decoding: bytes[at..<at + 8].prefix { $0 != 0 }, as: UTF8.self) }
        let count = u32(32), index = u32(72), blob = u32(76), blobSize = u32(80)
        guard index >= UInt64(GlossaryHeader.size), index + count * 8 <= UInt64(bytes.count),
              blob + blobSize <= UInt64(bytes.count) else { return nil }
        self.bytes = bytes
        source = code(16)
        target = code(24)
        self.count = Int(count)
        self.index = Int(index)
        self.blob = Int(blob)
        self.blobSize = Int(blobSize)
    }

    init?(contentsOf url: URL) {
        guard let size = PackFiles.size(of: url), size <= Self.maxBytes,
              let data = try? Data(contentsOf: url) else { return nil }
        self.init(data)
    }

    private func offset(_ at: Int) -> Int {
        (0..<4).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) }
    }

    /// From `start` to the next NUL inside the blob; nil without one.
    private func string(at start: Int) -> ArraySlice<UInt8>? {
        let rest = bytes[(blob + start)..<(blob + blobSize)]
        guard let end = rest.firstIndex(of: 0) else { return nil }
        return rest[rest.startIndex..<end]
    }

    private func key(_ entry: Int) -> ArraySlice<UInt8> {
        let start = offset(index + entry * 8)
        return start < blobSize ? string(at: start) ?? [] : []
    }

    private func senses(_ entry: Int) -> (senses: [GlossSense], primary: Bool) {
        var result: [GlossSense] = []
        var at = offset(index + entry * 8 + 4)
        guard at < blobSize else { return (result, false) }
        let primary = bytes[blob + at] & 1 != 0
        at += 1
        while at < blobSize && result.count < Self.maxSenses {
            let pos = bytes[blob + at]
            at += 1
            guard pos != 0xFF, at < blobSize, let text = string(at: at) else { break }
            result.append(GlossSense(pos: pos <= 13 ? pos : 0, text: String(decoding: text, as: UTF8.self)))
            at += text.count + 1
        }
        return (result, primary)
    }

    /// The first entry whose key is not less than `wanted`, by bytes.
    private func lowerBound(_ wanted: [UInt8]) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = low + (high - low) / 2
            if key(middle).lexicographicallyPrecedes(wanted) { low = middle + 1 } else { high = middle }
        }
        return low
    }

    private func entry(_ wanted: [UInt8]) -> Int? {
        let at = lowerBound(wanted)
        return at < count && key(at).elementsEqual(wanted) ? at : nil
    }

    /// Chinese: `syllables` ("xian:zai") picks the reading; without them, or for a reading the pack
    /// does not have, the text's most common one. Otherwise the word in any ASCII case.
    func lookup(_ text: String, syllables: String = "") -> [GlossSense] {
        guard !text.utf8.isEmpty, count > 0 else { return [] }
        if source != "zh" {
            let word = text.utf8.map { $0 >= 0x41 && $0 <= 0x5A ? $0 + 0x20 : $0 }
            return entry(word).map { senses($0).senses } ?? []
        }
        let prefix = Array(text.utf8) + [0x09]
        if !syllables.utf8.isEmpty, let at = entry(prefix + Array(syllables.utf8)) { return senses(at).senses }
        var first: [GlossSense] = []
        var at = lowerBound(prefix)
        while at < count, key(at).starts(with: prefix) {
            let found = senses(at)
            if found.primary { return found.senses }
            if first.isEmpty { first = found.senses }
            at += 1
        }
        return first
    }
}
