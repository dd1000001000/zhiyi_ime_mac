// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// App/Settings.swift (compiled into this suite with App/Log.swift, which it uses): the runtime JSON
// turned into AdapterSettings. The context is read with any of the three switches (issue #95:
// laya.rank, laya.compose, laya.next_words; context_budget.h, as the Windows text service:
// tsf/src/text_service_key.cpp), and next words are awaited with laya.next_words alone. A key
// that is missing or not a boolean counts as off; the old laya.enable is not read here (the engine
// migrates it and writes the new keys into the runtime JSON).

import Foundation

@MainActor
func registerSettingsTests() {
    typealias T = TestKit

    func adapter(_ json: String) -> AdapterSettings {
        AppSettings(runtimeJSON: json, uiLanguageIsChinese: true).adapter
    }

    T.test("settings: each laya switch reads the context, laya.next_words alone shows next words") {
        let all = adapter(#"{"laya": {"rank": true, "compose": true, "next_words": true}}"#)
        T.expect(all.readsContext && all.showsNextWords)
        let noNext = adapter(#"{"laya": {"rank": true, "compose": true, "next_words": false}}"#)
        T.expect(noNext.readsContext && !noNext.showsNextWords)
        let rank = adapter(#"{"laya": {"rank": true, "compose": false, "next_words": false}}"#)
        T.expect(rank.readsContext && !rank.showsNextWords)
        let compose = adapter(#"{"laya": {"rank": false, "compose": true, "next_words": false}}"#)
        T.expect(compose.readsContext && !compose.showsNextWords)
        let onlyNext = adapter(#"{"laya": {"rank": false, "compose": false, "next_words": true}}"#)
        T.expect(onlyNext.readsContext && onlyNext.showsNextWords, "next words do not need the other two")
        let off = adapter(#"{"laya": {"rank": false, "compose": false, "next_words": false}}"#)
        T.expect(!off.readsContext && !off.showsNextWords)
    }

    T.test("settings: laya missing, or not booleans, is off") {
        for json in [#"{}"#, #"{"laya": {}}"#, #"{"laya": {"rank": 1, "next_words": 0}}"#,
                     #"{"laya": {"compose": "true"}}"#, #"{"laya": true}"#,
                     #"{"laya": {"rank": true, "next_words": "yes"}}"#,
                     #"{"laya": {"enable": true}}"#, "{not json"] {
            let parsed = adapter(json)
            T.expect(!parsed.showsNextWords, "\(json): no next words")
            if json.contains(#""rank": true"#) {
                T.expect(parsed.readsContext, "\(json): word choice is on")
            } else {
                T.expect(!parsed.readsContext, "\(json): no context")
            }
        }
    }

    T.test("settings: the colour schemes and the follow and skin flags of the runtime JSON") {
        let json = #"{"theme": "moon_light", "theme_follow_system": true, "skin_applied": true, "# +
            #""resolved_color_schemes": {"moon_light": {"back_color": 66051, "text_color": 0}}}"#
        let parsed = AppSettings(runtimeJSON: json, uiLanguageIsChinese: false)
        T.expect(parsed.style.followSystem && parsed.style.skinApplied && !parsed.style.skinGlass)
        T.expectEqual(parsed.colorSchemes.order, ["moon_light"])
        T.expectEqual(parsed.colorSchemes.schemes["moon_light"]?.backColor, 66051)
        // The skin's colours are the ones drawn, not those of themes.json under the same name.
        let file = ThemeCatalog(json: JSONValue.parse(#"{"preset_color_schemes": {"moon_light": {"back_color": 255}}}"#)!)!
        let theme = Theme(style: parsed.style, catalog: file.overlaid(with: parsed.colorSchemes), systemIsDark: true)
        T.expectEqual(theme.background, RGBColor(bgr: 66051))
        for none in [#"{}"#, #"{"resolved_color_schemes": {}}"#, #"{"resolved_color_schemes": 3}"#, "{not json"] {
            T.expect(AppSettings(runtimeJSON: none, uiLanguageIsChinese: false).colorSchemes.isEmpty, none)
        }
    }

    T.test("settings: Chinese interface text in Traditional characters for zh-TW (ime_ui_table)") {
        func traditional(_ json: String, chinese: Bool = true, system: String) -> Bool {
            AppSettings(runtimeJSON: json, uiLanguageIsChinese: chinese, systemLocale: system).adapter.uiLanguageIsTraditional
        }
        T.expect(traditional(#"{"ui": {"language": "zh-TW"}}"#, system: "en-US"))
        T.expect(!traditional(#"{"ui": {"language": "zh-CN"}}"#, system: "zh-Hant-TW"))
        T.expect(!traditional(#"{"ui": {"language": "en-US"}}"#, chinese: false, system: "zh-Hant-TW"))
        for system in ["zh-Hant-TW", "zh-Hant-HK", "zh-TW", "zh-HK", "zh-MO", "zh-Hant"] {
            T.expect(traditional(#"{"ui": {"language": "auto"}}"#, system: system), system)
            T.expect(traditional(#"{}"#, system: system), "no ui.language: \(system)")
            T.expect(traditional("{not json", system: system), "not parsed: \(system)")
        }
        for system in ["zh-Hans-CN", "zh-CN", "zh-SG", "zh"] {
            T.expect(!traditional(#"{"ui": {"language": "auto"}}"#, system: system), system)
        }
        // Not Chinese at all: never Traditional.
        T.expect(!traditional(#"{"ui": {"language": "auto"}}"#, chinese: false, system: "zh-Hant-TW"))
    }

    T.test("settings: style.pinyin_in_candidates, off by default and when not a boolean") {
        T.expect(adapter(#"{"style": {"pinyin_in_candidates": true}}"#).pinyinInCandidates)
        for json in [#"{}"#, #"{"style": {"pinyin_in_candidates": false}}"#,
                     #"{"style": {"pinyin_in_candidates": 1}}"#, #"{"style": {"pinyin_in_candidates": "true"}}"#] {
            T.expect(!adapter(json).pinyinInCandidates, json)
        }
    }

    T.test("settings: auto pair and the space before English words come from the bridge, not the JSON") {
        // ZYBService.autoPairWanted / caretBeforeWanted decide (ServiceHost.appSettings); the JSON
        // alone sets neither.
        let parsed = adapter(#"{"punctuation": {"auto_pair": true}, "engine": {"auto_space": true}, "learning": {"space_languages": ["en"]}}"#)
        T.expect(!parsed.autoPairWanted && !parsed.caretBeforeWanted)
    }

    T.test("settings: the other adapter settings are read as before") {
        let parsed = adapter(#"{"style": {"preedit_type": "preview"}, "privacy": {"collect_input": true}, "laya": {"rank": true}}"#)
        T.expectEqual(parsed.preeditType, "preview")
        T.expect(parsed.reportsInputTarget)
        T.expect(parsed.readsContext)
    }
}
