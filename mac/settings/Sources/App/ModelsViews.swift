// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The parts of the Models page that are not one control: what custom models receive, each row with
// its context number, explanation and what cannot work now ("Fix", "Go"), the "Now using" line of the
// Learning and Voice input pages, the installed plugins with their buttons and status, and the page's
// questions. What they show and do is Core/ModelsLogic.swift (ModelsController). Every
// question is an `.alert(` whose `isPresented:` follows the controller and whose buttons each move
// it on. There is no button here that allows a plugin: the input method asks in its own window.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// What a plugin is sent, the document, where plugins do not apply, and why they cannot run.
struct ModelsIntro: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var models: ModelsController
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text.tr("models.privacy"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(expanded ? nil : 3)
                .fixedSize(horizontal: false, vertical: true)
            Button(text.tr(expanded ? "web.show_less" : "web.show_more")) { expanded.toggle() }
                .buttonStyle(.link)
        }
        .searchAnchor("models-privacy")
        HintText(text.tr("mac.models.terminals"))
        if let url = URL(string: text.tr("plugins.doc_url")) {
            WebLink(text.tr("plugins.doc_link"), destination: url)
        }
        if !models.service.available {
            ModelsWarning(text: ModelRules.unavailable(models.service.reason).resolve(text.strings))
        }
        if let problem = models.problem {
            Text(problem.resolve(text.strings))
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ModelsWarning: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(.callout)
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A row of "Which model to use" (paintRow of models.js): its menu, or the one choice's name when
/// there is nothing to choose between, or "No usable model" (R1).
struct ModelRoleRow: View {
    let role: ModelRole
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var models: ModelsController

    var body: some View {
        let row = models.row(role)
        if row.none || row.plain {
            LabeledContent(text.tr(role.titleKey)) {
                Text(row.none ? text.tr("models.none_usable")
                              : (row.items.first { $0.value == row.value }?.title ?? row.text).resolve(text.strings))
                    .foregroundStyle(row.none ? .secondary : .primary)
            }
        } else {
            Picker(text.tr(role.titleKey), selection: model.roleBinding(role.pluginKey.description)) {
                ForEach(row.items) { Text($0.title.resolve(text.strings)).tag($0.value) }
            }
            .disabled(!model.isEnabled(role.pluginKey.description))
        }
    }
}

/// Lines that say what cannot work now, each with "Fix" or "Go" (ModelRowNote).
struct ModelRowNotes: View {
    let role: ModelRole
    let notes: [ModelRowNote]
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var router: Router
    @EnvironmentObject var models: ModelsController

    var body: some View {
        ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
            HStack(alignment: .firstTextBaseline) {
                Label(note.text.resolve(text.strings), systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                Spacer()
                switch note.action {
                case .fix?:
                    Button(text.tr("models.fix_choice")) { models.fix(role) }
                        .disabled(models.busy)
                case let .go(page, anchor)?:
                    Button(text.tr("models.go")) { router.show(page, anchor: anchor) }
                case nil:
                    EmptyView()
                }
            }
        }
    }
}

/// "Now using: X [Change model]" on the Learning and Voice input pages (paintUsing of
/// model_cards.js), what the choice cannot do, and what last changed by itself (a fallback, a
/// download that is not chosen yet).
struct ModelUsingLine: View {
    let role: ModelRole
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var router: Router
    @EnvironmentObject var models: ModelsController

    var body: some View {
        HStack {
            Text(models.usingText(role).resolve(text.strings)).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(text.tr("models.change_model")) { router.show(.models, anchor: "model-" + role.rawValue) }
        }
        ModelRowNotes(role: role, notes: models.usingHints(role))
        if let feature = role.feature, let note = models.featureNotes[feature] {
            ModelRowNotes(role: role, notes: [note])
        }
    }
}

/// The General page's line under the suggestion switches (general.js, Windows 1.8.2): which model
/// ranks, composes and suggests next words, and a plugin that ranks or composes, which the switches
/// above do not cover. "Change model" opens the Models page at its first row.
struct LayaUsingLine: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var router: Router
    @EnvironmentObject var models: ModelsController

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(models.usingLaya.resolve(text.strings)).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(text.tr("models.change_model")) { router.show(.models, anchor: "model-rank") }
            }
            if let note = models.pluginOwnsLaya { HintText(note.resolve(text.strings)) }
        }
    }
}

/// Under a row's menu: what the row is, how much text before the caret its model gets, and for
/// translation and voice what cannot work now and where that is fixed.
struct RoleDetails: View {
    let role: ModelRole
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var models: ModelsController

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let key = role.contextKey {
                ContextField(key: key, title: text.tr(role.titleKey))
                    .disabled(models.row(role).none)
            }
            ForEach(Array(models.rowNotes(role).enumerated()), id: \.offset) { _, note in
                HintText(note.resolve(text.strings))
            }
            ModelRowNotes(role: role, notes: models.rowWarnings(role))
            if let feature = role.feature, let note = models.featureNotes[feature] {
                ModelRowNotes(role: role, notes: [note])
            }
        }
        .padding(.leading, 16)
    }
}
/// context.<role>: typed digits are taken when the box is left or Return is pressed.
struct ContextField: View {
    let key: ConfigKey
    let title: String
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @State private var typed = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text(text.tr("models.context")).font(.callout)
            TextField("", text: $typed)
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(width: 64)
                .focused($focused)
                .onSubmit(commit)
                .accessibilityLabel(title + " " + text.tr("models.context"))
            Text(text.tr("models.context_unit")).font(.callout)
            Spacer()
        }
        .onAppear { typed = String(value) }
        .onChange(of: value) { _, now in typed = String(now) }
        .onChange(of: focused) { _, now in if !now { commit() } }
        .onDisappear(perform: commit)
    }

    private var value: Int { model.int(key.description) }

    private func commit() {
        let number = ModelRules.contextValue(typed, previous: value)
        if number != value { _ = model.request(key.description, .int(number)) }
        typed = String(number)
    }
}

/// What the numbers mean, and what a plugin that cannot answer leaves.
struct ModelUseNotes: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var models: ModelsController

    var body: some View {
        HintText(text.tr("models.context_hint"))
            .searchAnchor("model-context")
        if let fallback = models.fallbackText { HintText(fallback.resolve(text.strings)) }
    }
}

// MARK: The installed models

struct InstalledModels: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var models: ModelsController

    var body: some View {
        VStack(spacing: 2) {
            ForEach(models.installedRows) { InstalledModelRowView(row: $0, chosen: $0.id == models.selected) }
        }
        HStack {
            Button(text.tr("models.import")) { chooseZip() }
                .disabled(!models.canImport)
            Button(text.tr("models.delete")) { models.askDelete() }
                .disabled(!models.canDelete)
            Button(text.tr("plugins.reload")) { Task { await models.reloadPlugins() } }
                .disabled(!models.canReload)
            Button(text.tr(models.details?.id == models.selected ? "mac.models.hide_details" : "mac.models.details")) {
                if models.details?.id == models.selected {
                    models.hideDetails()
                } else {
                    Task { await models.showDetails() }
                }
            }
            .disabled(!models.canInspect)
            Spacer()
        }
        HStack {
            Button(text.tr("plugins.open_folder")) { Task { await models.openPluginsFolder() } }
            Button(text.tr("plugins.open_data_folder")) { models.openDataFolder() }
                .disabled(!models.canOpenData)
            if models.needsVoiceConfirmation {
                Button(text.tr("models.confirm_voice")) { Task { await models.confirmVoice() } }
                    .disabled(models.busy)
            }
            Spacer()
        }
        ModelsActivity()
        if let note = models.note {
            Text(note.resolve(text.strings))
                .font(.callout)
                .foregroundStyle(models.noteIsError ? Color.orange : Color.primary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(models.statusLines.enumerated()), id: \.offset) { _, line in
                HintText(line.resolve(text.strings))
            }
        }
        .textSelection(.enabled)
        if let details = models.details, details.id == models.selected {
            PluginDetailsView(details: details)
        }
    }

    private func chooseZip() {
        let panel = NSOpenPanel()
        panel.message = text.tr("models.import")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.zip]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await models.importPlugin(url) }
    }
}

struct InstalledModelRowView: View {
    let row: InstalledModelRow
    let chosen: Bool
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var models: ModelsController

    var body: some View {
        Button {
            models.select(row.id)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(row.name.resolve(text.strings)).lineLimit(1).truncationMode(.middle)
                    if !row.version.isEmpty {
                        Text(row.version).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if row.isInvalid {
                        Text(text.tr("plugins.state_invalid")).font(.callout).foregroundStyle(.red)
                    }
                }
                if !row.isInvalid {
                    labelled("models.col_caps", list(row.capabilities))
                    labelled("models.col_used", row.usedFor.isEmpty ? row.unused.resolve(text.strings) : list(row.usedFor))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
            .background(chosen ? Color.accentColor.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func list(_ items: [LocalText]) -> String {
        items.map { $0.resolve(text.strings) }.joined(separator: text.tr("mac.models.list_separator"))
    }

    private func labelled(_ key: String, _ value: String) -> some View {
        Text(text.format("mac.models.labelled", [text.tr(key), value]))
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A job under way: an import's progress, or the input method's question on screen.
struct ModelsActivity: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var models: ModelsController

    var body: some View {
        if models.waiting {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(text.tr("mac.models.waiting")).fixedSize(horizontal: false, vertical: true)
            }
        } else if let importing = models.importing {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(importing.done > 0 ? text.format("models.importing_mb", [String(importing.done / (1024 * 1024))])
                                        : text.tr("models.importing"))
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if models.busy {
            ProgressView().controlSize(.small)
        }
    }
}

/// What the input method found in the plugin: what would run, its files and its code signature.
struct PluginDetailsView: View {
    let details: PluginDetails
    @EnvironmentObject var text: Localizer

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !details.summary.isEmpty {
                Text(SkinRules.oneLine(details.summary)).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            line("mac.models.command", details.command)
            line("mac.models.folder", details.folder)
            if !details.environment.isEmpty { line("plugins.consent_env", details.environment.joined(separator: "\n")) }
            line("mac.models.files", text.format("mac.models.files_value", [String(details.files), ModelRules.sizeText(details.bytes)]))
            ForEach(Array(ModelRules.signature(details).enumerated()), id: \.offset) { _, part in
                HintText(part.resolve(text.strings))
            }
            HintText(text.tr(details.granted ? "mac.models.consent_granted" : "mac.models.consent_needed"))
        }
        .textSelection(.enabled)
    }

    private func line(_ key: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(text.tr(key)).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(.callout, design: .monospaced)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: Questions

/// Replace or keep both, delete, and what did not work.
struct ModelsDialogs: ViewModifier {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var packs: PackController
    @EnvironmentObject var models: ModelsController

    func body(content: Content) -> some View {
        content
            .alert(question.title, isPresented: asksExists, actions: {
                Button(text.tr("web.replace"), role: .destructive) { models.answerExists("replace") }
                Button(text.tr("web.keep_both")) { models.answerExists("keep_both") }
                Button(text.tr("button.cancel"), role: .cancel) { models.answerExists(nil) }
            }, message: { Text(question.message) })
            .alert(question.title, isPresented: asksDelete, actions: {
                Button(text.tr("models.delete"), role: .destructive) { models.answerDelete(true) }
                Button(text.tr("button.cancel"), role: .cancel) { models.answerDelete(false) }
            }, message: { Text(question.message) })
            .alert(failure.title, isPresented: failed, actions: {
                Button(text.tr("button.ok"), role: .cancel) { models.failure = nil }
            }, message: { Text(failure.message) })
    }

    private var question: PromptText {
        guard let question = models.question else { return PromptText("") }
        if let title = question.title {
            return PromptText(title.resolve(text.strings) + "\n\n" + question.text.resolve(text.strings))
        }
        return PromptText(question.text.resolve(text.strings))
    }

    private var failure: PromptText { PromptText(models.failure?.resolve(text.strings) ?? "") }

    private var asksExists: Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated {
            if case .exists? = models.question?.kind { return true }
            return false
        } }, set: { _ in })
    }

    private var asksDelete: Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated {
            if case .delete? = models.question?.kind { return true }
            return false
        } }, set: { _ in })
    }

    private var failed: Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { models.failure != nil } }, set: { _ in })
    }
}
