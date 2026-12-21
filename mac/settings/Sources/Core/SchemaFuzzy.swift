// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The fuzzy pinyin keys (Simplified full pinyin's, on the Languages & input page since Windows 1.9.0), the pairs and their two columns. See ConfigSchema.swift.

import Foundation

extension ConfigSchema {
    /// The pinyin fuzzy pairs, in the order of kFuzzyGroupNames in engine/src/config.cc.
    static let fuzzyGroups = ["z_zh", "c_ch", "s_sh", "n_l", "an_ang", "en_eng", "in_ing", "l_r", "f_h", "wang_huang"]

    static let fuzzySpecs: [ConfigKeySpec] = [
        .init("engine.fuzzy_pinyin", .bool, default: .bool(true), from: .defaultsFile),
        .init("engine.fuzzy_groups", .choiceList(fuzzyGroups), default: .array([]), from: .defaultsFile),
        .init("engine.fuzzy_presets", .fuzzyPresets, default: .array([]), from: .defaultsFile),
    ]

    /// The most presets the user may save, and the longest name (kMaxFuzzyPresets,
    /// kMaxFuzzyPresetNameChars in engine/include/cxxime/config.h).
    static let maxFuzzyPresets = 20
    static let maxFuzzyPresetNameChars = 20
}

/// A saved fuzzy pinyin preset (engine.fuzzy_presets): its name and the pairs it checks. The file
/// holds the pairs by name, in the schema's order: {"name": "...", "groups": ["z_zh", ...]}.
struct FuzzyPreset: Equatable, Sendable {
    let name: String
    let groups: [String]

    /// The name as it is saved: spaces, tabs, line breaks and U+3000 around it removed; nil when
    /// nothing is left or it is longer than maxFuzzyPresetNameChars characters
    /// (engine/src/config.cc fuzzy_preset_name, which counts code points).
    static func savedName(_ text: String) -> String? {
        let spaces: Set<Unicode.Scalar> = [" ", "\t", "\r", "\n", "\u{3000}"]
        var scalars = Array(text.unicodeScalars)
        while let first = scalars.first, spaces.contains(first) { scalars.removeFirst() }
        while let last = scalars.last, spaces.contains(last) { scalars.removeLast() }
        guard !scalars.isEmpty, scalars.count <= ConfigSchema.maxFuzzyPresetNameChars else { return nil }
        var name = String.UnicodeScalarView()
        name.append(contentsOf: scalars)
        return String(name)
    }

    /// The presets of `value` (engine.fuzzy_presets) the page can show; an entry that is not one is
    /// skipped, as the engine skips it (config.cc).
    static func list(_ value: JSONValue) -> [FuzzyPreset] {
        var presets: [FuzzyPreset] = []
        for item in value.arrayValue ?? [] {
            guard let preset = FuzzyPreset(item), !presets.contains(where: { $0.name == preset.name }),
                  presets.count < ConfigSchema.maxFuzzyPresets else { continue }
            presets.append(preset)
        }
        return presets
    }

    init(name: String, groups: [String]) {
        self.name = name
        self.groups = ConfigSchema.fuzzyGroups.filter(groups.contains)
    }

    /// One entry as the file has it; nil unless the name is a saved name and the pairs are known,
    /// distinct and at least one (an empty preset is no preset: add_fuzzy_preset).
    init?(_ item: JSONValue) {
        guard let rawName = item.value(at: ["name"])?.stringValue, let name = FuzzyPreset.savedName(rawName),
              name == rawName, let items = item.value(at: ["groups"])?.arrayValue, !items.isEmpty else { return nil }
        var seen = Set<String>()
        for entry in items {
            guard let group = entry.stringValue, ConfigSchema.fuzzyGroups.contains(group), seen.insert(group).inserted else {
                return nil
            }
        }
        self.init(name: name, groups: Array(seen))
    }

    var json: JSONValue { .object(["name": .string(name), "groups": .array(groups.map(JSONValue.string))]) }
}

enum FuzzyLayout {
    /// "Initials" column then "Finals" column, each in the order of the Windows page.
    static let initials = ["z_zh", "c_ch", "s_sh", "n_l", "l_r", "f_h"]
    static let finals = ["an_ang", "en_eng", "in_ing", "wang_huang"]

    /// "z_zh" is shown as "z = zh".
    static func label(for group: String) -> String { group.replacingOccurrences(of: "_", with: " = ") }
}
