// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Models page (settings/web/js/pages/models.js): which model serves word choice, sentences,
// next words, translation and voice, how much text before the caret each gets, the built-in
// translation and voice models with their settings (the Windows program has no Voice input page
// either), and the installed plugins. The rows, the plugins and the questions are ModelsViews.swift,
// the voice parts VoiceViews.swift, the translation model's rows LearningViews.swift; what they do
// is Core/ModelsLogic.swift, LearningLogic.swift and VoiceLogic.swift.
//
// A row's value is not one key: choosing writes the plugins, the translator's and voice input's
// switches together (ModelRules.changes). The menus bind the row's plugins.<role> key.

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
                Picker(text.tr("models.rank"), selection: model.roleBinding("plugins.rank")) {
                    ForEach(models.items(.rank)) { Text($0.title.resolve(text.strings)).tag($0.value) }
                }
                .searchAnchor("model-rank")
                .disabled(!model.isEnabled("plugins.rank"))
                RoleDetails(role: .rank)
                Picker(text.tr("models.compose"), selection: model.roleBinding("plugins.compose")) {
                    ForEach(models.items(.compose)) { Text($0.title.resolve(text.strings)).tag($0.value) }
                }
                .searchAnchor("model-compose")
                .disabled(!model.isEnabled("plugins.compose"))
                RoleDetails(role: .compose)
                Picker(text.tr("models.next"), selection: model.roleBinding("plugins.next")) {
                    ForEach(models.items(.next)) { Text($0.title.resolve(text.strings)).tag($0.value) }
                }
                .searchAnchor("model-next")
                .disabled(!model.isEnabled("plugins.next"))
                RoleDetails(role: .next)
                Picker(text.tr("models.translate"), selection: model.roleBinding("plugins.translate")) {
                    ForEach(models.items(.translate)) { Text($0.title.resolve(text.strings)).tag($0.value) }
                }
                .searchAnchor("model-translate")
                .disabled(!model.isEnabled("plugins.translate"))
                RoleDetails(role: .translate)
                Picker(text.tr("models.voice"), selection: model.roleBinding("plugins.voice")) {
                    ForEach(models.items(.voice)) { Text($0.title.resolve(text.strings)).tag($0.value) }
                }
                .searchAnchor("model-voice")
                .disabled(!model.isEnabled("plugins.voice"))
                RoleDetails(role: .voice)
                ModelUseNotes()
            }
            if models.showsModel(.translate) {
                Section(text.tr("learning.card_translator")) {
                    if let provider = models.translateProvider { HintText(provider.resolve(text.strings)) }
                    Picker(text.tr("learning.translator_device"),
                           selection: model.choiceBinding("learning.translator_device")) {
                        ForEach(LearningMenus.devices(selected: model.string("learning.translator_device")), id: \.value) {
                            Text($0.title.resolve(text.strings)).tag($0.value)
                        }
                    }
                    .searchAnchor("translator-device")
                    .disabled(!model.isEnabled("learning.translator_device"))
                    TranslatorModelRows()
                }
            }
            if models.showsModel(.voice) {
                Section(text.tr("voice.card")) {
                    if let provider = models.voiceProvider { HintText(provider.resolve(text.strings)) }
                    VoiceNotes()
                    VoiceKeyLine()
                        .searchAnchor("voice-key")
                    HintText(text.tr("voice.usage"))
                    Picker(text.tr("voice.language"), selection: model.choiceBinding("voice.language")) {
                        Text(text.tr("voice.lang_auto")).tag("auto")
                        Text(text.tr("voice.lang_zh")).tag("zh")
                        Text(text.tr("voice.lang_en")).tag("en")
                        Text(text.tr("voice.lang_yue")).tag("yue")
                    }
                    .searchAnchor("voice-language")
                    .disabled(!model.isEnabled("voice.language"))
                    Toggle(text.tr("voice.itn"), isOn: model.boolBinding("voice.itn"))
                        .disabled(!model.isEnabled("voice.itn"))
                        .searchAnchor("voice-itn")
                    VoiceModelRows()
                }
            }
            // The permission is the input method's, for the built-in models and a plugin alike.
            MicrophoneSection()
            Section(text.tr("models.card_installed")) {
                HintText(text.tr("models.installed_hint"))
                    .searchAnchor("installed-models")
                InstalledModels()
            }
        }
        // The downloads' questions and notices, and this page's own.
        .modifier(LearningAlerts())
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
