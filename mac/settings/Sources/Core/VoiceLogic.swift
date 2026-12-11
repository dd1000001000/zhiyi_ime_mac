// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the voice input part of the Models page does besides the downloads (PackLogic.swift) and
// the configuration rules (SchemaVoice.swift): which model's card it shows, what its buttons may
// do, what a downloaded, removed or imported model changes in the configuration, and the way to the
// microphone's pane of System Settings (settings/editor_voice_panel.cc, web_api_models.cc). The
// views are App/ModelsPage.swift and App/VoiceViews.swift.
//
// The input method records, so the microphone permission is its own: this program never asks for it
// and never looks it up.
//
// As Windows does, a downloaded or imported SenseVoice model is tried once on the CPU, which also
// shows that it runs (editor_voice_panel.cc start_voice_test; SpeechTrial.swift). Nothing is
// recorded for it. Qwen3-ASR is not tried.
//
// Not like Windows: there is no choice of a graphics card (macOS recognizes on the CPU). Voice input
// can be turned off while a model is on its way or being tried (Windows greys the box then), and the
// model's arrival does not turn it on again.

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
    /// The model the voice row shows while it is downloaded (ModelsController): voice.model stays
    /// until it is here.
    @Published var pending: VoiceModelKind?
    /// Opens a pane of System Settings; false when the system did not. The window gives NSWorkspace
    /// (SettingsApp.swift); without that nothing is opened.
    private let openPane: @MainActor (URL) -> Bool
    /// model.voiceSwitchOffs as it was when the download or import of a model was started.
    private var switchOffsAtStart: [VoiceModelKind: Int] = [:]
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
        packs.voiceInstallStarted = { [weak self] kinds in
            guard let self else { return }
            for kind in kinds { switchOffsAtStart[kind] = self.model.voiceSwitchOffs }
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

    func handle(_ event: PackEvent) {
        switch event {
        case let .voicePackageChosen(kind):
            // The package's model is the one shown (and installed).
            model.set(VoiceKeys.model, .string(kind.rawValue))
        case .installed, .removed:
            if event == .removed(.voice(.senseVoice)) { trialMilliseconds = nil }
            // The model arrived: tried, also when voice input stays off.
            if event == .installed(.voice(.senseVoice)) {
                trialMilliseconds = nil
                trySpeech()
            }
            // Downloaded to be used: on; removed: off. Only for the chosen model. The model refuses
            // to turn it on where nothing can recognize. A voice plugin keeps voice input as it is.
            guard plugin == nil, let on = event.voiceEnable(selected: selected), model.value(VoiceKeys.enable) != .bool(on) else { return }
            // Switched off while this model was on its way: it stays off.
            if on, let atStart = switchOffsAtStart[selected], atStart != model.voiceSwitchOffs { return }
            model.set(VoiceKeys.enable, .bool(on))
        }
    }

    // MARK: The trial run

    /// The model the voice row waited for is here and chosen now (ModelsController): tried, as one
    /// that arrives while it is the chosen one.
    func modelArrived() {
        trialMilliseconds = nil
        trySpeech()
    }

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

    var selected: VoiceModelKind { .named(model.value(VoiceKeys.model).stringValue) }

    /// The plugin that recognizes instead of a built-in model; the models' controls wait then.
    var plugin: String? { ModelRules.plugin(.voice, in: model.document) }

    /// A voice plugin records through the speech detector, which comes with a built-in model (the
    /// application ships none): with no model installed one has to be brought here all the same.
    var needsDetector: Bool {
        plugin != nil && packs.ready && VoiceModelKind.allCases.allSatisfy { packs.voices[$0]?.installed == nil }
    }

    private var modelsWait: Bool { plugin != nil && !needsDetector }

    /// The model whose card is shown first: the one being downloaded for the row, else the chosen.
    var carded: VoiceModelKind { pending ?? selected }

    /// The models with a row: the chosen one, and another while something is done with it (it was
    /// chosen when that started; its Cancel must stay). Where nothing can recognize the model cannot
    /// be chosen, so another that has files here has a row too: they can be removed.
    var shownModels: [VoiceModelKind] {
        [carded] + VoiceModelKind.allCases.filter { kind in
            guard kind != carded, let card = packs.voices[kind] else { return false }
            return card.activity != .idle || (!available && (card.installed != nil || card.hasLeftovers))
        }
    }

    /// The name above a row, when the rows are not just the chosen model's.
    func rowName(_ kind: VoiceModelKind) -> LocalText? {
        shownModels == [carded] ? nil : .key(kind == .qwen ? "voice.model_qwen" : "voice.model_sensevoice")
    }

    var hintKey: String { carded == .qwen ? "voice.model_hint_qwen" : "voice.model_hint" }

    /// Why voice input cannot work as set, when the page can say.
    var notes: [LocalText] {
        var out: [LocalText] = []
        if plugin != nil {
            if available && needsDetector { out.append(.key("mac.voice.plugin_no_detector")) }
            return out
        }
        if !available { out.append(.key("mac.voice.no_recognizer")) }
        if available && model.value(VoiceKeys.enable) == .bool(true) && packs.ready && packs.voices[selected]?.installed == nil {
            out.append(.key("mac.voice.on_without_model"))
        }
        return out
    }

    /// The voice key as the Keys page has it (show_voice_key).
    func keyName(_ strings: UIStrings) -> String {
        let choice = SwitchKeys(document: model.document).choice(.voice)
        return choice == .none ? strings("voice.key_none") : SwitchKeyText.name(of: choice, strings)
    }

    // MARK: The model's buttons

    /// Download, Check, Update, or Cancel. Where nothing can recognize only Cancel does anything
    /// useful; and while a voice package is being opened, which may bring either model.
    func canPress(_ kind: VoiceModelKind) -> Bool {
        if testing { return false }
        switch packs.voices[kind]?.button {
        case .cancel: return true
        case .checking, nil: return false
        case .download, .check, .update: return available && !modelsWait && !packs.importing.contains(.voice)
        }
    }

    var canImport: Bool { available && !modelsWait && !testing && packs.canImport(.voice) }

    /// Also where nothing can recognize (what was downloaded can be deleted), but not while a voice
    /// package is being opened: its question would replace this one.
    func canRemove(_ kind: VoiceModelKind) -> Bool {
        packs.voices[kind]?.canRemove == true && plugin == nil && !testing && !packs.importing.contains(.voice)
    }

    // MARK: The microphone

    func openMicrophoneSettings() {
        paneFailed = !openPane(Self.microphonePane)
    }
}
