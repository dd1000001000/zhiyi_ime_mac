// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The switch key boxes of the Keys page and the voice key's of the Voice input page
// (settings/web/pages/keys.js, voice.js, keys_capture.js). What they do is in Core/SwitchKeys.swift
// and Core/SwitchKeysLogic.swift; the recording of a key in KeyRecorder.swift.

import SwiftUI

/// The switch keys of one page (Windows 1.8.2): the Keys page's four; 改错's on its sub-page; or the Voice input page's voice key, with how it is pressed (`voiceMode`,
/// given by that page). Each page restores only its own boxes.
struct SwitchKeysCard<VoiceMode: View>: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    let page: SettingsPage
    @StateObject private var editor: SwitchKeysEditor
    @StateObject private var recorder: KeyRecorder
    private let voiceMode: VoiceMode

    /// `editor`, `recorder`: the card's own; alert-tests passes ones it can drive.
    init(page: SettingsPage,
         editor: @autoclosure @escaping () -> SwitchKeysEditor = SwitchKeysEditor(),
         recorder: @autoclosure @escaping () -> KeyRecorder = KeyRecorder(),
         @ViewBuilder voiceMode: () -> VoiceMode) {
        self.page = page
        _editor = StateObject(wrappedValue: editor())
        _recorder = StateObject(wrappedValue: recorder())
        self.voiceMode = voiceMode()
    }

    var body: some View {
        // 混输's is under its switch, with buttons of its own (MixedKeyRows).
        ForEach(SwitchSlot.allCases.filter { $0.page == page && $0 != .mixed }) { slot in
            SwitchKeyRow(slot: slot, editor: editor, recorder: recorder) {
                if slot == .voice { voiceMode }
            }
            .searchAnchor(slot.searchAnchor)
        }
        if page == .keys {
            // 改错's too while it is on; its place, with Restore defaults, is under 改错 (AdvancedViews.swift).
            if !SwitchKeys(document: model.document).correctResting {
                SwitchKeyRow(slot: .correct, editor: editor, recorder: recorder) {}
            }
            HintText(text.tr("keys.capture_hint"))
        }
        if editor.notKept {
            Label(text.tr("mac.keys.not_kept"), systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let blocked = editor.blocked {
            Label(SwitchKeyText.blockedNote(blocked, text.strings), systemImage: "exclamationmark.triangle.fill")
                .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        if let note = SwitchKeyText.clearedNote(editor.cleared, restoredOn: page, text.strings) {
            Label(note, systemImage: "info.circle")
                .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        restoreButton
        .alert(question.title, isPresented: $editor.confirmingRestore) {
            Button(text.tr("keys.restore"), role: .destructive) { editor.restoreDefaults(on: page, in: model) }
            Button(text.tr("button.cancel"), role: .cancel) {}
        } message: {
            Text(question.message)
        }
    }

    /// Restore defaults; the Keys page's is a row of the search (keys.js), the Voice input page's not.
    @ViewBuilder private var restoreButton: some View {
        let button = Button(text.tr("keys.restore")) {
            recorder.stop()
            editor.askRestore()
        }
        if page == .keys { button.searchAnchor("keys-restore") } else { button }
    }

    private var question: PromptText {
        PromptText(SwitchKeyText.restoreQuestion(page, text.strings))
    }
}

extension SwitchKeysCard where VoiceMode == EmptyView {
    init(page: SettingsPage,
         editor: @autoclosure @escaping () -> SwitchKeysEditor = SwitchKeysEditor(),
         recorder: @autoclosure @escaping () -> KeyRecorder = KeyRecorder()) {
        self.init(page: page, editor: editor(), recorder: recorder(), voiceMode: { EmptyView() })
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
                    if slot != .mixed { Button(text.tr("mac.keys.clear")) { clear() } }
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
                if slot != .mixed {
                    Button { clear() } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                        .disabled(choice == .none)
                        .help(text.tr("mac.keys.clear"))
                        .accessibilityLabel(text.tr("mac.keys.clear"))
                }
                accessory()
            }
            if let rejected {
                Text(rejected)
                    .font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            } else if let refused = editor.refused, refused.slot == slot {
                Text(SwitchKeyText.refusal(refused.reason, for: slot, text.strings))
                    .font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            } else if slot == .mixed, let issue = SwitchKeys(document: model.document).mixedIssue {
                Label(text.tr(issue), systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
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

/// 混输's key (Windows 1.9.6): the same key gets in and out of it, so it can be changed or restored
/// but not cleared (settings/web/playground/advanced.js).
struct MixedKeyRows: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @StateObject private var editor: SwitchKeysEditor
    @StateObject private var recorder: KeyRecorder

    /// `editor`, `recorder`: the row's own; alert-tests passes ones it can drive.
    init(editor: @autoclosure @escaping () -> SwitchKeysEditor = SwitchKeysEditor(),
         recorder: @autoclosure @escaping () -> KeyRecorder = KeyRecorder()) {
        _editor = StateObject(wrappedValue: editor())
        _recorder = StateObject(wrappedValue: recorder())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SwitchKeyRow(slot: .mixed, editor: editor, recorder: recorder) {}
            HStack {
                Button(text.tr("keys.change")) { recorder.record(.mixed, into: editor, in: model) }
                Button(text.tr("keys.restore")) {
                    recorder.stop()
                    editor.askRestore()
                }
            }
            if let blocked = editor.blocked {
                Text(SwitchKeyText.blockedNote(blocked, text.strings))
                    .font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if editor.notKept {
                Label(text.tr("mac.keys.not_kept"), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        .alert(question.title, isPresented: $editor.confirmingRestore) {
            Button(text.tr("keys.restore"), role: .destructive) { editor.restoreMixed(in: model) }
            Button(text.tr("button.cancel"), role: .cancel) {}
        } message: {
            Text(question.message)
        }
    }

    private var question: PromptText { PromptText(text.tr("keys.mixed_restore")) }
}

/// "When a key is tapped alone" (keys.js of Windows 1.9.0): what the language switch's tapped key does
/// with the letters typed so far (ascii_composer.shift_action, written to each tapped key of the
/// language switch: SwitchKeys.settingShiftAction). "Custom" is shown, never chosen. Caps Lock's row
/// is not on the Mac: the system keeps that key for its own switch.
struct TapAloneCard: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer

    var body: some View {
        let keys = SwitchKeys(document: model.document)
        let action = keys.shiftAction
        VStack(alignment: .leading, spacing: 3) {
            Picker(text.tr("keys.shift_action"), selection: Binding(get: { action }, set: { chosen in
                if let next = keys.settingShiftAction(chosen) { model.setSwitchKeys(next) }
            })) {
                Text(text.tr("keys.shift_code")).tag("code")
                Text(text.tr("keys.shift_clear")).tag("clear")
                Text(text.tr("keys.shift_candidate")).tag("candidate")
                if action == "custom" { Text(text.tr("keys.custom_in_file")).tag("custom").selectionDisabled() }
            }
            .disabled(keys.languageTapKeys.isEmpty)
            HintText(text.tr("keys.shift_action_hint"))
        }
        .searchAnchor("shift-action")
    }
}
