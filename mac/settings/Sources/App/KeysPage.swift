// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Keys page (settings/web/pages/keys.js of Windows 1.9.0): the four switch keys (switch language,
// switch input method, punctuation, width), what the language switch's key tapped alone does with
// the letters typed so far, the page keys, and the keys of the second and third candidate. The switch key boxes and the tap card are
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
            Section(text.tr("keys.tap_card")) {
                TapAloneCard()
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
                // Issue #98: the voice key and the language switch may be the same key, which then picks
                // while there are candidates (docs/key-gestures.md); no box refuses it, as on Windows.
                VStack(alignment: .leading, spacing: 3) {
                    Picker(text.tr("keys.select"), selection: model.choiceBinding("shortcuts.select_second_third")) {
                        ForEach(ConfigSchema.selectKeyPairs, id: \.self) { Text(text.tr(SelectKeysChoice.titleKey(for: $0))).tag($0) }
                    }
                    HintText(text.tr("keys.select_hint"))
                }
                .searchAnchor("select-keys")
                HintText(text.tr("keys.page_hint"))
            }
        }
    }
}
