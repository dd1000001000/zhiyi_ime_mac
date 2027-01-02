// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// SwiftUI bindings over the ConfigModel: reading gives the document's value (or the default),
// writing goes through `ConfigModel.request` (Core/PageLogic.swift), which checks the value, asks
// for a confirmation where the page must ask first, and schedules the save. This file needs only
// SwiftUI's Binding, no view: the tests are built with it (Tests/BindingTests.swift).

import SwiftUI

extension ConfigModel {
    /// A switch. When the edit must be confirmed first (allowing the input log), nothing changes
    /// and `confirm` is called: the page shows its question and sets the value when the user agrees.
    /// Without `confirm` such an edit does nothing.
    func boolBinding(_ key: String, confirm: (@MainActor () -> Void)? = nil) -> Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { self.bool(key) } },
                set: { newValue in
                    MainActor.assumeIsolated {
                        if self.request(key, .bool(newValue)) == .needsConfirmation { confirm?() }
                    }
                })
    }

    /// The diagnostic log's switch over its mode (TraceMode).
    func traceBinding(_ key: String) -> Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { TraceMode.isOn(self.string(key)) } },
                set: { isOn in MainActor.assumeIsolated {
                    _ = self.request(key, .string(TraceMode.after(turning: isOn, from: self.string(key))))
                } })
    }

    func choiceBinding(_ key: String) -> Binding<String> {
        Binding(get: { MainActor.assumeIsolated { self.string(key) } },
                set: { newValue in _ = MainActor.assumeIsolated { self.request(key, .string(newValue)) } })
    }

    /// The Chinese input style: a stored style the page does not offer (the retired "initials")
    /// shows as full pinyin, as the engine reads it; nothing is written until the user picks.
    func inputStyleBinding(_ key: String) -> Binding<String> {
        Binding(get: { MainActor.assumeIsolated { InputStyleChoice.shown(self.string(key)) } },
                set: { newValue in _ = MainActor.assumeIsolated { self.request(key, .string(newValue)) } })
    }

    func intBinding(_ key: String) -> Binding<Int> {
        Binding(get: { MainActor.assumeIsolated { self.int(key) } },
                set: { newValue in _ = MainActor.assumeIsolated { self.request(key, .int(newValue)) } })
    }

    /// The Fuzzy page's list of regions and saved presets over `key` (engine.fuzzy_groups): the row
    /// `selection` keeps for the pairs, and choosing one writes its pairs (Core/FuzzyLogic.swift).
    func fuzzyRegionBinding(_ key: String, selection: FuzzySelection) -> Binding<FuzzyChoice> {
        Binding(get: { MainActor.assumeIsolated {
                    selection.shown(groups: self.stringList(key), presets: FuzzyPreset.list(self.value(ConfigKey("engine.fuzzy_presets"))))
                } },
                set: { choice in MainActor.assumeIsolated {
                    guard self.isEnabled(key) else { return }
                    let presets = FuzzyPreset.list(self.value(ConfigKey("engine.fuzzy_presets")))
                    guard let groups = selection.choose(choice, groups: self.stringList(key), presets: presets) else { return }
                    _ = self.request(key, .array(groups.map(JSONValue.string)))
                } })
    }

    /// One member of a list of strings (the fuzzy pinyin pairs): on adds it, off removes it. The
    /// list keeps the order of the schema, like the engine's own file. `changed` follows a change that
    /// was made (the Fuzzy page: a pair checked by hand is "Custom", FuzzySelection.manual).
    func memberBinding(_ key: String, member: String, changed: (@MainActor ([String]) -> Void)? = nil) -> Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { self.stringList(key).contains(member) } },
                set: { isOn in
                    MainActor.assumeIsolated {
                        if self.setMember(key, member, isOn: isOn) { changed?(self.stringList(key)) }
                    }
                })
    }

    /// A row of the Models page, over its plugins.<role> key: what the row shows (a plugin or a
    /// built-in model), and what choosing in it does (ModelsController).
    func roleBinding(_ key: String) -> Binding<String> {
        Binding(get: { MainActor.assumeIsolated { ModelRole(pluginKey: ConfigKey(key)).flatMap { self.shownRole?($0) } ?? "" } },
                set: { value in
                    MainActor.assumeIsolated {
                        if let role = ModelRole(pluginKey: ConfigKey(key)), self.isEnabled(key) { self.chooseRole?(role, value) }
                    }
                })
    }

    /// How much text before the caret a plugin gets, over ModelRole.contextKey: a number of an older file
    /// shows on its step (ModelRules.contextStep), and a step is written.
    func contextBinding(_ key: ConfigKey) -> Binding<Int> {
        Binding(get: { MainActor.assumeIsolated { ModelRules.contextStep(self.int(key.description)) } },
                set: { step in _ = MainActor.assumeIsolated { self.request(key.description, .int(step)) } })
    }

    /// The translation switch of the Learning page or voice input's of the Voice input page: its value
    /// is what the engine does (ModelRules.featureOn), turning it goes through ModelsController
    /// (setFeature), which keeps a chosen plugin paused while it is off.
    /// `key`: learning.translator or voice.enable.
    func featureBinding(_ key: String) -> Binding<Bool> {
        let feature = ControlRules.featureSwitch(ConfigKey(key))
        return Binding(get: { MainActor.assumeIsolated { feature.map { ModelRules.featureOn($0, in: self.document) } ?? false } },
                       set: { isOn in MainActor.assumeIsolated { if let feature { self.switchFeature?(feature, isOn) } } })
    }

    /// "Use no language packs" of the Learning page: off while translation is (`translatesEverything`).
    func translatorOnlyBinding(_ key: String) -> Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { self.translatesEverything } },
                set: { isOn in _ = MainActor.assumeIsolated { self.request(key, .bool(isOn)) } })
    }

    /// The window's own look: what is stored, or "follow the system" for nothing.
    func settingsThemeBinding(_ key: String) -> Binding<SettingsTheme> {
        Binding(get: { MainActor.assumeIsolated { SettingsTheme.stored(self.string(key)) } },
                set: { theme in _ = MainActor.assumeIsolated { self.request(key, .string(theme.rawValue)) } })
    }

    /// The three font sizes over a point size: a stored size lights the nearest choice, a choice
    /// writes its point size.
    func fontSizeBinding(_ key: String) -> Binding<FontSizeChoice> {
        Binding(get: { MainActor.assumeIsolated { self.fontSize(key) } },
                set: { choice in _ = MainActor.assumeIsolated { self.setFontSize(key, choice) } })
    }
}
