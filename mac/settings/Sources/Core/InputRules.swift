// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The rules of the Languages & input page (issue #62), a port of settings/input_view_model.cc of
// the Windows program: the page's settings as paths with their checks.
//
//   languages.order / languages.cycle                  the language list and the ticked languages
//   languages.memory_scope                             one input state for all ("global") or one per
//                                                      application ("app")
//   languages.<l>.order / languages.<l>.methods        a language's method list and ticked methods
//   engine.input_style / english.word_mode /           the method each language uses now
//   languages.zh_hant.input_style
//   languages.zh_hant.variant                          Traditional's glyph forms
//   methods.<l>.<m>.<field>                            one method's settings
//   methods.mixed.hans / .en / .hant / .space /        混输's own, shown on the Playground page
//   .expand_on_down
//
// At least one language and one method of each language stay ticked; a language's method in use is
// always ticked (unticking it moves "in use" to the first ticked method, choosing an unticked one
// ticks it); an order is the whole list in another order. Any change of the lists or of a method's
// settings puts "languages" and "methods" in the user's file (InputMethods.inUserFile); choosing the
// method in use alone writes the old key only. Tests/InputOracleTests.swift compares every rule
// with the C++.

import Foundation

enum InputSetError: Error, Equatable, Sendable {
    case unknownPath, wrongType, badValue, disabled
}

/// What the page edits: the methods, and the method in use of each language (the old keys).
struct InputState: Equatable, Sendable {
    var methods: InputMethods
    /// engine.input_style as the configuration has it ("full", "shuangpin", "wubi", "table:<id>").
    var hansStyle: String
    var wordMode: Bool
    /// style.layout is horizontal: the vertical layout has no panel for 混输's down key.
    let horizontal: Bool
    /// 混输's key can be used (SwitchKeys.mixedIssue): without it 混输 is never in use.
    let mixedKeyWorks: Bool

    init(document: JSONValue) {
        methods = InputMethods(config: document)
        hansStyle = document.value(at: ["engine", "input_style"])?.stringValue ?? "full"
        wordMode = document.value(at: ["english", "word_mode"])?.boolValue ?? true
        horizontal = document.value(at: ["style", "layout"])?.stringValue ?? "horizontal" == "horizontal"
        mixedKeyWorks = SwitchKeys(document: document).mixedIssue == nil
    }

    /// `document` with this state written in: the methods (InputMethods.writing) when they differ
    /// from the document's, and the methods in use.
    func writing(to document: JSONValue, comparedWith before: InputState) -> JSONValue {
        var next = document
        if !methods.sameAs(before.methods) || methods.inUserFile != before.methods.inUserFile {
            next = methods.writing(to: next)
        }
        if hansStyle != before.hansStyle { next = next.setting(["engine", "input_style"], to: .string(hansStyle)) }
        if wordMode != before.wordMode { next = next.setting(["english", "word_mode"], to: .bool(wordMode)) }
        return next
    }
}

/// What a method has for settings.
enum InputMethodKind: Equatable, Sendable {
    case none, pinyin, shuangpin, table, words, zhuyin, jyutping

    init(_ language: InputLanguage, _ method: String) {
        if language == .mixed {
            self = .none
        } else if language == .english {
            self = method == "words" ? .words : .none
        } else if method == "full" {
            self = .pinyin
        } else if method == "shuangpin" {
            self = .shuangpin
        } else if language == .hant && method == "zhuyin" {
            self = .zhuyin
        } else if language == .hant && method == "jyutping" {
            self = .jyutping
        } else if InputMethods.isTableMethod(method) {
            self = .table
        } else {
            self = .none
        }
    }

    var isPinyin: Bool { self == .pinyin || self == .shuangpin }
}

enum InputRules {
    enum FieldKind: Equatable, Sendable {
        case bool
        case choice([String])
        case fuzzyGroups
        case scheme(SchemeKind)
        case name, codeLength, keys, mark, pairs
    }

    struct Field: Sendable {
        let name: String
        let kind: FieldKind
    }

    static let shiftLetterChoices = ["english", "capital"]
    /// Issue #96 (Windows 1.9.3).
    static let tabKeyChoices = ["cycle", "lock"]

    static let pinyinFields: [Field] = [
        Field(name: "fuzzy_pinyin", kind: .bool),
        Field(name: "fuzzy_groups", kind: .fuzzyGroups),
        Field(name: "aux_code", kind: .bool),
        Field(name: "aux_code_scheme", kind: .scheme(.aux)),
        Field(name: "aux_code_key", kind: .choice(ConfigSchema.auxCodeKeys)),
        Field(name: "aux_code_match", kind: .choice(ConfigSchema.auxCodeMatches)),
        Field(name: "aux_code_show", kind: .bool),
        Field(name: "mixed_in_chinese", kind: .bool),
        Field(name: "mixed_in_sentence", kind: .bool),
        Field(name: "mixed_space", kind: .bool),
        Field(name: "shift_letter", kind: .choice(shiftLetterChoices)),
        Field(name: "tab_key", kind: .choice(tabKeyChoices)),
    ]

    static func fields(_ kind: InputMethodKind) -> [Field] {
        switch kind {
        case .pinyin: return pinyinFields
        case .shuangpin:
            // Issue #93: direct aux codes and the gather key (never the lead key: setMethodPath); issue
            // #116: their word before the usual first; issue #96: direct aux codes inside a sentence too,
            // which the switch before includes (Windows 1.9.5).
            return [Field(name: "shuangpin_scheme", kind: .scheme(.shuangpin))] + pinyinFields
                + [Field(name: "aux_direct", kind: .bool), Field(name: "aux_direct_first", kind: .bool),
                   Field(name: "aux_direct_sentence", kind: .bool),
                   Field(name: "aux_gather_key", kind: .choice(ConfigSchema.auxGatherKeys))]
        case .table:
            // sentence_input is Simplified Wubi 86's alone (paths).
            return [Field(name: "name", kind: .name), Field(name: "max_code_len", kind: .codeLength),
                    Field(name: "sentence_input", kind: .bool),
                    Field(name: "auto_commit_unique", kind: .bool), Field(name: "commit_on_overflow", kind: .bool),
                    Field(name: "commit_before_empty_code", kind: .bool),
                    Field(name: "empty_code", kind: .choice(["hint", "keep", "clear"])),
                    Field(name: "select_keys", kind: .choice(["digits", "space_digits", "custom"])),
                    Field(name: "select_keys_custom", kind: .keys), Field(name: "short_code_first", kind: .bool),
                    Field(name: "words", kind: .choice(["words", "chars"])), Field(name: "code_hint", kind: .bool),
                    Field(name: "pinyin_lookup", kind: .bool), Field(name: "pinyin_lookup_key", kind: .mark)]
        case .words:
            return [Field(name: "correction", kind: .bool), Field(name: "auto_space", kind: .bool)]
        case .zhuyin:
            return [Field(name: "layout", kind: .choice(ZhuyinMethodSettings.layouts)),
                    Field(name: "mode", kind: .choice(["sentence", "char"])),
                    Field(name: "tone", kind: .choice(["optional", "required"])),
                    Field(name: "initials_only", kind: .bool),
                    Field(name: "select_from", kind: .choice(["before", "after"])),
                    Field(name: "space", kind: .choice(["select", "commit"])),
                    Field(name: "esc", kind: .choice(["clear", "close"])),
                    Field(name: "tab_break", kind: .bool)]
        case .jyutping:
            return [Field(name: "initials_only", kind: .bool), Field(name: "lazy", kind: .bool),
                    Field(name: "lazy_pairs", kind: .pairs), Field(name: "colloquial_first", kind: .bool),
                    Field(name: "shift_letter", kind: .choice(shiftLetterChoices)),
                    Field(name: "tab_key", kind: .choice(tabKeyChoices))]
        case .none:
            return []
        }
    }

    // MARK: Paths

    static func shownLanguages(hantReady: Bool) -> [InputLanguage] {
        hantReady ? [.hans, .english, .hant] : [.hans, .english]
    }

    /// "methods.<l>.<m>.<field>" split.
    static func splitMethodPath(_ path: String) -> (InputLanguage, String, String)? {
        guard path.hasPrefix("methods.") else { return nil }
        let rest = path.dropFirst("methods.".count)
        guard let a = rest.firstIndex(of: "."), let language = InputLanguage(rawValue: String(rest[..<a])) else { return nil }
        let afterLanguage = rest[rest.index(after: a)...]
        // A table id has no dots: the method ends at the next one.
        guard let b = afterLanguage.firstIndex(of: ".") else { return nil }
        return (language, String(afterLanguage[..<b]), String(afterLanguage[afterLanguage.index(after: b)...]))
    }

    /// "languages.<l>.order" / ".methods": the language and whether it is the ticked list.
    static func splitListPath(_ path: String) -> (InputLanguage, ticked: Bool)? {
        for language in InputLanguage.withMethods {
            if path == "languages.\(language.id).order" { return (language, false) }
            if path == "languages.\(language.id).methods" { return (language, true) }
        }
        return nil
    }

    static func methodPath(_ language: InputLanguage, _ method: String, _ field: String) -> String {
        "methods.\(language.id).\(method).\(field)"
    }

    static let memoryScope = "languages.memory_scope"
    static let memoryScopes = ["global", "app"]
    /// What sentence input of Wubi 86 suspends: no code is committed or thrown away by itself then.
    static let suspendedBySentence: Set<String> = ["auto_commit_unique", "commit_on_overflow", "commit_before_empty_code", "empty_code"]

    /// 混输's settings, in the order of its page.
    static let mixedHans = "methods.mixed.hans", mixedEnglish = "methods.mixed.en", mixedHant = "methods.mixed.hant"
    static let mixedSpace = "methods.mixed.space", mixedExpand = "methods.mixed.expand_on_down"
    static let mixedPaths = [mixedHans, mixedEnglish, mixedHant, mixedSpace, mixedExpand]

    /// Every path of the page; Traditional's only when hantReady.
    static func paths(_ state: InputState, hantReady: Bool) -> [String] {
        var out = ["languages.order", "languages.cycle", memoryScope]
        for language in shownLanguages(hantReady: hantReady) {
            out += ["languages.\(language.id).order", "languages.\(language.id).methods"]
        }
        out += ["engine.input_style", "english.word_mode"]
        if hantReady { out += ["languages.zh_hant.input_style", "languages.zh_hant.variant"] }
        for language in shownLanguages(hantReady: hantReady) {
            for method in state.methods.list(language).order {
                for field in fields(InputMethodKind(language, method))
                where field.name != "sentence_input" || (language == .hans && method == "wubi") { out.append(methodPath(language, method, field.name)) }
            }
        }
        return out + mixedPaths.filter { $0 != mixedHant || hantReady }
    }

    // MARK: Values

    static func pinyin(_ m: InputMethods, _ language: InputLanguage, _ method: String) -> PinyinMethodSettings {
        (language == .hant ? m.hantPinyin : m.hansPinyin)[method] ?? PinyinMethodSettings()
    }

    static func tableOptions(_ m: InputMethods, _ language: InputLanguage, _ method: String) -> TableMethodOptions {
        if language == .hans && method == "wubi" { return m.hansWubi }
        return (language == .hant ? m.hantTables : m.hansTables)[method] ?? TableMethodOptions()
    }

    /// The "shape_tables" name of a language's imported table; nil for any other method.
    static func importedName(_ m: InputMethods, _ language: InputLanguage, _ method: String) -> String? {
        let id = InputMethods.tableID(of: method)
        guard !id.isEmpty else { return nil }
        for item in m.shapeTables where item.value(at: ["lang"])?.stringValue == language.id
            && item.value(at: ["id"])?.stringValue == id {
            return item.value(at: ["name"])?.stringValue ?? ""
        }
        return nil
    }

    /// One method's settings as {field: value}.
    static func methodValues(_ m: InputMethods, _ language: InputLanguage, _ method: String) -> [String: JSONValue] {
        func strings(_ items: [String]) -> JSONValue { .array(items.map(JSONValue.string)) }
        switch InputMethodKind(language, method) {
        case .pinyin, .shuangpin:
            let p = pinyin(m, language, method)
            return ["shuangpin_scheme": .string(p.shuangpinScheme), "fuzzy_pinyin": .bool(p.fuzzyPinyin),
                    "fuzzy_groups": strings(p.fuzzyGroups), "aux_code": .bool(p.auxCode),
                    "aux_code_scheme": .string(p.auxCodeScheme),
                    "aux_code_key": .string(ConfigSchema.auxCodeKeys.contains(p.auxCodeKey) ? p.auxCodeKey : "`"),
                    "aux_code_match": .string(ConfigSchema.auxCodeMatches.contains(p.auxCodeMatch) ? p.auxCodeMatch : "last"),
                    "aux_code_show": .bool(p.auxCodeShow), "aux_direct": .bool(p.auxDirect),
                    "aux_direct_sentence": .bool(p.auxDirectSentence), "aux_direct_first": .bool(p.auxDirectFirst),
                    "aux_gather_key": .string(p.auxGatherKey), "mixed_in_chinese": .bool(p.mixedInChinese),
                    "mixed_in_sentence": .bool(p.mixedInSentence), "mixed_space": .bool(p.mixedSpace),
                    "shift_letter": .string(p.shiftLetter), "tab_key": .string(p.tabKey)]
        case .table:
            let t = tableOptions(m, language, method)
            return ["name": .string(importedName(m, language, method) ?? ""), "max_code_len": .int(t.maxCodeLen),
                    "sentence_input": .bool(t.sentenceInput),
                    "auto_commit_unique": .bool(t.autoCommitUnique), "commit_on_overflow": .bool(t.commitOnOverflow),
                    "commit_before_empty_code": .bool(t.commitBeforeEmptyCode), "empty_code": .string(t.emptyCode),
                    "select_keys": .string(t.selectKeys), "select_keys_custom": .string(t.selectKeysCustom),
                    "short_code_first": .bool(t.shortCodeFirst), "words": .string(t.words), "code_hint": .bool(t.codeHint),
                    "pinyin_lookup": .bool(t.pinyinLookup), "pinyin_lookup_key": .string(t.pinyinLookupKey)]
        case .words:
            return ["correction": .bool(m.wordsCorrection), "auto_space": .bool(m.wordsAutoSpace)]
        case .zhuyin:
            let z = m.zhuyin
            return ["layout": .string(z.layout), "mode": .string(z.mode), "tone": .string(z.tone),
                    "initials_only": .bool(z.initialsOnly), "select_from": .string(z.selectFrom), "space": .string(z.space),
                    "esc": .string(z.esc), "tab_break": .bool(z.tabBreak)]
        case .jyutping:
            let y = m.jyutping
            return ["initials_only": .bool(y.initialsOnly), "lazy": .bool(y.lazy), "lazy_pairs": strings(y.lazyPairs),
                    "colloquial_first": .bool(y.colloquialFirst), "shift_letter": .string(y.shiftLetter),
                    "tab_key": .string(y.tabKey)]
        case .none:
            return [:]
        }
    }

    /// The method a language uses now.
    static func currentMethod(_ state: InputState, _ language: InputLanguage) -> String {
        switch language {
        case .english: return state.wordMode ? "words" : "letters"
        case .hant: return state.methods.hantInputStyle
        case .hans:
            // settings_view_model.cc input_style_of: a table (input_mode 1) reads as "wubi".
            if InputMethods.isTableMethod(state.hansStyle) { return "wubi" }
            return state.hansStyle == "shuangpin" ? "shuangpin" : "full"
        case .mixed: return ""
        }
    }

    /// The languages a switch key cycles through: the ticked ones that can be used; none: Simplified.
    /// Without 混输, which the page does not list.
    static func usableCycle(_ m: InputMethods, hantReady: Bool) -> [InputLanguage] {
        let usable = m.languageCycle.filter { $0 != .mixed && ($0 != .hant || hantReady) }
        return usable.isEmpty ? [.hans] : usable
    }

    /// The value of `path`; nil for a path not in paths().
    static func value(_ state: InputState, _ path: String, hantReady: Bool) -> JSONValue? {
        guard paths(state, hantReady: hantReady).contains(path) else { return nil }
        let m = state.methods
        let shown = shownLanguages(hantReady: hantReady)
        func strings(_ items: [String]) -> JSONValue { .array(items.map(JSONValue.string)) }
        if path == "languages.order" || path == "languages.cycle" {
            var ids = (path == "languages.order" ? m.languageOrder : m.languageCycle).filter(shown.contains).map(\.id)
            // Only a hidden language ticked: the input method types the first usable one.
            if ids.isEmpty { ids = usableCycle(m, hantReady: hantReady).map(\.id) }
            return strings(ids)
        }
        if let (language, ticked) = splitListPath(path) {
            let list = m.list(language)
            return strings(ticked ? list.methods : list.order)
        }
        switch path {
        case "engine.input_style": return .string(currentMethod(state, .hans))
        case "english.word_mode": return .bool(state.wordMode)
        case memoryScope: return .string(m.memoryScope)
        case "languages.zh_hant.input_style": return .string(m.hantInputStyle)
        case "languages.zh_hant.variant": return .string(m.hantVariant)
        case mixedHans: return .string(m.mixed.hans)
        case mixedEnglish: return .bool(m.mixed.english)
        case mixedHant: return .string(m.mixed.hant)
        case mixedSpace: return .bool(m.mixed.space)
        case mixedExpand: return .bool(m.mixed.expandOnDown)
        default: break
        }
        if let (language, method, field) = splitMethodPath(path) { return methodValues(m, language, method)[field] }
        return nil
    }

    /// The gather key's choices (web_api_input.cc, issue #93): its items but the lead key in use.
    static func gatherKeyChoices(lead: String) -> [String] { ConfigSchema.auxGatherKeys.filter { $0 != lead } }

    /// A method's aux code options need its aux codes on, its fuzzy pairs its fuzzy pinyin on, ...
    static func enabled(_ state: InputState, _ path: String) -> Bool {
        if path == mixedExpand { return state.horizontal }
        guard let (language, method, field) = splitMethodPath(path) else { return true }
        let values = methodValues(state.methods, language, method)
        if field == "fuzzy_groups" { return values["fuzzy_pinyin"] == .bool(true) }
        let kind = InputMethodKind(language, method)
        if kind == .table {
            // Built-in tables keep their name; Wubi 86's length and order are its own.
            if field == "name" { return importedName(state.methods, language, method) != nil }
            if field == "max_code_len" || field == "short_code_first" { return method != "wubi" }
            if suspendedBySentence.contains(field) { return values["sentence_input"] != .bool(true) }
            if field == "pinyin_lookup_key" { return values["pinyin_lookup"] == .bool(true) }
            return true
        }
        // Zhuyin's initials alone end no syllable while the tone must be typed.
        if kind == .zhuyin { return field != "initials_only" || values["tone"] == .string("optional") }
        if field == "lazy_pairs" { return values["lazy"] == .bool(true) }
        if field == "aux_gather_key" || field == "aux_direct_sentence" || field == "aux_direct_first" {
            return values["aux_code"] == .bool(true) && values["aux_direct"] == .bool(true)
        }
        if field == "aux_direct" { return values["aux_code"] == .bool(true) }
        if field.hasPrefix("aux_code_") { return values["aux_code"] == .bool(true) }
        return true
    }

    // MARK: Setting

    struct SetContext {
        var hantReady = false
        /// A scheme id the method's list offers; `configured`: the method's value now (kept listed
        /// as "not found" when it is gone).
        var schemeOK: (SchemeKind, _ value: String, _ configured: String) -> Bool = { kind, value, configured in
            value == configured || SchemeID.custom(value) != nil
                || (kind == .shuangpin ? ConfigSchema.shuangpinSchemes : ConfigSchema.auxSchemes).contains(value)
        }
    }

    /// The ticked items of `ticked` in the order of `order`.
    private static func inOrder(_ order: [String], _ ticked: [String]) -> [String] { order.filter(ticked.contains) }

    /// A JSON array of distinct strings, each one of `known`.
    private static func readIDs(_ value: JSONValue, known: [String]) -> Result<[String], InputSetError> {
        guard let items = value.arrayValue else { return .failure(.wrongType) }
        var out: [String] = []
        for item in items {
            guard let text = item.stringValue else { return .failure(.wrongType) }
            guard known.contains(text), !out.contains(text) else { return .failure(.badValue) }
            out.append(text)
        }
        return .success(out)
    }

    private static func setCurrentMethod(_ state: inout InputState, _ language: InputLanguage, _ method: String) {
        switch language {
        case .hans:
            // A table keeps its own id in engine.input_style (config.cc hans_table_style).
            if !(method == "wubi" && InputMethods.isTableMethod(state.hansStyle)) { state.hansStyle = method }
        case .english: state.wordMode = method == "words"
        case .hant: state.methods.hantInputStyle = method
        case .mixed: break
        }
    }

    private static func keepCurrentTicked(_ state: inout InputState, _ language: InputLanguage) {
        let list = state.methods.list(language)
        if !list.methods.contains(currentMethod(state, language)) { setCurrentMethod(&state, language, list.methods[0]) }
    }

    private static func setList(_ state: inout InputState, _ path: String, _ value: JSONValue, hantReady: Bool) -> InputSetError? {
        var m = state.methods
        if path == "languages.order" || path == "languages.cycle" {
            let shown = shownLanguages(hantReady: hantReady).map(\.id)
            let ids: [String]
            switch readIDs(value, known: shown) {
            case .failure(let error): return error
            case .success(let read): ids = read
            }
            var order = m.languageOrder.map(\.id)
            var cycle = m.languageCycle.map(\.id)
            if path == "languages.order" {
                guard ids.count == shown.count else { return .badValue }
                // The shown languages take the shown places in the new order; a hidden one keeps its place.
                var next = 0
                for index in order.indices where shown.contains(order[index]) {
                    order[index] = ids[next]
                    next += 1
                }
            } else {
                guard !ids.isEmpty else { return .badValue }
                cycle = ids + cycle.filter { !shown.contains($0) }
            }
            m.languageOrder = order.compactMap(InputLanguage.init(rawValue:))
            m.languageCycle = inOrder(order, cycle).compactMap(InputLanguage.init(rawValue:))
            state.methods = m
            return nil
        }
        guard let (language, ticked) = splitListPath(path) else { return .unknownPath }
        let known = m.list(language).order
        let ids: [String]
        switch readIDs(value, known: known) {
        case .failure(let error): return error
        case .success(let read): ids = read
        }
        var list = m.list(language)
        if ticked {
            guard !ids.isEmpty else { return .badValue }
            list.methods = inOrder(list.order, ids)
            m.setList(language, list)
            state.methods = m
            keepCurrentTicked(&state, language)
        } else {
            guard ids.count == known.count else { return .badValue }
            list.order = ids
            list.methods = inOrder(list.order, list.methods)
            m.setList(language, list)
            state.methods = m
        }
        return nil
    }

    /// Sets the method a language uses now; an unticked one is ticked.
    private static func setCurrent(_ state: inout InputState, _ language: InputLanguage, _ method: String) -> InputSetError? {
        var list = state.methods.list(language)
        guard list.order.contains(method) else { return .badValue }
        // engine.input_style has no value for an imported table yet.
        if language == .hans && !InputMethods.tableID(of: method).isEmpty { return .badValue }
        if !list.methods.contains(method) {
            list.methods = inOrder(list.order, list.methods + [method])
            state.methods.setList(language, list)
        }
        setCurrentMethod(&state, language, method)
        return nil
    }

    private static func setMethodField(_ m: inout InputMethods, _ language: InputLanguage, _ method: String,
                                       _ field: String, _ value: JSONValue) {
        let kind = InputMethodKind(language, method)
        if kind.isPinyin {
            var p = pinyin(m, language, method)
            switch field {
            case "fuzzy_groups": p.fuzzyGroups = InputMethods.fuzzyGroups(value)
            case "fuzzy_pinyin": p.fuzzyPinyin = value.boolValue ?? p.fuzzyPinyin
            case "aux_code": p.auxCode = value.boolValue ?? p.auxCode
            case "aux_code_show": p.auxCodeShow = value.boolValue ?? p.auxCodeShow
            case "aux_direct": p.auxDirect = value.boolValue ?? p.auxDirect
            case "aux_direct_sentence": p.auxDirectSentence = value.boolValue ?? p.auxDirectSentence
            case "aux_direct_first": p.auxDirectFirst = value.boolValue ?? p.auxDirectFirst
            case "mixed_in_chinese": p.mixedInChinese = value.boolValue ?? p.mixedInChinese
            case "mixed_in_sentence": p.mixedInSentence = value.boolValue ?? p.mixedInSentence
            case "mixed_space": p.mixedSpace = value.boolValue ?? p.mixedSpace
            case "shuangpin_scheme": p.shuangpinScheme = value.stringValue ?? p.shuangpinScheme
            case "aux_code_scheme": p.auxCodeScheme = value.stringValue ?? p.auxCodeScheme
            case "aux_code_key": p.auxCodeKey = value.stringValue ?? p.auxCodeKey
            case "aux_gather_key": p.auxGatherKey = value.stringValue ?? p.auxGatherKey
            case "aux_code_match": p.auxCodeMatch = value.stringValue ?? p.auxCodeMatch
            case "shift_letter": p.shiftLetter = value.stringValue ?? p.shiftLetter
            case "tab_key": p.tabKey = value.stringValue ?? p.tabKey
            default: break
            }
            // Issue #93 (set_method_field): a lead key the gather key had moves the gather key to the other key.
            if value.stringValue != nil { InputMethods.normalizeAuxGatherKey(lead: p.auxCodeKey, &p.auxGatherKey) }
            if language == .hant { m.hantPinyin[method] = p } else { m.hansPinyin[method] = p }
            return
        }
        switch kind {
        case .zhuyin:
            var z = m.zhuyin
            switch field {
            case "initials_only": z.initialsOnly = value.boolValue ?? z.initialsOnly
            case "tab_break": z.tabBreak = value.boolValue ?? z.tabBreak
            case "layout": z.layout = value.stringValue ?? z.layout
            case "mode": z.mode = value.stringValue ?? z.mode
            case "tone": z.tone = value.stringValue ?? z.tone
            case "select_from": z.selectFrom = value.stringValue ?? z.selectFrom
            case "space": z.space = value.stringValue ?? z.space
            case "esc": z.esc = value.stringValue ?? z.esc
            default: break
            }
            m.zhuyin = z
        case .jyutping:
            var y = m.jyutping
            switch field {
            case "initials_only": y.initialsOnly = value.boolValue ?? y.initialsOnly
            case "lazy": y.lazy = value.boolValue ?? y.lazy
            case "colloquial_first": y.colloquialFirst = value.boolValue ?? y.colloquialFirst
            case "shift_letter": y.shiftLetter = value.stringValue ?? y.shiftLetter
            case "tab_key": y.tabKey = value.stringValue ?? y.tabKey
            case "lazy_pairs":
                // Kept in the seven's own order, whatever order the page sent them in.
                let chosen = Set((value.arrayValue ?? []).compactMap(\.stringValue))
                y.lazyPairs = JyutpingMethodSettings.allLazyPairs.filter(chosen.contains)
            default: break
            }
            m.jyutping = y
        case .table:
            if field == "name" {
                let id = InputMethods.tableID(of: method)
                m.shapeTables = m.shapeTables.map { item in
                    guard item.value(at: ["lang"])?.stringValue == language.id, item.value(at: ["id"])?.stringValue == id,
                          let name = value.stringValue else { return item }
                    return item.setting(["name"], to: .string(name))
                }
                return
            }
            var t = tableOptions(m, language, method)
            switch field {
            case "max_code_len": t.maxCodeLen = value.intValue ?? t.maxCodeLen
            case "sentence_input": t.sentenceInput = value.boolValue ?? t.sentenceInput
            case "auto_commit_unique": t.autoCommitUnique = value.boolValue ?? t.autoCommitUnique
            case "commit_on_overflow": t.commitOnOverflow = value.boolValue ?? t.commitOnOverflow
            case "commit_before_empty_code": t.commitBeforeEmptyCode = value.boolValue ?? t.commitBeforeEmptyCode
            case "short_code_first": t.shortCodeFirst = value.boolValue ?? t.shortCodeFirst
            case "code_hint": t.codeHint = value.boolValue ?? t.codeHint
            case "pinyin_lookup": t.pinyinLookup = value.boolValue ?? t.pinyinLookup
            case "empty_code": t.emptyCode = value.stringValue ?? t.emptyCode
            case "select_keys": t.selectKeys = value.stringValue ?? t.selectKeys
            case "select_keys_custom": t.selectKeysCustom = value.stringValue ?? t.selectKeysCustom
            case "words": t.words = value.stringValue ?? t.words
            case "pinyin_lookup_key": t.pinyinLookupKey = value.stringValue ?? t.pinyinLookupKey
            default: break
            }
            setTableOptions(&m, language, method, t)
        case .words:
            if field == "correction" { m.wordsCorrection = value.boolValue ?? m.wordsCorrection }
            if field == "auto_space" { m.wordsAutoSpace = value.boolValue ?? m.wordsAutoSpace }
        default:
            break
        }
    }

    static func setTableOptions(_ m: inout InputMethods, _ language: InputLanguage, _ method: String, _ t: TableMethodOptions) {
        if language == .hans && method == "wubi" {
            m.hansWubi = t
        } else if language == .hant {
            m.hantTables[method] = t
        } else {
            m.hansTables[method] = t
        }
    }

    private static func setMethodPath(_ state: inout InputState, _ language: InputLanguage, _ method: String,
                                      _ name: String, _ value: JSONValue, _ context: SetContext) -> InputSetError? {
        guard let field = fields(InputMethodKind(language, method)).first(where: { $0.name == name }) else { return .unknownPath }
        guard enabled(state, methodPath(language, method, name)) else { return .disabled }
        switch field.kind {
        case .bool:
            guard value.boolValue != nil else { return .wrongType }
        case .fuzzyGroups:
            // The pairs by name (the file's form); none at all is refused, as engine.fuzzy_groups.
            guard let items = value.arrayValue else { return .wrongType }
            var seen = Set<String>()
            for item in items {
                guard let text = item.stringValue else { return .wrongType }
                guard ConfigSchema.fuzzyGroups.contains(text), seen.insert(text).inserted else { return .badValue }
            }
            if seen.isEmpty { return .badValue }
        case .choice(let choices):
            guard let text = value.stringValue else { return .wrongType }
            guard choices.contains(text) else { return .badValue }
        case .name:
            guard let text = value.stringValue else { return .wrongType }
            if text.isEmpty || text.utf8.count > 64 || text.contains(where: { "\r\n\t".contains($0) }) { return .badValue }
        case .codeLength:
            guard case .int(let length) = value else { return .wrongType }
            guard (2...6).contains(length) else { return .badValue }
        case .keys, .mark:
            guard let text = value.stringValue else { return .wrongType }
            var check = TableMethodOptions()
            if field.kind == .keys {
                check.selectKeys = "custom"
                check.selectKeysCustom = text
            } else {
                check.pinyinLookupKey = text
            }
            InputMethods.normalizeTable(&check)
            let kept = field.kind == .keys ? check.selectKeysCustom : check.pinyinLookupKey
            if text.isEmpty || kept != text { return .badValue }
        case .pairs:
            if case .failure(let error) = readIDs(value, known: JyutpingMethodSettings.allLazyPairs) { return error }
        case .scheme(let kind):
            guard let text = value.stringValue else { return .wrongType }
            let configured = methodValues(state.methods, language, method)[name]?.stringValue ?? ""
            if text.isEmpty || !context.schemeOK(kind, text, configured) { return .badValue }
        }
        if name == "aux_gather_key" && value == methodValues(state.methods, language, method)["aux_code_key"] {
            return .badValue  // issue #93: never the lead key
        }
        if name == "select_keys" && value == .string("custom")
            && tableOptions(state.methods, language, method).selectKeysCustom.isEmpty {
            return .badValue  // the keys first (select_keys_custom)
        }
        setMethodField(&state.methods, language, method, name, value)
        return nil
    }

    private static func setMixed(_ mixed: inout MixedMethodSettings, _ path: String, _ value: JSONValue) -> InputSetError? {
        if [mixedEnglish, mixedSpace, mixedExpand].contains(path) {
            guard let on = value.boolValue else { return .wrongType }
            if path == mixedEnglish { mixed.english = on } else if path == mixedSpace { mixed.space = on } else { mixed.expandOnDown = on }
            return nil
        }
        guard let method = value.stringValue else { return .wrongType }
        let hans = path == mixedHans
        guard (hans ? MixedMethodSettings.hansMethods : MixedMethodSettings.hantMethods).contains(method) else { return .badValue }
        if hans { mixed.hans = method } else { mixed.hant = method }
        return nil
    }

    // MARK: 混输's switch

    static func mixedTicked(_ m: InputMethods) -> Bool { m.languageCycle.contains(.mixed) }

    /// "mixed" in languages.cycle (the switch key does not go there); the other languages and those in use stay.
    static func tickMixed(_ state: inout InputState, _ on: Bool) {
        guard mixedTicked(state.methods) != on else { return }
        if on {
            state.methods.languageCycle.append(.mixed)
        } else {
            state.methods.languageCycle.removeAll { $0 == .mixed }
            if state.methods.languageCycle.isEmpty { state.methods.languageCycle = [.hans] }
        }
        state.methods.inUserFile = true
    }

    /// Sets `path` when `value` is good for it (and the rules above); else `state` is unchanged.
    @discardableResult
    static func set(_ state: inout InputState, _ path: String, _ value: JSONValue, context: SetContext) -> InputSetError? {
        guard paths(state, hantReady: context.hantReady).contains(path) else { return .unknownPath }
        var changed = state
        let error: InputSetError?
        if path == "engine.input_style" || path == "languages.zh_hant.input_style" {
            guard let text = value.stringValue else { return .wrongType }
            error = setCurrent(&changed, path == "engine.input_style" ? .hans : .hant, text)
        } else if path == "english.word_mode" {
            guard let on = value.boolValue else { return .wrongType }
            error = setCurrent(&changed, .english, on ? "words" : "letters")
        } else if path == memoryScope {
            guard let text = value.stringValue else { return .wrongType }
            guard memoryScopes.contains(text) else { return .badValue }
            changed.methods.memoryScope = text
            error = nil
        } else if path == "languages.zh_hant.variant" {
            guard let text = value.stringValue else { return .wrongType }
            // "auto" is what a new user has; the page only shows it, an AI app can put it back.
            guard ["auto", "generic", "tw", "hk"].contains(text) else { return .badValue }
            changed.methods.hantVariant = text
            error = nil
        } else if path == "languages.order" || path == "languages.cycle" || splitListPath(path) != nil {
            error = setList(&changed, path, value, hantReady: context.hantReady)
        } else if mixedPaths.contains(path) {
            guard enabled(state, path) else { return .disabled }
            error = setMixed(&changed.methods.mixed, path, value)
        } else if let (language, method, field) = splitMethodPath(path) {
            error = setMethodPath(&changed, language, method, field, value, context)
        } else {
            error = .unknownPath
        }
        if let error { return error }
        // Only a change of the lists or the methods' settings puts them in the user's file.
        if !changed.methods.sameAs(state.methods) { changed.methods.inUserFile = true }
        state = changed
        return nil
    }

    // MARK: The footer

    /// "Copy settings from": between two pinyin methods (the shuangpin scheme, direct aux codes and the
    /// gather key only from shuangpin to shuangpin), or two table methods (not the name nor the longest code; Wubi 86 keeps its order).
    @discardableResult
    static func copyFrom(_ state: inout InputState, _ language: InputLanguage, _ method: String,
                         from fromLanguage: InputLanguage, _ fromMethod: String) -> Bool {
        if language == fromLanguage && method == fromMethod { return false }
        var m = state.methods
        let kind = InputMethodKind(language, method)
        if kind == .table {
            guard InputMethodKind(fromLanguage, fromMethod) == .table, m.list(language).order.contains(method),
                  m.list(fromLanguage).order.contains(fromMethod) else { return false }
            let kept = tableOptions(m, language, method)
            var to = tableOptions(m, fromLanguage, fromMethod)
            to.name = kept.name
            to.maxCodeLen = kept.maxCodeLen
            to.sentenceInput = kept.sentenceInput
            if method == "wubi" { to.shortCodeFirst = kept.shortCodeFirst }
            setTableOptions(&m, language, method, to)
        } else {
            guard kind.isPinyin, language != .english, fromLanguage != .english,
                  InputMethodKind(fromLanguage, fromMethod).isPinyin else { return false }
            let kept = pinyin(m, language, method)
            var to = pinyin(m, fromLanguage, fromMethod)
            if method != "shuangpin" || fromMethod != "shuangpin" {
                // Shuangpin's own settings stay (issue #93: direct aux codes too); the gather key never the lead key.
                to.shuangpinScheme = kept.shuangpinScheme
                to.auxDirect = kept.auxDirect
                to.auxGatherKey = kept.auxGatherKey
                to.auxDirectSentence = kept.auxDirectSentence
                to.auxDirectFirst = kept.auxDirectFirst
                InputMethods.normalizeAuxGatherKey(lead: to.auxCodeKey, &to.auxGatherKey)
            }
            if language == .hant { m.hantPinyin[method] = to } else { m.hansPinyin[method] = to }
        }
        m.inUserFile = true
        state.methods = m
        return true
    }

    /// What "copy settings from" offers for a method: the other methods of its kind (pinyin or table)
    /// of the languages shown.
    static func copySources(_ state: InputState, _ language: InputLanguage, _ method: String,
                            shown: [InputLanguage], rows: (InputLanguage) -> [String]) -> [(InputLanguage, String)] {
        func family(_ kind: InputMethodKind) -> String {
            kind.isPinyin ? "pinyin" : kind == .table ? "table" : "other"
        }
        let want = family(InputMethodKind(language, method))
        guard want != "other" else { return [] }
        var out: [(InputLanguage, String)] = []
        for other in shown where other != .english {
            for candidate in rows(other) where family(InputMethodKind(other, candidate)) == want
                && !(other == language && candidate == method) {
                out.append((other, candidate))
            }
        }
        return out
    }

    /// "Restore defaults": the method's settings as in `defaults` (the package's), a shuangpin
    /// method's scheme kept. False for a method without settings and for an imported table.
    @discardableResult
    static func reset(_ state: inout InputState, _ language: InputLanguage, _ method: String, defaults: InputMethods) -> Bool {
        var m = state.methods
        switch InputMethodKind(language, method) {
        case .pinyin, .shuangpin:
            var fresh = pinyin(defaults, language, method)
            fresh.shuangpinScheme = pinyin(m, language, method).shuangpinScheme
            if language == .hant { m.hantPinyin[method] = fresh } else { m.hansPinyin[method] = fresh }
        case .table:
            guard m.list(language).order.contains(method), InputMethods.tableID(of: method).isEmpty else { return false }
            var fresh = tableOptions(defaults, .hans, "wubi")
            if language != .hans { fresh.sentenceInput = false }
            setTableOptions(&m, language, method, fresh)
        case .words:
            m.wordsCorrection = defaults.wordsCorrection
            m.wordsAutoSpace = defaults.wordsAutoSpace
        case .zhuyin:
            m.zhuyin = defaults.zhuyin
        case .jyutping:
            m.jyutping = defaults.jyutping
        case .none:
            return false
        }
        m.inUserFile = true
        state.methods = m
        return true
    }

    /// Whether the footer offers "Restore defaults" for a method (input_panels.js: not for letters;
    /// an imported table has its own).
    static func canReset(_ language: InputLanguage, _ method: String) -> Bool {
        let kind = InputMethodKind(language, method)
        return kind != .none && !(kind == .table && !InputMethods.tableID(of: method).isEmpty)
    }

    // MARK: Now

    /// The language and method in use. `state`: input_state.json as the input method writes it
    /// ({"language": "zh_hans"} or, before 1.9, {"chinese_mode": true}); a language not ticked or not
    /// usable reads as the first ticked one. mixed: 混输 is in use, so none of the page's languages is; once it
    /// cannot be used, the one it was entered from ("mixed_return") is. With a state per application this is
    /// what a new application starts with, whatever the file says.
    static func now(_ input: InputState, saved: JSONValue?, hantReady: Bool,
                    mixedReady: Bool = false) -> (language: InputLanguage, method: String, mixed: Bool) {
        let cycle = usableCycle(input.methods, hantReady: hantReady)
        var language = cycle[0]
        var stored: InputLanguage?
        if input.methods.memoryScope == "app" {
            stored = cycle[0]
        } else if let id = saved?.value(at: ["language"])?.stringValue {
            stored = InputLanguage(rawValue: id)
        } else if let chinese = saved?.value(at: ["chinese_mode"])?.boolValue {
            stored = chinese ? .hans : .english
        }
        let mixed = stored == .mixed && mixedReady && mixedTicked(input.methods) && input.mixedKeyWorks
        if stored == .mixed, let back = saved?.value(at: ["mixed_return"]), let id = back.value(at: ["language"])?.stringValue,
           back.value(at: ["full_shape"])?.boolValue != nil, back.value(at: ["chinese_punct"])?.boolValue != nil {
            stored = InputLanguage(rawValue: id)
        }
        if let stored, cycle.contains(stored) { language = stored }
        var method = currentMethod(input, language)
        let list = input.methods.list(language)
        if !list.methods.contains(method) { method = list.methods[0] }
        return (language, method, mixed)
    }
}

extension InputMethods {
    /// The methods the package's own configuration gives (data/default.json with the macOS overlay):
    /// what "Restore defaults" restores. Only fuzzy pinyin differs from the struct defaults; the
    /// tests compare this with the files.
    static let packageDefaults = InputMethods(config: .object(["engine": .object(["fuzzy_pinyin": .bool(true)])]))
}
