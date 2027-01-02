// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// FakeBackend's alternatives and list tools (--fake-backend, the tests): a small stand-in for
// mac/core/list_tools.cc and the engine's word_followers.cc. In a file of the fake a line with a tab makes
// it mixed: "word<Tab>text" is an alternative, "?word<Tab>text" can be read both ways, "word<Tab>word" is a
// place. A phrase template is evaluated when it has the forms the date editor writes.

import Foundation

struct FakeMixedFile: Sendable {
    struct Line: Sendable {
        var number: Int
        var text: String
        var kind: String  // word / follower / choose / self
        var word: String
        var value: String
    }

    var token: String
    var name: String
    var replaces: String
    var lines: [Line]
    /// By line: the place in the replaced list.
    var inherited: [Int: Int] = [:]
    /// After a preview: what an import keeps.
    var plan: (info: WordListInfo, groups: [WordGroup])?

    var pending: [Line] { lines.filter { $0.kind == "choose" || $0.kind == "self" } }
}

extension FakeBackend {
    static let fakeMixedRows = 80

    func fakeGroups(_ id: String) -> [WordGroup] { groupStore[id] ?? [] }

    static func groupItems(_ request: JSONValue) -> [String] {
        (request.value(at: ["values"])?.arrayValue ?? []).compactMap(\.stringValue)
    }

    /// Keeps `group` in the list `id`; without alternatives and place it goes.
    func keepGroup(_ group: WordGroup, in id: String) {
        var kept = group
        kept.count = group.items.count
        var groups = fakeGroups(id)
        let index = groups.firstIndex { $0.word == group.word }
        if kept.items.isEmpty && kept.position == 0 {
            if let index { groups.remove(at: index) }
        } else if let index {
            groups[index] = kept
        } else {
            groups.append(kept)
        }
        setGroups(groups, in: id)
    }

    func setGroups(_ groups: [WordGroup], in id: String) {
        groupStore[id] = groups.map { WordGroup(word: $0.word, items: $0.items, position: $0.position, count: $0.items.count) }
        if WordListOps.myWordsIDs.contains(id) { return countMyWords() }
        if let index = wordListStore.firstIndex(where: { $0.id == id }) { Self.count(groups, into: &wordListStore[index]) }
    }

    static func count(_ groups: [WordGroup], into info: inout WordListInfo) {
        info.groups = groups.count
        info.followers = groups.reduce(0) { $0 + $1.items.count }
        info.positions = groups.filter { $0.position > 0 }.count
    }

    /// The members of the answer; nil: no such word.
    func followersAnswer(_ operation: String, id: String, request: JSONValue) -> [String: JSONValue]? {
        let word = request.value(at: ["anchor"])?.stringValue ?? ""
        if operation == "set_followers" {
            let position = request.value(at: ["position"])?.intValue ?? 0
            if request.value(at: ["position_only"])?.boolValue == true {
                guard var group = fakeGroups(id).first(where: { $0.word == word }) else { return nil }
                group.position = position
                keepGroup(group, in: id)
            } else {
                keepGroup(WordGroup(word: word, items: Self.groupItems(request), position: position), in: id)
            }
            return [:]
        }
        let query = request.value(at: ["query"])?.stringValue ?? ""
        let found = fakeGroups(id).filter { group in
            (word.isEmpty || group.word == word) && (query.isEmpty || ([group.word] + group.items).contains { $0.contains(query) })
        }
        let rows = found.flatMap { group in
            (group.items.isEmpty ? [""] : group.items).map { value -> JSONValue in
                .array([.string(group.word), .string(value), .int(group.position), .int(group.items.count)])
            }
        }
        let offset = request.value(at: ["offset"])?.intValue ?? 0, limit = request.value(at: ["limit"])?.intValue ?? 0
        return ["followers": .array(Array(rows.dropFirst(offset).prefix(limit))), "total": .int(rows.count)]
    }

    // MARK: List tools

    func listToolsAnswer(_ request: JSONValue) -> JSONValue {
        func text(_ key: String) -> String { request.value(at: [key])?.stringValue ?? "" }
        func refused(_ key: String) -> JSONValue { .object(["ok": .bool(false), "error": .string(key)]) }
        let operation = text("operation")
        if operation == "template" { return Self.fakeTemplate(request) }
        if operation == "open" {
            mixedStore = nil
            guard let data = FileManager.default.contents(atPath: text("path")) else { return refused("bad_request") }
            let lines = Self.fakeMixedLines(String(decoding: data, as: UTF8.self))
            guard lines.contains(where: { $0.kind != "word" }) else { return .object(["ok": .bool(true), "mixed": .bool(false)]) }
            nextListNumber += 1
            var file = FakeMixedFile(token: "m\(nextListNumber)", name: (text("name") as NSString).deletingPathExtension,
                                     replaces: text("replace_id"), lines: lines)
            for line in lines where line.kind != "word" {
                let place = fakeGroups(file.replaces).first { $0.word == line.word }?.position ?? 0
                if place > 0 { file.inherited[line.number] = place }
            }
            mixedStore = file
            var answer = mixedPage(file, offset: 0)
            answer["mixed"] = .bool(true)
            answer["token"] = .string(file.token)
            answer["total"] = .int(file.pending.count)
            answer["ambiguous"] = .int(file.pending.filter { $0.kind == "choose" }.count)
            answer["inherited"] = .int(file.pending.filter { $0.kind == "self" && file.inherited[$0.number] != nil }.count)
            answer["automatic"] = .bool(lines.contains { $0.kind == "word" || $0.kind == "follower" })
            return .object(answer)
        }
        guard var file = mixedStore, file.token == text("token") else { return refused("bad_request") }
        switch operation {
        case "rows":
            return .object(mixedPage(file, offset: request.value(at: ["offset"])?.intValue ?? 0))
        case "cancel":
            mixedStore = nil
            return .object(["ok": .bool(true)])
        case "preview":
            let otherwise = text("default_choice").isEmpty ? "word" : text("default_choice")
            var words = 0, skipped = 0
            var groups: [WordGroup] = []
            func group(_ word: String, _ change: (inout WordGroup) -> Void) {
                if !groups.contains(where: { $0.word == word }) { groups.append(WordGroup(word: word)) }
                change(&groups[groups.firstIndex { $0.word == word }!])
            }
            for line in file.lines {
                let place = request.value(at: ["positions", String(line.number)])?.intValue ?? file.inherited[line.number] ?? 0
                let kind = line.kind == "choose" ? request.value(at: ["choices", String(line.number)])?.stringValue ?? otherwise : line.kind
                switch kind {
                case "word": words += 1
                case "follower": group(line.word) { $0.items.append(line.value); $0.position = max($0.position, file.inherited[line.number] ?? 0) }
                case "self" where place > 0:
                    if let other = groups.first(where: { $0.word == line.word })?.position, other > 0, other != place {
                        return refused("wordlists.position_conflict")
                    }
                    group(line.word) { $0.position = place }
                default: skipped += 1
                }
            }
            if words == 0 && groups.isEmpty { return refused("wordlists.mixed_empty") }
            var info = WordListInfo(name: file.name, format: words > 0 ? "pinyin_text" : "followers", language: "zh",
                                    importedAt: "2026-12-07 14:30", read: words, added: words, pinyin: words)
            if let old = wordListStore.first(where: { $0.id == file.replaces }) {
                (info.id, info.name, info.enabled) = (old.id, old.name, old.enabled)
            }
            Self.count(groups, into: &info)
            file.plan = (info, groups)
            file.token += "p"
            mixedStore = file
            return .object(["ok": .bool(true), "token": .string(file.token), "skipped": .int(skipped), "result": mixedResult("preview", info)])
        case "import":
            guard let (planned, groups) = file.plan else { return refused("bad_request") }
            mixedStore = nil
            var info = planned
            if let index = wordListStore.firstIndex(where: { $0.id == info.id }) {
                wordListStore[index] = info
            } else {
                nextListNumber += 1
                info.id = "list-\(nextListNumber)"
                wordListStore.append(info)
            }
            setGroups(groups, in: info.id)
            listRevision += 1
            return .object(["ok": .bool(true), "result": mixedResult("import", info)])
        default:
            return refused("bad_request")
        }
    }

    private func mixedResult(_ operation: String, _ info: WordListInfo) -> JSONValue {
        .object(["operation": .string(operation), "succeeded": .bool(true), "error_code": .int(0),
                 "revision": .string(String(listRevision)), "fingerprint": .string("f"), "list": info.fakeJSON(withFileName: true),
                 "lists": .array(wordListStore.map { $0.fakeJSON(withFileName: false) })])
    }

    private func mixedPage(_ file: FakeMixedFile, offset: Int) -> [String: JSONValue] {
        let rows = file.pending.dropFirst(offset).prefix(Self.fakeMixedRows)
        return ["ok": .bool(true), "next": .int(offset + rows.count), "rows": .array(rows.map { line in
            var row: [String: JSONValue] = ["line": .int(line.number), "kind": .string(line.kind), "text": .string(line.text)]
            if line.kind == "self" {
                row["word"] = .string(line.word)
                row["inherited"] = .int(file.inherited[line.number] ?? 0)
            }
            return .object(row)
        })]
    }

    private static func fakeMixedLines(_ text: String) -> [FakeMixedFile.Line] {
        text.components(separatedBy: "\n").enumerated().compactMap { index, raw in
            guard !raw.isEmpty else { return nil }
            let ambiguous = raw.hasPrefix("?")
            let line = ambiguous ? String(raw.dropFirst()) : raw
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return FakeMixedFile.Line(number: index + 1, text: raw, kind: "word", word: raw, value: "") }
            let kind = ambiguous ? "choose" : parts[0] == parts[1] ? "self" : "follower"
            return FakeMixedFile.Line(number: index + 1, text: line, kind: kind, word: parts[0], value: parts[1])
        }
    }

    // MARK: Templates

    /// Outputs with one date, of the days the date editor writes; anything else is an unknown function.
    static func fakeTemplate(_ request: JSONValue) -> JSONValue {
        func failed(_ key: String, output: Int) -> JSONValue {
            .object(["ok": .bool(true), "texts": .array([]), "error": .object([
                "key": .string(key), "output": .int(output), "line": .int(1), "column": .int(3),
            ])])
        }
        let outputs = (request.value(at: ["outputs"])?.arrayValue ?? []).compactMap(\.stringValue)
        guard (1...CustomPhrases.maxOutputs).contains(outputs.count) else {
            return .object(["ok": .bool(false), "error": .string("bad_request")])
        }
        let text = request.value(at: ["text"])?.stringValue ?? ""
        guard text.isEmpty || TemplateSource.day(of: text) != nil else { return failed("phrases.template_error_function", output: 0) }
        var today = PhraseTime()
        if let date = request.value(at: ["date"])?.stringValue {
            let parts = date.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3 else { return .object(["ok": .bool(false), "error": .string("bad_request")]) }
            today = PhraseTime(year: parts[0], month: parts[1], day: parts[2])
        }
        let day = TemplateSource.day(of: text).map { today.shifted(by: $0.days(from: today)) }
        var texts: [String] = []
        for (index, output) in outputs.enumerated() {
            if let day, let parts = TemplateSource.parts(of: output) {
                texts.append((parts.before + fakeFormat(parts.format, day) + parts.after).replacingOccurrences(of: "$$", with: "$"))
            } else if output.replacingOccurrences(of: "$$", with: "").contains("${") {
                return failed("phrases.template_error_variable", output: index + 1)
            } else {
                texts.append(output.replacingOccurrences(of: "$$", with: "$"))
            }
        }
        return .object(["ok": .bool(true), "texts": .array(texts.map(JSONValue.string))])
    }

    private static func fakeFormat(_ format: String, _ t: PhraseTime) -> String {
        let weekdays = ["星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六"]
        let names: [(String, String)] = [
            ("YYYY", String(format: "%04d", t.year)), ("MM", String(format: "%02d", t.month)), ("DD", String(format: "%02d", t.day)),
            ("dddd", weekdays[t.weekday]), ("M", String(t.month)), ("D", String(t.day)),
        ]
        var out = "", rest = Substring(format)
        while let first = rest.first {
            if let (name, value) = names.first(where: { rest.hasPrefix($0.0) }) {
                out += value
                rest = rest.dropFirst(name.count)
            } else {
                out.append(first)
                rest = rest.dropFirst()
            }
        }
        return out
    }
}
