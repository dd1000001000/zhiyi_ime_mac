// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The 中 / 英 button in the menu bar: the macOS counterpart of the Windows language bar button
// (tsf/src/language_bar.cpp; menu and tooltip shared/include/cxxime/ime_menu.h). Pure: Foundation
// only. The status item, the system's selected input source and the engine are behind the protocols
// below (App/MenuBar.swift has the real ones; tests give their own).
//
// mac/ime/README.md, "Menu bar button".

import CoreGraphics
import Foundation

/// One line of the input method's menus (the Text Input menu and the button's).
struct InputMethodMenuEntry: Equatable {
    var title: String
    /// The MenuCommand raw value (the tag of the NSMenuItem).
    var tag: Int
    var checked: Bool
    var startsGroup: Bool
}

/// How the button was clicked.
enum MenuBarClick: Equatable, Sendable {
    /// Chinese / English.
    case toggle
    /// The state menu.
    case menu

    /// The right button, or Control with the left one, opens the menu.
    static func of(rightButton: Bool, controlKey: Bool) -> MenuBarClick {
        rightButton || controlKey ? .menu : .toggle
    }
}

/// The status item.
@MainActor
protocol MenuBarItem: AnyObject {
    var clicked: (@MainActor (MenuBarClick) -> Void)? { get set }
    /// Puts the item in the menu bar, or changes what it shows. `lined`: the character has a line
    /// beneath it (混输 with one script).
    func show(title: String, lined: Bool, tooltip: String)
    /// Takes it out of the menu bar; an open menu of it closes.
    func hide()
    /// Takes it away for good: the process ends.
    func remove()
    /// Opens `entries` as the item's menu; `chosen` gets the command picked, if any.
    func popUp(_ entries: [InputMethodMenuEntry], chosen: @escaping @MainActor (MenuCommand) -> Void)
}

/// The system's selected keyboard input source, as far as it matters here.
@MainActor
protocol SelectedInputSource: AnyObject {
    /// This input method is the selected one.
    var isSelected: Bool { get }
    /// Called when the system says that the selection changed.
    var changed: (@MainActor () -> Void)? { get set }
    func stop()
}

/// What the button asks of the engine: the switch states shared by every program.
@MainActor
protocol MenuBarEngine: AnyObject {
    var uiLanguageIsChinese: Bool { get }
    /// The states now; nil while there is no engine. Never starts one.
    func status() -> ImeStatus?
    /// The Caps Lock changed without a key the engine saw (SYNC_CAPS_LOCK).
    func syncCapsLock(_ on: Bool) -> ImeStatus?
    /// `ime_status_summary` of the states now.
    func summary() -> String
    /// The engine's menu for the states now.
    func menuEntries() -> [InputMethodMenuEntry]
    /// Lets go of what it holds of the engine. A later call takes it again.
    func end()
}

/// What happened to the screen (sleep, fast user switching, displays).
enum MenuBarScreenChange: Equatable, Sendable {
    case asleep
    case awake
    case switchedOut
    case switchedIn
    case displaysChanged
}

@MainActor
final class MenuBarIndicator {
    /// How often the Caps Lock, the selected input source and the engine are looked at while the
    /// button is shown. Nothing tells of the Caps Lock without a permission for key events.
    static let pollInterval: TimeInterval = 0.25
    /// The title while there is no engine (it did not start; the data folder is being moved).
    static let unavailableTitle = "知"

    private struct Face: Equatable {
        var title: String
        var lined = false
        var tooltip: String
    }

    private let item: MenuBarItem
    private let source: SelectedInputSource
    private let engine: MenuBarEngine
    private let registry: ActiveAdapterRegistry
    /// An adapter of no input box, for a choice made while no input box has the focus.
    private let makeAdapter: @MainActor () -> InputAdapter
    private let capsLock: @MainActor () -> Bool
    /// Settings…, About, Exit.
    private let appCommand: @MainActor (MenuCommand) -> Void
    private let timers: VoiceTimerFactory
    private let later: @MainActor (@escaping @MainActor () -> Void) -> Void

    /// What the item shows; nil while it is not in the menu bar.
    private var face: Face?
    private var needsRedraw = false
    private var poll: VoiceTimer?
    private var isRefreshPending = false
    private var isAsleep = false
    private var isSwitchedOut = false
    private var isStopped = false

    init(item: MenuBarItem, source: SelectedInputSource, engine: MenuBarEngine,
         registry: ActiveAdapterRegistry,
         makeAdapter: @escaping @MainActor () -> InputAdapter,
         capsLock: @escaping @MainActor () -> Bool,
         appCommand: @escaping @MainActor (MenuCommand) -> Void,
         timers: @escaping VoiceTimerFactory = { RunLoopVoiceTimer(interval: $0, action: $1) },
         later: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void = { action in
             DispatchQueue.main.async { MainActor.assumeIsolated { action() } }
         }) {
        self.item = item
        self.source = source
        self.engine = engine
        self.registry = registry
        self.makeAdapter = makeAdapter
        self.capsLock = capsLock
        self.appCommand = appCommand
        self.timers = timers
        self.later = later
        item.clicked = { [weak self] click in self?.click(click) }
        source.changed = { [weak self] in self?.refresh() }
    }

    /// Brings the button up to date: there only while this input method is selected, with the
    /// states the engine has now.
    func refresh() {
        guard !isStopped else { return }
        guard source.isSelected else { return hide() }
        let next = currentFace()
        if next != face || needsRedraw {
            face = next
            needsRedraw = false
            item.show(title: next.title, lined: next.lined, tooltip: next.tooltip)
        }
        if isAsleep || isSwitchedOut {
            stopPoll()
        } else if poll == nil {
            poll = timers(Self.pollInterval) { [weak self] in self?.refresh() }
        }
    }

    /// The states may differ from what is shown (a key, a settings change, the engine started).
    /// May be called from inside a key: the button is brought up to date afterwards, once.
    func stateMayHaveChanged() {
        guard !isStopped, !isRefreshPending else { return }
        isRefreshPending = true
        later { [weak self] in
            self?.isRefreshPending = false
            self?.refresh()
        }
    }

    func screenDidChange(_ change: MenuBarScreenChange) {
        switch change {
        case .asleep: isAsleep = true
        case .awake: isAsleep = false
        case .switchedOut: isSwitchedOut = true
        case .switchedIn: isSwitchedOut = false
        case .displaysChanged: needsRedraw = true  // shown again, even if nothing differs
        }
        refresh()
    }

    func click(_ click: MenuBarClick) {
        guard !isStopped else { return }
        // The item of an input method that is not selected any more does nothing.
        guard source.isSelected else { return hide() }
        switch click {
        case .toggle:
            // The states are read first: the engine must know the Caps Lock.
            if currentStatus() != nil { act { $0.toggleChineseFromMenuBar() } }
        case .menu:
            let entries = currentStatus() != nil ? engine.menuEntries() : entriesWithoutEngine()
            item.popUp(entries) { [weak self] command in self?.choose(command) }
        }
        refresh()
    }

    /// The process ends: the item goes and does not come back.
    func stop() {
        guard !isStopped else { return }
        isStopped = true
        stopPoll()
        source.changed = nil
        source.stop()
        item.clicked = nil
        item.remove()
        engine.end()
        face = nil
    }

    private func choose(_ command: MenuCommand) {
        guard !isStopped else { return }
        switch command {
        case .settings, .about, .exit:
            appCommand(command)
        default:
            act { $0.performMenuBarCommand(command) }
        }
        refresh()
    }

    /// Through the adapter of the input box that has the focus, so that what is typed there is
    /// treated as it must be; with none, through one of its own.
    private func act(_ body: (InputAdapter) -> Void) {
        if let adapter = registry.active {
            body(adapter)
        } else {
            let adapter = makeAdapter()
            body(adapter)
            adapter.close()
        }
    }

    private func hide() {
        stopPoll()
        guard face != nil else { return }
        face = nil
        item.hide()
        engine.end()
    }

    private func stopPoll() {
        poll?.cancel()
        poll = nil
    }

    /// The engine's states, after the engine was told of a Caps Lock it did not see. Not while a
    /// composition is open: IMK gives that input box the key itself, and the engine must meet it
    /// first (what Caps Lock does to the letters typed).
    private func currentStatus() -> ImeStatus? {
        guard let status = engine.status() else { return nil }
        let lock = capsLock()
        guard status.capsLock != lock, registry.active?.isComposing != true else { return status }
        return engine.syncCapsLock(lock) ?? status
    }

    /// The icon as `CLangBarItemButton::GetIcon` picks it (caps, else English, else Traditional
    /// 繁 or Simplified 中: issue #62; in 混输 混, or 英 or 繁 with a line beneath), the tooltip as `GetTooltipString` words it.
    private func currentFace() -> Face {
        let chinese = engine.uiLanguageIsChinese
        let name = chinese ? "知意 - " : "Zhiyi - "
        guard let status = currentStatus() else {
            return Face(title: Self.unavailableTitle,
                        tooltip: name + (chinese ? "引擎未运行" : "the engine is not running"))
        }
        let title = status.capsLock ? "A" : Self.languageTitle(status)
        let lined = !status.capsLock && status.mixedTyping && title != "混"
        return Face(title: title, lined: lined, tooltip: name + engine.summary())
    }

    /// The language as one character: 繁 (Traditional), 中 (Simplified) or 英 (English); in 混输 its
    /// script: 混 (Simplified), 繁 or 英. The same glyphs whatever the interface language, as the
    /// Windows icons.
    static func languageTitle(_ status: ImeStatus) -> String {
        switch status.language {
        case .mixedTyping: return status.mixedEnglish ? "英" : status.traditional ? "繁" : "混"
        case .traditional: return "繁"
        case .english: return "英"
        default: return "中"
        }
    }

    /// The same for the word by the caret, which has no line beneath: "混·英", "混·繁".
    static func stateText(_ status: ImeStatus) -> String {
        let title = languageTitle(status)
        return status.mixedTyping && title != "混" ? "混·" + title : title
    }

    /// Without an engine there are no states to switch: the way to the settings and out. The titles
    /// are ime_menu.h's; the Settings line is added by the menu (App/Menu.swift).
    private func entriesWithoutEngine() -> [InputMethodMenuEntry] {
        let chinese = engine.uiLanguageIsChinese
        return [
            InputMethodMenuEntry(title: chinese ? "关于" : "About", tag: MenuCommand.about.rawValue,
                                 checked: false, startsGroup: false),
            InputMethodMenuEntry(title: chinese ? "退出" : "Exit", tag: MenuCommand.exit.rawValue,
                                 checked: false, startsGroup: true),
        ]
    }
}

/// The candidate window of an adapter of no input box: there is none to show.
@MainActor
final class NoCandidateWindow: CandidateWindow {
    var isVisible: Bool { false }
    var displayedCandidateCount: Int { 0 }
    var supportsExpandedPanel: Bool { false }
    func update(_ content: CandidateWindowContent) {}
    func show(caretRect: CGRect, clientWindowLevel: Int) {}
    func move(toCaretRect caretRect: CGRect) {}
    func hide() {}
    func resetPlacement() {}
    func setHandlers(owner: AnyObject,
                     onCandidateSelected: @escaping @MainActor (Int) -> Void,
                     onPageRequested: @escaping @MainActor (CandidatePageDirection) -> Void,
                     onGlobalCandidateSelected: @escaping @MainActor (Int) -> Void,
                     onExpandedPanelAction: @escaping @MainActor (ExpandedPanelAction) -> Void) {}
    func clearHandlers(owner: AnyObject) {}
}

/// The same for the indicator by the caret.
@MainActor
final class NoStatusIndicator: StatusIndicator {
    func show(_ text: String, caretRect: CGRect, clientWindowLevel: Int) {}
    func hide() {}
}
