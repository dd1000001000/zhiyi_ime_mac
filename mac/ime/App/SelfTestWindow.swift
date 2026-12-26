// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// `--selftest-window`: the AppKit objects of the shell, made and driven without showing anything
// (no window is ordered front, no status item is made): the candidate window's content, its
// recommendation star and its handler owner rule, the indicator panel, the menu bar button's menu,
// clicks and notices. Needs a window server connection (a logged-in session), which `--selftest`
// does not, so it is a separate option.

import AppKit
import Foundation

@MainActor
enum SelfTestWindow {
    static func run() -> Int32 {
        _ = NSApplication.shared
        var failures = 0
        func check(_ condition: Bool, _ what: String) {
            print("selftest-window: \(condition ? "ok  " : "FAIL") \(what)")
            if !condition { failures += 1 }
        }

        let window = PanelCandidateWindow()
        window.configure(style: CandidateStyle(), catalog: ThemeCatalog())
        let items = ["你好", "拟好", "你"].map { CandidateItem(text: $0) }
        let page = CandidatePageInput(items: items, highlighted: 0)
        window.update(CandidateWindowContent(page: page, preedit: PreeditInput(text: "ni'hao", cursor: 6)))
        check(!window.isVisible, "update shows nothing by itself")
        check(window.displayedCandidateCount == 3, "the window reports the candidates it holds")
        window.update(CandidateWindowContent(page: CandidatePageInput(),
                                             preedit: PreeditInput(text: "zz", cursor: 2)))
        check(window.displayedCandidateCount == 0, "a page without candidates holds none")
        check(window.supportsExpandedPanel, "the window draws the expanded panel")
        // The open panel lays out the grid's cells as rows too; the engine is still told the
        // page's own row.
        var horizontal = CandidateStyle()
        horizontal.orientation = .horizontal
        window.configure(style: horizontal, catalog: ThemeCatalog())
        var panel = ExpandedPanelInput()
        panel.allowed = true
        panel.open = true
        panel.columns = 3
        panel.row0Count = 3
        panel.gridOffset = 3
        panel.highlighted = 4
        panel.knownRows = 3
        panel.cells = (items + ["泥", "腻", "尼", "逆"].map { CandidateItem(text: $0) })
        panel.places = (0..<7).map { ExpandedCellPlace(row: $0 / 3, column: $0 % 3) }
        window.update(CandidateWindowContent(page: page, expanded: panel))
        check(CandidatePanel.shared.layout.expandedOpen && window.displayedCandidateCount == 3,
              "with the expanded panel open the window reports the page's row")
        window.configure(style: CandidateStyle(), catalog: ThemeCatalog())

        // A newly recommended word plays its star's animation, unless the system asks for less motion.
        window.update(CandidateWindowContent(page: page))
        check(!CandidatePanel.shared.isSparkling, "no star without a recommendation")
        let recommended = [CandidateItem(text: "你好"), CandidateItem(text: "拟好", recommended: true)]
        window.update(CandidateWindowContent(page: CandidatePageInput(items: recommended, highlighted: 0)))
        check(CandidatePanel.shared.isSparkling == !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              "a recommended candidate starts the star's animation")
        window.update(CandidateWindowContent(page: page))
        check(!CandidatePanel.shared.isSparkling, "a page without it ends the animation")

        // The handler owner rule.
        final class Owner {}
        let first = Owner()
        let second = Owner()
        var picked: [String] = []
        window.setHandlers(owner: first, onCandidateSelected: { picked.append("first:\($0)") },
                           onPageRequested: { _ in picked.append("first:page") },
                           onGlobalCandidateSelected: { picked.append("first:global:\($0)") },
                           onExpandedPanelAction: { picked.append("first:panel:\($0.rawValue)") })
        CandidatePanel.shared.onCandidateSelected?(1)
        check(picked == ["first:1"], "the first owner gets the click")
        window.setHandlers(owner: second, onCandidateSelected: { picked.append("second:\($0)") },
                           onPageRequested: { _ in picked.append("second:page") },
                           onGlobalCandidateSelected: { picked.append("second:global:\($0)") },
                           onExpandedPanelAction: { picked.append("second:panel:\($0.rawValue)") })
        CandidatePanel.shared.onCandidateSelected?(2)
        CandidatePanel.shared.onPageRequested?(.next)
        CandidatePanel.shared.onGlobalCandidateSelected?(12)
        CandidatePanel.shared.onExpandedPanelAction?(.open)
        check(picked == ["first:1", "second:2", "second:page", "second:global:12", "second:panel:1"],
              "a new owner replaces the old one, the expanded panel's handlers too")
        window.clearHandlers(owner: first)
        CandidatePanel.shared.onCandidateSelected?(0)
        check(picked.last == "second:0", "the old owner cannot clear the new owner's handlers")
        window.clearHandlers(owner: second)
        check(CandidatePanel.shared.onCandidateSelected == nil && CandidatePanel.shared.onPageRequested == nil
                  && CandidatePanel.shared.onGlobalCandidateSelected == nil
                  && CandidatePanel.shared.onExpandedPanelAction == nil,
              "the owner clears its own handlers")

        // A caret rectangle the application did not give is replaced by the pointer.
        let pointer = CGPoint(x: 640, y: 480)
        let given = CGRect(x: 10, y: 20, width: 1, height: 18)
        check(CaretFallback.resolved(given, mouse: pointer) == given, "a usable rectangle is kept")
        check(CaretFallback.resolved(.zero, mouse: pointer) == CGRect(x: 640, y: 480, width: 0, height: 0),
              "a zero rectangle becomes the pointer")
        check(CaretFallback.resolved(CGRect(x: CGFloat.nan, y: 0, width: 1, height: 1), mouse: pointer).origin == pointer,
              "a rectangle that is not finite becomes the pointer")
        check(CaretFallback.resolved(CGRect(x: 0, y: 0, width: 1, height: 18), mouse: pointer).size.height == 18,
              "an origin of 0 with a size is a rectangle")

        check(IMKTextClient.isCharacterIndex(0) && IMKTextClient.isCharacterIndex(12), "an index is accepted")
        check(!IMKTextClient.isCharacterIndex(-1) && !IMKTextClient.isCharacterIndex(NSNotFound),
              "NSNotFound and a negative index are not asked of the application")

        let indicator = PanelStatusIndicator()
        indicator.hide()
        check(true, "the indicator panel is made")

        // The system's notifications, posted to a center of our own.
        let center = NotificationCenter()
        var changes: [SystemChange] = []
        let observer = SystemEventObserver(center: center) { changes.append($0) }
        let application = [NSWorkspace.applicationUserInfoKey: NSRunningApplication.current]
        let bundle = NSRunningApplication.current.bundleIdentifier
        for name in SystemEventObserver.names {
            center.post(name: name, object: nil, userInfo: application)
        }
        check(changes == [.applicationActivated(bundleIdentifier: bundle), .applicationGone(bundleIdentifier: bundle),
                          .applicationGone(bundleIdentifier: bundle), .spaceChanged, .screenAway, .screenAway],
              "every notification of the system arrives as its change, at once")
        center.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        check(changes.last == .applicationActivated(bundleIdentifier: nil), "an activation that names no application")
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        check(changes.count == 7, "other notifications are not listened to")
        observer.stop()
        center.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        check(changes.count == 7, "a stopped observer says nothing")

        checkMenuBar(check)
        checkCorrection(check)

        print(failures == 0 ? "selftest-window: PASSED" : "selftest-window: FAILED (\(failures))")
        return failures == 0 ? 0 : 1
    }

    /// The window of 改错, laid out and clicked without being ordered front.
    private static func checkCorrection(_ check: (Bool, String) -> Void) {
        final class Look {
            var options = DisplayOptions(reduceTransparency: true, increaseContrast: false)
            var theme = Theme()
        }
        let look = Look()
        let panel = CorrectionPanel(look: { look.theme }, displayOptions: { look.options }, ordersFront: false)
        var toggled: [Int] = []
        var applied = 0
        var closed = 0
        panel.onToggle = { toggled.append($0) }
        panel.onApply = { applied += 1 }
        panel.onClose = { closed += 1 }
        let labels = CorrectionLabels(apply: "Replace", cancel: "Close", copy: "Copy", skipOne: "Skip one",
                                      skipThis: "Skip", restoreThis: "Restore", select: "Select", space: "Space")
        var content = CorrectionContent()
        content.shownText = "我¹在再家,²他得的书"
        content.runs = [
            CorrectionRun(range: NSRange(location: 0, length: 1), kind: .plain, change: -1),
            CorrectionRun(range: NSRange(location: 1, length: 1), kind: .number, change: 0),
            CorrectionRun(range: NSRange(location: 2, length: 1), kind: .removed, change: 0),
            CorrectionRun(range: NSRange(location: 3, length: 1), kind: .added, change: 0),
            CorrectionRun(range: NSRange(location: 4, length: 2), kind: .plain, change: -1),
            CorrectionRun(range: NSRange(location: 6, length: 1), kind: .numberOff, change: 1),
            CorrectionRun(range: NSRange(location: 7, length: 1), kind: .plain, change: -1),
            CorrectionRun(range: NSRange(location: 8, length: 1), kind: .removed, change: 1),
            CorrectionRun(range: NSRange(location: 9, length: 1), kind: .added, change: 1),
            CorrectionRun(range: NSRange(location: 10, length: 1), kind: .plain, change: -1),
        ]
        content.changesOn = [true, false]
        content.canApply = true
        content.labels = labels
        content.correctedText = "我再家,他得书"
        let area = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1024, height: 768)
        let text = CGRect(x: area.midX.rounded(), y: area.midY.rounded(), width: 100, height: 18)
        panel.open(at: text, windowLevel: 0)
        panel.show(content)
        check(!panel.canTakeFocus, "correction: the window never takes the focus")
        check(panel.frame.maxY == text.minY - CorrectionLayout.textGap && panel.frame.minX == text.minX,
              "correction: it is below its text")
        let view = panel.view
        func middle(_ hit: CorrectionPanelView.Hit) -> CGPoint? {
            view.rect(of: hit).map { CGPoint(x: $0.midX, y: $0.midY) }
        }
        for hit: CorrectionPanelView.Hit in [.change(0), .change(1), .button(.apply), .button(.cancel)] {
            check(middle(hit).flatMap { view.hit(at: $0) } == hit, "correction: \(hit) is found where it is drawn")
        }
        check(view.hit(at: CGPoint(x: 1, y: 1)) == nil, "correction: nothing at the edge")
        let elements = (view.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
        check(elements.contains { $0.accessibilityLabel() == "1: 在 → 再" && $0.accessibilityRole() == .checkBox },
              "correction: a change has its words for a screen reader")
        for element in elements where [.button, .checkBox].contains(element.accessibilityRole()) {
            _ = element.accessibilityPerformPress()
        }
        check(toggled == [0, 1] && applied == 1 && closed == 1, "correction: every control does its own work")

        // Every look draws: light, dark, glass, more contrast.
        content.current = 0
        func picture() -> Data? {
            guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
            view.cacheDisplay(in: view.bounds, to: image)
            return image.tiffRepresentation
        }
        panel.show(content)
        let light = picture()
        look.theme.background = RGBColor(red: 30, green: 30, blue: 30)
        look.theme.text = RGBColor(red: 240, green: 240, blue: 240)
        panel.show(content)
        let dark = picture()
        look.options.increaseContrast = true
        panel.show(content)
        let contrast = picture()
        check(light != nil && dark != nil && light != dark && dark != contrast, "correction: light, dark and high contrast")

        // A long text is scrolled, and the present change is brought into sight.
        let line = String(repeating: "很长的一行字", count: 400)
        let length = line.utf16.count
        content.shownText = line + "¹在再"
        content.runs = [
            CorrectionRun(range: NSRange(location: 0, length: length), kind: .plain, change: -1),
            CorrectionRun(range: NSRange(location: length, length: 1), kind: .number, change: 0),
            CorrectionRun(range: NSRange(location: length + 1, length: 1), kind: .removed, change: 0),
            CorrectionRun(range: NSRange(location: length + 2, length: 1), kind: .added, change: 0),
        ]
        content.changesOn = [true]
        panel.open(at: text, windowLevel: 0)
        panel.show(content)
        check(panel.frame.height <= area.height * CorrectionLayout.maxHeightShare + 1 && area.contains(panel.frame),
              "correction: a long text stays inside the screen")
        check(view.scroll == 0, "correction: another text begins at its top")
        content.revealCurrent = true
        panel.show(content)
        check(view.scroll > 0 && middle(.change(0)).flatMap { view.hit(at: $0) } == .change(0),
              "correction: the present change is scrolled into sight")
        view.scrollText(by: -100_000)
        check(view.scroll == 0, "correction: scrolling ends at the top")
        panel.hide()
        check(!panel.isVisible && view.shown.shownText.isEmpty, "correction: a hidden window keeps no text")

        let lined = SystemMenuBarItem.linedImage("英")
        check(lined.isTemplate && lined.size.width > 0 && lined.accessibilityDescription == "英",
              "menu bar: the character with a line is a template picture")
    }

    /// The parts of the menu bar button that need no status item.
    private static func checkMenuBar(_ check: (Bool, String) -> Void) {
        func event(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags = []) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 0)
        }
        check(SystemMenuBarItem.click(for: event(.leftMouseUp)) == .toggle
                  && SystemMenuBarItem.click(for: nil) == .toggle, "menu bar: a left click toggles")
        check(SystemMenuBarItem.click(for: event(.rightMouseUp)) == .menu
                  && SystemMenuBarItem.click(for: event(.leftMouseUp, .control)) == .menu,
              "menu bar: a right click and a Control click open the menu")

        final class Target: NSObject {
            @objc func choose(_ sender: Any?) {}
        }
        let target = Target()
        let action = #selector(Target.choose(_:))
        let entries = [
            InputMethodMenuEntry(title: "中文", tag: MenuCommand.chinese.rawValue, checked: true, startsGroup: false),
            InputMethodMenuEntry(title: "关于", tag: MenuCommand.about.rawValue, checked: false, startsGroup: true),
        ]
        let menu = SystemMenuBarItem.menu(entries, target: target, action: action, settingsAvailable: true,
                                          chinese: true)
        let lines = menu.items.filter { !$0.isSeparatorItem }
        check(lines.map(\.title) == ["中文", "设置…", "关于"] && lines[0].state == .on,
              "menu bar: the entries with the Settings line and the marks")
        check(lines.allSatisfy { $0.target === target && $0.action == action && $0.isEnabled },
              "menu bar: every line, Settings too, goes to the button")

        // The system's notices, posted to centers of our own.
        let center = NotificationCenter()
        final class Selection { var bundle = "other" }
        let selection = Selection()
        let source = SystemSelectedInputSource(bundleIdentifier: "mine", selected: { selection.bundle },
                                               center: center)
        var notices = 0
        source.changed = { notices += 1 }
        func drain() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
        check(!source.isSelected, "menu bar: another input source is selected")
        selection.bundle = "mine"
        check(source.isSelected, "menu bar: this one is")
        center.post(name: SystemSelectedInputSource.notification, object: nil)
        drain()
        check(notices == 1, "menu bar: the notice of a change arrives")
        source.stop()
        center.post(name: SystemSelectedInputSource.notification, object: nil)
        drain()
        check(notices == 1, "menu bar: none after stop")

        let workspace = NotificationCenter()
        let application = NotificationCenter()
        var changes: [MenuBarScreenChange] = []
        let screen = MenuBarScreenObserver(workspace: workspace, application: application) { changes.append($0) }
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.post(name: name, object: nil)
        }
        application.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        check(changes == [.asleep, .awake, .switchedOut, .switchedIn, .displaysChanged],
              "menu bar: sleep, another user and the displays are heard")
        screen.stop()
        workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        check(changes.count == 5, "menu bar: a stopped observer says nothing")
    }
}
