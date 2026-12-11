// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Learning page (settings/editor_learning_panel.cc, editor_translator.cc;
// docs/learning-mode.md). The configuration controls are here; the preview, the language pack rows
// and the alerts are LearningViews.swift, what they do Core/PackLogic.swift and
// Core/LearningLogic.swift. The offline translator is on the Models page, as on Windows.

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
                // plugin has it. Choosing one makes the candidate window vertical (LearningRules).
                LanguagePicker(title: text.tr("learning.chinese"), source: "zh",
                               selection: model.choiceBinding("learning.chinese_target"))
                    .searchAnchor("chinese-target")
                LanguagePicker(title: text.tr("learning.english"), source: "en",
                               selection: model.choiceBinding("learning.english_target"))
                    .searchAnchor("english-target")
                HintText(text.tr("learning.hint"))
                LearningNotes()
                GlossPreviewView()
                HintedToggle(title: text.tr("learning.digits_translation"), hint: text.tr("learning.keys_hint"),
                             isOn: model.boolBinding("learning.digits_type_translation"))
                    .disabled(!model.isEnabled("learning.digits_type_translation"))
                    .searchAnchor("digits-translation")
                HintText(text.tr("mac.learning.control_digits"))
            }
            LanguagePackSection()
        }
        .modifier(LearningAlerts())
        .task { await packs.load() }
        // The translation plugin's languages are in the list of installed plugins; a plugin may
        // have changed while away.
        .task { await models.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await models.refresh() }
        }
    }
}
