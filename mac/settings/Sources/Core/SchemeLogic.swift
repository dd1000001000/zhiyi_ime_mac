// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Managing and importing input-scheme packs (the Windows "Manage schemes" dialog and the import of
// the General page: settings/editor_scheme_manager.cc, editor_schemes.cc, and their texts in
// lists_view_model.cc), without a view. The list, the checks and every change of a pack's files are
// zhiyi-scheme's (HelperTool.swift; the Windows code compiled for macOS); choosing a scheme is a
// setting. The views are App/SchemeViews.swift.
//
// Changes take effect at once: an imported scheme is chosen in its picker; after the pack in use
// was replaced the empty patch is sent; before the pack in use is removed the default scheme is
// saved, and nothing is removed when that was not.

import Combine
import Foundation

/// An entry of `zhiyi-scheme list`.
struct SchemeEntry: Identifiable, Equatable, Sendable {
    enum State: String, Sendable {
        case ok, warnings, failed, changed, notChecked = "not_checked", noData = "no_data"
    }

    /// The configuration's value: "xiaohe_shuangpin", "custom:moqi".
    var ref: String
    var packID: String
    var builtin: Bool
    var labelKey: String
    var name: String
    var englishName: String
    var version: String
    var author: String
    var license: String
    /// The format an imported pack was converted from.
    var format: String
    var folder: String
    var state: State
    var warnings: Int
    /// For `.failed`: a scheme.* key, maybe ": details".
    var error: String
    var canDelete: Bool
    var canExport: Bool
    /// The picker offers it (a broken pack is only in the manager).
    var selectable: Bool

    var id: String { ref }

    init?(_ value: JSONValue) {
        func text(_ key: String) -> String { value.value(at: [key])?.stringValue ?? "" }
        func flag(_ key: String) -> Bool { value.value(at: [key])?.boolValue ?? false }
        ref = text("ref")
        packID = text("id")
        guard !ref.isEmpty, !packID.isEmpty else { return nil }
        builtin = flag("builtin")
        labelKey = text("label_key")
        name = text("name")
        englishName = text("name_en")
        version = text("version")
        author = text("author")
        license = text("license")
        format = text("format")
        folder = text("folder")
        state = State(rawValue: text("state")) ?? .failed
        warnings = value.value(at: ["warnings"])?.intValue ?? 0
        error = text("error")
        canDelete = flag("can_delete")
        canExport = flag("can_export")
        selectable = flag("selectable")
    }
}

/// What `zhiyi-scheme list` said.
struct SchemeListing: Equatable, Sendable {
    var shuangpin: [SchemeEntry] = []
    var aux: [SchemeEntry] = []

    subscript(kind: SchemeKind) -> [SchemeEntry] { kind == .shuangpin ? shuangpin : aux }

    init(shuangpin: [SchemeEntry] = [], aux: [SchemeEntry] = []) {
        self.shuangpin = shuangpin
        self.aux = aux
    }

    init?(_ value: JSONValue) {
        guard value.value(at: ["ok"]) == .bool(true), let first = value.value(at: ["shuangpin"])?.arrayValue,
              let second = value.value(at: ["aux"])?.arrayValue else { return nil }
        shuangpin = first.compactMap(SchemeEntry.init)
        aux = second.compactMap(SchemeEntry.init)
    }

    /// The imported schemes the picker of `kind` offers.
    func imported(_ kind: SchemeKind) -> [ImportedScheme] {
        self[kind].filter { !$0.builtin && $0.selectable }.map {
            ImportedScheme(id: $0.packID, name: SchemeText.oneLine($0.name), nameEnglish: SchemeText.oneLine($0.englishName))
        }
    }
}

extension SchemeKind {
    /// The word of the tool's commands.
    var word: String { self == .shuangpin ? "shuangpin" : "aux" }
    var configKey: String { self == .shuangpin ? "engine.shuangpin_scheme" : "advanced.aux_code_scheme" }
    /// What a removed scheme in use is replaced by (scheme_manager.cc default_ref).
    var fallbackRef: String { self == .shuangpin ? "xiaohe_shuangpin" : "components" }
    var fallbackNameKey: String {
        self == .shuangpin ? "general.shuangpin_xiaohe" : "advanced.aux_code_scheme_components"
    }
}

/// The texts about packs, as settings/lists_view_model.cc builds them. What comes out of a pack's
/// files (names, authors, arguments of a message) is kept to one line and a bounded length.
enum SchemeText {
    static let mostCharacters = 200
    /// Warnings listed after an import, issues after a re-check.
    static let mostWarnings = 8
    static let mostIssues = 12
    static let bullet = "\n\u{2022} "

    static func oneLine(_ text: String, most: Int = mostCharacters) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return line.count > most ? String(line.prefix(most)) + "…" : line
    }

    /// "scheme.key: details" -> the key's text with {0} filled.
    static func error(_ error: String) -> LocalText {
        if error.isEmpty { return .key("scheme.err_load_failed") }
        guard let colon = error.firstIndex(of: ":") else { return .key(error) }
        let rest = error[error.index(after: colon)...].drop { $0 == " " }
        return .key(String(error[..<colon]), args: rest.isEmpty ? [] : [oneLine(String(rest))])
    }

    /// A key of the tool's with its arguments ({0}...{9}).
    static func message(_ key: String, _ args: [JSONValue]) -> LocalText {
        .key(key, args: args.prefix(10).map { oneLine($0.stringValue ?? "") })
    }

    static func isError(_ issue: JSONValue) -> Bool { issue.value(at: ["error"]) == .bool(true) }

    static func issue(_ issue: JSONValue) -> LocalText {
        let said = message(issue.value(at: ["key"])?.stringValue ?? "", issue.value(at: ["args"])?.arrayValue ?? [])
        let place = oneLine(issue.value(at: ["where"])?.stringValue ?? "")
        return place.isEmpty ? said : .joined([said, .literal(" (\(place))")], separator: "")
    }

    static func bulleted(_ head: LocalText, _ lines: [LocalText]) -> LocalText {
        .joined([head] + lines.map { .joined([.literal(bullet), $0], separator: "") }, separator: "")
    }

    static func name(_ entry: SchemeEntry) -> LocalText {
        if !entry.labelKey.isEmpty { return .key(entry.labelKey) }
        let own = oneLine(entry.name)
        let english = oneLine(entry.englishName)
        let chinese = own.isEmpty ? entry.packID : own
        return .byLanguage(chinese: .literal(chinese), english: .literal(english.isEmpty ? chinese : english))
    }

    static func source(_ entry: SchemeEntry) -> LocalText {
        if entry.builtin { return .key("scheme.source_builtin") }
        if !entry.format.isEmpty { return .key("scheme.source_converted", args: [oneLine(entry.format, most: 40)]) }
        return .key("scheme.source_imported")
    }

    static func state(_ entry: SchemeEntry) -> LocalText {
        switch entry.state {
        case .ok: return .key("scheme.state_ok")
        case .warnings: return .key("scheme.state_warnings", args: [String(entry.warnings)])
        case .failed: return .filled("scheme.state_failed", [error(entry.error)])
        case .changed: return .key("scheme.changed")
        case .notChecked: return .key("scheme.state_not_checked")
        case .noData: return .key(entry.packID == "user" ? "scheme.state_no_user_table" : "scheme.state_no_data")
        }
    }

    static func details(_ entry: SchemeEntry) -> LocalText {
        var parts: [LocalText] = [.joined([name(entry), .literal("  (\(entry.ref))")], separator: ""), state(entry)]
        if entry.builtin { parts.append(.key("scheme.builtin_note")) }
        return .lines(parts)
    }

    private static func words(_ value: JSONValue?) -> String {
        (value?.arrayValue ?? []).compactMap(\.stringValue).joined(separator: " ")
    }

    /// The key map of a shuangpin scheme (`zhiyi-scheme view`).
    static func keyMap(_ map: JSONValue) -> LocalText {
        guard map.value(at: ["ok"]) == .bool(true) else { return error(map.value(at: ["error"])?.stringValue ?? "") }
        var lines: [LocalText] = [.key("scheme.keys_heading")]
        for cell in map.value(at: ["keys"])?.arrayValue ?? [] {
            let initials = words(cell.value(at: ["initials"])), finals = words(cell.value(at: ["finals"]))
            if initials.isEmpty && finals.isEmpty { continue }
            var parts: [LocalText] = [.literal((cell.value(at: ["key"])?.stringValue ?? "").uppercased())]
            if !initials.isEmpty {
                parts.append(.joined([.key("scheme.keys_initials"), .literal(initials)], separator: " "))
            }
            if !finals.isEmpty { parts.append(.joined([.key("scheme.keys_finals"), .literal(finals)], separator: " ")) }
            lines.append(.joined(parts, separator: "   "))
        }
        /// [syllable, [codes]] pairs as "syllable = codes, ...".
        func pairs(_ key: String) -> String {
            (map.value(at: [key])?.arrayValue ?? []).compactMap { pair -> String? in
                guard let items = pair.arrayValue, items.count == 2, let syllable = items[0].stringValue else { return nil }
                return "\(syllable) = \(words(items[1]))"
            }.joined(separator: ", ")
        }
        let zero = pairs("zero_initials"), exceptions = pairs("exceptions")
        if !zero.isEmpty { lines.append(.key("scheme.keys_zero", args: [zero])) }
        if !exceptions.isEmpty { lines.append(.key("scheme.keys_exceptions", args: [exceptions])) }
        let single = words(map.value(at: ["single_key_codes"]))
        if !single.isEmpty { lines.append(.key("scheme.keys_single", args: [single])) }
        let erhua = map.value(at: ["erhua_key"])?.stringValue ?? ""
        lines.append(erhua.isEmpty ? .key("scheme.keys_no_erhua") : .key("scheme.keys_erhua", args: [erhua]))
        return .lines(lines)
    }

    /// The summary of an aux-code table (`zhiyi-scheme view`).
    static func table(_ table: JSONValue) -> LocalText {
        guard table.value(at: ["ok"]) == .bool(true) else { return error(table.value(at: ["error"])?.stringValue ?? "") }
        func number(_ key: String) -> Int { table.value(at: [key])?.intValue ?? 0 }
        let covered = number("common_covered"), total = number("common_total")
        var lines: [LocalText] = [
            .key("scheme.table_stats", args: ["lines_read", "skipped", "characters", "max_code_len"].map { String(number($0)) }),
            .key("scheme.table_common", args: [String(covered), String(total), String(total > 0 ? covered * 100 / total : 0)]),
        ]
        let samples = (table.value(at: ["samples"])?.arrayValue ?? []).compactMap { pair -> String? in
            guard let items = pair.arrayValue, items.count == 2, let character = items[0].stringValue else { return nil }
            return character + " " + (items[1].arrayValue ?? []).compactMap(\.stringValue).joined(separator: ",")
        }.joined(separator: "   ")
        if !samples.isEmpty { lines.append(.key("scheme.table_samples", args: [samples])) }
        return .lines(lines)
    }

    /// What a re-check found (`zhiyi-scheme check`).
    static func recheck(_ result: JSONValue) -> LocalText {
        guard let issues = result.value(at: ["issues"])?.arrayValue else {
            return error(result.value(at: ["error_key"])?.stringValue ?? "")
        }
        let warnings = issues.filter { !isError($0) }.count
        let head: LocalText = result.value(at: ["ok"]) == .bool(true)
            ? (warnings > 0 ? .key("scheme.recheck_warnings", args: [String(warnings)]) : .key("scheme.recheck_ok"))
            : .key("scheme.recheck_failed")
        return bulleted(head, issues.prefix(mostIssues).map(issue))
    }

    /// Why an import was refused: the first error of the check, else the import's own.
    static func importFailed(_ result: JSONValue) -> LocalText {
        var reason = (result.value(at: ["issues"])?.arrayValue ?? []).first(where: isError).map(issue)
        let key = result.value(at: ["error_key"])?.stringValue ?? ""
        if reason == nil && !key.isEmpty { reason = message(key, result.value(at: ["error_args"])?.arrayValue ?? []) }
        return .filled("scheme.import_failed", [reason ?? .key("scheme.err_not_package")])
    }

    /// `chosen`: a method uses it now; else that method's aux codes are off (scheme_import_done_text).
    static func importDone(_ result: JSONValue, chosen: Bool) -> LocalText {
        let head: LocalText = .key(chosen ? "scheme.import_done" : "scheme.import_done_off", args: [result.value(at: ["id"])?.stringValue ?? ""])
        var lines: [LocalText] = []
        if result.value(at: ["converted"]) == .bool(true) {
            // A table file made into a pack (Windows 1.9.1, issue #91; lists_view_model.cc
            // scheme_import_done_text): how it read, and a line it skipped.
            func text(_ key: String) -> String { oneLine(result.value(at: [key])?.stringValue ?? "", most: 40) }
            func number(_ key: String) -> String { String(result.value(at: [key])?.intValue ?? 0) }
            lines.append(.key("aux_import.done", args: [text("format"), text("encoding"), number("chars"), number("skipped")]))
            if let example = result.value(at: ["skipped_examples"])?.arrayValue?.first?.stringValue {
                lines.append(.key("aux_import.skipped_example", args: [oneLine(example)]))
            }
            // Parts of lines that were read (Windows 1.9.3), and the reading taken off the codes.
            if let example = result.value(at: ["dropped_examples"])?.arrayValue?.first?.stringValue {
                lines.append(.key("aux_import.dropped", args: [number("dropped"), oneLine(example)]))
            }
            if let reading = result.value(at: ["reading"])?.stringValue, !reading.isEmpty {
                lines.append(.filled("aux_import.reading_removed", [.key(reading)]))
                if number("no_aux") != "0" { lines.append(.key("aux_import.no_aux", args: [number("no_aux")])) }
            }
        }
        lines += (result.value(at: ["issues"])?.arrayValue ?? []).filter { !isError($0) }.prefix(mostWarnings).map(issue)
        let ignored = (result.value(at: ["ignored_files"])?.arrayValue ?? []).compactMap(\.stringValue)
        if !ignored.isEmpty {
            lines.append(.key("scheme.warn_ignored_files", args: [oneLine(ignored.joined(separator: ", "))]))
        }
        return bulleted(head, lines)
    }
}

/// A row of the manager's list, in the interface language.
struct SchemeRow: Identifiable, Equatable, Sendable {
    enum Tone: Equatable, Sendable { case plain, warning, error }
    var id: String
    var name: String
    var source: String
    /// Version, author and license, those there are, with their column names.
    var facts: String
    var state: String
    var tone: Tone
    var inUse: Bool
}

struct SchemeQuestion: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// A pack of this id is imported: replace it, keep both, or neither.
        case exists
        /// A table of several aux schemes (a CSV of a column each, Windows 1.9.1): import which one,
        /// or none.
        case column([String])
        case delete(SchemeKind, String)
    }
    var kind: Kind
    var text: LocalText
}

@MainActor
final class SchemeController: ObservableObject {
    let model: ConfigModel
    let catalog: SchemeCatalog
    /// nil: the input method around this program has no zhiyi-scheme (or there is none around it).
    let tool: (any HelperTool)?
    private let staging: StagingArea
    private let openFolder: @MainActor (URL) -> Bool

    /// The manager is on the screen.
    @Published var managing = false
    @Published private(set) var tab = SchemeKind.shuangpin
    @Published private(set) var working = false
    @Published private var selected: [SchemeKind: String] = [:]
    /// A key map, a table or what a re-check said, in place of the chosen row's details.
    @Published private(set) var shown: (ref: String, text: LocalText, table: Bool)?
    @Published private(set) var question: SchemeQuestion?
    /// What an import or another action had to say, to be acknowledged.
    @Published var message: LocalText?

    /// The Languages & input page (Core/InputLogic.swift): an import from a method's panel is chosen
    /// for that method (`importPath`, one of its methods.<l>.<m>.*_scheme paths).
    weak var input: InputController?
    var importPath: String?

    /// An import waiting for "replace or keep both", or for the column of a table; the column chosen.
    private var held: StagingArea.Item?
    private var heldColumn: Int?
    private var watching: AnyCancellable?

    init(model: ConfigModel, catalog: SchemeCatalog, tool: (any HelperTool)?, staging: StagingArea,
         openFolder: @escaping @MainActor (URL) -> Bool = { _ in false }) {
        self.model = model
        self.catalog = catalog
        self.tool = tool
        self.staging = staging
        self.openFolder = openFolder
        // The rows are the catalog's.
        watching = catalog.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }

    // MARK: What the manager shows

    func entries(_ kind: SchemeKind) -> [SchemeEntry] { catalog.found?.listed?[kind] ?? [] }

    func inUse(_ kind: SchemeKind) -> String { model.string(kind.configKey) }

    /// The row the buttons act on: the picked one, else the one in use, else the first.
    var chosen: SchemeEntry? {
        let entries = entries(tab)
        for ref in [selected[tab], inUse(tab)] {
            if let entry = entries.first(where: { $0.ref == ref }) { return entry }
        }
        return entries.first
    }

    func rows(_ strings: UIStrings) -> [SchemeRow] {
        let inUse = inUse(tab)
        return entries(tab).map { entry in
            let facts: [(String, String)] = [("scheme.col_version", entry.version), ("scheme.col_author", entry.author),
                                             ("scheme.col_license", entry.license)]
            let tone: SchemeRow.Tone
            switch entry.state {
            case .ok, .notChecked: tone = .plain
            case .warnings, .changed, .noData: tone = .warning
            case .failed: tone = .error
            }
            return SchemeRow(
                id: entry.ref, name: SchemeText.name(entry).resolve(strings),
                source: SchemeText.source(entry).resolve(strings),
                facts: facts.filter { !$0.1.isEmpty }
                    .map { "\(strings($0.0)) \(SchemeText.oneLine($0.1, most: 60))" }.joined(separator: " · "),
                state: SchemeText.state(entry).resolve(strings), tone: tone, inUse: entry.ref == inUse)
        }
    }

    /// The box under the list; `table`: columns of letters, in a fixed width.
    func details(_ strings: UIStrings) -> (text: String, table: Bool) {
        guard let entry = chosen else { return (strings("scheme.details_none"), false) }
        if let shown, shown.ref == entry.ref { return (shown.text.resolve(strings), shown.table) }
        return (SchemeText.details(entry).resolve(strings), false)
    }

    // MARK: Opening, picking

    @discardableResult
    func open(_ kind: SchemeKind) -> Task<Void, Never> {
        tab = kind
        selected = [:]
        shown = nil
        managing = true
        return Task { await catalog.load() }
    }

    func show(tab kind: SchemeKind) {
        tab = kind
        shown = nil
    }

    func select(_ ref: String) {
        selected[tab] = ref
        shown = nil
    }

    // MARK: Importing

    /// A zip, or an aux-code table (Windows 1.9.1: the tool converts it), picked in the file panel. It is copied to the staging area first: this program was
    /// given the file, the tool was not.
    func importPack(_ url: URL) async {
        guard let tool else {
            message = .key("mac.scheme.no_tool")
            return
        }
        guard !working, held == nil, question == nil else { return }
        working = true
        defer { working = false }
        let item: StagingArea.Item
        do {
            item = try staging.stage(copyOf: url)
        } catch {
            message = .filled("scheme.import_failed", [.literal(Self.reason(error))])
            return
        }
        await runImport(tool, item: item, mode: nil, column: nil)
    }

    /// `column`: the scheme of a table of several (`--column`, 0 = the first), as chosen; kept for the
    /// answer to "replace or keep both" (web_api_lists.cc PendingImport.column).
    private func runImport(_ tool: any HelperTool, item: StagingArea.Item, mode: String?, column: Int?) async {
        let answer = await tool.run(["import", item.path] + (mode.map { [$0] } ?? [])
                                    + (column.map { ["--column", String($0)] } ?? []))
        let value = answer.flatMap { try? JSONValue.parse($0.output) }
        func text(_ key: String) -> String { value?.value(at: [key])?.stringValue ?? "" }
        if column == nil, value?.value(at: ["needs_column"]) == .bool(true) {
            let columns = (value?.value(at: ["columns"])?.arrayValue ?? []).map { SchemeText.oneLine($0.stringValue ?? "", most: 60) }
            if !columns.isEmpty {
                held = item
                heldColumn = nil
                question = SchemeQuestion(kind: .column(columns), text: .key("aux_import.pick_column"))
                return
            }
        }
        if mode == nil, value?.value(at: ["id_taken"]) == .bool(true), !text("free_id").isEmpty {
            held = item
            heldColumn = column
            question = SchemeQuestion(kind: .exists,
                                      text: .key("scheme.import_exists_sheet", args: [text("id"), text("free_id")]))
            return
        }
        staging.discard(item)
        guard let value, value.value(at: ["ok"]) == .bool(true), answer?.status == 0 else {
            if value?.value(at: ["id_taken"]) == .bool(true) {
                message = .filled("scheme.import_failed", [.key("scheme.err_id_taken", args: [text("id")])])
            } else if let value, value.value(at: ["ok"]) != nil {
                message = SchemeText.importFailed(value)
            } else {
                message = .filled("scheme.import_failed", [.literal(Self.said(answer))])
            }
            return
        }
        let ref = text("ref")
        let kind: SchemeKind = text("kind") == SchemeKind.aux.word ? .aux : .shuangpin
        // Read before choosing it: a pack that was in use and has been replaced is read again.
        let wasInUse = SchemeKind.allCases.contains { inUse($0) == ref }
        await catalog.load()
        let chosen = choose(kind, ref)
        importPath = nil
        await model.flush()
        if value.value(at: ["replaced"]) == .bool(true) && wasInUse { await model.reloadFiles() }
        message = SchemeText.importDone(value, chosen: chosen)
    }

    /// Chooses the imported scheme (web_api_lists.cc choose_scheme). The pack says its kind itself, and
    /// it can be the other one than the import button's. The method the import came from takes it in its
    /// setting of that kind; not while its aux codes are off (false: the others keep theirs). Without a
    /// method, or one without such a setting: Simplified shuangpin's / full pinyin's, else the old key.
    private func choose(_ kind: SchemeKind, _ ref: String) -> Bool {
        let field = kind == .shuangpin ? "shuangpin_scheme" : "aux_code_scheme"
        if let input {
            if let path = importPath, path.hasPrefix("methods."), let dot = path.lastIndex(of: ".") {
                let error = input.trySet(path[...dot] + field, .string(ref))
                if error != .unknownPath { return error == nil }
            }
            let simplified = kind == .shuangpin ? "methods.zh_hans.shuangpin." : "methods.zh_hans.full."
            if input.trySet(simplified + field, .string(ref)) == nil { return true }
        }
        model.set(kind.configKey, .string(ref))
        return true
    }

    /// The answer to "a scheme of this name is imported": "--replace", "--rename", or nil for
    /// neither. The question leaves the screen before this returns, as every alert button must.
    @discardableResult
    func answerExists(_ mode: String?) -> Task<Void, Never>? {
        guard question?.kind == .exists, let held, let tool else { return nil }
        let column = heldColumn
        question = nil
        self.held = nil
        heldColumn = nil
        guard let mode else {
            staging.discard(held)
            return nil
        }
        working = true
        return Task {
            await self.runImport(tool, item: held, mode: mode, column: column)
            self.working = false
        }
    }

    /// The answer to "import which scheme of this table": the index of its column, or nil for none
    /// (schemes.js ask "column"). The question leaves the screen before this returns.
    @discardableResult
    func answerColumn(_ index: Int?) -> Task<Void, Never>? {
        guard case let .column(columns)? = question?.kind, let held, let tool else { return nil }
        question = nil
        self.held = nil
        heldColumn = nil
        guard let index, columns.indices.contains(index) else {
            staging.discard(held)
            return nil
        }
        working = true
        return Task {
            await self.runImport(tool, item: held, mode: nil, column: index)
            self.working = false
        }
    }

    // MARK: Looking at a pack

    func recheck() async {
        guard let tool, let entry = chosen, !entry.builtin, !working else { return }
        let kind = tab
        working = true
        defer { working = false }
        let value = await run(tool, ["check", kind.word, entry.ref])
        await catalog.load()
        guard let value else { return }
        select(entry.ref)
        shown = (entry.ref, SchemeText.recheck(value), false)
    }

    /// The key map of a shuangpin scheme, the summary of an aux-code table.
    func view() async {
        guard let tool, let entry = chosen, !working else { return }
        let kind = tab
        working = true
        defer { working = false }
        guard let value = await run(tool, ["view", kind.word, entry.ref]) else { return }
        selected[kind] = entry.ref
        shown = (entry.ref, kind == .shuangpin ? SchemeText.keyMap(value) : SchemeText.table(value), true)
    }

    func openChosenFolder() {
        guard let entry = chosen, entry.folder.hasPrefix("/") else { return }
        if !openFolder(URL(fileURLWithPath: entry.folder, isDirectory: true)) {
            message = .key("mac.scheme.folder_failed", args: [entry.folder])
        }
    }

    // MARK: Exporting

    /// The name the save panel starts with.
    var exportName: String { (chosen?.packID ?? "scheme") + ".zip" }

    /// The tool writes into the staging area; the file is then moved where the person chose.
    func export(_ ref: String, to destination: URL) async {
        let kind = tab
        guard let tool, !working, entries(kind).contains(where: { $0.ref == ref && $0.canExport }) else { return }
        working = true
        defer { working = false }
        let item: StagingArea.Item
        do {
            item = try staging.slot(named: "pack.zip")
        } catch {
            message = .key("scheme.err_export_write")
            return
        }
        guard let value = await run(tool, ["export", kind.word, ref, item.path]) else {
            staging.discard(item)
            return
        }
        guard value.value(at: ["ok"]) == .bool(true) else {
            staging.discard(item)
            message = SchemeText.error(value.value(at: ["error_key"])?.stringValue ?? "")
            return
        }
        do {
            try staging.deliver(item, to: destination)
            message = .key("scheme.export_done", args: [destination.path])
        } catch {
            message = .key("scheme.err_export_write")
        }
    }

    // MARK: Deleting

    func askDelete() {
        guard question == nil, !working, let entry = chosen, entry.canDelete else { return }
        selected[tab] = entry.ref
        let name = SchemeText.name(entry)
        let text: LocalText = model.schemeRefs(tab).contains(entry.ref)
            ? .filled("scheme.delete_in_use", [name, .key(tab.fallbackNameKey)])
            : .filled("scheme.delete_confirm", [name])
        question = SchemeQuestion(kind: .delete(tab, entry.ref), text: text)
    }

    @discardableResult
    func answerDelete(_ yes: Bool) -> Task<Void, Never>? {
        guard case let .delete(kind, ref)? = question?.kind else { return nil }
        question = nil
        guard yes, let tool, !working, let entry = entries(kind).first(where: { $0.ref == ref }) else { return nil }
        working = true
        return Task { await self.delete(entry, kind: kind, with: tool) }
    }

    private func delete(_ entry: SchemeEntry, kind: SchemeKind, with tool: any HelperTool) async {
        defer { working = false }
        // The old key, and every method that uses it (input_view_model.cc replace_scheme).
        let used = model.schemeRefs(kind).contains(entry.ref)
        if used {
            let failedBefore = model.failedSaves
            model.replaceScheme(kind, from: entry.ref, to: kind.fallbackRef)
            await model.flush()
            // Not removed while the input method may still use it (the failed save was reported).
            guard model.failedSaves == failedBefore, !model.schemeRefs(kind).contains(entry.ref) else { return }
        }
        let value = await run(tool, ["remove", kind.word, entry.ref])
        await catalog.load()
        shown = nil
        guard let value else { return }
        if value.value(at: ["ok"]) != .bool(true) {
            message = SchemeText.error(value.value(at: ["error_key"])?.stringValue ?? "")
        } else {
            selected[kind] = nil
            if used {
                message = .filled("scheme.deleted_fallback", [SchemeText.name(entry), .key(kind.fallbackNameKey)])
            }
        }
    }

    // MARK: The tool

    /// The tool's answer; nil (and a message) when it gave none.
    private func run(_ tool: any HelperTool, _ arguments: [String]) async -> JSONValue? {
        let answer = await tool.run(arguments)
        if let value = answer.flatMap({ try? JSONValue.parse($0.output) }), value.value(at: ["ok"]) != nil { return value }
        message = .key("mac.scheme.tool_failed", args: [Self.said(answer)])
        return nil
    }

    private static func said(_ answer: HelperOutput?) -> String {
        let line = SchemeText.oneLine(answer?.message ?? "")
        return line.isEmpty ? "?" : line
    }

    private static func reason(_ error: Error) -> String {
        if case let .errno(code, _)? = error as? SettingsError { return String(cString: strerror(code)) }
        return error.localizedDescription
    }
}
