// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The General page's keys: the values it offers, their schema entries and the texts of the choices
// (ports of the tables at the top of settings/editor_general_panel.cc). See ConfigSchema.swift.

import Foundation

extension ConfigSchema {
    /// Scheme ids of data/schemas/pinyin.*-shuangpin.schema.json (the file names are not the ids).
    static let shuangpinSchemes = ["microsoft_shuangpin", "xiaohe_shuangpin", "ziranma_shuangpin",
                                   "sogou_shuangpin", "abc_shuangpin"]
    static let inputStyles = ["full", "initials", "wubi", "shuangpin"]
    static let themes = ["moon_light", "moon_dark"]
    static let layouts = ["vertical", "horizontal"]
    /// What the font size choice writes: small, medium, large (settings/editor_general_panel.cc).
    static let fontPoints = [12, 14, 17]
    /// What the candidates-per-page picker offers (the engine clamps to 1...100).
    static let pageSizes = 3...10

    static let generalSpecs: [ConfigKeySpec] = [
        .init("engine.input_style", .choice(inputStyles), default: .string("full"), from: .defaultsFile),
        .init("engine.shuangpin_scheme", .choice(shuangpinSchemes), default: .string("xiaohe_shuangpin"),
              from: .engineCode(structName: nil, member: "shuangpin_scheme")),
        .init("theme", .choice(themes), default: .string("moon_light"), from: .defaultsFile),
        .init("style.font_point", .int(8...72), default: .int(14), from: .defaultsFile),
        .init("style.layout", .choice(layouts), default: .string("vertical"), from: .defaultsFile),
        .init("engine.page_size", .int(pageSizes), default: .int(7), from: .defaultsFile),
        .init("ui.language", .languageCode, default: .string("auto"), from: .defaultsFile),
        .init("english.word_mode", .bool, default: .bool(true), from: .engineCode(structName: "EnglishConfig", member: "word_mode")),
        .init("english.correction", .bool, default: .bool(true), from: .engineCode(structName: "EnglishConfig", member: "correction")),
        .init("engine.auto_space", .bool, default: .bool(true), from: .defaultsFile),
        .init("engine.emoji_candidates", .bool, default: .bool(true), from: .defaultsFile),
        // The context recommendation. A build with the model has laya.enable true in its own
        // default.json (mac/package/build_app.sh), which the input method's configuration reports.
        .init("laya.enable", .bool, default: .bool(false), from: .macOverlay),
        .init("laya.exact_pinyin_first", .bool, default: .bool(false),
              from: .engineCode(structName: "LayaConfig", member: "exact_pinyin_first")),
        .init("laya.next_words", .bool, default: .bool(true), from: .engineCode(structName: "LayaConfig", member: "next_words")),
    ]
}

enum FontSizeChoice: String, CaseIterable, Sendable {
    case small, medium, large

    var point: Int {
        switch self {
        case .small: return ConfigSchema.fontPoints[0]
        case .medium: return ConfigSchema.fontPoints[1]
        case .large: return ConfigSchema.fontPoints[2]
        }
    }

    var titleKey: String { "general.\(rawValue)" }

    /// Which radio button a stored size lights: anything up to the small size is small, from the
    /// large size on is large, the rest is medium (editor_general_panel.cc populate_controls).
    static func choice(forPoint point: Int) -> FontSizeChoice {
        if point <= FontSizeChoice.small.point { return .small }
        if point >= FontSizeChoice.large.point { return .large }
        return .medium
    }
}

enum InputStyleChoice {
    static func titleKey(for style: String) -> String {
        switch style {
        case "initials": return "general.initials"
        case "wubi": return "general.wubi"
        case "shuangpin": return "general.shuangpin"
        default: return "general.full_pinyin"
        }
    }
}

enum ShuangpinChoice {
    static func titleKey(for scheme: String) -> String {
        switch scheme {
        case "microsoft_shuangpin": return "general.shuangpin_microsoft"
        case "ziranma_shuangpin": return "general.shuangpin_ziranma"
        case "sogou_shuangpin": return "general.shuangpin_sogou"
        case "abc_shuangpin": return "general.shuangpin_abc"
        default: return "general.shuangpin_xiaohe"
        }
    }
}
