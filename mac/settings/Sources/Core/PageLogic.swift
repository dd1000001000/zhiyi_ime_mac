// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the controls of the pages do, apart from the views so that it is tested: which control is
// greyed out while another key is off, which edit must be confirmed first, the list toggles of the
// fuzzy pinyin pairs, the font size choice, the buttons that are not a configuration value, and
// the save before quitting. The views (App/<Name>Page.swift) only call these; Tests/ViewWiringTests.swift
// checks that each control of a page calls them with its own key.

import Foundation

enum ControlRules {
    /// The keys of which one must be on (or have a value) for the control of `key` to be usable;
    /// empty when the control is always usable. Every key here belongs to the page of the control it
    /// guards.
    static func guardKeys(of key: ConfigKey) -> [ConfigKey] {
        // Nothing is open to AI apps while the switch above the methods is off.
        if McpKeys.isMethod(key) { return [McpKeys.enable] }
        switch key.description {
        case "engine.shuangpin_scheme": return [ConfigKey("engine.input_style")]
        case "english.correction": return [ConfigKey("english.word_mode")]
        // editor_general_panel.cc greys the pairs out the same way (EnableWindow(group, fuzzy)).
        case "engine.fuzzy_groups": return [ConfigKey("engine.fuzzy_pinyin")]
        case "phrases.builtin_date", "phrases.builtin_time", "phrases.builtin_week": return [ConfigKey("phrases.enable")]
        // settings_view_model.cc general::enabled (Windows 1.9.1, issue #95): greyed, keeping its
        // value, while neither the word choice nor the sentences are on; where the pick goes only
        // matters with word choice. The three switches themselves have no master and never grey.
        case "laya.exact_pinyin_first": return [ConfigKey("laya.rank"), ConfigKey("laya.compose")]
        case "laya.promote_position": return [ConfigKey("laya.rank")]
        // editor_translator.cc show_translator_state: the device only while the model is on.
        case "learning.translator_device": return [ConfigKey("learning.translator")]
        // Down opens the panel only in the horizontal layout (lists_view_model.cc enabled).
        case "style.expand_on_down": return [ConfigKey("style.layout")]
        default: return []
        }
    }

    /// The controls that do nothing in an app that has no context recommendation model.
    static func needsContextModel(_ key: ConfigKey) -> Bool { key.path.first == "laya" }

    /// A model plugin chosen for one of these scenarios does what the built-in model does for it,
    /// so the control counts in an app without the model (models_util.h plugin_chosen_for). Since
    /// Windows 1.9.1 (issue #95) each switch holds its scenario's plugin too, so the switch still
    /// greys its rows (guardKeys) with a plugin chosen.
    static func servedByPlugin(_ key: ConfigKey, value: (ConfigKey) -> JSONValue) -> Bool {
        let scenarios: [String]
        switch key.description {
        case "laya.rank", "laya.promote_position": scenarios = ["rank"]
        case "laya.compose": scenarios = ["compose"]
        case "laya.exact_pinyin_first": scenarios = ["rank", "compose"]
        case "laya.next_words": scenarios = ["next"]
        // A voice plugin is given the language too, also where nothing built in can recognize.
        case "voice.language": scenarios = ["voice"]
        default: return false
        }
        guard value(ConfigKey("plugins.enable")) == .bool(true) else { return false }
        return scenarios.contains { ModelRules.isPluginID(value(ConfigKey("plugins.\($0)")).stringValue ?? "") }
    }

    /// "Show code" does nothing while aux codes are off, and Windows greys it then
    /// (basic_view_model.cc enabled). Since Windows 1.9.0 the switch and its rows are each pinyin
    /// method's (InputRules.enabled greys them on the panel), so this is no guardKey.
    static func needsAuxCode(_ key: ConfigKey) -> Bool { key.description == "advanced.aux_code_show" }

    /// The controls of the offline translator, unusable without its program, its model, or while
    /// the model is being fetched, checked or removed (editor_translator.cc).
    static func needsTranslator(_ key: ConfigKey) -> Bool { key == LearningKeys.device }

    /// The voice settings of the Models page (editor_voice_panel.cc show_voice_state).
    static func isVoiceControl(_ key: ConfigKey) -> Bool { [VoiceKeys.language, VoiceKeys.itn].contains(key) }

    /// The rows of "Which model to use": they wait while a plugin is confirmed, imported or deleted.
    static func isModelRow(_ key: ConfigKey) -> Bool { ModelRole(pluginKey: key) != nil }

    /// The translation switch of the Learning page and voice input's of the Voice input page: greyed
    /// while off and the choice cannot serve (R3, models_util.h). They write through
    /// ModelsController.setFeature (featureBinding), not their key alone.
    static func featureSwitch(_ key: ConfigKey) -> ModelFeature? {
        key == LearningKeys.translator ? .translate : key == VoiceKeys.enable ? .voice : nil
    }

    /// Whether the control of `key` is ever greyed out.
    static func canBeGreyed(_ key: ConfigKey) -> Bool {
        !guardKeys(of: key).isEmpty || needsContextModel(key) || needsTranslator(key) || key == LearningKeys.digits
            || key == LearningKeys.translatorOnly || isVoiceControl(key) || isModelRow(key) || needsAuxCode(key) || featureSwitch(key) != nil
    }

    /// Whether the control of `key` is usable, `value` being what the window shows for a key.
    static func isEnabled(_ key: ConfigKey, hasContextModel: Bool = true, translatorReady: Bool = true,
                          voice: () -> VoiceGate = { VoiceGate() }, modelsBusy: () -> Bool = { false },
                          switchable: (ModelFeature) -> Bool = { _ in true }, translatorOnly: () -> Bool = { true },
                          value: (ConfigKey) -> JSONValue) -> Bool {
        if isModelRow(key) { return !modelsBusy() }
        if let feature = featureSwitch(key) { return switchable(feature) }
        if key == LearningKeys.translatorOnly { return translatorOnly() }
        if needsAuxCode(key) { return value(ConfigKey("advanced.aux_code")) == .bool(true) }
        if needsContextModel(key) {
            if !hasContextModel && !servedByPlugin(key, value: value) { return false }
        } else if servedByPlugin(key, value: value) {
            return true
        }
        if needsTranslator(key) && !translatorReady { return false }
        if isVoiceControl(key) { return isVoiceEnabled(key, voice(), value: value) }
        // While no candidates are translated the number keys have nothing to type (Windows drops
        // the mark when it saves; here it cannot be made).
        if key == LearningKeys.digits {
            return [LearningKeys.chineseTarget, LearningKeys.englishTarget].contains {
                !(value($0).stringValue ?? "").isEmpty
            }
        }
        let guards = guardKeys(of: key)
        if guards.isEmpty { return true }
        return guards.contains { guarding in
            switch guarding.description {
            case "engine.input_style": return value(guarding) == .string("shuangpin")
            case "style.layout": return value(guarding) == .string("horizontal")
            default: return value(guarding) == .bool(true)
            }
        }
    }

    private static func isVoiceEnabled(_ key: ConfigKey, _ gate: VoiceGate, value: (ConfigKey) -> JSONValue) -> Bool {
        // Qwen3-ASR writes numbers as it does.
        if key == VoiceKeys.itn { return gate.available && VoiceModelKind.named(value(VoiceKeys.model).stringValue) != .qwen }
        return gate.available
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
                               voice: voiceGate, modelsBusy: modelsBusy, switchable: canSwitchOn,
                               translatorOnly: { self.translatesEverything || self.translatorUsable() }) {
            self.value($0)
        }
    }

    /// "Use no language packs" as the page shows it: kept while translation is off, but then it does nothing.
    var translatesEverything: Bool {
        value(LearningKeys.translatorOnly) == .bool(true) && ModelRules.featureOn(.translate, in: document)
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
        // No pair at all is refused (basic_view_model.cc set engine.fuzzy_groups, Windows 1.8.3):
        // fuzzy pinyin is turned off with its own switch.
        if dotted == "engine.fuzzy_groups" && chosen.isEmpty { return false }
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

extension ConfigModel {
    var settingsTheme: SettingsTheme { SettingsTheme.stored(string("ui.settings_theme")) }
}

/// Light or dark settings window, as General > Settings window theme says (ui.settings_theme,
/// settings/settings_theme.h), whatever the candidate box looks like.
enum WindowLook: Equatable, Sendable {
    /// As the system has it.
    case system, light, dark
}

extension ConfigModel {
    var windowLook: WindowLook {
        switch settingsTheme {
        case .system: return .system
        case .light: return .light
        case .dark: return .dark
        }
    }
}
