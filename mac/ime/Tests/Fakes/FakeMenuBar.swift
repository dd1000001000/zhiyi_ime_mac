// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The menu bar button's world, with nothing of the system: a status item that records what it was
// asked to show, an input source whose selection the test sets, and an engine whose shared states
// the test sets. No test makes a real status item or menu.

import Foundation

@MainActor
final class FakeMenuBarItem: MenuBarItem {
    var clicked: (@MainActor (MenuBarClick) -> Void)?
    private(set) var title: String?
    private(set) var lined = false
    private(set) var tooltip: String?
    private(set) var isShown = false
    private(set) var isRemoved = false
    private(set) var showCount = 0
    private(set) var hideCount = 0
    /// The entries of every menu opened.
    private(set) var menus: [[InputMethodMenuEntry]] = []
    /// What the user picks in the next menu; nil: the menu is closed.
    var pick: MenuCommand?

    func show(title: String, lined: Bool, tooltip: String) {
        self.title = title
        self.lined = lined
        self.tooltip = tooltip
        isShown = true
        showCount += 1
    }

    func hide() {
        isShown = false
        hideCount += 1
    }

    func remove() {
        isShown = false
        isRemoved = true
    }

    func popUp(_ entries: [InputMethodMenuEntry], chosen: @escaping @MainActor (MenuCommand) -> Void) {
        menus.append(entries)
        if let pick { chosen(pick) }
    }
}

@MainActor
final class FakeInputSource: SelectedInputSource {
    var isSelected = true
    var changed: (@MainActor () -> Void)?
    private(set) var isStopped = false

    /// The system selects another source, or this one, and says so.
    func select(_ selected: Bool) {
        isSelected = selected
        changed?()
    }

    func stop() { isStopped = true }
}

@MainActor
final class FakeMenuBarEngine: MenuBarEngine {
    var uiLanguageIsChinese = true
    /// nil: there is no engine.
    var shared: ImeStatus? = ImeStatus()
    private(set) var synced: [Bool] = []
    private(set) var statusReads = 0
    private(set) var endCount = 0
    var entries = [InputMethodMenuEntry(title: "中文", tag: MenuCommand.chinese.rawValue,
                                        checked: true, startsGroup: false)]

    func status() -> ImeStatus? {
        statusReads += 1
        return shared
    }

    func syncCapsLock(_ on: Bool) -> ImeStatus? {
        synced.append(on)
        shared?.capsLock = on
        return shared
    }

    /// Stands for ime_status_summary: it tells the states apart.
    func summary() -> String {
        guard let shared else { return "" }
        return "caps=\(shared.capsLock) chinese=\(shared.chineseMode) full=\(shared.fullShape) "
            + "punct=\(shared.chinesePunct) style=\(shared.pinyinStyle.rawValue)"
    }

    func menuEntries() -> [InputMethodMenuEntry] { entries }

    func end() { endCount += 1 }
}

/// The button over the fakes, sharing the registry of `world`.
@MainActor
final class MenuBarRig {
    let world: World
    let item = FakeMenuBarItem()
    let source = FakeInputSource()
    let engine = FakeMenuBarEngine()
    let timers = FakeTimers()
    var capsLock = false
    private(set) var appCommands: [MenuCommand] = []
    /// The adapters made for choices with no input box, with their sessions.
    private(set) var detached: [Rig] = []
    private(set) var pending: [@MainActor () -> Void] = []
    private(set) var button: MenuBarIndicator!

    init(world: World = World()) {
        self.world = world
        button = MenuBarIndicator(
            item: item, source: source, engine: engine, registry: world.registry,
            makeAdapter: { [unowned self] in
                // A world of its own: the adapter of no input box claims no registry.
                let rig = Rig(label: "D")
                rig.initialStatus = self.engine.shared ?? ImeStatus()
                self.detached.append(rig)
                return rig.adapter
            },
            capsLock: { [unowned self] in self.capsLock },
            appCommand: { [unowned self] in self.appCommands.append($0) },
            timers: timers.factory,
            later: { [unowned self] in self.pending.append($0) })
    }

    /// What was put off until after the key.
    func runPending() {
        let due = pending
        pending = []
        for action in due { action() }
    }

    func tick() { timers.fire(MenuBarIndicator.pollInterval) }

    var isPolling: Bool { !timers.running(MenuBarIndicator.pollInterval).isEmpty }

    /// An input box of the same process, whose adapter tells the button of its changes.
    func inputBox(label: String = "A") -> Rig {
        let rig = Rig(world: world, label: label)
        rig.adapter.imeStatusDidChange = { [unowned self] in self.button.stateMayHaveChanged() }
        return rig
    }
}
