// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What a shape-code table's panel and the "Import a table…" sheet do (issue #76; Windows 1.9.0
// settings/web/input_tables.js and web_api_tables.cc). The files go through zhiyi-table
// (Core/TableTool.swift); the settings are written here as one edit of the input methods
// (InputMethods), saved at once:
//
//   import    the helper copies and compiles the file; the table is added to shape_tables, its
//             options to methods, and it goes last in its language's list, ticked. When the save
//             fails, its files are removed again.
//   reimport  new files under the same id and name; its shape_tables entry changes, and its longest
//             code when the setting still was the old file's own (Windows 1.9.3).
//   delete    the table leaves the settings first (the language's method in use moves to the
//             first ticked one), then its files go to the Trash.
//
// A table method the settings have no options for (a built-in Traditional table before the user
// changes one, or an imported table whose options were lost) is typed with the options its file
// gives (table_files.cc load_table). Windows 1.9.0 shows the struct defaults for it instead, and
// its first change writes those defaults with it (Cangjie 5 then has 4 codes, not 5). Here the panel
// shows the file's options, and a change writes them whole with the change; "Restore defaults"
// writes the file's options again. Until the helper has told them (its facts not read yet, or
// not readable) such a table's rows show nothing and cannot be changed: the struct defaults are
// never shown nor written for it.

import Foundation

@MainActor
final class TableController: ObservableObject {
    let model: ConfigModel
    let input: InputController
    /// Nil when the input method has no zhiyi-table: the panels show their settings only.
    let tool: TableTool?

    /// Each table method's facts, by "<lang>/<method>" (nil: not read yet).
    @Published private(set) var infos: [String: TableInfo] = [:]
    /// Why a table's facts could not be read.
    @Published private(set) var infoFailures: [String: LocalText] = [:]
    @Published private(set) var busy = false
    /// The last action's outcome, shown under the panel.
    @Published var notice: LocalText?
    /// The words of the panel's table, once asked for.
    @Published private(set) var words: [String: [TableWord]] = [:]

    /// The import sheet.
    struct ImportDraft: Equatable {
        var language: InputLanguage
        var file: URL?
        var preview: TablePreview?
        var failure: LocalText?
        /// Under `failure`: the lines of the file that are the reason.
        var failureNotes: [LocalText] = []
        var name = ""
        var running = false
        /// Closed before its import finished: what it made is removed.
        var cancelled = false
        /// Which sheet this is (startImport counts them): a job of an earlier sheet never writes
        /// into a later one.
        var serial = 0
    }

    private var importSerial = 0

    @Published var importDraft: ImportDraft?

    init(model: ConfigModel, input: InputController, tool: TableTool?) {
        self.model = model
        self.input = input
        self.tool = tool
    }

    nonisolated static func key(_ language: InputLanguage, _ method: String) -> String { language.id + "/" + method }

    // MARK: Reading

    /// The shape_tables entry of an imported table method.
    nonisolated static func entry(_ state: InputState, _ language: InputLanguage, _ method: String) -> JSONValue? {
        let id = InputMethods.tableID(of: method)
        guard !id.isEmpty else { return nil }
        return state.methods.shapeTables.first {
            $0.value(at: ["lang"])?.stringValue == language.id && $0.value(at: ["id"])?.stringValue == id
        }
    }

    nonisolated static func isImported(_ state: InputState, _ language: InputLanguage, _ method: String) -> Bool {
        entry(state, language, method) != nil
    }

    /// A built-in table other than Wubi 86 (Traditional's Cangjie, Quick, Array).
    nonisolated static func isBuiltinTable(_ language: InputLanguage, _ method: String) -> Bool {
        InputMethods.builtinTableIDs.contains(InputMethods.tableID(of: method))
    }

    /// Whether the settings have the method's own options.
    nonisolated static func hasOptions(_ m: InputMethods, _ language: InputLanguage, _ method: String) -> Bool {
        if language == .hans && method == "wubi" { return true }
        return (language == .hant ? m.hantTables : m.hansTables)[method] != nil
    }

    /// `state` with the options of the file for a table method the settings have none for.
    nonisolated static func seeded(_ state: InputState, _ language: InputLanguage, _ method: String,
                       fileOptions: TableMethodOptions?) -> InputState {
        guard InputMethodKind(language, method) == .table, method != "wubi", let fileOptions,
              !hasOptions(state.methods, language, method) else { return state }
        var next = state
        InputRules.setTableOptions(&next.methods, language, method, fileOptions)
        return next
    }

    func fileOptions(_ language: InputLanguage, _ method: String) -> TableMethodOptions? {
        infos[Self.key(language, method)]?.options
    }

    /// A table method whose options are neither in the settings nor read from its file yet.
    func waitsForFileOptions(_ panel: InputPanel) -> Bool {
        guard let method = panel.method, InputMethodKind(panel.language, method) == .table, method != "wubi" else { return false }
        return !Self.hasOptions(input.state.methods, panel.language, method) && fileOptions(panel.language, method) == nil
    }

    private func seededState(_ panel: InputPanel) -> InputState {
        guard let method = panel.method else { return input.state }
        return Self.seeded(input.state, panel.language, method, fileOptions: fileOptions(panel.language, method))
    }

    /// Reads a table's facts (again).
    func load(_ panel: InputPanel) async {
        guard let tool, let method = panel.method, InputMethodKind(panel.language, method) == .table else { return }
        let key = Self.key(panel.language, method)
        let file = Self.entry(input.state, panel.language, method)?.value(at: ["file"])?.stringValue
        do {
            infos[key] = try await tool.info(panel.language, method, file: file)
            infoFailures[key] = nil
        } catch let error as TableToolError {
            infoFailures[key] = error.text
        } catch {
            infoFailures[key] = .key("mac.tables.err_no_tool")
        }
    }

    // MARK: The settings rows

    func path(_ panel: InputPanel, _ field: String) -> String {
        InputRules.methodPath(panel.language, panel.method ?? "", field)
    }

    func value(_ panel: InputPanel, _ field: String) -> JSONValue? {
        if waitsForFileOptions(panel) { return nil }
        return InputRules.value(seededState(panel), path(panel, field), hantReady: input.availability.hantReady)
    }

    /// The page's rules, and: a built-in table keeps its own order of short codes (as Wubi 86 does).
    func enabled(_ panel: InputPanel, _ field: String) -> Bool {
        guard let method = panel.method, !waitsForFileOptions(panel) else { return false }
        if field == "short_code_first" && Self.isBuiltinTable(panel.language, method) { return false }
        return InputRules.enabled(seededState(panel), path(panel, field))
    }

    /// Sets a row; a table without options of its own gets its file's options with the change.
    @discardableResult
    func set(_ panel: InputPanel, _ field: String, _ value: JSONValue) -> Bool {
        guard enabled(panel, field) else { return false }
        let before = input.state
        var next = seededState(panel)
        guard InputRules.set(&next, path(panel, field), value, context: input.context) == nil else { return false }
        next.methods.inUserFile = true
        return model.writeInput(next, before: before)
    }

    /// "Copy settings from…" between tables, each with its file's options when the settings have none.
    @discardableResult
    func copy(to panel: InputPanel, from source: InputPanel) -> Bool {
        guard let method = panel.method, let fromMethod = source.method, !waitsForFileOptions(panel),
              !waitsForFileOptions(source) else { return false }
        let before = input.state
        var next = Self.seeded(before, panel.language, method, fileOptions: fileOptions(panel.language, method))
        next = Self.seeded(next, source.language, fromMethod, fileOptions: fileOptions(source.language, fromMethod))
        let kept = InputRules.tableOptions(next.methods, panel.language, method)
        guard InputRules.copyFrom(&next, panel.language, method, from: source.language, fromMethod) else { return false }
        // A built-in table keeps its order of short codes too (its row is greyed).
        if Self.isBuiltinTable(panel.language, method) {
            var copied = InputRules.tableOptions(next.methods, panel.language, method)
            copied.shortCodeFirst = kept.shortCodeFirst
            InputRules.setTableOptions(&next.methods, panel.language, method, copied)
        }
        return model.writeInput(next, before: before)
    }

    /// "Restore defaults" of a table: Wubi 86's package defaults; any other table its file's options.
    func canReset(_ panel: InputPanel) -> Bool {
        guard let method = panel.method, InputMethodKind(panel.language, method) == .table else {
            return panel.method.map { InputRules.canReset(panel.language, $0) } ?? false
        }
        if InputMethods.tableID(of: method).isEmpty { return true }
        return tool != nil
    }

    func reset(_ panel: InputPanel) async {
        guard let method = panel.method else { return }
        guard InputMethodKind(panel.language, method) == .table, !InputMethods.tableID(of: method).isEmpty else {
            input.reset(panel)
            return
        }
        guard let tool, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let options = try await tool.fileOptions(panel.language, method)
            let before = input.state
            var next = before
            InputRules.setTableOptions(&next.methods, panel.language, method, options)
            next.methods.inUserFile = true
            if !model.writeInput(next, before: before) { notice = .key("tables.err_apply_failed") }
        } catch let error as TableToolError {
            notice = error.text
        } catch {
            notice = .key("mac.tables.err_no_tool")
        }
    }

    // MARK: Import

    func startImport(_ language: InputLanguage) {
        // Not while an import (or another of the helper's jobs) still runs: an import whose sheet
        // was closed is still finishing, and must not see a new sheet as its own.
        guard tool != nil, language != .english, !busy else { return }
        importSerial += 1
        importDraft = ImportDraft(language: language, serial: importSerial)
    }

    /// The draft is still the sheet `serial` was opened as, and was not closed.
    private func isCurrent(_ serial: Int) -> Bool {
        guard let draft = importDraft else { return false }
        return draft.serial == serial && !draft.cancelled
    }

    /// A file was picked: its preview, or why it is no table.
    func pick(_ file: URL) async {
        guard let tool, var draft = importDraft, !draft.running else { return }
        draft.file = file
        draft.preview = nil
        draft.failure = nil
        draft.failureNotes = []
        draft.running = true
        importDraft = draft
        let result: Result<TablePreview, TableToolError>
        do {
            result = .success(try await tool.preview(file))
        } catch let error as TableToolError {
            result = .failure(error)
        } catch {
            result = .failure(.noAnswer)
        }
        guard isCurrent(draft.serial), var now = importDraft, now.file == file else { return }
        now.running = false
        switch result {
        case .success(let preview): now.preview = preview
        case .failure(let error):
            now.failure = error.text
            now.failureNotes = error.skipped.texts(refused: true)
        }
        importDraft = now
    }

    func cancelImport() {
        if importDraft?.running == true { importDraft?.cancelled = true }
        importDraft = nil
    }

    /// "Import": the table is made and added. `defaultName`: tables.default_name in the window's
    /// language, for a file without a name of its own.
    func confirmImport(defaultName: String) async {
        guard let tool, var draft = importDraft, let file = draft.file, let preview = draft.preview, !draft.running,
              !busy else { return }
        busy = true
        defer { busy = false }
        draft.running = true
        draft.failure = nil
        draft.failureNotes = []
        importDraft = draft
        let language = draft.language
        let serial = draft.serial
        let state = input.state
        let taken = state.methods.shapeTables.compactMap { $0.value(at: ["id"])?.stringValue }
        let name = draft.name.trimmingCharacters(in: .whitespaces)
        do {
            let made = try await tool.importTable(file, language: language, name: name, defaultName: defaultName,
                                                  number: state.methods.shapeTables.count + 1, taken: taken,
                                                  sha256: preview.sha256)
            // The sheet was closed meanwhile: what was made is not kept.
            guard isCurrent(serial) else {
                _ = try? await tool.remove(id: made.id, forGood: true)
                return
            }
            let before = input.state
            var next = before
            Self.add(made, language: language, to: &next.methods)
            let failures = model.failedSaves
            // Not written (the settings are not loaded now): what was made is not kept either.
            guard model.writeInput(next, before: before) else {
                _ = try? await tool.remove(id: made.id, forGood: true)
                throw TableToolError(code: "apply_failed")
            }
            await model.flush()
            if model.failedSaves != failures || !Self.isImported(input.state, language, "table:" + made.id) {
                _ = try? await tool.remove(id: made.id, forGood: true)
                throw TableToolError(code: "apply_failed")
            }
            importDraft = nil
            notice = .filled("tables.imported", [.literal(made.name), .key(InputNames.language(language))])
            input.show(InputPanel(language: language, method: "table:" + made.id))
        } catch {
            let failure = (error as? TableToolError) ?? .noAnswer
            if isCurrent(serial) {
                importDraft?.running = false
                importDraft?.failure = failure.code == "apply_failed" ? .key("tables.err_apply_failed") : failure.text
            }
        }
    }

    /// tables_service.cc add_table: the entry, its options, last in its language's list and ticked.
    nonisolated static func add(_ made: TableTool.Imported, language: InputLanguage, to m: inout InputMethods) {
        let method = "table:" + made.id
        m.shapeTables.removeAll { $0.value(at: ["id"])?.stringValue == made.id }
        m.shapeTables.append(made.entry)
        InputRules.setTableOptions(&m, language, method, made.options)
        var list = m.list(language)
        list.order.removeAll { $0 == method }
        list.order.append(method)
        if !list.methods.contains(method) { list.methods.append(method) }
        list.methods = list.order.filter(list.methods.contains)
        m.setList(language, list)
        m.inUserFile = true
    }

    /// tables_service.cc remove_table: out of shape_tables, the methods and the lists. Traditional's
    /// method in use moves to the first ticked one; Simplified's table style goes back to Wubi 86
    /// (input_methods.cc normalize: hans_table_style "wubi", still the table mode), and only when
    /// Wubi 86 is not ticked to the first ticked one (keep_current_ticked).
    nonisolated static func remove(_ id: String, language: InputLanguage, from state: inout InputState) {
        let method = "table:" + id
        var m = state.methods
        m.shapeTables.removeAll { $0.value(at: ["id"])?.stringValue == id }
        if language == .hant { m.hantTables[method] = nil } else { m.hansTables[method] = nil }
        var list = m.list(language)
        list.order.removeAll { $0 == method }
        list.methods.removeAll { $0 == method }
        if list.methods.isEmpty, let first = list.order.first { list.methods = [first] }
        m.setList(language, list)
        if language == .hant && m.hantInputStyle == method { m.hantInputStyle = list.methods.first ?? "full" }
        if language == .hans && state.hansStyle == method {
            state.hansStyle = list.methods.contains("wubi") ? "wubi" : list.methods.first ?? "full"
        }
        m.inUserFile = true
        state.methods = m
    }

    // MARK: An imported table's file

    /// "Import again…": the picked file replaces the table's (its name and settings stay).
    func reimport(_ panel: InputPanel, file: URL) async {
        guard let tool, let method = panel.method, let entry = Self.entry(input.state, panel.language, method), !busy else { return }
        busy = true
        defer { busy = false }
        notice = .key("tables.reimporting")
        let id = InputMethods.tableID(of: method)
        let name = entry.value(at: ["name"])?.stringValue ?? id
        let shortFirst = InputRules.tableOptions(input.state.methods, panel.language, method).shortCodeFirst
        do {
            let made = try await tool.reimport(id: id, file: file, language: panel.language, name: name,
                                               shortCodeFirst: shortFirst, sha256: "")
            let before = input.state
            var next = before
            if let index = next.methods.shapeTables.firstIndex(where: { $0.value(at: ["id"])?.stringValue == id }) {
                next.methods.shapeTables[index] = made.entry
            }
            Self.followLength(made, language: panel.language, in: &next.methods)
            next.methods.inUserFile = true
            let failures = model.failedSaves
            // The files are in already: the input method finds them on its next read.
            guard model.writeInput(next, before: before) else { throw TableToolError(code: "apply_failed") }
            await model.flush()
            if model.failedSaves != failures { throw TableToolError(code: "apply_failed") }
            var notes = made.skipped.texts(refused: false)
            let longest = InputRules.tableOptions(input.state.methods, panel.language, method).maxCodeLen
            if Self.hasOptions(input.state.methods, panel.language, method), made.options.maxCodeLen > longest {
                notes.insert(.filled("tables.reimported_longer", [.literal(String(made.options.maxCodeLen)), .literal(String(longest))]), at: 0)
            }
            notice = Self.report(.filled("tables.reimported", [.filled("tables.entries", [.literal(String(made.entries))])]), notes)
            await load(panel)
        } catch {
            let failure = (error as? TableToolError) ?? .noAnswer
            notice = failure.code == "apply_failed" ? .key("tables.err_apply_failed")
                : Self.report(failure.text, failure.skipped.texts(refused: true))
        }
    }

    /// The outcome, and a line for each thing to read: it stays under the panel.
    nonisolated static func report(_ text: LocalText, _ notes: [LocalText]) -> LocalText {
        notes.isEmpty ? text : .lines([text] + notes)
    }

    /// tables_service.cc update_table: a longest code the user never changed (it is the old file's)
    /// becomes the new file's, so that its longer codes can be typed to the end.
    nonisolated static func followLength(_ made: TableTool.Imported, language: InputLanguage, in m: inout InputMethods) {
        let method = "table:" + made.id
        guard made.oldMaxCodeLen > 0, hasOptions(m, language, method) else { return }
        var options = InputRules.tableOptions(m, language, method)
        guard options.maxCodeLen == made.oldMaxCodeLen else { return }
        options.maxCodeLen = made.options.maxCodeLen
        InputRules.setTableOptions(&m, language, method, options)
    }

    /// "Delete…" (after the question): out of the settings, then its files to the Trash.
    func delete(_ panel: InputPanel) async {
        guard let tool, let method = panel.method, let entry = Self.entry(input.state, panel.language, method), !busy else { return }
        busy = true
        defer { busy = false }
        let id = InputMethods.tableID(of: method)
        let name = entry.value(at: ["name"])?.stringValue ?? id
        let before = input.state
        var next = before
        Self.remove(id, language: panel.language, from: &next)
        let failures = model.failedSaves
        guard model.writeInput(next, before: before) else {
            notice = .key("tables.err_apply_failed")
            return
        }
        await model.flush()
        if model.failedSaves != failures || Self.isImported(input.state, panel.language, method) {
            notice = .key("tables.err_apply_failed")
            return
        }
        let removed = (try? await tool.remove(id: id)) ?? false
        infos[Self.key(panel.language, method)] = nil
        words[Self.key(panel.language, method)] = nil
        notice = .filled(removed ? "tables.deleted" : "tables.deleted_files_left", [.literal(name)])
        input.dropGonePanel()
    }

    /// The name a save panel offers (input_tables.js export).
    func exportName(_ panel: InputPanel, original: Bool) -> String {
        let method = panel.method ?? ""
        if original, let file = Self.entry(input.state, panel.language, method)?.value(at: ["file"])?.stringValue {
            return String(file.split(separator: "/").last ?? "table")
        }
        let id = InputMethods.tableID(of: method)
        return (id.isEmpty ? "wubi86" : id) + ".tsv"
    }

    func export(_ panel: InputPanel, original: Bool, to out: URL) async {
        guard let tool, let method = panel.method, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            if original {
                guard let file = Self.entry(input.state, panel.language, method)?.value(at: ["file"])?.stringValue else {
                    throw TableToolError(code: "bad_request")
                }
                let skipped = try await tool.exportOriginal(file: file, to: out)
                notice = skipped > 0 ? .filled("tables.exported_skipped", [.literal(out.path), .literal(String(skipped))])
                    : .filled("tables.exported", [.literal(out.path)])
            } else {
                try await tool.exportTSV(panel.language, method, to: out)
                notice = .filled("tables.exported", [.literal(out.path)])
            }
        } catch {
            notice = ((error as? TableToolError) ?? .noAnswer).text
        }
    }

    // MARK: User words

    func loadWords(_ panel: InputPanel) async {
        guard let tool, let method = panel.method else { return }
        do {
            words[Self.key(panel.language, method)] = try await tool.words(panel.language, method)
        } catch {
            notice = ((error as? TableToolError) ?? .noAnswer).text
        }
    }

    /// The code the rule gives a word, for the add sheet's placeholder ("" when it gives none).
    func ruleCode(_ panel: InputPanel, text: String) async -> String {
        guard let tool, let method = panel.method, !text.isEmpty else { return "" }
        return (try? await tool.wordCode(panel.language, method, text: text)) ?? ""
    }

    /// Adds a word: nil when it was added, else why not. The input method reads the table again.
    func addWord(_ panel: InputPanel, text: String, code: String) async -> LocalText? {
        guard let tool, let method = panel.method else { return .key("mac.tables.err_no_tool") }
        do {
            words[Self.key(panel.language, method)] = try await tool.addWord(panel.language, method, text: text, code: code)
            await model.reloadFiles()
            notice = .key("tables.word_added")
            return nil
        } catch {
            return ((error as? TableToolError) ?? .noAnswer).text
        }
    }

    func deleteWord(_ panel: InputPanel, _ word: TableWord) async {
        guard let tool, let method = panel.method else { return }
        do {
            words[Self.key(panel.language, method)] = try await tool.deleteWord(panel.language, method, word)
            await model.reloadFiles()
        } catch {
            notice = ((error as? TableToolError) ?? .noAnswer).text
        }
    }
}
