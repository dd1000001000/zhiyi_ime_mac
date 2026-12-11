// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The switch key card of the Keys page (settings/editor_general_panel.cc, create_keys_panel). What
// it does is in Core/SwitchKeys.swift and Core/SwitchKeysLogic.swift; the recording of a key in
// KeyRecorder.swift.

import SwiftUI

/// `VoiceMode`: the menu beside the voice key (the page gives it: tapped or held).
struct SwitchKeysCard<VoiceMode: View>: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @StateObject private var editor: SwitchKeysEditor
    @StateObject private var recorder: KeyRecorder
    private let voiceMode: VoiceMode

    /// `editor`, `recorder`: the card's own; alert-tests passes ones it can drive.
    init(editor: @autoclosure @escaping () -> SwitchKeysEditor = SwitchKeysEditor(),
         recorder: @autoclosure @escaping () -> KeyRecorder = KeyRecorder(),
         @ViewBuilder voiceMode: () -> VoiceMode) {
        _editor = StateObject(wrappedValue: editor())
        _recorder = StateObject(wrappedValue: recorder())
        self.voiceMode = voiceMode()
    }

    var body: some View {
        Section(text.tr("keys.card")) {
            ForEach(SwitchSlot.allCases) { slot in
                SwitchKeyRow(slot: slot, editor: editor, recorder: recorder) {
                    if slot == .voice { voiceMode }
                }
                .searchAnchor(slot.searchAnchor)
            }
            HintText(text.tr("keys.capture_hint"))
            if editor.notKept {
                Label(text.tr("mac.keys.not_kept"), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(text.tr("keys.restore")) {
                recorder.stop()
                editor.askRestore()
            }
            .searchAnchor("keys-restore")
            .alert(question.title, isPresented: $editor.confirmingRestore) {
                Button(text.tr("keys.restore"), role: .destructive) { editor.restoreDefaults(in: model) }
                Button(text.tr("button.cancel"), role: .cancel) {}
            } message: {
                Text(question.message)
            }
        }
    }

    private var question: PromptText {
        PromptText(SwitchKeyText.restoreQuestion(SwitchKeys(document: model.document), text.strings))
    }
}

extension SwitchKeysCard where VoiceMode == EmptyView {
    init(editor: @autoclosure @escaping () -> SwitchKeysEditor = SwitchKeysEditor(),
         recorder: @autoclosure @escaping () -> KeyRecorder = KeyRecorder()) {
        self.init(editor: editor(), recorder: recorder(), voiceMode: { EmptyView() })
    }
}

/// One switch: the box (click, then press the key), the side of a tapped modifier, and clear.
struct SwitchKeyRow<Accessory: View>: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    let slot: SwitchSlot
    @ObservedObject var editor: SwitchKeysEditor
    @ObservedObject var recorder: KeyRecorder
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        let choice = SwitchKeys(document: model.document).choice(slot)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(text.tr(slot.labelKey))
                Spacer()
                Button {
                    recorder.record(slot, into: editor, in: model)
                } label: {
                    Text(boxText(choice))
                        .foregroundStyle(boxColor(choice))
                        .frame(minWidth: 230)
                }
                .contextMenu {
                    Button(text.tr("mac.keys.clear")) { clear() }
                }
                .accessibilityLabel([text.tr(slot.labelKey), boxText(choice), rejected].compactMap { $0 }.joined(separator: " "))
                if case let .tap(family, side) = choice {
                    Picker("", selection: sideBinding(family, side)) {
                        ForEach(TapSide.allCases, id: \.self) {
                            Text(SwitchKeyText.side($0, of: family, text.strings)).tag($0)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                Button { clear() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .disabled(choice == .none)
                    .help(text.tr("mac.keys.clear"))
                    .accessibilityLabel(text.tr("mac.keys.clear"))
                accessory()
            }
            if let rejected {
                Text(rejected)
                    .font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            } else if let refused = editor.refused, refused.slot == slot {
                Text(SwitchKeyText.refusal(refused.reason, text.strings))
                    .font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            } else if case let .combo(shortcut) = choice, let advice = SystemShortcutAdvice.textKey(for: shortcut) {
                Label(text.tr(advice), systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if slot == .voice, let note = SwitchKeyText.holdNote(mode: model.string("voice.key_mode"), voiceKey: choice) {
                Label(text.tr(note), systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let hint = slot.hintKey { HintText(text.tr(hint)) }
        }
        .onDisappear { if recorder.slot == slot { recorder.stop() } }
    }

    private func boxText(_ choice: KeyChoice) -> String {
        SwitchKeyText.box(choice, recording: recorder.slot == slot, text.strings)
    }

    /// Why this row's recording did not take the last key. Under the row: the box has one line,
    /// which would cut the sentence off.
    private var rejected: String? {
        recorder.slot == slot ? recorder.rejection.map { text.tr($0.textKey) } : nil
    }

    private func boxColor(_ choice: KeyChoice) -> Color {
        if recorder.slot == slot { return recorder.rejection == nil ? .accentColor : .red }
        return choice == .none ? .secondary : .primary
    }

    private func clear() {
        recorder.stop()
        editor.choose(slot, .none, in: model)
    }

    private func sideBinding(_ family: ModifierFamily, _ side: TapSide) -> Binding<TapSide> {
        Binding(get: { side },
                set: { picked in
                    MainActor.assumeIsolated {
                        recorder.stop()
                        _ = editor.choose(slot, .tap(family, picked), in: model)
                    }
                })
    }
}
