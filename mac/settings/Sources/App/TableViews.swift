// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A shape-code table's panel on the Languages & input page (Wubi 86, Traditional's built-in tables
// and imported ones), the "Import a table…" sheet and the add-word sheet (issue #76; Windows 1.9.0
// settings/web/input_tables.js). What they do is Core/TableLogic.swift (TableController); every
// row is a path of the page's rules, as on the other panels.

import SwiftUI
import UniformTypeIdentifiers

extension TableController {
    func flag(_ panel: InputPanel, _ field: String) -> Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { self.value(panel, field)?.boolValue ?? false } },
                set: { on in MainActor.assumeIsolated { _ = self.set(panel, field, .bool(on)) } })
    }

    func pick(_ panel: InputPanel, _ field: String) -> Binding<String> {
        Binding(get: { MainActor.assumeIsolated { self.value(panel, field)?.stringValue ?? "" } },
                set: { choice in MainActor.assumeIsolated { _ = self.set(panel, field, .string(choice)) } })
    }

    func length(_ panel: InputPanel) -> Binding<Int> {
        // Nothing chosen (0 is no row) while the table's options are not known.
        Binding(get: { MainActor.assumeIsolated { self.value(panel, "max_code_len")?.intValue ?? 0 } },
                set: { length in MainActor.assumeIsolated { _ = self.set(panel, "max_code_len", .int(length)) } })
    }
}

struct TablePanel: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var input: InputController
    @EnvironmentObject var tables: TableController
    let panel: InputPanel
    @State private var name = ""
    @State private var customKeys = ""
    @State private var leadKey = ""
    @State private var confirmingDelete = false
    @State private var addingWord = false
    @State private var showingWords = false

    var body: some View {
        let state = input.state
        let method = panel.method ?? ""
        let key = TableController.key(panel.language, method)
        let info = tables.infos[key]
        let entry = TableController.entry(state, panel.language, method)
        let wubi = method == "wubi"
        // A table whose options are neither in the settings nor read from its file: nothing to show
        // or change until the helper tells them (TableController.waitsForFileOptions).
        let waiting = tables.waitsForFileOptions(panel)
        Section(text.tr("tables.group_table")) {
            nameRow(entry)
                .searchAnchor("table-name")
            VStack(alignment: .leading, spacing: 3) {
                LabeledContent(text.tr("tables.used_for"), value: text.tr(InputNames.language(panel.language)))
                HintText(text.tr(entry == nil ? "tables.used_for_builtin" : "tables.used_for_hint"))
            }
            sourceRow(entry, info)
                .searchAnchor("table-source")
            if let failure = tables.infoFailures[key] {
                Text(failure.resolve(text.strings)).foregroundStyle(.red)
            } else if waiting {
                HintText(text.tr("mac.tables.options_reading"))
            }
        }
        Section(text.tr("tables.group_length")) {
            VStack(alignment: .leading, spacing: 3) {
                Picker(text.tr("tables.max_code_len"), selection: tables.length(panel)) {
                    ForEach(2...6, id: \.self) { Text(String($0)).tag($0) }
                }
                .disabled(!tables.enabled(panel, "max_code_len"))
                HintText(text.tr(wubi ? "tables.max_code_len_wubi" : "tables.max_code_len_hint"))
            }
            .searchAnchor("table-max-len")
            // Simplified Wubi 86 alone (Windows 1.9.6); on, the four rows below are suspended.
            if panel.language == .hans && wubi {
                HintedToggle(title: text.tr("tables.sentence_input"), hint: text.tr("tables.sentence_input_hint"),
                             isOn: tables.flag(panel, "sentence_input"))
                    .searchAnchor("wubi-sentence")
            }
            HintedToggle(title: text.tr("tables.auto_commit"), hint: text.tr("tables.auto_commit_hint"),
                         isOn: tables.flag(panel, "auto_commit_unique"))
                .disabled(!tables.enabled(panel, "auto_commit_unique"))
                .searchAnchor("wubi-auto-commit")
            HintedToggle(title: text.tr("tables.overflow"), hint: text.tr("tables.overflow_hint"),
                         isOn: tables.flag(panel, "commit_on_overflow"))
                .disabled(!tables.enabled(panel, "commit_on_overflow"))
                .searchAnchor("wubi-overflow")
            HintedToggle(title: text.tr("tables.before_empty"), hint: text.tr("tables.before_empty_hint"),
                         isOn: tables.flag(panel, "commit_before_empty_code"))
                .disabled(!tables.enabled(panel, "commit_before_empty_code"))
                .searchAnchor("table-before-empty")
            VStack(alignment: .leading, spacing: 3) {
                Picker(text.tr("tables.empty_code"), selection: tables.pick(panel, "empty_code")) {
                    Text(text.tr("tables.empty_clear")).tag("clear")
                    Text(text.tr("tables.empty_hint")).tag("hint")
                    Text(text.tr("tables.empty_keep")).tag("keep")
                }
                .pickerStyle(.segmented)
                HintText(text.tr("tables.empty_code_hint"))
            }
            .disabled(!tables.enabled(panel, "empty_code"))
            .searchAnchor("wubi-empty")
        }
        .disabled(waiting)
        Section(text.tr("tables.group_candidates")) {
            selectKeysRows
                .searchAnchor("table-select-keys")
            VStack(alignment: .leading, spacing: 3) {
                Toggle(text.tr("tables.short_first"), isOn: tables.flag(panel, "short_code_first"))
                    .disabled(!tables.enabled(panel, "short_code_first"))
                HintText(text.tr(wubi ? "tables.short_first_wubi"
                                 : TableController.isBuiltinTable(panel.language, method) ? "mac.tables.short_first_builtin"
                                 : "tables.short_first_hint"))
            }
            .searchAnchor("table-short-first")
            VStack(alignment: .leading, spacing: 3) {
                Picker(text.tr("tables.words"), selection: tables.pick(panel, "words")) {
                    Text(text.tr("tables.words_words")).tag("words")
                    Text(text.tr("tables.words_chars")).tag("chars")
                }
                .pickerStyle(.segmented)
                HintText(text.tr("tables.words_hint"))
            }
            .searchAnchor("table-words")
            HintedToggle(title: text.tr("tables.code_hint"), hint: text.tr("tables.code_hint_hint"),
                         isOn: tables.flag(panel, "code_hint"))
                .searchAnchor("wubi-code-hint")
        }
        .disabled(waiting)
        Section(text.tr("tables.group_pinyin")) {
            HintedToggle(title: text.tr("tables.pinyin_lookup"), hint: text.tr("tables.pinyin_lookup_hint"),
                         isOn: tables.flag(panel, "pinyin_lookup"))
                .searchAnchor("table-pinyin")
            VStack(alignment: .leading, spacing: 3) {
                LabeledContent(text.tr("tables.pinyin_key")) {
                    TextField(text.tr("tables.pinyin_key"), text: $leadKey)
                        .labelsHidden()
                        .frame(width: 40)
                        .onSubmit { saveLeadKey() }
                }
                HintText(text.tr("tables.pinyin_key_hint"))
            }
            .disabled(!tables.enabled(panel, "pinyin_lookup_key"))
            .searchAnchor("table-pinyin-key")
        }
        .disabled(waiting)
        Section(text.tr("tables.group_make")) {
            makeRows(info)
                .searchAnchor("table-make")
        }
        if let notice = tables.notice {
            Section { Text(notice.resolve(text.strings)).textSelection(.enabled) }
        }
        EmptyView()
            .task(id: key) {
                tables.notice = nil
                syncFields()
                await tables.load(panel)
                syncFields()
            }
            .onChange(of: input.state) { _, _ in syncFields() }
            .onChange(of: tables.infos) { _, _ in syncFields() }
            .alert(text.strings.format("tables.delete_confirm", [entry?.value(at: ["name"])?.stringValue ?? ""]),
                   isPresented: $confirmingDelete) {
                Button(text.tr("tables.delete_ok"), role: .destructive) { Task { await tables.delete(panel) } }
                Button(text.tr("button.cancel"), role: .cancel) {}
            }
            .sheet(isPresented: $addingWord) { TableAddWordSheet(panel: panel, tables: tables, text: text) }
    }

    @ViewBuilder private func nameRow(_ entry: JSONValue?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if entry != nil {
                LabeledContent(text.tr("tables.name")) {
                    TextField(text.tr("tables.name"), text: $name)
                        .labelsHidden()
                        .frame(maxWidth: 240)
                        .onSubmit { saveName() }
                }
                HintText(text.tr("tables.name_hint"))
            } else {
                LabeledContent(text.tr("tables.name"),
                               value: InputNames.method(panel.language, panel.method ?? "", state: input.state, strings: text.strings))
                HintText(text.tr("tables.name_builtin"))
            }
        }
    }

    @ViewBuilder private func sourceRow(_ entry: JSONValue?, _ info: TableInfo?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            let entries = text.strings.format("tables.entries", [String(info?.entries ?? 0)])
            if let entry {
                let file = String((entry.value(at: ["file"])?.stringValue ?? "").split(separator: "/").last ?? "")
                LabeledContent(text.tr("tables.source_file"), value: text.strings.format("tables.file_line", [file, entries]))
            } else {
                LabeledContent(text.tr("tables.source_file"),
                               value: info.map { _ in text.strings.format("tables.builtin_line", [entries]) }
                                   ?? text.tr("tables.builtin_line_plain"))
            }
            if info?.missing == true { Text(text.tr("tables.file_missing")).foregroundStyle(.red) }
            HStack {
                if entry != nil {
                    Button(text.tr("tables.reimport")) { chooseFileToReimport() }
                }
                Menu(text.tr("tables.export")) {
                    Button(text.tr("tables.export_tsv")) { chooseExportFile(original: false) }
                    if entry != nil {
                        Button(text.tr("tables.export_original")) { chooseExportFile(original: true) }
                    }
                }
                .fixedSize()
                if entry != nil {
                    Button(text.tr("tables.delete"), role: .destructive) { confirmingDelete = true }
                }
            }
            .disabled(tables.tool == nil || tables.busy || info == nil)
        }
    }

    @ViewBuilder private var selectKeysRows: some View {
        VStack(alignment: .leading, spacing: 3) {
            Picker(text.tr("tables.select_keys"), selection: tables.pick(panel, "select_keys")) {
                Text(text.tr("tables.keys_digits")).tag("digits")
                Text(text.tr("tables.keys_space_digits")).tag("space_digits")
                Text(text.tr("tables.keys_custom")).tag("custom")
            }
            HintText(text.tr("tables.select_keys_hint"))
            LabeledContent(text.tr("tables.select_keys_custom")) {
                TextField(text.tr("tables.select_keys_custom"), text: $customKeys)
                    .labelsHidden()
                    .frame(width: 140)
                    .onSubmit { saveCustomKeys() }
            }
            HintText(text.tr("tables.select_keys_custom_hint"))
        }
    }

    @ViewBuilder private func makeRows(_ info: TableInfo?) -> some View {
        let method = panel.method ?? ""
        let list = tables.words[TableController.key(panel.language, method)]
        VStack(alignment: .leading, spacing: 6) {
            if info?.hasRule == true {
                Text(text.tr("tables.make_auto"))
                HintText(text.tr("tables.make_auto_hint"))
            }
            HintText(text.tr(info?.hasRule != true ? "tables.rule_none" : method == "wubi" ? "tables.rule_wubi" : "tables.rule_schema"))
            LabeledContent(text.tr("tables.my_words")) {
                Text(info.map { $0.words == 0 && list?.isEmpty != false ? text.tr("tables.my_words_none")
                    : text.strings.format("tables.my_words_count", [String(list?.count ?? $0.words)]) } ?? "")
            }
            HStack {
                Button(text.tr("tables.add_word")) { addingWord = true }
                Button(text.tr("tables.my_words")) {
                    showingWords.toggle()
                    if showingWords { Task { await tables.loadWords(panel) } }
                }
            }
            .disabled(tables.tool == nil || info == nil)
            if showingWords, let list {
                ForEach(list, id: \.self) { word in
                    HStack {
                        Text(word.text)
                        Text(word.code).foregroundStyle(.secondary).monospaced()
                        Spacer()
                        Button(text.tr("tables.delete_word")) { Task { await tables.deleteWord(panel, word) } }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(text.strings.format("tables.delete_word_label", [word.text]))
                    }
                }
            }
        }
    }

    private func syncFields() {
        name = InputRules.importedName(input.state.methods, panel.language, panel.method ?? "") ?? ""
        customKeys = tables.value(panel, "select_keys_custom")?.stringValue ?? ""
        leadKey = tables.value(panel, "pinyin_lookup_key")?.stringValue ?? ""
    }

    private func saveName() {
        if !tables.set(panel, "name", .string(name.trimmingCharacters(in: .whitespaces))) { syncFields() }
    }

    /// Custom keys filled in: the select keys become the custom ones (input_tables.js).
    private func saveCustomKeys() {
        let keys = customKeys.trimmingCharacters(in: .whitespaces)
        guard tables.set(panel, "select_keys_custom", .string(keys)) else { return syncFields() }
        if !keys.isEmpty { tables.set(panel, "select_keys", .string("custom")) }
    }

    private func saveLeadKey() {
        if !tables.set(panel, "pinyin_lookup_key", .string(leadKey)) { syncFields() }
    }

    private func chooseFileToReimport() {
        guard let url = TableFilePicker.pick(title: text.tr("tables.pick_title")) else { return }
        Task { await tables.reimport(panel, file: url) }
    }

    private func chooseExportFile(original: Bool) {
        let save = NSSavePanel()
        save.title = text.tr("tables.export_title")
        save.nameFieldStringValue = tables.exportName(panel, original: original)
        save.canCreateDirectories = true
        if !original, let type = UTType(filenameExtension: "tsv", conformingTo: .data) { save.allowedContentTypes = [type] }
        guard save.runModal() == .OK, let url = save.url else { return }
        Task { await tables.export(panel, original: original, to: url) }
    }
}

/// The open panel of a table file: any file (a table's extension says little: .txt, .cin, .yaml,
/// .mb, none).
enum TableFilePicker {
    @MainActor
    static func pick(title: String) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowsOtherFileTypes = true
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }
}

/// "Import a table…" under a Chinese language's methods.
struct TableImportLink: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var tables: TableController
    let language: InputLanguage

    var body: some View {
        HStack {
            Button(text.tr("tables.import_link")) { tables.startImport(language) }
                .buttonStyle(.link)
                .disabled(tables.tool == nil)
            HintText(text.strings.format("tables.import_link_hint", [text.tr(InputNames.language(language))]))
        }
        .padding(.leading, 22)
    }
}

/// The import sheet, on the page as a whole.
struct TableImportDialogs: ViewModifier {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var tables: TableController

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { tables.importDraft != nil },
                                           set: { shown in if !shown { tables.cancelImport() } })) {
            TableImportSheet(tables: tables, text: text)
        }
    }
}

struct TableImportSheet: View {
    @ObservedObject var tables: TableController
    @ObservedObject var text: Localizer

    var body: some View {
        let draft = tables.importDraft
        let language = draft?.language ?? .hans
        let languageName = text.tr(InputNames.language(language))
        VStack(alignment: .leading, spacing: 10) {
            Text(text.strings.format("tables.import_title", [languageName])).font(.title3.bold())
            HintText(text.strings.format("tables.import_lead", [languageName]))
            Text(text.tr("tables.step_file")).font(.headline)
            HStack {
                Button(text.tr("tables.pick_file")) {
                    if let url = TableFilePicker.pick(title: text.tr("tables.pick_title")) { Task { await tables.pick(url) } }
                }
                .disabled(draft?.running == true)
                Text(draft?.file?.lastPathComponent ?? text.tr("tables.no_file")).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            HintText(text.tr("tables.formats"))
            Text(text.tr("tables.step_preview")).font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    if let preview = draft?.preview {
                        TablePreviewView(preview: preview, language: language, text: text)
                    } else if draft?.running == true {
                        ProgressView().controlSize(.small)
                    }
                    if let failure = draft?.failure {
                        Text(failure.resolve(text.strings)).foregroundStyle(.red).textSelection(.enabled)
                        TableWarnings(texts: draft?.failureNotes ?? [], text: text)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 140, maxHeight: 260)
            Text(text.tr("tables.step_name")).font(.headline)
            TextField(text.tr("tables.name_from_file"),
                      text: Binding(get: { tables.importDraft?.name ?? "" }, set: { tables.importDraft?.name = $0 }))
            HintText(text.tr("tables.rights"))
            HStack {
                if draft?.running == true && draft?.preview != nil {
                    ProgressView().controlSize(.small)
                    Text(text.tr("tables.importing")).foregroundStyle(.secondary)
                }
                Spacer()
                Button(text.tr("button.cancel"), role: .cancel) { tables.cancelImport() }
                    .keyboardShortcut(.cancelAction)
                Button(text.tr("tables.import_ok")) {
                    let name = text.tr("tables.default_name")
                    Task { await tables.confirmImport(defaultName: name) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft?.preview == nil || draft?.running == true)
            }
        }
        .padding(20)
        .frame(width: 560)
    }
}

/// What the helper read of the file: the facts, the first lines, the lines it skipped.
struct TablePreviewView: View {
    let preview: TablePreview
    let language: InputLanguage
    @ObservedObject var text: Localizer

    var body: some View {
        let formatKey = ["rime": "tables.format_rime", "cin": "tables.format_cin", "plain": "tables.format_plain",
                         "fcitx": "tables.format_fcitx", "ibus": "tables.format_ibus", "yong": "tables.format_yong",
                         "jidian": "tables.format_jidian"][preview.format]
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
            row("tables.pv_format", (formatKey.map { text.tr($0) } ?? preview.format)
                + (preview.encoding.isEmpty ? "" : " · " + preview.encoding.uppercased()))
            row("tables.pv_alphabet", preview.alphabet)
            row("tables.pv_max_len", String(preview.maxCodeLen))
            row("tables.pv_entries", String(preview.entries))
            if !preview.selkey.isEmpty { row("tables.pv_selkey", preview.selkey) }
            if !preview.extraSelect.isEmpty { row("tables.pv_extra_select", preview.extraSelect.joined(separator: "  ")) }
            row("tables.pv_rule", text.tr(preview.hasRule ? "tables.pv_rule_yes" : "tables.pv_rule_no"))
        }
        Text(text.tr("tables.pv_head")).font(.callout.bold())
        Text(preview.headLines.map { $0.replacingOccurrences(of: "\t", with: "  ") }.joined(separator: "\n"))
            .font(.callout.monospaced()).textSelection(.enabled)
        // The words look like the other script than the language's.
        if !preview.scriptLanguage.isEmpty, preview.scriptLanguage != language.id {
            Text(text.strings.format("tables.pv_script", [text.tr(preview.scriptLanguage == "zh_hant" ? "tables.script_hant" : "tables.script_hans"),
                                                         String(preview.scriptPercent), text.tr(InputNames.language(language))]))
                .foregroundStyle(.orange)
        }
        TableWarnings(texts: preview.skipped.texts(refused: false), text: text)
    }

    private func row(_ key: String, _ value: String) -> some View {
        GridRow {
            Text(text.tr(key)).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled)
        }
    }
}

/// What was left out of a file, a line for each.
struct TableWarnings: View {
    let texts: [LocalText]
    @ObservedObject var text: Localizer

    var body: some View {
        ForEach(Array(texts.enumerated()), id: \.offset) { _, warning in
            Text(warning.resolve(text.strings)).foregroundStyle(.orange).textSelection(.enabled)
        }
    }
}

/// "Add word…": the word, and a code (empty: the table's rule's, shown as the placeholder).
struct TableAddWordSheet: View {
    let panel: InputPanel
    @ObservedObject var tables: TableController
    @ObservedObject var text: Localizer
    @Environment(\.dismiss) private var dismiss
    @State private var word = ""
    @State private var code = ""
    @State private var ruleCode = ""
    @State private var failure: LocalText?
    @State private var adding = false

    var body: some View {
        let name = InputNames.method(panel.language, panel.method ?? "", state: tables.input.state, strings: text.strings)
        VStack(alignment: .leading, spacing: 10) {
            Text(text.strings.format("tables.add_word_title", [name])).font(.title3.bold())
            TextField(text.tr("tables.add_word_text"), text: $word)
            TextField(ruleCode.isEmpty ? text.tr("tables.add_word_code") : ruleCode, text: $code)
                .monospaced()
            HintText(ruleCode.isEmpty ? text.tr("tables.add_word_hint") : text.strings.format("tables.add_word_rule", [ruleCode]))
            if let failure { Text(failure.resolve(text.strings)).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(text.tr("button.cancel"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(text.tr("tables.add_word_ok")) {
                    adding = true
                    Task {
                        failure = await tables.addWord(panel, text: word.trimmingCharacters(in: .whitespaces),
                                                       code: code.trimmingCharacters(in: .whitespaces))
                        adding = false
                        if failure == nil { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(word.trimmingCharacters(in: .whitespaces).isEmpty || adding)
            }
        }
        .padding(20)
        .frame(width: 380)
        .task(id: word) {
            // The rule's code, a moment after the typing stops.
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return }
            ruleCode = await tables.ruleCode(panel, text: word.trimmingCharacters(in: .whitespaces))
        }
    }
}
