// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Privacy page.

import AppKit
import SwiftUI

struct PrivacyPage: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @State private var confirmCollect = false
    @State private var confirmDelete = false
    @State private var deletedNotice = false

    var body: some View {
        PageScaffold(title: text.tr("nav.privacy")) {
            Section(text.tr("privacy.card_program")) {
                HintedToggle(title: text.tr("privacy.experience"), hint: text.tr("privacy.what"),
                             isOn: model.boolBinding("privacy.experience_program"))
                    .searchAnchor("experience")
                // Turning the input log on asks first (ControlRules.needsConfirmation); agreeing
                // also joins the program (ConfigRules).
                HintedToggle(title: text.tr("privacy.collect_input"), hint: text.tr("privacy.input_what"),
                             isOn: model.boolBinding("privacy.collect_input", confirm: { confirmCollect = true }))
                    .searchAnchor("collect-input")
                HintText(text.tr("privacy.local"))
                if let url = URL(string: text.tr("privacy.doc_url")) {
                    WebLink(text.tr("privacy.doc_link"), destination: url)
                }
            }
            Section(text.tr("privacy.card_records")) {
                HStack {
                    Button(text.tr("privacy.open_logs")) {
                        Task { await model.openLogFolder { NSWorkspace.shared.open($0) } }
                    }
                    Button(text.tr("privacy.delete_logs")) {
                        deletedNotice = false
                        confirmDelete = true
                    }
                }
                .searchAnchor("records")
                if deletedNotice { HintText(text.tr("privacy.deleted")) }
                HintText(text.tr("mac.diag.privacy_note"))
            }
        }
        .confirmationDialog(text.tr("privacy.input_confirm"), isPresented: $confirmCollect, titleVisibility: .visible) {
            Button(text.tr("button.ok")) { model.set("privacy.collect_input", .bool(true)) }
            Button(text.tr("button.cancel"), role: .cancel) {}
        }
        .confirmationDialog(text.tr("privacy.delete_confirm"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(text.tr("privacy.delete_logs"), role: .destructive) {
                Task { if await model.perform(.deleteExperienceRecords) { deletedNotice = true } }
            }
            Button(text.tr("button.cancel"), role: .cancel) {}
        }
    }
}
