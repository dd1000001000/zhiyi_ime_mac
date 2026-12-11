// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Skins page (settings/web/js/pages/skin.js): the list of skins and the built-in light and dark,
// then the candidate box's own settings, as the Windows page has them. The list, its buttons and its
// questions are SkinViews.swift, what they do Core/SkinLogic.swift.

import AppKit
import SwiftUI

struct SkinPage: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var skins: SkinController

    var body: some View {
        PageScaffold(title: text.tr("nav.skin")) {
            Section(text.tr("skin.card")) {
                HintText(text.tr("skin.hint"))
                    .searchAnchor("skin-list")
                SkinList()
            }
            Section {
                // A skin brings its own colors.
                Picker(text.tr("skin.box_theme"), selection: model.boxLookBinding("theme")) {
                    ForEach(BoxLook.allCases, id: \.self) { Text(text.tr($0.titleKey)).tag($0) }
                }
                .searchAnchor("box-theme")
                .disabled(!model.isEnabled("theme"))
                HintText(text.tr("skin.box_theme_hint"))
                Picker(text.tr("general.font_size"), selection: model.fontSizeBinding("style.font_point")) {
                    ForEach(FontSizeChoice.allCases, id: \.self) { Text(text.tr($0.titleKey)).tag($0) }
                }
                .searchAnchor("font-size")
                Picker(text.tr("general.layout"), selection: model.choiceBinding("style.layout")) {
                    Text(text.tr("general.vertical")).tag("vertical")
                    Text(text.tr("general.horizontal")).tag("horizontal")
                }
                .searchAnchor("layout")
                HintText(text.tr("general.layout_hint"))
                Picker(text.tr("mac.general.page_size"), selection: model.intBinding("engine.page_size")) {
                    ForEach(Array(ConfigSchema.pageSizes), id: \.self) { Text(String($0)).tag($0) }
                }
                .searchAnchor("page-size")
            } header: {
                Text(text.tr("skin.card_box"))
            } footer: {
                HintText(text.tr("skin.box_hint"))
            }
        }
        .modifier(SkinDialogs())
        .task { await skins.load() }
        // A skin's files may have been edited, or one added, while away.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await skins.load() }
        }
    }
}
