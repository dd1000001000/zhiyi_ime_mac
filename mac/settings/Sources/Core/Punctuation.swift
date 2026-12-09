// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Custom punctuation (docs/punctuation.md): what the settings program needs of the engine's rules,
// written from engine/src/punctuation.cc and engine/src/config.cc (the program links no C++;
// Tests/PunctuationOracleTests.swift compares the two), and how an edit is put into the user's
// punctuation.keys list without losing what the editor does not show.
//
//   punctuation.keys   [{"key": ",", "half": ",", "full": ["「", "」"], "join_code": true}, ...]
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

    static func parse(_ data: Data) -> PunctTable? {
        guard let json = try? JSONValue.parse(data), let members = json.objectValue else { return nil }
        var table = PunctTable()
        table.half = section(members["half_shape"])
        table.full = section(members["full_shape"])
        if let keys = members["join_code"]?.stringValue { table.joinCode = Set(keys.utf8) }
        // The full-width form of every printable symbol where "full_shape" leaves it out.
        for key in UInt8(0x21)...UInt8(0x7E) where !isAlphanumeric(key) {
            if table.full[key] == nil { table.full[key] = .commit(String(UnicodeScalar(UInt32(key) + 0xFEE0)!)) }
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
        guard let bytes else { return snapshot }
        guard bytes.count <= maxBytes, let json = try? JSONValue.parse(Data(bytes)), let root = json.objectValue else {
            throw PunctError.unreadable(path: path)
        }
        guard let section = root["punctuation"], section != .null else { return snapshot }
        guard let members = section.objectValue else { throw PunctError.notAList(path: path) }
        guard let keys = members["keys"], keys != .null else { return snapshot }
        guard let items = keys.arrayValue else { throw PunctError.notAList(path: path) }
        guard PunctList.read(items) == PunctList.read(snapshot) else { throw PunctError.differs(path: path) }
        return items
    }
}
