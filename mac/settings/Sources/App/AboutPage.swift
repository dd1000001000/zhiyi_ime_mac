// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The About page.

import SwiftUI

struct AboutPage: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var updates: UpdateController

    var body: some View {
        PageScaffold(title: text.tr("nav.about")) {
            Section {
                Text(text.tr("app.name")).font(.title2.bold())
                    .searchAnchor("about-version")
                // The program's own version also while the input method has not answered.
                Text(text.tr("about.version") + " " + (model.info.version.isEmpty ? updates.currentVersion : model.info.version)
                     + " · " + AboutLinks.licence)
                HintText(text.tr("about.tagline"))
            }
            Section(text.tr("about.card_links")) {
                linkRow(text.tr("about.project"), AboutLinks.project)
                    .searchAnchor("about-links")
                linkRow(text.tr("about.based_on"), AboutLinks.upstream)
                linkRow(text.tr("about.glossary"), AboutLinks.glossary)
            }
            DiagnosticsSection()
        }
    }

    @ViewBuilder
    private func linkRow(_ title: String, _ address: String) -> some View {
        if let url = URL(string: address) {
            HStack {
                Text(title)
                Spacer()
                WebLink(address, destination: url)
            }
        }
    }
}
