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
    @State private var deleteFailed = false
    @State private var confirmClearProfile = false
    @State private var profileCleared = false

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
            // Issue #78: the Profile page's counts. Off keeps them; the button clears them through the
            // input method (it is the one that writes the file).
            Section(text.tr("privacy.card_profile")) {
                HintedToggle(title: text.tr("profile.enabled"), hint: text.tr("privacy.profile_what"),
                             isOn: model.boolBinding("profile.enabled"))
                    .searchAnchor("profile-stats")
                Button(text.tr("privacy.clear_profile"), role: .destructive) {
                    profileCleared = false
                    confirmClearProfile = true
                }
                if profileCleared { HintText(text.tr("privacy.profile_cleared")) }
            }
            Section(text.tr("privacy.card_records")) {
                HintedToggle(title: text.tr("privacy.trace"), hint: text.tr("privacy.trace_what"),
                             isOn: model.traceBinding("diagnostics.trace_mode"))
                    .searchAnchor("diagnostic-log")
                HStack {
                    Button(text.tr("privacy.open_logs")) {
                        Task { await model.openLogFolder { NSWorkspace.shared.open($0) } }
                    }
                    Button(text.tr("privacy.delete_logs")) {
                        deletedNotice = false
                        deleteFailed = false
                        confirmDelete = true
                    }
                }
                .searchAnchor("records")
                if deletedNotice { HintText(text.tr("privacy.deleted")) }
                // (which file and why: the window's message)
                if deleteFailed { HintText(text.tr("privacy.delete_failed")) }
                HintText(text.tr("mac.diag.privacy_note"))
            }
        }
        .confirmationDialog(text.tr("privacy.input_confirm"), isPresented: $confirmCollect, titleVisibility: .visible) {
            Button(text.tr("button.ok")) { model.set("privacy.collect_input", .bool(true)) }
            Button(text.tr("button.cancel"), role: .cancel) {}
        }
        .confirmationDialog(text.tr("privacy.delete_confirm"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(text.tr("privacy.delete_logs"), role: .destructive) {
                Task { if await model.perform(.deleteExperienceRecords) { deletedNotice = true } else { deleteFailed = true } }
            }
            Button(text.tr("button.cancel"), role: .cancel) {}
        }
        .confirmationDialog(text.tr("privacy.clear_profile_confirm"), isPresented: $confirmClearProfile,
                            titleVisibility: .visible) {
            Button(text.tr("privacy.clear_profile"), role: .destructive) {
                Task { if await model.perform(.clearProfileStats) { profileCleared = true } }
            }
            Button(text.tr("button.cancel"), role: .cancel) {}
        }
    }
}
