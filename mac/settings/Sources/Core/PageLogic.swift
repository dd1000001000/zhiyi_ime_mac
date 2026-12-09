// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the controls of the pages do, apart from the views so that it is tested: which control is
// greyed out while another key is off, which edit must be confirmed first, the list toggles of the
// fuzzy pinyin pairs, the font size choice, the buttons that are not a configuration value, and
// the save before quitting. The views (App/<Name>Page.swift) only call these; Tests/ViewWiringTests.swift
// checks that each control of a page calls them with its own key.

import Foundation

enum ControlRules {
    /// The key that must be on (or have a value) for the control of `key` to be usable; nil when
    /// the control is always usable. Every key here belongs to the page of the control it guards.
    static func guardKey(of key: ConfigKey) -> ConfigKey? {
        switch key.description {
        case "engine.shuangpin_scheme": return ConfigKey("engine.input_style")
        case "english.correction": return ConfigKey("english.word_mode")
        // editor_general_panel.cc greys the pairs out the same way (EnableWindow(group, fuzzy)).
        case "engine.fuzzy_groups": return ConfigKey("engine.fuzzy_pinyin")
        case "phrases.builtin_date", "phrases.builtin_time", "phrases.builtin_week": return ConfigKey("phrases.enable")
        // editor_general_panel.cc update_enabled_controls: greyed, keeping its mark, while the
        // context recommendation is off.
        case "laya.exact_pinyin_first", "laya.next_words": return ConfigKey("laya.enable")
        // editor_translator.cc show_translator_state: the device only while the model is on.
        case "learning.translator_device": return ConfigKey("learning.translator")
        default: return nil
        }
    }

    /// The controls that do nothing in an app that has no context recommendation model.
    static func needsContextModel(_ key: ConfigKey) -> Bool { key.path.first == "laya" }

    /// The controls of the offline translator, unusable without its program, its model, or while
    /// the model is being fetched, checked or removed (editor_translator.cc).
    static func needsTranslator(_ key: ConfigKey) -> Bool {
        key == LearningKeys.translator || key == LearningKeys.device
    }

    /// The controls of the Voice input page (editor_voice_panel.cc show_voice_state).
    static func isVoiceControl(_ key: ConfigKey) -> Bool {
        [VoiceKeys.enable, VoiceKeys.model, VoiceKeys.language, VoiceKeys.itn].contains(key)
    }

    /// Whether the control of `key` is ever greyed out.
    static func canBeGreyed(_ key: ConfigKey) -> Bool {
        guardKey(of: key) != nil || needsContextModel(key) || needsTranslator(key) || key == LearningKeys.digits
            || isVoiceControl(key)
    }

    /// Whether the control of `key` is usable, `value` being what the window shows for a key.
    static func isEnabled(_ key: ConfigKey, hasContextModel: Bool = true, translatorReady: Bool = true,
                          voice: () -> VoiceGate = { VoiceGate() }, value: (ConfigKey) -> JSONValue) -> Bool {
        if needsContextModel(key) && !hasContextModel { return false }
        if needsTranslator(key) && !translatorReady { return false }
        if isVoiceControl(key) { return isVoiceEnabled(key, voice(), value: value) }
        // While no candidates are translated the number keys have nothing to type (Windows drops
        // the mark when it saves; here it cannot be made).
        if key == LearningKeys.digits {
            return [LearningKeys.chineseTarget, LearningKeys.englishTarget].contains {
                !(value($0).stringValue ?? "").isEmpty
            }
        }
        guard let guarding = guardKey(of: key) else { return true }
        switch guarding.description {
        case "engine.input_style": return value(guarding) == .string("shuangpin")
        default: return value(guarding) == .bool(true)
        }
    }

    private static func isVoiceEnabled(_ key: ConfigKey, _ gate: VoiceGate, value: (ConfigKey) -> JSONValue) -> Bool {
        let selected = VoiceModelKind.named(value(VoiceKeys.model).stringValue)
        switch key {
        case VoiceKeys.enable:
            // Turning it off is always possible; on needs the model, and nothing being done with it.
            return value(key) == .bool(true) || (gate.available && !gate.busy && gate.installed(selected) == true)
        case VoiceKeys.model: return gate.available && !gate.busy
        // Qwen3-ASR writes numbers as it does.
        case VoiceKeys.itn: return gate.available && selected != .qwen
        default: return gate.available
        }
    }

    /// Edits the page asks about before making them: allowing the input log (privacy.input_confirm,
    /// like the Windows page). Turning it off never asks.
    static func needsConfirmation(_ key: ConfigKey, to value: JSONValue) -> Bool {
        key == ConfigKey("privacy.collect_input") && value == .bool(true)
    }
}

extension ConfigModel {
    enum EditResult: Equatable {
        /// Made (or nothing to change).
        case done
        /// Not a value this key may have, or nothing is loaded: nothing changed.
        case refused
        /// Nothing changed: the page must ask first and then call `set`.
        case needsConfirmation
    }

    /// What a control does when the user changes it: `set`, unless the edit must be confirmed first.
    func request(_ dotted: String, _ value: JSONValue) -> EditResult {
        let key = ConfigKey(dotted)
        if ControlRules.needsConfirmation(key, to: value) && self.value(key) != value {
            return ConfigSchema.spec(for: key)?.accepts(value) == true && loadState == .ready ? .needsConfirmation : .refused
        }
        let before = self.value(key)
        guard set(key, value) else { return .refused }
        if before != value { edited?(key) }
        return .done
    }

    /// Whether the control of `dotted` is usable now.
    func isEnabled(_ dotted: String) -> Bool {
        ControlRules.isEnabled(ConfigKey(dotted), hasContextModel: hasContextModel, translatorReady: translatorCheck(),
                               voice: voiceGate) {
            self.value($0)
        }
    }

    /// Whether the input method has the context recommendation model its configuration names.
    var hasContextModel: Bool {
        contextModelCheck(value(ConfigKey("laya.model_dir")).stringValue, value(ConfigKey("laya.onnx")).stringValue)
    }

    /// Adds `member` to the list of `dotted` (isOn) or removes it. The list keeps the order of the
    /// schema's options (the engine's own order, kFuzzyGroupNames), whatever order the user clicks in.
    @discardableResult
    func setMember(_ dotted: String, _ member: String, isOn: Bool) -> Bool {
        let key = ConfigKey(dotted)
        guard case .choiceList(let order)? = ConfigSchema.spec(for: key)?.kind, order.contains(member) else { return false }
        var chosen = Set(stringList(dotted))
        if isOn { chosen.insert(member) } else { chosen.remove(member) }
        return request(dotted, .array(order.filter(chosen.contains).map(JSONValue.string))) == .done
    }

    /// The font size choice the stored point size lights.
    func fontSize(_ dotted: String) -> FontSizeChoice { FontSizeChoice.choice(forPoint: int(dotted)) }

    @discardableResult
    func setFontSize(_ dotted: String, _ choice: FontSizeChoice) -> Bool {
        request(dotted, .int(choice.point)) == .done
    }

    /// A button that is not a configuration value. A failure is reported like a failed save;
    /// true when the backend did it.
    func perform(_ action: SettingsAction) async -> Bool {
        do {
            try await backend.perform(action)
            return true
        } catch {
            report(error)
            return false
        }
    }

    /// Quitting: false when nothing is left to save (quit now); otherwise saves everything, calls
    /// `done` when nothing is unsaved or in flight any more, and returns true (quit later).
    func finishBeforeQuit(then done: @escaping @MainActor () -> Void) -> Bool {
        guard hasUnsavedChanges || isSaving else { return false }
        Task { @MainActor in
            await flush()
            done()
        }
        return true
    }
}

/// Light or dark settings window, following General > Theme as the Windows program's does
/// (settings/editor_theme.cc; apply_ui_theme of editor_general_panel.cc, also after a change made
/// elsewhere): the dark theme makes it dark, any other light, whatever the system's appearance.
enum WindowLook: Equatable, Sendable {
    /// No configuration yet: as the system has it.
    case system, light, dark
}

extension ConfigModel {
    var windowLook: WindowLook {
        if loadState != .ready && document.objectValue?.isEmpty != false { return .system }
        return string("theme") == "moon_dark" ? .dark : .light
    }
}
