// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The setup guide: what the Windows setup does in its pages, here after the installation,
// because a macOS package cannot add an input method for the user. It says how to add it (System
// Settings > Keyboard > Text Input > Edit… > "+"), that logging out may be needed, how to switch to
// it, and asks the one privacy question the Windows setup asks (the two tiers, off unless chosen,
// the second confirmed).
//
// Whether the input source is added and selected is only read, with the Text Input Source calls
// (App/SystemInputSources.swift, a closure here); nothing is ever enabled or selected by this
// program, and the Keyboard pane is opened only by the user's click, through another closure.

import Combine
import Foundation

/// What the system says about the input method's input source.
enum InputSourceState: String, Equatable, Sendable {
    /// Nothing to ask about: this program is not inside an input method.
    case unknown
    /// The system lists no such input source: not registered, or the session has not noticed yet.
    case notListed
    /// Listed, and not added under "Text Input".
    case notEnabled
    /// Added; another input source is the current one.
    case enabled
    /// Added and the current one.
    case selected

    /// The state of the input sources given as enabled and selected: added when any is, current when
    /// any is. With input modes, `of(parts:)` decides which of them count.
    static func of(_ sources: [(enabled: Bool, selected: Bool)]) -> InputSourceState {
        if sources.isEmpty { return .notListed }
        if sources.contains(where: { $0.selected }) { return .selected }
        return sources.contains(where: { $0.enabled }) ? .enabled : .notEnabled
    }

    /// Every source listed for the identifier. With input modes there is the input method itself
    /// (`holdsModes`, which cannot be chosen) and its modes (`selectable`). It is added only when
    /// both are on: a mode that is on by default reads "enabled" before the user has added the input
    /// method. (The query for enabled sources only cannot tell them apart: once a process has asked
    /// for all installed ones, it returns such a mode too.) A system input method also lists
    /// keyboard layouts, which are neither and do not count.
    static func of(parts: [(holdsModes: Bool, selectable: Bool, enabled: Bool, selected: Bool)]) -> InputSourceState {
        if parts.isEmpty { return .notListed }
        let offered = parts.filter(\.selectable)
        if offered.isEmpty || parts.contains(where: { $0.holdsModes && !$0.enabled }) { return .notEnabled }
        return of(offered.map { (enabled: $0.enabled, selected: $0.selected) })
    }

    var isAdded: Bool { self == .enabled || self == .selected }

    var messageKey: String {
        switch self {
        case .unknown: return "mac.guide.state_unknown"
        case .notListed: return "mac.guide.state_not_listed"
        case .notEnabled: return "mac.guide.state_not_enabled"
        case .enabled: return "mac.guide.state_enabled"
        case .selected: return "mac.guide.state_selected"
        }
    }

    /// An SF Symbol.
    var symbol: String {
        switch self {
        case .unknown: return "questionmark.circle"
        case .notListed: return "exclamationmark.triangle"
        case .notEnabled: return "circle"
        case .enabled: return "checkmark.circle"
        case .selected: return "checkmark.circle.fill"
        }
    }
}

/// Whether the guide has been finished (the settings program's own defaults).
@MainActor
protocol GuideMemory: AnyObject {
    var finished: Bool { get set }
}

@MainActor
final class DefaultsGuideMemory: GuideMemory {
    static let key = "guide.finished"
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    var finished: Bool {
        get { defaults.bool(forKey: Self.key) }
        set { defaults.set(newValue, forKey: Self.key) }
    }
}

@MainActor
final class InMemoryGuideMemory: GuideMemory {
    var finished: Bool
    init(finished: Bool = false) { self.finished = finished }
}

/// The input method's name as the system's lists show it, in the interface language
/// (<input method>.app/Contents/Resources/<language>.lproj/InfoPlist.strings, build_app.sh).
enum InputMethodNames {
    static func displayName(bundle: URL, language: String) -> String? {
        let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
        // Traditional Chinese reads zh-Hant.lproj, and zh-Hans.lproj when an older build has none.
        let folders = language == "zh-TW" ? ["zh-Hant.lproj", "zh-Hans.lproj"]
            : language.hasPrefix("zh") ? ["zh-Hans.lproj"] : ["en.lproj"]
        let localized = folders.map {
            contents.appendingPathComponent("Resources", isDirectory: true)
                .appendingPathComponent($0, isDirectory: true).appendingPathComponent("InfoPlist.strings")
        }
        for url in localized + [contents.appendingPathComponent("Info.plist")] {
            if let table = NSDictionary(contentsOf: url), let name = table["CFBundleDisplayName"] as? String, !name.isEmpty {
                return name
            }
        }
        return nil
    }
}

@MainActor
final class GuideController: ObservableObject {
    /// System Settings > Keyboard. The "Edit…" sheet of Text Input has no address of its own.
    nonisolated static let keyboardPane = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!

    @Published private(set) var state: InputSourceState = .unknown
    /// The last click on "Open Keyboard Settings" did not open it.
    @Published private(set) var paneFailed = false

    /// "Start the Input Method" for the privacy question, which needs it running (nil: nothing to start).
    let starter: InputMethodStarter?
    private let query: (@MainActor () -> InputSourceState)?
    private let openPane: @MainActor (URL) -> Bool
    private let nameOf: @MainActor (String) -> String?
    private let memory: any GuideMemory

    /// `query` nil: this program is not inside an input method (a build directory, the fake
    /// backend); the state stays unknown, and the guide is never shown by itself.
    init(query: (@MainActor () -> InputSourceState)? = nil, openPane: @escaping @MainActor (URL) -> Bool = { _ in false },
         name: @escaping @MainActor (String) -> String? = { _ in nil }, memory: any GuideMemory = InMemoryGuideMemory(),
         starter: InputMethodStarter? = nil) {
        self.query = query
        self.openPane = openPane
        self.nameOf = name
        self.memory = memory
        self.starter = starter
    }

    /// Reads the state again. Only reads.
    func refresh() {
        guard let query else { return }
        let now = query()
        if now != state { state = now }
    }

    func openKeyboardSettings() {
        paneFailed = !openPane(Self.keyboardPane)
    }

    /// The name to look for under "+"; `fallback` (app.name) when the bundle has none.
    func inputMethodName(language: String, fallback: String) -> String {
        nameOf(language) ?? fallback
    }

    /// The first run of an installed input method: the guide has not been finished.
    var isFirstRun: Bool { query != nil && !memory.finished }

    func finish() { memory.finished = true }

    /// The page the window opens with: `--guide` (the installer's start) and `--page` say so
    /// themselves; else the guide on the first run.
    func initialPage(arguments: [String]) -> SettingsPage {
        if arguments.contains("--guide") { return .guide }
        let asked = Router.initialPage(arguments: arguments)
        if arguments.contains("--page") { return asked }
        return isFirstRun ? .guide : asked
    }
}
