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

    func choiceBinding(_ key: String) -> Binding<String> {
        Binding(get: { MainActor.assumeIsolated { self.string(key) } },
                set: { newValue in _ = MainActor.assumeIsolated { self.request(key, .string(newValue)) } })
    }

    func intBinding(_ key: String) -> Binding<Int> {
        Binding(get: { MainActor.assumeIsolated { self.int(key) } },
                set: { newValue in _ = MainActor.assumeIsolated { self.request(key, .int(newValue)) } })
    }

    /// One member of a list of strings (the fuzzy pinyin pairs): on adds it, off removes it. The
    /// list keeps the order of the schema, like the engine's own file.
    func memberBinding(_ key: String, member: String) -> Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { self.stringList(key).contains(member) } },
                set: { isOn in _ = MainActor.assumeIsolated { self.setMember(key, member, isOn: isOn) } })
    }

    /// The candidate box's colors over `key` (theme) and theme_follow_system.
    func boxLookBinding(_ key: String) -> Binding<BoxLook> {
        Binding(get: { MainActor.assumeIsolated { self.boxLook } },
                set: { look in _ = MainActor.assumeIsolated { self.isEnabled(key) && self.setBoxLook(look) } })
    }

    /// A row of the Models page, over its plugins.<role> key: what the row shows (a plugin, a
    /// built-in model, "not used"), and what choosing in it does (ModelsController).
    func roleBinding(_ key: String) -> Binding<String> {
        Binding(get: { MainActor.assumeIsolated { ModelRole(pluginKey: ConfigKey(key)).flatMap { self.shownRole?($0) } ?? "" } },
                set: { value in
                    MainActor.assumeIsolated {
                        if let role = ModelRole(pluginKey: ConfigKey(key)), self.isEnabled(key) { self.chooseRole?(role, value) }
                    }
                })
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
