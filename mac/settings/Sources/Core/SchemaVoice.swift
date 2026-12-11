// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Voice input's keys, on the Models page (settings/editor_voice_panel.cc; docs/voice-input.md), and the rules
// by which they move together. voice.key_mode is a box of the Keys page (SchemaKeys.swift).
// voice.device (the Windows graphics card; macOS recognizes on the CPU), voice.max_seconds,
// voice.auto_stop_ms and voice.min_gpu_memory_mb have no control and are never written. See
// ConfigSchema.swift.

import Foundation

extension ConfigSchema {
    /// cxxime::voice::voice_model_name.
    static let voiceModels = VoiceModelKind.allCases.map(\.rawValue)
    /// In the order of the Windows menu (kLanguages of editor_voice_panel.cc).
    static let voiceLanguages = ["auto", "zh", "en", "yue"]
    static let voiceKeyModes = ["tap", "hold"]

    static let voiceSpecs: [ConfigKeySpec] = [
        .init("voice.enable", .bool, default: .bool(false), from: .defaultsFile),
        .init("voice.model", .choice(voiceModels), default: .string("sensevoice"), from: .defaultsFile),
        .init("voice.language", .choice(voiceLanguages), default: .string("auto"), from: .defaultsFile),
        .init("voice.itn", .bool, default: .bool(true), from: .defaultsFile),
    ]
}

enum VoiceKeys {
    static let enable = ConfigKey("voice.enable")
    static let model = ConfigKey("voice.model")
    static let language = ConfigKey("voice.language")
    static let itn = ConfigKey("voice.itn")
    static let keyMode = ConfigKey("voice.key_mode")
}

extension VoiceModelKind {
    /// The model voice.model names (cxxime::voice::parse_voice_model: anything but the Qwen name is
    /// SenseVoice).
    static func named(_ value: String?) -> VoiceModelKind { value == qwen.rawValue ? .qwen : .senseVoice }
}

/// What the voice input settings depend on besides the configuration (VoiceController gives it to
/// the model). The default greys and refuses nothing.
struct VoiceGate {
    /// The input method has the recognition program and its runtime.
    var available = true
    /// Whether the model is installed; nil: not known (the data folder was not read).
    var installed: (VoiceModelKind) -> Bool? = { _ in true }
}

enum VoiceRules {
    private static func current(_ key: ConfigKey, _ document: JSONValue) -> JSONValue? {
        document.value(at: key.path) ?? ConfigSchema.spec(for: key)?.defaultValue
    }

    /// Turning voice input on without an installed model, or without a program that recognizes.
    /// (Windows saves voice.enable as false then: read_voice.)
    static func refuses(settingKey key: ConfigKey, to value: JSONValue, in document: JSONValue, gate: () -> VoiceGate) -> Bool {
        guard key == VoiceKeys.enable, value == .bool(true), current(key, document) != value,
              ModelRules.plugin(.voice, in: document) == nil else { return false }
        let gate = gate()
        return !gate.available || gate.installed(.named(current(VoiceKeys.model, document)?.stringValue)) != true
    }

    /// Choosing a model that is not installed turns voice input off, as the Windows page does.
    static func implied(settingKey key: ConfigKey, to value: JSONValue, in document: JSONValue,
                        gate: () -> VoiceGate) -> [(ConfigKey, JSONValue)] {
        guard key == VoiceKeys.model, current(key, document) != value, current(VoiceKeys.enable, document) == .bool(true),
              // A voice plugin recognizes, whatever built-in model is named.
              ModelRules.plugin(.voice, in: document) == nil,
              gate().installed(.named(value.stringValue)) == false else { return [] }
        return [(VoiceKeys.enable, .bool(false))]
    }
}
