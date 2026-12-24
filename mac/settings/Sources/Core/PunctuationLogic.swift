// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the punctuation card of each language and its table do (settings/web/punct_drawer.js and
// punctuation_table.cc of Windows 1.9.0): the table is a draft of one language's list; a click on a
// half or full width cell edits it in place, a click on "In pinyin" switches it, a cell, a row or
// all keys go back to the default, "Copy from…" fills it with another language's table; OK writes
// the changed cells into the language's list (saved at once, there is no Apply button here), Cancel
// forgets them. Traditional's two presets are written at once. The views
// (App/PunctuationViews.swift) only call this.
//
// Until the user's file has Traditional's table it follows Simplified's keys (config.cc). The first
// write of either table then writes Traditional's too, with what it typed before the edit, as the
// Windows program's first save of its whole settings file does.
//
// A value equal to the package's is no setting. Only the cells the user changed are written, into
// the list as the user's file has it at that moment (Core/Punctuation.swift), so what was not
// edited stays. When the file cannot be read or holds something writing would lose, nothing is
// written and the reason is shown.

import Combine
import Foundation

enum PunctColumn: Equatable, Sendable { case half, full, join }

enum PunctMessages {
    static func reason(_ error: Error) -> LocalText {
        switch error {
        case let PunctError.noDefaults(path): return .key("mac.punct.no_defaults", args: [path])
        case let PunctError.unreadable(path): return .key("mac.punct.unreadable", args: [path])
        case let PunctError.notAList(path): return .key("mac.punct.not_a_list", args: [path])
        case let PunctError.differs(path): return .key("mac.punct.differs", args: [path])
        case PhraseError.moving: return .key("general.data_moving")
        case let PhraseError.fileTooLarge(path): return .key("mac.punct.unreadable", args: [path])
        default: return .failure(ConfigModel.settingsErrorNonisolated(error))
        }
    }

    /// `what` failed, and why.
    static func failure(_ what: String, _ error: Error) -> LocalText { .lines([.key(what), reason(error)]) }
}

@MainActor
final class PunctuationController: ObservableObject {
    /// The open table.
    struct Table: Equatable {
        let language: InputLanguage
        let defaults: PunctTable
        /// The other languages "Copy from…" offers.
        let copySources: [InputLanguage]
        /// The settings when it was opened: OK writes what differs from these.
        let opened: PunctSettings
        var draft: PunctSettings
        /// The page keys when it was opened (shortcuts.page_up / page_down, "Keys > Candidate
        /// pages"): with candidates shown they turn the page before the punctuation table is
        /// asked, so their In pinyin cell does not apply (editor_punctuation.cc is_page_key).
        let pageKeys: Set<UInt8>
    }

    /// The cell being edited.
    struct Edit: Equatable {
        let key: UInt8
        let fullWidth: Bool
        var text: String
        /// What the box showed when it opened: unchanged text changes nothing.
        let shown: String
    }

    @Published private(set) var table: Table?
    @Published private(set) var edit: Edit?
    /// Said in the table: a value that cannot be used, or why OK did not save.
    @Published private(set) var notice: LocalText?
    /// The question before all keys go back to the default.
    @Published var resetQuestion: LocalText?
    /// Why the table did not open.
    @Published var openFailure: LocalText?
    @Published private(set) var busy = false

    private let model: ConfigModel
    private let locator: any PhraseFolderLocator
    /// data/punctuation.json, as the program carries it.
    let defaultsURL: URL?

    init(model: ConfigModel, locator: any PhraseFolderLocator, defaultsURL: URL?) {
        self.model = model
        self.locator = locator
        self.defaultsURL = defaultsURL
    }

    // MARK: The card

    private static func list(of document: JSONValue, _ language: InputLanguage = .hans) -> [JSONValue] {
        document.value(at: Punctuation.path(language))?.arrayValue ?? []
    }

    /// "All as default" or "{count} keys changed", for the document the window shows.
    static func status(of document: JSONValue, language: InputLanguage = .hans) -> LocalText {
        let count = PunctList.read(list(of: document, language)).count
        return count == 0 ? .key("mac.punct.all_default") : .key("mac.punct.changed", named: ["count": .literal(String(count))])
    }

    /// The package's table, read once (nil when it cannot be read).
    private var fileTable: PunctTable?

    /// Traditional's preset now ("corner", "curly", "custom"), for the document the window shows.
    func hantPreset(of document: JSONValue) -> String {
        if fileTable == nil { fileTable = try? loadDefaults() }
        guard let file = fileTable else { return "custom" }
        return Punctuation.hantPreset(of: PunctList.read(Self.list(of: document, .hant)), file: file)
    }

    /// Why the last preset was not written.
    @Published private(set) var presetFailure: LocalText?

    /// Traditional's preset chosen: its six keys are written at once.
    func choosePreset(_ preset: String) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        presetFailure = nil
        do {
            await model.flush()
            let file = try loadDefaults()
            let current = try await currentList(.hant)
            let settings = PunctList.read(current.items)
            guard let next = Punctuation.applyingHantPreset(preset, to: settings, file: file) else { return }
            try await write(.hant, from: settings, to: next)
        } catch {
            presetFailure = PunctMessages.failure("mac.punct.error_save", error)
        }
    }

    /// Writes what differs between `opened` and `next` into the language's list as the file has it
    /// now, and waits for the save.
    private func write(_ language: InputLanguage, from opened: PunctSettings, to next: PunctSettings) async throws {
        let changes = PunctList.changes(from: opened, to: next)
        guard !changes.isEmpty else { return }
        let current = try await currentList(language)
        let written = PunctList.applying(changes, to: current.items)
        // Traditional's table follows Simplified's until written: it is written now with what it
        // typed (Simplified's list before this edit), or as the edited one.
        let hant: [JSONValue]? = current.inherited && language == .hans ? current.items : nil
        guard written != current.items || current.inherited && language != .english else { return }
        let failures = model.failedSaves
        guard model.setPunctuationKeys(written, language: language, hant: hant) else { throw SettingsError.serverUnavailable }
        await model.flush()
        if model.failedSaves != failures { throw model.failure?.error ?? SettingsError.rejected }
    }

    // MARK: Opening and closing

    private func loadDefaults() throws -> PunctTable {
        guard let url = defaultsURL, let bytes = try? PhraseFile.read(url), let table = PunctTable.parse(Data(bytes)) else {
            throw PunctError.noDefaults(path: defaultsURL?.path ?? PunctUserFile.name)
        }
        return table
    }

    /// A language's list a change starts from now.
    private func currentList(_ language: InputLanguage) async throws -> (items: [JSONValue], inherited: Bool) {
        guard model.loadState == .ready else { throw SettingsError.serverUnavailable }
        let folder = try await locator.dataFolder()
        var info = stat()
        if stat(folder.path, &info) != 0 { throw SettingsError.errno(errno, path: folder.path) }
        let file = folder.appendingPathComponent(PunctUserFile.name)
        let bytes = try PhraseFile.read(file, missingIsNil: true)
        return try PunctUserFile.list(file: bytes, path: file.path, document: model.document, language: language)
    }

    /// Opens a language's table; `copySources`: the other languages shown (Traditional's only
    /// when its data is installed).
    func open(_ language: InputLanguage = .hans, copySources: [InputLanguage] = []) async {
        guard table == nil, !busy else { return }
        busy = true
        defer { busy = false }
        openFailure = nil
        do {
            await model.flush()
            let file = try loadDefaults()
            fileTable = file
            let settings = PunctList.read(try await currentList(language).items)
            edit = nil
            notice = nil
            resetQuestion = nil
            let pageKeys = ["shortcuts.page_up", "shortcuts.page_down"].compactMap { model.string($0).utf8.first }
            table = Table(language: language, defaults: file.defaults(for: language),
                          copySources: copySources.filter { $0 != language }, opened: settings, draft: settings,
                          pageKeys: Set(pageKeys))
        } catch {
            openFailure = PunctMessages.failure("mac.punct.error_open", error)
        }
    }

    /// "Copy from…": the draft becomes what makes this language type `source`'s table as saved
    /// (kept only with OK).
    func copy(from source: InputLanguage) async {
        commitEdit()
        guard let current = table, current.copySources.contains(source), !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let file = try loadDefaults()
            let from = file.defaults(for: source).applying(PunctList.read(try await currentList(source).items))
            guard var now = table, now.language == current.language else { return }
            now.draft = Punctuation.copyKeys(from: from, toDefaults: now.defaults)
            table = now
            notice = .filled("punct.copied", [.key(InputNames.language(source))])
        } catch {
            notice = PunctMessages.failure("mac.punct.error_open", error)
        }
    }

    private func close() {
        table = nil
        edit = nil
        notice = nil
        resetQuestion = nil
    }

    /// Cancel. With a cell open, Esc (`byKey`) only closes the cell.
    func cancelPressed(byKey: Bool) {
        if byKey && edit != nil {
            cancelEdit()
            return
        }
        if !busy { close() }
    }

    /// OK. With a cell open, Return (`byKey`) only keeps the cell's text.
    func okPressed(byKey: Bool) async {
        if byKey && edit != nil {
            commitEdit()
            return
        }
        // A value that cannot be used: the table stays and says so.
        guard commitEdit() else { return }
        guard let current = table, !busy else { return }
        if PunctList.changes(from: current.opened, to: current.draft).isEmpty {
            close()
            return
        }
        busy = true
        defer { busy = false }
        notice = nil
        do {
            try await write(current.language, from: current.opened, to: current.draft)
            close()
        } catch {
            notice = PunctMessages.failure("mac.punct.error_save", error)
        }
    }

    // MARK: The table

    /// What the table shows for a cell of a value.
    func value(_ key: UInt8, fullWidth: Bool) -> String {
        guard let table else { return "" }
        return table.defaults.applying(table.draft).entry(key, fullWidth: fullWidth).display
    }

    func isPageKey(_ key: UInt8) -> Bool { table?.pageKeys.contains(key) == true }

    /// "Page key", "Joins the code" or "Commits first".
    func joinKey(_ key: UInt8) -> String {
        guard let table else { return "punct.join_commit" }
        if isPageKey(key) { return "punct.join_page_key" }
        return table.defaults.applying(table.draft).joins(key) ? "punct.join_code" : "punct.join_commit"
    }

    /// Shown in blue. `column` nil: the key itself (anything of the row).
    func isChanged(_ key: UInt8, _ column: PunctColumn?) -> Bool {
        guard let setting = table?.draft[key] else { return false }
        switch column {
        case .half?: return setting.half != nil
        case .full?: return setting.full != nil
        case .join?: return setting.join != nil
        case nil: return true
        }
    }

    var canResetAll: Bool { table?.draft.isEmpty == false }

    private func change(_ key: UInt8, _ body: (inout PunctSetting) -> Void) {
        guard var current = table, !busy else { return }
        var setting = current.draft[key] ?? PunctSetting()
        body(&setting)
        current.draft[key] = setting.isEmpty ? nil : setting
        table = current
    }

    func beginEdit(_ key: UInt8, fullWidth: Bool) {
        guard table != nil, !busy else { return }
        if let edit, edit.key == key, edit.fullWidth == fullWidth { return }
        commitEdit()
        let text = value(key, fullWidth: fullWidth)
        edit = Edit(key: key, fullWidth: fullWidth, text: text, shown: text)
    }

    /// The box of a cell typed into.
    func type(_ text: String, key: UInt8, fullWidth: Bool) {
        guard edit?.key == key, edit?.fullWidth == fullWidth else { return }
        edit?.text = text
    }

    /// Keeps the open cell's text: empty is the default, a value that cannot be used is dropped and
    /// said (false).
    @discardableResult
    func commitEdit() -> Bool {
        guard let ending = edit, let current = table else { return true }
        edit = nil
        if Punctuation.same(ending.text, ending.shown) { return true }
        var value: PunctEntry?
        if !ending.text.unicodeScalars.allSatisfy(Punctuation.isCellSpace) {
            guard let parsed = PunctEntry.parseCell(ending.text) else {
                notice = .key("mac.punct.invalid", args: [ending.text])
                return false
            }
            value = parsed
        }
        // The package's own value is no setting.
        if value == current.defaults.entry(ending.key, fullWidth: ending.fullWidth) { value = nil }
        notice = nil
        change(ending.key) { setting in
            if ending.fullWidth { setting.full = value } else { setting.half = value }
        }
        return true
    }

    /// The box of a cell lost the focus (another cell may already be open: it stays).
    func endEdit(key: UInt8, fullWidth: Bool) {
        guard edit?.key == key, edit?.fullWidth == fullWidth else { return }
        commitEdit()
    }

    func cancelEdit() { edit = nil }

    func toggleJoin(_ key: UInt8) {
        commitEdit()
        guard let current = table, !isPageKey(key) else { return }
        let joins = !current.defaults.applying(current.draft).joins(key)
        change(key) { $0.join = joins == current.defaults.joins(key) ? nil : joins }
    }

    /// A cell back to the default; `column` nil (the key): the whole row.
    func reset(_ key: UInt8, _ column: PunctColumn?) {
        commitEdit()
        change(key) { setting in
            switch column {
            case .half?: setting.half = nil
            case .full?: setting.full = nil
            case .join?: setting.join = nil
            case nil: setting = PunctSetting()
            }
        }
    }

    func askResetAll() {
        guard let current = table, !current.draft.isEmpty, !busy else { return }
        cancelEdit()
        resetQuestion = .key("punct.reset_all_confirm", named: ["count": .literal(String(current.draft.count))])
    }

    func resetAll() {
        resetQuestion = nil
        guard var current = table, !busy else { return }
        current.draft = [:]
        notice = nil
        table = current
    }
}
