// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The parts of the Voice input page that are not one configuration value: what keeps voice input
// from working, the two built-in models with their buttons, and where the microphone is allowed.
// What they show and do is Core/PackLogic.swift, Core/VoiceLogic.swift and Core/ModelsLogic.swift.
// Nothing here touches the microphone: it is the input method's.

import SwiftUI

struct VoiceNotes: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var packs: PackController
    @EnvironmentObject var voice: VoiceController

    var body: some View {
        ForEach(Array(voice.notes.enumerated()), id: \.offset) { _, note in
            Label(note.resolve(text.strings), systemImage: "exclamationmark.triangle")
                .font(.callout)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The two built-in models (voice_model_view): what is installed, their buttons ("Use this" only
/// changes the choice), import, and what the models are.
struct VoiceModelRows: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var packs: PackController
    @EnvironmentObject var voice: VoiceController

    var body: some View {
        if packs.ready {
            ForEach(voice.shownModels, id: \.self) { VoiceModelRow(kind: $0) }
        } else {
            PackProblem()
        }
        HStack {
            OfflinePackagesLink()
            Spacer()
            Button(text.tr("offline.import")) {
                chooseOfflinePackage(.voice, for: packs, title: text.tr("offline.pick_title"))
            }
            .disabled(!packs.ready || !voice.canImport)
        }
        .searchAnchor("voice-offline")
        if let line = voice.trialLine {
            if voice.trialFailed {
                Text(line.resolve(text.strings))
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HintText(line.resolve(text.strings))
            }
        }
    }
}

struct VoiceModelRow: View {
    let kind: VoiceModelKind
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var packs: PackController
    @EnvironmentObject var voice: VoiceController
    @EnvironmentObject var models: ModelsController

    var body: some View {
        if let card = packs.voices[kind] {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(voice.rowName(kind).resolve(text.strings)).fixedSize(horizontal: false, vertical: true)
                        Text(card.status.resolve(text.strings))
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        ProgressLine(activity: card.activity)
                    }
                    Spacer()
                    if voice.canUse(kind) {
                        Button(text.tr("voice.use_this")) { models.useVoiceModel(kind) }
                    }
                    // Neither button while the model is tried (show_voice_state).
                    if !voice.testing {
                        ActionButton(button: card.button) { packs.press(.voice(kind)) }
                            .disabled(!voice.canPress(kind))
                    }
                    if card.canRemove && !voice.testing {
                        Button(text.tr("learning.remove")) { packs.askRemove(.voice(kind)) }
                            .disabled(!voice.canRemove(kind))
                    }
                }
                HintText(voice.otherBusy(kind) ? text.tr(voice.hintKey(kind)) + " " + text.tr("voice.other_busy")
                                               : text.tr(voice.hintKey(kind)))
            }
        }
    }
}

/// The permission belongs to the input method: this says where it is given, and opens that pane.
struct MicrophoneSection: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var voice: VoiceController

    var body: some View {
        Section(text.tr("mac.voice.microphone")) {
            HintText(text.tr("mac.voice.microphone_hint"))
                .searchAnchor("microphone")
            Button(text.tr("mac.voice.microphone_open")) { voice.openMicrophoneSettings() }
            if voice.paneFailed {
                Text(text.tr("mac.voice.microphone_failed"))
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
