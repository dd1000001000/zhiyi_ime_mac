// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Profile page (个人主页, issue #78): the account and the day of use, the totals of the period
// chosen at the top, a year of typing, one card for the built-in word model, a card per other model
// and plugin in a group that folds, and a few insights (settings/web/pages/profile.js). Its switch and the button that clears it are on the Privacy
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
                let main = providers.filter(\.main)
                Section {
                    // One row for the cards, so that the search has one place to show.
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(main) { provider in ProfileModelCard(provider: provider, words: words) }
                        if main.isEmpty { Text("—").foregroundStyle(.secondary) }
                    }
                    .searchAnchor("profile-models")
                }
                Section { ProfileOthers(providers: providers.filter { !$0.main }, words: words) }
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
        // A search result for the other models unfolds them before the page scrolls to them.
        .onChange(of: router.target, initial: true) { _, target in
            if let target { profile.reveal(target.anchor) }
        }
        // Read each time the page opens, as Windows reads it when the page mounts.
        .task { await profile.load() }
    }
}
