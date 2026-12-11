// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The phrase list of the Quick phrases page (settings/editor_phrase_panel.cc): Add, Import, Export,
// Clear, the list with Edit and Remove, and the dialog that adds or edits one phrase. What they do
// is Core/PhrasesLogic.swift (PhrasesController). As in BackupViews.swift every question is an
// `.alert(` with `isPresented: shows(.<case>)` whose buttons each move the prompt on before they
// return, Tests/PhraseViewTests.swift reads this file to check what each button calls, and
// Tests/alerts/ clicks them.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct PhrasesSection: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var phrases: PhrasesController

    var body: some View {
        Section {
            HStack {
                Button(text.tr("phrases.add")) { phrases.beginAdd() }
                    .disabled(!phrases.canChange)
                Button(text.tr("phrases.import")) { chooseFileToImport() }
                    .disabled(!phrases.canChange)
                Menu(text.tr("phrases.export")) {
                    ForEach(PhraseExportFormat.allCases, id: \.self) { format in
                        Button(text.tr(format.titleKey)) { chooseExportFile(format) }
                    }
                }
                .fixedSize()
                .disabled(!phrases.canExport)
                Button(text.tr("phrases.clear")) { phrases.askClear() }
                    .disabled(!phrases.canChange || phrases.phrases.isEmpty)
                if phrases.busy {
                    ProgressView().controlSize(.small)
                    Text(text.tr("mac.working")).foregroundStyle(.secondary)
                }
            }
            .searchAnchor("phrases-list")
            if let blocked = phrases.blocked {
                Text(blocked.resolve(text.strings))
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let key = phrases.emptyTextKey {
                HintText(text.tr(key))
            }
            ForEach(Array(phrases.rows.enumerated()), id: \.offset) { index, phrase in
                HStack {
                    Text(PhraseMessages.row(phrase).resolve(text.strings))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer()
                    Button(text.tr("phrases.edit")) { phrases.beginEdit(index) }
                        .disabled(!phrases.canChange)
                    Button(text.tr("phrases.remove")) { phrases.askRemove(index) }
                        .disabled(!phrases.canChange)
                }
            }
            if phrases.hasMore {
                HintText(text.format("phrases.more", named: ["count": String(phrases.phrases.count)]))
            }
        }
    }

    private func chooseFileToImport() {
        let panel = NSOpenPanel()
        panel.title = text.tr("phrases.pick_file")
        panel.message = text.tr("phrases.filter_all")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await phrases.importFile(url) }
    }

    private func chooseExportFile(_ format: PhraseExportFormat) {
        let panel = NSSavePanel()
        panel.title = text.tr("phrases.export_title")
        panel.message = text.tr(format.titleKey)
        panel.nameFieldStringValue = format.fileName
        panel.canCreateDirectories = true
        if let type = UTType(filenameExtension: format.fileExtension, conformingTo: .data) {
            panel.allowedContentTypes = [type]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await phrases.export(to: url, format: format) }
    }
}

/// The reading of the file, the Add / Edit dialog and the questions of the phrase list. On the page
/// as a whole, not on the list's section: its rows come and go as the page scrolls.
struct PhraseDialogs: ViewModifier {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var phrases: PhrasesController

    func body(content: Content) -> some View {
        content
            .task { await phrases.load() }
            // The file may have been edited by hand, or the data folder moved, while away.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { await phrases.load() }
            }
            .sheet(isPresented: showsEditor) {
                PhraseEditorSheet(phrases: phrases, text: text)
            }
            .alert(prompt.title, isPresented: shows(.confirmRemove), actions: {
                Button(text.tr("phrases.remove"), role: .destructive) { removeAsked() }
                Button(text.tr("button.cancel"), role: .cancel) { phrases.prompt = nil }
            }, message: { Text(prompt.message) })
            .alert(prompt.title, isPresented: shows(.confirmClear), actions: {
                Button(text.tr("phrases.clear"), role: .destructive) { clearAsked() }
                Button(text.tr("button.cancel"), role: .cancel) { phrases.prompt = nil }
            }, message: { Text(prompt.message) })
            .alert(prompt.title, isPresented: shows(.notice), actions: {
                Button(text.tr("button.ok"), role: .cancel) { phrases.prompt = nil }
            }, message: { Text(prompt.message) })
            .alert(prompt.title, isPresented: shows(.failed), actions: {
                Button(text.tr("button.ok"), role: .cancel) { phrases.prompt = nil }
            }, message: { Text(prompt.message) })
    }

    private var showsEditor: Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { phrases.editor != nil } },
                set: { shown in MainActor.assumeIsolated { if !shown { phrases.cancelEditor() } } })
    }

    private enum Kind { case confirmRemove, confirmClear, notice, failed }

    private func kind(of prompt: PhrasesController.Prompt) -> Kind {
        switch prompt {
        case .confirmRemove: return .confirmRemove
        case .confirmClear: return .confirmClear
        case .notice: return .notice
        case .failed: return .failed
        }
    }

    /// A button whose work is waited for: the question is left first (BackupViews.swift, `answer`).
    private func answer(_ work: @escaping @MainActor () async -> Void) {
        phrases.prompt = nil
        Task { await work() }
    }

    /// Shown while the prompt is of `kind`; every button sets the prompt itself.
    private func shows(_ wanted: Kind) -> Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { phrases.prompt.map { kind(of: $0) == wanted } ?? false } },
                set: { _ in })
    }

    private var prompt: PromptText {
        switch phrases.prompt {
        case let .confirmRemove(_, question)?, let .confirmClear(_, question)?, let .notice(question)?,
             let .failed(question)?:
            return PromptText(question.resolve(text.strings))
        case nil:
            return PromptText("")
        }
    }

    /// Remove of the phrase the question names.
    private func removeAsked() {
        guard case let .confirmRemove(target, _)? = phrases.prompt else { return }
        answer { await phrases.remove(target) }
    }

    /// Clear of the phrases the question counts.
    private func clearAsked() {
        guard case let .confirmClear(asked, _)? = phrases.prompt else { return }
        answer { await phrases.clear(asked) }
    }
}

/// Add a phrase / Edit the phrase: the letters, the place in the candidate window, the phrase.
struct PhraseEditorSheet: View {
    @ObservedObject var phrases: PhrasesController
    @ObservedObject var text: Localizer

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text.tr(adding ? "phrases.dialog_add" : "phrases.dialog_edit")).font(.title2.bold())
            Text(text.tr("phrases.code_label"))
            TextField("", text: code)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .accessibilityLabel(text.tr("phrases.code_label"))
            Text(text.tr("phrases.position_label"))
            Picker(text.tr("phrases.position_label"), selection: position) {
                ForEach(1...CustomPhrases.maxPosition, id: \.self) { Text(String($0)).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            Text(text.tr("phrases.text_label"))
            if phrases.editor?.multiline == true {
                TextEditor(text: phraseText)
                    .font(.body)
                    .autocorrectionDisabled()
                    .frame(height: 96)
                    .border(.separator)
                    .accessibilityLabel(text.tr("phrases.text_label"))
            } else {
                TextField("", text: phraseText)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .accessibilityLabel(text.tr("phrases.text_label"))
            }
            if let failure = phrases.editor?.failure {
                Text(failure.resolve(text.strings))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(text.tr("phrases.cancel")) { phrases.cancelEditor() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(phrases.busy)
                Button(text.tr(adding ? "phrases.add" : "phrases.save")) { Task { await phrases.saveEditor() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(phrases.busy || phrases.editor?.canSave != true)
            }
            .padding(.top, 8)
        }
        .padding(20)
        .frame(width: 440)
    }

    private var adding: Bool { phrases.editor?.original == nil }

    private var code: Binding<String> {
        Binding(get: { MainActor.assumeIsolated { phrases.editor?.code ?? "" } },
                set: { new in MainActor.assumeIsolated { codeTyped(new) } })
    }

    private func codeTyped(_ new: String) {
        let next = PhraseDraft.edited(phrases.editor?.code ?? "", to: new)
        let typed = PhraseDraft.lowercased(new)
        guard next != typed else {
            phrases.editor?.code = next
            return
        }
        // Cut at the limit. A value the box already had would leave the cut letters in it, so it is
        // first given what was typed and the limited value a turn later.
        phrases.editor?.code = typed
        let draft = phrases.editor?.id
        DispatchQueue.main.async {
            if phrases.editor?.id == draft && phrases.editor?.code == typed { phrases.editor?.code = next }
        }
    }

    private var position: Binding<Int> {
        Binding(get: { MainActor.assumeIsolated { phrases.editor?.position ?? 1 } },
                set: { new in MainActor.assumeIsolated { phrases.editor?.position = new } })
    }

    private var phraseText: Binding<String> {
        Binding(get: { MainActor.assumeIsolated { phrases.editor?.text ?? "" } },
                set: { new in MainActor.assumeIsolated { phrases.editor?.text = new } })
    }
}
