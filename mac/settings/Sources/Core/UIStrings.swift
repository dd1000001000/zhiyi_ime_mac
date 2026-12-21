// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The words of the settings window. The Windows settings program reads data/ui.<code>.json (a flat
// {"key": "text"} object plus "_language_name"); the macOS one reads the same two files and puts
// its own overlay files on top, ui.mac.<code>.json, for what only makes sense on Windows
// (shortcut names, folders, the tray, ".exe", ...).
//
// A key is looked up in this order, the first file that has it wins:
//   1. ui.mac.<language>.json   2. ui.<language>.json
//   3. ui.mac.en-US.json        4. ui.en-US.json        5. the key itself (the gap stays visible)
// The overlay files must have the same replaced keys in both languages (a test checks it), which
// is what makes step 3 safe: a language never shows the Windows text of a key the overlay replaced.
// settings/i18n.cc does steps 2, 4 and 5.

import Foundation

struct UILanguage: Equatable, Sendable {
    var code: String     // "zh-CN"
    var name: String     // its own name, "简体中文"
}

struct UIStrings: Sendable {
    typealias Table = [String: String]

    static let defaultLanguage = "zh-CN"   // listed first (settings/i18n.h kDefaultUiLanguage)
    static let fallbackLanguage = "en-US"  // kFallbackUiLanguage
    static let autoLanguage = "auto"

    /// The layers in lookup order, with a name for the tests and for `resolution(of:)`.
    let layers: [(name: String, table: Table)]
    /// The language these strings were loaded for.
    let language: String

    init(language: String, layers: [(name: String, table: Table)]) {
        self.language = language
        self.layers = layers
    }

    // MARK: Lookup

    /// The text of `key`, or the key itself when no layer has it.
    func callAsFunction(_ key: String) -> String { resolution(of: key).text }

    /// The text and the layer it came from; layer is nil for the key fallback.
    func resolution(of key: String) -> (text: String, layer: String?) {
        for layer in layers {
            if let text = layer.table[key] { return (text, layer.name) }
        }
        return (key, nil)
    }

    /// The text with `{0}`, `{1}`, ... replaced by `args` and `{name}` by `named["name"]`. One
    /// pass over the text: what a replacement contains is never replaced again, and a
    /// placeholder without a value stays as written.
    func format(_ key: String, _ args: [String] = [], named: [String: String] = [:]) -> String {
        UIStrings.substitute(self(key), args: args, named: named)
    }

    static func substitute(_ text: String, args: [String], named: [String: String]) -> String {
        var out = ""
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if character == "{", let close = text[index...].firstIndex(of: "}") {
                let name = String(text[text.index(after: index)..<close])
                if let number = Int(name), number >= 0, number < args.count, name == String(number) {
                    out += args[number]
                    index = text.index(after: close)
                    continue
                }
                if let value = named[name] {
                    out += value
                    index = text.index(after: close)
                    continue
                }
            }
            out.append(character)
            index = text.index(after: index)
        }
        return out
    }

    // MARK: Loading

    /// Reads one flat JSON object of strings. A missing file, invalid JSON, or something that is
    /// not an object gives an empty table; members that are not strings are skipped.
    static func readTable(at url: URL) -> Table {
        guard let data = try? Data(contentsOf: url), let json = try? JSONValue.parse(data),
              case let .object(members) = json else { return [:] }
        var table: Table = [:]
        for (key, value) in members {
            if case let .string(text) = value { table[key] = text }
        }
        return table
    }

    static func baseURL(_ directory: URL, _ code: String) -> URL { directory.appendingPathComponent("ui.\(code).json") }
    static func overlayURL(_ directory: URL, _ code: String) -> URL { directory.appendingPathComponent("ui.mac.\(code).json") }

    /// The strings of `code` (already resolved: see `resolveLanguage`) from `directory`, which
    /// holds the Windows files and the overlays side by side.
    static func load(language code: String, from directory: URL) -> UIStrings {
        var layers: [(String, Table)] = []
        if code != fallbackLanguage {
            layers.append(("ui.mac.\(code)", readTable(at: overlayURL(directory, code))))
            layers.append(("ui.\(code)", readTable(at: baseURL(directory, code))))
        }
        layers.append(("ui.mac.\(fallbackLanguage)", readTable(at: overlayURL(directory, fallbackLanguage))))
        layers.append(("ui.\(fallbackLanguage)", readTable(at: baseURL(directory, fallbackLanguage))))
        return UIStrings(language: code, layers: layers)
    }

    // MARK: Languages

    /// The languages that have a data file ui.<code>.json, the default language first, then by
    /// code. `ui.mac.<code>.json` is an overlay, not a language: a code is letters, digits and
    /// dashes only (no dot), and the file must parse.
    static func availableLanguages(in directory: URL) -> [UILanguage] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var languages: [UILanguage] = []
        for file in names where file.hasPrefix("ui.") && file.hasSuffix(".json") && file.count > 8 {
            let code = String(file.dropFirst(3).dropLast(5))
            guard isLanguageCode(code) else { continue }
            let url = directory.appendingPathComponent(file)
            guard let data = try? Data(contentsOf: url), let json = try? JSONValue.parse(data),
                  case let .object(members) = json else { continue }
            let name = members["_language_name"]?.stringValue ?? code
            languages.append(UILanguage(code: code, name: name))
        }
        return languages.sorted {
            if ($0.code == defaultLanguage) != ($1.code == defaultLanguage) { return $0.code == defaultLanguage }
            return $0.code < $1.code
        }
    }

    static func isLanguageCode(_ text: String) -> Bool {
        guard !text.isEmpty, text.count <= 16 else { return false }
        return text.unicodeScalars.allSatisfy { $0.value < 128 && (CharacterSet.alphanumerics.contains($0) || $0 == "-") }
    }

    /// `setting` is the value of ui.language: "auto" or a code. An available code is used as it
    /// is; "auto" (and a code that has no file) takes the first of the system's preferred
    /// languages that has a file (the same code; Chinese by script or region, as the Windows
    /// program's ui_table_for_locale; else the same language in another region: en-GB -> en-US),
    /// else English.
    static func resolveLanguage(setting: String, available: [UILanguage], systemLanguages: [String]) -> String {
        func has(_ code: String) -> Bool { available.contains { $0.code == code } }
        if setting != autoLanguage, has(setting) { return setting }
        for system in systemLanguages {
            if has(system) { return system }
            if let table = chineseTable(for: system), has(table) { return table }
            let primary = primarySubtag(system)
            if let match = available.first(where: { primarySubtag($0.code) == primary }) {
                return match.code
            }
        }
        return fallbackLanguage
    }

    /// The Chinese table of a system language (ui_language.h ui_table_for_locale): Traditional
    /// script, Taiwan, Hong Kong and Macau read zh-TW; other Chinese (zh-Hans-*, zh-CN, zh-SG)
    /// reads zh-CN. macOS also lists Cantonese (yue-Hant-HK): it reads zh-TW, or zh-CN when
    /// written in Simplified. nil: not Chinese.
    static func chineseTable(for locale: String) -> String? {
        if locale == "yue" || locale.hasPrefix("yue-") {
            return locale.hasPrefix("yue-Hans") ? "zh-CN" : "zh-TW"
        }
        guard locale == "zh" || locale.hasPrefix("zh-") else { return nil }
        let traditional = ["zh-TW", "zh-HK", "zh-MO", "zh-Hant"].contains { locale.hasPrefix($0) }
        return traditional ? "zh-TW" : "zh-CN"
    }

    static func primarySubtag(_ code: String) -> String {
        String(code.split(separator: "-").first ?? "").lowercased()
    }
}
