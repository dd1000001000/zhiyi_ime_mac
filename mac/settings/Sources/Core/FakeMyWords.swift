// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// FakeBackend's My words (--fake-backend, the tests): a small stand-in for the operations of
// server/src/word_list_service.cc, answering the JSON of word_list_control.cc. It knows no
// dictionary: a line of ASCII is an English word; any other line is a Chinese word, its pinyin the
// letters after it (one syllable a character) or "x" a character, worked out.

import Foundation

extension FakeBackend {
    func myWordsAnswer(_ operation: String, request: JSONValue) -> JSONValue {
        func done(_ extra: [String: JSONValue] = [:]) -> JSONValue {
            if !["preview_words", "query_words"].contains(operation) { listRevision += 1 }
            var object: [String: JSONValue] = ["operation": .string(operation), "succeeded": .bool(true), "error_code": .int(0),
                                               "revision": .string(String(listRevision)),
                                               "lists": .array(wordListStore.map { $0.fakeJSON(withFileName: false) })]
            for (key, value) in extra { object[key] = value }
            return .object(object)
        }
        func refused(_ code: Int, _ extra: [String: JSONValue] = [:]) -> JSONValue {
            var object: [String: JSONValue] = ["operation": .string(operation), "succeeded": .bool(false), "error_code": .int(code)]
            for (key, value) in extra { object[key] = value }
            return .object(object)
        }
        func text(_ key: String) -> String { request.value(at: [key])?.stringValue ?? "" }

        switch operation {
        case "preview_words", "add_words":
            let box = text("text")
            if MyWordOps.wordLineCount(box) > MyWordOps.maxLines { return refused(MyWordOps.errorTooManyLines) }
            let lines = fakeLines(box)
            let json = JSONValue.array(lines.map(Self.fakeLineJSON))
            if operation == "preview_words" { return done(["lines": json]) }
            let new = lines.filter { $0.status == "added" }
            if let word = request.value(at: ["anchor"])?.stringValue {
                var group = fakeGroups(FollowerOps.myList).first { $0.word == word } ?? WordGroup(word: word)
                group.items += Self.groupItems(request).filter { !group.items.contains($0) }
                let position = request.value(at: ["position"])?.intValue ?? 0
                if position > 0 { group.position = position }
                keepGroup(group, in: FollowerOps.myList)
            } else if new.isEmpty {
                return refused(WordListOps.errorNothingNew, ["lines": json])
            }
            myWordStore += new.map {
                MyWord(language: $0.language, text: $0.text, syllables: $0.syllables, wubi: $0.wubi, guessed: $0.guessed)
            }
            countMyWords()
            return done(["lines": json])
        case "query_words":
            let query = text("query").lowercased()
            let offset = request.value(at: ["offset"])?.intValue ?? 0
            let limit = request.value(at: ["limit"])?.intValue ?? 0
            // Newest first, Chinese words before English ones.
            if let id = request.value(at: ["id"])?.stringValue {
                let words = (guessedStore[id] ?? []).map { MyWord(language: "zh", text: $0.0, syllables: $0.1, guessed: true) }
                    .filter { query.isEmpty || $0.text.contains(query) }
                return done(["my_words": .array(words.dropFirst(offset).prefix(limit).map(MyWordOps.json)), "total": .int(words.count)])
            }
            let ordered = myWordStore.reversed().filter { $0.language == "zh" } + myWordStore.reversed().filter { $0.language == "en" }
            let found = ordered.filter {
                query.isEmpty || $0.text.lowercased().contains(query)
                    || (!$0.syllables.isEmpty && $0.syllables.replacingOccurrences(of: " ", with: "").hasPrefix(query))
            }
            return done(["my_words": .array(found.dropFirst(offset).prefix(limit).map(MyWordOps.json)), "total": .int(found.count)])
        case "set_reading":
            guard let word = request.value(at: ["word"]).flatMap({ try? MyWordOps.word($0) }),
                  let index = myWordStore.firstIndex(where: { Self.sameWord($0, word) }) else { return refused(Int(ENODATA)) }
            let syllables = text("pinyin").split(separator: " ").map(String.init)
            if !syllables.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isLetter } }) || syllables.isEmpty {
                return refused(MyWordOps.errorReading, ["problem": .string("not_pinyin")])
            }
            if syllables.count != word.text.unicodeScalars.count {
                return refused(MyWordOps.errorReading, ["problem": .string("syllable_count")])
            }
            let reading = syllables.joined(separator: " ")
            if myWordStore.contains(where: { $0.language == "zh" && $0.text == word.text && $0.syllables == reading }) {
                return refused(MyWordOps.errorReadingKnown)
            }
            myWordStore[index].syllables = reading
            myWordStore[index].guessed = false
            countMyWords()
            return done()
        case "remove_words":
            let words = ((try? MyWordOps.array(request, "words").map(MyWordOps.word)) ?? [])
            let before = myWordStore.count
            myWordStore.removeAll { kept in words.contains { Self.sameWord(kept, $0) } }
            if myWordStore.count == before { return refused(Int(ENODATA)) }
            countMyWords()
            return done()
        default:
            return refused(Int(EILSEQ))
        }
    }

    /// same_word: byte for byte.
    private static func sameWord(_ a: MyWord, _ b: MyWord) -> Bool {
        a.language == b.language && a.text.utf8.elementsEqual(b.text.utf8)
            && (a.language == "en" || (a.syllables == b.syllables && a.wubi == b.wubi))
    }

    private func fakeLines(_ box: String) -> [MyWordLine] {
        var lines: [MyWordLine] = []
        var seen: Set<String> = []
        for (index, raw) in box.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let tokens = raw.split(whereSeparator: \.isWhitespace).map(String.init)
            guard let first = tokens.first, !first.hasPrefix("#") else { continue }
            var line = MyWordLine(line: index + 1)
            if raw.unicodeScalars.allSatisfy(\.isASCII) {
                line.language = "en"
                line.text = tokens.joined(separator: " ")
                line.code = tokens.joined().lowercased()
            } else {
                line.language = "zh"
                line.text = first
                let written = Array(tokens.dropFirst())
                let count = first.unicodeScalars.count
                if !written.isEmpty, written.count != count {
                    line.status = "invalid"
                    line.problem = "syllable_count"
                } else {
                    line.guessed = written.isEmpty
                    line.syllables = (written.isEmpty ? Array(repeating: "x", count: count) : written).joined(separator: " ")
                }
            }
            if line.status.isEmpty {
                let key = line.language + "\u{0}" + line.text + "\u{0}" + line.syllables
                let kept = myWordStore.contains {
                    $0.language == line.language && $0.text == line.text && (line.language == "en" || $0.syllables == line.syllables)
                }
                line.status = kept ? "in_list" : seen.contains(key) ? "repeated" : "added"
                seen.insert(key)
            }
            lines.append(line)
        }
        return lines
    }

    /// The my-zh and my-en rows of the lists follow the words.
    func countMyWords() {
        for (id, language) in [("my-en", "en"), ("my-zh", "zh")] {
            let count = myWordStore.filter { $0.language == language }.count
            let enabled = wordListStore.first { $0.id == id }?.enabled ?? true
            wordListStore.removeAll { $0.id == id }
            let groups = fakeGroups(id)
            guard count > 0 || !groups.isEmpty else { continue }
            var info = WordListInfo(id: id, format: "manual", language: language, importedAt: "2026-12-08 09:00",
                                    enabled: enabled, read: count, added: count)
            Self.count(groups, into: &info)
            wordListStore.insert(info, at: 0)
        }
    }

    /// line_json.
    private static func fakeLineJSON(_ line: MyWordLine) -> JSONValue {
        var object: [String: JSONValue] = ["line": .int(line.line), "text": .string(line.text),
                                           "language": .string(line.language), "status": .string(line.status)]
        for (key, value) in [("problem", line.problem), ("syllables", line.syllables), ("wubi", line.wubi), ("code", line.code)]
        where !value.isEmpty { object[key] = .string(value) }
        for (key, flag) in [("guessed", line.guessed), ("pinyin_known", line.pinyinKnown), ("wubi_known", line.wubiKnown)]
        where flag { object[key] = .bool(true) }
        return .object(object)
    }

    var myWordsKept: [MyWord] { myWordStore }
    func setMyWords(_ words: [MyWord]) {
        myWordStore = words
        countMyWords()
    }
}
