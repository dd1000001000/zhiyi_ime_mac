// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Voice input's keys, on the Voice input page (settings/web/pages/voice.js, Windows 1.8.2;
// docs/voice-input.md), and what the switch may do. The voice key itself is a switch key
// (SwitchKeys.swift). voice.device (the Windows graphics card; macOS recognizes on the CPU), voice.max_seconds,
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

    /// The Voice input page's keys: the switch, the built-in model, the recognition settings, how
    /// the voice key is pressed and where the text while speaking is shown.
    static let voicePageSpecs: [ConfigKeySpec] = voiceSpecs + [
        .init("voice.key_mode", .choice(voiceKeyModes), default: .string("tap"), from: .defaultsFile),
        // Issue #117: needs nothing else (with SenseVoice it does nothing).
        .init("voice.text_in_box", .bool, default: .bool(false), from: .defaultsFile),
        // Issue #118: works once the speaker model and the voice sample are there; the switch does not wait.
        .init("voice.own_voice", .bool, default: .bool(false), from: .defaultsFile),
    ]
}

enum VoiceKeys {
    static let enable = ConfigKey("voice.enable")
    static let model = ConfigKey("voice.model")
    static let language = ConfigKey("voice.language")
    static let itn = ConfigKey("voice.itn")
    static let keyMode = ConfigKey("voice.key_mode")
    static let ownVoice = ConfigKey("voice.own_voice")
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

    /// Turning voice input on by its key alone while the choice is the built-in model and that is not
    /// installed, or nothing recognizes (Windows saves voice.enable as false then: read_voice). The
    /// page's switch is ModelsController.setFeature, which also puts a paused plugin back (R3); a
    /// chosen plugin, served or paused, is not refused here. Choosing a model never moves the switch
    /// (R7).
    static func refuses(settingKey key: ConfigKey, to value: JSONValue, in document: JSONValue, gate: () -> VoiceGate) -> Bool {
        guard key == VoiceKeys.enable, value == .bool(true), current(key, document) != value,
              RoleValue.plugin(of: ModelRules.choiceValue(.voice, in: document)) == nil else { return false }
        let gate = gate()
        return !gate.available || gate.installed(.named(current(VoiceKeys.model, document)?.stringValue)) != true
    }
}
