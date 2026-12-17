// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Models page (settings/web/pages/models.js, Windows 1.8.2): which model serves word choice,
// sentences, next words, translation and voice, how much text before the caret each gets, and the
// installed plugins. The rows only choose: they list what can be used, the translation and voice
// switches and built-in models are on the Learning and Voice input pages (the rows say so, with a way
// there). The rows, the plugins and the questions are ModelsViews.swift; what they do is
// Core/ModelsLogic.swift.
//
// A row's value is not one key: choosing writes the plugins and the built-in model's keys together
// (ModelRules). The menus bind the row's plugins.<role> key.

import AppKit
import SwiftUI

struct ModelsPage: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var packs: PackController
    @EnvironmentObject var models: ModelsController

    var body: some View {
        PageScaffold(title: text.tr("nav.models")) {
            Section(text.tr("models.card")) {
                ModelsIntro()
            }
            Section(text.tr("models.card_use")) {
                HintText(text.tr("models.use_hint"))
                // The anchors are the ones "Go" and "Change model" open (model-<role>).
                ModelRoleRow(role: .rank).searchAnchor("model-rank")
                RoleDetails(role: .rank)
                ModelRoleRow(role: .compose).searchAnchor("model-compose")
                RoleDetails(role: .compose)
                ModelRoleRow(role: .next).searchAnchor("model-next")
                RoleDetails(role: .next)
                ModelRoleRow(role: .translate).searchAnchor("model-translate")
                RoleDetails(role: .translate)
                ModelRoleRow(role: .voice).searchAnchor("model-voice")
                RoleDetails(role: .voice)
                ModelUseNotes()
            }
            Section(text.tr("models.card_installed")) {
                HintText(text.tr("models.installed_hint"))
                    .searchAnchor("installed-models")
                InstalledModels()
            }
        }
        .modifier(ModelsDialogs())
        .task {
            await packs.load()
            await models.refresh()
        }
        // A plugin's folder or the input method may have changed while away.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await models.refresh() }
        }
    }
}
