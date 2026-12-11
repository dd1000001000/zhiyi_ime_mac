// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Quick phrases page: the switches here, the list and its editor in PhraseViews.swift.

import SwiftUI

struct PhrasesPage: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer

    var body: some View {
        PageScaffold(title: text.tr("nav.phrases")) {
            Section(text.tr("phrases.card")) {
                Toggle(text.tr("phrases.enable"), isOn: model.boolBinding("phrases.enable"))
                    .searchAnchor("phrases-enable")
                Toggle(text.tr("phrases.builtin_date"), isOn: model.boolBinding("phrases.builtin_date"))
                    .disabled(!model.isEnabled("phrases.builtin_date"))
                    .searchAnchor("phrases-builtin")
                Toggle(text.tr("phrases.builtin_time"), isOn: model.boolBinding("phrases.builtin_time"))
                    .disabled(!model.isEnabled("phrases.builtin_time"))
                Toggle(text.tr("phrases.builtin_week"), isOn: model.boolBinding("phrases.builtin_week"))
                    .disabled(!model.isEnabled("phrases.builtin_week"))
            }
            // The list and Add, Import, Export, Clear (PhraseViews.swift; Core/PhrasesLogic.swift).
            PhrasesSection()
        }
        .modifier(PhraseDialogs())
    }
}
