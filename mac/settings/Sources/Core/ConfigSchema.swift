// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The configuration keys the settings pages edit: their type, the values the page may write, and
// the default the page shows while the document has no value. The engine is the authority: the
// tests compare every entry with data/default.json, with mac/package/default.mac.json (the
// overlay the app is packaged with) and with the in-code defaults in engine/include/cxxime/config.h
// and the loader in engine/src/config.cc, so a default or an option the engine changes breaks a
// test instead of the page.
//
// This file has the types and the whole list. The keys of one page, with the values it offers, are
// in that area's file (SchemaGeneral.swift, SchemaFuzzy.swift, SchemaKeys.swift, ...), so work on
// one page does not touch another's.

import Foundation

/// A key path in the configuration document: "engine.page_size" is ["engine", "page_size"].
struct ConfigKey: Hashable, Sendable, CustomStringConvertible {
    let path: [String]
    init(_ dotted: String) { path = dotted.split(separator: ".").map(String.init) }
    var description: String { path.joined(separator: ".") }
}

enum ValueKind: Sendable, Equatable {
    case bool
    /// An integer the page may write.
    case int(ClosedRange<Int>)
    /// One of these strings ("" is a value like any other).
    case choice([String])
    /// An array of distinct strings, each one of these.
    case choiceList([String])
    /// A language code or "auto" (the list of languages comes from the files that exist).
    case languageCode
    /// An input scheme: one of these built-in ids, or an imported one, "custom:<id>" (which ones
    /// there are comes from the data folder: SchemeChoices.swift).
    case scheme([String])
    /// A model plugin's id, "" for none (ModelRules.isPluginID).
    case pluginID
    /// The user's fuzzy pinyin presets: at most ConfigSchema.maxFuzzyPresets entries
    /// {"name", "groups"}, names distinct (FuzzyPreset).
    case fuzzyPresets
}

/// Where the default of a key is written, in the order the app resolves them.
enum DefaultSource: Sendable, Equatable {
    /// mac/package/default.mac.json (applied over data/default.json when the app is built).
    case macOverlay
    /// data/default.json
    case defaultsFile
    /// Only the C++ default of cxxime::Config: `structName` is the nested struct of
    /// engine/include/cxxime/config.h ("PhrasesConfig") or nil for a member of Config itself.
    case engineCode(structName: String?, member: String)
}

struct ConfigKeySpec: Sendable {
    let key: ConfigKey
    let kind: ValueKind
    let defaultValue: JSONValue
    let source: DefaultSource

    init(_ dotted: String, _ kind: ValueKind, default defaultValue: JSONValue, from source: DefaultSource) {
        self.key = ConfigKey(dotted)
        self.kind = kind
        self.defaultValue = defaultValue
        self.source = source
    }

    /// Whether `value` is something the page may write for this key.
    func accepts(_ value: JSONValue) -> Bool {
        switch kind {
        case .bool:
            return value.boolValue != nil
        case let .int(range):
            if case .int(let number) = value { return range.contains(number) }
            return false
        case let .choice(options):
            guard let text = value.stringValue else { return false }
            return options.contains(text)
        case let .scheme(builtIn):
            guard let text = value.stringValue else { return false }
            return builtIn.contains(text) || SchemeID.custom(text) != nil
        case .pluginID:
            guard let text = value.stringValue else { return false }
            return text.isEmpty || ModelRules.isPluginID(text)
        case let .choiceList(options):
            guard let items = value.arrayValue else { return false }
            var seen = Set<String>()
            for item in items {
                guard let text = item.stringValue, options.contains(text), seen.insert(text).inserted else { return false }
            }
            return true
        case .fuzzyPresets:
            guard let items = value.arrayValue, items.count <= ConfigSchema.maxFuzzyPresets else { return false }
            var names = Set<String>()
            for item in items {
                guard let preset = FuzzyPreset(item), names.insert(preset.name).inserted else { return false }
            }
            return true
        case .languageCode:
            guard let text = value.stringValue, !text.isEmpty, text.count <= 16 else { return false }
            return text.unicodeScalars.allSatisfy {
                ($0.value < 128) && (CharacterSet.alphanumerics.contains($0) || $0 == "-")
            }
        }
    }
}

enum ConfigSchema {
    static let specs: [ConfigKeySpec] = inputSpecs + generalSpecs + skinSpecs + fuzzySpecs + keysSpecs + dictionarySpecs
        + phrasesSpecs + advancedSpecs + privacySpecs + learningPageSpecs + voicePageSpecs + modelsSpecs + updateSpecs
        + mcpSpecs + uniSpecs

    private static let byKey: [ConfigKey: ConfigKeySpec] = Dictionary(uniqueKeysWithValues: specs.map { ($0.key, $0) })

    static func spec(for key: ConfigKey) -> ConfigKeySpec? { byKey[key] }

    /// The document of all defaults: what the fake backend starts from.
    static func defaultDocument() -> JSONValue {
        specs.reduce(JSONValue.object([:])) { $0.setting($1.key.path, to: $1.defaultValue) }
    }
}
