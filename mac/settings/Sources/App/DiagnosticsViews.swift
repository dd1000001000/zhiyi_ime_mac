// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The diagnostics card of the About page: collect, the list of what would be saved, "Save…" and
// where it went. What goes in is Core/DiagnosticsCollector.swift.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct DiagnosticsSection: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var diagnostics: DiagnosticsController

    var body: some View {
        Section(text.tr("mac.diag.card")) {
            HintText(text.tr("mac.diag.hint"))
                .searchAnchor("diagnostics")
            switch diagnostics.state {
            case .idle:
                Button(text.tr("mac.diag.export")) { Task { await diagnostics.prepare() } }
                    .disabled(!diagnostics.isAvailable)
            case .collecting:
                HStack {
                    ProgressView().controlSize(.small)
                    Text(text.tr("mac.diag.collecting")).foregroundStyle(.secondary)
                    Spacer()
                    Button(text.tr("button.cancel")) { diagnostics.cancel() }
                }
            case let .ready(bundle):
                Text(text.tr("mac.diag.list"))
                ForEach(bundle.entries, id: \.name) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(entry.name).font(.system(.body, design: .monospaced))
                            Spacer()
                            Text(ByteCountFormatter.string(fromByteCount: Int64(entry.data.count), countStyle: .file))
                                .foregroundStyle(.secondary)
                        }
                        HintText(text.tr(entry.kind.textKey))
                    }
                }
                HintText(text.tr("mac.diag.never"))
                if let failure = diagnostics.failure {
                    Text(failure.resolve(text.strings)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button(text.tr("mac.diag.save")) { chooseFile() }
                    Button(text.tr("button.cancel")) { diagnostics.cancel() }
                    if diagnostics.saving { ProgressView().controlSize(.small) }
                }
            case let .saved(path):
                Text(text.format("mac.diag.saved", [path])).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(text.tr("mac.backup.show_in_finder")) {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                    }
                    Button(text.tr("button.ok")) { diagnostics.cancel() }
                }
            }
        }
    }

    private func chooseFile() {
        let panel = NSSavePanel()
        panel.title = text.tr("mac.diag.save_title")
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        panel.nameFieldStringValue = diagnostics.proposedName()
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [.zip]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await diagnostics.save(to: url) }
    }
}
