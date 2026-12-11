// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Keys page. The switch key card is SwitchKeyViews.swift; the menu beside its voice key is here.

import SwiftUI

struct KeysPage: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer

    var body: some View {
        PageScaffold(title: text.tr("nav.keys")) {
            SwitchKeysCard {
                Picker(text.tr("keys.voice"), selection: model.choiceBinding("voice.key_mode")) {
                    Text(text.tr("keys.voice_tap")).tag("tap")
                    Text(text.tr("keys.voice_hold")).tag("hold")
                }
                .labelsHidden()
                .fixedSize()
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
