// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the Custom punctuation card and its table do (settings/editor_punctuation.cc): the table is
// a draft; a click on a half or full width cell edits it in place, a click on "In pinyin" switches
// it, a cell, a row or all keys go back to the default; OK writes the changed cells into
// punctuation.keys (saved at once, there is no Apply button here), Cancel forgets them. The views
// (App/PunctuationViews.swift) only call this.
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
        let defaults: PunctTable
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

    private static func list(of document: JSONValue) -> [JSONValue] {
        document.value(at: ["punctuation", "keys"])?.arrayValue ?? []
    }

    /// "All as default" or "{count} keys changed", for the document the window shows.
    static func status(of document: JSONValue) -> LocalText {
        let count = PunctList.read(list(of: document)).count
        return count == 0 ? .key("punct.all_default") : .key("punct.changed", named: ["count": .literal(String(count))])
    }

    // MARK: Opening and closing

    private func loadDefaults() throws -> PunctTable {
        guard let url = defaultsURL, let bytes = try? PhraseFile.read(url), let table = PunctTable.parse(Data(bytes)) else {
            throw PunctError.noDefaults(path: defaultsURL?.path ?? PunctUserFile.name)
        }
        return table
    }

    /// The list a change starts from now.
    private func currentList() async throws -> [JSONValue] {
        guard model.loadState == .ready else { throw SettingsError.serverUnavailable }
        let folder = try await locator.dataFolder()
        var info = stat()
        if stat(folder.path, &info) != 0 { throw SettingsError.errno(errno, path: folder.path) }
        let file = folder.appendingPathComponent(PunctUserFile.name)
        let bytes = try PhraseFile.read(file, missingIsNil: true)
        return try PunctUserFile.list(file: bytes, path: file.path, snapshot: Self.list(of: model.document))
    }

    func open() async {
        guard table == nil, !busy else { return }
        busy = true
        defer { busy = false }
        openFailure = nil
        do {
            await model.flush()
            let defaults = try loadDefaults()
            let settings = PunctList.read(try await currentList())
            edit = nil
            notice = nil
            resetQuestion = nil
            let pageKeys = ["shortcuts.page_up", "shortcuts.page_down"].compactMap { model.string($0).utf8.first }
            table = Table(defaults: defaults, opened: settings, draft: settings, pageKeys: Set(pageKeys))
        } catch {
            openFailure = PunctMessages.failure("mac.punct.error_open", error)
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
        let changes = PunctList.changes(from: current.opened, to: current.draft)
        if changes.isEmpty {
            close()
            return
        }
        busy = true
        defer { busy = false }
        notice = nil
        do {
            let items = try await currentList()
            let next = PunctList.applying(changes, to: items)
            if next != items {
                let failures = model.failedSaves
                guard model.setPunctuationKeys(next) else { throw SettingsError.serverUnavailable }
                await model.flush()
                if model.failedSaves != failures { throw model.failure?.error ?? SettingsError.rejected }
            }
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
