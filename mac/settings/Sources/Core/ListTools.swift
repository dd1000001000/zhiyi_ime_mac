// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The input method's list tools (kListToolsRequest, macOS only; mac/core/list_tools.cc): what the
// Windows settings program does with the engine's own code in its process. A .txt, .tsv or .csv may mix
// ordinary words, alternatives (跟词) and lines "word<Tab>word" that give a word a place; the input
// method divides it, keeps it for 15 minutes under a token, and asks about the lines that can be read
// both ways. The other two operations are of the phrase templates: evaluate one, expand phrases.
//
//   {"operation":"open","path":P,"name":N[,"replace_id":ID]}  {"operation":"rows","token":T,"offset":N}
//   {"operation":"preview","token":T,"choices":{LINE:C},"default_choice":C,"positions":{LINE:N}}
//   {"operation":"import"|"cancel","token":T}
//   {"operation":"template","text":S,"outputs":[S][,"date":D]}  {"operation":"expand","texts":[S]}

import Foundation

/// What a line of a mixed list is taken as (mixedimport.word, ...).
enum MixedChoice: String, CaseIterable, Sendable {
    case skip, word, follower

    var titleKey: String { "mixedimport." + rawValue }
}

/// A line the user decides about.
struct MixedRow: Equatable, Sendable, Identifiable {
    var line: Int
    var text: String
    /// "word<Tab>word": it only gives `word` a place. Nil: an ordinary word or alternatives.
    var word: String?
    /// Its place in the list that is replaced; 0 none.
    var inherited = 0

    var id: Int { line }
}

/// An opened mixed file.
struct MixedFile: Equatable, Sendable {
    var token: String
    /// The lines to decide about, and of them those that can be read both ways.
    var total: Int
    var ambiguous: Int
    /// The lines that only give a place and had one in the list that is replaced.
    var inherited: Int
    /// Something is imported whatever is decided.
    var automatic: Bool
    var rows: [MixedRow]
    /// Where the next page starts.
    var next: Int
}

/// What an import would bring (a preview's answer): nothing is kept yet.
struct WordListPreview: Equatable, Sendable {
    var list: WordListInfo
    var lists: [WordListInfo]
    /// Sent back with the import: refused (ESTALE) when the lists or the file changed since.
    var revision = ""
    var fingerprint = ""
}

/// A text of the strings files says why the tools refused.
struct ListToolsRefusal: Error, Equatable, Sendable {
    var key: String
}

/// Where a phrase template is wrong: `output` 0 is the shared part, else the 1-based output.
struct PhraseTemplateProblem: Equatable, Sendable {
    var key: String
    var output: Int
    var line: Int
    var column: Int
}

struct PhraseTemplateResult: Equatable, Sendable {
    /// What each output types; "" for the one that failed.
    var texts: [String]
    var problem: PhraseTemplateProblem?
}

enum ListToolsOps {
    /// The files that may be mixed (web_api_lists.cc words.import); the others have readers of their own.
    static func mayBeMixed(_ fileName: String) -> Bool {
        ["txt", "tsv", "csv"].contains((fileName as NSString).pathExtension.lowercased())
    }

    /// The longest name the input method takes, in bytes. A name of the Finder may have 255 UTF-16 units,
    /// which is up to three times as many bytes.
    static let maxNameBytes = 255

    /// `fileName`, or its beginning with the same extension.
    static func shownName(_ fileName: String) -> String {
        guard fileName.utf8.count > maxNameBytes else { return fileName }
        let ending = "." + (fileName as NSString).pathExtension
        var name = Substring((fileName as NSString).deletingPathExtension)
        while name.utf8.count + "…".utf8.count + ending.utf8.count > maxNameBytes, !name.isEmpty { name.removeLast() }
        return name + "…" + ending
    }
}

extension ControlRequester {
    /// nil: an ordinary list, imported with the word list requests.
    func openMixed(path: String, name: String, replacing id: String) async throws -> MixedFile? {
        var request: [String: JSONValue] = ["operation": .string("open"), "path": .string(path), "name": .string(ListToolsOps.shownName(name))]
        if !id.isEmpty { request["replace_id"] = .string(id) }
        let answer = try await listTools(request)
        guard answer.value(at: ["mixed"])?.boolValue == true else { return nil }
        let (rows, next) = try Self.mixedRows(answer)
        return MixedFile(token: try Self.token(answer), total: try Self.whole(answer, "total"),
                         ambiguous: try Self.whole(answer, "ambiguous"), inherited: try Self.whole(answer, "inherited"),
                         automatic: answer.value(at: ["automatic"])?.boolValue ?? false, rows: rows, next: next)
    }

    func mixedRows(token: String, offset: Int) async throws -> (rows: [MixedRow], next: Int) {
        try Self.mixedRows(try await listTools(["operation": .string("rows"), "token": .string(token), "offset": .int(offset)]))
    }

    /// The file by the user's choices; its token is used up.
    func previewMixed(token: String, choices: [Int: MixedChoice] = [:], otherwise: MixedChoice = .word,
                      positions: [Int: Int] = [:]) async throws -> (token: String, skipped: Int, preview: WordListPreview) {
        func byLine<T>(_ values: [Int: T], _ json: (T) -> JSONValue) -> JSONValue {
            .object(Dictionary(uniqueKeysWithValues: values.map { (String($0.key), json($0.value)) }))
        }
        let answer = try await listTools([
            "operation": .string("preview"), "token": .string(token), "default_choice": .string(otherwise.rawValue),
            "choices": byLine(choices) { .string($0.rawValue) }, "positions": byLine(positions) { .int($0) },
        ])
        return (try Self.token(answer), try Self.whole(answer, "skipped"),
                try Self.preview(of: answer.value(at: ["result"]) ?? .object([:])))
    }

    /// Imports what `previewMixed` answered; returns every kept list.
    func importMixed(token: String) async throws -> [WordListInfo] {
        let answer = try await listTools(["operation": .string("import"), "token": .string(token)])
        return try Self.lists(of: answer.value(at: ["result"]) ?? .object([:]))
    }

    func cancelMixed(token: String) async {
        _ = try? await listTools(["operation": .string("cancel"), "token": .string(token)])
    }

    /// What the template types, on `date` ("2026-12-31") or today.
    func evaluateTemplate(text: String, outputs: [String], date: String? = nil) async throws -> PhraseTemplateResult {
        var request: [String: JSONValue] = ["operation": .string("template"), "text": .string(text),
                                            "outputs": .array(outputs.map(JSONValue.string))]
        if let date { request["date"] = .string(date) }
        let answer = try await listTools(request)
        let texts = try (answer.value(at: ["texts"])?.arrayValue ?? []).map { value -> String in
            guard let text = value.stringValue else { throw SettingsError.malformedReply("a template's text is not text") }
            return text
        }
        var result = PhraseTemplateResult(texts: texts)
        if let error = answer.value(at: ["error"]), let key = error.value(at: ["key"])?.stringValue {
            result.problem = PhraseTemplateProblem(key: key, output: try Self.whole(error, "output"),
                                                   line: try Self.whole(error, "line"), column: try Self.whole(error, "column"))
        }
        return result
    }

    private func listTools(_ request: [String: JSONValue]) async throws -> JSONValue {
        let answer = try await requestJSON(.listTools, .object(request), timeout: nil)
        guard let ok = answer.value(at: ["ok"])?.boolValue else { throw SettingsError.malformedReply("no \"ok\"") }
        if ok { return answer }
        if let result = answer.value(at: ["result"]) { throw try Self.refusal(of: result) }
        let key = answer.value(at: ["error"])?.stringValue ?? ""
        // "bad_request": also a file forgotten meanwhile. It has to be opened again.
        throw key.contains(".") ? ListToolsRefusal(key: key) : ListToolsRefusal(key: "wordlists.stale")
    }

    private static func token(_ answer: JSONValue) throws -> String {
        guard let token = answer.value(at: ["token"])?.stringValue, !token.isEmpty else {
            throw SettingsError.malformedReply("no \"token\"")
        }
        return token
    }

    private static func whole(_ object: JSONValue, _ key: String) throws -> Int {
        guard let value = object.value(at: [key])?.intValue, value >= 0 else {
            throw SettingsError.malformedReply("\"\(key)\" is not a count")
        }
        return value
    }

    private static func mixedRows(_ answer: JSONValue) throws -> (rows: [MixedRow], next: Int) {
        guard let items = answer.value(at: ["rows"])?.arrayValue else { throw SettingsError.malformedReply("no \"rows\"") }
        let rows = try items.map { item -> MixedRow in
            guard let text = item.value(at: ["text"])?.stringValue else { throw SettingsError.malformedReply("a row has no text") }
            let line = try whole(item, "line")
            guard item.value(at: ["kind"])?.stringValue == "self" else { return MixedRow(line: line, text: text) }
            return MixedRow(line: line, text: text, word: item.value(at: ["word"])?.stringValue ?? "",
                            inherited: try whole(item, "inherited"))
        }
        return (rows, try whole(answer, "next"))
    }
}
