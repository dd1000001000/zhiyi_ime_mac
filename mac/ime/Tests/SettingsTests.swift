// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// App/Settings.swift (compiled into this suite with App/Log.swift, which it uses): the runtime JSON
// turned into AdapterSettings. The context is read with laya.enable (as the Windows text
// service: tsf/src/text_service_key.cpp), and next words are awaited with laya.enable and
// laya.next_words. A key that is missing or not a boolean counts as off.

import Foundation

@MainActor
func registerSettingsTests() {
    typealias T = TestKit

    func adapter(_ json: String) -> AdapterSettings {
        AppSettings(runtimeJSON: json, uiLanguageIsChinese: true).adapter
    }

    T.test("settings: laya.enable reads the context, laya.next_words shows next words") {
        let both = adapter(#"{"laya": {"enable": true, "next_words": true}}"#)
        T.expect(both.readsContext && both.showsNextWords)
        let noNext = adapter(#"{"laya": {"enable": true, "next_words": false}}"#)
        T.expect(noNext.readsContext && !noNext.showsNextWords)
        let off = adapter(#"{"laya": {"enable": false, "next_words": true}}"#)
        T.expect(!off.readsContext && !off.showsNextWords, "next words need the model")
    }

    T.test("settings: laya missing, or not booleans, is off") {
        for json in [#"{}"#, #"{"laya": {}}"#, #"{"laya": {"enable": 1, "next_words": true}}"#,
                     #"{"laya": {"enable": "true"}}"#, #"{"laya": true}"#,
                     #"{"laya": {"enable": true, "next_words": "yes"}}"#, "{not json"] {
            let parsed = adapter(json)
            T.expect(!parsed.showsNextWords, "\(json): no next words")
            if json.contains(#""enable": true"#) {
                T.expect(parsed.readsContext, "\(json): the model is on")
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
        let parsed = adapter(#"{"style": {"preedit_type": "preview"}, "privacy": {"collect_input": true}, "laya": {"enable": true}}"#)
        T.expectEqual(parsed.preeditType, "preview")
        T.expect(parsed.reportsInputTarget)
        T.expect(parsed.readsContext)
    }
}
