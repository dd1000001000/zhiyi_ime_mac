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

    T.test("settings: the other adapter settings are read as before") {
        let parsed = adapter(#"{"style": {"preedit_type": "preview"}, "privacy": {"collect_input": true}, "laya": {"enable": true}}"#)
        T.expectEqual(parsed.preeditType, "preview")
        T.expect(parsed.reportsInputTarget)
        T.expect(parsed.readsContext)
    }
}
