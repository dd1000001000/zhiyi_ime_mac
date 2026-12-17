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

    /// A document that does not parse leaves the defaults. A key that is missing or has the wrong
    /// type keeps its default (as CandidateStyle(config:) does).
    init(runtimeJSON: String, uiLanguageIsChinese: Bool) {
        adapter.uiLanguageIsChinese = uiLanguageIsChinese
        guard let root = JSONValue.parse(runtimeJSON), root.entries != nil else { return }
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
        // The reranking model (laya.enable) reads the text before the caret, and with
        // laya.next_words it answers a commit with next words: as the Windows text service, which
        // reads the context only with laya.enable (tsf/src/text_service_key.cpp). A key that is
        // missing or not a boolean counts as off.
        let laya = root["laya"]
        if case .bool(let enabled)? = laya?["enable"], enabled {
            adapter.readsContext = true
            if case .bool(let nextWords)? = laya?["next_words"] { adapter.showsNextWords = nextWords }
        }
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
