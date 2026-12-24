// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The backup card of the Dictionaries page (settings/editor_backup.cc): Export… and Import…. What
// they do is Core/UserFilesLogic.swift (BackupController); this file shows the file dialogs and the
// questions. Every question is a `.alert(` whose `isPresented:` is `shows(.<case>)` of the
// controller's prompt, and each of its buttons moves the prompt on before it returns (none leaves
// it as it was, not even for the moment until a Task runs: `answer`):
// Tests/UserFilesViewTests.swift reads this file and checks which controller call each question's
// buttons make, so keep that shape; Tests/alerts/ clicks them in a window that is never shown.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The title of a question (its first paragraph) and the rest.
struct PromptText {
    let title: String
    let message: String

    init(_ text: String) {
        if let split = text.range(of: "\n\n") {
            title = String(text[..<split.lowerBound])
            message = String(text[split.upperBound...])
        } else {
            title = text
            message = ""
        }
    }
}

struct BackupSection: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var backup: BackupController
    @EnvironmentObject var router: Router

    var body: some View {
        Section(text.tr("backup.card")) {
            HintText(text.tr("backup.hint"))
                .searchAnchor("backup")
            HStack {
                Button(text.tr("backup.export")) { startExport() }
                Button(text.tr("backup.import")) { chooseBackupToImport() }
                if backup.busy {
                    ProgressView().controlSize(.small)
                    Text(text.tr("mac.working")).foregroundStyle(.secondary)
                }
            }
            .disabled(backup.busy)
        }
        .alert(prompt.title, isPresented: shows(.askPlugins), actions: {
            Button(text.tr("backup.plugins_with")) { exportChoosing(plugins: true) }
            Button(text.tr("backup.plugins_without")) { exportChoosing(plugins: false) }
            Button(text.tr("button.cancel"), role: .cancel) { backup.prompt = nil }
        }, message: { Text(prompt.message) })
        .alert(prompt.title, isPresented: shows(.confirmImport), actions: {
            Button(text.tr("mac.backup.import_button")) { backup.confirmImport() }
            Button(text.tr("button.cancel"), role: .cancel) { backup.cancelImport() }
        }, message: { Text(prompt.message) })
        .alert(prompt.title, isPresented: shows(.backupFirst), actions: {
            Button(text.tr("mac.backup.backup_first_button")) { chooseBackupBeforeImport() }
            Button(text.tr("mac.backup.import_without_button")) { answer { await backup.importWithoutBackup() } }
            Button(text.tr("button.cancel"), role: .cancel) { backup.cancelImport() }
        }, message: { Text(prompt.message) })
        .alert(prompt.title, isPresented: shows(.backupLeftOut), actions: {
            Button(text.tr("backup.import_do")) { answer { await backup.importWithoutBackup() } }
            Button(text.tr("button.cancel"), role: .cancel) { backup.cancelImport() }
        }, message: { Text(prompt.message) })
        .alert(prompt.title, isPresented: shows(.exported), actions: {
            Button(text.tr("mac.backup.show_in_finder")) { showExported() }
            Button(text.tr("button.ok"), role: .cancel) { backup.prompt = nil }
        }, message: { Text(prompt.message) })
        .alert(prompt.title, isPresented: shows(.imported), actions: {
            Button(text.tr("button.ok"), role: .cancel) { backup.prompt = nil; backup.askForMissingPacks() }
        }, message: { Text(prompt.message) })
        .alert(prompt.title, isPresented: shows(.packsMissing), actions: {
            Button(text.tr("mac.backup.open_learning_button")) { openLearning() }
            Button(text.tr("mac.backup.not_now_button"), role: .cancel) { backup.prompt = nil }
        }, message: { Text(prompt.message) })
        .alert(prompt.title, isPresented: shows(.failed), actions: {
            Button(text.tr("button.ok"), role: .cancel) { backup.prompt = nil }
        }, message: { Text(prompt.message) })
    }

    private enum Kind { case askPlugins, confirmImport, backupFirst, backupLeftOut, exported, imported, packsMissing, failed }

    private func kind(of prompt: BackupController.Prompt) -> Kind {
        switch prompt {
        case .askPlugins: return .askPlugins
        case .confirmImport: return .confirmImport
        case .backupFirst: return .backupFirst
        case .backupLeftOut: return .backupLeftOut
        case .exported: return .exported
        case .imported: return .imported
        case .packsMissing: return .packsMissing
        case .failed: return .failed
        }
    }

    /// A button whose work is waited for: the question is left first, here and now. A prompt that
    /// still names the question after the click makes SwiftUI ask it again, and the alert of a
    /// result that comes while it does so is never presented.
    private func answer(_ work: @escaping @MainActor () async -> Void) {
        backup.prompt = nil
        Task { await work() }
    }

    /// Shown while the prompt is of `kind`. Every button sets the prompt itself, so the dismissal
    /// the alert reports changes nothing.
    private func shows(_ wanted: Kind) -> Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { backup.prompt.map { kind(of: $0) == wanted } ?? false } },
                set: { _ in })
    }

    private var prompt: PromptText {
        switch backup.prompt {
        case let .askPlugins(size)?: return PromptText(text.format("backup.plugins_size", named: ["size": size]))
        case let .confirmImport(question)?: return PromptText(question.resolve(text.strings))
        case .backupFirst?: return PromptText(text.tr("mac.backup.backup_first"))
        case let .backupLeftOut(question)?: return PromptText(question.resolve(text.strings))
        case let .exported(path, problems)?:
            return PromptText(UserFileMessages.with(problems, under: "backup.export_left_out",
                                                    .key("backup.exported", named: ["path": .literal(path)])).resolve(text.strings))
        case .imported?: return PromptText(backup.importedMessage.resolve(text.strings))
        case let .packsMissing(question)?: return PromptText(question.resolve(text.strings))
        case let .failed(reason)?: return PromptText(reason.resolve(text.strings))
        case nil: return PromptText("")
        }
    }

    // MARK: File dialogs

    private func savePanel() -> NSSavePanel {
        let panel = NSSavePanel()
        let folder = backup.startFolder
        panel.title = text.tr("mac.backup.save_title")
        panel.directoryURL = folder
        panel.nameFieldStringValue = backup.proposedName(prefix: text.tr("backup.file_prefix"), in: folder)
        panel.canCreateDirectories = true
        if let type = UTType(filenameExtension: BackupOps.fileExtension, conformingTo: .data) {
            panel.allowedContentTypes = [type]
        }
        return panel
    }

    /// Export…: the plugins question first when they are big (BackupController.beginExport), else
    /// the save dialog.
    private func startExport() {
        Task {
            if await backup.beginExport() { chooseExportFile() }
        }
    }

    /// The plugins question answered: it is left first, then the save dialog.
    private func exportChoosing(plugins: Bool) {
        backup.choosePlugins(plugins)
        DispatchQueue.main.async {
            MainActor.assumeIsolated { chooseExportFile() }
        }
    }

    private func chooseExportFile() {
        let panel = savePanel()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await backup.export(to: url) }
    }

    private func chooseBackupToImport() {
        let panel = NSOpenPanel()
        panel.title = text.tr("backup.pick_file")
        panel.directoryURL = backup.startFolder
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await backup.beginImport(from: url) }
    }

    /// Back Up First…: the prompt is left first (the import waits in the controller), then the save
    /// dialog; cancelling it cancels the import (editor_backup.cc).
    private func chooseBackupBeforeImport() {
        backup.prompt = nil
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let panel = savePanel()
                if panel.runModal() == .OK, let url = panel.url {
                    Task { await backup.backUpFirst(to: url) }
                } else {
                    backup.cancelImport()
                }
            }
        }
    }

    /// The Learning page, where the missing packs are downloaded.
    private func openLearning() {
        backup.prompt = nil
        router.select(.learning)
    }

    private func showExported() {
        if case let .exported(path, _)? = backup.prompt {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        }
        backup.prompt = nil
    }
}
