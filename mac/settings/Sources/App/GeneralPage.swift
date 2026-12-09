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

    var body: some View {
        PageScaffold(title: text.tr("nav.general")) {
            Section(text.tr("general.card_input")) {
                Picker(text.tr("general.chinese_input"), selection: model.choiceBinding("engine.input_style")) {
                    ForEach(ConfigSchema.inputStyles, id: \.self) { style in
                        Text(text.tr(InputStyleChoice.titleKey(for: style))).tag(style)
                    }
                }
                HintText(text.tr("general.input_style_hint"))
                Picker(text.tr("general.shuangpin_scheme"), selection: model.choiceBinding("engine.shuangpin_scheme")) {
                    ForEach(ConfigSchema.shuangpinSchemes, id: \.self) { scheme in
                        Text(text.tr(ShuangpinChoice.titleKey(for: scheme))).tag(scheme)
                    }
                }
                .disabled(!model.isEnabled("engine.shuangpin_scheme"))
                Picker(text.tr("general.english_input"), selection: model.boolBinding("english.word_mode")) {
                    Text(text.tr("general.english_words")).tag(true)
                    Text(text.tr("general.english_letters")).tag(false)
                }
                HintText(text.tr("general.english_input_hint"))
                HintedToggle(title: text.tr("general.english_correction"), hint: text.tr("general.english_correction_hint"),
                             isOn: model.boolBinding("english.correction"))
                    .disabled(!model.isEnabled("english.correction"))
                HintedToggle(title: text.tr("general.auto_space"), hint: text.tr("general.auto_space_hint"),
                             isOn: model.boolBinding("engine.auto_space"))
                HintedToggle(title: text.tr("general.emoji_candidates"), hint: text.tr("general.emoji_hint"),
                             isOn: model.boolBinding("engine.emoji_candidates"))
            }
            Section(text.tr("general.laya")) {
                HintedToggle(title: text.tr("general.laya_enable"), hint: text.tr("general.laya_hint"),
                             isOn: model.boolBinding("laya.enable"))
                    .disabled(!model.isEnabled("laya.enable"))
                HintedToggle(title: text.tr("general.exact_pinyin"), hint: text.tr("general.exact_pinyin_hint"),
                             isOn: model.boolBinding("laya.exact_pinyin_first"))
                    .disabled(!model.isEnabled("laya.exact_pinyin_first"))
                HintedToggle(title: text.tr("general.next_words"), hint: text.tr("general.next_words_hint"),
                             isOn: model.boolBinding("laya.next_words"))
                    .disabled(!model.isEnabled("laya.next_words"))
                if !model.hasContextModel { HintText(text.tr("mac.general.no_model")) }
            }
            Section(text.tr("general.card_appearance")) {
                Picker(text.tr("general.theme"), selection: model.choiceBinding("theme")) {
                    Text(text.tr("general.light")).tag("moon_light")
                    Text(text.tr("general.dark")).tag("moon_dark")
                }
                Picker(text.tr("general.font_size"), selection: model.fontSizeBinding("style.font_point")) {
                    ForEach(FontSizeChoice.allCases, id: \.self) { Text(text.tr($0.titleKey)).tag($0) }
                }
                Picker(text.tr("general.layout"), selection: model.choiceBinding("style.layout")) {
                    Text(text.tr("general.vertical")).tag("vertical")
                    Text(text.tr("general.horizontal")).tag("horizontal")
                }
                HintText(text.tr("general.layout_hint"))
                Picker(text.tr("mac.general.page_size"), selection: model.intBinding("engine.page_size")) {
                    ForEach(Array(ConfigSchema.pageSizes), id: \.self) { Text(String($0)).tag($0) }
                }
                Picker(text.tr("general.language"), selection: model.choiceBinding("ui.language")) {
                    Text(text.tr("general.follow_system")).tag(UIStrings.autoLanguage)
                    ForEach(text.languages, id: \.code) { Text($0.name).tag($0.code) }
                }
            }
            DataFolderCard()
        }
    }
}
