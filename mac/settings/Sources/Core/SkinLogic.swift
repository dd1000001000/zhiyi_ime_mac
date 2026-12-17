// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the Skins page does (the Windows Skins page: settings/lists_view_model.cc skin_rows and its
// texts, web_api_lists.cc), without a view. The list, the checks and every change of a skin's files
// are zhiyi-skin's (HelperTool.swift); choosing a skin or a built-in look is a settings patch
// (ConfigModel.chooseSkin). The views are App/SkinPage.swift and App/SkinViews.swift.
//
// Following the system's light / dark appearance (lists_view_model.cc skin_follows, skin_mode_id,
// skin_follow_patch, skin_mode_patch): with no skin chosen and theme_follow_system on, the box uses
// skin_light or skin_dark by the appearance ("" for the built-in look of that mode); the list then
// says which row is the look of each mode, and "for light" / "for dark" choose it.
//
// Around replacing and removing a skin in use (mac/bridge/README.md "User skins"): after a
// replacement the empty patch is sent, so the input method reads the files again; before a removal
// the keys that name it (skin, skin_light, skin_dark) are saved as "", nothing is removed when that
// was not, and they are written back when the skin could not be removed.

import Combine
import Foundation

/// A message of the tool in both languages, with the place in skin.json it is about.
struct SkinMessage: Equatable, Sendable {
    var chinese: String
    var english: String
    var pointer: String

    init(chinese: String, english: String, pointer: String = "") {
        self.chinese = chinese
        self.english = english
        self.pointer = pointer
    }

    /// {"zh", "en", "pointer"?}; nil when it says nothing.
    init?(_ value: JSONValue?) {
        guard let value, value.objectValue != nil else { return nil }
        chinese = value.value(at: ["zh"])?.stringValue ?? ""
        english = value.value(at: ["en"])?.stringValue ?? ""
        pointer = value.value(at: ["pointer"])?.stringValue ?? ""
        if chinese.isEmpty && english.isEmpty { return nil }
    }

    /// One line, as skin_diagnostic_text of the Windows page.
    func text(english wantsEnglish: Bool) -> String {
        let said = wantsEnglish ? english : chinese
        return SkinRules.oneLine(pointer.isEmpty ? said : "\(said) (\(pointer))")
    }
}

/// The five colors of a skin's small picture, "#RRGGBB".
struct SkinColors: Equatable, Sendable {
    var background: String
    var border: String
    var text: String
    var highlightBackground: String
    var highlightText: String
}

/// An entry of `zhiyi-skin list --json`.
struct SkinEntry: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var englishName: String
    /// "look" (the built-in light and dark), "user" or "built-in" (installed with the app).
    var origin: String
    var ok: Bool
    /// The configured skin whose folder is gone.
    var missing: Bool
    var warnings: Int
    var author: String
    var version: String
    var summary: String
    var renamable: Bool
    var deletable: Bool
    var look: SkinColors?
    var problem: SkinMessage?
    /// What choosing it writes.
    var patch: JSONValue?

    var isLook: Bool { origin == "look" }

    init?(_ value: JSONValue) {
        func text(_ key: String) -> String { value.value(at: [key])?.stringValue ?? "" }
        func flag(_ key: String) -> Bool { value.value(at: [key])?.boolValue ?? false }
        id = text("id")
        guard !id.isEmpty else { return nil }
        name = text("name")
        englishName = text("name_en")
        origin = text("origin")
        ok = flag("ok")
        missing = flag("missing")
        warnings = value.value(at: ["warnings"])?.intValue ?? 0
        author = text("author")
        version = text("version")
        summary = text("description")
        renamable = flag("renamable")
        deletable = flag("deletable")
        if let colors = value.value(at: ["look"]) {
            func color(_ key: String) -> String { colors.value(at: [key])?.stringValue ?? "" }
            look = SkinColors(background: color("background"), border: color("border"), text: color("text"),
                              highlightBackground: color("highlight_background"), highlightText: color("highlight_text"))
        }
        problem = SkinMessage(value.value(at: ["problem"]))
        patch = value.value(at: ["patch"])
    }

    /// The configured skin when the list does not have it.
    init(missing id: String) {
        self.id = id
        name = id
        englishName = id
        origin = "user"
        ok = false
        missing = true
        warnings = 0
        author = ""
        version = ""
        summary = ""
        renamable = false
        deletable = false
    }
}

/// What the input method made of the skin it was asked to use (<data>/local/skin_status.json).
struct SkinReport: Equatable, Sendable {
    var id: String
    var usingLastGood: Bool
    var imagesDisabled: Bool
    var lastWarning: SkinMessage?

    init?(_ value: JSONValue) {
        guard let id = value.value(at: ["id"])?.stringValue, !id.isEmpty else { return nil }
        self.id = id
        usingLastGood = value.value(at: ["using_last_good"])?.boolValue ?? false
        imagesDisabled = value.value(at: ["images_disabled"])?.boolValue ?? false
        lastWarning = SkinMessage(value.value(at: ["warnings"])?.arrayValue?.last)
    }
}

enum SkinRules {
    /// The built-in looks.
    static let light = "@light"
    static let dark = "@dark"
    /// The longest name the rename box takes (skin.rename_prompt).
    static let mostNameCharacters = 40

    /// The entry the settings name: nil while the box follows the system and no skin is chosen.
    static func inUse(skin: String, theme: String, followsSystem: Bool) -> String? {
        if !skin.isEmpty { return skin }
        if followsSystem { return nil }
        return theme == "moon_dark" ? dark : light
    }

    /// Whether the system appearance is dark now: the global "AppleInterfaceStyle" is "Dark" then
    /// (also while it changes by the time of day), and absent in the light appearance.
    static func systemIsDark() -> Bool {
        UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    }

    /// The keys that choose a skin by the appearance.
    static let modeKeys = ["skin_light", "skin_dark"]

    /// Whether the box follows the appearance (skin_follows): no skin chosen, theme_follow_system on.
    @MainActor
    static func follows(_ model: ConfigModel) -> Bool {
        model.string("skin").isEmpty && model.bool("theme_follow_system")
    }

    /// The entry used in the light or dark appearance while following (skin_mode_id).
    @MainActor
    static func modeID(_ model: ConfigModel, dark: Bool) -> String {
        let chosen = model.string(dark ? "skin_dark" : "skin_light")
        return chosen.isEmpty ? (dark ? SkinRules.dark : light) : chosen
    }

    /// What "for light" / "for dark" writes for an entry (skin_mode_patch): a built-in look is the
    /// look of its own mode only, written as "".
    static func modePatch(_ entry: SkinEntry, dark: Bool) -> JSONValue? {
        if entry.id == (dark ? light : SkinRules.dark) { return nil }
        return .object([dark ? "skin_dark" : "skin_light": .string(entry.isLook ? "" : entry.id)])
    }

    /// What "Use" writes: the entry's patch, which always ends following (skin_use).
    static func usePatch(_ entry: SkinEntry) -> JSONValue? {
        guard var members = entry.patch?.objectValue else { return nil }
        members["theme_follow_system"] = .bool(false)
        return .object(members)
    }

    static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    /// The names in the list: a look's from the strings files, a skin's in the language, two skins of
    /// one name told apart by their folder names.
    static func names(_ entries: [SkinEntry], strings: UIStrings) -> [String: String] {
        let english = isEnglish(strings)
        var names = entries.map { entry -> String in
            if entry.isLook { return strings(entry.id == dark ? "skin.builtin_dark" : "skin.builtin_light") }
            let own = oneLine(english && !entry.englishName.isEmpty ? entry.englishName : entry.name)
            return own.isEmpty ? entry.id : own
        }
        let before = names
        for (index, entry) in entries.enumerated() where before.filter({ $0 == before[index] }).count > 1 {
            names[index] += " (\(entry.id))"
        }
        return Dictionary(zip(entries.map(\.id), names), uniquingKeysWith: { first, _ in first })
    }

    /// The name the rename box starts with (without the folder name a list of two adds).
    static func renameStart(shown: String, id: String) -> String {
        let suffix = " (\(id))"
        return shown.count > suffix.count && shown.hasSuffix(suffix) ? String(shown.dropLast(suffix.count)) : shown
    }

    static func isEnglish(_ strings: UIStrings) -> Bool { !strings.language.hasPrefix("zh") }
}

/// A row of the list, in the interface language.
struct SkinRow: Identifiable, Equatable, Sendable {
    struct Tag: Equatable, Sendable {
        enum Kind: Equatable, Sendable { case use, plain, error }
        var text: String
        var kind: Kind
    }

    var id: String
    var name: String
    var tags: [Tag]
    var detail: String
    var isError: Bool
    var inUse: Bool
    var canUse: Bool
    /// While following: the row is the look of that mode.
    var forLight = false
    var forDark = false
    /// "For light" / "for dark" may choose it (the built-in dark is not a light look, and so on).
    var canLight = false
    var canDark = false
    var canRename: Bool
    var canDelete: Bool
    var look: SkinColors?
}

struct SkinQuestion: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// The skin of this id is there already: replace it, keep both, or neither.
        case exists
        case delete(String)
    }
    let id = UUID()
    var kind: Kind
    var text: LocalText

    static func == (a: SkinQuestion, b: SkinQuestion) -> Bool { a.kind == b.kind && a.text == b.text }
}

struct SkinRename: Equatable, Sendable {
    var id: String
    var name: String
}

@MainActor
final class SkinController: ObservableObject {
    let model: ConfigModel
    /// nil: the input method around this program has no zhiyi-skin (or there is none around it).
    let tool: (any HelperTool)?
    private let staging: StagingArea
    private let locator: any PhraseFolderLocator
    private let openFolder: @MainActor (URL) -> Bool
    /// Whether the system appearance is dark now (turning following off keeps that mode's look).
    private let systemIsDark: @MainActor () -> Bool

    @Published private(set) var entries: [SkinEntry] = []
    @Published private(set) var loaded = false
    @Published private(set) var working = false
    @Published private(set) var selected = ""
    /// Why there is no list.
    @Published private(set) var problem: LocalText?
    /// What the last import had to say, until another row is picked.
    @Published private(set) var note: LocalText?
    @Published private(set) var question: SkinQuestion?
    /// Something that did not work, to be acknowledged.
    @Published var failure: LocalText?
    @Published var renaming: SkinRename?
    /// What `validate` said of a skin: its errors, else its warnings.
    @Published private(set) var diagnostics: [String: (errors: [SkinMessage], warnings: [SkinMessage])] = [:]
    @Published private(set) var report: SkinReport?

    /// An import waiting for "replace or keep both".
    private var held: (path: String, item: StagingArea.Item?, id: String)?
    private var listing = 0

    init(model: ConfigModel, tool: (any HelperTool)?, staging: StagingArea, locator: any PhraseFolderLocator,
         openFolder: @escaping @MainActor (URL) -> Bool = { _ in false },
         systemIsDark: @escaping @MainActor () -> Bool = { false }) {
        self.model = model
        self.systemIsDark = systemIsDark
        self.tool = tool
        self.staging = staging
        self.locator = locator
        self.openFolder = openFolder
    }

    // MARK: What the page shows

    var inUse: String? {
        SkinRules.inUse(skin: model.string("skin"), theme: model.string("theme"),
                        followsSystem: model.bool("theme_follow_system"))
    }

    /// The list: what the tool has, and the configured skin (while following, each mode's) when its
    /// folder is gone, so that saving does not drop it.
    var listed: [SkinEntry] {
        let configured = following ? SkinRules.modeKeys.map(model.string) : [model.string("skin")]
        var out = entries.filter { !$0.missing || configured.contains($0.id) }
        for id in configured where loaded && !id.isEmpty && !out.contains(where: { $0.id == id }) {
            out.append(SkinEntry(missing: id))
        }
        return out
    }

    /// The switch "follow the system's light / dark appearance".
    var following: Bool { SkinRules.follows(model) }

    func rows(_ strings: UIStrings) -> [SkinRow] {
        let entries = listed
        let names = SkinRules.names(entries, strings: strings)
        let inUse = inUse
        let following = following
        let lightID = following ? SkinRules.modeID(model, dark: false) : nil
        let darkID = following ? SkinRules.modeID(model, dark: true) : nil
        return entries.map { entry in
            var tags: [SkinRow.Tag] = []
            if entry.id == inUse { tags.append(.init(text: strings("skin.tag_in_use"), kind: .use)) }
            // While following: the look of each mode, built-in or the skin chosen for it.
            let forLight = entry.id == lightID
            let forDark = entry.id == darkID
            if forLight { tags.append(.init(text: strings("skin.tag_light"), kind: .use)) }
            if forDark { tags.append(.init(text: strings("skin.tag_dark"), kind: .use)) }
            if entry.isLook { tags.append(.init(text: strings("skin.tag_builtin"), kind: .plain)) }
            if entry.origin == "built-in" { tags.append(.init(text: strings("skin.tag_packaged"), kind: .plain)) }
            if entry.missing || !entry.ok {
                tags.append(.init(text: strings("skin.tag_broken"), kind: .error))
            } else if entry.warnings > 0 {
                tags.append(.init(text: strings("skin.tag_warnings"), kind: .plain))
            }
            var detail = ""
            var isError = false
            if entry.isLook {
                detail = strings(entry.id == SkinRules.dark ? "skin.builtin_dark_hint" : "skin.builtin_light_hint")
            } else if entry.missing {
                detail = strings("skin.status_missing")
                isError = true
            } else if !entry.ok {
                detail = entry.problem?.text(english: SkinRules.isEnglish(strings)) ?? ""
                isError = true
            } else {
                detail = [entry.author, entry.version.isEmpty ? "" : "v" + entry.version, entry.summary]
                    .map(SkinRules.oneLine).filter { !$0.isEmpty }.joined(separator: " · ")
            }
            let canUse = entry.ok && !entry.missing && entry.patch != nil
            return SkinRow(id: entry.id, name: names[entry.id] ?? entry.id, tags: tags, detail: detail, isError: isError,
                           inUse: entry.id == inUse, canUse: canUse, forLight: forLight, forDark: forDark,
                           canLight: canUse && entry.id != SkinRules.dark, canDark: canUse && entry.id != SkinRules.light,
                           canRename: !entry.missing && entry.renamable, canDelete: !entry.missing && entry.deletable,
                           look: entry.look)
        }
    }

    /// The row the buttons act on: the picked one, else the one in use (while following, the look
    /// of the present appearance), else the first.
    var chosen: String {
        let ids = listed.map(\.id)
        if ids.contains(selected) { return selected }
        if let inUse, ids.contains(inUse) { return inUse }
        if following, case let id = SkinRules.modeID(model, dark: systemIsDark()), ids.contains(id) { return id }
        return ids.first ?? ""
    }

    /// The line under the list about the chosen row (skin_status_text).
    func statusLine(_ strings: UIStrings) -> String {
        if let note { return note.resolve(strings) }
        guard let entry = listed.first(where: { $0.id == chosen }) else { return strings("skin.status_pick") }
        let english = SkinRules.isEnglish(strings)
        let following = following
        if entry.isLook { return strings(following ? "skin.status_builtin_mode" : "skin.status_builtin") }
        if entry.missing { return strings("skin.status_missing") }
        let said = diagnostics[entry.id]
        let reported = report?.id == entry.id ? report : nil
        if !entry.ok {
            let message = said?.errors.first ?? entry.problem
            return strings.format(reported?.usingLastGood == true ? "skin.status_last_good" : "skin.status_error",
                                  [message?.text(english: english) ?? ""])
        }
        if reported?.imagesDisabled == true, let warning = reported?.lastWarning { return warning.text(english: english) }
        if let warning = said?.warnings.first { return strings.format("skin.status_warning", [warning.text(english: english)]) }
        if following {
            let forMode = entry.id == SkinRules.modeID(model, dark: false) || entry.id == SkinRules.modeID(model, dark: true)
            return strings(forMode ? "skin.status_mode_in_use" : "skin.status_pick_mode")
        }
        return strings(entry.id == inUse ? "skin.status_in_use" : "skin.status_pick")
    }

    // MARK: Reading

    /// The list again (the page appears, the program is activated, Refresh, after a change).
    func load() async {
        guard let tool else {
            problem = .key("mac.skin.no_tool")
            return
        }
        listing += 1
        let ticket = listing
        let answer = await tool.run(["list", "--json"])
        guard ticket == listing else { return }  // a later call answers
        guard let answer, answer.status == 0, let value = try? JSONValue.parse(answer.output), let items = value.arrayValue else {
            problem = .key("mac.skin.list_failed", args: [Self.said(answer)])
            return
        }
        problem = nil
        entries = items.compactMap(SkinEntry.init)
        loaded = true
        diagnostics = [:]
        report = await readReport()
        await readDiagnostics()
    }

    private func readReport() async -> SkinReport? {
        guard let folder = try? await locator.dataFolder() else { return nil }
        let url = folder.appendingPathComponent("local/skin_status.json")
        guard let data = try? Data(contentsOf: url), data.count < 1 << 20, let value = try? JSONValue.parse(data) else { return nil }
        return SkinReport(value)
    }

    /// The messages of the chosen skin, when the list says there are some.
    private func readDiagnostics() async {
        let id = chosen
        guard let tool, diagnostics[id] == nil, let entry = listed.first(where: { $0.id == id }),
              !entry.isLook, !entry.missing, !entry.ok || entry.warnings > 0 else { return }
        guard let answer = await tool.run(["validate", id, "--json"]), let value = try? JSONValue.parse(answer.output) else { return }
        func messages(_ key: String) -> [SkinMessage] {
            (value.value(at: [key])?.arrayValue ?? []).compactMap { SkinMessage($0) }
        }
        diagnostics[id] = (messages("errors"), messages("warnings"))
    }

    /// A row was clicked.
    @discardableResult
    func select(_ id: String) -> Task<Void, Never> {
        if selected != id { note = nil }
        selected = id
        return Task { await readDiagnostics() }
    }

    // MARK: Choosing

    /// Use (or a double click while not following): the box changes at once, and follows the
    /// appearance no more.
    func use(_ id: String) async {
        guard let row = listed.first(where: { $0.id == id }), row.ok, !row.missing, let patch = SkinRules.usePatch(row),
              id != inUse else { return }
        note = nil
        selected = id
        model.chooseSkin(patch)
        await model.flush()
        report = await readReport()
    }

    /// "For light" / "for dark": the row becomes that mode's look while following (skin.useFor).
    func use(_ id: String, dark: Bool) async {
        guard let row = listed.first(where: { $0.id == id }), row.ok, !row.missing,
              let patch = SkinRules.modePatch(row, dark: dark) else { return }
        note = nil
        selected = id
        model.chooseSkin(patch)
        await model.flush()
        report = await readReport()
    }

    /// The switch (skin.follow): on clears the skin and follows; off keeps the look of the present
    /// appearance, as "Use" would write it: that mode's skin when it can be used, else the built-in
    /// look of the mode.
    func setFollowing(_ on: Bool) async {
        guard on != following else { return }
        note = nil
        if on {
            model.chooseSkin(.object(["theme_follow_system": .bool(true), "skin": .string("")]))
        } else {
            let dark = systemIsDark()
            let id = SkinRules.modeID(model, dark: dark)
            let builtIn = dark ? SkinRules.dark : SkinRules.light
            let entry = entries.first { $0.id == id && $0.ok && !$0.missing && $0.patch != nil }
                ?? entries.first { $0.id == builtIn && $0.patch != nil }
            let patch = entry.flatMap(SkinRules.usePatch)
                ?? .object(["skin": .string(""), "theme": .string(dark ? "moon_dark" : "moon_light"),
                            "theme_follow_system": .bool(false)])
            model.chooseSkin(patch)
        }
        await model.flush()
        report = await readReport()
    }

    // MARK: Importing

    /// A .zip picked in the file panel (as on Windows) is copied to the staging area first (this
    /// program was given the file, the tool was not). A folder, or the skin.json in one, is read
    /// where it is: its pictures are beside it.
    func importSkin(_ url: URL) async {
        guard let tool, !working, held == nil, question == nil else { return }
        working = true
        defer { working = false }
        note = nil
        var item: StagingArea.Item?
        if url.pathExtension.lowercased() == "zip" {
            do {
                item = try staging.stage(copyOf: url)
            } catch {
                failure = .key("skin.import_failed", args: [Self.reason(error)])
                return
            }
        }
        await runImport(tool, path: item?.path ?? url.path, item: item, mode: nil)
    }

    private func runImport(_ tool: any HelperTool, path: String, item: StagingArea.Item?, mode: String?) async {
        let answer = await tool.run(["import", path] + (mode.map { [$0] } ?? []) + ["--json"])
        let value = answer.flatMap { try? JSONValue.parse($0.output) }
        func text(_ key: String) -> String { value?.value(at: [key])?.stringValue ?? "" }
        if mode == nil, value?.value(at: ["id_taken"]) == .bool(true) {
            held = (path, item, text("id"))
            question = SkinQuestion(kind: .exists,
                                    text: .key("skin.import_exists_sheet", args: [text("id"), text("suggested_id")]))
            return
        }
        if let item { staging.discard(item) }
        guard let value, answer?.status == 0, value.value(at: ["ok"]) == .bool(true) else {
            failure = Self.importFailure(value, answer: answer)
            return
        }
        let id = text("id")
        // A skin in use (or the one of a mode) was replaced: the input method reads it again.
        if value.value(at: ["replaced"]) == .bool(true) && keysNaming(id).count > 0 { await model.reloadFiles() }
        await load()
        selected = id
        let warning = (value.value(at: ["warnings"])?.arrayValue ?? []).lazy.compactMap { SkinMessage($0) }.first
        if let warning {
            note = .joined([.key("skin.import_done", args: [id]),
                            .byLanguage(chinese: .key("skin.status_warning", args: [warning.text(english: false)]),
                                        english: .key("skin.status_warning", args: [warning.text(english: true)]))],
                           separator: "\n")
        } else {
            note = .key("skin.import_done", args: [id])
        }
        await readDiagnostics()
    }

    /// The first error with its place, else what the tool said.
    private static func importFailure(_ value: JSONValue?, answer: HelperOutput?) -> LocalText {
        let diagnostic = (value?.value(at: ["errors"])?.arrayValue ?? []).lazy.compactMap { SkinMessage($0) }.first
        guard let message = diagnostic ?? SkinMessage(value?.value(at: ["error"])) else {
            let line = said(answer)
            return .key("skin.import_failed", args: [line.isEmpty ? "?" : line])
        }
        return .byLanguage(chinese: .key("skin.import_failed", args: [message.text(english: false)]),
                           english: .key("skin.import_failed", args: [message.text(english: true)]))
    }

    /// The answer to "a skin of this name is there": "--replace", "--rename", or nil for neither.
    /// The question leaves the screen before this returns, as every alert button must.
    @discardableResult
    func answerExists(_ mode: String?) -> Task<Void, Never>? {
        guard case .exists? = question?.kind, let held, let tool else { return nil }
        question = nil
        self.held = nil
        guard let mode else {
            if let item = held.item { staging.discard(item) }
            return nil
        }
        working = true
        return Task {
            await self.runImport(tool, path: held.path, item: held.item, mode: mode)
            self.working = false
        }
    }

    // MARK: Renaming

    func startRename(_ id: String, strings: UIStrings) {
        guard let row = rows(strings).first(where: { $0.id == id }), row.canRename else { return }
        note = nil
        selected = id
        renaming = SkinRename(id: id, name: SkinRules.renameStart(shown: row.name, id: id))
    }

    func rename(_ id: String, to typed: String) async {
        renaming = nil
        let name = String(typed.trimmingCharacters(in: .whitespacesAndNewlines).prefix(SkinRules.mostNameCharacters))
        guard let tool, !name.isEmpty else { return }
        // The tool would take such a word for one of its own options.
        guard !name.hasPrefix("--") else {
            failure = .key("skin.rename_failed_unknown")
            return
        }
        let answer = await tool.run(["rename", id, name, "--json"])
        let value = answer.flatMap { try? JSONValue.parse($0.output) }
        if answer?.status != 0 || value?.value(at: ["ok"]) != .bool(true) {
            if let message = SkinMessage(value?.value(at: ["error"])) {
                failure = .byLanguage(chinese: .key("skin.rename_failed", args: [message.text(english: false)]),
                                      english: .key("skin.rename_failed", args: [message.text(english: true)]))
            } else {
                failure = .key("skin.rename_failed_unknown")
            }
        }
        await load()
    }

    // MARK: Deleting

    func askDelete(_ id: String, strings: UIStrings) {
        guard question == nil, let row = rows(strings).first(where: { $0.id == id }), row.canDelete else { return }
        note = nil
        selected = id
        var parts: [LocalText] = [.key("skin.delete_confirm", args: [row.name])]
        if showsInUse(id) { parts.append(.key("skin.delete_in_use")) }
        question = SkinQuestion(kind: .delete(id), text: .joined(parts, separator: "\n\n"))
    }

    @discardableResult
    func answerDelete(_ yes: Bool) -> Task<Void, Never>? {
        guard case .delete(let id)? = question?.kind else { return nil }
        question = nil
        guard yes, let tool, !working else { return nil }
        working = true
        return Task { await self.delete(id, with: tool) }
    }

    /// The question warns that the skin is in use as the Windows page does (skins.js): while
    /// following, when it is the look of either mode; else when it is the skin in use. A key that
    /// names it otherwise (a mode's skin kept while not following) is let go all the same.
    private func showsInUse(_ id: String) -> Bool {
        following ? id == SkinRules.modeID(model, dark: false) || id == SkinRules.modeID(model, dark: true) : id == inUse
    }

    /// The keys that name the skin `id` (keys_naming): skin, skin_light, skin_dark.
    private func keysNaming(_ id: String) -> [String] {
        (["skin"] + SkinRules.modeKeys).filter { !id.isEmpty && model.string($0) == id }
    }

    private func delete(_ id: String, with tool: any HelperTool) async {
        defer { working = false }
        let named = keysNaming(id)
        if !named.isEmpty {
            let failedBefore = model.failedSaves
            model.chooseSkin(.object(Dictionary(uniqueKeysWithValues: named.map { ($0, JSONValue.string("")) })))
            await model.flush()
            // Not removed while the input method may still use it (the failed save was reported).
            guard model.failedSaves == failedBefore, named.allSatisfy({ model.string($0).isEmpty }) else { return }
        }
        let answer = await tool.run(["remove", id, "--json"])
        let value = answer.flatMap { try? JSONValue.parse($0.output) }
        if answer?.status != 0 || value?.value(at: ["ok"]) != .bool(true) {
            // Still there: the keys name it again (web_api_lists.cc skin.delete).
            if !named.isEmpty, await tool.run(["list", "--json"]).flatMap({ try? JSONValue.parse($0.output) })?
                .arrayValue?.contains(where: { $0.value(at: ["id"])?.stringValue == id && $0.value(at: ["missing"]) != .bool(true) }) == true {
                model.chooseSkin(.object(Dictionary(uniqueKeysWithValues: named.map { ($0, JSONValue.string(id)) })))
                await model.flush()
            }
            if let message = SkinMessage(value?.value(at: ["error"])) {
                failure = .byLanguage(chinese: .key("skin.delete_failed", args: [message.text(english: false)]),
                                      english: .key("skin.delete_failed", args: [message.text(english: true)]))
            } else {
                failure = .key("skin.delete_failed_unknown")
            }
        }
        await load()
    }

    // MARK: The folder

    /// "Open skins folder": the folder the tool names, made when it is not there yet.
    func openSkinsFolder() async {
        guard let tool, let answer = await tool.run(["where"]), answer.status == 0 else {
            failure = .key("mac.skin.folder_failed")
            return
        }
        let path = String(decoding: answer.output, as: UTF8.self).trimmingCharacters(in: .newlines)
        let url = URL(fileURLWithPath: path, isDirectory: true)
        guard path.hasPrefix("/"),
              (try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)) != nil,
              openFolder(url) else {
            failure = .key("mac.skin.folder_failed")
            return
        }
    }

    // MARK: Words

    private static func said(_ answer: HelperOutput?) -> String {
        SkinRules.oneLine(answer?.message ?? "")
    }

    private static func reason(_ error: Error) -> String {
        if case let .errno(code, _)? = error as? SettingsError { return String(cString: strerror(code)) }
        return error.localizedDescription
    }
}
