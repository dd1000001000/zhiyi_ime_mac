// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The "Data" card of the General page (settings/editor_data_folder.cc): where the input method
// keeps the user's data, Change… and Default. What they do is Core/DataFolder.swift
// (DataFolderFlow); this file shows the folder dialog and the questions. Every question is an
// `.alert(` whose `isPresented:` follows the flow's phase, and each of its buttons moves the flow on
// before it returns (none leaves it as it was, not even until a Task runs).

import AppKit
import SwiftUI

/// The title of a question (its first paragraph) and the rest (as the alerts of the other cards).
struct DataFolderPrompt {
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

struct DataFolderCard: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var packs: PackController
    @StateObject private var flow: DataFolderFlow

    /// `flow`: the card's own; alert-tests passes one it can drive.
    init(flow: @autoclosure @escaping () -> DataFolderFlow = DataFolderFlow()) {
        _flow = StateObject(wrappedValue: flow())
    }

    var body: some View {
        Section(text.tr("input.group_data")) {
            LabeledContent(text.tr("general.data_location")) {
                Text(shownPath)
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            .searchAnchor("data-location")
            HintText(hint)
            // Above the buttons: the card ends a page that scrolls, so a text added under them
            // would appear below what the window shows.
            if !flow.notices.isEmpty {
                Text(flow.notices.map { text.format($0.key, $0.args) }.joined(separator: "\n\n"))
                    .foregroundStyle(flow.noticeIsProblem ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Not while a language pack or a model is being written into the folder (a check for
            // updates writes nothing and does not count).
            if packs.isBusy { HintText(text.tr("mac.learning.busy_no_move")) }
            HStack {
                Button(text.tr("general.data_change")) { chooseFolder() }
                Button(text.tr("general.data_default")) { Task { await flow.choose(folder: nil) } }
                    .disabled(!flow.canChooseDefault)
                if flow.isMoving || flow.phase == .checking {
                    ProgressView().controlSize(.small)
                }
                if flow.isMoving {
                    Text(text.format(flow.progress.key, flow.progress.args)).foregroundStyle(.secondary)
                }
            }
            .disabled(!flow.canChange || packs.isBusy)
        }
        .task {
            flow.attach(model.backend)
            await flow.refresh()
        }
        .alert(prompt.title, isPresented: shows(.confirm), actions: {
            Button(text.tr("button.ok")) { confirmMove() }
            Button(text.tr("button.cancel"), role: .cancel) { flow.cancel() }
        }, message: { Text(prompt.message) })
        .alert(prompt.title, isPresented: shows(.chooseMode), actions: {
            Button(text.tr("mac.general.data_use_existing")) { flow.chooseMode(.useExisting) }
            Button(text.tr("mac.general.data_replace")) { flow.chooseMode(.replace) }
            Button(text.tr("button.cancel"), role: .cancel) { flow.cancel() }
        }, message: { Text(prompt.message) })
    }

    /// The folder in use; a chosen folder that is not there now is shown as Windows does (the hint
    /// says the default is used meanwhile).
    private var shownPath: String {
        guard let info = flow.info else { return "" }
        return info.pointerUnavailable && !info.pointedPath.isEmpty ? info.pointedPath : info.path
    }

    private var hint: String {
        if let info = flow.info, info.pointerUnavailable {
            return text.format("general.data_unavailable", [info.defaultPath])
        }
        return text.tr("general.data_hint")
    }

    private enum Kind { case confirm, chooseMode }

    /// Shown while the phase is of `kind`. Every button moves the phase itself, so the dismissal
    /// the alert reports changes nothing.
    private func shows(_ wanted: Kind) -> Binding<Bool> {
        Binding(get: {
            MainActor.assumeIsolated {
                switch flow.phase {
                case .confirm: return wanted == .confirm
                case .chooseMode: return wanted == .chooseMode
                default: return false
                }
            }
        }, set: { _ in })
    }

    private var prompt: DataFolderPrompt {
        switch flow.phase {
        case let .confirm(check, mode):
            let question = DataFolderText.confirmation(check, current: flow.info?.path ?? "", mode: mode)
            return DataFolderPrompt(text.format(question.key, question.args))
        case let .chooseMode(check):
            return DataFolderPrompt(text.format("mac.general.data_existing", [check.target]))
        default:
            return DataFolderPrompt("")
        }
    }

    /// OK of the confirmation: the flow leaves the question first, then asks for the move. A phase
    /// that still names the question while the answer is waited for gets it asked again at the next
    /// redraw, and a second OK would ask for the move twice.
    private func confirmMove() {
        guard let confirmed = flow.takeConfirmation() else { return }
        Task { await flow.move(confirmed) }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.message = text.tr("general.data_pick")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if let start = DataFolderFlow.panelStartFolder(current: flow.info?.path) {
            panel.directoryURL = start
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await flow.choose(folder: url.path) }
    }
}
