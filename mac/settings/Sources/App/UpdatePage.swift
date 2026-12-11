// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Updates page (settings/editor_update_panel.cc). The reminder switch is here; the version, the
// check and the new version are UpdateViews.swift, what they do Core/UpdateLogic.swift. The switch
// also decides whether the language packs are checked when the window opens, so it is here in a
// build without releases of its own too; its title therefore promises no new version of the
// application (ui.mac.*.json replaces it), and the line under it says what is checked.

import SwiftUI

struct UpdatePage: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var updates: UpdateController

    var body: some View {
        PageScaffold(title: text.tr("nav.update")) {
            Section(text.tr("update.card")) {
                // Not before the input method has answered.
                if model.loadState == .ready {
                    HintedToggle(title: text.tr("update.notify"), hint: updates.notifyHint.resolve(text.strings),
                                 isOn: model.boolBinding("update.notify"))
                        .searchAnchor("update-notify")
                }
                UpdateCheckRows()
            }
            NewVersionSection()
        }
    }
}
