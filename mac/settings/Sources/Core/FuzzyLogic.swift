// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Fuzzy page's list of regions and saved presets (settings/fuzzy_regions.h, web/pages/fuzzy.js):
// the list chooses the pairs (engine.fuzzy_groups) of a region or a saved preset; Custom keeps the
// checks. The page remembers what was chosen while the pairs stay what it chose; a change of the
// pairs from elsewhere shows the region or preset with those pairs, else Custom. "Save as preset"
// writes engine.fuzzy_presets (replacing a preset of the same name), "Delete preset" removes the
// chosen one and keeps its checks as Custom. The view is the fuzzy box of each pinyin panel (App/InputPanels.swift).

import Foundation

/// A row of the list.
enum FuzzyChoice: Hashable, Sendable {
    case custom
    /// An index of FuzzyRules.regions.
    case region(Int)
    /// The name of a saved preset.
    case preset(String)
}

/// A region of the list: its title and the pairs it checks.
struct FuzzyRegion: Equatable, Sendable {
    let titleKey: String
    let groups: [String]
}

enum FuzzyRules {
    private static let retroflex = ["z_zh", "c_ch", "s_sh"]
    private static let nasal = ["en_eng", "in_ing"]

    /// The regions of fuzzy_regions.h kFuzzyRegions after Custom, their pairs in the schema's order.
    static let regions: [FuzzyRegion] = [
        region("fuzzy.region_southwest", retroflex + ["n_l", "f_h"] + nasal),
        region("fuzzy.region_huguang", ["n_l", "f_h"] + nasal),
        region("fuzzy.region_east", retroflex + ["an_ang"] + nasal),
        region("fuzzy.region_mintai", retroflex + ["f_h"] + nasal),
        region("fuzzy.region_guangdong", retroflex + ["n_l"] + nasal),
    ]

    private static func region(_ key: String, _ groups: [String]) -> FuzzyRegion {
        FuzzyRegion(titleKey: key, groups: ConfigSchema.fuzzyGroups.filter(groups.contains))
    }

    /// The pairs of `choice`; nil for Custom or a choice that is not there (FuzzyRegionSelection::mask_of).
    static func groups(of choice: FuzzyChoice, presets: [FuzzyPreset]) -> [String]? {
        switch choice {
        case .custom: return nil
        case .region(let index): return regions.indices.contains(index) ? regions[index].groups : nil
        case .preset(let name): return presets.first { $0.name == name }?.groups
        }
    }

    /// The choice that shows `groups` when the page did not choose them: a region, else a saved
    /// preset with these pairs, else Custom (and Custom for none).
    static func choice(for groups: [String], presets: [FuzzyPreset]) -> FuzzyChoice {
        let sorted = ConfigSchema.fuzzyGroups.filter(groups.contains)
        if sorted.isEmpty { return .custom }
        if let index = regions.firstIndex(where: { $0.groups == sorted }) { return .region(index) }
        if let preset = presets.first(where: { $0.groups == sorted }) { return .preset(preset.name) }
        return .custom
    }

    /// What the save row says, and whether OK saves (fuzzy.js noteName): no pair checked is no
    /// preset; a name that is there is replaced; a new name needs room.
    static func saveNote(name typed: String, groups: [String], presets: [FuzzyPreset]) -> (noteKey: String?, canSave: Bool) {
        let name = FuzzyPreset.savedName(typed)
        if groups.isEmpty { return ("fuzzy.preset_empty", false) }
        let exists = name.map { name in presets.contains { $0.name == name } } ?? false
        if exists { return ("fuzzy.preset_replace", true) }
        if presets.count >= ConfigSchema.maxFuzzyPresets { return ("fuzzy.preset_full", false) }
        return (nil, name != nil)
    }

    /// The list with `groups` saved under `name` (in its place when the name is there, else at the
    /// end); nil when saveNote would not save.
    static func saving(name typed: String, groups: [String], presets: [FuzzyPreset]) -> [FuzzyPreset]? {
        guard saveNote(name: typed, groups: groups, presets: presets).canSave, let name = FuzzyPreset.savedName(typed) else {
            return nil
        }
        let preset = FuzzyPreset(name: name, groups: groups)
        if presets.contains(where: { $0.name == name }) { return presets.map { $0.name == name ? preset : $0 } }
        return presets + [preset]
    }

    static func json(_ presets: [FuzzyPreset]) -> JSONValue { .array(presets.map(\.json)) }
}

/// The list's choice, kept by the page while it is shown (fuzzy.js `choice`, `customMask`).
@MainActor
final class FuzzySelection {
    private(set) var choice: FuzzyChoice?
    /// The checks Custom stands for.
    private(set) var custom: [String] = []

    init() {}

    /// The row to show for the pairs and presets the window has (FuzzyRegionSelection::refresh):
    /// what the page chose while it still has those pairs, else what has them.
    func shown(groups: [String], presets: [FuzzyPreset]) -> FuzzyChoice {
        let sorted = ConfigSchema.fuzzyGroups.filter(groups.contains)
        if let choice, (FuzzyRules.groups(of: choice, presets: presets) ?? custom) == sorted { return choice }
        custom = sorted
        let found = FuzzyRules.choice(for: sorted, presets: presets)
        choice = found
        return found
    }

    /// A row was chosen: the pairs to write, nil when there are none to write (Custom keeps the
    /// checks; no pair at all is not written, as basic_view_model.cc refuses it).
    func choose(_ next: FuzzyChoice, groups: [String], presets: [FuzzyPreset]) -> [String]? {
        if choice == nil { _ = shown(groups: groups, presets: presets) }
        choice = next
        let chosen = FuzzyRules.groups(of: next, presets: presets) ?? custom
        return chosen.isEmpty ? nil : chosen
    }

    /// A pair was checked or unchecked by hand: Custom with these checks.
    func manual(_ groups: [String]) {
        choice = .custom
        custom = ConfigSchema.fuzzyGroups.filter(groups.contains)
    }

    /// After "Save as preset": the saved one is shown.
    func saved(_ name: String) { choice = .preset(name) }

    /// "Delete preset": the checks stay, as Custom.
    func deleted(keeping groups: [String]) { manual(groups) }
}
