// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the backup card (Dictionaries page) and the Word lists page do, apart from the views so that
// it is tested: settings/editor_backup.cc and editor_word_list_panel.cc on top of the typed requests
// (ControlRequests.swift) and the staging area (StagingArea.swift). The views (App/BackupViews.swift,
// App/WordListViews.swift) show the file dialogs and the prompts and call these; the prompts are
// state here, so a test sees every question the user would be asked.
//
// Backup (editor_backup.cc):
//   Export…  save what is not saved yet (`ConfigModel.flush`: the backup holds what is saved; there
//            is no "apply first" question on macOS, the window saves by itself; a save that fails
//            stops the export, as on Windows), ask where (NSSavePanel: the last folder used,
//            else Documents; the name <backup.file_prefix><YYYYMMDD-HHMM>.zhiyi-backup, " (2)" and
//            so on when taken), the input method writes it into the staging area (under the fixed
//            name StagingArea.exportSlotName), the file is moved there under the chosen name,
//            "exported to <path>" with Show in Finder.
//   Import…  pick the file (NSOpenPanel, the last folder), copy it to the staging area, inspect it
//            (version, time, size in the question), ask; then "back up first?" (Back Up First… is
//            the export above, and a cancelled or failed export cancels the import), import, read
//            the configuration again, "imported". Errors: ENOENT missing, EADDRINUSE hotkey taken,
//            EILSEQ invalid, anything else failed (as editor_backup.cc maps the Win32 codes).
// Word lists (editor_word_list_panel.cc): list, enable/disable (the switch goes back on failure),
//   remove (asked first), the readings worked out, import (extension checked here first, copied to
//   the staging area, previewed: nothing new is a notice, else the question; then imported).
//   My words is one row for its two lists (my-zh, my-en): enabled and removed together. Adding and
//   editing its words: MyWordsLogic.swift.

import Foundation

/// A text of the strings files with its values, resolved when it is shown (so the logic is tested
/// without a language, and the text follows a change of the interface language).
indirect enum LocalText: Equatable, Sendable {
    case key(String, args: [String] = [], named: [String: LocalText] = [:])
    case literal(String)
    /// The parts with `separator` between them.
    case joined([LocalText], separator: String)
    /// The message of an error (ErrorMessages).
    case failure(SettingsError)
    /// A message that comes in both languages (zhiyi-skin, the input method): the interface's one.
    case byLanguage(chinese: LocalText, english: LocalText)
    /// A text of the strings files whose {0}, {1}... are texts themselves.
    case filled(String, [LocalText])
    /// The text up to its first "（" or " (" (short_name of web_api_models.cc: a built-in model's
    /// name without its size and kind).
    case shortName(LocalText)

    func resolve(_ strings: UIStrings) -> String {
        switch self {
        case let .key(key, args, named): return strings.format(key, args, named: named.mapValues { $0.resolve(strings) })
        case let .literal(text): return text
        case let .joined(parts, separator): return parts.map { $0.resolve(strings) }.joined(separator: separator)
        case let .failure(error): return ErrorMessages.text(for: error, strings: strings)
        case let .byLanguage(chinese, english): return (strings.language.hasPrefix("zh") ? chinese : english).resolve(strings)
        case let .filled(key, args): return strings.format(key, args.map { $0.resolve(strings) })
        case let .shortName(text): return Self.short(text.resolve(strings))
        }
    }

    static func short(_ text: String) -> String {
        let cut = [text.range(of: "（"), text.range(of: " (")].compactMap { $0 }.min { $0.lowerBound < $1.lowerBound }
        return cut.map { String(text[..<$0.lowerBound]) } ?? text
    }

    /// The parts, one per line.
    static func lines(_ parts: [LocalText]) -> LocalText { .joined(parts, separator: "\n") }

    /// The key of the text (tests: which message it is).
    var key: String? {
        if case let .key(key, _, _) = self { return key }
        if case let .filled(key, _) = self { return key }
        if case let .failure(error) = self { return ErrorMessages.message(for: error).key }
        return nil
    }
}

/// Where the last backup went or came from (editor_backup.cc keeps it in backup-state.json; the
/// app keeps it in its own defaults).
@MainActor
protocol FolderMemory: AnyObject {
    var lastBackupFolder: URL? { get set }
}

@MainActor
final class DefaultsFolderMemory: FolderMemory {
    static let key = "backup.lastFolder"
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    var lastBackupFolder: URL? {
        get { defaults.string(forKey: Self.key).map { URL(fileURLWithPath: $0, isDirectory: true) } }
        set { defaults.set(newValue?.path, forKey: Self.key) }
    }
}

@MainActor
final class InMemoryFolderMemory: FolderMemory {
    var lastBackupFolder: URL?
    init(_ folder: URL? = nil) { lastBackupFolder = folder }
}

enum BackupNaming {
    /// YYYYMMDD-HHMM in `timeZone` (GetLocalTime).
    static func stamp(_ date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return String(format: "%04d%02d%02d-%02d%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0)
    }

    /// <prefix><stamp>.zhiyi-backup, or <prefix><stamp> (2).zhiyi-backup and so on while `taken`
    /// says the name is used (new_backup_path).
    static func name(prefix: String, date: Date, timeZone: TimeZone, taken: (String) -> Bool) -> String {
        let base = prefix + stamp(date, timeZone: timeZone)
        var name = base + "." + BackupOps.fileExtension
        var number = 2
        while taken(name) && number < 10_000 {
            name = base + " (\(number))." + BackupOps.fileExtension
            number += 1
        }
        return name
    }
}

enum BackupText {
    /// "2026-10-07T06:30:00Z" as local time "2026-10-07 14:30"; anything else as it is
    /// (local_time_text).
    static func localTime(_ utc: String, timeZone: TimeZone) -> String {
        let parts = utc.split(whereSeparator: { "-T:Z".contains($0) })
        guard utc.hasSuffix("Z"), parts.count == 6, let numbers = Optional(parts.compactMap { Int($0) }), numbers.count == 6 else {
            return utc
        }
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(identifier: "UTC")!
        let components = DateComponents(year: numbers[0], month: numbers[1], day: numbers[2],
                                        hour: numbers[3], minute: numbers[4], second: numbers[5])
        guard let date = utcCalendar.date(from: components) else { return utc }
        var local = Calendar(identifier: .gregorian)
        local.timeZone = timeZone
        let c = local.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return String(format: "%04d-%02d-%02d %02d:%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0)
    }

    /// "12 KB" (rounded up) under 1 MB, else "3.4 MB" (size_text).
    static func size(_ bytes: Int) -> String {
        if bytes < 1024 * 1024 { return "\((bytes + 1023) / 1024) KB" }
        return String(format: "%.1f MB", Double(bytes) / (1024 * 1024))
    }
}

enum UserFileMessages {
    /// What a failed backup import means (editor_backup.cc): a refusal by its code, a connection
    /// problem by ErrorMessages.
    static func importFailure(_ error: Error) -> LocalText {
        switch error {
        case SettingsError.serverError(ENOENT): return .key("backup.import_missing")
        case SettingsError.serverError(EADDRINUSE): return .key("backup.import_hotkey")
        case SettingsError.serverError(EILSEQ): return .key("backup.import_invalid")
        case SettingsError.serverError, SettingsError.rejected, SettingsError.malformedReply: return .key("backup.import_failed")
        default: return .failure(ConfigModel.settingsErrorNonisolated(error))
        }
    }

    /// An inspect the input method refused: the file is not a backup it can read.
    static func inspectFailure(_ error: Error) -> LocalText {
        switch error {
        case SettingsError.serverError, SettingsError.rejected, SettingsError.malformedReply: return .key("backup.import_invalid")
        default: return .failure(ConfigModel.settingsErrorNonisolated(error))
        }
    }

    /// An export the input method refused, or a file that could not be moved (its path in the text).
    static func exportFailure(_ error: Error) -> LocalText {
        switch error {
        case SettingsError.serverError, SettingsError.rejected, SettingsError.malformedReply: return .key("backup.export_failed")
        default: return .failure(ConfigModel.settingsErrorNonisolated(error))
        }
    }

    /// Why a word list file was not imported (import_error_text).
    static func wordListImportFailure(_ error: Error) -> LocalText {
        guard let refusal = error as? WordListRefusal else {
            if case SettingsError.malformedReply = error { return .key("wordlists.error_failed") }
            return .failure(ConfigModel.settingsErrorNonisolated(error))
        }
        switch refusal.code {
        case WordListOps.errorDuplicate:
            return .key("wordlists.error_duplicate", named: ["name": .literal(refusal.existingName)])
        case WordListOps.errorTooMany:
            return .key(refusal.language == "en" ? "wordlists.error_too_many_en" : "wordlists.error_too_many_zh",
                        named: ["count": .literal(String(WordListOps.maxListsPerLanguage))])
        case WordListOps.errorStorage: return .key("wordlists.error_storage")
        case WordListOps.errorExtension: return .key("wordlists.error_extension")
        case WordListOps.errorFormat: return .key("wordlists.error_format")
        case WordListOps.errorNoWords: return .key("wordlists.error_no_words")
        case WordListOps.errorNoPinyin: return .key("wordlists.error_no_pinyin")
        case WordListOps.errorTooLarge: return .key("wordlists.error_too_large")
        case WordListOps.errorNothingNew: return .key("wordlists.error_nothing_new")
        case Int(ENOENT): return .key("wordlists.error_open")  // ERROR_OPEN_FAILED on Windows
        default: return .key("wordlists.error_failed")
        }
    }

    /// A list that could not be enabled, disabled or removed (`fallback`), or read (error_load).
    static func wordListFailure(_ error: Error, fallback: String) -> LocalText {
        if let refusal = error as? WordListRefusal {
            return .key(refusal.code == WordListOps.errorStorage ? "wordlists.error_storage" : fallback)
        }
        if case SettingsError.malformedReply = error { return .key(fallback) }
        return .failure(ConfigModel.settingsErrorNonisolated(error))
    }
}

extension ConfigModel {
    /// `settingsError` for callers off the main actor.
    nonisolated static func settingsErrorNonisolated(_ error: Error) -> SettingsError {
        if let known = error as? SettingsError { return known }
        if error is CancellationError { return .timedOut }
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain { return .errno(Int32(truncatingIfNeeded: ns.code)) }
        return .malformedReply(ns.localizedDescription)
    }
}

/// Runs blocking file work off the main actor.
func detachedWork<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await Task.detached(priority: .userInitiated) { try work() }.value
}

// MARK: - Backup

@MainActor
final class BackupController: ObservableObject {
    enum Prompt: Equatable {
        /// The inspected backup: import it? (backup.import_confirm)
        case confirmImport(LocalText)
        /// Back up the current data first? (Back Up First… / Import Without Backup / Cancel)
        case backupFirst
        case exported(path: String)
        case imported
        /// The imported settings show translations whose language packs are not here: go to the
        /// Learning page? (backup.packs_missing)
        case packsMissing(LocalText)
        case failed(LocalText)
    }

    @Published var prompt: Prompt?
    @Published private(set) var busy = false
    /// Asked which language packs are installed (UserFiles sets it); nil: nothing is asked.
    weak var packs: PackController?
    /// The question about missing packs being prepared (the tests wait for it).
    private(set) var packsCheck: Task<Void, Never>?

    let requester: any ControlRequester
    let staging: StagingArea
    let folders: FolderMemory
    let model: ConfigModel
    var now: () -> Date = { Date() }
    var timeZone = TimeZone.current
    /// The answer time of the backup requests (editor_backup.cc: 60 s).
    var timeout = BackupOps.timeout
    /// The folder of the first export (Documents).
    var defaultFolder: URL

    /// The backup to import, copied to the staging area, between the questions.
    private(set) var pending: StagingArea.Item?

    init(requester: any ControlRequester, staging: StagingArea, folders: FolderMemory, model: ConfigModel,
         defaultFolder: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)) {
        self.requester = requester
        self.staging = staging
        self.folders = folders
        self.model = model
        self.defaultFolder = defaultFolder
    }

    /// The folder the file dialogs start in: the last one used while it is a folder, else Documents.
    var startFolder: URL {
        if let folder = folders.lastBackupFolder {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue {
                return folder
            }
        }
        return defaultFolder
    }

    /// The name the save dialog proposes in `folder` (`prefix` is backup.file_prefix).
    func proposedName(prefix: String, in folder: URL) -> String {
        BackupNaming.name(prefix: prefix, date: now(), timeZone: timeZone) {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
    }

    /// Export…: the user chose `destination` in the save dialog.
    func export(to destination: URL) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        switch await exportFile(to: destination) {
        case .done: prompt = .exported(path: destination.path)
        case .cancelled: prompt = nil
        case let .failed(text): prompt = .failed(text)
        }
    }

    private enum Outcome { case done, cancelled, failed(LocalText) }

    /// The export itself (Export…, and Back Up First… of an import).
    private func exportFile(to destination: URL) async -> Outcome {
        // The backup holds what is saved: what the window has not saved yet goes first. When that
        // save fails nothing is exported (editor_backup.cc stops when save_config fails): the
        // backup would not hold what the window shows. The save's failure is shown by the page.
        // Only a save that failed counts: not another page's message, not one the user dismissed.
        let failedBefore = model.failedSaves
        await model.flush()
        if model.failedSaves != failedBefore { return .failed(.key("mac.backup.export_unsaved")) }
        folders.lastBackupFolder = destination.deletingLastPathComponent()
        let staging = self.staging
        let slot: StagingArea.Item
        do {
            // Not the chosen name: `deliver` renames to it, and the input method needs room to
            // make its temporary name from the one it is given.
            slot = try await detachedWork { try staging.slot(named: StagingArea.exportSlotName) }
        } catch {
            return .failed(UserFileMessages.exportFailure(error))
        }
        do {
            _ = try await requester.exportBackup(path: slot.path, timeout: timeout)
            try await detachedWork { try staging.deliver(slot, to: destination) }
            return .done
        } catch {
            staging.discard(slot)
            return error is CancellationError ? .cancelled : .failed(UserFileMessages.exportFailure(error))
        }
    }

    /// Import…: the user picked `source`. Copies it to the staging area and inspects it; the next
    /// prompt is the question with what it holds, or why it cannot be imported.
    func beginImport(from source: URL) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        discardPending()
        folders.lastBackupFolder = source.deletingLastPathComponent()
        let staging = self.staging
        let item: StagingArea.Item
        do {
            item = try await detachedWork { try staging.stage(copyOf: source) }
        } catch {
            prompt = .failed(.failure(ConfigModel.settingsErrorNonisolated(error)))
            return
        }
        do {
            let summary = try await requester.inspectBackup(path: item.path, timeout: timeout)
            pending = item
            prompt = .confirmImport(.key("backup.import_confirm", named: [
                "version": .literal(summary.appVersion),
                "time": .literal(BackupText.localTime(summary.createdAtUTC, timeZone: timeZone)),
                "size": .literal(BackupText.size(summary.totalSize)),
            ]))
        } catch {
            staging.discard(item)
            prompt = error is CancellationError ? nil : .failed(UserFileMessages.inspectFailure(error))
        }
    }

    /// The import question was answered yes: ask whether to back up first.
    func confirmImport() {
        prompt = pending == nil ? nil : .backupFirst
    }

    /// Any question of the import answered no (or the save dialog of Back Up First… cancelled).
    func cancelImport() {
        discardPending()
        prompt = nil
    }

    func importWithoutBackup() async {
        guard !busy, pending != nil else { return }
        busy = true
        defer { busy = false }
        await performImport()
    }

    /// Back Up First…: export to `destination`, then import; a failed export cancels the import.
    func backUpFirst(to destination: URL) async {
        guard !busy, pending != nil else { return }
        busy = true
        defer { busy = false }
        switch await exportFile(to: destination) {
        case .done:
            await performImport()
        case .cancelled:
            discardPending()
            prompt = nil
        case let .failed(text):
            discardPending()
            prompt = .failed(text)
        }
    }

    private func performImport() async {
        guard let item = pending else { return }
        pending = nil
        defer { staging.discard(item) }
        do {
            _ = try await requester.importBackup(path: item.path, timeout: timeout)
        } catch {
            prompt = error is CancellationError ? nil : .failed(UserFileMessages.importFailure(error))
            return
        }
        // Show the imported settings (and their interface language).
        await model.reload()
        prompt = .imported
    }

    /// OK of "the backup was imported": translations need their language packs on this computer
    /// (editor_backup.cc asks this after that message). Nothing is asked when the packs the
    /// settings now name are all installed, or when the data folder cannot be read.
    func askForMissingPacks() {
        let chosen = GlossaryCatalog.sources.compactMap { source -> (source: String, target: String)? in
            let target = model.value(LearningKeys.target(of: source)).stringValue ?? ""
            return target.isEmpty ? nil : (source, target)
        }
        guard !chosen.isEmpty, let packs else { return }
        packsCheck = Task { [weak self] in
            let missing = await packs.notInstalled(chosen)
            // Something else is asked or done by now: that comes first.
            guard let self, !missing.isEmpty, self.prompt == nil, !self.busy else { return }
            let names = LocalText.joined(missing.map {
                .joined([.key("lang." + $0.source), .key("lang." + $0.target)], separator: " → ")
            }, separator: "、")
            self.prompt = .packsMissing(.key("backup.packs_missing", named: ["packs": names]))
        }
    }

    private func discardPending() {
        if let item = pending { staging.discard(item) }
        pending = nil
    }
}

// MARK: - Word lists

@MainActor
final class WordListsController: ObservableObject {
    enum Prompt: Equatable {
        /// The previewed file: import it? (wordlists.preview)
        case confirmImport(LocalText)
        case confirmRemove(id: String, LocalText)
        case confirmRemoveMyWords(LocalText)
        /// My words' Import…: add the lines of the file? (words.import_confirm)
        case confirmMyWordsImport(LocalText)
        /// The readings worked out for a list.
        case readings(LocalText)
        /// Not an error: the file has nothing new.
        case notice(LocalText)
        case failed(LocalText)
    }

    /// How many worked-out readings the readings prompt lists (kShownGuessedWords).
    static let shownReadings = 40

    @Published var prompt: Prompt?
    @Published private(set) var lists: [WordListInfo] = []
    @Published private(set) var loaded = false
    @Published private(set) var busy = false
    /// Add words or Edit My words, while open (MyWordsLogic.swift).
    @Published var myWordsDialog: MyWordsDialog?

    let requester: any ControlRequester
    let staging: StagingArea
    private(set) var pending: StagingArea.Item?
    /// The boxes of the My words file being asked about, and its lines too long for one.
    private(set) var pendingMyWords: (boxes: [String], tooLong: Int)?

    init(requester: any ControlRequester, staging: StagingArea) {
        self.requester = requester
        self.staging = staging
    }

    var fileLists: [WordListInfo] { lists.filter { !$0.isMyWords } }
    var myWords: [WordListInfo] { lists.filter(\.isMyWords) }
    /// Export… is offered while My words has words (wordlists.js).
    var myWordsHasWords: Bool { myWords.contains { $0.added > 0 } }
    /// The My words row is checked when one of its lists is enabled.
    var myWordsEnabled: Bool { myWords.contains(where: \.enabled) }

    /// The second line of a list's row (detail_text).
    static func detail(of list: WordListInfo) -> LocalText {
        let english = list.language == "en"
        let main = LocalText.key(english ? "wordlists.detail_en" : "wordlists.detail_zh", named: [
            "added": .literal(String(list.added)), "existing": .literal(String(list.existing)),
            "wubi": .literal(String(list.wubi)), "time": .literal(list.importedAt),
        ])
        guard !english, list.guessed > 0 else { return main }
        return .joined([main, .key("wordlists.detail_guessed", named: ["guessed": .literal(String(list.guessed))])], separator: "")
    }

    /// The My words row's second line (my_words_detail).
    var myWordsDetail: LocalText {
        var parts: [LocalText] = []
        var time = ""
        for list in myWords {
            if list.language == "en" {
                parts.append(.key("wordlists.mine_en", named: ["count": .literal(String(list.added))]))
            } else {
                parts.append(.key("wordlists.mine_zh", named: ["count": .literal(String(list.added)), "wubi": .literal(String(list.wubi))]))
            }
            time = max(time, list.importedAt)
        }
        if !time.isEmpty { parts.append(.key("wordlists.mine_time", named: ["time": .literal(time)])) }
        return .joined(parts, separator: " · ")
    }

    func load() async {
        do {
            lists = try await requester.wordLists()
            loaded = true
        } catch {
            if error is CancellationError { return }
            prompt = .failed(UserFileMessages.wordListFailure(error, fallback: "wordlists.error_load"))
        }
    }

    /// A list's switch: shown at once, put back when the input method refuses.
    func setEnabled(_ id: String, _ enabled: Bool) async {
        guard let index = lists.firstIndex(where: { $0.id == id }) else { return }
        let before = lists
        lists[index].enabled = enabled
        do {
            lists = try await requester.setWordList(id: id, enabled: enabled)
        } catch {
            lists = before
            prompt = .failed(UserFileMessages.wordListFailure(error, fallback: "wordlists.error_change"))
        }
    }

    /// The My words switch: both of its lists.
    func setMyWordsEnabled(_ enabled: Bool) async {
        let ids = myWords.map(\.id)
        guard !ids.isEmpty else { return }
        for index in lists.indices where lists[index].isMyWords { lists[index].enabled = enabled }
        do {
            for id in ids { lists = try await requester.setWordList(id: id, enabled: enabled) }
        } catch {
            prompt = .failed(UserFileMessages.wordListFailure(error, fallback: "wordlists.error_change"))
            await load()  // the row shows what the input method keeps
        }
    }

    func askRemove(_ id: String) {
        guard let list = lists.first(where: { $0.id == id }) else { return }
        prompt = .confirmRemove(id: id, .key("wordlists.remove_confirm", named: ["name": .literal(list.name)]))
    }

    func remove(_ id: String) async {
        prompt = nil
        do {
            lists = try await requester.removeWordList(id: id)
        } catch {
            prompt = .failed(UserFileMessages.wordListFailure(error, fallback: "wordlists.error_change"))
        }
    }

    func askRemoveMyWords() {
        let count = myWords.reduce(0) { $0 + $1.added }
        prompt = .confirmRemoveMyWords(.key("wordlists.mine_remove_confirm", named: ["count": .literal(String(count))]))
    }

    func removeMyWords() async {
        prompt = nil
        var failed: Error?
        for id in myWords.map(\.id) {
            do { lists = try await requester.removeWordList(id: id) } catch { failed = failed ?? error }
        }
        if let failed {
            prompt = .failed(UserFileMessages.wordListFailure(failed, fallback: "wordlists.error_change"))
            await load()
        }
    }

    /// The readings worked out for a list (show_guessed_readings).
    func showReadings(_ id: String) async {
        guard let list = lists.first(where: { $0.id == id }) else { return }
        do {
            let words = try await requester.guessedReadings(id: id)
            var parts: [LocalText] = [.key("wordlists.guessed_intro", named: ["name": .literal(list.name)]), .literal("")]
            parts += words.prefix(Self.shownReadings).map { .literal($0.text + "    " + $0.pinyin) }
            if list.guessed > Self.shownReadings {
                parts += [.literal(""), .key("wordlists.guessed_more", named: ["count": .literal(String(list.guessed))])]
            }
            prompt = .readings(.lines(parts))
        } catch {
            if error is CancellationError { return }
            prompt = .failed(UserFileMessages.wordListFailure(error, fallback: "wordlists.error_load"))
        }
    }

    /// Import…: the user picked `source`. Refused here when the input method cannot read its kind;
    /// else copied to the staging area and previewed: nothing new is a notice, else the question.
    func beginImport(from source: URL) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        discardPending()
        guard WordListOps.extensionSupported(source.lastPathComponent) else {
            prompt = .failed(.key("wordlists.error_extension"))
            return
        }
        let staging = self.staging
        let item: StagingArea.Item
        do {
            item = try await detachedWork { try staging.stage(copyOf: source) }
        } catch {
            prompt = .failed(.failure(ConfigModel.settingsErrorNonisolated(error)))
            return
        }
        do {
            let list = try await requester.previewWordList(path: item.path)
            if list.added == 0 {
                staging.discard(item)
                prompt = .notice(.key("wordlists.error_nothing_new"))
                return
            }
            pending = item
            prompt = .confirmImport(Self.previewText(list))
        } catch {
            staging.discard(item)
            prompt = error is CancellationError ? nil : .failed(UserFileMessages.wordListImportFailure(error))
        }
    }

    static func previewText(_ list: WordListInfo) -> LocalText {
        let typing: LocalText
        if list.language == "en" {
            typing = .key("wordlists.preview_en")
        } else {
            let main = LocalText.key("wordlists.preview_zh", named: ["pinyin": .literal(String(list.pinyin)), "wubi": .literal(String(list.wubi))])
            typing = list.guessed > 0
                ? .lines([main, .key("wordlists.preview_guessed", named: ["guessed": .literal(String(list.guessed))])])
                : main
        }
        let format: String
        switch list.format {
        case "scel": format = "wordlists.format_scel"
        case "rime": format = "wordlists.format_rime"
        case "english_text": format = "wordlists.format_english_text"
        default: format = "wordlists.format_pinyin_text"
        }
        return .key("wordlists.preview", named: [
            "name": .literal(list.name), "format": .key(format), "read": .literal(String(list.read)),
            "added": .literal(String(list.added)), "existing": .literal(String(list.existing)),
            "invalid": .literal(String(list.invalid)), "typing": typing,
        ])
    }

    /// The preview question answered yes.
    func confirmImport() async {
        guard !busy, let item = pending else { return }
        busy = true
        defer { busy = false }
        pending = nil
        prompt = nil
        defer { staging.discard(item) }
        do {
            lists = try await requester.importWordList(path: item.path)
            loaded = true
        } catch {
            prompt = error is CancellationError ? nil : .failed(UserFileMessages.wordListImportFailure(error))
        }
    }

    func cancelImport() {
        discardPending()
        prompt = nil
    }

    private func discardPending() {
        if let item = pending { staging.discard(item) }
        pending = nil
    }

    // MARK: My words to a file and back (Windows 1.8.2, issue #61; Core/MyWordsFile.swift)

    /// Export…: every word, a page at a time, written to `destination` (`header` is
    /// words.export_header in the window's language). A word added or removed meanwhile moves the
    /// pages by one at most: the total of the last answer ends it.
    func exportMyWords(to destination: URL, header: String) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        var words: [MyWord] = []
        do {
            for _ in 0..<100_000 {
                let page = try await requester.queryWords("", offset: words.count, limit: MyWordOps.maxPage)
                words += page.words
                if page.words.isEmpty || words.count >= page.total { break }
            }
        } catch {
            if error is CancellationError { return }
            prompt = .failed(MyWordsText.failure(error, fallback: "words.error_load"))
            return
        }
        guard !words.isEmpty else {
            prompt = .failed(.key("words.export_empty"))
            return
        }
        let bytes = Data(MyWordsFile.exportText(words, header: header).utf8)
        do {
            try await detachedWork { try bytes.write(to: destination, options: .atomic) }
        } catch {
            prompt = .failed(.key("words.export_failed"))
            return
        }
        prompt = .notice(.key("words.exported", named: ["count": .literal(String(words.count)),
                                                        "path": .literal(destination.path)]))
    }

    /// Import… of My words: the file's word lines (refused over 64 MB), then the question.
    func beginMyWordsImport(from source: URL) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        pendingMyWords = nil
        let read: (boxes: [String], tooLong: Int)?
        do {
            read = try await detachedWork { () -> (boxes: [String], tooLong: Int)? in
                let size = (try FileManager.default.attributesOfItem(atPath: source.path)[.size] as? NSNumber)?.intValue ?? 0
                if size > MyWordsFile.maxFileBytes { return nil }
                return MyWordsFile.boxes(MyWordsFile.text(of: try Data(contentsOf: source)))
            }
        } catch {
            prompt = .failed(.key("wordlists.error_open"))
            return
        }
        guard let read else {
            prompt = .failed(.key("wordlists.error_too_large"))
            return
        }
        guard !read.boxes.isEmpty else {
            prompt = .failed(.key("words.import_empty"))
            return
        }
        let count = read.boxes.reduce(0) { $0 + MyWordOps.wordLineCount($1) }
        pendingMyWords = read
        prompt = .confirmMyWordsImport(.key("words.import_confirm", named: [
            "name": .literal(source.lastPathComponent), "count": .literal(String(count)),
        ]))
    }

    /// The question answered Add: a box at a time, as Add words does. What My words or the system
    /// dictionary has already is left out; a box with nothing new counts as skipped; any other
    /// error stops it there.
    func confirmMyWordsImport() async {
        guard !busy, let pending = pendingMyWords else { return }
        busy = true
        defer { busy = false }
        pendingMyWords = nil
        prompt = nil
        var added = 0, skipped = pending.tooLong
        var failure: Error?
        for box in pending.boxes {
            do {
                let lines = try await requester.addWords(box)
                for line in lines { if line.status == "added" { added += 1 } else { skipped += 1 } }
            } catch {
                if (error as? WordListRefusal)?.code == WordListOps.errorNothingNew {
                    skipped += MyWordOps.wordLineCount(box)
                    continue
                }
                failure = error
                break
            }
        }
        await load()
        if let failure, added == 0 {
            prompt = .failed(MyWordsText.failure(failure, fallback: "words.error_add"))
            return
        }
        let key = failure != nil ? "words.import_stopped" : added > 0 ? "words.imported" : "words.import_nothing_new"
        prompt = .notice(.key(key, named: ["added": .literal(String(added)), "skipped": .literal(String(skipped))]))
    }

    func cancelMyWordsImport() {
        pendingMyWords = nil
        prompt = nil
    }
}

// MARK: - Together

/// What the app makes once: the staging area and the controllers of the pages that work with the
/// user's files.
@MainActor
final class UserFiles {
    let staging: StagingArea
    let backup: BackupController
    let wordLists: WordListsController
    let phrases: PhrasesController
    /// Custom punctuation (Core/PunctuationLogic.swift): it reads the user's settings file in the
    /// same data folder as the phrases.
    let punctuation: PunctuationController
    /// Language packs and models (Core/PackLogic.swift), in the same data folder, and what the
    /// Learning and Models pages do with them (Core/LearningLogic.swift, VoiceLogic.swift).
    let packs: PackController
    let learning: LearningController
    let voice: VoiceController
    /// The Models page: which model serves what, and the installed plugins (Core/ModelsLogic.swift).
    let models: ModelsController
    /// The Skins page, through the input method's zhiyi-skin (Core/SkinLogic.swift).
    let skins: SkinController
    let schemeManager: SchemeController
    /// The search box of the window (Core/SettingsSearch.swift).
    let search: SearchController
    /// The input schemes in the same data folder and the aux-code tables (Core/SchemeChoices.swift).
    let schemes: SchemeCatalog
    /// The application's own updates (Core/UpdateLogic.swift); not given: a window without releases.
    let updates: UpdateController
    /// The setup guide (Core/SetupGuide.swift) and the diagnostics export (Core/DiagnosticsLogic.swift);
    /// not given: nothing to ask the system and nothing to collect.
    let guide: GuideController
    let diagnostics: DiagnosticsController

    /// `phraseFolder` nil: a requester that can say where the data is (the control socket) is
    /// asked; any other (the fake backend) gets a folder of its own, never the user's.
    init(requester: any ControlRequester, staging: StagingArea, folders: FolderMemory, model: ConfigModel,
         phraseFolder: (any PhraseFolderLocator)? = nil, punctuationDefaults: URL? = nil,
         packApplication: PackApplication = PackApplication(), appVersion: String = "", hasTranslator: Bool = true,
         hasRecognizer: Bool = true, openPane: @escaping @MainActor (URL) -> Bool = { _ in false },
         updates: UpdateController? = nil, guide: GuideController? = nil, diagnostics: DiagnosticsController? = nil,
         trials: ModelTrials = .none, skinTool: (any HelperTool)? = nil, schemeTool: (any HelperTool)? = nil) {
        self.staging = staging
        self.guide = guide ?? GuideController()
        self.diagnostics = diagnostics ?? DiagnosticsController()
        self.updates = updates
            ?? UpdateController(feed: nil, currentVersion: appVersion, folders: nil, openInstaller: { _ in false })
        backup = BackupController(requester: requester, staging: staging, folders: folders, model: model)
        wordLists = WordListsController(requester: requester, staging: staging)
        let asked = (requester as? any DataFolderTransport).map {
            InputMethodPhraseFolder(client: DataFolderClient(transport: $0, timeout: 15))
        }
        let locator: any PhraseFolderLocator = phraseFolder ?? asked ?? FixedPhraseFolder.fake()
        phrases = PhrasesController(locator: locator)
        punctuation = PunctuationController(model: model, locator: locator, defaultsURL: punctuationDefaults)
        packs = PackController(folder: locator, application: packApplication, appVersion: appVersion)
        schemes = SchemeCatalog(locator: locator, builtInAuxFolder: packApplication.builtinAuxCodes, tool: schemeTool,
                                openFolder: openPane)
        schemeManager = SchemeController(model: model, catalog: schemes, tool: schemeTool, staging: staging,
                                         openFolder: openPane)
        backup.packs = packs
        learning = LearningController(model: model, packs: packs, hasTranslator: hasTranslator, trials: trials)
        // After `learning`: it passes the events on.
        voice = VoiceController(model: model, packs: packs, available: hasRecognizer, openPane: openPane,
                                trials: trials)
        // After `voice`, for the same reason.
        models = ModelsController(model: model, packs: packs, voice: voice, hasTranslator: hasTranslator,
                                  requester: requester, locator: locator, openFolder: openPane)
        // The Learning page offers a translation plugin's languages from the list this one reads.
        learning.follow(models.$plugins)
        skins = SkinController(model: model, tool: skinTool, staging: staging, locator: locator, openFolder: openPane,
                               systemIsDark: { SkinRules.systemIsDark() })
        search = SearchController(readings: packApplication.characterReadings)
    }
}
