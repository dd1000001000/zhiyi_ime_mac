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
    TestKit.test("settings: voice.text_in_box is off unless it is true") {
        for (json, on) in [(#"{"voice":{"text_in_box":true}}"#, true), (#"{"voice":{"text_in_box":false}}"#, false),
                           (#"{"voice":{"text_in_box":"yes"}}"#, false), (#"{"voice":{}}"#, false)] {
            TestKit.expectEqual(AppSettings(runtimeJSON: json, uiLanguageIsChinese: true).adapter.voiceTextInBox, on, json)
        }
    }

    typealias T = TestKit

    func adapter(_ json: String) -> AdapterSettings {
        AppSettings(runtimeJSON: json, uiLanguageIsChinese: true).adapter
    }

    T.test("settings: the language notice is off and 800 ms unless set, 100 to 10000 ms") {
        for (json, on, time) in [
            (#"{}"#, false, 0.8), (#"{"style":{"language_notice":true}}"#, true, 0.8),
            (#"{"style":{"language_notice":1,"language_notice_ms":"900"}}"#, false, 0.8),
            (#"{"style":{"language_notice":true,"language_notice_ms":1500}}"#, true, 1.5),
            (#"{"style":{"language_notice_ms":5}}"#, false, 0.1), (#"{"style":{"language_notice_ms":99999}}"#, false, 10),
        ] as [(String, Bool, TimeInterval)] {
            T.expectEqual(adapter(json).languageNotice, on, json)
            T.expectEqual(adapter(json).languageNoticeTime, time, json)
        }
    }

    T.test("settings: the keys that pick the second and third candidate, and shortcuts.hold_ms") {
        for (json, keys, limit) in [
            (#"{"shortcuts":{"select_second_third":"shift","hold_ms":1500}}"#, [VK.leftShift, VK.rightShift], 1.5),
            (#"{"shortcuts":{"select_second_third":"ctrl"}}"#, [VK.leftControl, VK.rightControl], 0.4),
            (#"{"shortcuts":{"select_second_third":"semicolon_quote","hold_ms":100}}"#, [], 0.1),
            (#"{"shortcuts":{"select_second_third":"","hold_ms":"1500"}}"#, [], 0.4),
            (#"{}"#, [], 0.4),
        ] as [(String, [UInt32], TimeInterval)] {
            T.expectEqual(adapter(json).selectKeys, keys, json)
            T.expectEqual(adapter(json).holdLimit, limit, json)
        }
    }

    T.test("settings: laya.next_words alone shows next words; no switch decides here how much text is read") {
        let all = adapter(#"{"laya": {"rank": true, "compose": true, "next_words": true}}"#)
        T.expect(all.showsNextWords)
        let noNext = adapter(#"{"laya": {"rank": true, "compose": true, "next_words": false}}"#)
        T.expect(!noNext.showsNextWords)
        let rank = adapter(#"{"laya": {"rank": true, "compose": false, "next_words": false}}"#)
        T.expect(!rank.showsNextWords)
        let compose = adapter(#"{"laya": {"rank": false, "compose": true, "next_words": false}}"#)
        T.expect(!compose.showsNextWords)
        let onlyNext = adapter(#"{"laya": {"rank": false, "compose": false, "next_words": true}}"#)
        T.expect(onlyNext.showsNextWords, "next words do not need the other two")
        let off = adapter(#"{"laya": {"rank": false, "compose": false, "next_words": false}}"#)
        T.expect(!off.showsNextWords)
        // ZYBService.contextReadUnits says it (ServiceHost.appSettings).
        for parsed in [all, noNext, rank, compose, onlyNext, off] { T.expectEqual(parsed.contextReadUnits, 0) }
    }

    T.test("settings: laya missing, or not booleans, is off") {
        for json in [#"{}"#, #"{"laya": {}}"#, #"{"laya": {"rank": 1, "next_words": 0}}"#,
                     #"{"laya": {"compose": "true"}}"#, #"{"laya": true}"#,
                     #"{"laya": {"rank": true, "next_words": "yes"}}"#,
                     #"{"laya": {"enable": true}}"#, "{not json"] {
            let parsed = adapter(json)
            T.expect(!parsed.showsNextWords, "\(json): no next words")
            T.expectEqual(parsed.contextReadUnits, 0, "\(json): no text read")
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
        let parsed = adapter(#"{"style": {"preedit_type": "preview"}, "privacy": {"collect_input": true}, "laya": {"rank": true}}"#)
        T.expectEqual(parsed.preeditType, "preview")
        T.expect(parsed.reportsInputTarget)
    }
}
