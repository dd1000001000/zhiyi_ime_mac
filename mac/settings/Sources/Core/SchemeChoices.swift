// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The input schemes the pages offer (settings/scheme_choices.cc, aux_code_data.cc): the built-in
// shuangpin and aux-code schemes, the imported ones found in <data folder>/schemes/, what is said
// about the chosen aux-code scheme's data, and the user's own aux-code tables in
// <data folder>/auxcode/. Importing, checking and deleting schemes is SchemeLogic.swift.
//
// Which imported packs there are, and their state, is what zhiyi-scheme says (the engine's own
// reading of them; HelperTool.swift). Without the tool (this program outside an input method) an
// imported scheme is listed when its folder and its scheme.json are plain files and the few fields
// the list needs are right.

import Combine
import Darwin
import Foundation

enum SchemeID {
    static let customPrefix = "custom:"

    /// A scheme's id (engine valid_scheme_id, which is shared/src/skin_package.cc valid_skin_id).
    static func isValid(_ id: String) -> Bool {
        let bytes = Array(id.utf8)
        guard !bytes.isEmpty, bytes.count <= 64, isLetterOrDigit(bytes[0]), bytes.last != UInt8(ascii: "."),
              bytes.allSatisfy({ isLetterOrDigit($0) || $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "_") || $0 == UInt8(ascii: "-") })
        else { return false }
        // Windows device names: a pack must be usable on both systems.
        let stem = id.prefix { $0 != "." }.uppercased()
        if ["CON", "PRN", "AUX", "NUL"].contains(stem) { return false }
        return !(stem.count == 4 && (stem.hasPrefix("COM") || stem.hasPrefix("LPT")) && stem.last?.isNumber == true)
    }

    /// The id of "custom:<id>"; nil for anything else.
    static func custom(_ value: String) -> String? {
        guard value.hasPrefix(customPrefix) else { return nil }
        let id = String(value.dropFirst(customPrefix.count))
        return isValid(id) ? id : nil
    }

    private static func isLetterOrDigit(_ byte: UInt8) -> Bool {
        (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z")) || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
    }
}

enum SchemeKind: CaseIterable, Sendable {
    case shuangpin, aux

    /// The folder under schemes/, which is also the "kind" of its scheme.json files.
    var folder: String { self == .shuangpin ? "shuangpin" : "aux_code" }

    var builtIn: [String] { self == .shuangpin ? ConfigSchema.shuangpinSchemes : ConfigSchema.auxSchemes }

    func titleKey(for id: String) -> String {
        self == .shuangpin ? ShuangpinChoice.titleKey(for: id) : "advanced.aux_code_scheme_\(id)"
    }

    /// What the input method uses while the chosen scheme is not there.
    var fallbackTitleKey: String { self == .shuangpin ? "general.shuangpin_xiaohe" : "scheme.no_aux" }
}

struct ImportedScheme: Equatable, Sendable {
    var id: String
    var name: String
    var nameEnglish = ""
    /// Aux codes only: the pack's table (chars.tsv) is there.
    var hasData = true

    var value: String { SchemeID.customPrefix + id }
    func displayName(chinese: Bool) -> String { chinese || nameEnglish.isEmpty ? name : nameEnglish }
}

struct SchemeChoice: Equatable, Sendable {
    /// What the configuration holds.
    let value: String
    let title: LocalText
}

enum SchemeList {
    /// The items of a picker: the built-in schemes, the imported ones by name, and, when the
    /// configured value is none of them, an item that says it is not there. `imported` nil: the
    /// folder is not read yet, so an imported value is shown by its id and not called missing.
    static func choices(_ kind: SchemeKind, configured: String, imported: [ImportedScheme]?,
                        chinese: Bool) -> [SchemeChoice] {
        var choices = kind.builtIn.map { SchemeChoice(value: $0, title: .key(kind.titleKey(for: $0))) }
        let sorted = (imported ?? []).sorted {
            let (a, b) = ($0.displayName(chinese: chinese), $1.displayName(chinese: chinese))
            return a == b ? $0.id.utf8.lexicographicallyPrecedes($1.id.utf8) : a.utf8.lexicographicallyPrecedes(b.utf8)
        }
        choices += sorted.map {
            SchemeChoice(value: $0.value, title: .key("scheme.imported_row", args: [$0.displayName(chinese: chinese)]))
        }
        if !configured.isEmpty && !choices.contains(where: { $0.value == configured }) {
            let name = SchemeID.custom(configured) ?? configured
            let title: LocalText = imported == nil && SchemeID.custom(configured) != nil
                ? .key("scheme.imported_row", args: [name])
                : .key("scheme.missing_row", args: [name], named: ["1": .key(kind.fallbackTitleKey)])
            choices.append(SchemeChoice(value: configured, title: title))
        }
        return choices
    }
}

// MARK: - The folders

enum SchemeFolders {
    /// engine/include/cxxime/scheme_package.h
    static let manifestMaxBytes = 256 * 1024
    static let formatVersion = 1

    /// Whether `url` is a regular file or a folder itself, not a link to one.
    private static func status(_ url: URL) -> stat? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? info : nil
    }

    private static func isFolder(_ url: URL) -> Bool { status(url).map { $0.st_mode & S_IFMT == S_IFDIR } ?? false }
    private static func isFile(_ url: URL) -> Bool { status(url).map { $0.st_mode & S_IFMT == S_IFREG } ?? false }

    /// The imported schemes of `kind` under `dataFolder`.
    static func imported(_ kind: SchemeKind, dataFolder: URL) -> [ImportedScheme] {
        let folder = dataFolder.appendingPathComponent("schemes/\(kind.folder)", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap { id in
            guard SchemeID.isValid(id) else { return nil }  // ".staging-..." and anything else
            return scheme(kind, id: id, folder: folder.appendingPathComponent(id, isDirectory: true))
        }
    }

    private static func scheme(_ kind: SchemeKind, id: String, folder: URL) -> ImportedScheme? {
        let file = folder.appendingPathComponent("scheme.json")
        guard isFolder(folder), isFile(file), let size = status(file)?.st_size, size <= manifestMaxBytes,
              let data = try? Data(contentsOf: file), let root = try? JSONValue.parse(data),
              root.value(at: ["schema_version"])?.intValue == formatVersion,
              root.value(at: ["kind"])?.stringValue == kind.folder,
              root.value(at: ["id"]).map({ $0.stringValue == id }) ?? true,
              let name = root.value(at: ["name"])?.stringValue, !name.isEmpty, name.unicodeScalars.count <= 40
        else { return nil }
        return ImportedScheme(id: id, name: name, nameEnglish: root.value(at: ["name_en"])?.stringValue ?? "",
                              hasData: kind != .aux || isFile(folder.appendingPathComponent("chars.tsv")))
    }

    /// The built-in aux-code schemes whose pack is in `folder` (<id>.scheme.json, <id>.chars.tsv).
    static func builtInAux(in folder: URL) -> Set<String> {
        Set(ConfigSchema.auxSchemes.filter { id in
            ["scheme.json", "chars.tsv"].allSatisfy {
                FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(id).\($0)").path)
            }
        })
    }
}

// MARK: - The user's own aux-code tables

/// What aux_user.tsv and the supplements of the built-in schemes hold, counted as the input method
/// reads them (engine/src/aux_code.cc AuxCodeTable::parse): lines read and lines skipped.
struct AuxUserTables: Equatable, Sendable {
    static let folderName = "auxcode"
    static let ownTable = "aux_user.tsv"
    static let supplements = ["aux_user.components.tsv", "aux_user.wubi.tsv", "aux_user.strokes.tsv"]
    /// settings/aux_code_data.cc: a larger file is not read.
    static let maxBytes = 16 * 1024 * 1024
    /// The longest code of a user's file.
    static let maxCodeLength = 6

    /// aux_user.tsv is there: the scheme "my code table" has something to read.
    var hasOwnTable = false
    var characters = 0
    var skipped = 0

    static func read(in folder: URL) -> AuxUserTables {
        var tables = AuxUserTables()
        for name in [ownTable] + supplements {
            let url = folder.appendingPathComponent(name)
            var info = stat()
            guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
            if name == ownTable { tables.hasOwnTable = true }
            guard info.st_size <= maxBytes, let data = try? Data(contentsOf: url) else { continue }
            tables.count(Array(data), supplement: name != ownTable)
        }
        return tables
    }

    /// One file: a line is a character, a tab and its codes ("gz,gc"); a supplement may also take a
    /// code away ("-gz"). Blank lines and "#" comments are nothing.
    mutating func count(_ bytes: [UInt8], supplement: Bool) {
        var text = bytes[...]
        if text.starts(with: [0xEF, 0xBB, 0xBF]) { text = text.dropFirst(3) }
        for var line in text.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false) {
            if line.last == UInt8(ascii: "\r") { line = line.dropLast() }
            let trimmed = Self.trim(line)
            if trimmed.isEmpty || trimmed.first == UInt8(ascii: "#") { continue }
            let fields = line.split(separator: UInt8(ascii: "\t"), omittingEmptySubsequences: false)
            if fields.count >= 2, Self.isCharacter(fields[0]), Self.hasCodes(fields[1], supplement: supplement) {
                characters += 1
            } else {
                skipped += 1
            }
        }
    }

    /// Spaces and tabs go from both ends, a carriage return only from the end.
    private static func trim(_ s: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        let space: Set<UInt8> = [UInt8(ascii: " "), UInt8(ascii: "\t")]
        var s = s
        while let first = s.first, space.contains(first) { s = s.dropFirst() }
        while let last = s.last, space.contains(last) || last == UInt8(ascii: "\r") { s = s.dropLast() }
        return s
    }

    /// Exactly one character, not an ASCII one.
    private static func isCharacter(_ field: ArraySlice<UInt8>) -> Bool {
        // Broken bytes decode to U+FFFD, which does not count. (String(bytes:encoding:) would drop
        // a byte order mark in the middle of a file, which the engine reads as a character.)
        let scalars = String(decoding: trim(field), as: UTF8.self).unicodeScalars
        guard scalars.count == 1, let scalar = scalars.first else { return false }
        return scalar.value >= 0x80 && scalar.value != 0xFFFD
    }

    /// At least one code, and every one made of the letters a to z.
    private static func hasCodes(_ field: ArraySlice<UInt8>, supplement: Bool) -> Bool {
        let field = trim(field)
        if field.isEmpty { return false }
        return field.split(separator: UInt8(ascii: ","), omittingEmptySubsequences: false).allSatisfy { item in
            var code = trim(item)
            if supplement && code.first == UInt8(ascii: "-") { code = code.dropFirst() }
            return !code.isEmpty && code.count <= maxCodeLength
                && code.allSatisfy { $0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "z") }
        }
    }
}

// MARK: - What the pages show

/// The schemes and tables found in the data folder, read when a page that shows them appears and
/// when the window comes to the front.
@MainActor
final class SchemeCatalog: ObservableObject {
    struct Found: Equatable, Sendable {
        var shuangpin: [ImportedScheme] = []
        var aux: [ImportedScheme] = []
        var tables = AuxUserTables()
        /// The built-in aux-code schemes that have their data; nil when this program is not inside
        /// an input method and cannot say.
        var builtInAux: Set<String>?
        /// What zhiyi-scheme lists; nil without the tool (or when it gave no list).
        var listed: SchemeListing?
    }

    /// Nil until the data folder has been read.
    @Published private(set) var found: Found?
    /// Why the folder of the user's tables did not open.
    @Published private(set) var openFailure: LocalText?

    private let locator: any PhraseFolderLocator
    /// The program's own aux-code packs (Resources/data/auxcode).
    private let builtInAuxFolder: URL?
    private let tool: (any HelperTool)?
    private let openFolder: @MainActor (URL) -> Bool
    private var generation = 0

    init(locator: any PhraseFolderLocator, builtInAuxFolder: URL?, tool: (any HelperTool)? = nil,
         openFolder: @escaping @MainActor (URL) -> Bool) {
        self.locator = locator
        self.builtInAuxFolder = builtInAuxFolder
        self.tool = tool
        self.openFolder = openFolder
    }

    // MARK: The shuangpin keyboard (General page, Windows 1.8.2 schemes.keys)

    /// The legends of the keyboard under the shuangpin scheme; the previous ones until the new
    /// scheme's come.
    @Published private(set) var keyboard = SchemeKeyboard()
    /// The scheme `keyboard` was last asked for.
    private(set) var keyboardRef: String?
    private var keyboardGeneration = 0

    /// The key map of the shuangpin scheme `ref`, asked of zhiyi-scheme once per scheme; when it
    /// cannot be read, Xiaohe's (what the input method uses then), else plain keys. An answer for a
    /// scheme chosen before is dropped.
    func loadKeyboard(_ ref: String) async {
        guard ref != keyboardRef else { return }
        keyboardRef = ref
        keyboardGeneration += 1
        let at = keyboardGeneration
        var read: SchemeKeyboard?
        if let tool {
            read = await Self.keyboard(tool, ref)
            let fallback = SchemeKind.shuangpin.fallbackRef
            if read == nil && ref != fallback { read = await Self.keyboard(tool, fallback) }
        }
        guard at == keyboardGeneration else { return }
        keyboard = read ?? SchemeKeyboard()
    }

    /// Asks again on the next `loadKeyboard` (a scheme imported again under the same name).
    func forgetKeyboard() { keyboardRef = nil }

    private static func keyboard(_ tool: any HelperTool, _ ref: String) async -> SchemeKeyboard? {
        guard !ref.isEmpty, let answer = await tool.run(["view", SchemeKind.shuangpin.word, ref]),
              let value = try? JSONValue.parse(answer.output) else { return nil }
        return SchemeKeyboard(keyMap: value)
    }

    private func listing() async -> SchemeListing? {
        guard let tool, let answer = await tool.run(["list"]), answer.status == 0,
              let value = try? JSONValue.parse(answer.output) else { return nil }
        return SchemeListing(value)
    }

    /// A folder that cannot be asked for (the input method is moving it) changes nothing.
    func load() async {
        generation += 1
        let at = generation
        let listed = await listing()
        guard let dataFolder = try? await locator.dataFolder() else { return }
        let builtIn = builtInAuxFolder
        let read = await Task.detached { () -> Found in
            let tables = dataFolder.appendingPathComponent(AuxUserTables.folderName, isDirectory: true)
            // An older version downloaded built-in packs into the data folder: the engine still
            // reads one there when the program has none.
            return Found(shuangpin: listed?.imported(.shuangpin) ?? SchemeFolders.imported(.shuangpin, dataFolder: dataFolder),
                         aux: listed?.imported(.aux) ?? SchemeFolders.imported(.aux, dataFolder: dataFolder),
                         tables: AuxUserTables.read(in: tables),
                         builtInAux: builtIn.map { SchemeFolders.builtInAux(in: $0).union(SchemeFolders.builtInAux(in: tables)) },
                         listed: listed)
        }.value
        if at == generation && read != found { found = read }
    }

    func choices(_ kind: SchemeKind, configured: String, language: String) -> [SchemeChoice] {
        SchemeList.choices(kind, configured: configured,
                           imported: found.map { kind == .shuangpin ? $0.shuangpin : $0.aux },
                           chinese: UIStrings.primarySubtag(language) == "zh")
    }

    /// "Data: …" under the aux-code scheme; nil while it is not known.
    func auxStatus(configured: String) -> LocalText? {
        guard let found else { return nil }
        if configured != "user", let listed = found.listed { return Self.status(configured, listed) }
        let key: String
        if let id = SchemeID.custom(configured) {
            key = found.aux.contains { $0.id == id && $0.hasData } ? "scheme.data_imported_ready" : "scheme.data_imported_missing"
        } else if configured == "user" {
            key = found.tables.hasOwnTable ? "scheme.data_user_ready" : "scheme.data_user_missing"
        } else {
            guard let builtIn = found.builtInAux else { return nil }
            // The engine reads a value it does not know as the default.
            let scheme = ConfigSchema.auxSchemes.contains(configured) ? configured : ConfigSchema.auxSchemes[0]
            key = builtIn.contains(scheme) ? "scheme.data_builtin_ready" : "scheme.data_builtin_missing"
        }
        return .key("scheme.data_line", named: ["0": .key(key)])
    }

    /// The line of the chosen aux scheme from the tool's list (editor_schemes.cc).
    private static func status(_ configured: String, _ listed: SchemeListing) -> LocalText {
        let imported = SchemeID.custom(configured) != nil
        // The engine reads a value it does not know as the default.
        let ref = imported || ConfigSchema.auxSchemes.contains(configured) ? configured : SchemeKind.aux.fallbackRef
        let entry = listed.aux.first { $0.ref == ref }
        let line: LocalText
        switch entry?.state {
        case nil, .noData?:
            line = .key(imported ? "scheme.data_imported_missing" : "scheme.data_builtin_missing")
        case .failed?:
            line = .filled(imported ? "scheme.data_imported_failed" : "scheme.data_builtin_failed",
                           [SchemeText.error(entry?.error ?? "")])
        case .changed? where imported:
            line = .key("scheme.changed")
        default:
            line = .key(imported ? "scheme.data_imported_ready" : "scheme.data_builtin_ready")
        }
        return .filled("scheme.data_line", [line])
    }

    /// "Characters read: N; lines skipped: M"; nil while it is not known.
    var userTableStatus: LocalText? {
        found.map {
            .key("advanced.aux_code_user_status", args: [String($0.tables.characters), String($0.tables.skipped)])
        }
    }

    /// Opens <data folder>/auxcode, made first, so there is a place to put aux_user.tsv.
    func openUserTableFolder() async {
        openFailure = nil
        do {
            let folder = try await locator.dataFolder().appendingPathComponent(AuxUserTables.folderName, isDirectory: true)
            if mkdir(folder.path, 0o700) != 0 && errno != EEXIST { throw SettingsError.errno(errno, path: folder.path) }
            if !openFolder(folder) { openFailure = .key("mac.aux.open_failed", args: [folder.path]) }
        } catch PhraseError.moving {
            openFailure = .key("general.data_moving")
        } catch {
            openFailure = .failure(ConfigModel.settingsErrorNonisolated(error))
        }
    }
}
