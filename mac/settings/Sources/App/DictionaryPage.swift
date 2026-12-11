// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Dictionaries page. The backup card is BackupViews.swift.

import SwiftUI

struct DictionaryPage: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @State private var confirmClear = false
    @State private var clearedNotice = false

    var body: some View {
        PageScaffold(title: text.tr("nav.dictionary")) {
            Section(text.tr("dictionary.card")) {
                HintedToggle(title: text.tr("dictionary.learning"), hint: text.tr("dictionary.learning_hint"),
                             isOn: model.boolBinding("engine.candidate_learning"))
                    .searchAnchor("learning")
                Button(text.tr("dictionary.clear")) { confirmClear = true }
                    .searchAnchor("clear-learning")
                if clearedNotice { HintText(text.tr("dictionary.clear_done")) }
            }
            // Export… and Import… (BackupViews.swift; what they do: Core/UserFilesLogic.swift).
            BackupSection()
        }
        .confirmationDialog(text.tr("dictionary.clear_confirm"), isPresented: $confirmClear, titleVisibility: .visible) {
            Button(text.tr("dictionary.clear"), role: .destructive) {
                Task { if await model.perform(.clearLearningData) { clearedNotice = true } }
            }
            Button(text.tr("button.cancel"), role: .cancel) {}
        }
    }
}
