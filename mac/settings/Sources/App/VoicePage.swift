// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Voice input page (settings/web/pages/voice.js, Windows 1.8.2): the voice.enable switch and what
// recognizes now, the voice key (moved here from the Keys page) with how it is pressed, where the
// text while speaking is shown, the two built-in voice models (download, update, cancel, remove, "Use this"; one at a time),
// "only my own voice" (OwnVoiceViews.swift, Windows 1.9.5), the
// recognition settings shared by the models and the plugins, and where the microphone is allowed.
// The switch never changes the choice and a download never chooses (R5, R7). The parts are
// VoiceViews.swift; what they do is Core/VoiceLogic.swift and Core/ModelsLogic.swift.

import AppKit
import SwiftUI

struct VoicePage: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var packs: PackController
    @EnvironmentObject var voice: VoiceController
    @EnvironmentObject var models: ModelsController

    var body: some View {
        PageScaffold(title: text.tr("nav.voice")) {
            Section(text.tr("voice.card")) {
                // R3: off while the choice cannot serve, the switch waits (download a model first).
                HintedToggle(title: text.tr("voice.enable"), hint: text.tr("voice.enable_desc"),
                             isOn: model.featureBinding("voice.enable"))
                    .disabled(!model.isEnabled("voice.enable"))
                    .searchAnchor("voice-enable")
                VoiceNotes()
                ModelUsingLine(role: .voice)
                if let provider = models.voiceProvider { HintText(provider.resolve(text.strings)) }
                SwitchKeysCard(page: .voice) {
                    Picker(text.tr("keys.voice"), selection: model.choiceBinding("voice.key_mode")) {
                        Text(text.tr("keys.voice_tap")).tag("tap")
                        Text(text.tr("keys.voice_hold")).tag("hold")
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                if voice.keyEmpty {
                    Label(text.tr("voice.key_empty"), systemImage: "exclamationmark.circle")
                        .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                HintText(text.tr("voice.usage"))
                // Issue #117: also with SenseVoice, which only gives its text at the end.
                HintedToggle(title: text.tr("voice.text_in_box"), hint: text.tr("voice.text_in_box_hint"),
                             isOn: model.boolBinding("voice.text_in_box"))
                    .searchAnchor("voice-text-in-box")
            }
            Section {
                VoiceModelRows()
            } header: {
                Text(text.tr("voice.card_builtin"))
                    .searchAnchor("voice-models")
            } footer: {
                HintText(text.tr("voice.card_builtin_hint"))
            }
            OwnVoiceSection()
            Section(text.tr("voice.card_recognize")) {
                Picker(text.tr("voice.language"), selection: model.choiceBinding("voice.language")) {
                    Text(text.tr("voice.lang_auto")).tag("auto")
                    Text(text.tr("voice.lang_zh")).tag("zh")
                    Text(text.tr("voice.lang_en")).tag("en")
                    Text(text.tr("voice.lang_yue")).tag("yue")
                }
                .disabled(!model.isEnabled("voice.language"))
                .searchAnchor("voice-language")
                HintText(text.tr("voice.language_hint"))
                HintedToggle(title: text.tr("voice.itn"), hint: text.tr("voice.itn_hint"), isOn: model.boolBinding("voice.itn"))
                    .disabled(!model.isEnabled("voice.itn"))
                    .searchAnchor("voice-itn")
            }
            // The permission is the input method's, for the built-in models and a plugin alike.
            MicrophoneSection()
        }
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
