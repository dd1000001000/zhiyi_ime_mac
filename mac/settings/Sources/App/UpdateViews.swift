// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Updates page's version line, check button and new version, and the reminder shown over any
// page. What they do is Core/UpdateLogic.swift.

import SwiftUI

/// The current version, "Check now" and what came of it.
struct UpdateCheckRows: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var updates: UpdateController

    var body: some View {
        Text(text.format("update.current", [updates.currentVersion]))
            .searchAnchor("update-check")
        if updates.isAvailable {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Button(text.tr("update.check")) { updates.check() }
                    .disabled(updates.activity != .idle)
                if let status = updates.status { HintText(status.resolve(text.strings)) }
            }
        } else {
            HintText(text.tr("mac.update.unavailable"))
        }
    }
}

/// The new version with its notes; nothing while there is none.
struct NewVersionSection: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var updates: UpdateController

    var body: some View {
        if let release = updates.release {
            Section {
                HStack {
                    Text(title(of: release)).font(.headline)
                    Spacer()
                    if let page = updates.releasePage { WebLink(text.tr("update.view_release"), destination: page) }
                }
                ScrollView {
                    Text(notes(of: release))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 140)
                HStack(spacing: 12) {
                    Button(text.tr(updates.activity == .downloading ? "update.cancel" : "update.install")) { updates.press() }
                        .buttonStyle(.borderedProminent)
                        .disabled(updates.activity == .checking || updates.activity == .starting)
                    if updates.activity == .downloading {
                        ProgressView(value: Double(min(updates.done, release.size)), total: Double(release.size))
                    } else {
                        HintText(text.tr("update.install_hint"))
                    }
                }
            }
        }
    }

    private func title(of release: UpdateRelease) -> String {
        let title = text.format("update.available", [release.version])
        return release.published.isEmpty ? title : title + " · " + release.published
    }

    private func notes(of release: UpdateRelease) -> String {
        let notes = release.notes(for: text.strings.language)
        return notes.isEmpty ? text.tr("update.no_notes") : notes
    }
}

/// The reminder after a check on opening: Update now, later, or skip this version. Each button moves
/// the controller on before it returns (README.md "Alerts").
struct UpdatePromptAlert: ViewModifier {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var updates: UpdateController
    @EnvironmentObject var router: Router

    func body(content: Content) -> some View {
        content
            .alert(title, isPresented: asking, actions: {
                Button(text.tr("update.install")) {
                    router.select(.update)
                    updates.updateNow()
                }
                .keyboardShortcut(.defaultAction)
                Button(text.tr("update.prompt_later"), role: .cancel) { updates.later() }
                Button(text.tr("update.prompt_skip")) { updates.skip() }
            }, message: { Text(message) })
    }

    private var title: String {
        text.format("update.prompt_main", [updates.prompt?.version ?? "", updates.currentVersion])
    }

    private var message: String {
        let notes = updates.prompt?.notes(for: text.strings.language) ?? ""
        if notes.isEmpty { return text.tr("update.no_notes") }
        return notes.count > UpdateController.promptNotesLimit ? notes.prefix(UpdateController.promptNotesLimit) + "…" : notes
    }

    private var asking: Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { updates.prompt != nil } }, set: { _ in })
    }
}
