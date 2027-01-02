// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Learning page (settings/web/pages/learning.js, Windows 1.8.2; docs/learning-mode.md): the
// translation languages, the translation switch and what translates now, the preview, the language
// packs, and the built-in translator's card, which Windows 1.8.2 moved here from the Models page. One
// "Import from file…" takes a language pack or the translation model, whichever the package is. The
// preview, the language pack rows, the translator's rows and the alerts are LearningViews.swift; what
// they do Core/PackLogic.swift, Core/LearningLogic.swift and Core/ModelsLogic.swift.

import AppKit
import SwiftUI

struct LearningPage: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var packs: PackController
    @EnvironmentObject var learning: LearningController
    @EnvironmentObject var models: ModelsController

    var body: some View {
        PageScaffold(title: text.tr("nav.learning")) {
            Section(text.tr("learning.card_translation")) {
                // A language without a pack is greyed in its menu, unless the chosen translation
                // plugin has it (also while translation is off).
                LanguagePicker(title: text.tr("learning.chinese"), source: "zh",
                               selection: model.choiceBinding("learning.chinese_target"))
                    .searchAnchor("chinese-target")
                LanguagePicker(title: text.tr("learning.english"), source: "en",
                               selection: model.choiceBinding("learning.english_target"))
                    .searchAnchor("english-target")
                HintText(text.tr("learning.hint"))
                LearningNotes()
                // R3: off while the choice cannot serve, the switch waits (download the model first).
                HintedToggle(title: text.tr("learning.translator_switch"), hint: text.tr("learning.translator_switch_desc"),
                             isOn: model.featureBinding("learning.translator"))
                    .disabled(!model.isEnabled("learning.translator"))
                    .searchAnchor("translator-switch")
                ModelUsingLine(role: .translate)
                // Windows 1.9.5 (issue #125): off, it says what it needs first.
                HintedToggle(title: text.tr("learning.translator_only"), hint: text.tr(learning.translatorOnlyHint),
                             isOn: model.translatorOnlyBinding("learning.translator_only"))
                    .disabled(!model.isEnabled("learning.translator_only"))
                    .searchAnchor("translator-only")
                GlossPreviewView()
                HintedToggle(title: text.tr("learning.digits_translation"), hint: text.tr("learning.digits_translation_hint"),
                             isOn: model.boolBinding("learning.digits_type_translation"))
                    .disabled(!model.isEnabled("learning.digits_type_translation"))
                    .searchAnchor("digits-translation")
                HintText(text.tr("mac.learning.control_digits"))
            }
            LanguagePackSection()
            Section {
                TranslatorModelRows()
            } header: {
                Text(text.tr("learning.card_translator_builtin"))
            } footer: {
                HintText(text.tr("learning.card_translator_builtin_hint"))
            }
        }
        .modifier(LearningAlerts())
        .modifier(ModelsDialogs())
        .task { await packs.load() }
        // The translation plugin's languages are in the list of installed plugins; a plugin may
        // have changed while away.
        .task { await models.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await models.refresh() }
        }
    }
}
