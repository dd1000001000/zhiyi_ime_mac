// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Learning page (settings/editor_learning_panel.cc, editor_translator.cc;
// docs/learning-mode.md). The configuration controls are here; the preview, the language pack rows,
// the translation model's rows and the alerts are LearningViews.swift, what they do
// Core/PackLogic.swift and Core/LearningLogic.swift.

import SwiftUI

struct LearningPage: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var packs: PackController
    @EnvironmentObject var learning: LearningController

    var body: some View {
        PageScaffold(title: text.tr("nav.learning")) {
            Section(text.tr("learning.card_translation")) {
                // A language without a pack is greyed in its menu. Choosing one makes the
                // candidate window vertical (LearningRules).
                LanguagePicker(title: text.tr("learning.chinese"), source: "zh",
                               selection: model.choiceBinding("learning.chinese_target"))
                LanguagePicker(title: text.tr("learning.english"), source: "en",
                               selection: model.choiceBinding("learning.english_target"))
                HintText(text.tr("learning.hint"))
                LearningNotes()
                GlossPreviewView()
                HintedToggle(title: text.tr("learning.digits_translation"), hint: text.tr("learning.keys_hint"),
                             isOn: model.boolBinding("learning.digits_type_translation"))
                    .disabled(!model.isEnabled("learning.digits_type_translation"))
                HintText(text.tr("mac.learning.control_digits"))
            }
            LanguagePackSection()
            Section(text.tr("learning.card_translator")) {
                // Turning it on also names a device (LearningRules): without one nothing runs.
                Toggle(text.tr("learning.translator_enable"), isOn: model.boolBinding("learning.translator"))
                    .disabled(!model.isEnabled("learning.translator"))
                Picker(text.tr("learning.translator_device"), selection: model.choiceBinding("learning.translator_device")) {
                    ForEach(LearningMenus.devices(selected: model.string("learning.translator_device")), id: \.value) {
                        Text($0.title.resolve(text.strings)).tag($0.value)
                    }
                }
                .disabled(!model.isEnabled("learning.translator_device"))
                TranslatorModelRows()
            }
        }
        .modifier(LearningAlerts())
        .task { await packs.load() }
    }
}
