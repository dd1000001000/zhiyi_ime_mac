// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Fuzzy pinyin page.

import SwiftUI

struct FuzzyPage: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer

    private func column(_ title: String, _ groups: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            ForEach(groups, id: \.self) { group in
                Toggle(FuzzyLayout.label(for: group), isOn: model.memberBinding("engine.fuzzy_groups", member: group))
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
