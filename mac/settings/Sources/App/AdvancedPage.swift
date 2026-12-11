// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Advanced page.

import SwiftUI

struct AdvancedPage: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var schemes: SchemeCatalog
    @EnvironmentObject var router: Router

    var body: some View {
        PageScaffold(title: text.tr("nav.advanced")) {
            Section(text.tr("advanced.card")) {
                HintedToggle(title: text.tr("advanced.u_mode"), hint: text.tr("advanced.u_mode_hint"),
                             isOn: model.boolBinding("advanced.u_mode"))
                    .searchAnchor("u-mode")
                HintedToggle(title: text.tr("advanced.v_mode"), hint: text.tr("advanced.v_mode_hint"),
                             isOn: model.boolBinding("advanced.v_mode"))
                    .searchAnchor("v-mode")
            }
            // The switch and the scheme are on the General page; how a code is typed is here.
            Section(text.tr("advanced.aux_code_card")) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        HintText(text.tr("advanced.aux_code_moved"))
                        Button(text.tr("nav.general")) { router.select(.general) }.buttonStyle(.link).font(.callout)
                    }
                    HintText(text.tr("advanced.aux_code_hint"))
                }
                Picker(text.tr("advanced.aux_code_key"), selection: model.choiceBinding("advanced.aux_code_key")) {
                    Text(text.tr("advanced.aux_code_key_backtick")).tag("`")
                    Text(text.tr("advanced.aux_code_key_slash")).tag("/")
                }
                .searchAnchor("aux-key")
                Picker(text.tr("advanced.aux_code_match"), selection: model.choiceBinding("advanced.aux_code_match")) {
                    Text(text.tr("advanced.aux_code_match_last")).tag("last")
                    Text(text.tr("advanced.aux_code_match_any")).tag("any")
                }
                .searchAnchor("aux-match")
                Toggle(text.tr("advanced.aux_code_show"), isOn: model.boolBinding("advanced.aux_code_show"))
                    .disabled(!model.isEnabled("advanced.aux_code_show"))
                    .searchAnchor("aux-show")
                LabeledContent {
                    Button(text.tr("advanced.aux_code_user_open")) { Task { await schemes.openUserTableFolder() } }
                } label: {
                    Text(text.tr("advanced.aux_code_user"))
                    if let status = schemes.userTableStatus {
                        Text(status.resolve(text.strings)).font(.callout).foregroundStyle(.secondary)
                    }
                }
                .searchAnchor("aux-user")
                if let failure = schemes.openFailure { HintText(failure.resolve(text.strings)) }
            }
            PunctuationSection()
        }
        .modifier(PunctuationDialogs())
        .task { await schemes.load() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await schemes.load() }
        }
    }
}
