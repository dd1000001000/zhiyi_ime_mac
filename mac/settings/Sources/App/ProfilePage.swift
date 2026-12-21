// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Profile page (个人主页, issue #78): the account and the day of use, the totals of the period
// chosen at the top, a year of typing, a card per model and per plugin, and a few insights
// (settings/web/pages/profile.js). Its switch and the button that clears it are on the Privacy
// page. The numbers: Core/ProfileLogic.swift; the parts: ProfileViews.swift.

import SwiftUI

struct ProfilePage: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var profile: ProfileController
    @EnvironmentObject var router: Router

    var body: some View {
        PageScaffold(title: text.tr("nav.profile")) {
            ProfileHead()
            if case let .failed(error) = profile.state {
                Section { Text(ErrorMessages.text(for: error, strings: text.strings)).foregroundStyle(.secondary) }
            } else {
                let period = profile.period
                let figures = profile.figures
                let words = ProfileText(strings: text.strings)
                Section {
                    ProfileTotalsRow(totals: figures.totals(period.from, period.to), words: words)
                        .searchAnchor("profile-totals")
                }
                Section {
                    ProfileActivity(words: words).searchAnchor("profile-activity")
                }
                let providers = figures.providers()
                let builtIn = providers.filter { !$0.plugin }
                let plugins = providers.filter(\.plugin)
                Section {
                    // One row for the cards, so that the search has one place to show.
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(builtIn) { provider in ProfileModelCard(provider: provider, words: words) }
                        if builtIn.isEmpty { Text("—").foregroundStyle(.secondary) }
                    }
                    .searchAnchor("profile-models")
                }
                Section(text.tr("profile.plugins")) {
                    VStack(alignment: .leading, spacing: 18) {
                        if plugins.isEmpty {
                            HStack {
                                Text(text.tr("profile.no_plugins")).foregroundStyle(.secondary)
                                Button(text.tr("profile.browse")) { router.show(.models, anchor: "") }
                                    .buttonStyle(.link)
                            }
                        } else {
                            ForEach(plugins) { provider in ProfileModelCard(provider: provider, words: words) }
                        }
                    }
                    .searchAnchor("profile-plugins")
                }
                Section(text.tr("profile.insights")) {
                    VStack(spacing: 8) {
                        ForEach(Array(words.insights(figures.insights(period.from, period.to)).enumerated()), id: \.offset) { _, row in
                            LabeledContent(row.0) { Text(row.1).textSelection(.enabled) }
                        }
                    }
                    .searchAnchor("profile-insights")
                }
            }
        }
        // Read each time the page opens, as Windows reads it when the page mounts.
        .task { await profile.load() }
    }
}
