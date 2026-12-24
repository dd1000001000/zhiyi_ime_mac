// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The shape-code tables' files (issue #76), through zhiyi-table (tools/zhiyi_table, in the input
// method's Contents/Helpers): reading a picked file for the import preview, copying and compiling
// it into the user data folder, a table's facts, its file's own options, its user words, export and
// removal. The helper does only file work; what the settings say about a table (shape_tables, the
// methods' options, the lists) is written here, with InputMethods (Core/TableLogic.swift), as
// settings/web_api_tables.cc does with its patches.

import Foundation

/// Why the helper refused: an error code of tables.err_<code> ("no_answer": it did not run or did
/// not answer).
struct TableToolError: Error, Equatable, Sendable {
    var code: String
    var detail = ""
    /// A refused file: its bad lines, when they are the reason (or, importing again, what it had).
    var skipped = TableSkipped()

    static let noAnswer = TableToolError(code: "no_answer")

    /// The message: tables.err_<code> when the strings have it, else the Mac's "did not work" text.
    var text: LocalText {
        switch code {
        case "no_answer": return .key("mac.tables.err_no_tool")
        case "changed": return .key("mac.tables.err_changed")
        case "case_sensitive", "code_too_long", "columns", "empty", "not_a_table", "pinyin", "read", "too_large",
             "too_many_bad_lines", "too_many_entries", "too_many_keys", "unreadable", "copy", "compile", "recycle",
             "missing", "write", "dict", "bad_text", "bad_code", "no_rule", "no_code", "exists", "not_found",
             "cancelled", "bad_request":
            return .key("tables.err_" + code)
        default:
            return .filled("mac.tables.err_other", [.literal(code)])
        }
    }
}

/// What was left out of a table file (skipped_json of the helper).
struct TableSkipped: Equatable, Sendable {
    struct Line: Equatable, Sendable {
        var file: String
        var line: Int
        var reason: String
    }
    /// How many lines it is about (of the schema's own settings: 1).
    struct Warning: Equatable, Sendable {
        var code: String
        var count: Int
    }
    /// The lines that could not be read: how many, and the first few.
    var badCount = 0
    var badLines: [Line] = []
    var unreadableLines = 0
    var warnings: [Warning] = []

    init() {}

    init(json: JSONValue?) {
        badCount = json?.value(at: ["badLines", "count"])?.intValue ?? 0
        badLines = (json?.value(at: ["badLines", "first"])?.arrayValue ?? []).map {
            Line(file: $0.value(at: ["file"])?.stringValue ?? "", line: $0.value(at: ["line"])?.intValue ?? 0,
                 reason: $0.value(at: ["reason"])?.stringValue ?? "")
        }
        unreadableLines = json?.value(at: ["unreadableLines"])?.intValue ?? 0
        warnings = (json?.value(at: ["warnings"])?.arrayValue ?? []).compactMap {
            guard let code = $0.value(at: ["code"])?.stringValue, !code.isEmpty else { return nil }
            return Warning(code: code, count: $0.value(at: ["count"])?.intValue ?? 0)
        }
    }

    /// One text for each (input_tables.js skippedTexts). `refused`: the file was not taken.
    func texts(refused: Bool) -> [LocalText] {
        var texts: [LocalText] = []
        if badCount > 0 {
            let lines = badLines.enumerated().flatMap { index, bad -> [LocalText] in
                let line = LocalText.filled("tables.pv_bad_line", [.literal(String(bad.line)), .key("tables.bad_" + bad.reason)])
                return index == 0 ? [line] : [.key("tables.list_sep"), line]
            }
            texts.append(.filled(refused ? "tables.pv_bad_refused" : "tables.pv_bad",
                                 [.literal(String(badCount)), .joined(lines, separator: "")]))
        }
        if unreadableLines > 0 { texts.append(.filled("tables.pv_unreadable", [.literal(String(unreadableLines))])) }
        return texts + warnings.map { .filled("tables.warn_" + $0.code, [.literal(String($0.count))]) }
    }
}

/// What the import preview shows of a picked file (preview_json of the helper).
struct TablePreview: Equatable, Sendable {
    var format = ""
    var encoding = ""
    var name = ""
    var alphabet = ""
    var maxCodeLen = 0
    var entries = 0
    var selkey = ""
    /// The keys that pick a candidate other than the select keys' (a .cin's %keyname / Rime's
    /// alternative_select_keys), as the preview shows them: "; → 2".
    var extraSelect: [String] = []
    var hasRule = false
    var headLines: [String] = []
    var skipped = TableSkipped()
    /// The script the words look like ("zh_hans", "zh_hant" or ""), and how much of them.
    var scriptLanguage = ""
    var scriptPercent = 0
    /// The files' fingerprint: an import refuses a file that changed after the preview.
    var sha256 = ""

    init() {}

    init(json: JSONValue, sha256: String) {
        func string(_ key: String) -> String { json.value(at: [key])?.stringValue ?? "" }
        func int(_ path: [String]) -> Int { json.value(at: path)?.intValue ?? 0 }
        format = string("format")
        encoding = string("encoding")
        name = string("name")
        alphabet = string("alphabet")
        maxCodeLen = int(["maxCodeLen"])
        entries = int(["entries"])
        selkey = string("selkey")
        // [[";", 2], ...] (preview_json), shown as input_tables.js does: k[0] + " → " + k[1].
        extraSelect = (json.value(at: ["extraSelect"])?.arrayValue ?? []).compactMap { pair in
            guard let items = pair.arrayValue, items.count == 2, let key = items[0].stringValue,
                  let candidate = items[1].intValue else { return nil }
            return key + " \u{2192} " + String(candidate)
        }
        hasRule = json.value(at: ["hasRule"])?.boolValue ?? false
        headLines = json.value(at: ["headLines"])?.arrayValue?.compactMap(\.stringValue) ?? []
        skipped = TableSkipped(json: json)
        scriptLanguage = json.value(at: ["scriptGuess", "lang"])?.stringValue ?? ""
        scriptPercent = int(["scriptGuess", "percent"])
        self.sha256 = sha256
    }
}

/// One table's facts (the helper's info).
struct TableInfo: Equatable, Sendable {
    var builtin = false
    /// Its file is gone (an imported table: import it again).
    var missing = false
    var file = ""
    var format = ""
    var entries = 0
    var words = 0
    /// Its words can be coded by a rule (Wubi 86's, or its .schema.yaml's).
    var hasRule = false
    var warnings: [String] = []
    /// What its file says (nil: Wubi 86, whose options are the package's).
    var options: TableMethodOptions?

    init() {}

    init(json: JSONValue) {
        builtin = json.value(at: ["builtin"])?.boolValue ?? false
        missing = json.value(at: ["missing"])?.boolValue ?? false
        file = json.value(at: ["file"])?.stringValue ?? ""
        format = json.value(at: ["format"])?.stringValue ?? ""
        entries = json.value(at: ["entries"])?.intValue ?? 0
        words = json.value(at: ["words"])?.intValue ?? 0
        hasRule = json.value(at: ["hasRule"])?.boolValue ?? false
        warnings = json.value(at: ["warnings"])?.arrayValue?.compactMap(\.stringValue) ?? []
        if let object = json.value(at: ["options"]), object.isObject { options = TableTool.options(object) }
    }
}

/// A user word of a table.
struct TableWord: Equatable, Hashable, Sendable {
    var code: String
    var text: String
}

/// The helper's commands (tools/zhiyi_table/table_tool.cc kUsage).
struct TableTool: Sendable {
    let tool: any HelperTool

    /// A table's options as the files hold them (input_methods.cc read_table, normalized).
    static func options(_ json: JSONValue) -> TableMethodOptions {
        var t = TableMethodOptions()
        func bool(_ key: String, _ into: inout Bool) { if let value = json.value(at: [key])?.boolValue { into = value } }
        func string(_ key: String, _ into: inout String) { if let value = json.value(at: [key])?.stringValue { into = value } }
        if let length = json.value(at: ["max_code_len"])?.intValue { t.maxCodeLen = length }
        bool("auto_commit_unique", &t.autoCommitUnique)
        bool("commit_on_overflow", &t.commitOnOverflow)
        bool("commit_before_empty_code", &t.commitBeforeEmptyCode)
        string("empty_code", &t.emptyCode)
        string("select_keys", &t.selectKeys)
        string("select_keys_custom", &t.selectKeysCustom)
        bool("short_code_first", &t.shortCodeFirst)
        string("words", &t.words)
        bool("code_hint", &t.codeHint)
        bool("pinyin_lookup", &t.pinyinLookup)
        string("pinyin_lookup_key", &t.pinyinLookupKey)
        bool("mix_pinyin", &t.mixPinyin)
        InputMethods.normalizeTable(&t)
        return t
    }

    /// Runs a command: its JSON answer, or why it was refused.
    func call(_ arguments: [String]) async -> Result<JSONValue, TableToolError> {
        guard let answer = await tool.run(arguments) else { return .failure(.noAnswer) }
        let json = try? JSONValue.parse(answer.output)
        if answer.status == 0, let json, json.value(at: ["ok"])?.boolValue == true { return .success(json) }
        if answer.status == 2 { return .failure(TableToolError(code: "bad_request", detail: answer.message)) }
        guard let code = json?.value(at: ["error"])?.stringValue, !code.isEmpty else {
            return .failure(TableToolError(code: "no_answer", detail: answer.message))
        }
        return .failure(TableToolError(code: code, detail: json?.value(at: ["detail"])?.stringValue ?? "",
                                       skipped: TableSkipped(json: json?.value(at: ["skipped"]))))
    }

    private func value(_ arguments: [String]) async throws -> JSONValue {
        switch await call(arguments) {
        case .success(let json): return json
        case .failure(let error): throw error
        }
    }

    /// The preview of a picked file; a file that is no table throws its reason.
    func preview(_ file: URL) async throws -> TablePreview {
        let json = try await value(["preview", file.path])
        guard let preview = json.value(at: ["preview"]) else { throw TableToolError.noAnswer }
        if let code = preview.value(at: ["error", "code"])?.stringValue {
            throw TableToolError(code: code, detail: preview.value(at: ["error", "detail"])?.stringValue ?? "",
                                 skipped: TableSkipped(json: preview))
        }
        return TablePreview(json: preview, sha256: json.value(at: ["sha256"])?.stringValue ?? "")
    }

    /// The table made from a file: its shape_tables entry and the options its file gives.
    struct Imported: Equatable, Sendable {
        var id: String
        var name: String
        var entry: JSONValue
        var options: TableMethodOptions
        var entries: Int
        // Imported again only: the longest code the old file gave (0: not known), and what was left out.
        var oldMaxCodeLen = 0
        var skipped = TableSkipped()
    }

    private static func imported(_ json: JSONValue) throws -> Imported {
        guard let table = json.value(at: ["table"]), let id = table.value(at: ["id"])?.stringValue,
              InputMethods.validTableID(id), let options = json.value(at: ["options"]) else { throw TableToolError.noAnswer }
        // The entry as shape_tables holds it (input_methods.cc shape_tables_json): every member,
        // "entries" too.
        func string(_ key: String) -> JSONValue { .string(table.value(at: [key])?.stringValue ?? "") }
        let entry: [String: JSONValue] = [
            "id": .string(id), "name": string("name"), "lang": string("lang"), "file": string("file"),
            "schema": string("schema"), "entries": .int(table.value(at: ["entries"])?.intValue ?? 0), "sha256": string("sha256"),
        ]
        return Imported(id: id, name: table.value(at: ["name"])?.stringValue ?? id, entry: .object(entry),
                        options: Self.options(options), entries: table.value(at: ["entries"])?.intValue ?? 0,
                        oldMaxCodeLen: json.value(at: ["oldMaxCodeLen"])?.intValue ?? 0,
                        skipped: TableSkipped(json: json.value(at: ["skipped"])))
    }

    /// Copies and compiles a picked file into the user data folder. `taken`: the ids in use.
    func importTable(_ file: URL, language: InputLanguage, name: String, defaultName: String, number: Int,
                     taken: [String], sha256: String) async throws -> Imported {
        var arguments = ["import", file.path, "--lang", language.id, "--name", name, "--default-name", defaultName,
                         "--number", String(number), "--taken", taken.joined(separator: ",")]
        if !sha256.isEmpty { arguments += ["--sha256", sha256] }
        return try Self.imported(try await value(arguments))
    }

    /// Replaces a table's files by a new file's (same id and name; the old files go to the Trash).
    func reimport(id: String, file: URL, language: InputLanguage, name: String, shortCodeFirst: Bool,
                  sha256: String) async throws -> Imported {
        var arguments = ["reimport", id, file.path, "--lang", language.id, "--name", name,
                         "--short-code-first", shortCodeFirst ? "1" : "0"]
        if !sha256.isEmpty { arguments += ["--sha256", sha256] }
        return try Self.imported(try await value(arguments))
    }

    /// A table's files to the Trash (`forGood`: removed, for an import that was not kept). False when
    /// some of them stayed.
    func remove(id: String, forGood: Bool = false) async throws -> Bool {
        try await value([forGood ? "discard" : "delete", id]).value(at: ["filesRemoved"])?.boolValue ?? false
    }

    func info(_ language: InputLanguage, _ method: String, file: String? = nil) async throws -> TableInfo {
        var arguments = ["info", language.id, method]
        if let file, !file.isEmpty { arguments += ["--file", file] }
        return TableInfo(json: try await value(arguments))
    }

    /// The options the table's own file gives.
    func fileOptions(_ language: InputLanguage, _ method: String) async throws -> TableMethodOptions {
        guard let options = try await value(["reset", language.id, method]).value(at: ["options"]) else {
            throw TableToolError.noAnswer
        }
        return Self.options(options)
    }

    func words(_ language: InputLanguage, _ method: String) async throws -> [TableWord] {
        (try await value(["words", language.id, method]).value(at: ["words"])?.arrayValue ?? []).compactMap {
            guard let code = $0.value(at: ["code"])?.stringValue, let text = $0.value(at: ["text"])?.stringValue else { return nil }
            return TableWord(code: code, text: text)
        }
    }

    /// The code a word gets by the table's rule.
    func wordCode(_ language: InputLanguage, _ method: String, text: String) async throws -> String {
        // "--": a word that starts with "--" is not an option (table_tool.cc parse).
        try await value(["word-code", language.id, method, "--", text]).value(at: ["code"])?.stringValue ?? ""
    }

    /// Adds a user word (an empty code: by the rule). Its words after.
    func addWord(_ language: InputLanguage, _ method: String, text: String, code: String) async throws -> [TableWord] {
        var arguments = ["add-word", language.id, method]
        if !code.isEmpty { arguments += ["--code", code] }
        _ = try await value(arguments + ["--", text])
        return try await words(language, method)
    }

    func deleteWord(_ language: InputLanguage, _ method: String, _ word: TableWord) async throws -> [TableWord] {
        _ = try await value(["delete-word", language.id, method, "--", word.text, word.code])
        return try await words(language, method)
    }

    func exportTSV(_ language: InputLanguage, _ method: String, to out: URL) async throws {
        _ = try await value(["export-tsv", language.id, method, out.path])
    }

    /// Copies an imported table's source (and the files that came with it) to `out`: how many of
    /// those were not written (a file of that name is there, or writing failed).
    func exportOriginal(file: String, to out: URL) async throws -> Int {
        try await value(["export-original", file, out.path]).value(at: ["skipped"])?.intValue ?? 0
    }
}
