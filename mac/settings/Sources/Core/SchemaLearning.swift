// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Learning page's keys (settings/editor_learning_panel.cc, editor_translator.cc;
// docs/learning-mode.md), the rules by which they move together, and the values its menus offer.
// See ConfigSchema.swift.

import Foundation

extension ConfigSchema {
    /// "" is Off; the others are glossary_targets of the engine.
    static let chineseTargets = [""] + GlossaryCatalog.targets(of: "zh")
    static let englishTargets = [""] + GlossaryCatalog.targets(of: "en")
    /// What the Mac's llama-server runs on (kMetalDevice and kCpuDevice of
    /// engine/include/cxxime/machine_translation.h). Any other value starts nothing; a configuration
    /// from Windows may hold a graphics card's name. "" is only the default: the page never writes it.
    static let translatorDevices = ["metal", "cpu"]

    /// The Learning page's keys: the languages, the number keys, the translator.
    static var learningPageSpecs: [ConfigKeySpec] { learningSpecs + translatorSpecs }

    static let learningSpecs: [ConfigKeySpec] = [
        .init("learning.chinese_target", .choice(chineseTargets), default: .string(""), from: .defaultsFile),
        .init("learning.english_target", .choice(englishTargets), default: .string(""), from: .defaultsFile),
        .init("learning.digits_type_translation", .bool, default: .bool(false),
              from: .engineCode(structName: nil, member: "digits_type_translation")),
    ]

    /// The built-in translator's keys: the Learning page's switch and device (Windows 1.8.2).
    static let translatorSpecs: [ConfigKeySpec] = [
        .init("learning.translator", .bool, default: .bool(false), from: .engineCode(structName: nil, member: "mt_enable")),
        .init("learning.translator_device", .choice([""] + translatorDevices), default: .string(""),
              from: .engineCode(structName: nil, member: "mt_device")),
        // Issue #125 (Windows 1.9.5): the translator for every word, not only those the packs lack.
        .init("learning.translator_only", .bool, default: .bool(false), from: .engineCode(structName: nil, member: "mt_only")),
    ]
}

enum LearningKeys {
    static let chineseTarget = ConfigKey("learning.chinese_target")
    static let englishTarget = ConfigKey("learning.english_target")
    static let digits = ConfigKey("learning.digits_type_translation")
    static let translator = ConfigKey("learning.translator")
    static let device = ConfigKey("learning.translator_device")
    static let translatorOnly = ConfigKey("learning.translator_only")

    /// The key of the language shown after the candidates of `source` ("zh" or "en").
    static func target(of source: String) -> ConfigKey { source == "en" ? englishTarget : chineseTarget }
}

enum LearningRules {
    /// What choosing a value on the page also changes (handle_learning_command and read_learning
    /// of editor_learning_panel.cc, read_translator of editor_translator.cc). Only a change does:
    /// choosing what is already chosen changes nothing else. Since Windows 1.8.2 a language no longer
    /// makes the candidate window vertical: the horizontal one shows translations under the
    /// candidates (learning_page.cc, docs/learning-mode.md).
    static func implied(settingKey key: ConfigKey, to value: JSONValue, in document: JSONValue) -> [(ConfigKey, JSONValue)] {
        func current(_ other: ConfigKey) -> JSONValue? {
            document.value(at: other.path) ?? ConfigSchema.spec(for: other)?.defaultValue
        }
        guard current(key) != value else { return [] }
        if (key == LearningKeys.chineseTarget || key == LearningKeys.englishTarget) && value == .string("") {
            // Neither translated: the number keys have nothing to type.
            let other = key == LearningKeys.chineseTarget ? LearningKeys.englishTarget : LearningKeys.chineseTarget
            if current(other) == .string(""), current(LearningKeys.digits) == .bool(true) {
                return [(LearningKeys.digits, .bool(false))]
            }
        }
        // The input method translates only when a device is named: turning the model on names the
        // graphics processor unless one this Mac knows is chosen already.
        if key == LearningKeys.translator, value == .bool(true),
           !ConfigSchema.translatorDevices.contains(current(LearningKeys.device)?.stringValue ?? "") {
            return [(LearningKeys.device, .string(ConfigSchema.translatorDevices[0]))]
        }
        return []
    }
}
