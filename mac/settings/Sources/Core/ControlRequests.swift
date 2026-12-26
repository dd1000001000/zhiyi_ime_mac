// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The typed one-request calls of the control channel that the Dictionaries page (backup) and the
// Word lists page need: the JSON of ipc/src/user_backup_control.cc and word_list_control.cc,
// written again in Swift (the interop tests compare it with the C++ codecs).
//
//   kUserBackupRequest  {"operation":"inspect","path":P}
//                       {"operation":"export"|"import","path":P,"components":C}
//   kWordListRequest    {"operation":"list"} {"operation":"preview"|"import","path":P}
//                       {"operation":"set_enabled","id":I,"enabled":B} {"operation":"remove"|"guessed","id":I}
//                       (the My words operations of kWordListRequest: MyWords.swift)
//   kMcpRequest         {"operation":"history","skip":S,"limit":L}   the changes AI made, for the
//                       Playground page (server/src/mcp_service.cc). The other operations of it are
//                       zhiyi-mcp's: this program never sends them.
//   kMemoryRequest      the notes of 高级模型: MemoryClient.swift
//   kUniRequest         its server and the speed test: UniService.swift
//
// A backend that can carry them is a `ControlRequester` (SocketBackend over the socket, FakeBackend
// in memory); the operations themselves are written once, in the extension below, so the window
// logic, the fake and the socket all go through the same encoding and decoding.
//
// The paths are of the staging area (StagingArea.swift): the input method never opens a file the
// user picked in a folder of the privacy rules (Desktop, Documents, Downloads).

import Foundation

/// Something that answers the one-request calls (`SocketBackend.requestJSON`).
protocol ControlRequester: Sendable {
    /// Sends `value` as a request of `kind` and returns the answer's JSON. `timeout` nil: the
    /// backend's default answer time.
    func requestJSON(_ kind: ControlRequestKind, _ value: JSONValue, timeout: TimeInterval?) async throws -> JSONValue
}

/// What a backup holds (user_backup.h UserBackupSummary).
struct BackupSummary: Equatable, Sendable {
    var formatVersion: Int
    var components: Int
    var appVersion: String
    var createdAtUTC: String
    var entryCount: Int
    var totalSize: Int
}

/// What an export or an import left out, by reason (user_backup.h UserBackupProblems): the names of
/// each, at most 20 and then "…".
typealias BackupProblems = [String: [String]]

struct BackupExportResult: Equatable, Sendable {
    var summary: BackupSummary
    var problems: BackupProblems = [:]
}

struct BackupImportResult: Equatable, Sendable {
    var summary: BackupSummary
    var importedCount: Int
    var skippedCount: Int
    var problems: BackupProblems = [:]

    /// The backup brought model plugins (data_services.cc import_backup): they wait to be allowed here.
    var plugins: Bool { summary.components & BackupOps.pluginsComponent != 0 }
}

/// Words of a file left out for one reason (word_list_control.h WordListSkipInfo).
struct WordListSkip: Equatable, Sendable {
    /// format / unreadable / language / no_pinyin / code / text / repeated.
    var reason: String = ""
    var count = 0
    /// One of them, as the file has it.
    var example: String = ""
}

/// A kept word list, or the file a preview read (word_list_control.h WordListInfo).
struct WordListInfo: Equatable, Sendable, Identifiable {
    var id: String = ""
    var name: String = ""
    var fileName: String = ""
    var format: String = ""
    var language: String = ""
    var importedAt: String = ""
    var enabled = true
    var read = 0
    var added = 0
    var existing = 0
    var invalid = 0
    var pinyin = 0
    var wubi = 0
    var guessed = 0
    // Of the file of a preview or an import only (Windows 1.9.3).
    var skips: [WordListSkip] = []
    /// Tables a Rime dictionary names that were not found; at most 10 and then "…".
    var missingTables: [String] = []
    /// Words that come in, or are known, without the file's pinyin (no reason).
    var unusedPinyin = WordListSkip()

    /// My words (我的词表): the lists made from words typed in, not from a file.
    var isMyWords: Bool { WordListOps.myWordsIDs.contains(id) }
}

/// A word list request the input method answered "failed": its code (an errno of
/// control_error_codes.h or a kWordListError* value) and what the message needs.
struct WordListRefusal: Error, Equatable, Sendable {
    var code: Int
    /// kWordListErrorDuplicate: the list made from the same file.
    var existingName: String = ""
    /// The language of the file (kWordListErrorTooMany says which kind is full).
    var language: String = ""
    /// A reading refused (set_reading): why, as MyWordLine.problem.
    var problem: String = ""
    /// What the file held: why there is no word to import (kWordListErrorNoWords, ...NothingNew).
    var list = WordListInfo()
}

enum BackupOps {
    /// kPortableUserBackupComponents (user_backup.h): settings, user lexicon, candidate order,
    /// learning, disabled system words, word lists, phrases, and the folders of the imported
    /// tables, the schemes, the skins and the model plugins; not the settings of this computer.
    static let portableComponents = 0b1111_1101_1111
    /// UserBackupComponent::kPlugins.
    static let pluginsComponent = 1 << 11
    /// An export without the model plugins ("without plugins", and the backup taken before an
    /// import: the import keeps this computer's plugins).
    static let withoutPlugins = portableComponents & ~pluginsComponent
    /// Over this the export asks whether to take the plugins (dictionary.js ASK_PLUGINS_BYTES).
    static let askPluginsBytes = 50 * 1024 * 1024
    /// settings/editor_backup.cc kBackupTimeoutMs: a large user lexicon takes a while to merge.
    static let timeout: TimeInterval = 60
    /// macOS: the answer time of an export that takes more than askPluginsBytes of plugins, and of
    /// an import of a backup over that size (gigabytes of plugins take longer than a minute).
    static let largeTimeout: TimeInterval = 30 * 60
    /// The extension of a backup file.
    static let fileExtension = "zhiyi-backup"
    /// The longest path a request may carry (user_backup_control.cc, word_list_control.cc).
    static let maxPathBytes = 32768
}

enum WordListOps {
    /// word_list.h kMyChineseWordListId, kMyEnglishWordListId.
    static let myWordsIDs: Set<String> = ["my-zh", "my-en"]
    /// word_list.h kMaxWordListsPerLanguage.
    static let maxListsPerLanguage = 64
    /// word_list_control.cc: an id is at most 64 bytes.
    static let maxIDBytes = 64

    // word_list_control.h: the codes beside the errno values.
    static let errorFormat = 0x2000_0001
    static let errorNoWords = 0x2000_0002
    static let errorNoPinyin = 0x2000_0003
    static let errorTooLarge = 0x2000_0004
    static let errorNothingNew = 0x2000_0005
    static let errorTooMany = 0x2000_0006
    static let errorDuplicate = 0x2000_0007
    static let errorStorage = 0x2000_0008
    static let errorExtension = 0x2000_0009

    /// The extensions the input method reads (word_list_extension_supported); the open dialog's
    /// filter too.
    static let extensions = ["scel", "yaml", "yml", "txt", "csv", "tsv"]

    /// word_list_extension_supported (engine/src/word_list_read.cc): what the input method reads.
    /// The page refuses other files before anything is copied or sent (as editor_word_list_panel.cc).
    static func extensionSupported(_ fileName: String) -> Bool {
        // Byte by byte, ASCII letters lowered (std::tolower in the C locale).
        let name = fileName.utf8.map { $0 >= 0x41 && $0 <= 0x5a ? $0 + 0x20 : $0 }
        return extensions.contains { suffix in
            let tail = Array(("." + suffix).utf8)
            return name.count >= tail.count && Array(name.suffix(tail.count)) == tail
        }
    }
}

extension ControlRequester {
    // MARK: Backup (kUserBackupRequest)

    func inspectBackup(path: String, timeout: TimeInterval = BackupOps.timeout) async throws -> BackupSummary {
        let result = try await backupRequest("inspect", path: path, components: nil, timeout: timeout)
        return try Self.summary(of: result)
    }

    func exportBackup(path: String, components: Int = BackupOps.portableComponents,
                      timeout: TimeInterval = BackupOps.timeout) async throws -> BackupExportResult {
        let result = try await backupRequest("export", path: path, components: components, timeout: timeout)
        return BackupExportResult(summary: try Self.summary(of: result), problems: try Self.problems(of: result))
    }

    func importBackup(path: String, components: Int = BackupOps.portableComponents,
                      timeout: TimeInterval = BackupOps.timeout) async throws -> BackupImportResult {
        let result = try await backupRequest("import", path: path, components: components, timeout: timeout)
        return BackupImportResult(summary: try Self.summary(of: result),
                                  importedCount: try Self.count(result, "imported_count"),
                                  skippedCount: try Self.count(result, "skipped_count"),
                                  problems: try Self.problems(of: result))
    }

    private func backupRequest(_ operation: String, path: String, components: Int?, timeout: TimeInterval) async throws -> JSONValue {
        try Self.checkPath(path)
        var request: [String: JSONValue] = ["operation": .string(operation), "path": .string(path)]
        if let components { request["components"] = .int(components) }
        let result = try await requestJSON(.userBackup, .object(request), timeout: timeout)
        try Self.checkHead(result, operation: operation)
        if result.value(at: ["succeeded"]) == .bool(true) { return result }
        let code = result.value(at: ["error_code"])?.intValue ?? 0
        throw code == 0 ? SettingsError.rejected : SettingsError.serverError(Int32(truncatingIfNeeded: code))
    }

    // MARK: Word lists (kWordListRequest)

    /// Every kept list (My words included).
    func wordLists() async throws -> [WordListInfo] {
        try Self.lists(of: try await wordListRequest(["operation": .string("list")]))
    }

    /// Reads and resolves the file at `path`; keeps nothing.
    func previewWordList(path: String) async throws -> WordListInfo {
        try Self.checkPath(path)
        let result = try await wordListRequest(["operation": .string("preview"), "path": .string(path)])
        return try Self.info(result.value(at: ["list"]) ?? .object([:]))
    }

    /// Imports the file at `path` as a new, enabled list; returns every kept list.
    func importWordList(path: String) async throws -> [WordListInfo] {
        try Self.checkPath(path)
        return try Self.lists(of: try await wordListRequest(["operation": .string("import"), "path": .string(path)]))
    }

    func setWordList(id: String, enabled: Bool) async throws -> [WordListInfo] {
        try Self.checkID(id)
        return try Self.lists(of: try await wordListRequest(["operation": .string("set_enabled"), "id": .string(id),
                                                             "enabled": .bool(enabled)]))
    }

    func removeWordList(id: String) async throws -> [WordListInfo] {
        try Self.checkID(id)
        return try Self.lists(of: try await wordListRequest(["operation": .string("remove"), "id": .string(id)]))
    }

    /// The words of a list whose pinyin was worked out: (text, pinyin "a li").
    func guessedReadings(id: String) async throws -> [(text: String, pinyin: String)] {
        try Self.checkID(id)
        let result = try await wordListRequest(["operation": .string("guessed"), "id": .string(id)])
        guard let words = result.value(at: ["words"]) else { return [] }
        guard let items = words.arrayValue else { throw SettingsError.malformedReply("\"words\" is not an array") }
        return try items.map { item in
            guard let pair = item.arrayValue, pair.count == 2, let text = pair[0].stringValue, let pinyin = pair[1].stringValue else {
                throw SettingsError.malformedReply("a word is not [text, pinyin]")
            }
            return (text, pinyin)
        }
    }

    func wordListRequest(_ request: [String: JSONValue]) async throws -> JSONValue {
        let operation = request["operation"]?.stringValue ?? ""
        let result = try await requestJSON(.wordList, .object(request), timeout: nil)
        try Self.checkHead(result, operation: operation)
        if result.value(at: ["succeeded"]) == .bool(true) { return result }
        let list = try result.value(at: ["list"]).map(Self.info) ?? WordListInfo()
        throw WordListRefusal(code: result.value(at: ["error_code"])?.intValue ?? 0,
                              existingName: result.value(at: ["existing_name"])?.stringValue ?? "", language: list.language,
                              problem: result.value(at: ["problem"])?.stringValue ?? "", list: list)
    }

    // MARK: The changes AI made (kMcpRequest)

    /// The changes after the newest `skip`, at most `limit` (and at most what the input method gives
    /// in one answer). An answer without a list of changes is no answer.
    func mcpHistory(skip: Int, limit: Int) async throws -> McpHistory {
        let request: JSONValue = .object(["operation": .string("history"), "skip": .int(skip), "limit": .int(limit)])
        let answer = try await requestJSON(.mcp, request, timeout: McpKeys.historyTimeout)
        guard let changes = answer.value(at: ["changes"])?.arrayValue else {
            throw SettingsError.malformedReply("no \"changes\"")
        }
        func text(_ object: JSONValue, _ key: String) -> String { object.value(at: [key])?.stringValue ?? "" }
        let last = answer.value(at: ["last_connection"]).flatMap { value in
            value.isObject ? McpConnection(time: text(value, "time"), client: text(value, "client")) : nil
        }
        return McpHistory(
            changes: changes.map { change in
                McpChange(time: text(change, "time"), client: text(change, "client"), method: text(change, "method"),
                          items: (change.value(at: ["items"])?.arrayValue ?? []).map { item in
                              McpChangeItem(page: text(item, "page"), name: text(item, "name"), title: text(item, "title"),
                                            oldText: text(item, "old_text"), newText: text(item, "new_text"))
                          })
            },
            more: max(0, answer.value(at: ["more"])?.intValue ?? 0), lastConnection: last)
    }

    // MARK: Decoding (the rules of decode_user_backup_result / decode_word_list_result)

    private static func checkPath(_ path: String) throws {
        guard !path.isEmpty, path.utf8.count <= BackupOps.maxPathBytes else { throw SettingsError.errno(ENAMETOOLONG, path: path) }
    }

    private static func checkID(_ id: String) throws {
        guard !id.isEmpty, id.utf8.count <= WordListOps.maxIDBytes else { throw SettingsError.errno(EINVAL) }
    }

    /// operation (the request's), succeeded (a boolean) and error_code (a number >= 0).
    private static func checkHead(_ result: JSONValue, operation: String) throws {
        guard result.isObject else { throw SettingsError.malformedReply("the answer is not an object") }
        guard result.value(at: ["operation"])?.stringValue == operation else {
            throw SettingsError.malformedReply("the answer is not for \"\(operation)\"")
        }
        guard result.value(at: ["succeeded"])?.boolValue != nil else { throw SettingsError.malformedReply("no \"succeeded\"") }
        guard let code = result.value(at: ["error_code"])?.intValue, code >= 0 else {
            throw SettingsError.malformedReply("no \"error_code\"")
        }
    }

    private static func count(_ object: JSONValue, _ key: String) throws -> Int {
        guard let value = object.value(at: [key]) else { return 0 }
        guard let number = value.intValue, number >= 0 else { throw SettingsError.malformedReply("\"\(key)\" is not a count") }
        return number
    }

    /// The array of texts `value` is.
    private static func strings(_ value: JSONValue, _ what: String) throws -> [String] {
        guard let items = value.arrayValue else { throw SettingsError.malformedReply("\"\(what)\" is not an array") }
        return try items.map {
            guard let text = $0.stringValue else { throw SettingsError.malformedReply("\"\(what)\" holds something that is not text") }
            return text
        }
    }

    /// "problems" of a backup answer, which is left out when there is none.
    private static func problems(of result: JSONValue) throws -> BackupProblems {
        guard let value = result.value(at: ["problems"]) else { return [:] }
        guard let reasons = value.objectValue else { throw SettingsError.malformedReply("\"problems\" is not an object") }
        return try reasons.mapValues { try strings($0, "problems") }
    }

    /// [reason, count, example], or without a reason [count, example].
    private static func skip(_ value: JSONValue, hasReason: Bool) throws -> WordListSkip {
        let parts = value.arrayValue ?? []
        let at = hasReason ? 1 : 0
        guard parts.count > at + 1, let count = parts[at].intValue, count >= 0, let example = parts[at + 1].stringValue,
              let reason = hasReason ? parts[0].stringValue : "" else {
            throw SettingsError.malformedReply("words left out are not [reason, count, example]")
        }
        return WordListSkip(reason: reason, count: count, example: example)
    }

    private static func string(_ object: JSONValue, _ key: String) throws -> String {
        guard let value = object.value(at: [key]) else { throw SettingsError.malformedReply("no \"\(key)\"") }
        guard let text = value.stringValue else { throw SettingsError.malformedReply("\"\(key)\" is not text") }
        return text
    }

    /// A summary must be complete (the C++ decoder reads it with .at()).
    private static func summary(of result: JSONValue) throws -> BackupSummary {
        guard let summary = result.value(at: ["summary"]), summary.isObject else {
            throw SettingsError.malformedReply("no \"summary\"")
        }
        func number(_ key: String) throws -> Int {
            guard let value = summary.value(at: [key])?.intValue, value >= 0 else {
                throw SettingsError.malformedReply("summary \"\(key)\" is missing")
            }
            return value
        }
        return BackupSummary(formatVersion: try number("format_version"), components: try number("components"),
                             appVersion: try string(summary, "app_version"), createdAtUTC: try string(summary, "created_at_utc"),
                             entryCount: try number("entry_count"), totalSize: try number("total_size"))
    }

    private static func lists(of result: JSONValue) throws -> [WordListInfo] {
        guard let lists = result.value(at: ["lists"]) else { return [] }
        guard let items = lists.arrayValue else { throw SettingsError.malformedReply("\"lists\" is not an array") }
        return try items.map(info)
    }

    /// parse_info: a member that is missing takes its default; one of another type is an error
    /// (nlohmann's value() throws on it, so the C++ decoder refuses the answer too).
    static func info(_ object: JSONValue) throws -> WordListInfo {
        guard object.isObject else { throw SettingsError.malformedReply("a list is not an object") }
        func text(_ key: String) throws -> String { object.value(at: [key]) == nil ? "" : try string(object, key) }
        var info = WordListInfo()
        info.id = try text("id")
        info.name = try text("name")
        info.fileName = try text("file_name")
        info.format = try text("format")
        info.language = try text("language")
        info.importedAt = try text("imported_at")
        if let enabled = object.value(at: ["enabled"]) {
            guard let flag = enabled.boolValue else { throw SettingsError.malformedReply("\"enabled\" is not a boolean") }
            info.enabled = flag
        }
        info.read = try count(object, "read")
        info.added = try count(object, "added")
        info.existing = try count(object, "existing")
        info.invalid = try count(object, "invalid")
        info.pinyin = try count(object, "pinyin")
        info.wubi = try count(object, "wubi")
        info.guessed = try count(object, "guessed")
        if let skips = object.value(at: ["skips"]) {
            guard let items = skips.arrayValue else { throw SettingsError.malformedReply("\"skips\" is not an array") }
            info.skips = try items.map { try skip($0, hasReason: true) }
        }
        if let tables = object.value(at: ["missing_tables"]) { info.missingTables = try strings(tables, "missing_tables") }
        if let unused = object.value(at: ["unused_pinyin"]) { info.unusedPinyin = try skip(unused, hasReason: false) }
        return info
    }
}

extension SocketBackend: ControlRequester {}
