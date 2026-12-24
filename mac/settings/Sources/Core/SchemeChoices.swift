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
/// reads them (engine/src/scheme_chars.cc read_aux_chars, settings/aux_code_data.cc): lines read,
/// lines skipped, and why (Windows 1.9.3). Tests/SchemeTests.swift has the engine's answers.
struct AuxUserTables: Equatable, Sendable {
    static let folderName = "auxcode"
    static let ownTable = "aux_user.tsv"
    static let supplements = ["aux_user.components.tsv", "aux_user.wubi.tsv", "aux_user.strokes.tsv"]
    /// AuxCharsLimits: a larger file is not read, a longer line is skipped, and reading stops after so
    /// many lines with data.
    static let maxBytes = 64 * 1024 * 1024
    static let maxLineBytes = 1024
    static let maxLines = 200_000

    /// Something to tell about one file: a text of the scheme.* messages.
    struct Problem: Equatable, Sendable {
        var file: String
        var key: String
        var args: [String]

        /// The text, with the file's name in front unless it says it.
        func text(_ strings: UIStrings) -> String {
            let text = strings.format(key, args)
            return text.contains(file) ? text : file + ": " + text
        }
    }

    /// aux_user.tsv is there: the scheme "my code table" has something to read.
    var hasOwnTable = false
    var characters = 0
    var skipped = 0
    var problems: [Problem] = []

    static func read(in folder: URL) -> AuxUserTables {
        var tables = AuxUserTables()
        for name in [ownTable] + supplements {
            let url = folder.appendingPathComponent(name)
            var info = stat()
            guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
            if name == ownTable { tables.hasOwnTable = true }
            guard info.st_size <= maxBytes, let data = try? Data(contentsOf: url) else {
                if info.st_size > maxBytes { tables.problems.append(tooBig(name)) }
                continue
            }
            tables.count(Array(data), file: name)
        }
        return tables
    }

    private static func tooBig(_ file: String) -> Problem {
        Problem(file: file, key: "scheme.err_too_big", args: [file, "64 MB"])
    }

    /// Why a line is skipped (kReasonNames).
    private enum Reason: String, CaseIterable {
        case tooLong = "line longer than 1 KB"
        case notOneCharacter = "not one character"
        case badCharacter = "U+FFFD, private use or control character"
        case notChinese = "not a Chinese character"
        case noCode = "no code"
        case badCode = "a code with keys outside the alphabet"
    }

    /// One file: a line is a character, a tab and its codes ("gz,gc"), or without a tab "张=gz" or
    /// "张 gz"; a supplement may also take a code away ("-gz"). Blank lines and "#" comments are
    /// nothing. A longer code is cut, not refused. A file that is not UTF-8 is not read at all.
    mutating func count(_ bytes: [UInt8], file: String) {
        let supplement = file != Self.ownTable
        // The strokes' five keys (horizontal, vertical, left-falling, dot, turning), else the letters.
        let alphabet = Set((file == "aux_user.strokes.tsv" ? "hspnz" : "abcdefghijklmnopqrstuvwxyz").utf8)
        let lines = bytes.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        if !ImportText.isUTF8(bytes) {
            // A new line is never inside a character: the first line that is not UTF-8 by itself.
            let line = (lines.firstIndex { !ImportText.isUTF8($0) } ?? 0) + 1
            problems.append(Problem(file: file, key: "scheme.err_encoding", args: [file, String(line)]))
            return
        }
        var reasons: [Reason: (count: Int, examples: [String])] = [:]
        var withData = 0
        for (index, whole) in lines.enumerated() {
            var line = whole
            if index == 0, line.starts(with: [0xEF, 0xBB, 0xBF]) { line = line.dropFirst(3) }
            if line.last == UInt8(ascii: "\r") { line = line.dropLast() }
            let trimmed = Self.trim(line)
            if trimmed.isEmpty || trimmed.first == UInt8(ascii: "#") { continue }
            withData += 1
            if withData > Self.maxLines {
                problems.append(Problem(file: file, key: "scheme.err_too_big", args: ["\(withData) lines", "\(Self.maxLines) lines"]))
                return
            }
            guard let reason = Self.reason(line, trimmed, supplement: supplement, alphabet: alphabet) else {
                characters += 1
                continue
            }
            skipped += 1
            var seen = reasons[reason] ?? (0, [])
            seen.count += 1
            if seen.examples.count < 3 { seen.examples.append("\(index + 1): " + Self.start(line)) }
            reasons[reason] = seen
        }
        for reason in Reason.allCases {
            guard let seen = reasons[reason] else { continue }
            problems.append(Problem(file: file, key: "scheme.warn_skipped",
                                    args: [String(seen.count), ([reason.rawValue] + seen.examples).joined(separator: "; ")]))
        }
    }

    /// The first 60 bytes of a line, without a character cut in two.
    private static func start(_ line: ArraySlice<UInt8>) -> String {
        var shown = line.prefix(60)
        while !ImportText.isUTF8(shown) { shown = shown.dropLast() }
        return String(decoding: shown, as: UTF8.self)
    }

    /// Spaces and tabs go from both ends, a carriage return only from the end.
    private static func trim(_ s: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        func space(_ byte: UInt8) -> Bool { byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t") }
        var s = s
        while let first = s.first, space(first) { s = s.dropFirst() }
        while let last = s.last, space(last) || last == UInt8(ascii: "\r") { s = s.dropLast() }
        return s
    }

    /// Why a line of data is not read; nil: it is.
    private static func reason(_ line: ArraySlice<UInt8>, _ trimmed: ArraySlice<UInt8>, supplement: Bool,
                               alphabet: Set<UInt8>) -> Reason? {
        if line.count > maxLineBytes { return .tooLong }
        var fields = line.split(separator: UInt8(ascii: "\t"), omittingEmptySubsequences: false)
        if fields.count == 1, let first = String(decoding: trimmed, as: UTF8.self).unicodeScalars.first {
            // "张=gc" or "张 gc" (issue #91).
            let rest = trimmed.dropFirst(String(first).utf8.count)
            if let mark = rest.first, mark == UInt8(ascii: "=") || mark == UInt8(ascii: " ") {
                fields = [trimmed.prefix(String(first).utf8.count), rest.dropFirst()]
            }
        }
        let scalars = String(decoding: trim(fields[0]), as: UTF8.self).unicodeScalars
        guard scalars.count == 1, let scalar = scalars.first else { return .notOneCharacter }
        let value = scalar.value
        if value == 0xFFFD || value < 0x20 || (0x7F...0x9F).contains(value) || (0xE000...0xF8FF).contains(value)
            || (0xF0000...0xFFFFD).contains(value) || (0x100000...0x10FFFD).contains(value) { return .badCharacter }
        if !isChinese(scalar) { return .notChinese }
        let codes = fields.count >= 2 ? trim(fields[1]) : []
        if codes.isEmpty { return .noCode }
        for item in codes.split(separator: UInt8(ascii: ","), omittingEmptySubsequences: false) {
            var code = trim(item)
            if supplement && code.first == UInt8(ascii: "-") { code = code.dropFirst() }
            if code.isEmpty || !code.allSatisfy(alphabet.contains) { return .badCode }
        }
        return nil
    }

    /// is_aux_han, after a compatibility ideograph became the unified one it stands for.
    private static func isChinese(_ scalar: Unicode.Scalar) -> Bool {
        let folded = String(scalar).precomposedStringWithCanonicalMapping.unicodeScalars.first?.value ?? scalar.value
        let ranges: [ClosedRange<UInt32>] = [
            0x3007...0x3007, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0x20000...0x2A6DF, 0x2A700...0x2B73F, 0x2B740...0x2B81F,
            0x2B820...0x2CEAF, 0x2CEB0...0x2EBEF, 0x2EBF0...0x2EE5F, 0x30000...0x3134F, 0x31350...0x323AF, 0x323B0...0x3347F,
        ]
        // The unified ideographs inside the compatibility block.
        let inBlock: Set<UInt32> = [0xFA0E, 0xFA0F, 0xFA11, 0xFA13, 0xFA14, 0xFA1F, 0xFA21, 0xFA23, 0xFA24, 0xFA27, 0xFA28, 0xFA29]
        return ranges.contains { $0.contains(folded) } || inBlock.contains(folded)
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

    /// The line of the input page: what was read of the user's tables, and what was wrong with them.
    func userTableLine(_ strings: UIStrings) -> String? {
        userTableStatus.map { status in
            ([status.resolve(strings)] + (found?.tables.problems ?? []).map { $0.text(strings) }).joined(separator: " · ")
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
