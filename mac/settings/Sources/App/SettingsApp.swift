// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// ZhiyiSettings: the settings program of the macOS input method (SwiftUI). It talks to the input
// method over the control socket (SocketBackend). The channel of the
// socket is the Info.plist key ZhiyiControlChannel (build_settings.sh writes the CHANNEL of
// mac/package/product.env into it).
//
//   ZhiyiSettings [--page <id>] [--ui-dir <folder>]   the window
//                 [--guide]                           open with the setup guide (also by itself on
//                                                     the first run of an installed input method);
//                                                     the installer's start, so neither the
//                                                     language packs nor a new version of the
//                                                     application are checked
//                 [--channel <name>]                 another channel than the Info.plist's
//                 [--control-socket <path>]          another socket (tests)
//                 [--fake-backend]                   the in-memory FakeBackend instead of the socket
//   ZhiyiSettings --selftest [--ui-dir <folder>]      builds every page without showing a window, exits
//                                                     (FakeBackend)
//
// The strings files (data/ui.*.json and the ui.mac.*.json overlays) and data/punctuation.json are
// read from the app's Resources/ui folder, or from --ui-dir.

import AppKit
import SwiftUI

@main
struct Launcher {
    @MainActor
    static func main() {
        if CommandLine.arguments.contains("--selftest") {
            SelfTest.start(arguments: CommandLine.arguments)
        } else {
            ZhiyiSettingsApp.main()
        }
    }
}

enum AppResources {
    /// The folder of the strings files.
    static func stringsDirectory(arguments: [String]) -> URL {
        if let flag = arguments.firstIndex(of: "--ui-dir"), flag + 1 < arguments.count {
            return URL(fileURLWithPath: arguments[flag + 1], isDirectory: true)
        }
        return (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appendingPathComponent("ui", isDirectory: true)
    }

    /// The package's punctuation table (data/punctuation.json), beside the strings files.
    static func punctuationDefaults(arguments: [String]) -> URL {
        stringsDirectory(arguments: arguments).appendingPathComponent("punctuation.json")
    }

    /// The Zhuyin layouts (data/zhuyin_layouts.json): the input method's own data when this program
    /// is inside one, else the copy beside the strings files (a build directory).
    static func zhuyinLayouts(arguments: [String], inputMethod: URL?) -> URL {
        if let inputMethod {
            return InputMethodHost.dataDirectory(ofInputMethodAt: inputMethod).appendingPathComponent("zhuyin_layouts.json")
        }
        return stringsDirectory(arguments: arguments).appendingPathComponent("zhuyin_layouts.json")
    }
}

/// Everything the window needs, made once.
@MainActor
final class AppContext: ObservableObject {
    let model: ConfigModel
    let router: Router
    let localizer: Localizer
    let backend: any SettingsBackend
    /// The in-memory backend of `--selftest` and `--fake-backend` (nil: the control socket).
    let fake: FakeBackend?
    /// Backup and word lists, over the same backend; their staging area is beside the socket.
    let files: UserFiles
    /// "Start the Input Method" of the "not running" pane (nil: nothing to offer).
    let inputMethod: InputMethodStarter?

    init(arguments: [String]) {
        let requester: any ControlRequester
        let stagingRoot: URL?
        if arguments.contains("--selftest") || arguments.contains("--fake-backend") {
            let fake = FakeBackend()
            self.fake = fake
            backend = fake
            requester = fake
            stagingRoot = StagingArea.fakeRoot()
        } else {
            fake = nil
            let infoDictionary = Bundle.main.infoDictionary
            let version = infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
            let socket = SocketBackend(socketPath: ControlChannelConfig.socketPath(arguments: arguments, infoDictionary: infoDictionary),
                                       info: BackendInfo(version: version, build: ""))
            backend = socket
            requester = socket
            stagingRoot = StagingArea.root(forSocketPath: socket.socketPath)
        }
        model = ConfigModel(backend: backend)
        // The input method around this program (nil in a build directory and with the fake).
        let infoDictionary = Bundle.main.infoDictionary
        let host = fake != nil ? nil
            : InputMethodHost.locate(settingsBundle: Bundle.main.bundleURL, settingsIdentifier: Bundle.main.bundleIdentifier)
        if let host { model.contextModelCheck = { host.hasContextModel(modelDirectory: $0, wholeGraph: $1) } }
        let startable = host == nil ? nil
            : InputMethodStarter.host(for: arguments, settingsBundle: Bundle.main.bundleURL,
                                      settingsIdentifier: Bundle.main.bundleIdentifier,
                                      channel: infoDictionary?[ControlChannelConfig.infoKey] as? String)
        inputMethod = startable.map(InputMethodSystem.starter)
        let staging = StagingArea(root: stagingRoot)
        // The built-in language packs, llama-server and speech recognition of the input method around
        // this program (nothing with the fake backend: its data folder is made up).
        let application = fake != nil ? PackApplication()
            : PackApplication(settingsBundle: Bundle.main.bundleURL.resolvingSymlinksInPath())
        // The application's own updates: none with the fake backend (its window reads and writes
        // nothing of the user's), none without an address in the Info.plist.
        let version = infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let updates = UpdateController(
            feed: fake != nil ? nil : SignedUpdateFeed(infoDictionary: infoDictionary), currentVersion: version,
            folders: fake != nil ? nil : UpdateFolders.standard(bundleIdentifier: Bundle.main.bundleIdentifier),
            openInstaller: SystemInstaller.open)
        // The setup guide: what the system says of the input source (read only), the Keyboard pane
        // on a click, and whether the guide was finished. Nothing is asked without an input method
        // around this program (so never with the fake backend).
        var query: (@MainActor () -> InputSourceState)?
        if let host { query = { SystemInputSources.state(bundleIdentifier: host.bundleIdentifier) } }
        let guide = GuideController(
            query: query,
            openPane: { NSWorkspace.shared.open($0) },
            name: { language in host.flatMap { InputMethodNames.displayName(bundle: $0.url, language: language) } },
            memory: DefaultsGuideMemory(), starter: inputMethod)
        // The diagnostics: nothing with the fake backend (its window reads nothing of the user's).
        let diagnostics = DiagnosticsController(gather: fake != nil ? nil : AppContext.gatherDiagnostics(requester: requester, host: host))
        var inputData: (@Sendable () -> InputDataAvailability)?
        if let url = host?.url { inputData = { InputDataAvailability.of(inputMethodAt: url) } }
        files = UserFiles(requester: requester, staging: staging, folders: DefaultsFolderMemory(), model: model,
                          punctuationDefaults: AppResources.punctuationDefaults(arguments: arguments),
                          packApplication: application,
                          appVersion: infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
                          hasTranslator: LearningController.hasTranslator(host: host, application: application),
                          hasRecognizer: VoiceController.hasRecognizer(host: host, application: application),
                          openPane: { NSWorkspace.shared.open($0) },
                          updates: updates, guide: guide, diagnostics: diagnostics,
                          trials: ModelTrials.programs(of: application),
                          // The skins are the input method's own tool's work; none with the fake
                          // backend, whose window reads and writes nothing of the user's.
                          skinTool: fake != nil ? FakeSkinTool() : host.flatMap { ProcessHelperTool.skin(inputMethod: $0.url) },
                          schemeTool: fake != nil ? FakeSchemeTool() : host.flatMap { ProcessHelperTool.scheme(inputMethod: $0.url) },
                          // Which Traditional data the input method has: its own manifest (with the
                          // fake backend, or without an input method around this program: all of it).
                          inputData: inputData,
                          // The tables' files: none with the fake backend (its panels show the settings only).
                          tableTool: fake != nil ? nil : host.flatMap { ProcessHelperTool.table(inputMethod: $0.url) },
                          zhuyinLayouts: AppResources.zhuyinLayouts(arguments: arguments, inputMethod: host?.url),
                          mcpProgram: fake != nil ? McpProgram.samplePath : host.map { McpProgram.path(inInputMethodAt: $0.url) })
        // The switch keys move the language or method in use: the input method says so.
        if let host { files.input.follow(inputMethod: host.bundleIdentifier) }
        // No check of the language packs or of the application's version in the window the installer
        // opens (--guide).
        files.packs.opened(arguments: arguments)
        files.updates.opened(arguments: arguments)
        router = Router(initial: guide.initialPage(arguments: arguments))
        localizer = Localizer(directory: AppResources.stringsDirectory(arguments: arguments))
        localizer.follow(model)
    }

    /// What "Export Diagnostics…" asks when clicked: the system's facts, whether the input method
    /// runs, and where it keeps its data (its own answer, else its preferences' pointer).
    private static func gatherDiagnostics(requester: any ControlRequester,
                                          host: InputMethodHost?) -> @MainActor () async -> DiagnosticsInput {
        return {
            let facts = SystemFacts.diagnostics(settingsBundle: .main, host: host)
            var answered: DataFolderInfo?
            if let transport = requester as? any DataFolderTransport {
                answered = try? await DataFolderClient(transport: transport, timeout: 5).query()
            }
            return DiagnosticsAssembly.input(
                facts: facts, answered: answered, pointer: host.flatMap(SystemFacts.dataFolderPointer),
                inputSource: host.map { SystemInputSources.state(bundleIdentifier: $0.bundleIdentifier) } ?? .unknown,
                running: host.map { !NSRunningApplication.runningApplications(withBundleIdentifier: $0.bundleIdentifier).isEmpty },
                now: Date())
        }
    }
}

/// What UpdateController asks of the system: the package is opened with the system's Installer, as
/// a double click opens it. The user goes through it and gives the password there.
@MainActor
enum SystemInstaller {
    static let application = URL(fileURLWithPath: "/System/Library/CoreServices/Installer.app", isDirectory: true)

    static func open(_ package: URL) async -> Bool {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.addsToRecentItems = false
        return await withCheckedContinuation { continuation in
            NSWorkspace.shared.open([package], withApplicationAt: application, configuration: configuration) { _, error in
                continuation.resume(returning: error == nil)
            }
        }
    }
}

/// What InputMethodStarter asks of the system.
@MainActor
enum InputMethodSystem {
    static func starter(for host: InputMethodHost) -> InputMethodStarter {
        InputMethodStarter(
            host: host,
            isRunning: { !NSRunningApplication.runningApplications(withBundleIdentifier: host.bundleIdentifier).isEmpty },
            open: { url in
                // The input method shows no window: nothing is activated, no second instance.
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = false
                configuration.createsNewApplicationInstance = false
                configuration.addsToRecentItems = false
                configuration.promptsUserIfNeeded = false
                return await withCheckedContinuation { continuation in
                    NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
                        continuation.resume(returning: error?.localizedDescription)
                    }
                }
            })
    }
}

/// Owns everything the window needs (so the model the quit saves is the model the window edits:
/// there is no assignment to forget), and saves what is not saved yet before quitting or closing
/// the last window: the debounce must never cost the user an edit. `--selftest` drives this same
/// object (`applicationShouldTerminate` with a pending edit).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let context: AppContext
    /// How the delayed answer to `applicationShouldTerminate` is given (the selftest records it
    /// instead of ending the process).
    var replyToTerminate: @MainActor (NSApplication) -> Void = { $0.reply(toApplicationShouldTerminate: true) }

    init(arguments: [String]) {
        context = AppContext(arguments: arguments)
        super.init()
    }

    override convenience init() { self.init(arguments: CommandLine.arguments) }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Folders of the staging area that a run which did not end normally left behind (older than a
    /// day) are removed when the app starts (not by `AppContext`: the selftest makes contexts too).
    func applicationDidFinishLaunching(_ notification: Notification) {
        let staging = context.files.staging
        Task.detached(priority: .utility) { staging.removeStale() }
    }

    /// The staged copies of this run go with it (an import or export still waiting has failed).
    func applicationWillTerminate(_ notification: Notification) {
        context.files.staging.discardAll()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let reply = replyToTerminate
        let waits = context.model.finishBeforeQuit { reply(sender) }
        return waits ? .terminateLater : .terminateNow
    }
}

struct ZhiyiSettingsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        let context = delegate.context
        Window(context.localizer.tr("window.title"), id: "settings") {
            SettingsRootView(model: context.model, router: context.router, text: context.localizer, files: context.files,
                             inputMethod: context.inputMethod)
                .task {
                    // As the Windows program when it starts: what an update left behind (it may open
                    // the Updates page), and the check once the configuration says to.
                    context.files.updates.open(context.model, router: context.router)
                    // And the check of the installed language packs, under the same setting (none in
                    // the window the installer opens: AppContext).
                    context.files.packs.checkWhenOpened(context.model)
                    // The interface language follows ui.language (Localizer.follow, set up by
                    // AppContext), also for a configuration that arrives by itself.
                    await context.model.load()
                    await context.model.takeHandEdits()
                    // Also when the load failed: the first snapshot of an input method that starts
                    // later is the load (ConfigModel.receive).
                    await context.model.observeBackend()
                }
                // As the Windows program when it starts: the built-in language packs are copied to
                // the data folder, and what is installed is read. Without an answer from the input
                // method nothing happens; the Learning page tries again.
                .task { await context.files.packs.load() }
                // 混输's place in the lists depends on what 高级模型 has.
                .task { await context.files.advanced.refresh() }
        }
        .defaultSize(width: 860, height: 600)
    }
}
