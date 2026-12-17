// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Keys page (settings/web/pages/keys.js): the four switch keys, with a line that says the voice
// key is set on the Voice input page (Windows 1.8.2), and the page keys. The switch key boxes are
// SwitchKeyViews.swift.

import SwiftUI

struct KeysPage: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer

    var body: some View {
        PageScaffold(title: text.tr("nav.keys")) {
            Section(text.tr("keys.card")) {
                SwitchKeysCard(page: .keys)
            }
            Section(text.tr("keys.page_card")) {
                Picker(text.tr("keys.page_up"), selection: model.choiceBinding("shortcuts.page_up")) {
                    ForEach(ConfigSchema.pageUpKeys, id: \.self) { Text(text.tr(PageKeyChoice.titleKey(for: $0))).tag($0) }
                }
                .searchAnchor("page-up")
                Picker(text.tr("keys.page_down"), selection: model.choiceBinding("shortcuts.page_down")) {
                    ForEach(ConfigSchema.pageDownKeys, id: \.self) { Text(text.tr(PageKeyChoice.titleKey(for: $0))).tag($0) }
                }
                .searchAnchor("page-down")
                HintText(text.tr("keys.page_hint"))
            }
        }
    }
}
