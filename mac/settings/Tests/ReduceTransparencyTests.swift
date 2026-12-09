// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The glassy look falls back to the opaque one while the user has Reduce Transparency on, and
// follows the switch while the window is open (Core/ReduceTransparency.swift). The system's answer
// and its notification are made up here; the views are checked by reading their files.

import Combine
import Foundation

/// What the made-up system answers, and how many times it was asked.
@MainActor
private final class MadeUpSwitch {
    var on: Bool
    var reads = 0
    init(_ on: Bool) { self.on = on }
    func read() -> Bool { reads += 1; return on }
}

@MainActor
func registerReduceTransparencyTests() {
    let name = Notification.Name("test.display-options")

    TestKit.test("reduce transparency: read at start, and again each time the system says it changed") {
        let center = NotificationCenter()
        let system = MadeUpSwitch(false)
        let watcher = ReduceTransparency(read: { system.read() }, center: center, name: name)
        TestKit.expect(!watcher.isReduced, "off at start")
        TestKit.expectEqual(system.reads, 1, "one read at start")

        system.on = true
        TestKit.expect(!watcher.isReduced, "nothing is read before the system says so")
        center.post(name: name, object: nil)
        TestKit.expect(watcher.isReduced, "turned on while the window is open")

        // The notification is for all display options: another one changing leaves the answer as it is.
        center.post(name: name, object: nil)
        TestKit.expect(watcher.isReduced, "still on")

        system.on = false
        center.post(name: name, object: nil)
        TestKit.expect(!watcher.isReduced, "turned off again")

        center.post(name: Notification.Name("test.another"), object: nil)
        system.on = true
        center.post(name: Notification.Name("test.another"), object: nil)
        TestKit.expect(!watcher.isReduced, "another notification is not listened to")
    }

    TestKit.test("reduce transparency: starts reduced when the system already says so, and tells its views once per change") {
        let center = NotificationCenter()
        let system = MadeUpSwitch(true)
        let watcher = ReduceTransparency(read: { system.read() }, center: center, name: name)
        TestKit.expect(watcher.isReduced, "on at start")
        var changes: [Bool] = []
        let token = watcher.objectWillChange.sink { changes.append(watcher.isReduced) }
        center.post(name: name, object: nil)
        TestKit.expectEqual(changes.count, 0, "no change, no publication")
        system.on = false
        center.post(name: name, object: nil)
        TestKit.expectEqual(changes, [true], "one publication, while the value is still the old one")
        TestKit.expect(!watcher.isReduced)
        token.cancel()
    }

    TestKit.test("reduce transparency: a watcher that is gone is not called again") {
        let center = NotificationCenter()
        let system = MadeUpSwitch(false)
        var watcher: ReduceTransparency? = ReduceTransparency(read: { system.read() }, center: center, name: name)
        TestKit.expect(watcher != nil)
        watcher = nil
        center.post(name: name, object: nil)
        TestKit.expectEqual(system.reads, 1, "only the read at start")
    }

    TestKit.test("glass theme: the window, the pages and the detail tile are wired, with no experiment switches") {
        let sources = TestKit.repositoryRoot + "/mac/settings/Sources/App/"
        let theme = readText(sources + "GlassTheme.swift")
        TestKit.expect(theme.contains("accessibilityDisplayShouldReduceTransparency"), "the system's setting")
        TestKit.expect(theme.contains("accessibilityDisplayOptionsDidChangeNotification"), "and its notification")
        TestKit.expect(!theme.contains("ProcessInfo"), "the look does not depend on the environment")
        TestKit.expect(!theme.contains("environment[\""), "no environment switches")
        TestKit.expect(theme.contains("#if compiler(>=6.2)"), "the macOS 26 API only where the SDK has it")
        TestKit.expect(readText(sources + "RootView.swift").contains(".glassWindow()"), "the window")
        TestKit.expect(readText(sources + "RootView.swift").contains("GlassPane {"), "the detail column")
        TestKit.expect(readText(sources + "Components.swift").contains(".glassPage()"), "the pages")
    }
}
