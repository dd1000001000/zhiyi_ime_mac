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

    static let learningSpecs: [ConfigKeySpec] = [
        .init("learning.chinese_target", .choice(chineseTargets), default: .string(""), from: .defaultsFile),
        .init("learning.english_target", .choice(englishTargets), default: .string(""), from: .defaultsFile),
        .init("learning.digits_type_translation", .bool, default: .bool(false),
              from: .engineCode(structName: nil, member: "digits_type_translation")),
    ]

    /// The offline translator's keys: the Models page.
    static let translatorSpecs: [ConfigKeySpec] = [
        .init("learning.translator", .bool, default: .bool(false), from: .engineCode(structName: nil, member: "mt_enable")),
        .init("learning.translator_device", .choice([""] + translatorDevices), default: .string(""),
              from: .engineCode(structName: nil, member: "mt_device")),
    ]
}

enum LearningKeys {
    static let chineseTarget = ConfigKey("learning.chinese_target")
    static let englishTarget = ConfigKey("learning.english_target")
    static let digits = ConfigKey("learning.digits_type_translation")
    static let translator = ConfigKey("learning.translator")
    static let device = ConfigKey("learning.translator_device")
    static let layout = ConfigKey("style.layout")

    /// The key of the language shown after the candidates of `source` ("zh" or "en").
    static func target(of source: String) -> ConfigKey { source == "en" ? englishTarget : chineseTarget }
}

enum LearningRules {
    /// What choosing a value on the page also changes (handle_learning_command and read_learning
    /// of editor_learning_panel.cc, read_translator of editor_translator.cc). Only a change does:
    /// choosing what is already chosen changes nothing else.
    static func implied(settingKey key: ConfigKey, to value: JSONValue, in document: JSONValue) -> [(ConfigKey, JSONValue)] {
        func current(_ other: ConfigKey) -> JSONValue? {
            document.value(at: other.path) ?? ConfigSchema.spec(for: other)?.defaultValue
        }
        guard current(key) != value else { return [] }
        if key == LearningKeys.chineseTarget || key == LearningKeys.englishTarget {
            // Translations show in the vertical layout only.
            if value != .string("") { return [(LearningKeys.layout, .string("vertical"))] }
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

    /// A patch that chooses a translation language says the layout too, even when the window already
    /// showed the vertical one, so that the file says what the window shows to every reader:
    /// Config::load_user_json ignores the style.layout of a settings file without a "learning"
    /// section. The Mac input method reads a file of this program with one added
    /// (ConfigStore::engine_user_json); Windows, reading a backup of it, and the Mac versions up to
    /// 1.8.0 do not, and there the section this patch adds would bring back a horizontal layout
    /// nobody saw. (Windows writes the whole configuration.)
    static func completing(_ patch: JSONValue, from document: JSONValue) -> JSONValue {
        let chooses = [LearningKeys.chineseTarget, LearningKeys.englishTarget].contains {
            !(patch.value(at: $0.path)?.stringValue ?? "").isEmpty
        }
        guard chooses, let layout = document.value(at: LearningKeys.layout.path) else { return patch }
        return patch.setting(LearningKeys.layout.path, to: layout)
    }
}
