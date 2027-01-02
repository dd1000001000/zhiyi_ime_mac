// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A backend that keeps the configuration in memory. It behaves like the engine where it matters
// to the window: it merges patches (RFC 7386), normalises what it is given (a hook, `normalizer`),
// can be told to fail, and can hold a request so a test sees the window with a save in flight.
// It also answers the backup and word list requests (ControlRequester) the way the input method's
// services do, on the files of the paths it is given (below, "Requests").

import Foundation

actor FakeBackend: SettingsBackend {
    private(set) var config: JSONValue
    /// Every patch that reached `applyPatch`, in order (also the ones that failed).
    private(set) var receivedPatches: [JSONValue] = []
    private(set) var performedActions: [SettingsAction] = []
    private(set) var loadCount = 0

    private var infoValue = BackendInfo(version: "0.0.0-fake", build: "fake")
    private var failures: [SettingsError] = []         // for the next applyPatch calls, in order
    private var actionFailure: SettingsError?
    private var loadFailure: SettingsError?
    private var normalizer: (@Sendable (JSONValue) -> JSONValue)?
    private var handEdit: JSONValue?  // in the file, not in force yet: the next save reads it
    private var holding = false
    private var heldRequests: [CheckedContinuation<Void, Never>] = []
    private var receivedWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private var changeContinuations: [AsyncStream<JSONValue>.Continuation] = []
    // Requests (the extension at the end).
    /// Every backup and word list request, in order.
    private(set) var requests: [Request] = []
    private var requestFailures: [SettingsError] = []
    private var scriptedAnswers: [(kind: ControlRequestKind, answer: JSONValue)] = []
    private var holdingRequests = false
    private var backupProblems: BackupProblems = [:]
    var wordListStore: [WordListInfo] = []
    /// My words, oldest first (FakeMyWords.swift).
    var myWordStore: [MyWord] = []
    var guessedStore: [String: [(String, String)]] = [:]
    var nextListNumber = 0
    /// The alternatives of each list, and the mixed file that is open (FakeFollowers.swift).
    var groupStore: [String: [WordGroup]] = [:]
    var mixedStore: FakeMixedFile?
    var listRevision = 1
    /// Model plugins (FakePlugins.swift).
    var pluginStore = FakePluginStore()
    /// The notes of 高级模型 (FakeMemory.swift).
    var memoryStore = FakeMemoryStore()
    /// The voice sample (FakeOwnVoice.swift).
    var ownVoiceStore = FakeOwnVoiceStore()

    init(config: JSONValue = ConfigSchema.defaultDocument()) {
        self.config = config
    }

    // MARK: SettingsBackend

    func loadConfig() async throws -> JSONValue {
        loadCount += 1
        if let failure = loadFailure { throw failure }
        return config
    }

    func applyPatch(_ patch: JSONValue) async throws -> JSONValue {
        receivedPatches.append(patch)
        let ready = receivedWaiters.filter { receivedPatches.count >= $0.count }
        receivedWaiters.removeAll { receivedPatches.count >= $0.count }
        for waiter in ready { waiter.continuation.resume() }
        if holding {
            await withCheckedContinuation { heldRequests.append($0) }
        }
        if !failures.isEmpty {
            throw failures.removeFirst()
        }
        if let edit = handEdit { config = MergePatch.apply(edit, to: config) }
        handEdit = nil
        var merged = MergePatch.apply(patch, to: config)
        if let normalizer { merged = normalizer(merged) }
        config = merged
        return merged
    }

    func info() async throws -> BackendInfo { infoValue }

    func perform(_ action: SettingsAction) async throws {
        performedActions.append(action)
        if let failure = actionFailure { throw failure }
    }

    func changes() async -> AsyncStream<JSONValue> {
        let (stream, continuation) = AsyncStream<JSONValue>.makeStream()
        changeContinuations.append(continuation)
        return stream
    }

    // MARK: Scripting (tests and the app's `--fake-failures`)

    func setInfo(_ info: BackendInfo) { infoValue = info }
    /// A change of default.json by hand while the input method runs.
    func editFile(_ patch: JSONValue) { handEdit = patch }
    func setNormalizer(_ normalizer: (@Sendable (JSONValue) -> JSONValue)?) { self.normalizer = normalizer }
    func failNextPatches(_ errors: [SettingsError]) { failures = errors }
    func failNextAction(_ error: SettingsError?) { actionFailure = error }
    func failLoad(_ error: SettingsError?) { loadFailure = error }

    /// From now on `applyPatch` waits (after recording the patch) until `release()`.
    func hold() { holding = true }
    func release() {
        holding = false
        let requests = heldRequests
        heldRequests.removeAll()
        for request in requests { request.resume() }
    }
    /// Lets the requests that are held now go on, and keeps holding the ones that come next.
    func releaseHeld() {
        let requests = heldRequests
        heldRequests.removeAll()
        for request in requests { request.resume() }
    }
    var heldCount: Int { heldRequests.count }

    /// Returns when at least `count` patches reached the backend.
    func waitForPatches(_ count: Int) async {
        if receivedPatches.count >= count { return }
        await withCheckedContinuation { receivedWaiters.append((count, $0)) }
    }

    /// The configuration changed behind the window's back.
    func pushExternalChange(_ newConfig: JSONValue) {
        config = newConfig
        for continuation in changeContinuations { continuation.yield(newConfig) }
    }
}

// MARK: - Requests (ControlRequester)
//
// The backup and word list services of the input method, in memory, answering the JSON of
// user_backup_control.cc and word_list_control.cc. They read and write the files of the paths they
// are given, as the real services do, and record what they saw there when the request came (so a
// test sees that the staged copy was in place, under its own name). A backup file of the fake is a
// JSON object {"fake_backup":1,"summary":{...},"config":{...}}. A word list file is a word per line;
// a line starting with "~" is a word whose reading was worked out. Tests can script an answer, an
// error, or hold the next request until it is released or its task is cancelled.

extension FakeBackend: ControlRequester {
    struct Request: Sendable {
        var kind: ControlRequestKind
        var value: JSONValue
        var timeout: TimeInterval?
        /// The bytes of the file at the request's "path" when it came (nil: none there or no path).
        var file: Data?
    }

    func requestJSON(_ kind: ControlRequestKind, _ value: JSONValue, timeout: TimeInterval?) async throws -> JSONValue {
        let path = value.value(at: ["path"])?.stringValue
        requests.append(Request(kind: kind, value: value, timeout: timeout,
                                file: path.flatMap { FileManager.default.contents(atPath: $0) }))
        if holdingRequests {
            while holdingRequests { try await Task.sleep(nanoseconds: 1_000_000) }
        }
        if !requestFailures.isEmpty { throw requestFailures.removeFirst() }
        if let index = scriptedAnswers.firstIndex(where: { $0.kind == kind }) {
            return scriptedAnswers.remove(at: index).answer
        }
        let operation = value.value(at: ["operation"])?.stringValue ?? ""
        switch kind {
        case .userBackup: return backupAnswer(operation, path: path ?? "", components: value.value(at: ["components"])?.intValue ?? 0)
        case .wordList: return wordListAnswer(operation, request: value)
        case .lexicon: return .object(["operation": .string(operation), "succeeded": .bool(true), "error_code": .int(0)])
        case .plugin: return pluginAnswer(value)
        case .mcp: return mcpAnswer(operation, request: value)
        case .memory: return memoryStore.answer(value)
        case .uni: return uniAnswer(value)
        case .ownVoice: return ownVoiceAnswer(value)
        case .listTools: return listToolsAnswer(value)
        case .clearAppLanguages: return .object([:])
        }
    }

    /// The changes AI made (web_api_playground.cc sample_history): seven made-up ones.
    private func mcpAnswer(_ operation: String, request: JSONValue) -> JSONValue {
        guard operation == "history" else { return .object([:]) }
        let count = 7
        let skip = min(request.value(at: ["skip"])?.intValue ?? 0, count)
        let end = min(count, skip + (request.value(at: ["limit"])?.intValue ?? 5))
        let english = config.value(at: ["ui", "language"])?.stringValue == "en-US"
        let words = english ? ["Layout:", "Horizontal", "Vertical"] : ["排列:", "横排", "竖排"]
        let changes = (skip..<end).map { index -> JSONValue in
            let vertical = index % 2 != 0
            return .object([
                "time": .string("2026-12-22 14:0\(count - index):31"), "client": .string("claude-ai"),
                "method": .string("change_appearance"),
                "items": .array([.object([
                    "page": .string("skin"), "name": .string("style.layout"), "title": .string(words[0]),
                    "old": .string(vertical ? "horizontal" : "vertical"), "new": .string(vertical ? "vertical" : "horizontal"),
                    "old_text": .string(words[vertical ? 1 : 2]), "new_text": .string(words[vertical ? 2 : 1]),
                ])]),
            ])
        }
        return .object(["changes": .array(changes), "more": .int(count - end),
                        "last_connection": .object(["time": .string("2026-12-22 14:01:05"), "client": .string("claude-ai")])])
    }

    // MARK: Scripting

    /// The next request of `kind` is answered `answer` (whatever it asks).
    func scriptAnswer(_ kind: ControlRequestKind, _ answer: JSONValue) { scriptedAnswers.append((kind, answer)) }
    /// Every export and import from now on says that it left these out.
    func setBackupProblems(_ problems: BackupProblems) { backupProblems = problems }
    /// The next requests throw these, in order.
    func failNextRequests(_ errors: [SettingsError]) { requestFailures = errors }
    /// From now on a request waits (after it was recorded) until `releaseRequests()` or its task is
    /// cancelled (then it throws CancellationError).
    func holdRequests() { holdingRequests = true }
    func releaseRequests() { holdingRequests = false }
    func setWordLists(_ lists: [WordListInfo]) { wordListStore = lists }
    var wordListsKept: [WordListInfo] { wordListStore }

    // MARK: The services

    static let fakeAppVersion = "0.0.0-fake"
    static let fakeCreatedAt = "2026-12-07T06:30:00Z"

    private func failed(_ operation: String, _ code: Int, extra: [String: JSONValue] = [:]) -> JSONValue {
        var object: [String: JSONValue] = ["operation": .string(operation), "succeeded": .bool(false), "error_code": .int(code)]
        for (key, value) in extra { object[key] = value }
        return .object(object)
    }

    private func backupAnswer(_ operation: String, path: String, components: Int) -> JSONValue {
        func done(_ summary: JSONValue, _ extra: [String: JSONValue] = [:]) -> JSONValue {
            var object: [String: JSONValue] = ["operation": .string(operation), "succeeded": .bool(true), "error_code": .int(0),
                                               "summary": summary]
            if operation != "inspect", !backupProblems.isEmpty {
                object["problems"] = .object(backupProblems.mapValues { .array($0.map(JSONValue.string)) })
            }
            for (key, value) in extra { object[key] = value }
            return .object(object)
        }
        switch operation {
        case "export":
            let summary = JSONValue.object(["format_version": .int(1), "components": .int(components),
                                            "app_version": .string(Self.fakeAppVersion), "created_at_utc": .string(Self.fakeCreatedAt),
                                            "entry_count": .int(1), "total_size": .int(config.serialized().utf8.count)])
            let file = JSONValue.object(["fake_backup": .int(1), "summary": summary, "config": config])
            guard FileManager.default.createFile(atPath: path, contents: Data(file.serialized().utf8)) else {
                return failed(operation, Int(ENOENT))
            }
            return done(summary)
        case "inspect", "import":
            guard let data = FileManager.default.contents(atPath: path) else { return failed(operation, Int(ENOENT)) }
            guard let backup = try? JSONValue.parse(data), backup.value(at: ["fake_backup"]) == .int(1),
                  let summary = backup.value(at: ["summary"]), let saved = backup.value(at: ["config"]) else {
                return failed(operation, Int(EILSEQ))
            }
            if operation == "inspect" { return done(summary) }
            pushExternalChange(MergePatch.apply(saved, to: config))
            return done(summary, ["imported_count": .int(1), "skipped_count": .int(0)])
        default:
            return failed(operation, Int(EILSEQ))
        }
    }

    func readList(path: String) -> (WordListInfo, [(String, String)])? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        let name = (path as NSString).lastPathComponent
        let words = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
        let guessed = words.filter { $0.hasPrefix("~") }.map { (String($0.dropFirst()), "a li") }
        let english = !words.isEmpty && words.allSatisfy { $0.unicodeScalars.allSatisfy { $0.isASCII } }
        var info = WordListInfo()
        info.name = (name as NSString).deletingPathExtension
        info.fileName = name
        let lower = name.lowercased()
        info.format = lower.hasSuffix(".scel") ? "scel" : (lower.hasSuffix(".yaml") || lower.hasSuffix(".yml")) ? "rime"
            : english ? "english_text" : "pinyin_text"
        info.language = english ? "en" : "zh"
        info.read = words.count
        info.added = words.count
        info.pinyin = english ? 0 : words.count
        info.guessed = guessed.count
        return (info, guessed)
    }

    private func wordListAnswer(_ name: String, request: JSONValue) -> JSONValue {
        let operation = name.hasPrefix("source_") ? String(name.dropFirst("source_".count)) : name
        if let revision = request.value(at: ["revision"])?.stringValue, revision != String(listRevision) {
            return failed(operation, Int(ESTALE))
        }
        func done(_ extra: [String: JSONValue] = [:]) -> JSONValue {
            if !["list", "preview", "guessed", "query_words", "query_followers"].contains(operation) { listRevision += 1 }
            var object: [String: JSONValue] = ["operation": .string(operation), "succeeded": .bool(true), "error_code": .int(0),
                                               "revision": .string(String(listRevision)),
                                               "lists": .array(wordListStore.map { $0.fakeJSON(withFileName: false) })]
            for (key, value) in extra { object[key] = value }
            return .object(object)
        }
        let id = request.value(at: ["id"])?.stringValue ?? ""
        let index = wordListStore.firstIndex { $0.id == id }
        switch operation {
        case "list":
            return done()
        case "preview", "import":
            let path = request.value(at: ["path"])?.stringValue ?? ""
            guard WordListOps.extensionSupported((path as NSString).lastPathComponent) else {
                return failed(operation, WordListOps.errorExtension)
            }
            guard let (read, guessed) = readList(path: path) else { return failed(operation, Int(ENOENT)) }
            var info = read
            if info.read == 0 { return failed(operation, WordListOps.errorNoWords, extra: ["list": info.fakeJSON(withFileName: true)]) }
            if index == nil, !id.isEmpty { return failed(operation, Int(ENODATA)) }
            if index == nil, let same = wordListStore.first(where: { $0.fileName == info.fileName }) {
                return failed(operation, WordListOps.errorDuplicate, extra: ["existing_name": .string(same.name)])
            }
            if let index { (info.id, info.name, info.enabled) = (id, wordListStore[index].name, wordListStore[index].enabled) }
            if operation == "import", let index {
                info.importedAt = "2026-12-07 14:30"
                wordListStore[index] = info
                guessedStore[id] = guessed
                groupStore[id] = nil
            } else if operation == "import" {
                nextListNumber += 1
                info.id = "list-\(nextListNumber)"
                info.importedAt = "2026-12-07 14:30"
                wordListStore.append(info)
                guessedStore[info.id] = guessed
            }
            return done(["list": info.fakeJSON(withFileName: true), "fingerprint": .string("f\(info.read)")])
        case "set_enabled" where id == FollowerOps.allMyWords:
            for index in wordListStore.indices where wordListStore[index].isMyWords {
                wordListStore[index].enabled = request.value(at: ["enabled"])?.boolValue ?? true
            }
            return done()
        case "remove" where id == FollowerOps.allMyWords:
            wordListStore.removeAll(where: \.isMyWords)
            myWordStore = []
            for mine in WordListOps.myWordsIDs { groupStore[mine] = nil }
            return done()
        case "set_enabled":
            guard let index else { return failed(operation, Int(ENODATA)) }
            wordListStore[index].enabled = request.value(at: ["enabled"])?.boolValue ?? true
            return done()
        case "remove":
            guard let index else { return failed(operation, Int(ENODATA)) }
            if wordListStore[index].isMyWords { myWordStore.removeAll { "my-\($0.language)" == id } }
            wordListStore.remove(at: index)
            groupStore[id] = nil
            return done()
        case "query_followers", "set_followers":
            guard index != nil || id == FollowerOps.myList else { return failed(operation, Int(ENODATA)) }
            guard let extra = followersAnswer(operation, id: id, request: request) else { return failed(operation, Int(ENODATA)) }
            return done(extra)
        case "guessed":
            guard index != nil else { return failed(operation, Int(ENODATA)) }
            return done(["words": .array((guessedStore[id] ?? []).map { .array([.string($0.0), .string($0.1)]) })])
        case "preview_words", "add_words", "query_words", "set_reading", "remove_words":
            return myWordsAnswer(operation, request: request)
        default:
            return failed(operation, Int(EILSEQ))
        }
    }
}

extension WordListInfo {
    /// info_json of word_list_control.cc.
    func fakeJSON(withFileName: Bool) -> JSONValue {
        var object: [String: JSONValue] = [
            "id": .string(id), "name": .string(name), "format": .string(format), "language": .string(language),
            "imported_at": .string(importedAt), "enabled": .bool(enabled), "read": .int(read), "added": .int(added),
            "existing": .int(existing), "invalid": .int(invalid), "pinyin": .int(pinyin), "wubi": .int(wubi), "guessed": .int(guessed),
        ]
        for (key, count) in [("groups", groups), ("followers", followers), ("positions", positions)] where count > 0 {
            object[key] = .int(count)
        }
        if followersUnavailable { object["followers_unavailable"] = .bool(true) }
        if withFileName {
            object["file_name"] = .string(fileName)
            object["skips"] = .array(skips.map { .array([.string($0.reason), .int($0.count), .string($0.example)]) })
            object["missing_tables"] = .array(missingTables.map(JSONValue.string))
            if unusedPinyin.count > 0 { object["unused_pinyin"] = .array([.int(unusedPinyin.count), .string(unusedPinyin.example)]) }
        }
        return .object(object)
    }
}
