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
    /// What the font size choice writes, extra small to largest (settings/lists_view_model.h kFont*).
    static let fontPoints = [10, 12, 14, 17, 20, 25]
    /// What the candidates-per-page picker offers (the engine clamps to 1...100).
    static let pageSizes = 3...10

    static let generalSpecs: [ConfigKeySpec] = [
        .init("ui.language", .languageCode, default: .string("auto"), from: .defaultsFile),
        .init("ui.settings_theme", .choice(settingsThemes), default: .string(""), from: .defaultsFile),
        // The language under the caret after it changed, for less than a second (Windows 1.9.5).
        .init("style.language_notice", .bool, default: .bool(false), from: .defaultsFile),
        // Plugins also where nothing may leave the computer: password boxes and private windows (Windows 1.9.5).
        .init("plugins.in_private_boxes", .bool, default: .bool(false),
              from: .engineCode(structName: "PluginsConfig", member: "in_private_boxes")),
        .init("engine.emoji_candidates", .bool, default: .bool(true), from: .defaultsFile),
        // "/" opens the symbol input; off, it types a slash (issue #63's neighbour, config.h).
        .init("engine.slash_symbols", .bool, default: .bool(true), from: .defaultsFile),
        // Paired symbols typed together (issue #63, settings/basic_view_model.cc paths); on the
        // General page since Windows 1.9.0.
        .init("punctuation.auto_pair", .bool, default: .bool(false),
              from: .engineCode(structName: nil, member: "punctuation_auto_pair")),
        // The context recommendation, three independent switches since Windows 1.9.1 (issue #95: pick
        // words, compose sentences, next words; each holds the built-in model and the plugin chosen for
        // its scenario). A build with the model has them true in its own default.json
        // (mac/package/build_app.sh), which the input method's configuration reports. The master switch
        // laya.enable of before 1.9.1 is read by the engine as rank and compose and never written.
        .init("laya.rank", .bool, default: .bool(false), from: .macOverlay),
        .init("laya.compose", .bool, default: .bool(false), from: .macOverlay),
        // Where the picked word goes: 1 first, 2 second after the engine's own first word (still
        // starred). The engine reads any other value as 1 (config.cc).
        .init("laya.promote_position", .int(1...2), default: .int(1),
              from: .engineCode(structName: "LayaConfig", member: "promote_position")),
        .init("laya.exact_pinyin_first", .bool, default: .bool(false),
              from: .engineCode(structName: "LayaConfig", member: "exact_pinyin_first")),
        .init("laya.next_words", .bool, default: .bool(false), from: .macOverlay),
    ]
}

enum FontSizeChoice: String, CaseIterable, Sendable {
    case xsmall, small, medium, large, xlarge, xxlarge

    var point: Int {
        switch self {
        case .xsmall: return ConfigSchema.fontPoints[0]
        case .small: return ConfigSchema.fontPoints[1]
        case .medium: return ConfigSchema.fontPoints[2]
        case .large: return ConfigSchema.fontPoints[3]
        case .xlarge: return ConfigSchema.fontPoints[4]
        case .xxlarge: return ConfigSchema.fontPoints[5]
        }
    }

    var titleKey: String { "general.\(rawValue)" }

    /// The choice a stored size shows (settings/lists_view_model.cc value): below medium the first
    /// size that is not smaller, from large on the last one that is not larger, else medium.
    static func choice(forPoint point: Int) -> FontSizeChoice {
        if point <= FontSizeChoice.xsmall.point { return .xsmall }
        if point <= FontSizeChoice.small.point { return .small }
        if point >= FontSizeChoice.xxlarge.point { return .xxlarge }
        if point >= FontSizeChoice.xlarge.point { return .xlarge }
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
        case "wubi": return "profile.m_wubi"
        case "shuangpin": return "input.m_shuangpin"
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
