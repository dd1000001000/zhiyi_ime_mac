// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Privacy page's keys, and the rules by which they move together. See ConfigSchema.swift.

import Foundation

extension ConfigSchema {
    static let privacySpecs: [ConfigKeySpec] = [
        .init("privacy.experience_program", .bool, default: .bool(false), from: .defaultsFile),
        .init("privacy.collect_input", .bool, default: .bool(false), from: .defaultsFile),
        // Issue #78: the Profile page's counts. keep_days, flush_seconds and latency_bounds_ms have
        // no control, on Windows either.
        .init("profile.enabled", .bool, default: .bool(true), from: .defaultsFile),
        // The diagnostic log (Windows 1.9.3). The page has a switch for it (TraceMode).
        .init("diagnostics.trace_mode", .choice(TraceMode.all), default: .string(TraceMode.off), from: .defaultsFile),
    ]
}

/// diagnostics.trace_mode as the page's switch (basic_view_model.cc of Windows 1.9.3): off is "off", on
/// any other mode. Turned on it is "normal"; a mode written in the file stays while it is on.
enum TraceMode {
    static let off = "off"
    /// The names of shared/src/diagnostics_config.cc.
    static let all = [off, "error", "normal", "verbose"]

    static func isOn(_ mode: String) -> Bool { mode != off }
    static func after(turning on: Bool, from mode: String) -> String { on ? (isOn(mode) ? mode : "normal") : off }
}

/// Keys that move together. The engine drops `privacy.collect_input` while the improvement
/// program is off (engine/src/config.cc), and the confirmation text of the Windows page says
/// that allowing the input log also joins the program; the patch says both explicitly so the file
/// and the page agree.
enum ConfigRules {
    static func implied(settingKey key: ConfigKey, to value: JSONValue,
                        in document: JSONValue) -> [(ConfigKey, JSONValue)] {
        func isOn(_ other: ConfigKey) -> Bool {
            (document.value(at: other.path) ?? ConfigSchema.spec(for: other)?.defaultValue) == .bool(true)
        }
        let program = ConfigKey("privacy.experience_program")
        let collect = ConfigKey("privacy.collect_input")
        if key == program, value == .bool(false), isOn(collect) { return [(collect, .bool(false))] }
        if key == collect, value == .bool(true), !isOn(program) { return [(program, .bool(true))] }
        return LearningRules.implied(settingKey: key, to: value, in: document)
    }
}
