// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The cards of the setup guide: where the input source stands, adding it, switching to it, the
// privacy question of the Windows setup and "Done" (the languages card is GuideLanguagesView.swift). The
// privacy switches are those of the Privacy page: the same keys, the same confirmation before the
// input log is turned on (GuideTests reads this file for both).

import AppKit
import SwiftUI

/// Where the input source stands, read again every two seconds while the page is shown and when
/// the program comes to the front.
struct GuideStateSection: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var guide: GuideController

    var body: some View {
        Section {
            HintText(text.tr("mac.guide.intro"))
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: guide.state.symbol)
                    .foregroundStyle(guide.state.isAdded ? Color.green : Color.secondary)
                Text(text.format(guide.state.messageKey, [guide.inputMethodName(language: text.strings.language,
                                                                                fallback: text.tr("app.name"))]))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(text.tr("mac.guide.check_again")) { guide.refresh() }
            }
        }
        .task {
            while !Task.isCancelled {
                guide.refresh()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in guide.refresh() }
    }
}

struct GuideAddSection: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var guide: GuideController

    var body: some View {
        Section(text.tr("mac.guide.card_add")) {
            Text(text.tr("mac.guide.add_open")).fixedSize(horizontal: false, vertical: true)
            Text(text.format("mac.guide.add_plus", [guide.inputMethodName(language: text.strings.language,
                                                                          fallback: text.tr("app.name"))]))
                .fixedSize(horizontal: false, vertical: true)
            Button(text.tr("mac.guide.open_keyboard")) { guide.openKeyboardSettings() }
            if guide.paneFailed { HintText(text.tr("mac.guide.open_failed")) }
            HintText(text.tr("mac.guide.add_missing"))
            HintText(text.tr("mac.guide.add_warning"))
        }
    }
}

struct GuideSwitchSection: View {
    @EnvironmentObject var text: Localizer

    var body: some View {
        Section(text.tr("mac.guide.card_switch")) {
            Text(text.tr("mac.guide.switch_menu")).fixedSize(horizontal: false, vertical: true)
            Text(text.tr("mac.guide.switch_keys")).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The setup's privacy question. It is saved by the input method, so it needs it running.
struct GuidePrivacySection: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var guide: GuideController
    @State private var confirmCollect = false

    var body: some View {
        Section(text.tr("privacy.card_program")) {
            HintText(text.tr("mac.guide.privacy_intro"))
            if model.loadState == .ready {
                HintedToggle(title: text.tr("privacy.experience"), hint: text.tr("privacy.what"),
                             isOn: model.boolBinding("privacy.experience_program"))
                HintedToggle(title: text.tr("privacy.collect_input"), hint: text.tr("privacy.input_what"),
                             isOn: model.boolBinding("privacy.collect_input", confirm: { confirmCollect = true }))
                // The setup's third question (Windows 1.9.0): the Profile page's statistics, on by default.
                HintedToggle(title: text.tr("profile.enabled"), hint: text.tr("privacy.profile_what"),
                             isOn: model.boolBinding("profile.enabled"))
            } else {
                Text(text.tr("mac.guide.privacy_waiting")).fixedSize(horizontal: false, vertical: true)
                if let starter = guide.starter { StartInputMethodButton(starter: starter) }
                Button(text.tr("mac.retry")) { Task { await model.load() } }
            }
            HintText(text.tr("privacy.local"))
            if let url = URL(string: text.tr("privacy.doc_url")) {
                WebLink(text.tr("privacy.doc_link"), destination: url)
            }
        }
        .confirmationDialog(text.tr("privacy.input_confirm"), isPresented: $confirmCollect, titleVisibility: .visible) {
            Button(text.tr("button.ok")) { model.set("privacy.collect_input", .bool(true)) }
            Button(text.tr("button.cancel"), role: .cancel) {}
        }
    }
}

struct GuideFinishSection: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var guide: GuideController
    @EnvironmentObject var router: Router

    var body: some View {
        Section {
            HStack {
                HintText(text.tr("mac.guide.later"))
                Spacer()
                Button(text.tr("mac.guide.finish")) {
                    guide.finish()
                    router.select(.general)
                }
            }
        }
    }
}
