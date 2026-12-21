// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The runtime configuration (ZYBService.runtimeConfigJSON, cxxime::Config::to_runtime_json) turned
// into what the shell reads: AdapterSettings for the adapter and CandidateStyle for the candidate
// window. Parsed again after every `configDidChange`; nothing is cached across it.

import Foundation

struct AppSettings: Equatable {
    var adapter = AdapterSettings()
    var style = CandidateStyle()
    /// "resolved_color_schemes": the colour schemes as the engine has them (a skin's colours are in
    /// the scheme named by the theme). Empty when the configuration has none.
    var colorSchemes = ThemeCatalog()

    init() {}

    /// Whether the interface's Chinese is Traditional, as ime_ui_table (ui_language.h) picks the
    /// table: ui.language when it names Chinese or English, else the system's language
    /// (Locale.preferredLanguages: "zh-Hant-TW"); zh-TW, zh-HK, zh-MO and zh-Hant read zh-TW.
    static func uiTableIsTraditional(uiLanguage: String, systemLocale: String) -> Bool {
        let code = uiLanguage.hasPrefix("zh") || uiLanguage.hasPrefix("en") ? uiLanguage : systemLocale
        return ["zh-TW", "zh-HK", "zh-MO", "zh-Hant"].contains { code.hasPrefix($0) }
    }

    /// A document that does not parse leaves the defaults. A key that is missing or has the wrong
    /// type keeps its default (as CandidateStyle(config:) does).
    init(runtimeJSON: String, uiLanguageIsChinese: Bool,
         systemLocale: String = Locale.preferredLanguages.first ?? "") {
        adapter.uiLanguageIsChinese = uiLanguageIsChinese
        let root = JSONValue.parse(runtimeJSON)
        adapter.uiLanguageIsTraditional = uiLanguageIsChinese &&
            Self.uiTableIsTraditional(uiLanguage: root?["ui"]?["language"]?.stringValue ?? "auto",
                                      systemLocale: systemLocale)
        guard let root, root.entries != nil else { return }
        style = CandidateStyle(config: root)
        if let section = root["resolved_color_schemes"], let schemes = ThemeCatalog(schemes: section) {
            colorSchemes = schemes
        }

        if let type = root["style"]?["preedit_type"]?.stringValue,
           type == "composition" || type == "preview" {
            adapter.preeditType = type
        }
        if case .bool(let inCandidates)? = root["style"]?["pinyin_in_candidates"] {
            adapter.pinyinInCandidates = inCandidates
        }
        // privacy.collect_input is already false in the runtime JSON unless the experience
        // programme is on (Config::to_runtime_json writes the effective value).
        if case .bool(let collect)? = root["privacy"]?["collect_input"] {
            adapter.reportsInputTarget = collect
        }
        // The context switches (issue #95, each on its own): laya.rank and laya.compose read the
        // text before the caret, and so does laya.next_words, which also answers a commit with next
        // words (context_budget.h, context_wanted; the Windows text service:
        // tsf/src/text_service_key.cpp). A key that is missing or not a boolean counts as off. The
        // running engine's own answer replaces this (ServiceHost.appSettings): it also knows the
        // plugins and the translator.
        let laya = root["laya"]
        func on(_ key: String) -> Bool {
            if case .bool(true)? = laya?[key] { return true }
            return false
        }
        adapter.readsContext = on("rank") || on("compose") || on("next_words")
        adapter.showsNextWords = on("next_words")
    }
}

/// data/themes.json from the bundled data folder: what the colour schemes are before the engine's
/// configuration is there, and under `AppSettings.colorSchemes` after it.
/// The built-in fallback theme when the file is missing or invalid (as Config::load_themes).
func loadThemeCatalog(dataDirectory: URL) -> ThemeCatalog {
    let url = dataDirectory.appendingPathComponent("themes.json")
    guard let data = try? Data(contentsOf: url), let catalog = ThemeCatalog(json: data) else {
        Log.error("themes.json is missing or invalid; using the built-in theme")
        return ThemeCatalog()
    }
    return catalog
}
