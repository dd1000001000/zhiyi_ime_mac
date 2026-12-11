// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Keys page's keys and the names of the page keys. The switch keys are SwitchKeys.swift;
// voice.key_mode is the menu beside the voice key (SchemaVoice.swift). See ConfigSchema.swift.

import Foundation

extension ConfigSchema {
    /// The keys that page up / page down may be (engine/src/config.cc, load_page_key); "" is none.
    static let pageUpKeys = ["", "-", ",", "["]
    static let pageDownKeys = ["", "=", ".", "]"]

    static let keysSpecs: [ConfigKeySpec] = [
        .init("shortcuts.page_up", .choice(pageUpKeys), default: .string("-"), from: .defaultsFile),
        .init("shortcuts.page_down", .choice(pageDownKeys), default: .string("="), from: .defaultsFile),
        .init("voice.key_mode", .choice(voiceKeyModes), default: .string("tap"), from: .defaultsFile),
    ]
}

enum PageKeyChoice {
    /// The text key of the name of a page key ("" is none).
    static func titleKey(for key: String) -> String {
        switch key {
        case "-": return "keys.page_minus"
        case ",": return "keys.page_comma"
        case "[": return "keys.page_left_bracket"
        case "=": return "keys.page_equal"
        case ".": return "keys.page_period"
        case "]": return "keys.page_right_bracket"
        default: return "keys.page_none"
        }
    }
}
