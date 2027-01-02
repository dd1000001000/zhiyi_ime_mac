// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The parts of the Languages & input page (InputPage.swift; settings/web/pages/input.js and
// input_panels.js of Windows 1.9.0): the switch card, the list of languages and their methods, and
// the sub-pages of a language and of a method. Every edit goes through the page's rules
// (Core/InputRules.swift, InputController): a tick, a dot, an order or a method's setting is one
// `input.set` of a path; the page draws what the rules made of it. The controls are here, not in
// InputPage.swift, because their bindings are paths of the page's rules, not configuration keys
// (Tests/ViewWiringTests.swift reads the page files for those).

import SwiftUI

extension InputController {
    /// A switch over a method path.
    func flag(_ path: String) -> Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { self.value(path)?.boolValue ?? false } },
                set: { on in MainActor.assumeIsolated { _ = self.set(path, .bool(on)) } })
    }

    /// A choice over a method path.
    func pick(_ path: String) -> Binding<String> {
        Binding(get: { MainActor.assumeIsolated { self.value(path)?.stringValue ?? "" } },
                set: { choice in MainActor.assumeIsolated { _ = self.set(path, .string(choice)) } })
    }

    /// One member of a list path (fuzzy pairs, lazy pairs): on adds it, off removes it (a list
    /// the rules refuse, such as no fuzzy pair at all, is not written).
    func member(_ path: String, _ member: String, order: [String], changed: (@MainActor ([String]) -> Void)? = nil) -> Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { self.strings(path).contains(member) } },
                set: { on in MainActor.assumeIsolated {
                    var list = self.strings(path).filter { $0 != member }
                    if on { list.append(member) }
                    let sorted = order.filter(list.contains)
                    if self.set(path, .array(sorted.map(JSONValue.string))) { changed?(sorted) }
                } })
    }

    func strings(_ path: String) -> [String] { (value(path)?.arrayValue ?? []).compactMap(\.stringValue) }
}

// MARK: The switch card

struct InputSwitchCard: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var input: InputController
    @EnvironmentObject var router: Router

    var body: some View {
        let state = input.state
        let now = input.now(state)
        let cycle = input.cycle(state)
        let perApp = input.perApplication
        let keys = SwitchKeys(document: model.document)
        Section(text.tr("input.card_switch")) {
            VStack(alignment: .leading, spacing: 3) {
                LabeledContent(text.tr("input.switch_lang")) {
                    HStack(spacing: 8) {
                        KeyBox(text: SwitchKeyText.box(keys.choice(.chineseEnglish), recording: false, text.strings))
                        Text(cycle.map { text.tr(InputNames.badge($0)) }.joined(separator: " → ") + (cycle.count > 1 ? " → …" : ""))
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(cycle.map { text.tr(InputNames.language($0)) }.joined(separator: ", "))
                    }
                }
                HintText(text.tr(cycle.count > 1 ? "input.switch_lang_hint" : "input.only_one_lang"))
            }
            .searchAnchor("switch-lang")
            VStack(alignment: .leading, spacing: 3) {
                LabeledContent(text.tr("input.switch_method")) {
                    HStack(spacing: 8) {
                        KeyBox(text: SwitchKeyText.box(keys.choice(.inputStyle), recording: false, text.strings))
                        Button(text.tr("input.go_keys")) { router.show(.keys, anchor: "switch-style") }
                            .buttonStyle(.link)
                    }
                }
                HintText(perApp || state.methods.list(now.language).methods.count > 1 ? text.tr("input.switch_method_hint")
                         : text.strings.format("input.only_one_method", [text.tr(InputNames.language(now.language))]))
            }
            .searchAnchor("switch-method")
            if input.mixedTicked { mixedKeyRow(keys, inUse: now.mixed && !perApp) }
            memoryRow(now)
            if !perApp {
                Text(text.strings.format("input.now_is", [now.mixed ? text.tr(InputNames.language(.mixed))
                    : InputNames.pair(now.language, now.method, state: state, strings: text.strings)]))
                    .font(.callout)
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }
    }

    /// 混输's own key while its switch is on (Windows 1.9.6), with the way to where it is set.
    private func mixedKeyRow(_ keys: SwitchKeys, inUse: Bool) -> some View {
        let issue = input.mixedIssue
        return VStack(alignment: .leading, spacing: 3) {
            LabeledContent {
                HStack(spacing: 8) {
                    KeyBox(text: SwitchKeyText.box(keys.choice(.mixed), recording: false, text.strings))
                    Button(text.tr("input.go_keys")) { router.show(.playground, anchor: "uni-mixed-key") }
                        .buttonStyle(.link)
                }
            } label: {
                HStack(spacing: 8) {
                    Text(text.tr("playground.uni.mixed_key"))
                    if inUse { Text(text.tr("input.now_using")).font(.callout).foregroundStyle(.tint) }
                }
            }
            if let issue {
                Label(text.tr(issue), systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            } else {
                HintText(text.tr("playground.uni.mixed_key_hint"))
            }
        }
    }

    /// One input state for all applications, or one for each (issue #134, Windows 1.9.6).
    private func memoryRow(_ now: (language: InputLanguage, method: String, mixed: Bool)) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Picker(text.tr("input.memory_scope"), selection: input.pick(InputRules.memoryScope)) {
                Text(text.tr("input.memory_global")).tag("global")
                Text(text.tr("input.memory_app")).tag("app")
            }
            .pickerStyle(.segmented)
            HintText(input.perApplication ? text.strings.format("input.memory_app_hint", [text.tr(InputNames.language(now.language))])
                     : text.tr("input.memory_global_hint"))
            HStack(spacing: 8) {
                Button(text.tr("input.memory_clear")) { input.confirmingClear = true }
                    .buttonStyle(.link)
                    .disabled(input.clearing)
                if let result = input.clearResult {
                    Text(text.tr(result.key)).font(.callout)
                        .foregroundStyle(result.failed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.updatesFrequently)
                }
            }
        }
        .searchAnchor("language-memory")
        .alert(text.tr("input.memory_clear"), isPresented: $input.confirmingClear) {
            Button(text.tr("input.memory_clear"), role: .destructive) { Task { await input.clearApplications() } }
            Button(text.tr("button.cancel"), role: .cancel) {}
        } message: {
            Text(text.tr("input.memory_clear_confirm"))
        }
    }
}

/// A switch key as the Keys page's box shows it.
struct KeyBox: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.callout.monospaced())
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4).stroke(Color(nsColor: .separatorColor)))
    }
}

// MARK: The list

/// A method row of the list: its id is the language and the method together.
struct MethodRowID: Identifiable, Hashable {
    let language: InputLanguage
    let method: String
    let position: Int
    var id: String { language.rawValue + "/" + method }
}

struct InputLanguageList: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var input: InputController
    /// What the last tick or move said (a tick the rules refuse, a row moved).
    @State private var said: String?

    var body: some View {
        let state = input.state
        let languages = input.languages(state)
        let cycle = input.cycle(state)
        Section(text.tr("input.card_langs")) {
            HintText(text.tr(input.perApplication ? "input.memory_langs_note" : "input.langs_note"))
                .searchAnchor("languages")
            ForEach(Array(languages.enumerated()), id: \.element) { index, language in
                languageRow(state, language, index: index, count: languages.count, ticked: cycle.contains(language), last: cycle == [language])
                let rows = input.rows(state, language)
                // The id holds the language: the rows of all languages are one flat list, where
                // Simplified's and Traditional's "full", "wubi" or "shuangpin" would otherwise be one
                // row (the name, the switch and the sub-page of the other language's row shown).
                ForEach(Array(rows.enumerated()).map { MethodRowID(language: language, method: $0.element, position: $0.offset) }) { row in
                    methodRow(state, language, row.method, index: row.position, count: rows.count)
                }
                if language == .hans {
                    TableImportLink(language: language)
                        .searchAnchor("table-import")
                } else if language == .hant {
                    TableImportLink(language: language)
                }
            }
            if let said {
                Text(said).font(.callout).foregroundStyle(.secondary)
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }
    }

    private func languageRow(_ state: InputState, _ language: InputLanguage, index: Int, count: Int, ticked: Bool, last: Bool) -> some View {
        let name = text.tr(InputNames.language(language))
        return HStack {
            Toggle(name, isOn: Binding(get: { ticked }, set: { _ in
                if !input.toggleLanguage(language) { said = text.tr("input.last_lang") }
            }))
            .labelsHidden()
            .help(last ? text.tr("input.last_lang") : name)
            Button(name) { input.show(InputPanel(language: language, method: nil)) }
                .buttonStyle(.plain)
                .font(.headline)
                .help(text.strings.format("input.open_settings", [name]))
            if !ticked { Text(text.tr("input.not_in_cycle")).font(.callout).foregroundStyle(.secondary) }
            Spacer()
            moveButtons(name, nil, index: index, count: count)
            Button { input.show(InputPanel(language: language, method: nil)) } label: { Image(systemName: "chevron.right") }
                .buttonStyle(.borderless)
                .accessibilityLabel(text.strings.format("input.open_settings", [name]))
        }
        .modifier(MoveKeys(move: { by in move(nil, name, from: index, by: by, count: count) }))
    }

    private func methodRow(_ state: InputState, _ language: InputLanguage, _ method: String, index: Int, count: Int) -> some View {
        let name = InputNames.method(language, method, state: state, strings: text.strings)
        let pair = InputNames.pair(language, method, state: state, strings: text.strings)
        let ticked = state.methods.list(language).methods.contains(method)
        let shownTicked = input.shownTicked(state, language)
        let current = InputRules.currentMethod(state, language) == method
        let perApp = input.perApplication
        let dot = text.tr(perApp ? (current ? "input.memory_default" : "input.memory_make_default")
                          : current ? "input.now_using" : "input.make_now")
        return HStack {
            Toggle(name, isOn: Binding(get: { ticked }, set: { _ in
                if !input.toggleMethod(language, method) { said = text.tr("input.last_method") }
            }))
            .labelsHidden()
            .help(shownTicked == [method] ? text.tr("input.last_method") : pair)
            // The dot: the method this language uses now.
            Button { input.makeCurrent(language, method) } label: {
                Image(systemName: current ? "largecircle.fill.circle" : "circle")
            }
            .buttonStyle(.borderless)
            .disabled(language == .hans && !InputMethods.tableID(of: method).isEmpty)
            .help(dot)
            .accessibilityLabel(dot + " " + pair)
            Button(name) { input.show(InputPanel(language: language, method: method)) }
                .buttonStyle(.plain)
                .help(text.strings.format("input.open_settings", [pair]))
            if perApp && current { Text(text.tr("input.memory_default")).font(.callout).foregroundStyle(.tint) }
            if let side = sideKey(language, method) {
                Text(text.tr(side)).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            moveButtons(pair, language, index: index, count: count)
            Button { input.show(InputPanel(language: language, method: method)) } label: { Image(systemName: "chevron.right") }
                .buttonStyle(.borderless)
                .accessibilityLabel(text.strings.format("input.open_settings", [pair]))
        }
        .padding(.leading, 22)
        .modifier(MoveKeys(move: { by in move(language, pair, from: index, by: by, count: count) }))
    }

    /// The short words after a method's name (input.js sideText).
    private func sideKey(_ language: InputLanguage, _ method: String) -> String? {
        switch (language, method) {
        case (.hans, "full"), (.hant, "full"): return "input.side_full"
        case (_, "wubi"): return "tables.side_builtin"
        case (_, "jyutping"): return "input.side_jyutping"
        case (.english, "words"): return "input.side_words"
        case (.english, "letters"): return "input.side_letters"
        default: return nil
        }
    }

    /// Up and down, for the mouse and VoiceOver; Option+↑/↓ on a row does the same (MoveKeys).
    private func moveButtons(_ name: String, _ language: InputLanguage?, index: Int, count: Int) -> some View {
        HStack(spacing: 2) {
            Button { move(language, name, from: index, by: -1, count: count) } label: { Image(systemName: "chevron.up") }
                .disabled(index == 0)
                .accessibilityLabel(text.strings.format("mac.input.move_up", [name]))
            Button { move(language, name, from: index, by: 1, count: count) } label: { Image(systemName: "chevron.down") }
                .disabled(index + 1 >= count)
                .accessibilityLabel(text.strings.format("mac.input.move_down", [name]))
        }
        .buttonStyle(.borderless)
        .help(text.strings.format("input.grip_label", [name]))
    }

    private func move(_ language: InputLanguage?, _ name: String, from index: Int, by step: Int, count: Int) {
        let to = index + step
        guard to >= 0, to < count, input.move(language, from: index, to: to) else { return }
        said = text.strings.format("input.moved_to", [name, String(to + 1), String(count)])
    }
}

/// Option+↑ / Option+↓ on a focused row moves it (the Windows page: Alt+arrows).
private struct MoveKeys: ViewModifier {
    let move: (Int) -> Void

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .onKeyPress(keys: [.upArrow, .downArrow], phases: .down) { press in
                guard press.modifiers.contains(.option) else { return .ignored }
                move(press.key == .upArrow ? -1 : 1)
                return .handled
            }
    }
}

// MARK: The sub-pages

/// "Languages & input › 繁體中文 › 注音", with ‹ back (Esc and ⌘[ too).
struct InputCrumbs: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var input: InputController
    let panel: InputPanel

    var body: some View {
        let state = input.state
        HStack(spacing: 6) {
            Button { input.show(nil) } label: { Image(systemName: "chevron.left") }
                .buttonStyle(.borderless)
                .keyboardShortcut("[", modifiers: .command)
                .help(text.tr("input.back"))
                .accessibilityLabel(text.tr("input.back"))
            Button(text.tr("nav.input")) { input.show(nil) }.buttonStyle(.link)
            Text("›").foregroundStyle(.secondary)
            if let method = panel.method {
                Button(text.tr(InputNames.language(panel.language))) { input.show(InputPanel(language: panel.language, method: nil)) }
                    .buttonStyle(.link)
                Text("›").foregroundStyle(.secondary)
                Text(InputNames.method(panel.language, method, state: state, strings: text.strings)).bold()
            } else {
                Text(text.tr(InputNames.language(panel.language))).bold()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(text.tr("input.crumbs"))
    }
}

/// A sub-page: the panel of its kind, and the footer ("copy from…", "restore defaults").
struct InputPanelView: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var input: InputController
    let panel: InputPanel

    var body: some View {
        switch panel.kind {
        case nil: InputLanguagePanel(language: panel.language)
        case .pinyin?, .shuangpin?: PinyinPanel(panel: panel)
        case .zhuyin?: ZhuyinPanel(panel: panel)
        case .jyutping?: JyutpingPanel(panel: panel)
        case .words?: WordsPanel(panel: panel)
        case .table?: TablePanel(panel: panel)
        case InputMethodKind.none?:
            Section {
                LabeledContent(text.tr("input.letters_none")) { EmptyView() }
                HintText(text.tr("general.english_input_hint"))
            }
        }
        if panel.method != nil { InputPanelFooter(panel: panel) }
    }
}

struct InputPanelFooter: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var input: InputController
    @EnvironmentObject var tables: TableController
    let panel: InputPanel
    @State private var confirming = false
    @State private var said: String?

    /// A table's copy and reset go through the tables (Core/TableLogic.swift): a table without
    /// settings of its own has its file's.
    private var isTable: Bool { panel.kind == .table }

    var body: some View {
        let state = input.state
        let sources = input.copySources(panel)
        let canReset = isTable ? tables.canReset(panel) : panel.method.map { InputRules.canReset(panel.language, $0) } ?? false
        if !sources.isEmpty || canReset {
            Section {
                HStack {
                    if !sources.isEmpty {
                        Menu(text.tr("input.copy_from")) {
                            ForEach(sources, id: \.self) { source in
                                Button(InputNames.pair(source.language, source.method, state: state, strings: text.strings)) {
                                    if isTable ? tables.copy(to: panel, from: source) : input.copy(to: panel, from: source) {
                                        said = text.strings.format("input.copied",
                                                                   [InputNames.pair(source.language, source.method, state: state, strings: text.strings)])
                                    }
                                }
                            }
                        }
                        .fixedSize()
                    }
                    Spacer()
                    if canReset {
                        Button(text.tr("input.reset")) { confirming = true }
                    }
                }
                if let said { HintText(said) }
            }
            .alert(text.strings.format("input.reset_confirm",
                                       [InputNames.pair(panel.language, panel.method, state: state, strings: text.strings)]),
                   isPresented: $confirming) {
                Button(text.tr("input.reset"), role: .destructive) {
                    if isTable {
                        Task {
                            await tables.reset(panel)
                            said = text.tr("input.reset_done")
                        }
                    } else if input.reset(panel) {
                        said = text.tr("input.reset_done")
                    }
                }
                Button(text.tr("button.cancel"), role: .cancel) {}
            }
        }
    }
}

/// A language's own panel: its punctuation table; Traditional's forms and punctuation presets.
struct InputLanguagePanel: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var input: InputController
    let language: InputLanguage

    var body: some View {
        switch language {
        case .hans, .mixed:
            PunctuationSection(language: .hans)
        case .hant:
            Section {
                VStack(alignment: .leading, spacing: 3) {
                    Picker(text.tr("input.variant"), selection: input.pick("languages.zh_hant.variant")) {
                        // "auto" (the file's default: by the method) is shown with the forms it
                        // gives now, never chosen.
                        if input.value("languages.zh_hant.variant")?.stringValue == "auto" {
                            Text(InputNames.automaticVariantText(input.state.methods, strings: text.strings)).tag("auto")
                        }
                        Text(text.tr("input.variant_generic")).tag("generic")
                        Text(text.tr("input.variant_tw")).tag("tw")
                        Text(text.tr("input.variant_hk")).tag("hk")
                    }
                    HintText(text.tr("input.variant_hint"))
                }
                .searchAnchor("hant-variant")
            }
            PunctuationSection(language: .hant)
        case .english:
            PunctuationSection(language: .english)
        }
    }
}

// MARK: Pinyin and shuangpin

struct PinyinPanel: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var input: InputController
    @EnvironmentObject var schemes: SchemeCatalog
    @EnvironmentObject var manager: SchemeController
    let panel: InputPanel

    private var prefix: String { InputRules.methodPath(panel.language, panel.method ?? "full", "") }

    var body: some View {
        let state = input.state
        let p = prefix
        if panel.method == "shuangpin" {
            let scheme = input.value(p + "shuangpin_scheme")?.stringValue ?? ""
            Section(text.tr("input.group_shuangpin")) {
                VStack(alignment: .leading, spacing: 6) {
                    Picker(text.tr("general.shuangpin_scheme"), selection: input.pick(p + "shuangpin_scheme")) {
                        ForEach(schemes.choices(.shuangpin, configured: scheme, language: text.strings.language), id: \.value) { choice in
                            Text(choice.title.resolve(text.strings)).tag(choice.value)
                        }
                    }
                    SchemeButtons(kind: .shuangpin, path: p + "shuangpin_scheme")
                }
                .searchAnchor("shuangpin-scheme")
                ShuangpinKeyboardView(keyboard: schemes.keyboard)
                    .task(id: scheme) { await schemes.loadKeyboard(scheme) }
                SchemeBlock(kind: .shuangpin, ref: scheme)
            }
        } else {
            let name = InputNames.method(panel.language, panel.method ?? "full", state: state, strings: text.strings)
            Section(name) {
                LabeledContent(text.tr("input.jianpin")) { EmptyView() }
                HintText(text.strings.format("input.jianpin_note", [name]))
            }
        }
        Section(text.tr("input.group_fuzzy")) {
            FuzzyBox(prefix: p)
        }
        Section(text.tr("input.group_aux")) {
            auxRows(p)
        }
        // Issue #96 (Windows 1.9.3): what Tab does while candidates show.
        Section(text.tr("zhuyin.group_choose")) {
            TabKeyRow(path: p + "tab_key").searchAnchor("tab-key")
        }
        Section(text.tr("input.group_mixed")) {
            VStack(alignment: .leading, spacing: 3) {
                Picker(text.tr("input.shift_letter"), selection: input.pick(p + "shift_letter")) {
                    Text(text.tr("input.shift_letter_english")).tag("english")
                    Text(text.tr("input.shift_letter_capital")).tag("capital")
                }
                HintText(text.tr("input.shift_letter_hint"))
            }
            .searchAnchor("shift-letter")
            HintedToggle(title: text.tr("input.english_candidates"), hint: text.tr("input.english_candidates_hint"),
                         isOn: input.flag(p + "mixed_in_chinese"))
                .searchAnchor("english-candidates")
            HintedToggle(title: text.tr("general.english_mixed"), hint: text.tr("general.english_mixed_hint"),
                         isOn: input.flag(p + "mixed_in_sentence"))
                .searchAnchor("english-mixed")
            HintedToggle(title: text.tr("input.mixed_space"), hint: text.tr("input.mixed_space_hint"),
                         isOn: input.flag(p + "mixed_space"))
                .searchAnchor("mixed-space")
        }
    }

    @ViewBuilder private func auxRows(_ p: String) -> some View {
        let on = input.value(p + "aux_code")?.boolValue ?? false
        let scheme = input.value(p + "aux_code_scheme")?.stringValue ?? ""
        HintedToggle(title: text.tr("advanced.aux_code"), hint: text.tr("advanced.aux_code_hint"), isOn: input.flag(p + "aux_code"))
            .searchAnchor("aux-code")
        VStack(alignment: .leading, spacing: 6) {
            Picker(text.tr("advanced.aux_code_scheme"), selection: input.pick(p + "aux_code_scheme")) {
                ForEach(schemes.choices(.aux, configured: scheme, language: text.strings.language), id: \.value) { choice in
                    Text(choice.title.resolve(text.strings)).tag(choice.value)
                }
            }
            if let status = schemes.auxStatus(configured: scheme) { HintText(status.resolve(text.strings)) }
            SchemeButtons(kind: .aux, path: p + "aux_code_scheme")
        }
        .disabled(!on)
        .searchAnchor("aux-scheme")
        if on { SchemeBlock(kind: .aux, ref: scheme) }
        Picker(text.tr("advanced.aux_code_key"), selection: input.pick(p + "aux_code_key")) {
            Text(text.tr("advanced.aux_code_key_backtick")).tag("`")
            Text(text.tr("advanced.aux_code_key_slash")).tag("/")
        }
        .disabled(!input.enabled(p + "aux_code_key"))
        .searchAnchor("aux-key")
        Picker(text.tr("advanced.aux_code_match"), selection: input.pick(p + "aux_code_match")) {
            Text(text.tr("advanced.aux_code_match_last")).tag("last")
            Text(text.tr("advanced.aux_code_match_any")).tag("any")
        }
        .disabled(!input.enabled(p + "aux_code_match"))
        .searchAnchor("aux-match")
        Toggle(text.tr("advanced.aux_code_show"), isOn: input.flag(p + "aux_code_show"))
            .disabled(!input.enabled(p + "aux_code_show"))
            .searchAnchor("aux-show")
        if panel.method == "shuangpin" {
            // Issue #93 (Windows 1.9.1): one letter after the code is an aux code; two, then the
            // gather key, which is never the lead key (its list leaves the lead key out).
            HintedToggle(title: text.tr("input.aux_direct"), hint: text.tr("input.aux_direct_hint"), isOn: input.flag(p + "aux_direct"))
                .disabled(!input.enabled(p + "aux_direct"))
                .searchAnchor("aux-direct")
            // Issue #116 (Windows 1.9.4): the word it gives before the usual first candidate.
            HintedToggle(title: text.tr("input.aux_direct_first"), hint: text.tr("input.aux_direct_first_hint"),
                         isOn: input.flag(p + "aux_direct_first"))
                .disabled(!input.enabled(p + "aux_direct_first"))
                .searchAnchor("aux-direct-first")
            // Issue #96 (Windows 1.9.3): the letter may also follow a syllable inside the sentence. The
            // switch above includes it (Windows 1.9.5).
            if input.value(p + "aux_direct_first") != .bool(true) {
                HintedToggle(title: text.tr("input.aux_direct_sentence"), hint: text.tr("input.aux_direct_sentence_hint"),
                             isOn: input.flag(p + "aux_direct_sentence"))
                    .disabled(!input.enabled(p + "aux_direct_sentence"))
                    .searchAnchor("aux-direct-sentence")
            }
            let lead = input.value(p + "aux_code_key")?.stringValue ?? "`"
            VStack(alignment: .leading, spacing: 3) {
                Picker(text.tr("input.aux_gather_key"), selection: input.pick(p + "aux_gather_key")) {
                    ForEach(InputRules.gatherKeyChoices(lead: lead), id: \.self) { key in
                        Text(text.tr(InputNames.auxKey(key))).tag(key)
                    }
                }
                HintText(text.tr("input.aux_gather_key_hint"))
            }
            .disabled(!input.enabled(p + "aux_gather_key"))
            .searchAnchor("aux-gather")
        }
        LabeledContent {
            Button(text.tr("advanced.aux_code_user_open")) { Task { await schemes.openUserTableFolder() } }
        } label: {
            Text(text.tr("advanced.aux_code_user"))
            Text([schemes.userTableLine(text.strings), text.tr("input.aux_user_hint")].compactMap { $0 }.joined(separator: " "))
                .font(.callout).foregroundStyle(.secondary)
            // The file's format and where it is explained (Windows 1.9.1, input_panels.js in-aux-format).
            Text(text.tr("advanced.aux_code_user_format")).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let url = URL(string: text.tr("advanced.aux_code_user_doc_url")) {
                WebLink(text.tr("advanced.aux_code_user_doc"), destination: url).font(.callout)
            }
        }
        .disabled(!on)
        .searchAnchor("aux-user")
        if let failure = schemes.openFailure { HintText(failure.resolve(text.strings)) }
    }
}

/// "Tab key" of a pinyin method and of jyutping (issue #96): the next candidate, or fixing the
/// highlighted one so that typing goes on after it.
struct TabKeyRow: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var input: InputController
    let path: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Picker(text.tr("input.tab_key"), selection: input.pick(path)) {
                Text(text.tr("input.tab_key_cycle")).tag("cycle")
                Text(text.tr("input.tab_key_lock")).tag("lock")
            }
            HintText(text.tr("input.tab_key_hint"))
        }
    }
}

/// What the chosen scheme says of itself (DESIGN §3.8: the scheme's own block), and the manager.
struct SchemeBlock: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var manager: SchemeController
    let kind: SchemeKind
    let ref: String

    var body: some View {
        let entry = manager.entries(kind).first { $0.ref == ref }
        VStack(alignment: .leading, spacing: 4) {
            if let entry {
                Text(SchemeText.source(entry).resolve(text.strings)).font(.callout).foregroundStyle(.secondary)
                let facts = [("input.scheme_version", entry.version), ("scheme.col_author", entry.author),
                             ("scheme.col_license", entry.license)].filter { !$0.1.isEmpty }
                if !facts.isEmpty {
                    Text(facts.map { $0.0 == "input.scheme_version" ? text.strings.format($0.0, [$0.1]) : "\(text.tr($0.0)) \($0.1)" }
                        .joined(separator: " · "))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button(text.tr("input.scheme_all")) { manager.open(kind) }
                    .disabled(manager.tool == nil)
            }
        }
    }
}

/// A pinyin method's fuzzy pairs (fuzzy_box.js on the method's prefix): the switch, the regions
/// and saved presets, the pairs.
struct FuzzyBox: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var input: InputController
    let prefix: String
    @State private var selection = FuzzySelection()
    @State private var naming = false
    @State private var name = ""

    private var groupsPath: String { prefix + "fuzzy_groups" }
    private var presets: [FuzzyPreset] { FuzzyPreset.list(model.value(ConfigKey("engine.fuzzy_presets"))) }

    var body: some View {
        let groups = input.strings(groupsPath)
        let presets = presets
        let off = !input.enabled(groupsPath)
        let shown = selection.shown(groups: groups, presets: presets)
        Toggle(text.tr("fuzzy.enable"), isOn: input.flag(prefix + "fuzzy_pinyin"))
            .searchAnchor("fuzzy-enable")
        HStack {
            Picker(text.tr("fuzzy.region"), selection: Binding(get: { shown }, set: { choice in
                guard !off, let chosen = selection.choose(choice, groups: input.strings(groupsPath), presets: presets) else { return }
                _ = input.set(groupsPath, .array(chosen.map(JSONValue.string)))
            })) {
                Text(text.tr("fuzzy.region_custom")).tag(FuzzyChoice.custom)
                ForEach(Array(FuzzyRules.regions.enumerated()), id: \.offset) { index, region in
                    Text(text.tr(region.titleKey)).tag(FuzzyChoice.region(index))
                }
                if !presets.isEmpty {
                    Divider()
                    ForEach(presets, id: \.name) { Text($0.name).tag(FuzzyChoice.preset($0.name)) }
                }
            }
            if case .preset(let chosen) = shown {
                Button(text.tr("fuzzy.delete_preset")) {
                    selection.deleted(keeping: groups)
                    _ = model.set("engine.fuzzy_presets", FuzzyRules.json(presets.filter { $0.name != chosen }))
                }
            }
            Button(text.tr("fuzzy.save_preset")) {
                if case .preset(let chosen) = shown { name = chosen } else { name = "" }
                naming = true
            }
            .disabled(naming)
        }
        .disabled(off)
        .searchAnchor("fuzzy-region")
        if naming && !off {
            let note = FuzzyRules.saveNote(name: name, groups: groups, presets: presets)
            HStack {
                TextField(text.tr("fuzzy.preset_name"), text: $name)
                    .onSubmit { save(groups, presets) }
                    .onExitCommand { naming = false }
                Button(text.tr("button.ok")) { save(groups, presets) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!note.canSave)
                Button(text.tr("button.cancel")) { naming = false }
            }
            if let key = note.noteKey {
                HintText(key == "fuzzy.preset_full" ? text.strings.format(key, [String(ConfigSchema.maxFuzzyPresets)]) : text.tr(key))
            }
        }
        HStack(alignment: .top) {
            column(text.tr("fuzzy.initials"), FuzzyLayout.initials)
                .searchAnchor("fuzzy-initials")
            column(text.tr("fuzzy.finals"), FuzzyLayout.finals)
                .searchAnchor("fuzzy-finals")
        }
        .disabled(off)
        HintText(text.tr("fuzzy.hint"))
    }

    private func column(_ title: String, _ groups: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            ForEach(groups, id: \.self) { group in
                Toggle(FuzzyLayout.label(for: group),
                       isOn: input.member(groupsPath, group, order: ConfigSchema.fuzzyGroups) { selection.manual($0) })
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Saved under the typed name (replacing one of that name), and shown as chosen.
    private func save(_ groups: [String], _ presets: [FuzzyPreset]) {
        guard let list = FuzzyRules.saving(name: name, groups: groups, presets: presets),
              let saved = FuzzyPreset.savedName(name) else { return }
        if model.set("engine.fuzzy_presets", FuzzyRules.json(list)) {
            selection.saved(saved)
            naming = false
        }
    }
}

// MARK: Zhuyin, jyutping, English words

struct ZhuyinPanel: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var input: InputController
    let panel: InputPanel

    var body: some View {
        let p = InputRules.methodPath(.hant, "zhuyin", "")
        let layout = input.value(p + "layout")?.stringValue ?? "dachen"
        Section(text.tr("zhuyin.group_keyboard")) {
            VStack(alignment: .leading, spacing: 3) {
                Picker(text.tr("zhuyin.layout"), selection: input.pick(p + "layout")) {
                    ForEach(ZhuyinMethodSettings.layouts, id: \.self) { Text(text.tr(InputNames.zhuyinLayout($0))).tag($0) }
                }
                // The layout's keyboard (Windows zhuyinKeyboard): the keys' symbols and tone marks.
                ShuangpinKeyboardView(keyboard: input.zhuyinKeyboard(layout), labelKey: "zhuyin.layout")
                    .padding(.vertical, 4)
                HintText(text.tr(layout == "pinyin" ? "zhuyin.kbd_note_pinyin"
                                 : layout == "hsu" || layout == "eten26" ? "zhuyin.kbd_note_26" : "zhuyin.kbd_note"))
            }
            .searchAnchor("zy-layout")
        }
        Section(text.tr("zhuyin.group_typing")) {
            segmented("zhuyin.mode", "zhuyin.mode_hint", p + "mode", [("sentence", "zhuyin.mode_sentence"), ("char", "zhuyin.mode_char")])
                .searchAnchor("zy-mode")
            segmented("zhuyin.tone", "zhuyin.tone_hint", p + "tone", [("optional", "zhuyin.tone_optional"), ("required", "zhuyin.tone_required")])
                .searchAnchor("zy-tone")
            HintedToggle(title: text.tr("zhuyin.initials_only"), hint: text.tr("zhuyin.initials_only_hint"), isOn: input.flag(p + "initials_only"))
                .disabled(!input.enabled(p + "initials_only"))
                .searchAnchor("zy-initials")
        }
        Section(text.tr("zhuyin.group_choose")) {
            segmented("zhuyin.select_from", "zhuyin.select_from_hint", p + "select_from",
                      [("before", "zhuyin.select_before"), ("after", "zhuyin.select_after")])
                .searchAnchor("zy-select-from")
            segmented("zhuyin.space", "zhuyin.space_hint", p + "space", [("select", "zhuyin.space_select"), ("commit", "zhuyin.space_commit")])
                .searchAnchor("zy-space")
            segmented("zhuyin.esc", "zhuyin.esc_hint", p + "esc", [("clear", "zhuyin.esc_clear"), ("close", "zhuyin.esc_close")])
                .searchAnchor("zy-esc")
            HintedToggle(title: text.tr("zhuyin.tab_break"), hint: text.tr("zhuyin.tab_break_hint"), isOn: input.flag(p + "tab_break"))
                .searchAnchor("zy-tab-break")
            fixedRow("zhuyin.select_keys", "zhuyin.select_keys_hint")
                .searchAnchor("zy-select-keys")
            fixedRow("input.shift_letter", "zhuyin.shift_letter_fixed")
            HintText(text.tr("zhuyin.display_note"))
        }
        Section(text.tr("input.group_data")) {
            // The source a link, as input_panels.js dataNote (About has the same sources).
            DataLine(text: AboutLinks.dataLineText(text.tr("zhuyin.data_line"), sources: [0]))
        }
    }

    private func segmented(_ title: String, _ hint: String, _ path: String, _ choices: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Picker(text.tr(title), selection: input.pick(path)) {
                ForEach(choices, id: \.0) { Text(text.tr($0.1)).tag($0.0) }
            }
            .pickerStyle(.segmented)
            HintText(text.tr(hint))
        }
    }

    private func fixedRow(_ title: String, _ hint: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(text.tr(title))
            HintText(text.tr(hint))
        }
    }
}

struct JyutpingPanel: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var input: InputController
    let panel: InputPanel

    var body: some View {
        let p = InputRules.methodPath(.hant, "jyutping", "")
        Section(text.tr("jyutping.group_typing")) {
            HintedToggle(title: text.tr("jyutping.initials_only"), hint: text.tr("jyutping.initials_only_hint"),
                         isOn: input.flag(p + "initials_only"))
                .searchAnchor("jp-initials")
            VStack(alignment: .leading, spacing: 3) {
                Picker(text.tr("input.shift_letter"), selection: input.pick(p + "shift_letter")) {
                    Text(text.tr("input.shift_letter_english")).tag("english")
                    Text(text.tr("input.shift_letter_capital")).tag("capital")
                }
                HintText(text.tr("input.shift_letter_hint"))
            }
            TabKeyRow(path: p + "tab_key").searchAnchor("jp-tab-key")
        }
        Section(text.tr("jyutping.group_lazy")) {
            HintedToggle(title: text.tr("jyutping.lazy"), hint: text.tr("jyutping.lazy_hint"), isOn: input.flag(p + "lazy"))
                .searchAnchor("jp-lazy")
            VStack(alignment: .leading, spacing: 6) {
                Text(text.tr("jyutping.pairs")).font(.headline)
                ForEach(JyutpingMethodSettings.allLazyPairs, id: \.self) { pair in
                    Toggle(isOn: input.member(p + "lazy_pairs", pair, order: JyutpingMethodSettings.allLazyPairs)) {
                        Text(text.tr("jyutping.pair_" + pair))
                        Text(text.tr("jyutping.pair_" + pair + "_hint")).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(!input.enabled(p + "lazy_pairs"))
            .searchAnchor("jp-pairs")
        }
        Section(text.tr("jyutping.group_chars")) {
            HintedToggle(title: text.tr("jyutping.colloquial_first"), hint: text.tr("jyutping.colloquial_first_hint"),
                         isOn: input.flag(p + "colloquial_first"))
                .searchAnchor("jp-colloquial")
        }
        Section(text.tr("input.group_data")) {
            DataLine(text: AboutLinks.dataLineText(text.tr("jyutping.data_line"), sources: [1, 2]))
                .searchAnchor("jp-data")
        }
    }
}

struct WordsPanel: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var input: InputController
    let panel: InputPanel

    var body: some View {
        let p = InputRules.methodPath(.english, "words", "")
        Section {
            HintedToggle(title: text.tr("general.english_correction"), hint: text.tr("general.english_correction_hint"),
                         isOn: input.flag(p + "correction"))
                .searchAnchor("english-correction")
            HintedToggle(title: text.tr("general.auto_space"), hint: text.tr("input.auto_space_hint"), isOn: input.flag(p + "auto_space"))
                .searchAnchor("auto-space")
        }
    }
}

/// A panel's data line: the text, its sources links that open in the browser.
struct DataLine: View {
    let text: AttributedString
    var body: some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}
