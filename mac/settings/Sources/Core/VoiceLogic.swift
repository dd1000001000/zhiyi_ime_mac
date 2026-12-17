// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the Voice input page does besides the downloads (PackLogic.swift), the switch and the choice
// (ModelsController.setFeature, useVoiceModel; ModelRules) and the configuration rules
// (SchemaVoice.swift): the two built-in models' rows and what their buttons may do, the trial of
// SenseVoice, and the way to the microphone's pane of System Settings (settings/web/pages/voice.js,
// web_api_models.cc voice_model_view). The views are App/VoicePage.swift and App/VoiceViews.swift.
//
// Since Windows 1.8.2 a download or an import only brings the model: it is not chosen and voice input
// is not turned on (R5); a removed model that was chosen hands over to the other downloaded one or
// turns voice input off (R6, ModelsController).
//
// The input method records, so the microphone permission is its own: this program never asks for it
// and never looks it up.
//
// As Windows does, a downloaded or imported SenseVoice model is tried once on the CPU, which also
// shows that it runs (editor_voice_panel.cc start_voice_test; SpeechTrial.swift). Nothing is
// recorded for it. Qwen3-ASR is not tried.
//
// Not like Windows: there is no choice of a graphics card (macOS recognizes on the CPU).

import Combine
import Foundation

@MainActor
final class VoiceController: ObservableObject {
    /// Privacy & Security > Microphone of System Settings.
    nonisolated static let microphonePane =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!

    let model: ConfigModel
    let packs: PackController
    /// false: the input method around this program cannot recognize speech.
    let available: Bool
    /// System Settings did not take the pane's address.
    @Published private(set) var paneFailed = false
    /// Opens a pane of System Settings; false when the system did not. The window gives NSWorkspace
    /// (SettingsApp.swift); without that nothing is opened.
    private let openPane: @MainActor (URL) -> Bool
    private let trials: ModelTrials
    /// A trial of the model is running: its controls wait.
    @Published private(set) var testing = false
    /// What the last trial of SenseVoice found, in ms (0: it does not run); nil: nothing to say.
    @Published private(set) var trialMilliseconds: Double?
    /// The trial in progress (the tests wait for it).
    private(set) var trial: Task<Void, Never>?

    /// Whether the input method around the program has the recognition program and its runtime. A
    /// program that is not inside an input method (a build directory) cannot tell and leaves the
    /// page usable, as for the translator.
    nonisolated static func hasRecognizer(host: InputMethodHost?, application: PackApplication) -> Bool {
        host == nil || application.voiceAvailable
    }

    /// After LearningController, which takes `packs.events` for itself: this one passes every event
    /// on to whoever had them.
    init(model: ConfigModel, packs: PackController, available: Bool,
         openPane: @escaping @MainActor (URL) -> Bool = { _ in false }, trials: ModelTrials = .none) {
        self.model = model
        self.packs = packs
        self.available = available
        self.openPane = openPane
        self.trials = trials
        model.voiceGate = { [weak packs] in
            VoiceGate(available: available,
                      installed: { kind in
                          guard let packs, packs.ready else { return nil }
                          return packs.voices[kind]?.installed != nil
                      })
        }
        let before = packs.events
        packs.events = { [weak self] event in
            before?(event)
            self?.handle(event)
        }
        let edited = model.edited
        model.edited = { [weak self] key in
            edited?(key)
            // The other model's state: a failure is not said again (show_voice_device).
            if key == VoiceKeys.model, self?.trialMilliseconds == 0 { self?.trialMilliseconds = nil }
        }
    }

    // MARK: What the downloads change

    /// A model that arrives or goes changes no setting here (R5; R6 is ModelsController's): SenseVoice
    /// that arrives is tried, also while voice input is off.
    func handle(_ event: PackEvent) {
        if event == .removed(.voice(.senseVoice)) { trialMilliseconds = nil }
        if event == .installed(.voice(.senseVoice)) {
            trialMilliseconds = nil
            trySpeech()
        }
    }

    // MARK: The trial run

    /// start_voice_test: SenseVoice only (Qwen3-ASR is not timed), when it is the chosen model, it
    /// is installed and the input method has the program.
    private func trySpeech() {
        guard !testing, let run = trials.speech, selected == .senseVoice, let data = packs.dataFolder,
              let installed = ModelStore(dataFolder: data, subject: .voice(.senseVoice)).installed() else { return }
        testing = true
        let model = installed.folder.appendingPathComponent("model.int8.onnx")
        let tokens = installed.folder.appendingPathComponent("tokens.txt")
        trial = Task { [weak self] in
            let milliseconds = await run(model, tokens)
            self?.trialMilliseconds = milliseconds
            self?.testing = false
        }
    }

    /// The line under the model about its trial (voice.device_testing, the CPU's time, or that the
    /// model cannot run), nil when there is nothing to say.
    var trialLine: LocalText? {
        if testing { return .key("voice.device_testing") }
        guard selected == .senseVoice, let milliseconds = trialMilliseconds else { return nil }
        if milliseconds <= 0 { return .key("voice.model_failed") }
        return .key("voice.device_cpu_result", args: ["", String(Int(milliseconds + 0.5))])
    }

    var trialFailed: Bool { !testing && selected == .senseVoice && trialMilliseconds == 0 }

    // MARK: What the page says

    /// The built-in model voice.model names (the one used when no plugin is chosen).
    var selected: VoiceModelKind { .named(model.value(VoiceKeys.model).stringValue) }

    /// The chosen plugin, recognizing now or kept while voice input is off.
    var plugin: String? { RoleValue.plugin(of: ModelRules.choiceValue(.voice, in: model.document)) }

    /// A voice plugin records through the speech detector, which comes with a built-in model (the
    /// application ships none): with no model installed one has to be brought here all the same.
    var needsDetector: Bool {
        plugin != nil && packs.ready && VoiceModelKind.allCases.allSatisfy { packs.voices[$0]?.installed == nil }
    }

    /// The two built-in models, SenseVoice (recommended) first.
    var shownModels: [VoiceModelKind] { [.senseVoice, .qwen] }

    /// The name of a model's row: its short name, "(recommended)" for SenseVoice, and "current choice"
    /// when it is the downloaded choice.
    func rowName(_ kind: VoiceModelKind) -> LocalText {
        var parts: [LocalText] = [.shortName(.key(kind == .qwen ? "models.row_qwen" : "models.row_sensevoice"))]
        if kind == .senseVoice { parts.append(.key("voice.recommended")) }
        var name = LocalText.joined(parts, separator: "")
        if inUse(kind) { name = .joined([name, .key("voice.in_use")], separator: " · ") }
        return name
    }

    func hintKey(_ kind: VoiceModelKind) -> String { kind == .qwen ? "voice.model_hint_qwen" : "voice.model_hint" }

    /// Why voice input cannot work as set, when the page can say.
    var notes: [LocalText] {
        var out: [LocalText] = []
        if !available { out.append(.key("mac.voice.no_recognizer")) }
        if plugin != nil && available && needsDetector { out.append(.key("mac.voice.plugin_no_detector")) }
        return out
    }

    /// The voice key, empty: the page says so (voice.key_empty).
    var keyEmpty: Bool { SwitchKeys(document: model.document).choice(.voice) == .none }

    // MARK: The models' buttons (voice_model_view)

    private func busy(_ kind: VoiceModelKind) -> Bool {
        (packs.voices[kind]?.activity ?? .idle) != .idle
    }

    /// The other model is being downloaded, checked or imported: one at a time (voice.other_busy).
    func otherBusy(_ kind: VoiceModelKind) -> Bool {
        VoiceModelKind.allCases.contains { $0 != kind && busy($0) } || packs.importing.contains(.voice)
    }

    /// The model is the choice and downloaded.
    func inUse(_ kind: VoiceModelKind) -> Bool {
        ModelRules.choiceValue(.voice, in: model.document) == RoleValue.voice(kind) && packs.voices[kind]?.installed != nil
    }

    /// "Use this": downloaded, not the choice, nothing under way (only the choice changes, R7).
    func canUse(_ kind: VoiceModelKind) -> Bool {
        available && packs.voices[kind]?.installed != nil && !inUse(kind) && !testing
            && !VoiceModelKind.allCases.contains(where: busy) && !packs.importing.contains(.voice)
    }

    /// Download, Check, Update, or Cancel. Where nothing can recognize only Cancel does anything
    /// useful; one model at a time; and while a voice package is being opened, which may bring either.
    /// A chosen plugin does not grey them (the models are managed whatever recognizes).
    func canPress(_ kind: VoiceModelKind) -> Bool {
        if testing { return false }
        switch packs.voices[kind]?.button {
        case .cancel: return true
        case .checking, nil: return false
        case .download, .check, .update: return available && !otherBusy(kind)
        }
    }

    var canImport: Bool { available && !testing && packs.canImport(.voice) }

    /// Also where nothing can recognize (what was downloaded can be deleted), but not while the other
    /// model or a voice package is under way: its question would replace this one.
    func canRemove(_ kind: VoiceModelKind) -> Bool {
        packs.voices[kind]?.canRemove == true && !testing && !otherBusy(kind)
    }

    /// The voice key as it is set (show_voice_key).
    func keyName(_ strings: UIStrings) -> String {
        let choice = SwitchKeys(document: model.document).choice(.voice)
        return choice == .none ? strings("voice.key_none") : SwitchKeyText.name(of: choice, strings)
    }

    // MARK: The microphone

    func openMicrophoneSettings() {
        paneFailed = !openPane(Self.microphonePane)
    }
}
