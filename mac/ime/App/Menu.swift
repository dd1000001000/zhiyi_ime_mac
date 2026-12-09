// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The input method's menu (the Text Input menu in the menu bar): the items come from the engine's
// list for the current switch states (ZYBService.menuItems: the title in the interface language,
// the check mark, the separators). The tag of each item is its MenuCommand raw value, so the
// action reads the command from the menu item and not from its position or title.
//
// The action is `menuAction:` of the controller. InputMethodKit calls it through
// doCommandBySelector:commandDictionary: with the info dictionary (kIMKCommandMenuItemName holds
// the NSMenuItem, kIMKCommandClientName the client); whether the sender is that dictionary or the
// item itself on every macOS version is not verified, so both are read.
//
// Settings…: the settings program is a second app inside the input method's bundle,
// Contents/Helpers/ZhiyiSettings.app (mac/package/build_app.sh builds, places and signs it). Its item
// is added here whether or not the engine's list has it (the engine leaves it out unless asked:
// `includeSettings`), and its action is `openSettingsAction:` of the controller, not `menuAction:`.
// The item is greyed out, and a line is logged, when the nested app is missing or is not the one
// this bundle should hold (its identifier must be exactly the input method's plus ".settings").
// The app is opened with NSWorkspace at its URL inside the bundle; a running instance is brought to
// the front, after the input method has yielded the activation to it (SettingsLauncher.open: the
// order of cooperative activation). See mac/ime/README.md, "Menu".

import AppKit
import Foundation
import InputMethodKit
import ZhiyiBridge

@MainActor
enum InputMethodMenu {
    /// The selector of the Settings item: a method of the controller (IMK sends the action there).
    static let settingsAction = #selector(ZhiyiInputController.openSettingsAction(_:))

    static func make(items: [ZYBMenuItem], action: Selector) -> NSMenu {
        let chinese = AppEnvironment.current?.host.uiLanguageIsChinese ?? systemPrefersChinese()
        return make(entries: entries(items), action: action,
                    settingsAvailable: SettingsLauncher.shared.isAvailable(), chinese: chinese)
    }

    /// The engine's menu as lines.
    static func entries(_ items: [ZYBMenuItem]) -> [InputMethodMenuEntry] {
        items.map {
            InputMethodMenuEntry(title: $0.title, tag: $0.command.rawValue, checked: $0.checked,
                                 startsGroup: $0.startsGroup)
        }
    }

    static func make(entries: [InputMethodMenuEntry], action: Selector, settingsAvailable: Bool,
                     chinese: Bool) -> NSMenu {
        let menu = NSMenu(title: "")
        menu.autoenablesItems = false
        for item in withSettings(entries, chinese: chinese) {
            if item.startsGroup && menu.numberOfItems > 0 {
                menu.addItem(.separator())
            }
            let isSettings = item.tag == MenuCommand.settings.rawValue
            let entry = NSMenuItem(title: item.title, action: isSettings ? settingsAction : action,
                                   keyEquivalent: "")
            entry.tag = item.tag
            entry.state = item.checked ? .on : .off
            entry.isEnabled = isSettings ? settingsAvailable : true
            menu.addItem(entry)
        }
        return menu
    }

    /// The title of the Settings item when the engine's list does not have it (the engine's own
    /// text, shared/include/cxxime/ime_menu.h).
    static func settingsTitle(chinese: Bool) -> String {
        chinese ? "设置…" : "Settings…"
    }

    /// The engine's lines with exactly one Settings line: the engine's own when it gave one,
    /// otherwise a new one where the engine puts it (before About, starting the group that About
    /// started; before Exit when there is no About; at the end when there is neither).
    static func withSettings(_ entries: [InputMethodMenuEntry], chinese: Bool) -> [InputMethodMenuEntry] {
        let settingsTag = MenuCommand.settings.rawValue
        if entries.contains(where: { $0.tag == settingsTag }) {
            var seen = false
            return entries.filter { entry in
                guard entry.tag == settingsTag else { return true }
                defer { seen = true }
                return !seen
            }
        }
        var result = entries
        var item = InputMethodMenuEntry(title: settingsTitle(chinese: chinese), tag: settingsTag,
                                        checked: false, startsGroup: true)
        let anchor = result.firstIndex { $0.tag == MenuCommand.about.rawValue }
            ?? result.firstIndex { $0.tag == MenuCommand.exit.rawValue }
        if let anchor {
            if result[anchor].tag == MenuCommand.about.rawValue {
                item.startsGroup = result[anchor].startsGroup || anchor == 0
                result[anchor].startsGroup = false
            }
            result.insert(item, at: anchor)
        } else {
            result.append(item)
        }
        return result
    }

    /// The command of a chosen item from what IMK passes to the action.
    static func command(from sender: Any?) -> MenuCommand? {
        var item: NSMenuItem?
        if let direct = sender as? NSMenuItem {
            item = direct
        } else if let info = sender as? [AnyHashable: Any] {
            item = info[kIMKCommandMenuItemName] as? NSMenuItem
        }
        guard let item else { return nil }
        return MenuCommand(rawValue: item.tag)
    }

    /// The client of the chosen command (the application that has the focus), when IMK gives it.
    static func client(from sender: Any?) -> Any? {
        guard let info = sender as? [AnyHashable: Any] else { return nil }
        return info[kIMKCommandClientName]
    }
}

/// The About box: the product name and the state summary of the engine, in the standard panel.
@MainActor
enum AboutPanel {
    static func show(identity: ProductIdentity, summary: String) {
        NSApp.activate(ignoringOtherApps: true)
        var options: [NSApplication.AboutPanelOptionKey: Any] = [
            .applicationName: identity.displayName,
        ]
        if !summary.isEmpty {
            options[.credits] = NSAttributedString(string: summary)
        }
        NSApp.orderFrontStandardAboutPanel(options: options)
    }
}

// MARK: - Settings

/// The action of the Settings item. IMK sends it to the controller of the focused client (as it
/// sends `menuAction:`), with the info dictionary; the sender is not needed.
extension ZhiyiInputController {
    @objc func openSettingsAction(_ sender: Any?) {
        _ = onMain { SettingsLauncher.shared.open() }
    }
}

/// Where the settings program is inside the input method's bundle. build_app.sh puts it there
/// (mac/package/check_scripts.sh checks that both say the same path and suffix).
enum SettingsAppLocation {
    /// Relative to the bundle's folder. Contents/Helpers is where macOS expects helper apps
    /// (code signing seals them as nested code; LaunchServices opens them by URL).
    static let relativePath = "Contents/Helpers/ZhiyiSettings.app"
    /// The nested app's bundle identifier is the input method's with this suffix.
    static let identifierSuffix = ".settings"
}

/// Why the settings program cannot be opened.
enum SettingsAppProblem: Error, Equatable, CustomStringConvertible {
    /// Nothing (or not a folder) at Contents/Helpers/ZhiyiSettings.app, or the input method's own
    /// bundle has no identifier (a process that is not the installed app).
    case missing
    /// The path leads out of the input method's bundle (a symbolic link): never opened.
    case outsideBundle
    /// No Info.plist, not an application, or no executable.
    case notAnApp
    /// Another app's identifier (not <input method>.settings).
    case wrongIdentifier

    var description: String {
        switch self {
        case .missing: return "missing"
        case .outsideBundle: return "outside the bundle"
        case .notAnApp: return "not an application"
        case .wrongIdentifier: return "wrong bundle identifier"
        }
    }
}

/// The settings program found inside the bundle.
struct NestedSettingsApp: Equatable {
    /// Inside the input method's bundle, symbolic links resolved.
    var url: URL
    var bundleIdentifier: String

    /// The nested app of the bundle at `bundleURL` whose identifier is `bundleIdentifier`. Reads the
    /// files every time (no Bundle cache: an upgrade replaces the app under a running process).
    static func locate(inBundleAt bundleURL: URL, bundleIdentifier: String?) -> Result<NestedSettingsApp, SettingsAppProblem> {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return .failure(.missing) }
        let files = FileManager.default
        let candidate = bundleURL.appendingPathComponent(SettingsAppLocation.relativePath, isDirectory: true)
        var isFolder: ObjCBool = false
        guard files.fileExists(atPath: candidate.path, isDirectory: &isFolder), isFolder.boolValue else {
            return .failure(.missing)
        }
        let root = bundleURL.resolvingSymlinksInPath().standardizedFileURL.path
        let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL
        guard resolved.path.hasPrefix(root.hasSuffix("/") ? root : root + "/") else {
            return .failure(.outsideBundle)
        }
        let contents = resolved.appendingPathComponent("Contents", isDirectory: true)
        guard let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")),
              info["CFBundlePackageType"] as? String == "APPL",
              let executable = info["CFBundleExecutable"] as? String, !executable.isEmpty,
              !executable.contains("/") else {
            return .failure(.notAnApp)
        }
        let binary = contents.appendingPathComponent("MacOS", isDirectory: true).appendingPathComponent(executable)
        var binaryIsFolder: ObjCBool = false
        guard files.fileExists(atPath: binary.path, isDirectory: &binaryIsFolder), !binaryIsFolder.boolValue,
              files.isExecutableFile(atPath: binary.path) else {
            return .failure(.notAnApp)
        }
        // Exactly this identifier (no suffix or prefix match: another input method's settings program,
        // "<this>dev.settings", "x.<this>.settings" are all refused).
        let expected = bundleIdentifier + SettingsAppLocation.identifierSuffix
        guard info["CFBundleIdentifier"] as? String == expected else { return .failure(.wrongIdentifier) }
        return .success(NestedSettingsApp(url: resolved, bundleIdentifier: expected))
    }
}

/// A running instance of an application, as far as the launcher needs it.
@MainActor
protocol SettingsRunningApplication: AnyObject {
    var bundleURL: URL? { get }
    /// Unhides it and asks for it to be the active application.
    func bringToFront()
}

/// What the launcher needs of NSWorkspace (a fake in the tests: nothing is launched there).
@MainActor
protocol SettingsWorkspace: AnyObject {
    func runningApplications(bundleIdentifier: String) -> [any SettingsRunningApplication]
    /// Lets the application with this identifier take the activation from the input method
    /// (NSApplication.yieldActivation; nothing happens when the input method is not active).
    func yieldActivation(toBundleIdentifier bundleIdentifier: String)
    /// Opens the application at `app.url` (LaunchServices reuses a running instance of it and sends
    /// it the reopen event). `completion` is called on the main thread, with the error text or nil.
    func openApplication(_ app: NestedSettingsApp, completion: @escaping @MainActor (String?) -> Void)
}

/// Opens the settings program inside the bundle.
@MainActor
final class SettingsLauncher {
    /// The launcher of the running input method (its own bundle). Replaced in the tests.
    static var shared = forBundle(.main)

    /// The launcher of the input method `bundle` (the system's NSWorkspace).
    static func forBundle(_ bundle: Bundle) -> SettingsLauncher {
        SettingsLauncher(bundleURL: bundle.bundleURL, bundleIdentifier: bundle.bundleIdentifier,
                         workspace: SystemSettingsWorkspace())
    }

    enum Outcome: Equatable {
        case unavailable(SettingsAppProblem)
        /// Asked LaunchServices to open it; nothing of it was running.
        case launching
        /// It was running from this bundle: brought to the front (and opened again, which shows a
        /// window if all were closed).
        case broughtToFront
    }

    let bundleURL: URL
    let bundleIdentifier: String?
    let workspace: any SettingsWorkspace
    /// Where the lines go (the unified log; a recorder in the tests).
    var report: @MainActor (StaticString, String?) -> Void = { Log.error($0, detail: $1) }
    /// The problem last logged by `isAvailable`, so that a menu built again and again logs once.
    private var reportedProblem: SettingsAppProblem?

    init(bundleURL: URL, bundleIdentifier: String?, workspace: any SettingsWorkspace) {
        self.bundleURL = bundleURL
        self.bundleIdentifier = bundleIdentifier
        self.workspace = workspace
    }

    func locate() -> Result<NestedSettingsApp, SettingsAppProblem> {
        NestedSettingsApp.locate(inBundleAt: bundleURL, bundleIdentifier: bundleIdentifier)
    }

    /// Whether the Settings item is enabled. A problem is logged once (again when it changes).
    func isAvailable() -> Bool {
        switch locate() {
        case .success:
            reportedProblem = nil
            return true
        case .failure(let problem):
            if reportedProblem != problem {
                reportedProblem = problem
                report("the settings program cannot be used; the Settings item is disabled", problem.description)
            }
            return false
        }
    }

    /// Opens the settings program, or brings the running one to the front.
    ///
    /// The order is that of cooperative activation (macOS 14 and later): the application that has
    /// the activation yields it to the other one FIRST (yieldActivation), and only then is the other
    /// one asked to activate (the running instance's activate, LaunchServices' `activates`). A yield
    /// that comes after the request is too late for it: the system judges the request when it is
    /// made, and declines it when nobody yielded. So: yield, then bring the running instance to the
    /// front, then ask LaunchServices (which reopens a running instance, or launches one).
    @discardableResult
    func open() -> Outcome {
        let app: NestedSettingsApp
        switch locate() {
        case .success(let found):
            app = found
        case .failure(let problem):
            report("the settings program cannot be opened", problem.description)
            return .unavailable(problem)
        }
        let mine = workspace.runningApplications(bundleIdentifier: app.bundleIdentifier).filter {
            $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path == app.url.path
        }
        workspace.yieldActivation(toBundleIdentifier: app.bundleIdentifier)
        mine.first?.bringToFront()
        let report = self.report
        workspace.openApplication(app) { error in
            if let error { report("the settings program did not open", error) }
        }
        return mine.isEmpty ? .launching : .broughtToFront
    }

    /// How LaunchServices is asked: activate it, never a second instance, no recent item, no
    /// dialog of LaunchServices from a background process.
    nonisolated static func openConfiguration() -> NSWorkspace.OpenConfiguration {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        return configuration
    }
}

/// A running application as SystemSettingsWorkspace uses it (NSRunningApplication; a fake in the
/// tests).
protocol SettingsActivatable: AnyObject {
    var bundleURL: URL? { get }
    @discardableResult func unhide() -> Bool
    @discardableResult func activate(options: NSApplication.ActivationOptions) -> Bool
}

extension NSRunningApplication: SettingsActivatable {}

/// NSWorkspace and NSRunningApplication. The three system calls are parameters (the defaults are
/// the system's), so that the tests check what this adapter asks of them without launching anything.
@MainActor
final class SystemSettingsWorkspace: SettingsWorkspace {
    /// Opens the application at the URL with the configuration; the callback gets the error, on any
    /// thread.
    typealias Opener = @MainActor (URL, NSWorkspace.OpenConfiguration, @escaping @Sendable ((any Error)?) -> Void) -> Void

    private final class Running: SettingsRunningApplication {
        let application: any SettingsActivatable
        init(_ application: any SettingsActivatable) { self.application = application }
        var bundleURL: URL? { application.bundleURL }
        func bringToFront() {
            application.unhide()
            application.activate(options: [])
        }
    }

    private let running: @MainActor (String) -> [any SettingsActivatable]
    private let yieldTo: @MainActor (String) -> Void
    private let open: Opener

    init(running: @escaping @MainActor (String) -> [any SettingsActivatable] = {
             NSRunningApplication.runningApplications(withBundleIdentifier: $0)
         },
         yieldActivation: @escaping @MainActor (String) -> Void = {
             NSApp?.yieldActivation(toApplicationWithBundleIdentifier: $0)
         },
         open: @escaping Opener = { url, configuration, done in
             NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in done(error) }
         }) {
        self.running = running
        self.yieldTo = yieldActivation
        self.open = open
    }

    func runningApplications(bundleIdentifier: String) -> [any SettingsRunningApplication] {
        running(bundleIdentifier).map { Running($0) }
    }

    func yieldActivation(toBundleIdentifier bundleIdentifier: String) {
        // Should the input method be the active application, it lets the settings program take over.
        yieldTo(bundleIdentifier)
    }

    func openApplication(_ app: NestedSettingsApp, completion: @escaping @MainActor (String?) -> Void) {
        open(app.url, SettingsLauncher.openConfiguration()) { error in
            let text = error.map { String(describing: $0) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { completion(text) }
            }
        }
    }
}
