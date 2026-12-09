// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The strings the window shows now, and the language they are in. Changes when the user picks
// another interface language (ui.language), and views redraw because it is observable.

import Combine
import Foundation

@MainActor
final class Localizer: ObservableObject {
    @Published private(set) var strings: UIStrings
    @Published private(set) var languages: [UILanguage]
    let directory: URL
    private let systemLanguages: [String]
    private var following: AnyCancellable?

    init(directory: URL, setting: String = UIStrings.autoLanguage, systemLanguages: [String] = Locale.preferredLanguages) {
        self.directory = directory
        self.systemLanguages = systemLanguages
        let available = UIStrings.availableLanguages(in: directory)
        languages = available
        let code = UIStrings.resolveLanguage(setting: setting, available: available, systemLanguages: systemLanguages)
        strings = UIStrings.load(language: code, from: directory)
    }

    /// Follows the value of ui.language.
    func update(setting: String) {
        let code = UIStrings.resolveLanguage(setting: setting, available: languages, systemLanguages: systemLanguages)
        if code != strings.language { strings = UIStrings.load(language: code, from: directory) }
    }

    /// Follows the ui.language of `model`'s document from now on, however the document changes:
    /// loaded, edited, changed elsewhere, or arriving by itself when the input method starts after
    /// the window opened (ConfigModel.receive). The window's one way of following the setting.
    func follow(_ model: ConfigModel) {
        let key = ConfigKey("ui.language")
        let fallback = ConfigSchema.spec(for: key)?.defaultValue
        // @Published hands the new value over before the property changes, on the main actor
        // (the model is main-actor isolated): read it from the value, not from the model.
        following = model.$document.sink { [weak self] document in
            let setting = (document.value(at: key.path) ?? fallback)?.stringValue ?? UIStrings.autoLanguage
            MainActor.assumeIsolated { self?.update(setting: setting) }
        }
    }

    func tr(_ key: String) -> String { strings(key) }

    func format(_ key: String, _ args: [String] = [], named: [String: String] = [:]) -> String {
        strings.format(key, args, named: named)
    }
}
