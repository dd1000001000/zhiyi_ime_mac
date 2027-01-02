// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Issue #62: the languages the switch key cycles through and each input method's own settings, as
// the configuration holds them (engine/include/cxxime/input_methods.h, a port of its
// InputMethodsConfig and of load_input_methods / write_input_methods / normalize_languages):
//
//   "languages": {"order", "cycle", "memory_scope", "zh_hans": {"order", "methods"}, "en": {...},
//                 "zh_hant": {"order", "methods", "input_style", "variant", "auto_variant"},
//                 "mixed": {"input_style"}}
//   "methods":   {"zh_hans": {"full", "shuangpin", "wubi", "table:<id>"}, "en": {"words"},
//                 "zh_hant": {"full", "shuangpin", "zhuyin", "jyutping", "wubi", "table:<id>"},
//                 "mixed": {"hans", "hant", "en", "space", "expand_on_down"}}
//   "shape_tables": [...]
//
// The window reads the input method's effective configuration. It has "languages" and "methods"
// only once the user's file has one of them (InputMethodsConfig::in_user_file); before that every
// method is made from the old flat keys (engine.fuzzy_pinyin, advanced.aux_code*, ...), as
// copy_from_flat does, and Traditional's methods are copies of Simplified's.
//
// The merge-patch trap: once the user's file has "methods", the engine stops reading the flat keys
// and every method the file lacks falls back to the struct defaults (fuzzy pinyin off where the
// package has it on). So the window never sends a part of these sections: InputMethods.completing
// adds the whole of "languages", "methods" and "shape_tables" to any patch that touches one of them.
// Tests/InputOracleTests.swift compares all of this with the C++ (Tests/interop/input_oracle.cc).

import Foundation

/// The language ids of the files.
enum InputLanguage: String, CaseIterable, Sendable {
    case hans = "zh_hans"
    case english = "en"
    case hant = "zh_hant"
    /// 混输, the advanced model's: Chinese of the ticked scripts and English in one input. Its tick is
    /// the switch on its own page (Core/AdvancedLogic.swift); it is not in the switch key's round but has
    /// a key of its own (SwitchSlot.mixed, Windows 1.9.6).
    case mixed

    var id: String { rawValue }

    /// The languages that have methods and a row on the Languages & input page.
    static let withMethods: [InputLanguage] = [.hans, .english, .hant]
}

/// A pinyin method's settings (full pinyin and shuangpin of both Chinese languages).
struct PinyinMethodSettings: Equatable, Sendable {
    var fuzzyPinyin = false
    /// The pairs' names, in the engine's order (ConfigSchema.fuzzyGroups).
    var fuzzyGroups: [String] = []
    var auxCode = false
    var auxCodeScheme = "components"
    var auxCodeKey = "`"
    var auxCodeMatch = "last"
    var auxCodeShow = false
    /// Issue #93 (Windows 1.9.1), shuangpin only: one more letter after the code is an aux code
    /// without the lead key; `auxGatherKey` ("/", "`" or ",", never the lead key) after two of them.
    var auxDirect = false
    var auxGatherKey = "/"
    /// Issue #96, shuangpin only: that letter also after a syllable inside the sentence.
    var auxDirectSentence = false
    /// Issue #116: the best word of a letter inside the sentence comes first.
    var auxDirectFirst = false
    var mixedInChinese = true
    var mixedInSentence = false
    var mixedSpace = true
    var shuangpinScheme = "xiaohe_shuangpin"
    /// PR #88: Shift+letter with nothing typed starts English ("english") or types the capital.
    var shiftLetter = "english"
    /// Issue #96: Tab goes to the next candidate ("cycle") or fixes the highlighted one ("lock").
    var tabKey = "cycle"
}

/// Traditional's zhuyin (注音).
struct ZhuyinMethodSettings: Equatable, Sendable {
    var layout = "dachen"
    var mode = "sentence"
    var tone = "optional"
    var initialsOnly = true
    var selectFrom = "before"
    var space = "select"
    var esc = "clear"
    var tabBreak = false

    static let layouts = ["dachen", "eten", "eten26", "hsu", "ibm", "pinyin"]
}

/// Traditional's jyutping (粵拼).
struct JyutpingMethodSettings: Equatable, Sendable {
    static let allLazyPairs = ["n_l", "ng_zero", "gw_g", "kw_k", "ng_n", "k_t", "ng_m"]

    var initialsOnly = true
    var lazy = true
    var lazyPairs = JyutpingMethodSettings.allLazyPairs
    var colloquialFirst = false
    var shiftLetter = "english"
    var tabKey = "cycle"
}

/// A shape-code table's settings (Wubi 86 or an imported table, issue #76). The table panel is the
/// tables' work; this file only keeps the values whole when another method is edited.
struct TableMethodOptions: Equatable, Sendable {
    var name = ""
    var maxCodeLen = 4
    var autoCommitUnique = true
    var commitOnOverflow = true
    var commitBeforeEmptyCode = false
    var emptyCode = "hint"
    var selectKeys = "digits"
    var selectKeysCustom = ""
    var shortCodeFirst = true
    var words = "words"
    var codeHint = false
    var pinyinLookup = true
    var pinyinLookupKey = "`"
    var mixPinyin = false
    /// Simplified Wubi 86 only (Windows 1.9.6): codes typed on and on make a sentence. No other table
    /// ever has it.
    var sentenceInput = false
}

/// 混输's own settings (methods.mixed).
struct MixedMethodSettings: Equatable, Sendable {
    /// How Simplified and Traditional are typed in it.
    var hans = "full"
    var hant = "zhuyin"
    var english = true
    /// A space between Chinese and English.
    var space = true
    /// The down key opens all candidates in the horizontal layout.
    var expandOnDown = true

    static let hansMethods = ["full", "shuangpin"]
    static let hantMethods = ["full", "zhuyin", "jyutping"]
}

/// A language's methods: the list order (all of them) and the ticked ones, in that order.
struct LanguageMethodList: Equatable, Sendable {
    var order: [String]
    var methods: [String]
}

struct InputMethods: Equatable, Sendable {
    static let hansBuiltin = ["full", "wubi", "shuangpin"]
    static let englishBuiltin = ["words", "letters"]
    static let hantBuiltin = ["full", "shuangpin", "zhuyin", "jyutping", "wubi",
                              "table:cangjie5", "table:cangjie3", "table:quick3", "table:array30"]
    static let builtinTableIDs = ["cangjie5", "cangjie3", "quick3", "array30"]

    var languageOrder: [InputLanguage] = [.hans, .english, .hant, .mixed]
    var languageCycle: [InputLanguage] = [.hans, .english]
    /// "app" (Windows 1.9.6): each application has its own input state; "global": one for all.
    var memoryScope = "global"
    var hans = LanguageMethodList(order: hansBuiltin, methods: hansBuiltin)
    var english = LanguageMethodList(order: englishBuiltin, methods: englishBuiltin)
    var hant = LanguageMethodList(order: hantBuiltin, methods: ["full"])
    var hantInputStyle = "full"
    var hantVariant = "auto"
    var hantAutoVariant = "generic"
    /// languages.mixed.input_style: the language typed first in 混输 (the input method's own).
    var mixedInputStyle = "zh_hans"
    var mixed = MixedMethodSettings()
    var hansPinyin: [String: PinyinMethodSettings] = ["full": PinyinMethodSettings(), "shuangpin": PinyinMethodSettings()]
    var hantPinyin: [String: PinyinMethodSettings] = ["full": PinyinMethodSettings(), "shuangpin": PinyinMethodSettings()]
    var zhuyin = ZhuyinMethodSettings()
    var jyutping = JyutpingMethodSettings()
    var hansWubi = TableMethodOptions()
    var hansTables: [String: TableMethodOptions] = [:]
    var hantTables: [String: TableMethodOptions] = ["wubi": TableMethodOptions()]
    /// "shape_tables" as the configuration has it (the tables' own work keeps it as it is).
    var shapeTables: [JSONValue] = []
    var wordsCorrection = true
    var wordsAutoSpace = true
    /// The configuration has "languages" / "methods" (the user's file has them).
    var inUserFile = false

    // MARK: Ids

    static func isTableMethod(_ method: String) -> Bool { method == "wubi" || !tableID(of: method).isEmpty }

    /// "table:<id>" -> "<id>"; "" for any other method.
    static func tableID(of method: String) -> String {
        method.hasPrefix("table:") && method.count > 6 ? String(method.dropFirst(6)) : ""
    }

    /// An id an imported table can have (input_methods.cc valid_table_id).
    static func validTableID(_ id: String) -> Bool {
        guard !id.isEmpty, id.utf8.count <= 64, !builtinTableIDs.contains(id) else { return false }
        return id.utf8.allSatisfy { ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 95 }
    }

    static func builtin(_ language: InputLanguage) -> [String] {
        switch language {
        case .hans: return hansBuiltin
        case .english: return englishBuiltin
        case .hant: return hantBuiltin
        case .mixed: return []
        }
    }

    func list(_ language: InputLanguage) -> LanguageMethodList {
        switch language {
        case .hans: return hans
        case .english: return english
        case .hant: return hant
        case .mixed: return LanguageMethodList(order: [], methods: [])
        }
    }

    mutating func setList(_ language: InputLanguage, _ list: LanguageMethodList) {
        switch language {
        case .hans: hans = list
        case .english: english = list
        case .hant: hant = list
        case .mixed: break
        }
    }

    /// The imported tables of a language ("table:<id>"), in "shape_tables" order.
    func importedTables(_ language: InputLanguage) -> [String] {
        shapeTables.compactMap { item in
            guard item.value(at: ["lang"])?.stringValue == language.id, let id = item.value(at: ["id"])?.stringValue,
                  !id.isEmpty else { return nil }
            return "table:" + id
        }
    }

    /// The methods a language knows: its built-in ones, then its imported tables.
    func knownMethods(_ language: InputLanguage) -> [String] {
        language == .english ? Self.englishBuiltin : Self.builtin(language) + importedTables(language)
    }

    // MARK: Reading

    /// The methods of `config`, the input method's effective configuration: read from "languages"
    /// and "methods" when it has them, else made from the old flat keys (copy_from_flat).
    init(config: JSONValue) {
        let languages = config.value(at: ["languages"])?.objectValue
        let methods = config.value(at: ["methods"])?.objectValue
        let shapes = config.value(at: ["shape_tables"])?.arrayValue
        if let shapes { shapeTables = shapes.filter { Self.readShapeTable($0) != nil } }
        if let languages {
            Self.readLanguages(languages["order"], into: &languageOrder)
            Self.readLanguages(languages["cycle"], into: &languageCycle)
            if let scope = languages["memory_scope"] { memoryScope = scope == .string("app") ? "app" : "global" }
            Self.readList(languages["zh_hans"], into: &hans)
            Self.readList(languages["en"], into: &english)
            Self.readList(languages["zh_hant"], into: &hant)
            if let hantObject = languages["zh_hant"]?.objectValue {
                Self.read(hantObject["input_style"], into: &hantInputStyle)
                Self.read(hantObject["variant"], into: &hantVariant)
                Self.read(hantObject["auto_variant"], into: &hantAutoVariant)
            }
            Self.read(languages["mixed"]?.value(at: ["input_style"]), into: &mixedInputStyle)
        }
        copyFromFlat(config)
        if let methods {
            if let hansObject = methods["zh_hans"]?.objectValue {
                Self.readPinyinMethods(hansObject, into: &hansPinyin)
                if let wubi = hansObject["wubi"]?.objectValue {
                    Self.readTable(wubi, into: &hansWubi)
                    Self.read(wubi["sentence_input"], into: &hansWubi.sentenceInput)
                }
                Self.readTableMethods(hansObject, into: &hansTables, withWubi: false)
            }
            if let words = methods["en"]?.value(at: ["words"])?.objectValue {
                Self.read(words["correction"], into: &wordsCorrection)
                Self.read(words["auto_space"], into: &wordsAutoSpace)
            }
            if let object = methods["mixed"]?.objectValue {
                Self.read(object["hans"], into: &mixed.hans)
                Self.read(object["hant"], into: &mixed.hant)
                Self.read(object["en"], into: &mixed.english)
                Self.read(object["space"], into: &mixed.space)
                Self.read(object["expand_on_down"], into: &mixed.expandOnDown)
            }
        }
        if let hantObject = methods?["zh_hant"]?.objectValue {
            Self.readPinyinMethods(hantObject, into: &hantPinyin)
            if let zhuyinObject = hantObject["zhuyin"]?.objectValue { Self.readZhuyin(zhuyinObject, into: &zhuyin) }
            if let jyutpingObject = hantObject["jyutping"]?.objectValue { Self.readJyutping(jyutpingObject, into: &jyutping) }
            Self.readTableMethods(hantObject, into: &hantTables, withWubi: true)
        } else {
            hantPinyin = hansPinyin
            hantTables["wubi"] = hansWubi
            hantTables["wubi"]?.sentenceInput = false
        }
        inUserFile = languages != nil || methods != nil || shapes != nil
        normalize()
    }

    /// The migration (input_methods.cc copy_from_flat): every method from the flat keys.
    private mutating func copyFromFlat(_ config: JSONValue) {
        func bool(_ dotted: String, _ fallback: Bool) -> Bool { config.value(at: ConfigKey(dotted).path)?.boolValue ?? fallback }
        func string(_ dotted: String, _ fallback: String) -> String {
            config.value(at: ConfigKey(dotted).path)?.stringValue ?? fallback
        }
        let defaults = PinyinMethodSettings()
        var p = PinyinMethodSettings()
        p.fuzzyPinyin = bool("engine.fuzzy_pinyin", defaults.fuzzyPinyin)
        p.fuzzyGroups = Self.fuzzyGroups(config.value(at: ["engine", "fuzzy_groups"]))
        p.auxCode = bool("advanced.aux_code", defaults.auxCode)
        p.auxCodeScheme = string("advanced.aux_code_scheme", defaults.auxCodeScheme)
        p.auxCodeKey = string("advanced.aux_code_key", defaults.auxCodeKey)
        p.auxCodeMatch = string("advanced.aux_code_match", defaults.auxCodeMatch)
        p.auxCodeShow = bool("advanced.aux_code_show", defaults.auxCodeShow)
        p.auxDirect = bool("advanced.aux_direct", defaults.auxDirect)
        p.auxGatherKey = string("advanced.aux_gather_key", defaults.auxGatherKey)
        p.auxDirectSentence = bool("advanced.aux_direct_sentence", defaults.auxDirectSentence)
        p.auxDirectFirst = bool("advanced.aux_direct_first", defaults.auxDirectFirst)
        // config.cc reads them so (normalize_aux_gather_key after the lead key's own check).
        var lead = p.auxCodeKey
        Self.keep(&lead, oneOf: ["`", "/"])
        Self.normalizeAuxGatherKey(lead: lead, &p.auxGatherKey)
        p.mixedInChinese = bool("english.mixed_in_chinese", defaults.mixedInChinese)
        p.mixedInSentence = bool("english.mixed_in_sentence", defaults.mixedInSentence)
        // engine.auto_space did both before 1.9.
        p.mixedSpace = bool("engine.auto_space", defaults.mixedSpace)
        p.shuangpinScheme = string("engine.shuangpin_scheme", defaults.shuangpinScheme)
        hansPinyin["full"] = p
        hansPinyin["shuangpin"] = p
        var wubi = TableMethodOptions()
        wubi.autoCommitUnique = bool("engine.wubi_auto_commit", true)
        wubi.commitOnOverflow = bool("engine.wubi_commit_first_on_fifth_key", true)
        wubi.emptyCode = bool("engine.wubi_restart_on_fifth_after_miss", true) ? "hint" : "keep"
        wubi.codeHint = bool("engine.wubi_code_hint", false)
        wubi.pinyinLookup = bool("engine.wubi_pinyin_lookup", true)
        hansWubi = wubi
        wordsCorrection = bool("english.correction", true)
        wordsAutoSpace = bool("engine.auto_space", true)
    }

    private static func read(_ value: JSONValue?, into target: inout Bool) {
        if let flag = value?.boolValue { target = flag }
    }

    private static func read(_ value: JSONValue?, into target: inout String) {
        if let text = value?.stringValue { target = text }
    }

    private static func read(_ value: JSONValue?, into target: inout [String]) {
        guard let items = value?.arrayValue else { return }
        target = items.compactMap(\.stringValue)
    }

    private static func readLanguages(_ value: JSONValue?, into target: inout [InputLanguage]) {
        guard let items = value?.arrayValue else { return }
        target = items.compactMap { $0.stringValue.flatMap(InputLanguage.init(rawValue:)) }
    }

    private static func readList(_ value: JSONValue?, into list: inout LanguageMethodList) {
        guard let object = value?.objectValue else { return }
        read(object["order"], into: &list.order)
        read(object["methods"], into: &list.methods)
    }

    /// Fuzzy pair names in the engine's order; unknown ones are skipped (fuzzy_groups_of).
    static func fuzzyGroups(_ value: JSONValue?) -> [String] {
        let names = Set((value?.arrayValue ?? []).compactMap(\.stringValue))
        return ConfigSchema.fuzzyGroups.filter(names.contains)
    }

    private static func keep(_ value: inout String, oneOf allowed: [String]) {
        if !allowed.contains(value) { value = allowed[0] }
    }

    private static func readPinyin(_ j: [String: JSONValue], into p: inout PinyinMethodSettings) {
        read(j["fuzzy_pinyin"], into: &p.fuzzyPinyin)
        if j["fuzzy_groups"]?.arrayValue != nil { p.fuzzyGroups = fuzzyGroups(j["fuzzy_groups"]) }
        read(j["aux_code"], into: &p.auxCode)
        read(j["aux_code_scheme"], into: &p.auxCodeScheme)
        read(j["aux_code_key"], into: &p.auxCodeKey)
        read(j["aux_code_match"], into: &p.auxCodeMatch)
        read(j["aux_code_show"], into: &p.auxCodeShow)
        read(j["aux_direct"], into: &p.auxDirect)
        read(j["aux_gather_key"], into: &p.auxGatherKey)
        read(j["aux_direct_sentence"], into: &p.auxDirectSentence)
        read(j["aux_direct_first"], into: &p.auxDirectFirst)
        if p.auxCodeScheme.isEmpty { p.auxCodeScheme = PinyinMethodSettings().auxCodeScheme }
        keep(&p.auxCodeKey, oneOf: ["`", "/"])
        keep(&p.auxCodeMatch, oneOf: ["last", "any"])
        normalizeAuxGatherKey(lead: p.auxCodeKey, &p.auxGatherKey)
        read(j["mixed_in_chinese"], into: &p.mixedInChinese)
        read(j["mixed_in_sentence"], into: &p.mixedInSentence)
        read(j["mixed_space"], into: &p.mixedSpace)
        read(j["shuangpin_scheme"], into: &p.shuangpinScheme)
        read(j["shift_letter"], into: &p.shiftLetter)
        keep(&p.shiftLetter, oneOf: ["english", "capital"])
        read(j["tab_key"], into: &p.tabKey)
        keep(&p.tabKey, oneOf: ["cycle", "lock"])
    }

    /// config.cc normalize_aux_gather_key (issue #93): "/", "`" or "," (#97), and never the lead key
    /// (the other of "/" and "`" then).
    static func normalizeAuxGatherKey(lead: String, _ gather: inout String) {
        if !ConfigSchema.auxGatherKeys.contains(gather) { gather = PinyinMethodSettings().auxGatherKey }
        if gather == lead { gather = lead == "/" ? "`" : "/" }
    }

    private static func readPinyinMethods(_ language: [String: JSONValue], into table: inout [String: PinyinMethodSettings]) {
        for method in ["full", "shuangpin"] {
            if let object = language[method]?.objectValue {
                var settings = table[method] ?? PinyinMethodSettings()
                readPinyin(object, into: &settings)
                table[method] = settings
            }
        }
    }

    private static func readZhuyin(_ j: [String: JSONValue], into z: inout ZhuyinMethodSettings) {
        read(j["layout"], into: &z.layout)
        read(j["mode"], into: &z.mode)
        read(j["tone"], into: &z.tone)
        read(j["initials_only"], into: &z.initialsOnly)
        read(j["select_from"], into: &z.selectFrom)
        read(j["space"], into: &z.space)
        read(j["esc"], into: &z.esc)
        read(j["tab_break"], into: &z.tabBreak)
        normalizeZhuyin(&z)
    }

    static func normalizeZhuyin(_ z: inout ZhuyinMethodSettings) {
        keep(&z.layout, oneOf: ZhuyinMethodSettings.layouts)
        keep(&z.mode, oneOf: ["sentence", "char"])
        keep(&z.tone, oneOf: ["optional", "required"])
        keep(&z.selectFrom, oneOf: ["before", "after"])
        keep(&z.space, oneOf: ["select", "commit"])
        keep(&z.esc, oneOf: ["clear", "close"])
    }

    private static func readJyutping(_ j: [String: JSONValue], into y: inout JyutpingMethodSettings) {
        read(j["initials_only"], into: &y.initialsOnly)
        read(j["lazy"], into: &y.lazy)
        read(j["lazy_pairs"], into: &y.lazyPairs)
        read(j["colloquial_first"], into: &y.colloquialFirst)
        read(j["shift_letter"], into: &y.shiftLetter)
        read(j["tab_key"], into: &y.tabKey)
        normalizeJyutping(&y)
    }

    static func normalizeJyutping(_ y: inout JyutpingMethodSettings) {
        y.lazyPairs = knownIDs(y.lazyPairs, known: JyutpingMethodSettings.allLazyPairs)
        keep(&y.shiftLetter, oneOf: ["english", "capital"])
        keep(&y.tabKey, oneOf: ["cycle", "lock"])
    }

    private static func readTable(_ j: [String: JSONValue], into t: inout TableMethodOptions) {
        read(j["name"], into: &t.name)
        if case .int(let length)? = j["max_code_len"] { t.maxCodeLen = length }
        read(j["auto_commit_unique"], into: &t.autoCommitUnique)
        read(j["commit_on_overflow"], into: &t.commitOnOverflow)
        read(j["commit_before_empty_code"], into: &t.commitBeforeEmptyCode)
        read(j["empty_code"], into: &t.emptyCode)
        read(j["select_keys"], into: &t.selectKeys)
        read(j["select_keys_custom"], into: &t.selectKeysCustom)
        read(j["short_code_first"], into: &t.shortCodeFirst)
        read(j["words"], into: &t.words)
        read(j["code_hint"], into: &t.codeHint)
        read(j["pinyin_lookup"], into: &t.pinyinLookup)
        read(j["pinyin_lookup_key"], into: &t.pinyinLookupKey)
        read(j["mix_pinyin"], into: &t.mixPinyin)
        normalizeTable(&t)
    }

    /// input_methods.cc normalize_table_options.
    static func normalizeTable(_ t: inout TableMethodOptions) {
        t.maxCodeLen = min(max(t.maxCodeLen, 2), 6)
        keep(&t.emptyCode, oneOf: ["hint", "clear", "keep"])
        keep(&t.selectKeys, oneOf: ["digits", "space_digits", "custom"])
        keep(&t.words, oneOf: ["words", "chars"])
        var keys = ""
        for byte in t.selectKeysCustom.utf8 where byte > 32 && byte < 127 {
            let character = Character(Unicode.Scalar(byte))
            if !keys.contains(character) && keys.count < 10 { keys.append(character) }
        }
        t.selectKeysCustom = keys
        if t.selectKeys == "custom" && keys.isEmpty { t.selectKeys = "digits" }
        let mark = t.pinyinLookupKey.utf8
        let oneMark = mark.count == 1 && mark.first.map { ispunct(Int32($0)) != 0 } == true
        if !oneMark { t.pinyinLookupKey = "`" }
    }

    private static func readTableMethods(_ language: [String: JSONValue], into tables: inout [String: TableMethodOptions],
                                         withWubi: Bool) {
        for (key, value) in language {
            guard let object = value.objectValue, (withWubi && key == "wubi") || !tableID(of: key).isEmpty else { continue }
            var options = tables[key] ?? TableMethodOptions()
            readTable(object, into: &options)
            tables[key] = options
        }
    }

    /// One "shape_tables" entry's id and language, nil when the engine skips it (a Chinese language's only).
    private static func readShapeTable(_ item: JSONValue) -> (id: String, lang: InputLanguage)? {
        guard item.isObject, let lang = item.value(at: ["lang"])?.stringValue.flatMap(InputLanguage.init(rawValue:)),
              lang == .hans || lang == .hant else { return nil }
        return (item.value(at: ["id"])?.stringValue ?? "", lang)
    }

    // MARK: Normalizing

    /// The ids of `known` in `ids`, once each, in the order found.
    static func knownIDs(_ ids: [String], known: [String]) -> [String] {
        var out: [String] = []
        for id in ids where known.contains(id) && !out.contains(id) { out.append(id) }
        return out
    }

    private static func normalizeList(_ list: inout LanguageMethodList, known: [String]) {
        list.order = knownIDs(list.order, known: known)
        for id in known where !list.order.contains(id) { list.order.append(id) }
        let ticked = knownIDs(list.methods, known: known)
        list.methods = list.order.filter(ticked.contains)
        if list.methods.isEmpty { list.methods = [list.order[0]] }
    }

    /// input_methods.cc normalize_languages.
    mutating func normalize() {
        var order: [InputLanguage] = []
        for language in languageOrder where !order.contains(language) { order.append(language) }
        for language in InputLanguage.allCases where !order.contains(language) { order.append(language) }
        // 混输 is always the last: no list shows it to be moved, and the switch key passes it by.
        order = order.filter { $0 != .mixed } + [.mixed]
        var cycle = order.filter(languageCycle.contains)
        if cycle.isEmpty { cycle = [.hans] }
        // 混输 alone (older settings): its key must have a language to go back to.
        if cycle == [.mixed] { cycle = [.hans, .mixed] }
        languageOrder = order
        languageCycle = cycle

        var tables: [JSONValue] = []
        var ids: [String] = []
        for item in shapeTables {
            guard let (id, _) = Self.readShapeTable(item), Self.validTableID(id), !ids.contains(id) else { continue }
            ids.append(id)
            tables.append(item)
        }
        shapeTables = tables
        let hansKnown = knownMethods(.hans)
        let hantKnown = knownMethods(.hant)
        hansTables = hansTables.filter { hansKnown.contains($0.key) }.mapValues { var t = $0; Self.normalizeTable(&t); return t }
        hantTables = hantTables.filter { hantKnown.contains($0.key) }.mapValues { var t = $0; Self.normalizeTable(&t); return t }
        Self.normalizeTable(&hansWubi)
        hansWubi.name = ""
        var hantWubi = hantTables["wubi"] ?? TableMethodOptions()
        hantWubi.name = ""
        hantTables["wubi"] = hantWubi

        Self.normalizeList(&hans, known: hansKnown)
        Self.normalizeList(&english, known: Self.englishBuiltin)
        Self.normalizeList(&hant, known: hantKnown)
        if !hantKnown.contains(hantInputStyle) { hantInputStyle = hantKnown[0] }
        Self.keep(&mixedInputStyle, oneOf: InputLanguage.withMethods.map(\.id))
        Self.keep(&mixed.hans, oneOf: ["full", "shuangpin"])
        Self.keep(&mixed.hant, oneOf: ["zhuyin", "full", "jyutping"])
        Self.keep(&hantVariant, oneOf: ["auto", "generic", "tw", "hk"])
        Self.keep(&hantAutoVariant, oneOf: ["generic", "tw", "hk"])
        Self.normalizeZhuyin(&zhuyin)
        Self.normalizeJyutping(&jyutping)
    }

    // MARK: Writing

    private static func strings(_ items: [String]) -> JSONValue { .array(items.map(JSONValue.string)) }

    private static func listJSON(_ list: LanguageMethodList) -> [String: JSONValue] {
        ["order": strings(list.order), "methods": strings(list.methods)]
    }

    static func pinyinJSON(_ p: PinyinMethodSettings, shuangpin: Bool) -> JSONValue {
        var j: [String: JSONValue] = [
            "fuzzy_pinyin": .bool(p.fuzzyPinyin),
            "fuzzy_groups": strings(fuzzyGroups(strings(p.fuzzyGroups))),
            "aux_code": .bool(p.auxCode),
            "aux_code_scheme": .string(p.auxCodeScheme),
            "aux_code_key": .string(p.auxCodeKey),
            "aux_code_match": .string(p.auxCodeMatch),
            "aux_code_show": .bool(p.auxCodeShow),
            "mixed_in_chinese": .bool(p.mixedInChinese),
            "mixed_in_sentence": .bool(p.mixedInSentence),
            "mixed_space": .bool(p.mixedSpace),
            "shift_letter": .string(p.shiftLetter),
            "tab_key": .string(p.tabKey),
        ]
        if shuangpin {
            j["shuangpin_scheme"] = .string(p.shuangpinScheme)
            // Issue #93: shuangpin only (input_methods.cc pinyin_json). Full pinyin's copy of the old
            // keys is not written, as on Windows: it has no use for them.
            j["aux_direct"] = .bool(p.auxDirect)
            j["aux_gather_key"] = .string(p.auxGatherKey)
            j["aux_direct_sentence"] = .bool(p.auxDirectSentence)
            j["aux_direct_first"] = .bool(p.auxDirectFirst)
        }
        return .object(j)
    }

    static func zhuyinJSON(_ z: ZhuyinMethodSettings) -> JSONValue {
        .object(["layout": .string(z.layout), "mode": .string(z.mode), "tone": .string(z.tone),
                 "initials_only": .bool(z.initialsOnly), "select_from": .string(z.selectFrom), "space": .string(z.space),
                 "esc": .string(z.esc), "tab_break": .bool(z.tabBreak)])
    }

    static func jyutpingJSON(_ y: JyutpingMethodSettings) -> JSONValue {
        .object(["initials_only": .bool(y.initialsOnly), "lazy": .bool(y.lazy), "lazy_pairs": strings(y.lazyPairs),
                 "colloquial_first": .bool(y.colloquialFirst), "shift_letter": .string(y.shiftLetter),
                 "tab_key": .string(y.tabKey)])
    }

    static func tableJSON(_ t: TableMethodOptions) -> JSONValue {
        var j: [String: JSONValue] = [
            "max_code_len": .int(t.maxCodeLen), "auto_commit_unique": .bool(t.autoCommitUnique),
            "commit_on_overflow": .bool(t.commitOnOverflow), "commit_before_empty_code": .bool(t.commitBeforeEmptyCode),
            "empty_code": .string(t.emptyCode), "select_keys": .string(t.selectKeys),
            "select_keys_custom": .string(t.selectKeysCustom), "short_code_first": .bool(t.shortCodeFirst),
            "words": .string(t.words), "code_hint": .bool(t.codeHint), "pinyin_lookup": .bool(t.pinyinLookup),
            "pinyin_lookup_key": .string(t.pinyinLookupKey), "mix_pinyin": .bool(t.mixPinyin),
        ]
        if !t.name.isEmpty { j["name"] = .string(t.name) }
        return .object(j)
    }

    /// "languages", "methods" and "shape_tables" as write_input_methods writes them.
    var sections: [String: JSONValue] {
        var hantList = Self.listJSON(hant)
        hantList["input_style"] = .string(hantInputStyle)
        hantList["variant"] = .string(hantVariant)
        hantList["auto_variant"] = .string(hantAutoVariant)
        let languages: JSONValue = .object([
            "order": Self.strings(languageOrder.map(\.id)),
            "cycle": Self.strings(languageCycle.map(\.id)),
            "memory_scope": .string(memoryScope),
            "zh_hans": .object(Self.listJSON(hans)),
            "en": .object(Self.listJSON(english)),
            "zh_hant": .object(hantList),
            "mixed": .object(["input_style": .string(mixedInputStyle)]),
        ])
        var hansJSON: [String: JSONValue] = [
            "full": Self.pinyinJSON(hansPinyin["full"] ?? PinyinMethodSettings(), shuangpin: false),
            "shuangpin": Self.pinyinJSON(hansPinyin["shuangpin"] ?? PinyinMethodSettings(), shuangpin: true),
            "wubi": Self.tableJSON(hansWubi).setting(["sentence_input"], to: .bool(hansWubi.sentenceInput)),
        ]
        for (method, options) in hansTables { hansJSON[method] = Self.tableJSON(options) }
        var hantJSON: [String: JSONValue] = [
            "full": Self.pinyinJSON(hantPinyin["full"] ?? PinyinMethodSettings(), shuangpin: false),
            "shuangpin": Self.pinyinJSON(hantPinyin["shuangpin"] ?? PinyinMethodSettings(), shuangpin: true),
            "zhuyin": Self.zhuyinJSON(zhuyin),
            "jyutping": Self.jyutpingJSON(jyutping),
        ]
        for (method, options) in hantTables { hantJSON[method] = Self.tableJSON(options) }
        let methods: JSONValue = .object([
            "zh_hans": .object(hansJSON),
            "en": .object(["words": .object(["correction": .bool(wordsCorrection), "auto_space": .bool(wordsAutoSpace)])]),
            "zh_hant": .object(hantJSON),
            "mixed": .object(["hans": .string(mixed.hans), "hant": .string(mixed.hant), "en": .bool(mixed.english),
                              "space": .bool(mixed.space), "expand_on_down": .bool(mixed.expandOnDown)]),
        ])
        return ["languages": languages, "methods": methods, "shape_tables": .array(shapeTables)]
    }

    /// The flat keys a file read leaves to Simplified full pinyin, its shuangpin scheme, Wubi 86 and
    /// English words (settings_view_model.cc flat_from_input_methods, as to_user_json writes them).
    var flatKeys: [(String, JSONValue)] {
        let p = hansPinyin["full"] ?? PinyinMethodSettings()
        return [
            ("engine.fuzzy_pinyin", .bool(p.fuzzyPinyin)),
            ("engine.fuzzy_groups", Self.strings(p.fuzzyGroups)),
            ("advanced.aux_code", .bool(p.auxCode)),
            ("advanced.aux_code_scheme", .string(p.auxCodeScheme)),
            ("advanced.aux_code_key", .string(p.auxCodeKey)),
            ("advanced.aux_code_match", .string(p.auxCodeMatch)),
            ("advanced.aux_code_show", .bool(p.auxCodeShow)),
            ("advanced.aux_direct", .bool(p.auxDirect)),
            ("advanced.aux_gather_key", .string(p.auxGatherKey)),
            ("advanced.aux_direct_sentence", .bool(p.auxDirectSentence)),
            ("advanced.aux_direct_first", .bool(p.auxDirectFirst)),
            ("english.mixed_in_chinese", .bool(p.mixedInChinese)),
            ("english.mixed_in_sentence", .bool(p.mixedInSentence)),
            ("engine.shuangpin_scheme", .string(hansPinyin["shuangpin"]?.shuangpinScheme ?? PinyinMethodSettings().shuangpinScheme)),
            ("engine.wubi_auto_commit", .bool(hansWubi.autoCommitUnique)),
            ("engine.wubi_commit_first_on_fifth_key", .bool(hansWubi.commitOnOverflow)),
            ("engine.wubi_restart_on_fifth_after_miss", .bool(hansWubi.emptyCode != "keep")),
            ("engine.wubi_code_hint", .bool(hansWubi.codeHint)),
            ("engine.wubi_pinyin_lookup", .bool(hansWubi.pinyinLookup)),
            ("english.correction", .bool(wordsCorrection)),
            ("engine.auto_space", .bool(wordsAutoSpace)),
        ]
    }

    /// `config` with these methods in it: the three sections when inUserFile, and the flat keys.
    func writing(to config: JSONValue) -> JSONValue {
        var next = config
        if inUserFile {
            for (name, value) in sections { next = next.setting([name], to: value) }
        }
        // An old key the file does not have is not added just to say what it means anyway.
        let absentMeans = Dictionary(InputMethods.packageDefaults.flatKeys, uniquingKeysWith: { first, _ in first })
        for (dotted, value) in flatKeys {
            let path = ConfigKey(dotted).path
            if next.value(at: path) == nil && absentMeans[dotted] == value { continue }
            next = next.setting(path, to: value)
        }
        return next
    }

    /// Two configurations of the methods the same, as the file would hold them (same_input_methods).
    func sameAs(_ other: InputMethods) -> Bool {
        var left = self, right = other
        left.inUserFile = true
        right.inUserFile = true
        return left.sections == right.sections
    }

    // MARK: The patch

    static let sectionNames = ["languages", "methods", "shape_tables"]

    /// `patch` with the whole of "languages", "methods" and "shape_tables" of `document` whenever it
    /// touches one of them (see the top of this file); unchanged otherwise.
    /// A method the document no longer has stays a null of the patch: a deleted table's options
    /// ("methods": {"zh_hans": {"table:<id>": null}}, as tables_service.cc config_patch writes
    /// them), or the user's file would keep them. Only there: the rest goes whole, as Windows sends it.
    static func completing(_ patch: JSONValue, from document: JSONValue) -> JSONValue {
        guard let members = patch.objectValue, sectionNames.contains(where: { members[$0] != nil }) else { return patch }
        var next = members
        for name in sectionNames {
            guard var whole = document.value(at: [name]) else { continue }
            if name == "methods", let languages = members[name]?.objectValue, var all = whole.objectValue {
                for (language, change) in languages {
                    guard var methods = all[language]?.objectValue, let removed = change.objectValue else { continue }
                    for (method, value) in removed where value == .null && methods[method] == nil { methods[method] = .null }
                    all[language] = .object(methods)
                }
                whole = .object(all)
            }
            next[name] = whole
        }
        return .object(next)
    }
}
