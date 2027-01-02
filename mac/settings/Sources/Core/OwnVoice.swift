// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// "Only my own voice" on the Voice input page (settings/web_api_own_voice.cc, issue #118): the voice
// sample. The speaker model is a package like the voice models (PackController, PackSubject.ownVoice),
// and the switch voice.own_voice a setting like any other.
//
// Not like Windows: the input method records the sample, not this program. It has the microphone
// permission already. This program asks over the control channel (kOwnVoiceRequest) and follows; neither
// the sound nor the sample's path comes here. A recording nobody asks about for 5 seconds is dropped
// there, so one never goes on after this window is gone.
//
//   {"op":"status"} {"op":"record"} {"op":"stop"} {"op":"cancel"} {"op":"delete"}
//   -> {"ok":true,"model":B,"model_version":N,"sample":B,"detector":B,"permission":"granted"|"not_asked"|"denied",
//       "state":"none"|"recording"|"saved"|"failed"|"cancelled","error":"...","level":0...1,"seconds":N,"left":N}
//   -> {"ok":false,"error":"invalid"|"unavailable"|"busy"|"not_deleted"}

import Foundation

struct OwnVoiceStatus: Equatable, Sendable {
    enum State: String, Sendable { case none, recording, saved, failed, cancelled }

    /// The speaker model, as the input method finds it.
    var model = false
    var sample = false
    /// The speech detector, which comes with a built-in voice model: without it nothing is recorded.
    var detector = false
    var state = State.none
    /// Why it failed.
    var error = ""
    /// How loud it is now, 0 to 1.
    var level = 0.0
    var seconds = 0

    init(model: Bool = false, sample: Bool = false, detector: Bool = false, state: State = .none, error: String = "",
         level: Double = 0, seconds: Int = 0) {
        self.model = model
        self.sample = sample
        self.detector = detector
        self.state = state
        self.error = error
        self.level = level
        self.seconds = seconds
    }

    init?(_ answer: JSONValue) {
        guard answer.value(at: ["ok"]) == .bool(true),
              let state = answer.value(at: ["state"])?.stringValue.flatMap(State.init) else { return nil }
        func flag(_ key: String) -> Bool { answer.value(at: [key])?.boolValue ?? false }
        model = flag("model")
        sample = flag("sample")
        detector = flag("detector")
        self.state = state
        error = answer.value(at: ["error"])?.stringValue ?? ""
        switch answer.value(at: ["level"]) {
        case let .double(value)?: level = value.isFinite ? min(max(value, 0), 1) : 0
        case let .int(value)?: level = min(max(Double(value), 0), 1)
        default: level = 0
        }
        seconds = max(answer.value(at: ["seconds"])?.intValue ?? 0, 0)
    }
}

struct OwnVoiceRefusal: Error, Equatable { var code: String }

struct OwnVoiceClient: Sendable {
    let requester: any ControlRequester
    var timeout: TimeInterval = 10

    func ask(_ operation: String) async throws -> OwnVoiceStatus {
        let answer = try await requester.requestJSON(.ownVoice, .object(["op": .string(operation)]), timeout: timeout)
        if let status = OwnVoiceStatus(answer) { return status }
        throw OwnVoiceRefusal(code: answer.value(at: ["error"])?.stringValue ?? "unavailable")
    }
}

@MainActor
final class OwnVoiceController: ObservableObject {
    enum Phase: Equatable, Sendable { case idle, starting, recording, saving }

    /// What the last recording or deletion has to say.
    struct Message: Equatable, Sendable {
        var text: LocalText
        var isError = false
        /// The microphone's pane of System Settings helps.
        var opensMicrophone = false
    }

    private let model: ConfigModel
    private let packs: PackController
    private let client: OwnVoiceClient
    /// Between two questions while it records.
    private let pollInterval: Duration

    /// nil: the input method has not answered.
    @Published private(set) var status: OwnVoiceStatus?
    /// It was asked at least once.
    @Published private(set) var asked = false
    @Published private(set) var phase = Phase.idle
    @Published private(set) var message: Message?
    /// "Delete your voice sample?" is shown.
    @Published private(set) var asksDelete = false

    /// How the recording is to end; asked for between two questions, so requests never cross.
    private var ending: String?
    /// The recording or the deletion (the tests wait for it).
    private(set) var work: Task<Void, Never>?

    init(model: ConfigModel, packs: PackController, requester: any ControlRequester, pollInterval: Duration = .milliseconds(120)) {
        self.model = model
        self.packs = packs
        client = OwnVoiceClient(requester: requester)
        self.pollInterval = pollInterval
    }

    // MARK: What the page says

    var hasSample: Bool { status?.sample ?? false }

    /// What the switch still needs, while it is on.
    var missing: [LocalText] {
        guard model.value(VoiceKeys.ownVoice) == .bool(true) else { return [] }
        var lines: [LocalText] = []
        if packs.ready ? packs.ownVoice.installed == nil : status?.model == false { lines.append(.key("voice.own_no_model")) }
        if status?.sample == false { lines.append(.key("voice.own_no_sample")) }
        return lines
    }

    /// The state of the sample; nil: not known.
    var sampleState: LocalText? {
        switch phase {
        case .starting: return .key("voice.own_recording", args: ["0"])
        case .recording: return .key("voice.own_recording", args: [String(status?.seconds ?? 0)])
        case .saving: return .key("voice.own_saving")
        case .idle: return status.map { .key($0.sample ? "voice.own_sample_there" : "voice.own_sample_none") }
        }
    }

    /// Why nothing can be recorded now.
    var obstacle: LocalText? {
        guard asked, phase == .idle else { return nil }
        guard let status else { return .key("mac.voice.own_unavailable") }
        return status.detector ? nil : .key("mac.voice.own_no_detector")
    }

    var canRecord: Bool { phase == .idle && work == nil && status?.detector == true }
    var canDelete: Bool { phase == .idle && work == nil && hasSample }
    /// Read to the end, or drop it.
    var canEnd: Bool { (phase == .starting || phase == .recording) && ending == nil }
    var level: Double { phase == .recording ? status?.level ?? 0 : 0 }

    /// What a recording that failed says.
    static func failure(_ error: String) -> Message {
        switch error {
        case "too_short": return Message(text: .key("voice.own_too_short"), isError: true)
        case "not_saved": return Message(text: .key("voice.own_save_failed"), isError: true)
        case "no_microphone": return Message(text: .key("voice.bar_no_microphone"), isError: true)
        case "microphone_denied": return Message(text: .key("voice.bar_microphone_denied"), isError: true, opensMicrophone: true)
        case "microphone_ask": return Message(text: .key("mac.voice.own_ask"))
        case "secure_input": return Message(text: .key("mac.voice.own_secure_input"), isError: true)
        case "no_detector": return Message(text: .key("mac.voice.own_no_detector"), isError: true)
        case "busy": return Message(text: .key("mac.voice.own_busy"), isError: true)
        case "not_deleted": return Message(text: .key("voice.own_delete_failed"), isError: true)
        case "unavailable", "invalid": return Message(text: .key("mac.voice.own_unavailable"), isError: true)
        default: return Message(text: .key("voice.bar_microphone_failed"), isError: true)
        }
    }

    private static func failure(_ error: Error) -> Message { failure((error as? OwnVoiceRefusal)?.code ?? "unavailable") }

    // MARK: Actions

    /// The page appears, comes to the front, or a voice model came or went.
    func refresh() async {
        guard work == nil else { return }
        let found = try? await client.ask("status")
        guard work == nil else { return }  // a recording started meanwhile
        status = found
        asked = true
    }

    func record() {
        guard canRecord else { return }
        message = nil
        ending = nil
        phase = .starting
        work = Task { [weak self] in await self?.follow() }
    }

    private func follow() async {
        var result: Message?
        do {
            var now = try await client.ask("record")
            while now.state == .recording {
                status = now
                if let operation = ending {
                    now = try await client.ask(operation)
                    break
                }
                phase = .recording
                try await Task.sleep(for: pollInterval)
                now = try await client.ask(ending ?? "status")
            }
            status = now
            switch now.state {
            case .saved: result = Message(text: .key("voice.own_saved"))
            case .failed: result = Self.failure(now.error)
            case .recording, .none, .cancelled: break  // dropped: nothing to say
            }
        } catch {
            result = Self.failure(error)
            if !(error is OwnVoiceRefusal) { status = nil }
        }
        ending = nil
        message = result
        phase = .idle
        work = nil
    }

    /// Read to the end: checked and saved.
    func finish() {
        guard canEnd else { return }
        ending = "stop"
        phase = .saving
    }

    /// Dropped; the old sample stays.
    func cancel() {
        guard canEnd else { return }
        ending = "cancel"
    }

    /// The page is left: a recording is dropped, one that is being saved is not.
    func leave() {
        cancel()
        asksDelete = false
        message = nil
    }

    func askDelete() {
        guard canDelete else { return }
        message = nil
        asksDelete = true
    }

    func answerDelete(_ yes: Bool) {
        guard asksDelete else { return }
        asksDelete = false
        guard yes, canDelete else { return }
        work = Task { [weak self] in
            guard let self else { return }
            do { self.status = try await self.client.ask("delete") } catch { self.message = Self.failure(error) }
            self.work = nil
        }
    }
}
