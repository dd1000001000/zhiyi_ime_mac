// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The General page's keys: the values it offers, their schema entries and the texts of the choices
// (ports of the tables at the top of settings/editor_general_panel.cc). See ConfigSchema.swift.

import Foundation

extension ConfigSchema {
    /// The built-in shuangpin scheme ids: the folder names under data/schemes/shuangpin/.
    static let shuangpinSchemes = ["microsoft_shuangpin", "xiaohe_shuangpin", "ziranma_shuangpin",
                                   "sogou_shuangpin", "abc_shuangpin", "shoudao_shuangpin"]
    /// The built-in aux-code schemes (engine/src/aux_code.cc), the last one the user's own table.
    static let auxSchemes = ["components", "wubi", "strokes", "user"]
    /// The input styles the page offers (settings/settings_view_model.cc fields). The retired
    /// "initials" is still read by the engine, as full pinyin; the page shows it so
    /// (InputStyleChoice.shown) and never writes it.
    static let inputStyles = ["full", "wubi", "shuangpin"]
    static let themes = ["moon_light", "moon_dark"]
    /// The window's own light or dark look; "" is a file that never said (it follows the system).
    static let settingsThemes = ["", "system", "light", "dark"]
    static let layouts = ["vertical", "horizontal"]
    /// What the font size choice writes: small, medium, large (settings/editor_general_panel.cc).
    static let fontPoints = [12, 14, 17]
    /// What the candidates-per-page picker offers (the engine clamps to 1...100).
    static let pageSizes = 3...10

    static let generalSpecs: [ConfigKeySpec] = [
        .init("engine.input_style", .choice(inputStyles), default: .string("full"), from: .defaultsFile),
        .init("engine.shuangpin_scheme", .scheme(shuangpinSchemes), default: .string("xiaohe_shuangpin"),
              from: .engineCode(structName: nil, member: "shuangpin_scheme")),
        .init("advanced.aux_code", .bool, default: .bool(false), from: .defaultsFile),
        .init("advanced.aux_code_scheme", .scheme(auxSchemes), default: .string("components"), from: .defaultsFile),
        .init("ui.language", .languageCode, default: .string("auto"), from: .defaultsFile),
        .init("ui.settings_theme", .choice(settingsThemes), default: .string(""), from: .defaultsFile),
        .init("english.word_mode", .bool, default: .bool(true), from: .engineCode(structName: "EnglishConfig", member: "word_mode")),
        .init("english.correction", .bool, default: .bool(true), from: .engineCode(structName: "EnglishConfig", member: "correction")),
        .init("english.mixed_in_sentence", .bool, default: .bool(false),
              from: .engineCode(structName: "EnglishConfig", member: "mixed_in_sentence")),
        .init("engine.auto_space", .bool, default: .bool(true), from: .defaultsFile),
        .init("engine.emoji_candidates", .bool, default: .bool(true), from: .defaultsFile),
        // "/" opens the symbol input; off, it types a slash (issue #63's neighbour, config.h).
        .init("engine.slash_symbols", .bool, default: .bool(true), from: .defaultsFile),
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
    /// The choice a stored style lights: the retired "initials" (and anything the page does not
    /// offer) is full pinyin, as the engine reads it (engine/src/config.cc, settings_view_model.cc
    /// input_style_of).
    static func shown(_ stored: String) -> String {
        ConfigSchema.inputStyles.contains(stored) ? stored : "full"
    }

    static func titleKey(for style: String) -> String {
        switch style {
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
        case "shoudao_shuangpin": return "general.shuangpin_shoudao"
        default: return "general.shuangpin_xiaohe"
        }
    }
}

/// The settings window's own look (ui.settings_theme).
enum SettingsTheme: String, CaseIterable, Sendable {
    case system, light, dark

    var titleKey: String {
        switch self {
        case .system: return "general.follow_system"
        case .light: return "general.light"
        case .dark: return "general.dark"
        }
    }

    /// What the file holds: one of the three; nothing or anything else follows the system
    /// (settings/settings_theme.h stored_settings_theme).
    static func stored(_ value: String) -> SettingsTheme { SettingsTheme(rawValue: value) ?? .system }
}
