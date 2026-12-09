// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Fuzzy pinyin page's keys, the pairs and their two columns. See ConfigSchema.swift.

import Foundation

extension ConfigSchema {
    /// The pinyin fuzzy pairs, in the order of kFuzzyGroupNames in engine/src/config.cc.
    static let fuzzyGroups = ["z_zh", "c_ch", "s_sh", "n_l", "an_ang", "en_eng", "in_ing", "l_r", "f_h", "wang_huang"]

    static let fuzzySpecs: [ConfigKeySpec] = [
        .init("engine.fuzzy_pinyin", .bool, default: .bool(true), from: .defaultsFile),
        .init("engine.fuzzy_groups", .choiceList(fuzzyGroups), default: .array([]), from: .defaultsFile),
    ]
}

enum FuzzyLayout {
    /// "Initials" column then "Finals" column, each in the order of the Windows page.
    static let initials = ["z_zh", "c_ch", "s_sh", "n_l", "l_r", "f_h"]
    static let finals = ["an_ang", "en_eng", "in_ing", "wang_huang"]

    /// "z_zh" is shown as "z = zh".
    static func label(for group: String) -> String { group.replacingOccurrences(of: "_", with: " = ") }
}
