// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the menu bar button (Adapter/MenuBarIndicator.swift) needs of the system and the engine: the
// NSStatusItem with its menu, the Text Input Sources' selection, the screen's notifications and the
// shared switch states through the bridge. No permission is needed for any of it, and there is no
// event monitor or tap. mac/ime/README.md, "Menu bar button".

import AppKit
import Carbon
import Foundation
import ZhiyiBridge

/// The parts of the button that only the running input method has. Only main.swift makes the
/// system's: the self-tests give their own, so that nothing of theirs appears in the menu bar.
struct MenuBarDevices {
    var item: any MenuBarItem
    var source: any SelectedInputSource
    /// The system's Caps Lock now.
    var capsLock: @MainActor () -> Bool

    @MainActor
    static func system(identity: ProductIdentity, chinese: @escaping @MainActor () -> Bool) -> MenuBarDevices {
        MenuBarDevices(item: SystemMenuBarItem(chinese: chinese),
                       source: SystemSelectedInputSource(bundleIdentifier: identity.bundleIdentifier),
                       capsLock: { NSEvent.modifierFlags.contains(.capsLock) })
    }
}

/// The NSStatusItem. Made when it is first shown, then hidden and shown again (so it keeps the
/// place the user gave it), and removed when the process ends.
@MainActor
final class SystemMenuBarItem: NSObject, MenuBarItem {
    /// Under this name the system remembers where the item is in the menu bar.
    static let autosaveName = "ZhiyiInputState"

    var clicked: (@MainActor (MenuBarClick) -> Void)?
    private let chinese: @MainActor () -> Bool
    private var item: NSStatusItem?
    private var openMenu: NSMenu?
    private var chosen: (@MainActor (MenuCommand) -> Void)?

    init(chinese: @escaping @MainActor () -> Bool) {
        self.chinese = chinese
        super.init()
    }

    func show(title: String, lined: Bool, tooltip: String) {
        let item = self.item ?? makeItem()
        if lined {
            item.button?.image = Self.linedImage(title)
            item.button?.imagePosition = .imageOnly
            item.button?.title = ""
        } else {
            item.button?.image = nil
            item.button?.imagePosition = .noImage
            item.button?.title = title
        }
        item.button?.toolTip = tooltip
        item.isVisible = true
    }

    /// `title` with a line beneath, as a template picture: the menu bar draws it in the colour it
    /// gives the other items' text. The place of a plain title: the character is a little smaller.
    static func linedImage(_ title: String) -> NSImage {
        let font = NSFont.menuBarFont(ofSize: 0)
        let plain = NSAttributedString(string: title, attributes: [.font: font])
        let side = max(1, plain.size().width.rounded(.up))
        let line = max(1, (side / 12).rounded())
        let small = NSFont(descriptor: font.fontDescriptor, size: font.pointSize * linedScale) ?? font
        let glyph = NSAttributedString(string: title, attributes: [.font: small, .foregroundColor: NSColor.black])
        let image = NSImage(size: CGSize(width: side, height: side + 2 * line), flipped: false) { bounds in
            // Without .usesLineFragmentOrigin both count from the baseline: the character's ink is put
            // in the middle of the room above the line.
            let box = glyph.boundingRect(with: .zero, options: [.usesDeviceMetrics])
            let middle = (bounds.minY + line + bounds.maxY) / 2
            glyph.draw(with: CGRect(x: bounds.midX - box.midX, y: middle - box.midY, width: 0, height: 0), options: [])
            NSColor.black.setFill()
            CGRect(x: 0, y: 0, width: bounds.width, height: line).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = title
        return image
    }

    private static let linedScale: CGFloat = 0.84

    func hide() {
        openMenu?.cancelTracking()
        item?.isVisible = false
    }

    func remove() {
        openMenu?.cancelTracking()
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
    }

    func popUp(_ entries: [InputMethodMenuEntry], chosen: @escaping @MainActor (MenuCommand) -> Void) {
        guard let item, let button = item.button else { return }
        let menu = Self.menu(entries, target: self, action: #selector(choose(_:)),
                             settingsAvailable: SettingsLauncher.shared.isAvailable(), chinese: chinese())
        self.chosen = chosen
        openMenu = menu
        // The item's own menu only for this click, so that a left click stays a click.
        item.menu = menu
        button.performClick(nil)  // returns when the menu has closed
        item.menu = nil
        openMenu = nil
    }

    /// The input method menu's lines (InputMethodMenu), every one sent to `target`.
    static func menu(_ entries: [InputMethodMenuEntry], target: AnyObject, action: Selector,
                     settingsAvailable: Bool, chinese: Bool) -> NSMenu {
        let menu = InputMethodMenu.make(entries: entries, action: action,
                                        settingsAvailable: settingsAvailable, chinese: chinese)
        for item in menu.items where !item.isSeparatorItem {
            item.target = target
            item.action = action
        }
        return menu
    }

    /// The click of an event the button sent; without one (an accessibility press), a left click.
    static func click(for event: NSEvent?) -> MenuBarClick {
        guard let event else { return .toggle }
        return .of(rightButton: event.type == .rightMouseUp || event.type == .rightMouseDown,
                   controlKey: event.modifierFlags.contains(.control))
    }

    private func makeItem() -> NSStatusItem {
        let made = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        made.autosaveName = Self.autosaveName
        made.button?.target = self
        made.button?.action = #selector(pressed(_:))
        made.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item = made
        return made
    }

    @objc private func pressed(_ sender: Any?) {
        clicked?(Self.click(for: NSApp.currentEvent))
    }

    @objc private func choose(_ sender: NSMenuItem) {
        if let command = MenuCommand(rawValue: sender.tag) { chosen?(command) }
    }
}

/// Whether this input method is the system's selected keyboard input source, and the notice of a
/// change. The query and the center are parameters so that a test can give its own.
@MainActor
final class SystemSelectedInputSource: NSObject, SelectedInputSource {
    static let notification = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)

    var changed: (@MainActor () -> Void)?
    private let bundleIdentifier: String
    private let selected: @MainActor () -> String?
    private let center: NotificationCenter

    init(bundleIdentifier: String,
         selected: @escaping @MainActor () -> String? = SystemSelectedInputSource.selectedBundleIdentifier,
         center: NotificationCenter = DistributedNotificationCenter.default()) {
        self.bundleIdentifier = bundleIdentifier
        self.selected = selected
        self.center = center
        super.init()
        if let distributed = center as? DistributedNotificationCenter {
            // This process is never the active application, whose notices would be held back.
            distributed.addObserver(self, selector: #selector(selectionDidChange(_:)),
                                    name: Self.notification, object: nil,
                                    suspensionBehavior: .deliverImmediately)
        } else {
            center.addObserver(self, selector: #selector(selectionDidChange(_:)),
                               name: Self.notification, object: nil)
        }
    }

    var isSelected: Bool { selected() == bundleIdentifier }

    func stop() {
        center.removeObserver(self)
    }

    /// The bundle of the selected keyboard input source (not of the keyboard layout it types with).
    static func selectedBundleIdentifier() -> String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let value = TISGetInputSourceProperty(source, kTISPropertyBundleID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String
    }

    @objc private nonisolated func selectionDidChange(_ note: Notification) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.changed?() }
        }
    }
}

/// The screen's notifications as `MenuBarScreenChange` values: sleep, fast user switching (the
/// workspace's center) and a change of the displays (the application's).
@MainActor
final class MenuBarScreenObserver {
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []

    init(workspace: NotificationCenter, application: NotificationCenter,
         handler: @escaping @MainActor (MenuBarScreenChange) -> Void) {
        let names: [(NotificationCenter, Notification.Name, MenuBarScreenChange)] = [
            (workspace, NSWorkspace.screensDidSleepNotification, .asleep),
            (workspace, NSWorkspace.screensDidWakeNotification, .awake),
            (workspace, NSWorkspace.sessionDidResignActiveNotification, .switchedOut),
            (workspace, NSWorkspace.sessionDidBecomeActiveNotification, .switchedIn),
            (application, NSApplication.didChangeScreenParametersNotification, .displaysChanged),
        ]
        for (center, name, change) in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { handler(change) }
            }
            tokens.append((center, token))
        }
    }

    func stop() {
        for (center, token) in tokens { center.removeObserver(token) }
        tokens.removeAll()
    }
}

/// The switch states through a session of the button's own (they are the same for every session), and
/// the engine's words for them. With an input state for each application (issue #134) they are asked of
/// `focused`, the session of the input box that has the focus; without one, of the button's own.
@MainActor
final class BridgeMenuBarEngine: MenuBarEngine {
    private let host: ServiceHost
    private let focused: @MainActor () -> BridgeBackedSession?
    private var own: BridgeBackedSession?
    private var session: BridgeBackedSession? { focused() ?? own }

    init(host: ServiceHost, focused: @escaping @MainActor () -> BridgeBackedSession? = { nil }) {
        self.host = host
        self.focused = focused
    }

    var uiLanguageIsChinese: Bool { host.uiLanguageIsChinese }

    func status() -> ImeStatus? { ask { $0.status() } }

    func syncCapsLock(_ on: Bool) -> ImeStatus? { ask { $0.syncCapsLock(on) } }

    func summary() -> String {
        guard let session else { return "" }
        return host.summary(for: session.raw.status().imeStatus)
    }

    func menuEntries() -> [InputMethodMenuEntry] {
        guard let session else { return [] }
        return InputMethodMenu.entries(host.menuItems(for: session.raw.status().imeStatus))
    }

    func end() {
        own?.end()
        own = nil
    }

    private func ask(_ call: (BridgeBackedSession) -> StatusOutput) -> ImeStatus? {
        // A focused session that is gone is made again by its adapter, at the next key.
        if let focused = focused() {
            let answer = call(focused)
            if answer.status == .ok { return answer.imeStatus }
        }
        // Twice: a session of an engine that is gone (a data folder move) is made again.
        for _ in 0..<2 {
            if own == nil { own = host.makeStatusSession() }
            guard let own else { return nil }
            let answer = call(own)
            if answer.status == .ok { return answer.imeStatus }
            end()
        }
        return nil
    }
}
