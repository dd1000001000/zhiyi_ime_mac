// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The General page (settings/editor_general_panel.cc). The data folder card is DataFolderCard.swift.
//
// Each page of the window is a file <Name>Page.swift. Every text is `text.tr("key")` of the strings
// files (never a literal), every value is a binding over the ConfigModel (Bindings.swift: `request`
// checks it, asks first where it must, and schedules the save). What the controls do is in
// Core/PageLogic.swift; a view only says which control edits which key. Tests/ViewWiringTests.swift
// reads the page files and checks, for every control, its title against its key, the `.disabled`
// rule of the key, and what each confirmation dialog does, so keep the shape: a control is
// `Toggle(`, `HintedToggle(` or `Picker(` with a title `text.tr("...")` and a binding call with the
// key literal, modifiers directly after it. A page's struct starts a line with `struct `.

import SwiftUI

struct GeneralPage: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    /// The models of the "now using" line (the installed plugins are read on this page too).
    @EnvironmentObject var models: ModelsController

    var body: some View {
        PageScaffold(title: text.tr("nav.general")) {
            // The input methods and their settings are on the Languages & input page since Windows
            // 1.9.0 (InputPage.swift); the symbols are here.
            Section(text.tr("general.card_symbols")) {
                HintedToggle(title: text.tr("general.emoji_candidates"), hint: text.tr("general.emoji_hint"),
                             isOn: model.boolBinding("engine.emoji_candidates"))
                    .searchAnchor("emoji")
                HintedToggle(title: text.tr("general.slash_symbols"), hint: text.tr("general.slash_symbols_hint"),
                             isOn: model.boolBinding("engine.slash_symbols"))
                    .searchAnchor("slash")
                // Issue #63: the input method pairs only where it can read the text around the caret.
                HintedToggle(title: text.tr("punct.auto_pair"), hint: text.tr("punct.auto_pair_hint"),
                             isOn: model.boolBinding("punctuation.auto_pair"))
                    .searchAnchor("auto-pair")
            }
            Section(text.tr("general.card_recommend")) {
                // Windows 1.9.1 (issue #95, general.js): three independent switches, no master (each
                // also holds the plugin chosen for its scenario), and where the starred word goes.
                HintedToggle(title: text.tr("general.laya_rank"), hint: text.tr("general.laya_rank_hint"),
                             isOn: model.boolBinding("laya.rank"))
                    .disabled(!model.isEnabled("laya.rank"))
                    .searchAnchor("laya")
                VStack(alignment: .leading, spacing: 3) {
                    Picker(text.tr("general.promote_position"), selection: model.intBinding("laya.promote_position")) {
                        Text(text.tr("general.promote_first")).tag(1)
                        Text(text.tr("general.promote_second")).tag(2)
                    }
                    .disabled(!model.isEnabled("laya.promote_position"))
                    .searchAnchor("promote-position")
                    HintText(text.tr("general.promote_position_hint"))
                }
                HintedToggle(title: text.tr("general.laya_compose"), hint: text.tr("general.laya_compose_hint"),
                             isOn: model.boolBinding("laya.compose"))
                    .disabled(!model.isEnabled("laya.compose"))
                    .searchAnchor("laya-compose")
                HintedToggle(title: text.tr("general.exact_pinyin"), hint: text.tr("general.exact_pinyin_hint"),
                             isOn: model.boolBinding("laya.exact_pinyin_first"))
                    .disabled(!model.isEnabled("laya.exact_pinyin_first"))
                    .searchAnchor("exact-pinyin")
                HintedToggle(title: text.tr("general.next_words"), hint: text.tr("general.next_words_hint"),
                             isOn: model.boolBinding("laya.next_words"))
                    .disabled(!model.isEnabled("laya.next_words"))
                    .searchAnchor("next-words")
                // Not while a model plugin keeps one of the switches usable (ControlRules.servedByPlugin).
                if !model.hasContextModel && !["laya.rank", "laya.compose", "laya.next_words"].contains(where: model.isEnabled) {
                    HintText(text.tr("mac.general.no_model"))
                }
                LayaUsingLine()
            }
            Section(text.tr("general.card_interface")) {
                VStack(alignment: .leading, spacing: 3) {
                    Picker(text.tr("general.settings_theme"), selection: model.settingsThemeBinding("ui.settings_theme")) {
                        ForEach(SettingsTheme.allCases, id: \.self) { Text(text.tr($0.titleKey)).tag($0) }
                    }
                    .searchAnchor("settings-theme")
                    HintText(text.tr("general.settings_theme_hint"))
                }
                Picker(text.tr("general.language"), selection: model.choiceBinding("ui.language")) {
                    Text(text.tr("general.follow_system")).tag(UIStrings.autoLanguage)
                    ForEach(text.languages, id: \.code) { Text($0.name).tag($0.code) }
                }
                .searchAnchor("language")
                HintedToggle(title: text.tr("general.language_notice"), hint: text.tr("general.language_notice_hint"),
                             isOn: model.boolBinding("style.language_notice"))
                    .searchAnchor("language-notice")
            }
            Section(text.tr("general.card_plugins")) {
                HintedToggle(title: text.tr("general.private_plugins"), hint: text.tr("general.private_plugins_hint"),
                             isOn: model.boolBinding("plugins.in_private_boxes"))
                    .searchAnchor("private-plugins")
            }
            DataFolderCard()
        }
        .task { await models.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await models.refresh() }
        }
    }
}
