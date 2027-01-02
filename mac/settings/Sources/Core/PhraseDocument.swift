// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A phrases.ini being edited. The Windows editor writes the whole file again from the phrases it
// read (write_phrases_file), which drops comments and every entry that does not parse. Here the
// file is kept line by line: only the lines of the phrase that is changed or removed are touched,
// comments, lines before the first entry and entries the input method does not take (a code that is
// too long, an empty text) stay as they are. For a file the programs wrote themselves the result is
// byte for byte what the Windows editor writes, but for CustomPhrases.escapeLine (Windows 1.9.3),
// which stays once it is there. A phrase that needs it brings it: it goes below the comments at the
// head of the file, and a line of another phrase that begins with "\" gets one more, so that every
// phrase reads as before.
//
// A phrase template (Windows 1.9.6) is a line of its own, a comment to other programs. One that cannot be
// read stays as it is.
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

    let encoding: DecodedText.Encoding
    /// False: the file cannot be written back without losing something (DecodedText).
    let lossless: Bool
    private var preamble: [Line] = []
    private var blocks: [Block] = []
    /// The heading is in the file: a template below it is read (CustomPhrases.templateRecord).
    private var native = false

    /// `file`: the bytes of phrases.ini, nil when there is none (a new one gets the head comments).
    init(file: [UInt8]?) {
        guard let file else {
            encoding = .utf8BOM
            lossless = true
            native = true
            preamble = CustomPhrases.headerLines.map { Line(content: Array($0.utf8), end: Self.crlf) }
            return
        }
        let decoded = ImportText.decode(file)
        encoding = decoded.encoding
        lossless = decoded.lossless
        var open: [Line] = []
        var entry: CustomPhrases.OpenEntry?
        var ended = false  // a line that cannot be read ended the entry
        var escaped = false
        var count = 0
        var template: CustomPhrase?
        func close() {
            if open.isEmpty { return }
            var phrase = template ?? entry.flatMap { CustomPhrases.finished($0.phrase) }
            var beyond: CustomPhrase?
            if phrase != nil {
                if count < CustomPhrases.maxPhrases { count += 1 } else { (phrase, beyond) = (nil, phrase) }
            }
            blocks.append(Block(lines: open, phrase: phrase, beyond: beyond))
            open = []
        }
        for line in Self.lines(of: decoded.bytes) {
            let content = line.content[...]
            escaped = escaped || CustomPhrases.isEscapeLine(content)
            native = native || CustomPhrases.isHeading(content)
            if native && CustomPhrases.isTemplateRecord(content) {
                close()
                open = [line]
                (entry, template) = (nil, nil)
                if case let .phrase(read) = CustomPhrases.parseTemplate(content) { template = read }
            } else if let header = CustomPhrases.parseHeader(content) {
                close()
                open = [line]
                template = nil
                entry = CustomPhrases.OpenEntry(header)
                ended = false
            } else if open.isEmpty {
                preamble.append(line)
            } else {
                open.append(line)
                if CustomPhrases.isComment(content) { continue }
                ended = ended || line.content == ImportText.unreadable
                if !ended { entry?.add(content, escaped: escaped) }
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

    private mutating func block(of phrase: CustomPhrase) -> Block {
        let entry = CustomPhrases.entryLines(phrase)
        if entry.escaped { ensureEscapeLine() }
        return Block(lines: entry.lines.map { Line(content: $0, end: Self.crlf) }, phrase: phrase)
    }

    /// escapeLine above every entry; the lines that were read without it get what keeps them.
    private mutating func ensureEscapeLine() {
        if preamble.contains(where: { CustomPhrases.isEscapeLine($0.content[...]) }) { return }
        let place = preamble.firstIndex { !CustomPhrases.isComment($0.content[...]) } ?? preamble.count
        if place > 0 && preamble[place - 1].end.last != 10 { preamble[place - 1].end = Self.crlf }
        preamble.insert(Line(content: Array(CustomPhrases.escapeLine.utf8), end: Self.crlf), at: place)
        for at in blocks.indices {
            for index in blocks[at].lines.indices.dropFirst() {
                let content = blocks[at].lines[index].content
                if CustomPhrases.isEscapeLine(content[...]) { return }  // in force from here on already
                if content.first == UInt8(ascii: "\\") { blocks[at].lines[index].content.insert(UInt8(ascii: "\\"), at: 0) }
            }
        }
    }

    /// The lines of a block that are not its phrase: comments, empty lines after its text, and what
    /// stands from a line that cannot be read on.
    private static func kept(of block: Block) -> [Line] {
        let lines = Array(block.lines.dropFirst())
        // Below a template nothing is read up to the next entry; moved below a phrase it would be of that.
        if block.phrase?.isTemplate == true {
            return lines.filter { $0.content.isEmpty || CustomPhrases.isComment($0.content[...]) }
        }
        let end = lines.firstIndex { $0.content == ImportText.unreadable } ?? lines.count
        let last = lines[..<end].lastIndex { !$0.content.isEmpty && !CustomPhrases.isComment($0.content[...]) } ?? -1
        return lines.enumerated().filter { $0.offset > last || CustomPhrases.isComment($0.element.content[...]) }.map(\.element)
    }

    mutating func append(_ phrase: CustomPhrase) {
        if phrase.isTemplate && !native {
            // Another program's file: from the heading on it may hold templates.
            let place = preamble.firstIndex { !CustomPhrases.isComment($0.content[...]) } ?? preamble.count
            if place > 0 && preamble[place - 1].end.last != 10 { preamble[place - 1].end = Self.crlf }
            preamble.insert(Line(content: Array(CustomPhrases.headerLines[0].utf8), end: Self.crlf), at: place)
            native = true
        }
        let added = block(of: phrase)
        blocks.append(added)
    }

    /// The phrase at `index` of `phrases` becomes `phrase`, in its place in the file.
    mutating func replace(at index: Int, with phrase: CustomPhrase) {
        guard let at = blockIndex(ofPhrase: index) else { return }
        var changed = block(of: phrase)
        changed.lines += Self.kept(of: blocks[at])
        blocks[at] = changed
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
