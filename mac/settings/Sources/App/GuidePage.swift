// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The setup guide page. Its cards are GuideViews.swift, what they do Core/SetupGuide.swift.

import SwiftUI

struct GuidePage: View {
    @EnvironmentObject var text: Localizer

    var body: some View {
        PageScaffold(title: text.tr("mac.guide.title")) {
            GuideStateSection()
            GuideAddSection()
            GuideSwitchSection()
            GuideLanguagesSection()
            GuidePrivacySection()
            GuideFinishSection()
        }
    }
}
