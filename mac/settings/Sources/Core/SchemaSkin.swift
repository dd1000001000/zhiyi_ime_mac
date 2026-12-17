// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Skins page's keys: the candidate box card (the Windows Skins page has the same one). Which
// skin is chosen ("skin", with `theme` and `theme_follow_system`) is written by choosing it in the
// list, as the patch zhiyi-skin gives says (ConfigModel.chooseSkin). See ConfigSchema.swift.

import Foundation

extension ConfigSchema {
    static let skinSpecs: [ConfigKeySpec] = [
        // No control of its own since Windows 1.8.3: choosing a built-in look in the list writes it.
        .init("theme", .choice(themes), default: .string("moon_light"), from: .defaultsFile),
        .init("style.font_point", .int(8...72), default: .int(14), from: .defaultsFile),
        .init("style.layout", .choice(layouts), default: .string("vertical"), from: .defaultsFile),
        .init("engine.page_size", .int(pageSizes), default: .int(7), from: .defaultsFile),
        // The pinyin row inside the box, above the candidates (settings/lists_view_model.cc paths).
        .init("style.pinyin_in_candidates", .bool, default: .bool(false), from: .defaultsFile),
        // Down opens the expanded panel of a horizontal box (issue #69).
        .init("style.expand_on_down", .bool, default: .bool(true), from: .defaultsFile),
    ]
}
