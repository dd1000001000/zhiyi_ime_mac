// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Advanced page.

import SwiftUI

struct AdvancedPage: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer

    var body: some View {
        PageScaffold(title: text.tr("nav.advanced")) {
            Section(text.tr("advanced.card")) {
                HintedToggle(title: text.tr("advanced.u_mode"), hint: text.tr("advanced.u_mode_hint"),
                             isOn: model.boolBinding("advanced.u_mode"))
                HintedToggle(title: text.tr("advanced.v_mode"), hint: text.tr("advanced.v_mode_hint"),
                             isOn: model.boolBinding("advanced.v_mode"))
            }
            PunctuationSection()
        }
        .modifier(PunctuationDialogs())
    }
}
