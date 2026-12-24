// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The About page.

import SwiftUI

struct AboutPage: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var updates: UpdateController
    @EnvironmentObject var input: InputController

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
                linkRow(text.tr("about.website"), AboutLinks.website)
                    .searchAnchor("about-links")
                linkRow(text.tr("about.project"), AboutLinks.project)
                linkRow(text.tr("about.based_on"), AboutLinks.upstream)
                linkRow(text.tr("about.glossary"), AboutLinks.glossary)
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(text.tr("mac.about.group"))
                        Spacer()
                        Text(verbatim: AboutLinks.group).textSelection(.enabled)
                    }
                    HintText(text.tr("mac.about.group_hint"))
                }
            }
            // Traditional's third-party data, once it is installed (about.js dataCard): each source
            // with its authors, its licence (CC BY 4.0 asks for a link) and what was changed.
            if input.availability.hantReady {
                Section(text.tr("about.card_data")) {
                    dataRow(AboutLinks.dataSources[0]).searchAnchor("about-data")
                    ForEach(AboutLinks.dataSources.dropFirst(), id: \.title) { source in dataRow(source) }
                    HintText(text.tr("about.data_notices"))
                }
            }
            DiagnosticsSection()
        }
    }

    @ViewBuilder
    private func dataRow(_ source: AboutLinks.DataSource) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(text.tr(source.title))
                Spacer()
                if let url = URL(string: source.address) { WebLink(source.shown, destination: url) }
                if let licence = source.licence, let url = URL(string: licence.address) {
                    WebLink(licence.shown, destination: url)
                }
            }
            HintText(text.tr(source.detail))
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
