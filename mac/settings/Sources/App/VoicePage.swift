// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Voice input page (settings/editor_voice_panel.cc; docs/voice-input.md). The configuration
// controls are here; the voice key line, the model's rows and the microphone card are
// VoiceViews.swift, what they do Core/PackLogic.swift and Core/VoiceLogic.swift.

import SwiftUI

struct VoicePage: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var packs: PackController
    @EnvironmentObject var voice: VoiceController

    var body: some View {
        PageScaffold(title: text.tr("nav.voice")) {
            Section(text.tr("voice.card")) {
                VoiceNotes()
                // Usable to turn it off at any time; on only with the chosen model installed.
                Toggle(text.tr("voice.enable"), isOn: model.boolBinding("voice.enable"))
                    .disabled(!model.isEnabled("voice.enable"))
                VoiceKeyLine()
                HintText(text.tr("voice.usage"))
            }
            Section(text.tr("voice.card_model")) {
                // Choosing a model that is not installed turns voice input off (VoiceRules).
                Picker(text.tr("voice.model"), selection: model.choiceBinding("voice.model")) {
                    Text(text.tr("voice.model_sensevoice")).tag("sensevoice")
                    Text(text.tr("voice.model_qwen")).tag("qwen3-asr")
                }
                .disabled(!model.isEnabled("voice.model"))
                VoiceModelRows()
                Picker(text.tr("voice.language"), selection: model.choiceBinding("voice.language")) {
                    Text(text.tr("voice.lang_auto")).tag("auto")
                    Text(text.tr("voice.lang_zh")).tag("zh")
                    Text(text.tr("voice.lang_en")).tag("en")
                    Text(text.tr("voice.lang_yue")).tag("yue")
                }
                .disabled(!model.isEnabled("voice.language"))
                Toggle(text.tr("voice.itn"), isOn: model.boolBinding("voice.itn"))
                    .disabled(!model.isEnabled("voice.itn"))
            }
            MicrophoneSection()
        }
        // The downloads' questions and notices.
        .modifier(LearningAlerts())
        .task { await packs.load() }
    }
}
