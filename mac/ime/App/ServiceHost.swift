// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The life of the engine service in this process, as ServerApp::initialize / finalize have it:
// `start` once at launch (loads the dictionaries: some hundred milliseconds, never from a key
// handler), `stop` once at exit (flushes learning, waits for a reload, fsyncs; idempotent), and in
// between the sessions the controllers ask for. The service's own threads (save worker, dictionary
// monitor, phrase watcher, log maintenance, settings writer) are inside the bridge; the shell has
// no thread of its own, and its only timers are the adapter's while voice input is in use.
//
// The engine can also be lost while it runs: a data folder move after which it starts neither on
// the new folder nor on the old one (ZYBService.engineLost). `makeSession()` sees that, treats it as
// a failed start and tries again at once, then every `retryInterval` as below.
//
// A failed start leaves the process up: `makeSession()` answers nil, so every key passes through
// to the application, and the controller shows a message (`takeFailureNotice`); what failed goes
// to `onStartFailed`, for the box of the Windows server (StartFailureAlert). It is not final:
// the data folder may have been missing or half copied at launch. The next `makeSession()` after
// `retryInterval` starts the engine again (a start takes some hundred milliseconds, so not on every
// key), says so again if it fails, and typing works from the moment it succeeds.

import Foundation
import ZhiyiBridge

@MainActor
final class ServiceHost {
    enum State: Equatable {
        case idle
        case running
        /// `start` failed; the process still serves IMK, with every key passed through.
        case failed
        case stopped
    }

    /// What a session is created with: every bit the shell implements, as
    /// the Windows text service sends all of its own (tsf/src/text_service_session.cpp). The
    /// refresh after `candidatesDidChange` (the background sentence, a reload) and the next words.
    /// The two voice bits are added with voice devices (`capabilities`). The expanded panel of the
    /// horizontal layout (issue #69): the candidate window draws it and sends its clicks, button
    /// and wheel steps (PanelCandidateWindow.supportsExpandedPanel). PR #88: the composition-only
    /// answers (Shift+letter English without words, Zhuyin's shut list) show no window (MarkedTextBuilder). The long
    /// text of a line of 混输, and 改错 (InputAdapter, CorrectionPanel). Issue #103: a sentence whose words are
    /// edited, with its line in the window; the adapter sends the key ups that end a held Up. Issue
    /// #115: what is typed goes in when another method is chosen (StatusOutput.committed).
    static let clientCapabilities: ZYBClientCapabilities = [
        .segmentedSelection, .segmentedPreeditPresentation, .candidateRefresh, .nextWords,
        .auxCode, .longContext, .expandedPanel, .nextWordKeys, .compositionOnly,
        .longText, .correction, .wordEditing, .methodCommit,
    ]

    let identity: ProductIdentity
    /// The read-only folder with the dictionaries.
    let dataDirectory: URL
    private let service = ZYBService()
    private(set) var state = State.idle
    private(set) var startFailure: String?
    private var failureNoticePending = false
    /// How long after a failed start the next `makeSession()` may try again.
    let retryInterval: TimeInterval
    private let clock: @MainActor () -> TimeInterval
    private var lastAttempt: TimeInterval?
    private var lastParameters: (userDataDirectory: String?, backgroundWorkers: Bool, backgroundRefresh: Bool) =
        (nil, true, true)
    private(set) var startAttempts = 0
    /// What the last attempt passed to the bridge (the first start and every retry): the
    /// self-test checks the background workers the next words need from it (the bridge tells no
    /// session's usable capabilities).
    private(set) var lastConfiguration: ZYBServiceConfiguration?
    /// The control channel the engine listens on for the settings program (ZYBServiceConfiguration
    /// controlChannel; needs background workers). Empty (default): none. Only the input method
    /// itself sets it (main.swift through LaunchOptions): the self-tests must not bind the socket of
    /// the user's temporary folder.
    var controlChannel = ""
    /// What voice input records with, asks the system and shows (ZYBSystemVoiceDevices, or a
    /// test's). nil (default): no voice input. Set before `start`. Only the input method itself
    /// sets the system's (main.swift through LaunchOptions): the self-tests and headless runs
    /// must never reach a microphone or show the voice bar.
    var voiceDevices: ZYBVoiceDevices?
    /// Changes the configuration of a start before it is used: test programs only.
    var configureForTesting: ((ZYBServiceConfiguration) -> Void)?

    /// The window in which a model plugin is allowed to run; the engine asks through the bridge.
    let pluginConfirmation = PluginConfirmation()

    /// Shows 改错 in `window` (nil: nowhere, and 改错 does nothing). Before or after `start`.
    func setCorrectionWindow(_ window: (any CorrectionWindow)?) {
        correctionPanel = window.map { BridgeCorrectionPanel(window: $0, service: service) }
        service.correctionPanel = correctionPanel
    }
    /// The service holds it weakly.
    private var correctionPanel: BridgeCorrectionPanel?

    /// What this host's sessions are created with.
    var capabilities: ZYBClientCapabilities {
        voiceDevices == nil ? Self.clientCapabilities
                            : Self.clientCapabilities.union([.voiceInput, .voiceKey])
    }

    /// The voice key for one controller; nil without voice input.
    func makeVoiceKeys() -> VoiceKeys? {
        voiceDevices == nil ? nil : BridgeVoiceKeys(ZYBVoiceKeys(service: service))
    }

    /// Called after every start that worked (the first one and a retry): the settings and themes
    /// of the running service are read then.
    var onStarted: (@MainActor () -> Void)?
    /// Called after a retry that failed: the message is due again.
    var onRetryFailed: (@MainActor () -> Void)?
    /// Called after every start that failed, with what the box of the Windows server names.
    var onStartFailed: (@MainActor (StartFailure) -> Void)?

    /// Called on the main thread with the new runtime JSON after the settings were applied.
    var onSettingsChange: (@MainActor (String) -> Void)?

    /// `dataDirectory`: the folder of the bundle's data unless a command line option names
    /// another (--selftest and --headless-typing only).
    init(identity: ProductIdentity, dataDirectory: URL? = nil, retryInterval: TimeInterval = 10,
         clock: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.identity = identity
        self.dataDirectory = dataDirectory ?? identity.bundledDataDirectory()
        self.retryInterval = retryInterval
        self.clock = clock
    }

    var isRunning: Bool { state == .running }

    /// Starts the engine. `userDataDirectory` nil: `~/Library/Application Support/<name>/`
    /// (under ZHIYI_HOME instead of the home folder when that is set). `backgroundRefresh`: the
    /// continuation and next-words workers (the input method always runs them; a caller that
    /// drains no main queue, such as a headless run, may want the model's page synchronously).
    @discardableResult
    func start(userDataDirectory: String? = nil, backgroundWorkers: Bool = true,
               backgroundRefresh: Bool = true) -> Bool {
        guard state == .idle || state == .stopped || state == .failed else { return state == .running }
        lastParameters = (userDataDirectory, backgroundWorkers, backgroundRefresh)
        lastAttempt = clock()
        startAttempts += 1
        let configuration = ZYBServiceConfiguration()
        configuration.dataDirectory = dataDirectory.path
        configuration.userDataDirectory = userDataDirectory
            ?? ZYBService.defaultUserDataDirectory(named: identity.appSupportDirectory)
        configuration.runsBackgroundWorkers = backgroundWorkers
        configuration.controlChannel = controlChannel
        configuration.voiceDevices = voiceDevices
        // The continuation and next-words workers, as zhiyi-server always runs them. Without
        // them the bridge drops the refresh and next-words bits of every session. With laya.rank,
        // laya.compose and laya.next_words off (the default of a package without the model) they
        // compute nothing.
        configuration.backgroundRefresh = backgroundRefresh
        configureForTesting?(configuration)
        lastConfiguration = configuration
        do {
            try service.start(configuration: configuration)
        } catch {
            state = .failed
            startFailure = (error as NSError).localizedDescription
            failureNoticePending = true
            Log.error("the engine did not start", detail: startFailure)
            onStartFailed?(StartFailure(error: error as NSError))
            return false
        }
        // The runtime JSON is what the window and the adapter read; it changes only through this
        // callback (the bridge calls it on the main queue, never from inside another call).
        service.configDidChange = { [weak self] json in
            MainActor.assumeIsolated { self?.onSettingsChange?(json) }
        }
        service.pluginQuestionHandler = { [weak self] question, answer in
            MainActor.assumeIsolated {
                guard let self else { return answer(false) }
                self.pluginConfirmation.ask(ServiceHost.text(of: question)) { answer($0) }
            }
        }
        service.pluginQuestionWithdrawn = { [weak self] in
            MainActor.assumeIsolated { self?.pluginConfirmation.withdraw() }
        }
        state = .running
        startFailure = nil
        failureNoticePending = false
        Log.info("the engine started")
        onStarted?()
        return true
    }

    /// The exit sequence of the engine. Blocks; idempotent. Sessions must be closed first (the
    /// bridge ends the remaining ones anyway).
    func stop() {
        guard state == .running else {
            if state != .stopped { state = .stopped }
            return
        }
        service.configDidChange = nil
        service.pluginQuestionHandler = nil
        service.pluginQuestionWithdrawn = nil
        pluginConfirmation.withdraw()
        service.stop()
        state = .stopped
        Log.info("the engine stopped")
    }

    /// A session for one controller, which tells it the application (issue #134); nil when the engine is not running.
    func makeSession() -> BridgeSession? {
        noticeLostEngine()
        if state == .failed, lastAttempt.map({ clock() - $0 >= retryInterval }) ?? true {
            Log.info("the engine start is tried again")
            if !start(userDataDirectory: lastParameters.userDataDirectory,
                      backgroundWorkers: lastParameters.backgroundWorkers,
                      backgroundRefresh: lastParameters.backgroundRefresh) {
                onRetryFailed?()
            }
        }
        guard state == .running,
              let raw = service.createSession(capabilities: capabilities) else {
            return nil
        }
        return BridgeBackedSession(raw)
    }

    /// A session that only reads and switches the shared states, for the menu bar button. nil while
    /// there is no engine; unlike `makeSession()` it never starts one.
    func makeStatusSession() -> BridgeBackedSession? {
        guard state == .running, !service.engineLost,
              let raw = service.createSession(capabilities: []) else { return nil }
        return BridgeBackedSession(raw)
    }

    private static func text(of question: ZYBPluginQuestion) -> PluginQuestionText {
        PluginQuestionText(
            title: question.title, message: question.message,
            signature: PluginQuestionText.signatureLine(
                state: question.signatureState, signer: question.signer, team: question.team,
                quarantined: question.quarantined, chinese: question.chinese),
            allow: question.chinese ? "允许" : "Allow", refuse: question.chinese ? "不允许" : "Don't Allow")
    }

    /// The bridge has no engine although this says running (a data folder move that failed twice):
    /// a failed start, to be tried again by the caller at once.
    private func noticeLostEngine() {
        guard state == .running, service.engineLost else { return }
        state = .failed
        startFailure = "The engine did not start again after the data folder was moved."
        failureNoticePending = true
        lastAttempt = nil
        Log.error("the engine was lost", detail: startFailure)
    }

    /// For --selftest: the engine ends as after such a move.
    func loseEngineForTesting() { service.loseEngineForTesting() }

    /// True once after a failed start: the controller shows the message then.
    func takeFailureNotice() -> Bool {
        defer { failureNoticePending = false }
        return failureNoticePending
    }

    // MARK: Settings and menu

    var runtimeConfigJSON: String { service.runtimeConfigJSON }

    var uiLanguageIsChinese: Bool {
        isRunning ? service.uiLanguageIsChinese : systemPrefersChinese()
    }

    /// The settings the shell works with: the runtime JSON, and what the engine says it wants of
    /// the text before the caret (context_budget.h: more than the JSON's model switches say).
    func appSettings(runtimeJSON: String) -> AppSettings {
        var settings = AppSettings(runtimeJSON: runtimeJSON, uiLanguageIsChinese: uiLanguageIsChinese)
        if isRunning {
            settings.adapter.contextReadUnits = service.contextReadUnits
            settings.adapter.voicePluginChosen = service.voicePluginChosen
            settings.adapter.showsNextWords = service.nextWordsWanted
            settings.adapter.autoPairWanted = service.autoPairWanted
            settings.adapter.caretBeforeWanted = service.caretBeforeWanted
            settings.adapter.mixedContextReadUnits = service.contextReadUnits(mixedTyping: true)
            settings.adapter.afterCaretUnits = service.textAfterCaretUnits(mixedTyping: false)
            settings.adapter.mixedAfterCaretUnits = service.textAfterCaretUnits(mixedTyping: true)
            settings.adapter.correction = CorrectionLimits(service.correctionLimits)
            settings.mixedTexts = mixedTexts(settings.uiTable)
        }
        return settings
    }

    private var loadedTexts: (table: String, texts: CandidateMixedTexts)?

    /// The words of the candidate window for 混输, from data/ui.<table>.json.
    private func mixedTexts(_ table: String) -> CandidateMixedTexts {
        if let loadedTexts, loadedTexts.table == table { return loadedTexts.texts }
        let texts = loadMixedTexts(dataDirectory: dataDirectory, table: table)
        loadedTexts = (table, texts)
        return texts
    }

    func menuItems(for status: ZYBImeStatus, includeSettings: Bool = false) -> [ZYBMenuItem] {
        guard isRunning else { return [] }
        return service.menuItems(for: status, includeSettings: includeSettings)
    }

    func summary(for status: ZYBImeStatus) -> String {
        isRunning ? service.summary(for: status) : ""
    }

    /// The switch states now, through a session that is made for this one call: for the menu of a
    /// controller that has no session (yet).
    func currentStatus() -> ZYBImeStatus? {
        guard isRunning, let raw = service.createSession(capabilities: []) else { return nil }
        defer { raw.end() }
        return raw.status().imeStatus
    }
}

extension StartFailure {
    /// A start error of the bridge.
    init(error: NSError) {
        let step = (error.userInfo[ZYBStartStepErrorKey] as? NSNumber)?.intValue ?? 0
        self.init(step: StartStep(rawValue: step) ?? .other,
                  errorCode: (error.userInfo[NSUnderlyingErrorKey] as? NSError)?.code ?? 0,
                  paths: error.userInfo[ZYBStartPathsErrorKey] as? [String] ?? [],
                  reason: error.localizedDescription,
                  chineseReason: StartFailure.chinese(reason: error.localizedDescription))
    }
}
