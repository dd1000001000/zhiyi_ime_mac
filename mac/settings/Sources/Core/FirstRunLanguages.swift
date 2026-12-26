// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The setup guide's languages and input methods (Windows 1.9.0: the installer's two pages, issue #62,
// installer_ui_language.cc set-languages and scripts/nsis/setup.nsh). On macOS the package does not
// ask: the guide does, once, while the user's file has no "languages".
//
//   preselection   the interface language is Traditional Chinese and Traditional's data is
//                  installed: Traditional (pinyin) + English, Traditional first; else Simplified
//                  (full pinyin, Wubi, shuangpin) + English. A language not ticked keeps its methods
//                  ticked (Simplified's three, Traditional's pinyin). The simple settings start as
//                  the user's settings have them (an upgrade from 1.8 keeps its old ones); fuzzy
//                  pinyin too: the region its pairs are, "off", or "custom" (pairs of no region, or
//                  full pinyin and shuangpin not alike), which keeps them as they are. "off" chosen
//                  turns it off.
//   auto_variant   Traditional's glyph forms by the Mac's region (TW: tw, HK and MO: hk), else by
//                  the first preferred language, else generic.
//   written        languages.order / cycle, each language's order and methods (also when it is not
//                  ticked), Traditional's input_style, auto_variant; the simple settings only for a
//                  ticked language and method; engine.input_style (the first ticked Simplified
//                  method), english.word_mode. `patch` is what the Windows helper's set-languages
//                  merges; the Mac writes the same choices with `applying`: over the methods as the
//                  engine reads the user's settings now (InputMethods(config:), the old flat keys
//                  included) and as the whole "languages" / "methods" / "shape_tables" blocks
//                  (ConfigModel.writeInput's way). A partial "methods" would end the engine's reading
//                  of the old flat keys (copy_from_flat) and lose an upgrading user's settings.
//
// Traditional's data not installed: Traditional is not offered, and a choice that still has it
// (made before the data was known) gets Simplified in its place, so a cycle the guide writes keeps a
// Chinese language.

import Foundation

struct FirstRunChoice: Equatable, Sendable {
    /// The languages ticked, ids of FirstRunLanguages.languageOrder.
    var languages: Set<String>
    var hans: Set<String>
    var en: Set<String>
    var hant: Set<String>
    /// Traditional first in the list (the interface is Traditional Chinese).
    var hantFirst = false
    var autoVariant = "generic"
    /// The simple settings, by id; the first of each list is the default.
    var hansScheme = FirstRunLanguages.shuangpinSchemes[0]
    var fuzzyRegion = FirstRunLanguages.fuzzyRegions[0]
    /// The user's settings have fuzzy pinyin of no region: "custom" (keep them) is offered.
    var fuzzyCustom = false
    var hantVariant = "generic"
    var hantPunct = "corner"
    var hantScheme = FirstRunLanguages.shuangpinSchemes[0]
    var zhuyinLayout = FirstRunLanguages.zhuyinLayouts[0]
    var jyutpingColloquial = false
    var enCorrection = true
    var enAutoSpace = true

    func ticked(_ language: String, _ method: String? = nil) -> Bool {
        guard languages.contains(language) else { return false }
        guard let method else { return true }
        switch language {
        case "zh_hans": return hans.contains(method)
        case "en": return en.contains(method)
        default: return hant.contains(method)
        }
    }
}

enum FirstRunLanguages {
    static let languageOrder = ["zh_hans", "en", "zh_hant"]
    static let hansMethods = ["full", "wubi", "shuangpin"]
    static let enMethods = ["words", "letters"]
    static let hantMethods = ["full", "shuangpin", "zhuyin", "jyutping"]
    static let shuangpinSchemes = ["xiaohe_shuangpin", "microsoft_shuangpin", "ziranma_shuangpin",
                                   "sogou_shuangpin", "shoudao_shuangpin", "abc_shuangpin"]
    static let fuzzyRegions = ["off", "southwest", "huguang", "east", "mintai", "guangdong"]
    /// The fuzzy choice that keeps the user's pairs as they are.
    static let fuzzyKept = "custom"
    static let variants = ["generic", "tw", "hk"]
    static let zhuyinLayouts = ["dachen", "eten", "eten26", "hsu", "ibm", "pinyin"]

    /// The guide asks only while the user's file has no languages (the configuration the window
    /// shows has "languages" only then): set in Settings or by an earlier guide, they stay.
    static func needed(document: JSONValue) -> Bool { document.value(at: ["languages"]) == nil }

    /// installer_ui_language.cc auto_variant_for, with the Mac's region and preferred languages.
    static func autoVariant(region: String?, preferredLanguages: [String]) -> String {
        switch region?.uppercased() {
        case "TW": return "tw"
        case "HK", "MO": return "hk"
        default: break
        }
        guard let first = preferredLanguages.first else { return "generic" }
        if first == "zh-TW" || first.hasPrefix("zh-Hant-TW") { return "tw" }
        for prefix in ["zh-HK", "zh-MO", "zh-Hant-HK", "zh-Hant-MO", "yue-Hant-HK", "yue-Hant-MO"] where first.hasPrefix(prefix) {
            return "hk"
        }
        return "generic"
    }

    /// The page as it opens (setup.nsh LoadLanguageDefaults): `interfaceLanguage` is the window's;
    /// `withHant`: Traditional's data is installed; `document`: the configuration the window shows,
    /// whose methods give the simple settings' first values.
    static func preselected(interfaceLanguage: String, autoVariant: String, withHant: Bool = true,
                            document: JSONValue? = nil) -> FirstRunChoice {
        let hantFirst = interfaceLanguage == "zh-TW" && withHant
        var choice = FirstRunChoice(languages: hantFirst ? ["zh_hant", "en"] : ["zh_hans", "en"],
                                    hans: Set(hansMethods), en: Set(enMethods), hant: ["full"], hantFirst: hantFirst)
        choice.autoVariant = variants.contains(autoVariant) ? autoVariant : "generic"
        choice.hantVariant = choice.autoVariant
        if let document {
            let m = InputMethods(config: document)
            func known(_ value: String?, _ list: [String], _ fallback: String) -> String {
                value.map { list.contains($0) ? $0 : fallback } ?? fallback
            }
            choice.hansScheme = known(m.hansPinyin["shuangpin"]?.shuangpinScheme, shuangpinSchemes, choice.hansScheme)
            choice.hantScheme = known(m.hantPinyin["shuangpin"]?.shuangpinScheme, shuangpinSchemes, choice.hantScheme)
            choice.zhuyinLayout = known(m.zhuyin.layout, zhuyinLayouts, choice.zhuyinLayout)
            choice.fuzzyRegion = fuzzyRegion(of: m)
            choice.fuzzyCustom = choice.fuzzyRegion == fuzzyKept
            choice.jyutpingColloquial = m.jyutping.colloquialFirst
            choice.enCorrection = m.wordsCorrection
            choice.enAutoSpace = m.wordsAutoSpace
        }
        return choice
    }

    /// Simplified's fuzzy pinyin as the guide shows it: "off" when full pinyin and shuangpin have it
    /// off (or on without pairs, as data/default.json has it), the region whose pairs both have,
    /// else "custom" (fuzzyKept).
    static func fuzzyRegion(of m: InputMethods) -> String {
        func region(_ method: String) -> String {
            guard let p = m.hansPinyin[method], fuzzyInEffect(p) else { return "off" }
            let groups = Set(p.fuzzyGroups)
            return fuzzyRegions.dropFirst().first { Set(fuzzyPairs($0) ?? []) == groups } ?? fuzzyKept
        }
        let full = region("full")
        return full == region("shuangpin") ? full : fuzzyKept
    }

    /// Fuzzy pinyin on with pairs to use (on without any does nothing).
    static func fuzzyInEffect(_ p: PinyinMethodSettings) -> Bool { p.fuzzyPinyin && !p.fuzzyGroups.isEmpty }

    /// The fuzzy choices the guide offers: "custom" only when the user's settings are so.
    static func fuzzyOptions(_ choice: FirstRunChoice) -> [String] {
        choice.fuzzyCustom || choice.fuzzyRegion == fuzzyKept ? fuzzyRegions + [fuzzyKept] : fuzzyRegions
    }

    /// The choice as it can be written: without Traditional's data, Traditional ticked becomes
    /// Simplified ticked (with Simplified's methods, all of them when none is ticked), so the guide
    /// never writes a cycle without a Chinese language because the data is missing.
    static func usable(_ choice: FirstRunChoice, withHant: Bool) -> FirstRunChoice {
        guard !withHant, choice.languages.contains("zh_hant") else { return choice }
        var usable = choice
        usable.languages.remove("zh_hant")
        usable.languages.insert("zh_hans")
        if usable.hans.isEmpty { usable.hans = Set(hansMethods) }
        usable.hantFirst = false
        return usable
    }

    /// Why the choice cannot be written: nothing ticked, or a ticked language without a method.
    static func incomplete(_ choice: FirstRunChoice, withHant: Bool) -> Bool {
        let choice = usable(choice, withHant: withHant)
        let shown = withHant ? languageOrder : ["zh_hans", "en"]
        let ticked = shown.filter { choice.languages.contains($0) }
        if ticked.isEmpty { return true }
        return ticked.contains { language in
            switch language {
            case "zh_hans": return choice.hans.isEmpty
            case "en": return choice.en.isEmpty
            default: return choice.hant.isEmpty
            }
        }
    }

    /// The patch the guide merges into the user's settings (set_languages_command). `withHant`:
    /// Traditional Chinese can be used (its data is installed); without it nothing of Traditional is
    /// written, as the Windows helper without its fourth argument. nil when incomplete.
    static func patch(_ choice: FirstRunChoice, withHant: Bool) -> JSONValue? {
        guard !incomplete(choice, withHant: withHant) else { return nil }
        let choice = usable(choice, withHant: withHant)
        func strings(_ items: [String]) -> JSONValue { .array(items.map(JSONValue.string)) }
        func inOrder(_ order: [String], _ ticked: Set<String>) -> [String] { order.filter(ticked.contains) }
        func list(_ order: [String], _ ticked: Set<String>) -> JSONValue {
            .object(["order": strings(order), "methods": strings(inOrder(order, ticked))])
        }
        let order = choice.hantFirst && withHant ? ["zh_hant", "en", "zh_hans"] : languageOrder
        var languages: [String: JSONValue] = [
            "order": strings(order),
            "cycle": strings(inOrder(order, choice.languages)),
            "zh_hans": list(hansMethods, choice.hans),
            "en": list(enMethods, choice.en),
        ]
        var out = JSONValue.object([:])
        if withHant {
            var hant = list(hantMethods, choice.hant)
            if let first = inOrder(hantMethods, choice.hant).first { hant = hant.setting(["input_style"], to: .string(first)) }
            hant = hant.setting(["auto_variant"], to: .string(choice.autoVariant))
            // The glyph forms only when they differ from what the region gives.
            if choice.ticked("zh_hant"), variants.contains(choice.hantVariant), choice.hantVariant != choice.autoVariant {
                hant = hant.setting(["variant"], to: .string(choice.hantVariant))
            }
            languages["zh_hant"] = hant
            if choice.ticked("zh_hant"), choice.hantPunct == "curly" {
                out = out.setting(Punctuation.path(.hant), to: curlyHantPunctuation)
            }
            if choice.ticked("zh_hant", "shuangpin"), choice.hantScheme != shuangpinSchemes[0], shuangpinSchemes.contains(choice.hantScheme) {
                out = out.setting(["methods", "zh_hant", "shuangpin", "shuangpin_scheme"], to: .string(choice.hantScheme))
            }
            if choice.ticked("zh_hant", "zhuyin"), choice.zhuyinLayout != zhuyinLayouts[0], zhuyinLayouts.contains(choice.zhuyinLayout) {
                out = out.setting(["methods", "zh_hant", "zhuyin", "layout"], to: .string(choice.zhuyinLayout))
            }
            if choice.ticked("zh_hant", "jyutping"), choice.jyutpingColloquial {
                out = out.setting(["methods", "zh_hant", "jyutping", "colloquial_first"], to: .bool(true))
            }
        }
        out = out.setting(["languages"], to: .object(languages))
        if choice.ticked("zh_hans", "shuangpin"), choice.hansScheme != shuangpinSchemes[0], shuangpinSchemes.contains(choice.hansScheme) {
            out = out.setting(["methods", "zh_hans", "shuangpin", "shuangpin_scheme"], to: .string(choice.hansScheme))
        }
        if let pairs = fuzzyPairs(choice.fuzzyRegion) {
            for method in ["full", "shuangpin"] where choice.ticked("zh_hans", method) {
                out = out.setting(["methods", "zh_hans", method, "fuzzy_pinyin"], to: .bool(true))
                out = out.setting(["methods", "zh_hans", method, "fuzzy_groups"], to: strings(pairs))
            }
        }
        if choice.ticked("en", "words") {
            if !choice.enCorrection { out = out.setting(["methods", "en", "words", "correction"], to: .bool(false)) }
            if !choice.enAutoSpace { out = out.setting(["methods", "en", "words", "auto_space"], to: .bool(false)) }
        }
        // Each language's method in use is a ticked one (only shuangpin ticked: shuangpin at once).
        if let first = inOrder(hansMethods, choice.hans).first { out = out.setting(["engine", "input_style"], to: .string(first)) }
        if !choice.en.isEmpty { out = out.setting(["english", "word_mode"], to: .bool(choice.en.contains("words"))) }
        return out
    }

    /// The configuration `document` (the input method's, as the window shows it) with the choice
    /// written in: the same choices as `patch`, made over the methods the engine reads from the
    /// document now and written whole (InputState.writing). nil when incomplete.
    static func applying(_ choice: FirstRunChoice, withHant: Bool, to document: JSONValue) -> JSONValue? {
        guard !incomplete(choice, withHant: withHant) else { return nil }
        let choice = usable(choice, withHant: withHant)
        func inOrder(_ order: [String], _ ticked: Set<String>) -> [String] { order.filter(ticked.contains) }
        let before = InputState(document: document)
        var state = before
        var m = state.methods
        m.inUserFile = true
        let order = choice.hantFirst && withHant ? ["zh_hant", "en", "zh_hans"] : languageOrder
        // 混输 is not the guide's: it stays last, and ticked when it was.
        let mixed: [InputLanguage] = InputRules.mixedTicked(m) ? [.mixed] : []
        m.languageOrder = order.compactMap(InputLanguage.init(rawValue:)) + [.mixed]
        m.languageCycle = inOrder(order, choice.languages).compactMap(InputLanguage.init(rawValue:)) + mixed
        // A language's list: the guide's methods in its order and ticked as chosen, then the others
        // as they are (normalize_list appends a known method the list lacks, after the given ones).
        func setList(_ language: InputLanguage, _ guide: [String], _ ticked: Set<String>) {
            var list = m.list(language)
            let others = list.order.filter { !guide.contains($0) }
            list.order = guide + others
            list.methods = inOrder(guide, ticked) + others.filter(list.methods.contains)
            m.setList(language, list)
        }
        setList(.hans, hansMethods, choice.hans)
        setList(.english, enMethods, choice.en)
        if withHant {
            setList(.hant, hantMethods, choice.hant)
            if let first = inOrder(hantMethods, choice.hant).first { m.hantInputStyle = first }
            m.hantAutoVariant = choice.autoVariant
            if choice.ticked("zh_hant"), variants.contains(choice.hantVariant), choice.hantVariant != choice.autoVariant {
                m.hantVariant = choice.hantVariant
            }
            if choice.ticked("zh_hant", "shuangpin"), shuangpinSchemes.contains(choice.hantScheme) {
                m.hantPinyin["shuangpin", default: PinyinMethodSettings()].shuangpinScheme = choice.hantScheme
            }
            if choice.ticked("zh_hant", "zhuyin"), zhuyinLayouts.contains(choice.zhuyinLayout) { m.zhuyin.layout = choice.zhuyinLayout }
            if choice.ticked("zh_hant", "jyutping") { m.jyutping.colloquialFirst = choice.jyutpingColloquial }
        }
        if choice.ticked("zh_hans", "shuangpin"), shuangpinSchemes.contains(choice.hansScheme) {
            m.hansPinyin["shuangpin", default: PinyinMethodSettings()].shuangpinScheme = choice.hansScheme
        }
        if let pairs = fuzzyPairs(choice.fuzzyRegion) {
            for method in ["full", "shuangpin"] where choice.ticked("zh_hans", method) {
                m.hansPinyin[method, default: PinyinMethodSettings()].fuzzyPinyin = true
                m.hansPinyin[method, default: PinyinMethodSettings()].fuzzyGroups = InputMethods.fuzzyGroups(.array(pairs.map(JSONValue.string)))
            }
        } else if choice.fuzzyRegion == "off" {
            // "Off" shown is off in effect: an upgrading user's fuzzy pinyin is turned off (the
            // pairs stay for the Fuzzy page; on without pairs, the defaults, is left as it is).
            // "custom" keeps it as it is.
            for method in ["full", "shuangpin"] where choice.ticked("zh_hans", method) {
                if let p = m.hansPinyin[method], fuzzyInEffect(p) { m.hansPinyin[method]?.fuzzyPinyin = false }
            }
        }
        if choice.ticked("en", "words") {
            m.wordsCorrection = choice.enCorrection
            m.wordsAutoSpace = choice.enAutoSpace
        }
        state.methods = m
        // Each language's method in use is a ticked one (only shuangpin ticked: shuangpin at once).
        if let first = inOrder(hansMethods, choice.hans).first { state.hansStyle = first }
        if !choice.en.isEmpty { state.wordMode = choice.en.contains("words") }
        var next = state.writing(to: document, comparedWith: before)
        if withHant, choice.ticked("zh_hant"), choice.hantPunct == "curly" {
            next = next.setting(Punctuation.path(.hant), to: curlyHantPunctuation)
        }
        return next
    }

    /// fuzzy_region_pairs, in the installer's order (FuzzyRules has the same pairs in the schema's
    /// order); nil for "off" or an unknown region.
    static func fuzzyPairs(_ region: String) -> [String]? {
        let retroflex = ["z_zh", "c_ch", "s_sh"], nasal = ["en_eng", "in_ing"]
        switch region {
        case "southwest": return retroflex + ["n_l", "f_h"] + nasal
        case "huguang": return ["n_l", "f_h"] + nasal
        case "east": return retroflex + ["an_ang"] + nasal
        case "mintai": return retroflex + ["f_h"] + nasal
        case "guangdong": return retroflex + ["n_l"] + nasal
        default: return nil
        }
    }

    /// Traditional's "curly" preset (engine apply_hant_punctuation_preset): Simplified's values of
    /// " ' [ ] { } over Traditional's 「」『』, half width and full width.
    static let curlyHantPunctuation: JSONValue = .array([
        .object(["key": .string("\""), "half": .array([.string("\u{201C}"), .string("\u{201D}")]), "full": .string("\u{FF02}")]),
        .object(["key": .string("'"), "half": .array([.string("\u{2018}"), .string("\u{2019}")]), "full": .string("\u{FF07}")]),
        .object(["key": .string("["), "half": .string("\u{3010}"), "full": .string("\u{FF3B}")]),
        .object(["key": .string("]"), "half": .string("\u{3011}"), "full": .string("\u{FF3D}")]),
        .object(["key": .string("{"), "half": .string("{"), "full": .string("\u{FF5B}")]),
        .object(["key": .string("}"), "half": .string("}"), "full": .string("\u{FF5D}")]),
    ])
}
