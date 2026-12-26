// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Custom punctuation (docs/punctuation.md): what the settings program needs of the engine's rules,
// written from engine/src/punctuation.cc and engine/src/config.cc (the program links no C++;
// Tests/PunctuationOracleTests.swift compares the two), and how an edit is put into the user's
// lists without losing what the editor does not show.
//
// One table per language (issue #62, Windows 1.9.0), each over its own defaults:
//
//   punctuation.keys            Simplified (data/punctuation.json)
//   punctuation.zh_hant.keys    Traditional (the same, with the file's "zh_hant" keys: 「」『』)
//   punctuation.en.keys         English (every key types itself; full width its full-width form)
//
// Each is [{"key": ",", "half": ",", "full": ["「", "」"], "join_code": true}, ...].
// Until a settings file has "punctuation": {"zh_hant": ...}, Traditional's table is Simplified's
// keys (config.cc: the upgrade from 1.8).
//
// A string types it, [left, right] is a pair. An item that is not an object, whose key cannot be
// changed, or with no valid setting is ignored by the engine; of several items of one key the last
// with a valid setting counts, as a whole. Texts are compared by their code points, as the engine
// compares bytes (Swift's == would take canonically equivalent texts for the same).

import Foundation

/// One value of a key: a text, a pair, or (only in the package's table) alternatives.
struct PunctEntry: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case commit, pair, alternatives }
    let kind: Kind
    /// commit: one text; pair: left and right; alternatives: at least one.
    let texts: [String]

    static func commit(_ text: String) -> PunctEntry { PunctEntry(kind: .commit, texts: [text]) }
    static func pair(_ left: String, _ right: String) -> PunctEntry { PunctEntry(kind: .pair, texts: [left, right]) }

    static func == (lhs: PunctEntry, rhs: PunctEntry) -> Bool {
        lhs.kind == rhs.kind && lhs.texts.count == rhs.texts.count
            && zip(lhs.texts, rhs.texts).allSatisfy { Punctuation.same($0, $1) }
    }

    /// As the table shows it and as it is typed there: "【", or a pair as "“ ”".
    var display: String { kind == .pair ? texts.joined(separator: " ") : texts.first ?? "" }

    /// punctuation_value_json.
    var json: JSONValue { kind == .pair ? .array(texts.map(JSONValue.string)) : .string(texts.first ?? "") }

    /// load_punctuation_value: a value of the settings file; nil when the engine leaves it unset.
    static func setting(from value: JSONValue) -> PunctEntry? {
        let entry: PunctEntry
        if let text = value.stringValue {
            entry = .commit(text)
        } else if let items = value.arrayValue, items.count == 2, let left = items[0].stringValue,
                  let right = items[1].stringValue {
            entry = .pair(left, right)
        } else {
            return nil
        }
        return entry.texts.allSatisfy(Punctuation.validText) ? entry : nil
    }

    /// A cell as typed (parse_cell of settings/editor_punctuation.cc): one value, or two with
    /// spaces between (a pair); nil when not valid.
    static func parseCell(_ text: String) -> PunctEntry? {
        let parts = text.unicodeScalars.split(whereSeparator: Punctuation.isCellSpace).map { String(String.UnicodeScalarView($0)) }
        let entry: PunctEntry
        switch parts.count {
        case 1: entry = .commit(parts[0])
        case 2: entry = .pair(parts[0], parts[1])
        default: return nil
        }
        return entry.texts.allSatisfy(Punctuation.validText) ? entry : nil
    }
}

enum Punctuation {
    /// kCustomPunctuationKeys: every printable ASCII symbol but /, in the order of the table.
    static let customKeys: [UInt8] = Array("`~!@#$%^&*()-_=+[]{}\\|;:'\",.<>?".utf8)
    static let maxCharacters = 8
    /// kDefaultJoinCodeKeys (punct_types.h).
    static let defaultJoinCodeKeys = "~@#$%^&*_+{}|"

    static func keyText(_ key: UInt8) -> String { String(UnicodeScalar(key)) }

    static func same(_ a: String, _ b: String) -> Bool { a.unicodeScalars.elementsEqual(b.unicodeScalars) }

    /// valid_punctuation_text: 1 to 8 code points, no control characters.
    static func validText(_ text: String) -> Bool {
        let scalars = text.unicodeScalars
        guard !scalars.isEmpty, scalars.count <= maxCharacters else { return false }
        return !scalars.contains { $0.value < 0x20 || $0.value == 0x7F || ($0.value >= 0x80 && $0.value < 0xA0) }
    }

    /// OutputComposer::to_full_width of a printable ASCII symbol.
    static func fullWidth(_ key: UInt8) -> String { String(UnicodeScalar(UInt32(key) + 0xFEE0)!) }

    /// The keys Traditional's two presets set (kHantPresetKeys).
    static let hantPresetKeys: [UInt8] = Array("\"'[]{}".utf8)

    /// The path of a language's table in the settings (混输 has none: it types its scripts' own).
    static func path(_ language: InputLanguage) -> [String] {
        switch language {
        case .hans, .mixed: return ["punctuation", "keys"]
        case .hant: return ["punctuation", "zh_hant", "keys"]
        case .english: return ["punctuation", "en", "keys"]
        }
    }

    /// punctuation_table.cc copy_keys: the settings that make a language whose defaults are
    /// `defaults` type what `from` (another language's whole table) types, cell by cell.
    static func copyKeys(from: PunctTable, toDefaults defaults: PunctTable) -> PunctSettings {
        var settings: PunctSettings = [:]
        for key in customKeys {
            var setting = PunctSetting()
            for fullWidth in [false, true] {
                let entry = from.entry(key, fullWidth: fullWidth)
                guard entry.kind != .alternatives, entry.texts.allSatisfy(validText),
                      entry != defaults.entry(key, fullWidth: fullWidth) else { continue }
                if fullWidth { setting.full = entry } else { setting.half = entry }
            }
            let joins = from.joins(key)
            if joins != defaults.joins(key) { setting.join = joins }
            if !setting.isEmpty { settings[key] = setting }
        }
        return settings
    }

    /// punctuation.cc apply_hant_punctuation_preset with punctuation_table.cc apply_hant_preset:
    /// "curly" sets the six keys to Simplified's values, "corner" takes their values away (back to
    /// 「」『』); a value equal to Traditional's default is then no setting. Nil for another preset.
    static func applyingHantPreset(_ preset: String, to settings: PunctSettings, file: PunctTable) -> PunctSettings? {
        guard preset == "corner" || preset == "curly" else { return nil }
        let hans = file.defaults(for: .hans), hant = file.defaults(for: .hant)
        var out = settings
        for key in hantPresetKeys {
            var setting = out[key] ?? PunctSetting()
            if preset == "curly" {
                setting.half = hans.half[key] ?? .commit(keyText(key))
                setting.full = hans.full[key] ?? .commit(fullWidth(key))
            } else {
                setting.half = nil
                setting.full = nil
            }
            out[key] = setting
        }
        for (key, var setting) in out {
            if setting.half == hant.entry(key, fullWidth: false) { setting.half = nil }
            if setting.full == hant.entry(key, fullWidth: true) { setting.full = nil }
            out[key] = setting.isEmpty ? nil : setting
        }
        return out
    }

    /// punctuation_table.cc hant_preset: the preset whose choice changes none of the six keys of
    /// Traditional's table now, else "custom".
    static func hantPreset(of settings: PunctSettings, file: PunctTable) -> String {
        let defaults = file.defaults(for: .hant)
        let now = defaults.applying(settings)
        for preset in ["corner", "curly"] {
            guard let chosen = applyingHantPreset(preset, to: settings, file: file) else { continue }
            let with = defaults.applying(chosen)
            if hantPresetKeys.allSatisfy({ with.entry($0, fullWidth: false) == now.entry($0, fullWidth: false)
                && with.entry($0, fullWidth: true) == now.entry($0, fullWidth: true) }) {
                return preset
            }
        }
        return "custom"
    }

    /// What separates the two values of a pair in a cell: space, tab, ideographic space.
    static func isCellSpace(_ scalar: Unicode.Scalar) -> Bool { scalar == " " || scalar == "\t" || scalar == "\u{3000}" }
}

/// What the user set for one key (PunctuationKeyConfig); what is nil keeps the package's.
struct PunctSetting: Equatable, Sendable {
    var half: PunctEntry?
    var full: PunctEntry?
    var join: Bool?

    var isEmpty: Bool { half == nil && full == nil && join == nil }
}

typealias PunctSettings = [UInt8: PunctSetting]

/// One cell that is to be written: the new value, nil to go back to the default.
enum PunctChange: Equatable, Sendable {
    case half(PunctEntry?)
    case full(PunctEntry?)
    case join(Bool?)

    var member: String {
        switch self {
        case .half: return "half"
        case .full: return "full"
        case .join: return "join_code"
        }
    }

    var value: JSONValue? {
        switch self {
        case let .half(entry), let .full(entry): return entry?.json
        case let .join(joins): return joins.map(JSONValue.bool)
        }
    }
}

/// The items of punctuation.keys, as they are written.
enum PunctList {
    /// The key an item is for; nil when the engine skips the item whatever else it holds.
    static func key(of item: JSONValue) -> UInt8? {
        guard let text = item.objectValue?["key"]?.stringValue, text.utf8.count == 1, let key = text.utf8.first,
              Punctuation.customKeys.contains(key) else { return nil }
        return key
    }

    static func setting(of members: [String: JSONValue]) -> PunctSetting {
        PunctSetting(half: members["half"].flatMap(PunctEntry.setting(from:)),
                     full: members["full"].flatMap(PunctEntry.setting(from:)),
                     join: members["join_code"]?.boolValue)
    }

    /// load_punctuation: what the engine makes of the list.
    static func read(_ items: [JSONValue]) -> PunctSettings {
        var settings: PunctSettings = [:]
        for item in items {
            guard let key = key(of: item), let members = item.objectValue else { continue }
            let setting = setting(of: members)
            if !setting.isEmpty { settings[key] = setting }
        }
        return settings
    }

    /// The cells that differ between two states of the table, by key in the table's order.
    static func changes(from old: PunctSettings, to new: PunctSettings) -> [(key: UInt8, cells: [PunctChange])] {
        Punctuation.customKeys.compactMap { key in
            let before = old[key] ?? PunctSetting()
            let after = new[key] ?? PunctSetting()
            var cells: [PunctChange] = []
            if before.half != after.half { cells.append(.half(after.half)) }
            if before.full != after.full { cells.append(.full(after.full)) }
            if before.join != after.join { cells.append(.join(after.join)) }
            return cells.isEmpty ? nil : (key, cells)
        }
    }

    /// `items` with the changed cells written into them. Items of other keys, items the engine
    /// does not understand and members of an item that are not a changed cell stay as they are,
    /// where they are. A key's cells go into the item the engine takes (a new one at the end when
    /// there is none); an item left with nothing but its key is removed, and so are earlier items
    /// of that key when they would count again.
    static func applying(_ changes: [(key: UInt8, cells: [PunctChange])], to items: [JSONValue]) -> [JSONValue] {
        var result = items
        for (key, cells) in changes {
            let ofKey = result.indices.filter { self.key(of: result[$0]) == key }
            let counted = ofKey.filter { !setting(of: result[$0].objectValue ?? [:]).isEmpty }
            // No item counts: one that holds no cell at all may take them.
            let target = counted.last ?? ofKey.last { index in
                let members = result[index].objectValue ?? [:]
                return members["half"] == nil && members["full"] == nil && members["join_code"] == nil
            }
            var members = target.flatMap { result[$0].objectValue } ?? ["key": .string(Punctuation.keyText(key))]
            for cell in cells { members[cell.member] = cell.value }
            var removed = Set<Int>()
            if setting(of: members).isEmpty {
                removed.formUnion(counted.filter { $0 != target })
            }
            let nothingLeft = members.count == 1
            if let target {
                if nothingLeft { removed.insert(target) } else { result[target] = .object(members) }
            }
            result = result.enumerated().filter { !removed.contains($0.offset) }.map(\.element)
            if target == nil && !nothingLeft { result.append(.object(members)) }
        }
        return result
    }
}

/// The package's table (data/punctuation.json), as parse_punctuation_json reads it.
struct PunctTable: Equatable, Sendable {
    var half: [UInt8: PunctEntry] = [:]
    var full: [UInt8: PunctEntry] = [:]
    /// The keys whose English value joins the code in the middle of pinyin.
    var joinCode: Set<UInt8> = Set(Punctuation.defaultJoinCodeKeys.utf8)
    /// The file's "zh_hant" keys: what Traditional's defaults have instead of Simplified's.
    var hantHalf: [UInt8: PunctEntry] = [:]
    var hantFull: [UInt8: PunctEntry] = [:]

    static func parse(_ data: Data) -> PunctTable? {
        guard let json = try? JSONValue.parse(data), let members = json.objectValue else { return nil }
        var table = PunctTable()
        table.half = section(members["half_shape"])
        table.full = section(members["full_shape"])
        if let hant = members["zh_hant"]?.objectValue {
            table.hantHalf = section(hant["half_shape"])
            table.hantFull = section(hant["full_shape"])
        }
        if let keys = members["join_code"]?.stringValue { table.joinCode = Set(keys.utf8) }
        // The full-width form of every printable symbol where "full_shape" leaves it out.
        for key in UInt8(0x21)...UInt8(0x7E) where !isAlphanumeric(key) {
            if table.full[key] == nil { table.full[key] = .commit(Punctuation.fullWidth(key)) }
        }
        return table
    }

    private static func isAlphanumeric(_ key: UInt8) -> Bool {
        let scalar = Character(UnicodeScalar(key))
        return scalar.isLetter || scalar.isNumber
    }

    /// parse_section and entry_from_json (keys longer than a character are never looked up).
    private static func section(_ value: JSONValue?) -> [UInt8: PunctEntry] {
        var entries: [UInt8: PunctEntry] = [:]
        for (name, value) in value?.objectValue ?? [:] {
            guard name.utf8.count == 1, let key = name.utf8.first, let members = value.objectValue else { continue }
            if let text = members["commit"]?.stringValue {
                entries[key] = .commit(text)
            } else if let items = members["pair"]?.arrayValue {
                let texts = items.compactMap(\.stringValue)
                if texts.count == 2 { entries[key] = .pair(texts[0], texts[1]) }
            } else if let items = members["alternatives"]?.arrayValue {
                let texts = items.compactMap(\.stringValue)
                if !texts.isEmpty { entries[key] = PunctEntry(kind: .alternatives, texts: texts) }
            }
        }
        return entries
    }

    /// What a key types: the table's entry, else the key itself.
    func entry(_ key: UInt8, fullWidth: Bool) -> PunctEntry {
        (fullWidth ? full[key] : half[key]) ?? .commit(Punctuation.keyText(key))
    }

    func joins(_ key: UInt8) -> Bool { joinCode.contains(key) }

    /// default_punctuation: a language's own defaults over the file's table. English: every key
    /// types itself (full width: its full-width form); its "In pinyin" keys stay the file's.
    func defaults(for language: InputLanguage) -> PunctTable {
        var table = self
        switch language {
        case .hans, .mixed:
            break
        case .hant:
            for (key, entry) in hantHalf { table.half[key] = entry }
            for (key, entry) in hantFull { table.full[key] = entry }
        case .english:
            table.half = [:]
            table.full = [:]
            for key in Punctuation.customKeys {
                table.half[key] = .commit(Punctuation.keyText(key))
                table.full[key] = .commit(Punctuation.fullWidth(key))
            }
        }
        return table
    }

    /// apply_punctuation_config.
    func applying(_ settings: PunctSettings) -> PunctTable {
        var table = self
        for (key, setting) in settings where Punctuation.customKeys.contains(key) {
            if let entry = setting.half { table.half[key] = entry }
            if let entry = setting.full { table.full[key] = entry }
            if let joins = setting.join {
                if joins { table.joinCode.insert(key) } else { table.joinCode.remove(key) }
            }
        }
        return table
    }
}

/// Why punctuation.keys cannot be changed, apart from the system's errors (SettingsError).
enum PunctError: Error, Equatable, Sendable {
    /// data/punctuation.json is not where the program looks for it, or is not a table.
    case noDefaults(path: String)
    /// The user's settings file is not a JSON object.
    case unreadable(path: String)
    /// Its "punctuation" is not an object, or "keys" in it not a list: writing would replace it.
    case notAList(path: String)
    /// The file's list is not what the input method uses.
    case differs(path: String)
}

/// The user's settings file (default.json of the data folder). The settings program only reads it:
/// writing stays with the input method. It is read because the snapshot the input method sends
/// holds only what the engine understood, and a patch replaces the whole list.
enum PunctUserFile {
    static let name = "default.json"
    /// Far more than the input method reads (CONTROL_MAX_PAYLOAD).
    static let maxBytes = 1 << 20

    /// The list a change starts from: the file's, with what the engine does not understand in it;
    /// the input method's (`snapshot`) when the user's file has no list.
    static func list(file bytes: [UInt8]?, path: String, snapshot: [JSONValue]) throws -> [JSONValue] {
        try list(file: bytes, path: path, document: JSONValue.object([:]).setting(Punctuation.path(.hans), to: .array(snapshot)),
                 language: .hans).items
    }

    /// A language's list a change starts from, as above; `document` is the input method's
    /// configuration. `inherited`: the file has no Traditional table yet, so Traditional types
    /// Simplified's keys (the items are then Simplified's list, and writing Traditional's or
    /// Simplified's table must write Traditional's too, as the Windows program's first save does).
    static func list(file bytes: [UInt8]?, path: String, document: JSONValue,
                     language: InputLanguage) throws -> (items: [JSONValue], inherited: Bool) {
        let snapshot = document.value(at: Punctuation.path(language))?.arrayValue ?? []
        var root: [String: JSONValue] = [:]
        if let bytes {
            guard bytes.count <= maxBytes, let json = try? JSONValue.parse(Data(bytes)), let object = json.objectValue else {
                throw PunctError.unreadable(path: path)
            }
            root = object
        }
        var section: [String: JSONValue] = [:]
        if let value = root["punctuation"], value != .null {
            guard let members = value.objectValue else { throw PunctError.notAList(path: path) }
            section = members
        }
        // The Traditional table's own object; nil when the file has none.
        var hant: [String: JSONValue]?
        if let value = section["zh_hant"], value != .null {
            guard let members = value.objectValue else { throw PunctError.notAList(path: path) }
            hant = members
        }
        let inherited = bytes == nil || hant == nil
        func items(_ members: [String: JSONValue]?, _ fallback: [JSONValue]) throws -> [JSONValue] {
            guard let keys = members?["keys"], keys != .null else { return fallback }
            guard let items = keys.arrayValue else { throw PunctError.notAList(path: path) }
            return items
        }
        var english: [String: JSONValue]?
        if let value = section["en"], value != .null {
            guard let members = value.objectValue else { throw PunctError.notAList(path: path) }
            english = members
        }
        let found: [JSONValue]
        switch language {
        case .hans, .mixed: found = try items(section, snapshot)
        case .english: found = try items(english, snapshot)
        case .hant:
            // Not in the file yet: Simplified's list, which is what Traditional types now.
            found = hant == nil ? try items(section, document.value(at: Punctuation.path(.hans))?.arrayValue ?? [])
                : try items(hant, snapshot)
        }
        guard PunctList.read(found) == PunctList.read(snapshot) else { throw PunctError.differs(path: path) }
        return (found, inherited)
    }
}
