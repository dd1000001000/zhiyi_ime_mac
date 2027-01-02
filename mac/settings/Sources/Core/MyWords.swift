// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The My words (我的词表) requests of the word list channel: their types, limits and JSON, as
// ipc/src/word_list_control.cc (the interop tests compare it with the C++ codec).
//
//   {"operation":"preview_words"|"add_words","text":T[,"more":true]}
//        more (add_words): another box of the same file follows; the words are kept, and typed
//        only after the next "list" (Windows 1.9.3)
//   {"operation":"query_words","query":Q,"offset":N,"limit":N}
//   {"operation":"set_reading","word":W,"pinyin":P}
//   {"operation":"remove_words","words":[W]}
//   W = {"language","text"[,"syllables"][,"wubi"][,"guessed":true]}
//
// The input method closes the connection on a request its decoder refuses (valid_request), so the
// same rules are checked here before anything is sent.

import Foundation

/// A word of My words (word_list_control.h MyWordInfo).
struct MyWord: Equatable, Sendable {
    var language: String = ""    // zh / en
    var text: String = ""
    var syllables: String = ""   // zh: "a li"; empty when typed with Wubi only
    var wubi: String = ""        // zh
    var guessed = false          // zh: the reading was worked out
}

/// A line of the Add words box, as the input method read it (MyWordLineInfo).
struct MyWordLine: Equatable, Sendable {
    var line = 0                 // 1-based
    var text: String = ""
    var language: String = ""    // zh / en
    var status: String = ""      // added / existing / in_list / repeated / invalid
    var problem: String = ""     // invalid: why
    var syllables: String = ""
    var wubi: String = ""
    var guessed = false
    var pinyinKnown = false
    var wubiKnown = false
    var code: String = ""        // en: the letters typed for it

    /// It can be typed already (lists_view_model.cc "known").
    var known: Bool { pinyinKnown || status == "in_list" || status == "existing" }
}

/// A page of My words.
struct MyWordsPage: Equatable, Sendable {
    var words: [MyWord]
    var total: Int
}

enum MyWordOps {
    /// word_list.h kMaxMyWordLines, kMaxMyWordTextBytes.
    static let maxLines = 100
    static let maxTextBytes = 32 * 1024
    /// word_list_control.cc kMaxWordBytes (a word, a reading, a search), and the Wubi code.
    static let maxWordBytes = 256
    static let maxWubiBytes = 16
    /// word_list_control.h kMaxMyWordsPage.
    static let maxPage = 200
    /// editor_my_words.cc kEditPageSize.
    static let pageSize = 100

    // word_list_control.h.
    static let errorTooManyLines = 0x2000_000A
    static let errorReading = 0x2000_000B
    static let errorReadingKnown = 0x2000_000C

    /// The box's text as the input method takes it: LF line ends (it splits at LF only; a pasted
    /// CR, or a line separator of a Mac text view, would join two lines into one).
    static func boxText(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var afterCR = false
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\r": out.append("\n")
            case "\n": if !afterCR { out.append("\n") }
            case "\u{85}", "\u{2028}", "\u{2029}": out.append("\n")
            default: out.append(scalar)
            }
            afterCR = scalar == "\r"
        }
        return String(out)
    }

    /// Lines that are words (not empty, not a # comment), as parse_my_words counts them: what the
    /// limit of 100 counts. `text` is `boxText`.
    static func wordLineCount(_ text: String) -> Int {
        text.utf8.split(separator: 0x0a).reduce(0) { count, line in
            var rest = Array(line)[...]
            while true {
                if let first = rest.first, first == 0x20 || first == 0x09 || first == 0x0d {
                    rest = rest.dropFirst()
                } else if rest.starts(with: [0xe3, 0x80, 0x80]) {  // the ideographic space
                    rest = rest.dropFirst(3)
                } else {
                    break
                }
            }
            return rest.isEmpty || rest.first == UInt8(ascii: "#") ? count : count + 1
        }
    }

    /// valid_word.
    static func valid(_ word: MyWord) -> Bool {
        !word.text.isEmpty && word.text.utf8.count <= maxWordBytes && word.syllables.utf8.count <= maxWordBytes
            && word.wubi.utf8.count <= maxWubiBytes && (word.language == "zh" || word.language == "en")
    }

    /// word_json.
    static func json(_ word: MyWord) -> JSONValue {
        var object: [String: JSONValue] = ["language": .string(word.language), "text": .string(word.text)]
        if !word.syllables.isEmpty { object["syllables"] = .string(word.syllables) }
        if !word.wubi.isEmpty { object["wubi"] = .string(word.wubi) }
        if word.guessed { object["guessed"] = .bool(true) }
        return .object(object)
    }

    // MARK: Decoding (parse_word, parse_line: a missing member takes its default, one of another
    // type is refused)

    private struct Members {
        let object: [String: JSONValue]

        init(_ value: JSONValue, _ what: String) throws {
            guard let members = value.objectValue else { throw SettingsError.malformedReply("\(what) is not an object") }
            object = members
        }

        func text(_ key: String) throws -> String {
            guard let value = object[key] else { return "" }
            guard let text = value.stringValue else { throw SettingsError.malformedReply("\"\(key)\" is not text") }
            return text
        }

        func flag(_ key: String) throws -> Bool {
            guard let value = object[key] else { return false }
            guard let flag = value.boolValue else { throw SettingsError.malformedReply("\"\(key)\" is not a boolean") }
            return flag
        }

        func count(_ key: String) throws -> Int {
            guard let value = object[key] else { return 0 }
            guard let number = value.intValue, number >= 0 else { throw SettingsError.malformedReply("\"\(key)\" is not a count") }
            return number
        }
    }

    static func word(_ value: JSONValue) throws -> MyWord {
        let m = try Members(value, "a word")
        return MyWord(language: try m.text("language"), text: try m.text("text"), syllables: try m.text("syllables"),
                      wubi: try m.text("wubi"), guessed: try m.flag("guessed"))
    }

    static func line(_ value: JSONValue) throws -> MyWordLine {
        let m = try Members(value, "a line")
        return MyWordLine(line: try m.count("line"), text: try m.text("text"), language: try m.text("language"),
                          status: try m.text("status"), problem: try m.text("problem"), syllables: try m.text("syllables"),
                          wubi: try m.text("wubi"), guessed: try m.flag("guessed"), pinyinKnown: try m.flag("pinyin_known"),
                          wubiKnown: try m.flag("wubi_known"), code: try m.text("code"))
    }

    /// The array `key` of an answer (left out when empty).
    static func array(_ result: JSONValue, _ key: String) throws -> [JSONValue] {
        guard let value = result.value(at: [key]) else { return [] }
        guard let items = value.arrayValue else { throw SettingsError.malformedReply("\"\(key)\" is not an array") }
        return items
    }

    static func total(_ result: JSONValue) throws -> Int { try Members(result, "the answer").count("total") }
}

extension ControlRequester {
    /// What the input method makes of the box (`text` is `MyWordOps.boxText`); keeps nothing.
    func previewWords(_ text: String) async throws -> [MyWordLine] {
        try await boxRequest("preview_words", text)
    }

    /// The new words of the box go into My words; returns every line as it was read. `more`: they
    /// are typed only after the next `wordLists()`.
    func addWords(_ text: String, more: Bool = false) async throws -> [MyWordLine] {
        try await boxRequest("add_words", text, more: more)
    }

    private func boxRequest(_ operation: String, _ text: String, more: Bool = false) async throws -> [MyWordLine] {
        guard !text.isEmpty, text.utf8.count <= MyWordOps.maxTextBytes else { throw SettingsError.errno(EINVAL) }
        var request: [String: JSONValue] = ["operation": .string(operation), "text": .string(text)]
        if more { request["more"] = .bool(true) }
        let result = try await wordListRequest(request)
        return try MyWordOps.array(result, "lines").map(MyWordOps.line)
    }

    /// `limit` words from `offset` of those `query` finds ("" all), newest first.
    /// `id`: of that list instead of My words.
    func queryWords(_ query: String, offset: Int, limit: Int, list id: String = "") async throws -> MyWordsPage {
        guard query.utf8.count <= MyWordOps.maxWordBytes, offset >= 0, limit > 0, limit <= MyWordOps.maxPage else {
            throw SettingsError.errno(EINVAL)
        }
        var request: [String: JSONValue] = ["operation": .string("query_words"), "query": .string(query),
                                            "offset": .int(offset), "limit": .int(limit)]
        if !id.isEmpty { request["id"] = .string(id) }
        let result = try await wordListRequest(request)
        return MyWordsPage(words: try MyWordOps.array(result, "my_words").map(MyWordOps.word),
                           total: try MyWordOps.total(result))
    }

    /// A Chinese word of My words gets the reading `pinyin`.
    func setReading(_ word: MyWord, pinyin: String) async throws {
        guard MyWordOps.valid(word), word.language == "zh", !pinyin.isEmpty, pinyin.utf8.count <= MyWordOps.maxWordBytes else {
            throw SettingsError.errno(EINVAL)
        }
        _ = try await wordListRequest(["operation": .string("set_reading"), "word": MyWordOps.json(word),
                                       "pinyin": .string(pinyin)])
    }

    func removeWords(_ words: [MyWord]) async throws {
        guard !words.isEmpty, words.count <= MyWordOps.maxPage, words.allSatisfy(MyWordOps.valid) else {
            throw SettingsError.errno(EINVAL)
        }
        _ = try await wordListRequest(["operation": .string("remove_words"), "words": .array(words.map(MyWordOps.json))])
    }
}
