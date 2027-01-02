// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// "Only my own voice" on the Voice input page (ownVoice of settings/web/pages/voice.js): its switch, the
// speaker model, and the voice sample with the sentence to read. The input method records
// (Core/OwnVoice.swift); leaving the page drops a recording.

import SwiftUI

struct OwnVoiceSection: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var packs: PackController
    @EnvironmentObject var voice: VoiceController
    @EnvironmentObject var own: OwnVoiceController

    var body: some View {
        Section(text.tr("voice.card_own")) {
            HintedToggle(title: text.tr("voice.own"), hint: text.tr("voice.own_desc"), isOn: model.boolBinding("voice.own_voice"))
                .searchAnchor("voice-own")
            ForEach(Array(own.missing.enumerated()), id: \.offset) { _, line in
                Label(line.resolve(text.strings), systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            modelRow.searchAnchor("voice-own-model")
            sampleRow.searchAnchor("voice-own-sample")
            HStack {
                OfflinePackagesLink()
                Spacer()
                Button(text.tr("offline.import")) {
                    chooseOfflinePackage(.ownVoice, for: packs, title: text.tr("offline.pick_title"))
                }
                .disabled(!packs.ready || !packs.canImport(.ownVoice))
            }
            .searchAnchor("voice-own-offline")
        }
        .modifier(OwnVoiceQuestion())
        .task { await own.refresh() }
        // The speech detector comes and goes with the voice models.
        .onChange(of: VoiceModelKind.allCases.map { packs.voices[$0]?.installed != nil }) {
            Task { await own.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await own.refresh() }
        }
        .onDisappear { own.leave() }
    }

    private var modelRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(text.tr("voice.own_model"))
                    if packs.ready {
                        Text(packs.ownVoice.status.resolve(text.strings))
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    ProgressLine(activity: packs.ownVoice.activity)
                }
                Spacer()
                ActionButton(button: packs.ownVoice.button) { packs.press(.ownVoice) }
                    .disabled(!canPress)
                if packs.ownVoice.canRemove {
                    Button(text.tr("learning.remove")) { packs.askRemove(.ownVoice) }
                        .disabled(packs.importing.contains(.ownVoice))
                }
            }
            HintText(text.tr("voice.own_model_hint"))
        }
    }

    private var canPress: Bool {
        switch packs.ownVoice.button {
        case .cancel: return true
        case .checking: return false
        case .download, .check, .update: return packs.ready && voice.available && !packs.importing.contains(.ownVoice)
        }
    }

    private var sampleRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(text.tr("voice.own_sample"))
                    if let state = own.sampleState {
                        Text(state.resolve(text.strings))
                            .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                            .accessibilityAddTraits(.updatesFrequently)
                    }
                }
                Spacer()
                buttons
            }
            HintText(text.tr("voice.own_sample_hint"))
            VStack(alignment: .leading, spacing: 8) {
                Text(text.tr("voice.own_sentence"))
                    .font(.title3).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if own.phase == .recording || own.phase == .starting {
                    ProgressView(value: own.level).progressViewStyle(.linear).accessibilityHidden(true)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.accentColor, lineWidth: own.phase == .recording ? 1.5 : 0))
            if let obstacle = own.obstacle { HintText(obstacle.resolve(text.strings)) }
            if let message = own.message {
                Text(message.text.resolve(text.strings))
                    .font(.callout)
                    .foregroundStyle(message.isError ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
                if message.opensMicrophone {
                    Button(text.tr("mac.voice.microphone_open")) { voice.openMicrophoneSettings() }
                }
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        switch own.phase {
        case .idle:
            Button(text.tr(own.hasSample ? "voice.own_record_again" : "voice.own_record")) { own.record() }
                .disabled(!own.canRecord)
            if own.hasSample {
                Button(text.tr("voice.own_delete")) { own.askDelete() }.disabled(!own.canDelete)
            }
        case .starting, .recording:
            Button(text.tr("learning.cancel")) { own.cancel() }.disabled(!own.canEnd)
            Button(text.tr("voice.own_record_done")) { own.finish() }
                .buttonStyle(.borderedProminent)
                .disabled(!own.canEnd)
        case .saving:
            ProgressView().controlSize(.small)
        }
    }
}

/// "Delete your voice sample?" Each button answers before it returns (README.md "Alerts").
struct OwnVoiceQuestion: ViewModifier {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var own: OwnVoiceController

    func body(content: Content) -> some View {
        content.alert(text.tr("voice.own_delete_confirm"),
                      isPresented: Binding(get: { MainActor.assumeIsolated { own.asksDelete } }, set: { _ in })) {
            Button(text.tr("voice.own_delete"), role: .destructive) { own.answerDelete(true) }
            Button(text.tr("button.cancel"), role: .cancel) { own.answerDelete(false) }
        }
    }
}
