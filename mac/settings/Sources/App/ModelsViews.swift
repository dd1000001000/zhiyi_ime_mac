// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The parts of the Models page that are not one control: what custom models receive, each row's
// context number and explanation, the installed plugins with their buttons and status, and the
// page's questions. What they show and do is Core/ModelsLogic.swift (ModelsController). Every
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

/// Under a row's menu: what the row is, and how much text before the caret its model gets.
struct RoleDetails: View {
    let role: ModelRole
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var models: ModelsController

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let key = role.contextKey {
                ContextField(key: key, title: text.tr(role.titleKey))
            }
            ForEach(Array(models.rowNotes(role).enumerated()), id: \.offset) { _, note in
                HintText(note.resolve(text.strings))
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

/// Download the chosen model, replace or keep both, delete, and what did not work.
struct ModelsDialogs: ViewModifier {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var packs: PackController
    @EnvironmentObject var models: ModelsController

    func body(content: Content) -> some View {
        content
            .alert(question.title, isPresented: asksDownload, actions: {
                Button(text.tr("learning.download")) { models.answerDownload(download: true) }
                Button(text.tr("offline.import")) { chooseOfflineModel() }
                Button(text.tr("button.cancel"), role: .cancel) { models.answerDownload(download: false) }
            }, message: { Text(question.message) })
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

    /// The file panel comes after the alert has gone (as BackupViews.swift does).
    private func chooseOfflineModel() {
        guard let asked = models.takeDownload() else { return }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let panel = NSOpenPanel()
                panel.message = text.tr("offline.pick_title")
                panel.canChooseFiles = true
                panel.canChooseDirectories = false
                panel.allowsMultipleSelection = false
                panel.allowedContentTypes = [.zip, .json]
                if panel.runModal() == .OK, let url = panel.url {
                    models.fetch(asked.role, asked.value, file: url)
                }
            }
        }
    }

    private var question: PromptText {
        guard let question = models.question else { return PromptText("") }
        if let title = question.title {
            return PromptText(title.resolve(text.strings) + "\n\n" + question.text.resolve(text.strings))
        }
        return PromptText(question.text.resolve(text.strings))
    }

    private var failure: PromptText { PromptText(models.failure?.resolve(text.strings) ?? "") }

    private var asksDownload: Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated {
            if case .download? = models.question?.kind { return true }
            return false
        } }, set: { _ in })
    }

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
