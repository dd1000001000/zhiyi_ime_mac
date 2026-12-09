// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The lifecycle of the input method process (mac/ime/README.md, "Thread model"):
//   launch:    the engine service starts, THEN its settings callback is set (inside ServiceHost.start),
//              THEN the IMKServer is created, so no controller exists before the engine is up.
//   SIGTERM / SIGINT: a dispatch signal source on the main queue asks NSApp to terminate.
//   terminate: take the menu bar button away, close every adapter (ends compositions and
//              sessions), then the engine's exit
//              sequence (flush learning, wait for a reload, fsync): blocking and idempotent.
//              Then (applicationWillTerminate) the wait for a context model that is still loading
//              (ProcessExit.swift), before NSApplication calls exit().
// There are no periodic timers while nothing is shown: the one-second save and the other upkeep run
// on the service's own threads. No CGEventTap, no NSEvent monitor: the input method works from what
// IMK delivers, from the system's notifications (SystemEvents.swift, MenuBar.swift), while one of
// its windows is on screen or voice input runs from asking the application (InputAdapter's timers),
// and while the menu bar button is shown from looking at the Caps Lock and the engine
// (MenuBarIndicator).

import AppKit
import Foundation
import InputMethodKit
import ZhiyiBridge

/// What differs when the lifecycle is tested (`--selftest-lifecycle`): the real launch and exit
/// steps run, without the IMKServer (nothing registers with the system as an input method).
struct LaunchOptions {
    var dataDirectory: URL?
    var createsServer = true
    /// ServiceHost.controlChannel: set by main.swift for the input method only.
    var controlChannel = ""
    /// ServiceHost.voiceDevices: set by main.swift for the input method only.
    var voiceDevices: ZYBVoiceDevices?
    /// Shows the box of a failed start (title, text). Set by main.swift for the input method only:
    /// the self-tests put nothing on the screen.
    var showStartFailure: (@MainActor (String, String) -> Void)?
    /// The menu bar button's item, input source and Caps Lock. Set by main.swift for the input
    /// method only: the self-tests put nothing in the menu bar.
    var menuBar: (@MainActor (ServiceHost) -> MenuBarDevices)?
    /// Called on the main thread once the service runs, with the environment of the process.
    var afterLaunch: (@MainActor (AppEnvironment) -> Void)?

    init() {}
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let identity: ProductIdentity
    private let options: LaunchOptions
    private var environment: AppEnvironment?
    // The IMKServer must stay alive as long as the process serves input.
    private var imkServer: IMKServer?
    private var signalSources: [DispatchSourceSignal] = []
    private var systemEvents: SystemEventObserver?
    private var screenEvents: MenuBarScreenObserver?

    init(identity: ProductIdentity, options: LaunchOptions = LaunchOptions()) {
        self.identity = identity
        self.options = options
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A kill without notice would skip the flush: the system must not do it for an idle
        // background process.
        ProcessInfo.processInfo.disableSuddenTermination()
        ProcessInfo.processInfo.disableAutomaticTermination("the input method flushes learning on exit")

        let host = ServiceHost(identity: identity, dataDirectory: options.dataDirectory)
        host.controlChannel = options.controlChannel
        host.voiceDevices = options.voiceDevices
        let environment = AppEnvironment(identity: identity, host: host)
        host.onSettingsChange = { [weak environment] json in environment?.applyRuntimeConfig(json) }
        // A start that is tried again later (a failed launch) loads the settings the same way.
        host.onStarted = { [weak environment] in environment?.loadConfiguration() }
        if let show = options.showStartFailure {
            Self.reportStartFailures(of: host, title: identity.displayName, show: show)
        }
        // The message "failed to start" is due again after each failed retry.
        host.onRetryFailed = { [weak environment] in environment?.registry.startFailureReported = false }
        host.start()
        // A failed start is logged; the server is still created, every session answers nil and the
        // keys pass through. The process neither exits nor loops.
        AppEnvironment.current = environment
        self.environment = environment
        systemEvents = SystemEventObserver(center: NSWorkspace.shared.notificationCenter) {
            [weak environment] change in environment?.systemDidChange(change)
        }

        // Whether the engine started or not: the button says so.
        if let devices = options.menuBar {
            environment.installMenuBar(devices(host))
            screenEvents = MenuBarScreenObserver(workspace: NSWorkspace.shared.notificationCenter,
                                                 application: .default) {
                [weak environment] change in environment?.menuBar?.screenDidChange(change)
            }
        }

        if options.createsServer {
            imkServer = IMKServer(name: identity.connectionName, bundleIdentifier: identity.bundleIdentifier)
        }
        installSignalHandlers()
        Log.info("the input method is up")
        options.afterLaunch?(environment)
    }

    /// Every failed start of `host` is shown once, as the Windows server's box
    /// (StartFailureReporter). Called before the first start; keeps the `onStarted` that is set.
    static func reportStartFailures(of host: ServiceHost, title: String,
                                    show: @escaping @MainActor (String, String) -> Void) {
        let reporter = StartFailureReporter { show(title, $0.message(chinese: systemPrefersChinese())) }
        host.onStartFailed = { reporter.failed($0) }
        let started = host.onStarted
        host.onStarted = {
            reporter.started()
            started?()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        systemEvents?.stop()
        screenEvents?.stop()
        environment?.menuBar?.stop()
        environment?.closeAllAdapters()
        environment?.host.stop()
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        // NSApplication calls exit(0) after this.
        ProcessExit.prepare(status: 0)
    }

    private func installSignalHandlers() {
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated { NSApp.terminate(nil) }
            }
            source.resume()
            signalSources.append(source)
        }
    }
}
