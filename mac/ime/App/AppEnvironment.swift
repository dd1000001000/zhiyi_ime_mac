// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What every input controller of the process shares: the service, the one candidate window, the one
// state indicator, the one menu bar button, the registry that says which adapter owns them, and the
// current settings. Made by the AppDelegate before the IMKServer exists, so a controller always
// finds it.

import AppKit
import Foundation

@MainActor
final class AppEnvironment {
    /// Set once, on the main thread, before the IMKServer is created.
    static var current: AppEnvironment?

    let identity: ProductIdentity
    let host: ServiceHost
    let registry = ActiveAdapterRegistry()
    let window: any ConfigurableCandidateWindow
    let indicator: any StatusIndicator
    /// The window of 改错.
    let correction: (any CorrectionWindow)?
    /// What the keyboard says is held, for a voice key whose release never came.
    private let modifierState: @MainActor () -> ModifierFlags
    /// How many mouse buttons were pressed since the login: Shift with a click is no tapped Shift.
    private let mouseClicks: @MainActor () -> UInt32
    /// Where the pointer is, for the language notice of an application that does not say where its caret is.
    private let pointer: @MainActor () -> CGPoint?
    private(set) var settings = AppSettings()
    private var themes = ThemeCatalog()
    /// The menu bar button; nil unless `installMenuBar` was called.
    private(set) var menuBar: MenuBarIndicator?

    private struct WeakAdapter {
        weak var adapter: InputAdapter?
    }
    private var adapters: [WeakAdapter] = []

    init(identity: ProductIdentity, host: ServiceHost,
         window: any ConfigurableCandidateWindow = PanelCandidateWindow(),
         indicator: any StatusIndicator = PanelStatusIndicator(),
         correction: (any CorrectionWindow)? = CorrectionPanel(),
         modifierState: @escaping @MainActor () -> ModifierFlags = {
             ModifierFlags(rawValue: NSEvent.modifierFlags.rawValue)
         },
         mouseClicks: @escaping @MainActor () -> UInt32 = {
             [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown].reduce(0) {
                 $0 &+ CGEventSource.counterForEventType(.combinedSessionState, eventType: $1)
             }
         },
         pointer: @escaping @MainActor () -> CGPoint? = { NSEvent.mouseLocation }) {
        self.identity = identity
        self.host = host
        self.window = window
        self.indicator = indicator
        self.correction = correction
        self.modifierState = modifierState
        self.mouseClicks = mouseClicks
        self.pointer = pointer
        host.setCorrectionWindow(correction)
    }

    /// The themes and the settings of a running service, applied to the window. Called after
    /// `start` and from `configDidChange`.
    func loadConfiguration() {
        themes = loadThemeCatalog(dataDirectory: host.dataDirectory)
        applyRuntimeConfig(host.runtimeConfigJSON)
    }

    func applyRuntimeConfig(_ json: String) {
        settings = host.appSettings(runtimeJSON: json)
        window.setMixedTexts(settings.mixedTexts)
        window.configure(style: settings.style, catalog: themes.overlaid(with: settings.colorSchemes))
        for entry in adapters { entry.adapter?.settingsDidChange() }
        // The input style, the shuangpin scheme and the language of the button's words.
        menuBar?.stateMayHaveChanged()
    }

    /// The 中 / 英 button of the menu bar over these devices, shown when this input method is the
    /// selected one.
    func installMenuBar(_ devices: MenuBarDevices) {
        let button = MenuBarIndicator(
            item: devices.item,
            source: devices.source,
            engine: BridgeMenuBarEngine(host: host, focused: { [weak self] in
                guard let self, settings.adapter.remembersPerApplication else { return nil }
                return focusedSession
            }),
            registry: registry,
            makeAdapter: { [weak self, host] in
                InputAdapter(sessionFactory: { host.makeSession() },
                             window: NoCandidateWindow(),
                             indicator: NoStatusIndicator(),
                             registry: ActiveAdapterRegistry(),
                             settings: { self?.settings.adapter ?? AdapterSettings() })
            },
            capsLock: devices.capsLock,
            appCommand: { [weak self] command in self?.performApplicationCommand(command) })
        menuBar = button
        button.refresh()
    }

    /// The session of the input box that has the focus.
    private var focusedSession: BridgeBackedSession? { registry.active?.session as? BridgeBackedSession }

    /// The menu commands that are the application's, not the engine's.
    func performApplicationCommand(_ command: MenuCommand) {
        switch command {
        case .exit:
            NSApp.terminate(nil)
        case .about:
            let status = focusedSession?.raw.status().imeStatus ?? host.currentStatus()
            AboutPanel.show(identity: identity, summary: status.map { host.summary(for: $0) } ?? "")
        case .settings:
            _ = SettingsLauncher.shared.open()
        default:
            break
        }
    }

    /// A new adapter for a controller: all of them share the window, the indicator and the
    /// registry; each makes its own session through the host.
    func makeAdapter() -> InputAdapter {
        let adapter = InputAdapter(
            sessionFactory: { [host] in host.makeSession() },
            window: window,
            indicator: indicator,
            registry: registry,
            settings: { [weak self] in self?.settings.adapter ?? AdapterSettings() },
            voiceKeys: host.makeVoiceKeys(),
            modifierState: modifierState,
            mouseClicks: mouseClicks,
            pointer: pointer)
        adapter.imeStatusDidChange = { [weak self] in self?.menuBar?.stateMayHaveChanged() }
        adapters.removeAll { $0.adapter == nil }
        adapters.append(WeakAdapter(adapter: adapter))
        return adapter
    }

    /// The user went elsewhere (SystemEvents.swift): the adapter that has the window closes what
    /// it shows.
    func systemDidChange(_ change: SystemChange) {
        registry.active?.systemDidChange(change)
    }

    func forget(_ adapter: InputAdapter) {
        adapters.removeAll { $0.adapter == nil || $0.adapter === adapter }
    }

    /// Ends every composition and every session: the first step of the exit.
    func closeAllAdapters() {
        let open = adapters.compactMap(\.adapter)
        adapters.removeAll()
        for adapter in open { adapter.close() }
        window.hide()
        indicator.hide()
        correction?.hide()
    }
}
