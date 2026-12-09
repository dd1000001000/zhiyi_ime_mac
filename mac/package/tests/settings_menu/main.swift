// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Tests of the Settings item of the input method's menu and of the launcher of the nested settings
// program (mac/ime/App/Menu.swift). Built by run.sh together with every file of mac/ime/App except
// main.swift, so the code under test is the code of the app. Nothing is launched: the launcher's
// workspace is a fake, and the real adapter (SystemSettingsWorkspace) is given recording closures
// in place of NSWorkspace.openApplication, NSRunningApplication and yieldActivation (its default
// closures, the system calls themselves, are the one part not run here). Folders are made under
// $TMPDIR and removed.
//
//   settings-menu-tests [--app <built input method .app>]
//
// With --app, the real bundle is checked as well: the launcher finds the nested app build_app.sh
// placed, and the menu built from the engine's own list (started from the bundle's data, with the
// user folder under $TMPDIR) has the Settings line where the engine would put it.

import AppKit
import Foundation
import ZhiyiBridge

@MainActor
final class Checks {
    private(set) var failures = 0
    private(set) var count = 0

    func check(_ condition: Bool, _ what: String, _ detail: @autoclosure () -> String = "") {
        count += 1
        if condition {
            print("ok   \(what)")
        } else {
            failures += 1
            let text = detail()
            print("FAIL \(what)\(text.isEmpty ? "" : ": \(text)")")
        }
    }
}

// MARK: - Fakes

@MainActor
final class FakeRunning: SettingsRunningApplication {
    let bundleURL: URL?
    var fronted = 0
    /// Called by bringToFront (the workspace records it among its events).
    var onFront: (() -> Void)?
    init(bundleURL: URL?) { self.bundleURL = bundleURL }
    func bringToFront() { fronted += 1; onFront?() }
}

@MainActor
final class FakeWorkspace: SettingsWorkspace {
    var running: [String: [FakeRunning]] = [:] {
        didSet {
            for (_, list) in running { for app in list { app.onFront = { [unowned self] in events.append("front") } } }
        }
    }
    var queried: [String] = []
    var yielded: [String] = []
    var opened: [NestedSettingsApp] = []
    /// What the launcher asked, in order: "running", "yield", "front" (a running instance), "open".
    var events: [String] = []
    var answer: String?

    func runningApplications(bundleIdentifier: String) -> [any SettingsRunningApplication] {
        queried.append(bundleIdentifier)
        events.append("running")
        return running[bundleIdentifier] ?? []
    }

    func yieldActivation(toBundleIdentifier bundleIdentifier: String) {
        yielded.append(bundleIdentifier)
        events.append("yield")
    }

    func openApplication(_ app: NestedSettingsApp, completion: @escaping @MainActor (String?) -> Void) {
        opened.append(app)
        events.append("open")
        completion(answer)
    }
}

/// A running application for SystemSettingsWorkspace (instead of NSRunningApplication).
final class FakeActivatable: SettingsActivatable {
    let bundleURL: URL?
    var unhidden = 0
    var activated = 0
    /// "unhide" and "activate", for the recorder's list of events.
    var onEvent: ((String) -> Void)?
    init(bundleURL: URL?) { self.bundleURL = bundleURL }
    func unhide() -> Bool { unhidden += 1; onEvent?("unhide"); return true }
    func activate(options: NSApplication.ActivationOptions) -> Bool { activated += 1; onEvent?("activate"); return true }
}

/// What SystemSettingsWorkspace asked of the system (its three calls are given these closures).
@MainActor
final class SystemRecorder {
    var events: [String] = []
    var opened: [(url: URL, configuration: NSWorkspace.OpenConfiguration)] = []
    var pending: [@Sendable ((any Error)?) -> Void] = []
    var running: [FakeActivatable] = [] {
        didSet { for app in running { app.onEvent = { [unowned self] event in events.append(event) } } }
    }

    func workspace() -> SystemSettingsWorkspace {
        SystemSettingsWorkspace(
            running: { [unowned self] identifier in
                events.append("running \(identifier)")
                return running
            },
            yieldActivation: { [unowned self] identifier in events.append("yield \(identifier)") },
            open: { [unowned self] url, configuration, done in
                events.append("open")
                opened.append((url, configuration))
                pending.append(done)
            })
    }
}

struct FakeLaunchServicesError: Error, CustomStringConvertible {
    var description: String { "fake LaunchServices error" }
}

/// Runs the main run loop (the main queue) until `done` or 20 s.
@MainActor
func runMainLoop(until done: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(20)
    while !done() && Date() < deadline {
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
    }
    return done()
}

@MainActor
final class LogRecorder {
    var lines: [String] = []
    func attach(_ launcher: SettingsLauncher) {
        launcher.report = { [weak self] message, detail in
            self?.lines.append("\(message)|\(detail ?? "")")
        }
    }
}

// MARK: - Fake bundles

let outerID = "org.example.inputmethod.test"
let settingsID = outerID + ".settings"
let files = FileManager.default
// $TMPDIR first: FileManager's temporary directory is the per-user folder under /var/folders even
// when TMPDIR names another one.
let temporaryBase = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    ?? files.temporaryDirectory
let scratch = temporaryBase.appendingPathComponent("settings-menu-\(getpid())", isDirectory: true)

@MainActor
func write(_ text: String, to url: URL, executable: Bool = false) {
    try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? Data(text.utf8).write(to: url)
    if executable { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
}

@MainActor
func plist(_ values: [String: String]) -> String {
    let body = values.sorted { $0.key < $1.key }.map { "<key>\($0.key)</key><string>\($0.value)</string>" }.joined()
    return """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0"><dict>\(body)</dict></plist>
    """
}

/// An app folder at `url` (a fake: a shell script as executable).
@MainActor
func makeApp(at url: URL, identifier: String, executable: String = "ZhiyiSettings", packageType: String = "APPL",
             executableMode: Bool = true, writeExecutable: Bool = true) {
    write(plist(["CFBundleIdentifier": identifier, "CFBundleExecutable": executable,
                 "CFBundlePackageType": packageType]),
          to: url.appendingPathComponent("Contents/Info.plist"))
    if writeExecutable {
        write("#!/bin/sh\nexit 0\n", to: url.appendingPathComponent("Contents/MacOS/\(executable)"),
              executable: executableMode)
    }
}

var bundleNumber = 0
/// A new input method bundle folder; `nested` says what to put at Contents/Helpers/ZhiyiSettings.app.
@MainActor
func makeOuter(_ nested: (URL) -> Void = { _ in }) -> URL {
    bundleNumber += 1
    let outer = scratch.appendingPathComponent("b\(bundleNumber)/Outer.app", isDirectory: true)
    try? files.createDirectory(at: outer.appendingPathComponent("Contents/Helpers"), withIntermediateDirectories: true)
    write(plist(["CFBundleIdentifier": outerID]), to: outer.appendingPathComponent("Contents/Info.plist"))
    nested(outer.appendingPathComponent(SettingsAppLocation.relativePath, isDirectory: true))
    return outer
}

@MainActor
func problem(_ result: Result<NestedSettingsApp, SettingsAppProblem>) -> SettingsAppProblem? {
    if case .failure(let problem) = result { return problem }
    return nil
}

// MARK: - Tests

@MainActor
func testLocate(_ t: Checks) {
    let good = makeOuter { makeApp(at: $0, identifier: settingsID) }
    let found = NestedSettingsApp.locate(inBundleAt: good, bundleIdentifier: outerID)
    if case .success(let app) = found {
        let root = good.resolvingSymlinksInPath().path
        t.check(app.url.path == root + "/Contents/Helpers/ZhiyiSettings.app", "locate: the nested app's URL", app.url.path)
        t.check(app.bundleIdentifier == settingsID, "locate: the identifier is the input method's plus .settings")
    } else {
        t.check(false, "locate: a good nested app is found", "\(found)")
    }

    t.check(problem(NestedSettingsApp.locate(inBundleAt: makeOuter(), bundleIdentifier: outerID)) == .missing,
            "locate: nothing there is missing")
    t.check(problem(NestedSettingsApp.locate(inBundleAt: good, bundleIdentifier: nil)) == .missing,
            "locate: a process without a bundle identifier finds nothing")
    let fileThere = makeOuter { write("x", to: $0) }
    t.check(problem(NestedSettingsApp.locate(inBundleAt: fileThere, bundleIdentifier: outerID)) == .missing,
            "locate: a plain file at the path is missing")

    // Symbolic links out of the bundle: the app itself, and the Helpers folder.
    let elsewhere = scratch.appendingPathComponent("elsewhere/ZhiyiSettings.app", isDirectory: true)
    makeApp(at: elsewhere, identifier: settingsID)
    let linkedApp = makeOuter { try? files.createSymbolicLink(at: $0, withDestinationURL: elsewhere) }
    t.check(problem(NestedSettingsApp.locate(inBundleAt: linkedApp, bundleIdentifier: outerID)) == .outsideBundle,
            "locate: a symbolic link to an app outside the bundle is refused")
    let linkedHelpers = makeOuter { _ in }
    let helpers = linkedHelpers.appendingPathComponent("Contents/Helpers")
    try? files.removeItem(at: helpers)
    try? files.createSymbolicLink(at: helpers, withDestinationURL: elsewhere.deletingLastPathComponent())
    t.check(problem(NestedSettingsApp.locate(inBundleAt: linkedHelpers, bundleIdentifier: outerID)) == .outsideBundle,
            "locate: a Helpers folder that is a symbolic link out of the bundle is refused")
    // A sibling folder whose name starts like the bundle's ("Outer.app2") is outside as well.
    let sibling = makeOuter { _ in }
    let siblingApp = URL(fileURLWithPath: sibling.path + "2/ZhiyiSettings.app", isDirectory: true)
    makeApp(at: siblingApp, identifier: settingsID)
    let siblingLink = sibling.appendingPathComponent(SettingsAppLocation.relativePath)
    try? files.createSymbolicLink(at: siblingLink, withDestinationURL: siblingApp)
    t.check(problem(NestedSettingsApp.locate(inBundleAt: sibling, bundleIdentifier: outerID)) == .outsideBundle,
            "locate: a link to a sibling folder with the bundle's name as prefix is refused")

    // A symbolic link that stays inside the bundle is followed; the URL is the resolved one (the
    // folder that was checked is the folder that is opened).
    let inner = makeOuter { link in
        let real = link.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Real.app", isDirectory: true)
        makeApp(at: real, identifier: settingsID)
        try? files.createSymbolicLink(at: link, withDestinationURL: real)
    }
    if case .success(let app) = NestedSettingsApp.locate(inBundleAt: inner, bundleIdentifier: outerID) {
        t.check(app.url.path == inner.resolvingSymlinksInPath().path + "/Contents/Resources/Real.app",
                "locate: a link inside the bundle gives the resolved URL", app.url.path)
    } else {
        t.check(false, "locate: a link that stays inside the bundle is accepted")
    }

    t.check(problem(NestedSettingsApp.locate(inBundleAt: makeOuter { makeApp(at: $0, identifier: "org.example.other") },
                                             bundleIdentifier: outerID)) == .wrongIdentifier,
            "locate: another app's identifier is refused")
    t.check(problem(NestedSettingsApp.locate(inBundleAt: makeOuter { makeApp(at: $0, identifier: outerID) },
                                             bundleIdentifier: outerID)) == .wrongIdentifier,
            "locate: the input method's own identifier is refused")
    // Exactly <input method>.settings: no suffix, prefix or case-blind match.
    for (identifier, what) in [
        ("org.example.inputmethod.other.settings", "another input method's settings program (same suffix)"),
        (outerID + "dev.settings", "<input method>dev.settings (the input method's identifier as a prefix)"),
        ("evil." + settingsID, "x.<input method>.settings (the expected identifier as a suffix)"),
        (settingsID + ".helper", "<input method>.settings.helper (the expected identifier as a prefix)"),
        (settingsID.uppercased(), "the expected identifier in capitals"),
        (settingsID + " ", "the expected identifier with a space after it"),
    ] {
        let found = NestedSettingsApp.locate(inBundleAt: makeOuter { makeApp(at: $0, identifier: identifier) },
                                             bundleIdentifier: outerID)
        t.check(problem(found) == .wrongIdentifier, "locate: \(what) is refused as wrongIdentifier", "\(found)")
    }

    // The bundle reached through a symbolic link (a folder of links, /tmp -> /private/tmp): its root
    // is resolved too, so the nested app is inside it and found, at the resolved URL.
    let linkedRoot = scratch.appendingPathComponent("linked-root-\(bundleNumber)", isDirectory: true)
    try? files.createSymbolicLink(at: linkedRoot, withDestinationURL: good.deletingLastPathComponent())
    let throughLink = linkedRoot.appendingPathComponent(good.lastPathComponent, isDirectory: true)
    let viaLink = NestedSettingsApp.locate(inBundleAt: throughLink, bundleIdentifier: outerID)
    if case .success(let app) = viaLink {
        t.check(app.url.path == good.resolvingSymlinksInPath().path + "/" + SettingsAppLocation.relativePath,
                "locate: a bundle reached through a symbolic link gives the resolved URL", app.url.path)
    } else {
        t.check(false, "locate: a bundle reached through a symbolic link is found (its root is resolved too)", "\(viaLink)")
    }
    let launcherViaLink = SettingsLauncher(bundleURL: throughLink, bundleIdentifier: outerID, workspace: FakeWorkspace())
    launcherViaLink.report = { _, _ in }
    t.check(launcherViaLink.isAvailable(), "locate: ... and the Settings item is enabled for it")
    t.check(problem(NestedSettingsApp.locate(inBundleAt: makeOuter { makeApp(at: $0, identifier: settingsID, packageType: "BNDL") },
                                             bundleIdentifier: outerID)) == .notAnApp,
            "locate: a bundle that is not an application is refused")
    t.check(problem(NestedSettingsApp.locate(inBundleAt: makeOuter { makeApp(at: $0, identifier: settingsID, writeExecutable: false) },
                                             bundleIdentifier: outerID)) == .notAnApp,
            "locate: an app without its executable is refused")
    t.check(problem(NestedSettingsApp.locate(inBundleAt: makeOuter { makeApp(at: $0, identifier: settingsID, executableMode: false) },
                                             bundleIdentifier: outerID)) == .notAnApp,
            "locate: an executable without the x bit is refused")
    t.check(problem(NestedSettingsApp.locate(inBundleAt: makeOuter { makeApp(at: $0, identifier: settingsID, executable: "../../x") },
                                             bundleIdentifier: outerID)) == .notAnApp,
            "locate: an executable name with a slash is refused")
    let folderBinary = makeOuter { makeApp(at: $0, identifier: settingsID, writeExecutable: false) }
    try? files.createDirectory(at: folderBinary.appendingPathComponent(SettingsAppLocation.relativePath + "/Contents/MacOS/ZhiyiSettings"),
                               withIntermediateDirectories: true)
    t.check(problem(NestedSettingsApp.locate(inBundleAt: folderBinary, bundleIdentifier: outerID)) == .notAnApp,
            "locate: a folder named like the executable is refused")
    t.check(problem(NestedSettingsApp.locate(inBundleAt: good, bundleIdentifier: "")) == .missing,
            "locate: an empty bundle identifier finds nothing (not an app called \".settings\")")
    let emptyID = makeOuter { makeApp(at: $0, identifier: SettingsAppLocation.identifierSuffix) }
    t.check(problem(NestedSettingsApp.locate(inBundleAt: emptyID, bundleIdentifier: "")) == .missing,
            "locate: ... even when the nested app's identifier is just \".settings\"")
    let noPlist = makeOuter { makeApp(at: $0, identifier: settingsID) }
    try? files.removeItem(at: noPlist.appendingPathComponent(SettingsAppLocation.relativePath + "/Contents/Info.plist"))
    t.check(problem(NestedSettingsApp.locate(inBundleAt: noPlist, bundleIdentifier: outerID)) == .notAnApp,
            "locate: an app without Info.plist is refused")

    // The files are read again each time (an upgrade replaces the app under a running process).
    let changing = makeOuter { makeApp(at: $0, identifier: settingsID) }
    _ = NestedSettingsApp.locate(inBundleAt: changing, bundleIdentifier: outerID)
    makeApp(at: changing.appendingPathComponent(SettingsAppLocation.relativePath), identifier: "org.example.other")
    t.check(problem(NestedSettingsApp.locate(inBundleAt: changing, bundleIdentifier: outerID)) == .wrongIdentifier,
            "locate: reads Info.plist again (no cached bundle)")
}

@MainActor
func testOpen(_ t: Checks) {
    let outer = makeOuter { makeApp(at: $0, identifier: settingsID) }
    let nestedPath = outer.resolvingSymlinksInPath().path + "/" + SettingsAppLocation.relativePath

    // Not running: opened once, at the URL inside the bundle.
    do {
        let workspace = FakeWorkspace()
        let launcher = SettingsLauncher(bundleURL: outer, bundleIdentifier: outerID, workspace: workspace)
        let log = LogRecorder(); log.attach(launcher)
        let outcome = launcher.open()
        t.check(outcome == .launching, "open: not running: launching", "\(outcome)")
        t.check(workspace.opened.count == 1, "open: one open request", "\(workspace.opened.count)")
        t.check(workspace.opened.first?.url.path == nestedPath, "open: at the nested app's URL",
                workspace.opened.first?.url.path ?? "none")
        t.check(workspace.opened.first?.bundleIdentifier == settingsID, "open: with the nested app's identifier")
        t.check(workspace.queried == [settingsID], "open: looks for running instances of the nested identifier",
                "\(workspace.queried)")
        t.check(workspace.yielded == [settingsID], "open: yields the activation to the nested identifier, once",
                "\(workspace.yielded)")
        t.check(workspace.events == ["running", "yield", "open"], "open: not running: yield, then open",
                "\(workspace.events)")
        t.check(log.lines.isEmpty, "open: nothing logged when it works", "\(log.lines)")
    }

    // Running from this bundle: brought to the front, and opened again (no second instance: see
    // the configuration test).
    do {
        let workspace = FakeWorkspace()
        let mine = FakeRunning(bundleURL: URL(fileURLWithPath: nestedPath, isDirectory: true))
        workspace.running[settingsID] = [mine]
        let launcher = SettingsLauncher(bundleURL: outer, bundleIdentifier: outerID, workspace: workspace)
        let outcome = launcher.open()
        t.check(outcome == .broughtToFront, "open: running: brought to the front", "\(outcome)")
        t.check(mine.fronted == 1, "open: the running instance was activated once", "\(mine.fronted)")
        // Cooperative activation: the yield comes before the activation request, not after it.
        t.check(workspace.events == ["running", "yield", "front", "open"],
                "open: running: yield the activation FIRST, then bring it to the front, then open",
                "\(workspace.events)")
        t.check(workspace.opened.count == 1 && workspace.opened.first?.url.path == nestedPath,
                "open: running: LaunchServices is asked for the same app (reopen)")
    }

    // Running through a path with a symbolic link to the same app: it is this one.
    do {
        let workspace = FakeWorkspace()
        let alias = scratch.appendingPathComponent("alias-\(bundleNumber)")
        try? files.createSymbolicLink(at: alias, withDestinationURL: outer)
        let mine = FakeRunning(bundleURL: alias.appendingPathComponent(SettingsAppLocation.relativePath))
        workspace.running[settingsID] = [mine]
        let launcher = SettingsLauncher(bundleURL: outer, bundleIdentifier: outerID, workspace: workspace)
        t.check(launcher.open() == .broughtToFront && mine.fronted == 1,
                "open: a running instance seen through a symbolic link is the same app")
    }

    // Another copy with the same identifier elsewhere is left alone.
    do {
        let workspace = FakeWorkspace()
        let other = FakeRunning(bundleURL: scratch.appendingPathComponent("elsewhere/ZhiyiSettings.app"))
        let unknown = FakeRunning(bundleURL: nil)
        workspace.running[settingsID] = [other, unknown]
        let launcher = SettingsLauncher(bundleURL: outer, bundleIdentifier: outerID, workspace: workspace)
        let outcome = launcher.open()
        t.check(outcome == .launching, "open: a copy elsewhere is not this app", "\(outcome)")
        t.check(other.fronted == 0 && unknown.fronted == 0, "open: a copy elsewhere is not activated")
        t.check(workspace.opened.first?.url.path == nestedPath, "open: the nested app is opened instead")
    }

    // Missing: nothing is asked of the workspace, a line is logged.
    do {
        let workspace = FakeWorkspace()
        let launcher = SettingsLauncher(bundleURL: makeOuter(), bundleIdentifier: outerID, workspace: workspace)
        let log = LogRecorder(); log.attach(launcher)
        let outcome = launcher.open()
        t.check(outcome == .unavailable(.missing), "open: missing app: unavailable", "\(outcome)")
        t.check(workspace.opened.isEmpty && workspace.queried.isEmpty && workspace.events.isEmpty,
                "open: missing app: the workspace is not used (no yield either)", "\(workspace.events)")
        t.check(log.lines == ["the settings program cannot be opened|missing"], "open: missing app: one line logged",
                "\(log.lines)")
    }

    // Outside the bundle: never opened.
    do {
        let workspace = FakeWorkspace()
        let elsewhere = scratch.appendingPathComponent("elsewhere2/ZhiyiSettings.app", isDirectory: true)
        makeApp(at: elsewhere, identifier: settingsID)
        let linked = makeOuter { try? files.createSymbolicLink(at: $0, withDestinationURL: elsewhere) }
        let launcher = SettingsLauncher(bundleURL: linked, bundleIdentifier: outerID, workspace: workspace)
        let log = LogRecorder(); log.attach(launcher)
        t.check(launcher.open() == .unavailable(.outsideBundle) && workspace.opened.isEmpty,
                "open: an app outside the bundle is never opened")
        t.check(log.lines.count == 1, "open: ... and a line is logged", "\(log.lines)")
    }

    // LaunchServices answers with an error: logged.
    do {
        let workspace = FakeWorkspace()
        workspace.answer = "no such app"
        let launcher = SettingsLauncher(bundleURL: outer, bundleIdentifier: outerID, workspace: workspace)
        let log = LogRecorder(); log.attach(launcher)
        launcher.open()
        t.check(log.lines == ["the settings program did not open|no such app"], "open: an error of LaunchServices is logged",
                "\(log.lines)")
    }

    let configuration = SettingsLauncher.openConfiguration()
    t.check(configuration.activates, "configuration: activates the app")
    t.check(!configuration.createsNewApplicationInstance, "configuration: never a second instance")
    t.check(!configuration.addsToRecentItems, "configuration: not added to the recent items")
    t.check(!configuration.promptsUserIfNeeded, "configuration: no LaunchServices dialog from the input method")
}

/// The adapter to the system (SystemSettingsWorkspace) with its three calls recorded: what it asks
/// of NSWorkspace and of the running instances, through the launcher as the menu uses it.
@MainActor
func testSystemWorkspace(_ t: Checks) {
    let outer = makeOuter { makeApp(at: $0, identifier: settingsID) }
    let nestedPath = outer.resolvingSymlinksInPath().path + "/" + SettingsAppLocation.relativePath

    // Not running: the nested URL, the launcher's configuration, after yielding the activation.
    do {
        let system = SystemRecorder()
        let launcher = SettingsLauncher(bundleURL: outer, bundleIdentifier: outerID, workspace: system.workspace())
        let log = LogRecorder()
        var onMain: [Bool] = []
        launcher.report = { message, detail in
            onMain.append(Thread.isMainThread)
            log.lines.append("\(message)|\(detail ?? "")")
        }
        let outcome = launcher.open()
        t.check(outcome == .launching, "system: not running: launching", "\(outcome)")
        t.check(system.events == ["running \(settingsID)", "yield \(settingsID)", "open"],
                "system: looks for running instances, yields the activation to the settings program, then opens",
                "\(system.events)")
        t.check(system.opened.count == 1, "system: NSWorkspace is asked once", "\(system.opened.count)")
        let url = system.opened.first?.url
        t.check(url?.path == nestedPath, "system: openApplication gets the nested app's URL", url?.path ?? "none")
        t.check(url.map { $0.path.hasPrefix(outer.resolvingSymlinksInPath().path + "/Contents/") } == true,
                "system: ... inside the bundle, never the bundle itself or a path outside it", url?.path ?? "none")
        if let configuration = system.opened.first?.configuration {
            t.check(configuration.activates, "system: the configuration given to NSWorkspace activates the app")
            t.check(!configuration.createsNewApplicationInstance, "system: ... never a second instance")
            t.check(!configuration.addsToRecentItems, "system: ... no recent item")
            t.check(!configuration.promptsUserIfNeeded, "system: ... no LaunchServices dialog")
        } else {
            t.check(false, "system: a configuration was given")
        }

        // The error of LaunchServices comes on another thread: logged as text, on the main thread.
        t.check(log.lines.isEmpty, "system: nothing logged before LaunchServices answers", "\(log.lines)")
        if let done = system.pending.first {
            DispatchQueue.global().async { done(FakeLaunchServicesError()) }
        }
        t.check(runMainLoop { !log.lines.isEmpty }, "system: the error reaches the launcher")
        t.check(log.lines == ["the settings program did not open|fake LaunchServices error"],
                "system: the error is logged as its text", "\(log.lines)")
        t.check(onMain == [true], "system: ... on the main thread", "\(onMain)")
    }

    // The completion itself: nil when it opened, the text otherwise, always on the main thread.
    do {
        let system = SystemRecorder()
        let workspace = system.workspace()
        let app = NestedSettingsApp(url: URL(fileURLWithPath: nestedPath, isDirectory: true), bundleIdentifier: settingsID)
        var answers: [(text: String?, main: Bool)] = []
        workspace.openApplication(app) { text in answers.append((text, Thread.isMainThread)) }
        workspace.openApplication(app) { text in answers.append((text, Thread.isMainThread)) }
        t.check(system.pending.count == 2, "system: completion: two requests")
        if system.pending.count == 2 {
            let first = system.pending[0], second = system.pending[1]
            DispatchQueue.global().async { first(nil) }
            t.check(runMainLoop { answers.count == 1 }, "system: completion: called once for a success")
            DispatchQueue.global().async { second(FakeLaunchServicesError()) }
            t.check(runMainLoop { answers.count == 2 }, "system: completion: called once for an error")
        }
        t.check(answers.count == 2 && answers[0].text == nil && answers[1].text == "fake LaunchServices error",
                "system: completion: nil for a success, the error's text for an error", "\(answers)")
        t.check(answers.allSatisfy(\.main), "system: completion: on the main thread")
    }

    // Running from this bundle: unhidden and activated (and LaunchServices asked again); a copy with
    // the same identifier elsewhere is neither.
    do {
        let system = SystemRecorder()
        let mine = FakeActivatable(bundleURL: URL(fileURLWithPath: nestedPath, isDirectory: true))
        let other = FakeActivatable(bundleURL: scratch.appendingPathComponent("elsewhere/ZhiyiSettings.app"))
        system.running = [other, mine]
        let launcher = SettingsLauncher(bundleURL: outer, bundleIdentifier: outerID, workspace: system.workspace())
        let outcome = launcher.open()
        t.check(outcome == .broughtToFront, "system: running: brought to the front", "\(outcome)")
        t.check(mine.unhidden == 1, "system: the running instance is unhidden once", "\(mine.unhidden)")
        t.check(mine.activated == 1, "system: the running instance is activated once", "\(mine.activated)")
        t.check(system.events == ["running \(settingsID)", "yield \(settingsID)", "unhide", "activate", "open"],
                "system: running: yieldActivation before unhide and activate (cooperative activation), then open",
                "\(system.events)")
        t.check(other.unhidden == 0 && other.activated == 0, "system: a copy elsewhere is neither unhidden nor activated")
        t.check(system.opened.count == 1 && system.opened.first?.url.path == nestedPath,
                "system: running: NSWorkspace is asked for the nested app again (reopen)")
    }
}

/// The launcher the input method uses: the one of its own bundle, with the system's workspace.
@MainActor
func testSharedLauncher(_ t: Checks) {
    let shared = SettingsLauncher.shared
    t.check(shared.bundleURL == Bundle.main.bundleURL, "shared: the launcher of the process's own bundle",
            "\(shared.bundleURL.path) vs \(Bundle.main.bundleURL.path)")
    t.check(shared.bundleIdentifier == Bundle.main.bundleIdentifier, "shared: with the process's bundle identifier")
    t.check(shared.workspace is SystemSettingsWorkspace, "shared: with the system's workspace")

    let outer = makeOuter { makeApp(at: $0, identifier: settingsID) }
    guard let bundle = Bundle(url: outer) else {
        t.check(false, "forBundle: a fake bundle can be read")
        return
    }
    let launcher = SettingsLauncher.forBundle(bundle)
    t.check(launcher.bundleURL.resolvingSymlinksInPath() == outer.resolvingSymlinksInPath(),
            "forBundle: the bundle's URL", launcher.bundleURL.path)
    t.check(launcher.bundleIdentifier == outerID, "forBundle: the bundle's identifier", launcher.bundleIdentifier ?? "nil")
    t.check(launcher.workspace is SystemSettingsWorkspace, "forBundle: the system's workspace")
    launcher.report = { _, _ in }
    t.check(launcher.isAvailable(), "forBundle: finds the nested app of the bundle")
}

@MainActor
func testAvailabilityLog(_ t: Checks) {
    let outer = makeOuter()
    let launcher = SettingsLauncher(bundleURL: outer, bundleIdentifier: outerID, workspace: FakeWorkspace())
    let log = LogRecorder(); log.attach(launcher)
    t.check(!launcher.isAvailable(), "availability: missing app is not available")
    t.check(!launcher.isAvailable(), "availability: still not available")
    t.check(log.lines == ["the settings program cannot be used; the Settings item is disabled|missing"],
            "availability: a missing app is logged once, not at every menu", "\(log.lines)")
    makeApp(at: outer.appendingPathComponent(SettingsAppLocation.relativePath), identifier: settingsID)
    t.check(launcher.isAvailable(), "availability: available once the app is there")
    try? files.removeItem(at: outer.appendingPathComponent(SettingsAppLocation.relativePath))
    t.check(!launcher.isAvailable(), "availability: missing again")
    t.check(log.lines.count == 2, "availability: logged again after it had been available", "\(log.lines)")
}

@MainActor
func entry(_ title: String, _ command: MenuCommand, group: Bool = false, checked: Bool = false) -> InputMethodMenuEntry {
    InputMethodMenuEntry(title: title, tag: command.rawValue, checked: checked, startsGroup: group)
}

/// "title/tag/enabled/action" per line, "-" for a separator.
@MainActor
func describe(_ menu: NSMenu) -> [String] {
    menu.items.map { item in
        if item.isSeparatorItem { return "-" }
        let action = item.action.map { NSStringFromSelector($0) } ?? "nil"
        return "\(item.title)/\(item.tag)/\(item.isEnabled ? "on" : "off")/\(action)\(item.state == .on ? "/checked" : "")"
    }
}

@MainActor
func testMenu(_ t: Checks) {
    let action = NSSelectorFromString("menuAction:")
    let settingsAction = NSStringFromSelector(InputMethodMenu.settingsAction)
    t.check(settingsAction == "openSettingsAction:", "menu: the Settings action selector", settingsAction)
    t.check(ZhiyiInputController.instancesRespond(to: InputMethodMenu.settingsAction),
            "menu: the controller class answers the Settings action (IMK sends it there)")

    // The engine's list without Settings (includeSettings: false): About carries the group.
    let engine = [entry("中文", .chinese, checked: true), entry("英文", .english),
                  entry("全拼", .pinyin, group: true), entry("关于", .about, group: true), entry("退出", .exit, group: true)]
    let menu = InputMethodMenu.make(entries: engine, action: action, settingsAvailable: true, chinese: true)
    t.check(describe(menu) == ["中文/8/on/menuAction:/checked", "英文/9/on/menuAction:", "-", "全拼/1/on/menuAction:", "-",
                               "设置…/6/on/openSettingsAction:", "关于/7/on/menuAction:", "-", "退出/14/on/menuAction:"],
            "menu: Settings is inserted before About, in About's group, with its own action", "\(describe(menu))")
    let english = InputMethodMenu.make(entries: engine, action: action, settingsAvailable: true, chinese: false)
    t.check(english.items.first { $0.tag == MenuCommand.settings.rawValue }?.title == "Settings…",
            "menu: the English title")
    let disabled = InputMethodMenu.make(entries: engine, action: action, settingsAvailable: false, chinese: true)
    let settingsItem = disabled.items.first { $0.tag == MenuCommand.settings.rawValue }
    t.check(settingsItem != nil && settingsItem?.isEnabled == false, "menu: the item is there but greyed out when the app is missing")
    t.check(disabled.items.filter { !$0.isSeparatorItem && $0.tag != MenuCommand.settings.rawValue }.allSatisfy(\.isEnabled),
            "menu: the other items stay enabled")
    t.check(!disabled.autoenablesItems, "menu: no automatic enabling (it would enable the greyed-out item again)")

    // The engine's list with Settings (includeSettings: true): no second one, the engine's title,
    // and the action rerouted.
    let withSettings = [entry("中文", .chinese), entry("设置(引擎)", .settings, group: true), entry("关于", .about),
                        entry("退出", .exit, group: true)]
    let fromEngine = InputMethodMenu.make(entries: withSettings, action: action, settingsAvailable: true, chinese: true)
    t.check(describe(fromEngine) == ["中文/8/on/menuAction:", "-", "设置(引擎)/6/on/openSettingsAction:",
                                     "关于/7/on/menuAction:", "-", "退出/14/on/menuAction:"],
            "menu: the engine's own Settings line is kept, once, with the Settings action", "\(describe(fromEngine))")
    let twice = InputMethodMenu.withSettings(withSettings + [entry("x", .settings)], chinese: true)
    t.check(twice.filter { $0.tag == MenuCommand.settings.rawValue }.count == 1, "menu: never two Settings lines")

    // No About: before Exit. Neither: at the end.
    let noAbout = InputMethodMenu.withSettings([entry("中文", .chinese), entry("退出", .exit, group: true)], chinese: false)
    t.check(noAbout.map(\.tag) == [8, 6, 14] && noAbout[1].startsGroup && noAbout[2].startsGroup,
            "menu: without About it goes before Exit, in a group of its own", "\(noAbout)")
    let neither = InputMethodMenu.withSettings([entry("中文", .chinese)], chinese: false)
    t.check(neither.map(\.tag) == [8, 6] && neither[1].startsGroup, "menu: without About and Exit it goes last")
    let aboutFirst = InputMethodMenu.withSettings([entry("关于", .about), entry("退出", .exit, group: true)], chinese: true)
    t.check(aboutFirst.map(\.tag) == [6, 7, 14] && !aboutFirst[1].startsGroup, "menu: About first: Settings first")
}

@MainActor
func testAction(_ t: Checks) {
    // The method IMK calls opens the shared launcher's app.
    let outer = makeOuter { makeApp(at: $0, identifier: settingsID) }
    let workspace = FakeWorkspace()
    let saved = SettingsLauncher.shared
    SettingsLauncher.shared = SettingsLauncher(bundleURL: outer, bundleIdentifier: outerID, workspace: workspace)
    defer { SettingsLauncher.shared = saved }
    if let controller = ZhiyiInputController(server: nil, delegate: nil, client: nil) {
        _ = controller.perform(InputMethodMenu.settingsAction, with: ["unused": 1] as NSDictionary)
        t.check(workspace.opened.count == 1, "action: openSettingsAction: opens the nested app", "\(workspace.opened.count)")
    } else {
        t.check(false, "action: a controller can be made without a server")
    }
}

@MainActor
func testRealBundle(_ t: Checks, app: URL) {
    guard let bundle = Bundle(url: app), let identifier = bundle.bundleIdentifier else {
        t.check(false, "bundle: \(app.lastPathComponent) is a bundle with an identifier")
        return
    }
    // The launcher the input method makes for its bundle finds what build_app.sh placed.
    let production = SettingsLauncher.forBundle(bundle)
    production.report = { _, _ in }
    t.check(production.isAvailable(), "bundle: SettingsLauncher.forBundle(the built app) finds the nested app")
    // The launcher of the real bundle finds what build_app.sh placed.
    let launcher = SettingsLauncher(bundleURL: app, bundleIdentifier: identifier, workspace: FakeWorkspace())
    let located = launcher.locate()
    if case .success(let nested) = located {
        t.check(nested.bundleIdentifier == identifier + ".settings", "bundle: the nested app has the expected identifier")
    } else {
        t.check(false, "bundle: the launcher finds the nested settings app of the built bundle", "\(located)")
    }

    // The menu of the real engine: the line added here is the line the engine has.
    guard case .success(let productIdentity) = ProductIdentity.load(from: bundle) else {
        t.check(false, "bundle: identity")
        return
    }
    let user = scratch.appendingPathComponent("engine-user", isDirectory: true)
    try? files.createDirectory(at: user, withIntermediateDirectories: true)
    let host = ServiceHost(identity: productIdentity, dataDirectory: productIdentity.bundledDataDirectory(of: bundle))
    guard host.start(userDataDirectory: user.path, backgroundWorkers: false), let status = host.currentStatus() else {
        t.check(false, "bundle: the engine starts from the bundle's data", host.startFailure ?? "")
        return
    }
    defer { host.stop() }
    let saved = SettingsLauncher.shared
    SettingsLauncher.shared = launcher
    defer { SettingsLauncher.shared = saved }
    let action = NSSelectorFromString("menuAction:")
    let added = describe(InputMethodMenu.make(items: host.menuItems(for: status), action: action))
    let engines = describe(InputMethodMenu.make(items: host.menuItems(for: status, includeSettings: true), action: action))
    t.check(host.menuItems(for: status).allSatisfy { $0.command != .settings }, "bundle: the engine's default list has no Settings line")
    t.check(added == engines, "bundle: the menu with the added line equals the menu of the engine's own list",
            "\(added) vs \(engines)")
    let settingsLines = added.filter { $0.contains("/6/") }
    t.check(settingsLines.count == 1 && settingsLines[0].hasSuffix("/on/openSettingsAction:"),
            "bundle: one enabled Settings line with its action", "\(settingsLines)")
    let chineseTitle = InputMethodMenu.settingsTitle(chinese: host.uiLanguageIsChinese)
    t.check(settingsLines.first?.hasPrefix(chineseTitle + "/") == true, "bundle: the title is the engine's text")

    // Without the nested app the real wrapper greys the line out.
    SettingsLauncher.shared = SettingsLauncher(bundleURL: makeOuter(), bundleIdentifier: identifier, workspace: FakeWorkspace())
    SettingsLauncher.shared.report = { _, _ in }
    let missing = describe(InputMethodMenu.make(items: host.menuItems(for: status), action: action))
    t.check(missing.filter { $0.contains("/6/") } == settingsLines.map { $0.replacingOccurrences(of: "/on/", with: "/off/") },
            "bundle: without the nested app the line is greyed out", "\(missing)")
}

// MARK: - Main

let arguments = CommandLine.arguments
var appURL: URL?
if let flag = arguments.firstIndex(of: "--app"), flag + 1 < arguments.count {
    appURL = URL(fileURLWithPath: arguments[flag + 1], isDirectory: true)
}

let failures: Int = MainActor.assumeIsolated {
    try? files.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: scratch) }
    let t = Checks()
    testSharedLauncher(t)  // first: the other tests replace SettingsLauncher.shared for a while
    testLocate(t)
    testOpen(t)
    testSystemWorkspace(t)
    testAvailabilityLog(t)
    testMenu(t)
    testAction(t)
    if let appURL { testRealBundle(t, app: appURL) }
    print("\(t.count) checks, \(t.failures) failed")
    return t.failures
}
exit(failures == 0 ? 0 : 1)
