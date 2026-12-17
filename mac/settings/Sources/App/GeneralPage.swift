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
    /// The schemes to pick from (the imported ones are in the data folder).
    @EnvironmentObject var schemes: SchemeCatalog
    /// The models of the "now using" line (the installed plugins are read on this page too).
    @EnvironmentObject var models: ModelsController

    var body: some View {
        PageScaffold(title: text.tr("nav.general")) {
            Section(text.tr("general.card_input")) {
                // A picker's hint and buttons are in its row, as a toggle's are.
                VStack(alignment: .leading, spacing: 3) {
                    Picker(text.tr("general.chinese_input"), selection: model.inputStyleBinding("engine.input_style")) {
                        ForEach(ConfigSchema.inputStyles, id: \.self) { style in
                            Text(text.tr(InputStyleChoice.titleKey(for: style))).tag(style)
                        }
                    }
                    .searchAnchor("input-style")
                    HintText(text.tr("general.input_style_hint"))
                }
                VStack(alignment: .leading, spacing: 6) {
                    Picker(text.tr("general.shuangpin_scheme"), selection: model.choiceBinding("engine.shuangpin_scheme")) {
                        ForEach(schemes.choices(.shuangpin, configured: model.string("engine.shuangpin_scheme"),
                                                language: text.strings.language), id: \.value) { choice in
                            Text(choice.title.resolve(text.strings)).tag(choice.value)
                        }
                    }
                    .searchAnchor("shuangpin-scheme")
                    .disabled(!model.isEnabled("engine.shuangpin_scheme"))
                    SchemeButtons(kind: .shuangpin)
                }
                // The scheme's key map while shuangpin is the input style (Windows 1.8.2).
                if model.string("engine.input_style") == "shuangpin" {
                    ShuangpinKeyboardView(keyboard: schemes.keyboard)
                        .task(id: model.string("engine.shuangpin_scheme")) {
                            await schemes.loadKeyboard(model.string("engine.shuangpin_scheme"))
                        }
                }
                HintedToggle(title: text.tr("general.aux_code"), hint: text.tr("general.aux_code_hint"),
                             isOn: model.boolBinding("advanced.aux_code"))
                    .searchAnchor("aux-code")
                // The scheme only while aux codes are on, as on Windows.
                if model.bool("advanced.aux_code") {
                    VStack(alignment: .leading, spacing: 6) {
                        Picker(text.tr("advanced.aux_code_scheme"), selection: model.choiceBinding("advanced.aux_code_scheme")) {
                            ForEach(schemes.choices(.aux, configured: model.string("advanced.aux_code_scheme"),
                                                    language: text.strings.language), id: \.value) { choice in
                                Text(choice.title.resolve(text.strings)).tag(choice.value)
                            }
                        }
                        .searchAnchor("aux-scheme")
                        if let status = schemes.auxStatus(configured: model.string("advanced.aux_code_scheme")) {
                            HintText(status.resolve(text.strings))
                        }
                        SchemeButtons(kind: .aux)
                    }
                }
                VStack(alignment: .leading, spacing: 3) {
                    Picker(text.tr("general.english_input"), selection: model.boolBinding("english.word_mode")) {
                        Text(text.tr("general.english_words")).tag(true)
                        Text(text.tr("general.english_letters")).tag(false)
                    }
                    .searchAnchor("english-input")
                    HintText(text.tr("general.english_input_hint"))
                }
                HintedToggle(title: text.tr("general.english_correction"), hint: text.tr("general.english_correction_hint"),
                             isOn: model.boolBinding("english.correction"))
                    .disabled(!model.isEnabled("english.correction"))
                    .searchAnchor("english-correction")
                HintedToggle(title: text.tr("general.auto_space"), hint: text.tr("general.auto_space_hint"),
                             isOn: model.boolBinding("engine.auto_space"))
                    .searchAnchor("auto-space")
                HintedToggle(title: text.tr("general.english_mixed"), hint: text.tr("general.english_mixed_hint"),
                             isOn: model.boolBinding("english.mixed_in_sentence"))
                    .searchAnchor("english-mixed")
                HintedToggle(title: text.tr("general.emoji_candidates"), hint: text.tr("general.emoji_hint"),
                             isOn: model.boolBinding("engine.emoji_candidates"))
                    .searchAnchor("emoji")
                HintedToggle(title: text.tr("general.slash_symbols"), hint: text.tr("general.slash_symbols_hint"),
                             isOn: model.boolBinding("engine.slash_symbols"))
                    .searchAnchor("slash")
            }
            Section(text.tr("general.card_recommend")) {
                HintedToggle(title: text.tr("general.laya_enable"), hint: text.tr("general.laya_hint"),
                             isOn: model.boolBinding("laya.enable"))
                    .disabled(!model.isEnabled("laya.enable"))
                    .searchAnchor("laya")
                HintedToggle(title: text.tr("general.exact_pinyin"), hint: text.tr("general.exact_pinyin_hint"),
                             isOn: model.boolBinding("laya.exact_pinyin_first"))
                    .disabled(!model.isEnabled("laya.exact_pinyin_first"))
                    .searchAnchor("exact-pinyin")
                HintedToggle(title: text.tr("general.next_words"), hint: text.tr("general.next_words_hint"),
                             isOn: model.boolBinding("laya.next_words"))
                    .disabled(!model.isEnabled("laya.next_words"))
                    .searchAnchor("next-words")
                // Not while a model plugin keeps one of them usable (ControlRules.servedByPlugin).
                if !model.hasContextModel && !model.isEnabled("laya.exact_pinyin_first") && !model.isEnabled("laya.next_words") {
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
            }
            DataFolderCard()
        }
        .modifier(SchemeDialogs())
        .task { await schemes.load() }
        .task { await models.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task {
                await schemes.load()
                await models.refresh()
                // A scheme imported again under its name meanwhile.
                schemes.forgetKeyboard()
                if model.string("engine.input_style") == "shuangpin" {
                    await schemes.loadKeyboard(model.string("engine.shuangpin_scheme"))
                }
            }
        }
    }
}
