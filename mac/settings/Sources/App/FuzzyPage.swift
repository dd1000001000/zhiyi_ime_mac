// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Fuzzy pinyin page: the switch, the list of regions and saved presets (FuzzyViews.swift),
// and the pairs. A pair checked by hand makes the list say Custom, even when the checks then are a
// region's (fuzzy.js: only the list chooses a region), so the page keeps the list's selection.

import SwiftUI

struct FuzzyPage: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    /// What the list shows; the pairs' checks tell it of a change by hand.
    @State private var selection = FuzzySelection()

    private func column(_ title: String, _ groups: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            ForEach(groups, id: \.self) { group in
                Toggle(FuzzyLayout.label(for: group), isOn: model.memberBinding("engine.fuzzy_groups", member: group) { selection.manual($0) })
                    .disabled(!model.isEnabled("engine.fuzzy_groups"))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        PageScaffold(title: text.tr("nav.fuzzy")) {
            Section {
                Toggle(text.tr("fuzzy.enable"), isOn: model.boolBinding("engine.fuzzy_pinyin"))
                    .searchAnchor("fuzzy-enable")
                FuzzyPresetSection(selection: selection)
                HStack(alignment: .top) {
                    column(text.tr("fuzzy.initials"), FuzzyLayout.initials)
                        .searchAnchor("fuzzy-initials")
                    column(text.tr("fuzzy.finals"), FuzzyLayout.finals)
                        .searchAnchor("fuzzy-finals")
                }
                HintText(text.tr("fuzzy.hint"))
            }
        }
    }
}
