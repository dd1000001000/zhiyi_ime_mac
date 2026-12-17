// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The pages of the settings window: which exist, in which order (that of the Windows settings
// window's kWebPageIds, settings/settings_pages.h, with About last), what they are called and which
// configuration keys each one edits. The macOS window has the Windows pages and the setup guide
// (SetupGuide.swift), which stands for the pages of the Windows setup, before About.

import Foundation

enum SettingsPage: String, CaseIterable, Sendable {
    case general, skin, fuzzy, keys, dictionary, wordlists, phrases, voice, learning, models, advanced, privacy, update, guide, about
}

struct PageInfo: Sendable {
    let page: SettingsPage
    /// The key of the title in the strings files (nav.*).
    let titleKey: String
    /// An SF Symbol.
    let symbol: String
    /// The configuration keys this page writes. A key belongs to one page.
    let configKeys: [ConfigKey]
    /// Whether the page is in the sidebar.
    let isShown: Bool
}

enum PageRegistry {
    static let all: [PageInfo] = [
        PageInfo(page: .general, titleKey: "nav.general", symbol: "gearshape",
                 configKeys: ConfigSchema.generalSpecs.map(\.key),
                 isShown: true),
        // The candidate box's look: the skins and the built-in light and dark.
        PageInfo(page: .skin, titleKey: "nav.skin", symbol: "paintpalette",
                 configKeys: ConfigSchema.skinSpecs.map(\.key), isShown: true),
        PageInfo(page: .fuzzy, titleKey: "nav.fuzzy", symbol: "waveform",
                 configKeys: ConfigSchema.fuzzySpecs.map(\.key), isShown: true),
        PageInfo(page: .keys, titleKey: "nav.keys", symbol: "keyboard",
                 configKeys: ConfigSchema.keysSpecs.map(\.key), isShown: true),
        PageInfo(page: .dictionary, titleKey: "nav.dictionary", symbol: "books.vertical",
                 configKeys: ConfigSchema.dictionarySpecs.map(\.key), isShown: true),
        // "Word lists" holds the imported lists and "My word list" (the words the user added).
        PageInfo(page: .wordlists, titleKey: "nav.wordlists", symbol: "list.bullet.rectangle",
                 configKeys: [], isShown: true),
        PageInfo(page: .phrases, titleKey: "nav.phrases", symbol: "text.quote",
                 configKeys: ConfigSchema.phrasesSpecs.map(\.key), isShown: true),
        // Voice input's switch, its key, the built-in voice models and the microphone (Windows 1.8.2).
        PageInfo(page: .voice, titleKey: "nav.voice", symbol: "mic",
                 configKeys: ConfigSchema.voicePageSpecs.map(\.key), isShown: true),
        // The translations, the language packs and the built-in translator with its switch.
        PageInfo(page: .learning, titleKey: "nav.learning", symbol: "graduationcap",
                 configKeys: ConfigSchema.learningPageSpecs.map(\.key), isShown: true),
        // Which model serves what, and the plugins.
        PageInfo(page: .models, titleKey: "nav.models", symbol: "cpu",
                 configKeys: ConfigSchema.modelsSpecs.map(\.key), isShown: true),
        PageInfo(page: .advanced, titleKey: "nav.advanced", symbol: "slider.horizontal.3",
                 configKeys: ConfigSchema.advancedSpecs.map(\.key), isShown: true),
        PageInfo(page: .privacy, titleKey: "nav.privacy", symbol: "hand.raised",
                 configKeys: ConfigSchema.privacySpecs.map(\.key), isShown: true),
        PageInfo(page: .update, titleKey: "nav.update", symbol: "arrow.down.circle",
                 configKeys: ConfigSchema.updateSpecs.map(\.key), isShown: true),
        PageInfo(page: .guide, titleKey: "mac.guide.title", symbol: "questionmark.circle", configKeys: [], isShown: true),
        PageInfo(page: .about, titleKey: "nav.about", symbol: "info.circle", configKeys: [], isShown: true),
    ]

    /// The sidebar, top to bottom.
    static var sidebar: [PageInfo] { all.filter(\.isShown) }

    static func info(for page: SettingsPage) -> PageInfo {
        all.first { $0.page == page }!
    }

    /// The page that edits `key`.
    static func page(editing key: ConfigKey) -> SettingsPage? {
        all.first { $0.configKeys.contains(key) }?.page
    }
}

/// Which page the window shows.
@MainActor
final class Router: ObservableObject {
    @Published private(set) var selection: SettingsPage

    init(initial: SettingsPage = .general) {
        selection = PageRegistry.info(for: initial).isShown ? initial : .general
    }

    /// Shows `page`; a page that is not in the sidebar is refused (false).
    @discardableResult
    func select(_ page: SettingsPage) -> Bool {
        guard PageRegistry.info(for: page).isShown else { return false }
        selection = page
        return true
    }

    /// The row a search result asked for, for a moment (App/SearchViews.swift).
    @Published private(set) var target: SearchTarget?
    private var targets = 0
    /// How long the row stays marked.
    static let targetSeconds = 1.8

    /// Shows `page` and, for a moment, its row `anchor` ("": the page itself).
    @discardableResult
    func show(_ page: SettingsPage, anchor: String) -> Bool {
        guard select(page) else { return false }
        targets += 1
        let shown = anchor.isEmpty ? nil : SearchTarget(anchor: anchor, serial: targets)
        target = shown
        if shown != nil {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.targetSeconds))
                if self?.target == shown { self?.target = nil }
            }
        }
        return true
    }

    /// `--page <id>` of the command line, and the same id as the path of a deep link. Unknown and
    /// hidden pages are ignored.
    @discardableResult
    func select(id: String) -> Bool {
        guard let page = SettingsPage(rawValue: id) else { return false }
        return select(page)
    }

    static func initialPage(arguments: [String]) -> SettingsPage {
        guard let flag = arguments.firstIndex(of: "--page"), flag + 1 < arguments.count,
              let page = SettingsPage(rawValue: arguments[flag + 1]), PageRegistry.info(for: page).isShown else {
            return .general
        }
        return page
    }
}
