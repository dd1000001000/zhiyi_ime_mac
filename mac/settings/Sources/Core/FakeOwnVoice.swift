// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The voice sample of the fake backend, as mac/voice/voice_sample_mac.cc answers: a recording grows by a
// second with each question. The microphone is not touched.

import Foundation

struct FakeOwnVoiceStore: Sendable {
    var status = OwnVoiceStatus(detector: true)
    /// The error a stopped recording ends with ("": saved).
    var failure = ""
    /// The error `record` answers at once.
    var refusesRecord = ""
    /// A recording ends by itself after so many seconds.
    var longest = 15
    /// "not_deleted" for a deletion.
    var keepsFile = false
    var asked: [String] = []

    private mutating func end() {
        status.state = failure.isEmpty ? .saved : .failed
        status.error = failure
        if failure.isEmpty { status.sample = true }
    }

    mutating func answer(_ operation: String) -> JSONValue {
        asked.append(operation)
        let recording = status.state == .recording
        switch operation {
        case "status":
            if recording {
                status.seconds += 1
                status.level = status.seconds % 2 == 0 ? 0.3 : 0.7
                if status.seconds >= longest { end() }
            }
        case "record":
            if recording { return Self.refused("busy") }
            status.seconds = 0
            status.level = 0
            status.error = refusesRecord
            status.state = refusesRecord.isEmpty ? .recording : .failed
        case "stop":
            if recording { end() }
        case "cancel":
            if recording { status.state = .cancelled }
        case "delete":
            if recording { return Self.refused("busy") }
            if keepsFile { return Self.refused("not_deleted") }
            status.sample = false
            status.state = .none
        default:
            return Self.refused("invalid")
        }
        return .object(["ok": .bool(true), "model": .bool(status.model), "model_version": .int(status.model ? 1 : 0),
                        "sample": .bool(status.sample), "detector": .bool(status.detector), "permission": .string("granted"),
                        "state": .string(status.state.rawValue), "error": .string(status.error), "level": .double(status.level),
                        "seconds": .int(status.seconds), "left": .int(max(longest - status.seconds, 0))])
    }

    static func refused(_ code: String) -> JSONValue { .object(["ok": .bool(false), "error": .string(code)]) }
}

extension FakeBackend {
    func ownVoiceAnswer(_ request: JSONValue) -> JSONValue {
        ownVoiceStore.answer(request.value(at: ["op"])?.stringValue ?? "")
    }
    func changeOwnVoice(_ change: @Sendable (inout FakeOwnVoiceStore) -> Void) { change(&ownVoiceStore) }
}
