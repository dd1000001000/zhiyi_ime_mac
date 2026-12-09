// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Word lists page. Its content is WordListViews.swift, the My words dialogs MyWordsViews.swift.

import SwiftUI

struct WordListsPage: View {
    @EnvironmentObject var text: Localizer

    var body: some View {
        PageScaffold(title: text.tr("nav.wordlists")) {
            // The lists, Import…, My words (WordListViews.swift; Core/UserFilesLogic.swift).
            WordListsSection()
        }
        .modifier(MyWordsDialogs())
    }
}
