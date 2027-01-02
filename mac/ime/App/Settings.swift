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
    /// Which data/ui.*.json the interface reads: "zh-CN", "zh-TW" or "en-US".
    var uiTable = "en-US"
    /// The words of the candidate window for 混输 (ServiceHost.appSettings).
    var mixedTexts = CandidateMixedTexts()

    init() {}

    /// A document that does not parse leaves the defaults. A key that is missing or has the wrong
    /// type keeps its default (as CandidateStyle(config:) does).
    init(runtimeJSON: String, uiLanguageIsChinese: Bool) {
        adapter.uiLanguageIsChinese = uiLanguageIsChinese
        uiTable = uiLanguageIsChinese ? "zh-CN" : "en-US"
        let root = JSONValue.parse(runtimeJSON)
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
        if case .bool(let notice)? = root["style"]?["language_notice"] { adapter.languageNotice = notice }
        if case .int(let milliseconds)? = root["style"]?["language_notice_ms"] {
            adapter.languageNoticeTime = TimeInterval(min(max(milliseconds, 100), 10_000)) / 1000
        }
        // Issue #134: an input state for each application; anything else is one for all.
        adapter.remembersPerApplication = root["languages"]?["memory_scope"]?.stringValue == "app"
        // privacy.collect_input is already false in the runtime JSON unless the experience
        // programme is on (Config::to_runtime_json writes the effective value).
        if case .bool(let collect)? = root["privacy"]?["collect_input"] {
            adapter.reportsInputTarget = collect
        }
        // laya.next_words answers a commit with next words; missing or not a boolean counts as off.
        // How much text before the caret is read is not decided here: the running engine says it
        // (ServiceHost.appSettings), which also knows the plugins and the translator.
        if case .bool(true)? = root["laya"]?["next_words"] { adapter.showsNextWords = true }
        if case .bool(true)? = root["voice"]?["text_in_box"] { adapter.voiceTextInBox = true }
        // The space between Chinese and English in 混输 is on unless it is switched off.
        adapter.mixedCaretBeforeWanted = true
        if case .bool(false)? = root["methods"]?["mixed"]?["space"] { adapter.mixedCaretBeforeWanted = false }
        // The engine picks; the shell must know how long such a key may be held (`InputAdapter.trackTap`).
        switch root["shortcuts"]?["select_second_third"]?.stringValue {
        case "shift": adapter.selectKeys = [VK.leftShift, VK.rightShift]
        case "ctrl": adapter.selectKeys = [VK.leftControl, VK.rightControl]
        default: break
        }
        if case .int(let milliseconds)? = root["shortcuts"]?["hold_ms"] {
            adapter.holdLimit = TimeInterval(milliseconds) / 1000
        }
        adapter.correctionShortcut = root["shortcuts"]?["correct"]?.stringValue.flatMap { KeyShortcut($0) }
        uiTable = uiTableName(setting: root["ui"]?["language"]?.stringValue ?? "auto",
                              system: Locale.preferredLanguages.first ?? "en-US")
    }
}

/// ime_ui_table (shared/include/cxxime/ui_language.h): the table of the setting, or of the system's
/// language for "auto"; English for a language without one.
func uiTableName(setting: String, system: String) -> String {
    let language = setting.hasPrefix("zh") || setting.hasPrefix("en") ? setting : system
    guard language == "zh" || language.hasPrefix("zh-") else { return "en-US" }
    let traditional = ["zh-TW", "zh-HK", "zh-MO", "zh-Hant"].contains { language.hasPrefix($0) }
    return traditional ? "zh-TW" : "zh-CN"
}

/// The "mixed.*" texts of data/ui.<table>.json; English when the file is missing or invalid.
func loadMixedTexts(dataDirectory: URL, table: String) -> CandidateMixedTexts {
    guard let data = try? Data(contentsOf: dataDirectory.appendingPathComponent("ui.\(table).json")),
          let root = JSONValue.parse(data) else {
        Log.error("the interface texts are missing or invalid")
        return CandidateMixedTexts()
    }
    return CandidateMixedTexts(lookup: { root[$0]?.stringValue })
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
