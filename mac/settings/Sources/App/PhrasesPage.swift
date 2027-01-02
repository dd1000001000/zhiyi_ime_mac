// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Quick phrases page: the switches here, the list and its editor in PhraseViews.swift.

import SwiftUI

struct PhrasesPage: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var router: Router

    var body: some View {
        PageScaffold(title: text.tr("nav.phrases")) {
            Section(text.tr("nav.phrases")) {
                Toggle(text.tr("phrases.enable"), isOn: model.boolBinding("phrases.enable"))
                    .searchAnchor("phrases-enable")
                HintedToggle(title: text.tr("phrases.builtin_date"), hint: text.tr("phrases.date_hint"),
                             isOn: model.boolBinding("phrases.builtin_date"))
                    .disabled(!model.isEnabled("phrases.builtin_date"))
                    .searchAnchor("phrases-builtin")
                Toggle(text.tr("phrases.builtin_time"), isOn: model.boolBinding("phrases.builtin_time"))
                    .disabled(!model.isEnabled("phrases.builtin_time"))
                Toggle(text.tr("phrases.builtin_week"), isOn: model.boolBinding("phrases.builtin_week"))
                    .disabled(!model.isEnabled("phrases.builtin_week"))
            }
            // The list and Add, Import, Export, Clear (PhraseViews.swift; Core/PhrasesLogic.swift).
            PhrasesSection()
            // Alternatives of words are kept with the word lists.
            Section(text.tr("followers.title")) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(text.tr("wordlists.card_imported"))
                        HintText(text.tr("followers.hint"))
                    }
                    Spacer()
                    Button(text.tr("wlgroup.manage")) { router.show(.wordlists, anchor: "group-filter") }
                }
                .searchAnchor("phrases-followers")
            }
        }
        .modifier(PhraseDialogs())
    }
}
