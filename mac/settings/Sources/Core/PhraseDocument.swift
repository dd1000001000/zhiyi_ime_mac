// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A phrases.ini being edited. The Windows editor writes the whole file again from the phrases it
// read (write_phrases_file), which drops comments and every entry that does not parse. Here the
// file is kept line by line: only the lines of the phrase that is changed or removed are touched,
// comments, lines before the first entry and entries the input method does not take (a code that is
// too long, an empty text) stay as they are. For a file the programs wrote themselves the result is
// byte for byte what the Windows editor writes.
//
// The file is always written as UTF-8 with a BOM, as on Windows, whatever it was read as.

import Foundation

struct PhraseDocument: Sendable {
    private struct Line: Sendable {
        var content: [UInt8]
        var end: [UInt8]
    }

    /// An entry: its "code,place=" line and everything up to the next one.
    private struct Block: Sendable {
        var lines: [Line]
        /// Nil: the input method skips this entry; it is kept as it is.
        var phrase: CustomPhrase?
        /// A phrase the input method does not take only because there are too many before it: it
        /// stays, and takes the place of one that is removed.
        var beyond: CustomPhrase? = nil
    }

    private static let crlf: [UInt8] = [13, 10]

    let encoding: DecodedPhraseFile.Encoding
    /// False: the file cannot be written back without losing something (DecodedPhraseFile).
    let lossless: Bool
    private var preamble: [Line] = []
    private var blocks: [Block] = []

    /// `file`: the bytes of phrases.ini, nil when there is none (a new one gets the head comments).
    init(file: [UInt8]?) {
        guard let file else {
            encoding = .utf8BOM
            lossless = true
            preamble = CustomPhrases.headerLines.map { Line(content: Array($0.utf8), end: Self.crlf) }
            return
        }
        let decoded = CustomPhrases.decode(file)
        encoding = decoded.encoding
        lossless = decoded.lossless
        var open: [Line] = []
        var count = 0
        func close() {
            if open.isEmpty { return }
            var phrase = Self.phrase(of: open)
            var beyond: CustomPhrase?
            if phrase != nil {
                if count < CustomPhrases.maxPhrases { count += 1 } else { (phrase, beyond) = (nil, phrase) }
            }
            blocks.append(Block(lines: open, phrase: phrase, beyond: beyond))
            open = []
        }
        for line in Self.lines(of: decoded.bytes) {
            if CustomPhrases.parseHeader(line.content[...]) != nil {
                close()
                open = [line]
            } else if open.isEmpty {
                preamble.append(line)
            } else {
                open.append(line)
            }
        }
        close()
    }

    private static func lines(of text: [UInt8]) -> [Line] {
        var out: [Line] = []
        var start = 0
        while start < text.count {
            var end = start
            while end < text.count && text[end] != 10 { end += 1 }
            var content = Array(text[start..<end])
            var terminator: [UInt8] = end < text.count ? [10] : []
            if content.last == 13 {
                content.removeLast()
                terminator.insert(13, at: 0)
            }
            out.append(Line(content: content, end: terminator))
            start = end + 1
        }
        return out
    }

    private static func phrase(of lines: [Line]) -> CustomPhrase? {
        guard let header = CustomPhrases.parseHeader(lines[0].content[...]) else { return nil }
        var text = header.rest
        for line in lines.dropFirst() where !CustomPhrases.isComment(line.content[...]) {
            CustomPhrases.append(line: line.content[...], to: &text)
        }
        return CustomPhrases.finished(CustomPhrase(code: header.code, position: header.position, textBytes: text))
    }

    /// The phrases, as the input method reads them.
    var phrases: [CustomPhrase] { blocks.compactMap(\.phrase) }

    /// The phrases of the file past the input method's limit, in the order of the file.
    var beyondLimit: [CustomPhrase] { blocks.compactMap(\.beyond) }

    private func blockIndex(ofPhrase index: Int) -> Int? {
        var seen = -1
        for (at, block) in blocks.enumerated() where block.phrase != nil {
            seen += 1
            if seen == index { return at }
        }
        return nil
    }

    private static func block(of phrase: CustomPhrase) -> Block {
        Block(lines: CustomPhrases.entryLines(phrase).map { Line(content: $0, end: crlf) }, phrase: phrase)
    }

    /// The lines of a block that are not its phrase: comments, and blank lines after its text.
    private static func kept(of block: Block) -> [Line] {
        var last = 0
        for (index, line) in block.lines.enumerated().dropFirst()
        where !CustomPhrases.isComment(line.content[...]) && line.content.contains(where: { $0 != 32 }) {
            last = index
        }
        return block.lines.enumerated().dropFirst().filter {
            CustomPhrases.isComment($0.element.content[...]) || $0.offset > last
        }.map(\.element)
    }

    mutating func append(_ phrase: CustomPhrase) {
        blocks.append(Self.block(of: phrase))
    }

    /// The phrase at `index` of `phrases` becomes `phrase`, in its place in the file.
    mutating func replace(at index: Int, with phrase: CustomPhrase) {
        guard let at = blockIndex(ofPhrase: index) else { return }
        var block = Self.block(of: phrase)
        block.lines += Self.kept(of: blocks[at])
        blocks[at] = block
    }

    mutating func remove(at index: Int) {
        guard let at = blockIndex(ofPhrase: index) else { return }
        let kept = Self.kept(of: blocks[at])
        blocks.remove(at: at)
        if at > 0 { blocks[at - 1].lines += kept } else { preamble += kept }
    }

    /// Every phrase of `phrases`. One pass: removing them one by one would move the kept lines once
    /// for every phrase before them.
    mutating func removeAll() {
        var staying: [Block] = []
        for block in blocks {
            if block.phrase == nil {
                staying.append(block)
            } else if staying.isEmpty {
                preamble += Self.kept(of: block)
            } else {
                staying[staying.count - 1].lines += Self.kept(of: block)
            }
        }
        blocks = staying
    }

    /// The file to write: UTF-8 with a BOM.
    func bytes() -> [UInt8] {
        var out: [UInt8] = [0xEF, 0xBB, 0xBF]
        let all = preamble + blocks.flatMap(\.lines)
        for (index, line) in all.enumerated() {
            out += line.content
            // A last line without a line end gets one when something follows it.
            out += index + 1 < all.count && line.end.last != 10 ? Self.crlf : line.end
        }
        return out
    }
}
