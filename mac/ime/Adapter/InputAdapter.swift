// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// CONTRACT FILE: the public surface of the adapter, which the controller (App/) calls
// and the tests drive. The helpers are in ModifierTracker, MarkedTextBuilder,
// ContextReader (with CaretLocator) and ActiveAdapterRegistry, next to this file.
//
// One InputAdapter per input controller (IMKInputController instance). It holds the engine
// session of its controller, the composition state of that client, and works only through
// BridgeSession, TextClient, CandidateWindow and StatusIndicator, so that it runs in tests with
// fakes. It never imports AppKit or InputMethodKit.
//
// The behaviour is specified in mac/ime/README.md: "Key model" and "Composition model".

import CoreGraphics
import Foundation

/// What the adapter reads of the settings. The App fills it from the runtime config JSON and
/// again after every `configDidChange`.
struct AdapterSettings: Equatable, Sendable {
    /// style.preedit_type: "composition" (the display preedit is the marked text, the default) or
    /// "preview" (the converted prefix and the highlighted candidate). cxxime::Config also has
    /// `inline_preedit`, which is always true and not a setting.
    var preeditType = "composition"
    /// How many UTF-16 units before the caret are read before a key that may start text input
    /// (`ZYBService.contextReadUnits`, context_budget.h: for the model, a plugin or the offline
    /// translator). 0: no text is read; the input box is reported to the engine all the same.
    var contextReadUnits = 0
    /// A voice plugin is chosen (`ZYBService.voicePluginChosen`): a voice key press that may start
    /// a recording reads the text before the caret for it.
    var voicePluginChosen = false
    /// voice.text_in_box (issue #117): the text while speaking is shown in the input box, not on the
    /// voice bar.
    var voiceTextInBox = false
    /// The engine may answer a commit with a page of next words (laya.next_words, the switch of the
    /// built-in model and a next-words plugin alike, issue #95; `ZYBService.nextWordsWanted`):
    /// after a commit that leaves no composition the adapter waits for the engine's
    /// `candidatesDidChange` and shows the page then (README "Composition model" 9).
    var showsNextWords = false
    /// Tell the engine the program the input goes to (privacy.collect_input; off by default).
    var reportsInputTarget = false
    /// Interface language of the text by the caret (a failed start).
    var uiLanguageIsChinese = true
    /// style.pinyin_in_candidates: the window shows the preedit line above the candidates in
    /// Chinese mode too (MarkedTextBuilder.present).
    var pinyinInCandidates = false
    /// Issue #63, punctuation.auto_pair (`ZYBService.autoPairWanted`): a key that types a symbol
    /// reads the characters on both sides of the caret, so that the engine can pair it.
    var autoPairWanted = false
    /// engine.auto_space with English among learning.space_languages
    /// (`ZYBService.caretBeforeWanted`): a letter that starts a composition sends the character
    /// before the caret, so that the engine can put a space before an English word.
    var caretBeforeWanted = false
    /// The same as `contextReadUnits` and `caretBeforeWanted` while 混输 is typed (`methods.mixed.space`).
    var mixedContextReadUnits = 0
    var mixedCaretBeforeWanted = false
    /// How many units after the caret are read with the text before it, for 高级模型 (0: none), and
    /// the same while 混输 is typed.
    var afterCaretUnits = 0
    var mixedAfterCaretUnits = 0
    /// 改错: its shortcut (`shortcuts.correct`; nil: none) and how much text it reads.
    var correctionShortcut: KeyShortcut?
    var correction = CorrectionLimits()
    /// The Shift or Control keys that pick the second and the third candidate
    /// (`shortcuts.select_second_third`), and how long one is held at most to be a tap
    /// (`shortcuts.hold_ms`, seconds).
    var selectKeys: [UInt32] = []
    var holdLimit: TimeInterval = 0.4
    /// style.language_notice (issue #128): the language just switched to is shown by the caret, for
    /// `languageNoticeTime` seconds (style.language_notice_ms).
    var languageNotice = false
    var languageNoticeTime: TimeInterval = 0.8
    /// languages.memory_scope "app" (issue #134): every application has an input state of its own.
    var remembersPerApplication = false

    init() {}
}

@MainActor
final class InputAdapter {
    init(sessionFactory: @escaping BridgeSessionFactory,
         window: CandidateWindow,
         indicator: StatusIndicator,
         registry: ActiveAdapterRegistry,
         settings: @escaping @MainActor () -> AdapterSettings,
         clock: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         voiceKeys: VoiceKeys? = nil,
         voiceTimers: @escaping VoiceTimerFactory = { RunLoopVoiceTimer(interval: $0, action: $1) },
         modifierState: (@MainActor () -> ModifierFlags)? = nil,
         mouseClicks: (@MainActor () -> UInt32)? = nil,
         pointer: (@MainActor () -> CGPoint?)? = nil,
         watchTimers: @escaping VoiceTimerFactory = { RunLoopVoiceTimer(interval: $0, action: $1) }) {
        self.sessionFactory = sessionFactory
        self.window = window
        self.indicator = indicator
        self.registry = registry
        self.settings = settings
        self.clock = clock
        self.voiceKeys = voiceKeys
        self.voiceTimers = voiceTimers
        self.modifierState = modifierState
        self.mouseClicks = mouseClicks
        self.pointer = pointer
        self.watchTimers = watchTimers
    }

    /// How often the application is looked at while the candidate window or the next words are on
    /// screen (README "Closing without a key").
    static let watchInterval: TimeInterval = 0.1
    /// How many looks the watch goes on after it took the window of a composition down, to bring
    /// it back when the application agrees with the composition again (5 s).
    static let watchReturnLooks = 50

    /// How often voice input is asked where it is while it records or recognizes (as the Windows
    /// text service), and the voice key's tick while a held modifier may start or end a recording.
    static let voicePollInterval: TimeInterval = 0.1
    static let voiceTickInterval: TimeInterval = 0.03

    /// A Shift / Ctrl / Option press that lasts longer than this is not a tap (mac/ime/README.md, "Key model").
    static let tapTimeLimit: TimeInterval = 0.5

    // MARK: State (read by tests and the controller)

    /// The adapter has marked text open in its client (the engine has a composition).
    private(set) var isComposing = false
    /// The window shows the next words (no marked text).
    private(set) var isPredicting = false
    /// A commit left no composition and the next words may still come (the engine computes them
    /// on a worker and says so with `candidatesDidChange`): the refresh is taken then. Ends with
    /// the next key, a close of the next words, and the deactivation.
    private(set) var isAwaitingNextWords = false {
        didSet { if !isAwaitingNextWords { awaitedAt = nil } }
    }
    /// The words of the open sentence are being edited (issue #103, `KeyOutput.sentence`).
    private(set) var editsSentence = false
    /// Voice input records or recognizes for this adapter, and it asks every 100 ms.
    var isVoiceActive: Bool { voicePoll != nil }
    /// The recognized text shown as marked text, not yet kept or deleted.
    private(set) var shownVoiceText: String? { didSet { shownVoiceSerial &+= 1 } }
    /// The text so far, shown as marked text while the user speaks (`voice.text_in_box`). It is not
    /// final: nothing keeps it.
    var liveVoiceText: String? { liveVoice?.text }
    /// The session, once made.
    var session: BridgeSession? { currentSession }
    /// The switch states of the last answer this adapter saw (nil before the first one). The menu
    /// marks its items from it; `menuStatus()` asks the engine instead.
    private(set) var lastImeStatus: ImeStatus? {
        didSet {
            if lastImeStatus != nil, lastImeStatus != oldValue { imeStatusDidChange?() }
        }
    }
    /// Told when `lastImeStatus` changes, for the menu bar button. It is called from inside a key:
    /// it must only take note.
    var imeStatusDidChange: (@MainActor () -> Void)?

    /// The states for the menu: asked of the engine now, else the last answer's.
    func menuStatus() -> ImeStatus? {
        if let session = currentSession {
            let answer = session.status()
            if answer.status == .ok {
                lastImeStatus = answer.imeStatus
                return answer.imeStatus
            }
        }
        return lastImeStatus
    }

    // MARK: Controller callbacks (IMKInputController)

    /// activateServer:. Claims the registry, makes the session if needed, focusIn, forgets the
    /// modifier state, resets the window placement.
    func activate(client: TextClient) {
        enterCall()
        defer { leaveCall() }
        isWindowHeldBack = false
        bind(client)
        if !isComposing { typedMayBeLogged = false }  // until the next key asks this box
        // A composition left from before (the controller is reused) that the application no
        // longer shows is ended here, not carried into the new focus; so are next words.
        endIfStale(client: client, hideWindow: true)
        settleVoiceText(client: client)
        closeNextWords(hideWindow: true)
        // A modifier that was down when the focus left may have left a tap pending.
        cancelPendingTap(settledTo: [])
        tracker.reset()
        lastImeStatus = nil
        lastCaretRect = nil
        window.resetPlacement()
        if let session = ensureSession(client: client) {
            tellApplication(session, client)  // a session kept from before too
            session.setPluginsAllowed(Self.allowsPlugins(client))
            if client.isSecureInputActive { reportPrivateBox() } else { leavePrivateBox() }
            let answer = session.focusIn()
            if answer.status == .ok { lastImeStatus = answer.imeStatus }
            if settings().reportsInputTarget, let app = client.bundleIdentifier {
                session.setInputTarget(app: app, windowTitle: "")
            }
        }
        restoreWindow(client: client)
    }

    /// deactivateServer:. Ends a composition as `commitComposition` does, focusOut, hides the
    /// window and the indicator, releases the registry and the window handlers.
    ///
    /// It does not claim the registry: the system may deactivate an old controller after it
    /// activated the new one, and the new one keeps the window then.
    func deactivate(client: TextClient) {
        enterCall()
        defer { leaveCall() }
        self.client = client
        autoPair = nil
        voiceUndoKey = nil
        typedMayBeLogged = false
        let ownsWindow = registry.active === self || registry.active == nil
        closeCorrection()
        // The recording was for the input box left; recognized text that is shown stays in it.
        endVoice(keepingTextIn: client)
        keptVoiceText = ""
        endCompositionWithCommit(client: client, hideWindow: ownsWindow)
        closeNextWords(hideWindow: ownsWindow)
        cancelPendingTap(settledTo: [])
        tracker.reset()
        if let session = currentSession { _ = session.focusOut() }
        endLanguageNotice()
        if ownsWindow {
            indicator.hide()
            window.hide()
        }
        stopWatch()
        releaseWindow()
        registry.release(self)
    }

    /// handle(_:client:) for a keyDown. Returns whether the key is consumed (the controller
    /// returns it): the whole key model of README "Key model". Rebinds the adapter to this client
    /// first, every time.
    func handleKeyDown(_ key: KeyInput, client: TextClient) -> Bool {
        enterCall()
        defer { leaveCall() }
        // A pair of symbols just typed is deleted whole only by the very next key (Windows: every
        // key takes the mark, `std::exchange(_autoPair, {})`).
        let pair = autoPair
        autoPair = nil
        // 1. Rebind. A key: the user is here, a window held back may show again.
        isWindowHeldBack = false
        bind(client)
        // Typing ends it. The auto-repeat of a held switch key is no typing.
        if !key.isRepeat { endLanguageNotice() }
        // A key that leaves the composition as it was (the engine rejects it) shows it too.
        defer { restoreWindow(client: client) }
        noteCapsLock(key.flags)
        // 2. Secure input: nothing reaches the engine. An open composition is dropped, not
        // committed: the client may be a password field by now, and a commit would insert the
        // text there and make the engine learn it.
        // Voice input is dropped whole: nothing is recorded or shown for a password field.
        // Asked at every key, whatever is switched on and in every language.
        if askWhetherPrivate(client) {
            voiceUndoKey = nil
            dropVoice(client: client)
            closeNextWords(hideWindow: true)
            abandonComposition(client: client, hideWindow: true)
            cancelPendingTap(settledTo: key.flags)
            reportPrivateBox()
            keptVoiceText = ""
            let wasOpen = closeCorrection()
            // The Esc that closed the window is not the application's too.
            if wasOpen, KeyMap.virtualKey(forKeyCode: key.keyCode) == VK.escape { return true }
            guard isCorrectionShortcut(key) else { return false }
            if !key.isRepeat, !wasOpen { tellCorrection(.privateBox, client: client) }
            return true
        }
        leavePrivateBox()
        // 3. The application moved or dropped the composition. Next words close when the
        // selection moved since they were shown (the key is then handled as usual).
        if endIfStale(client: client, hideWindow: true) { cancelPendingTap(settledTo: key.flags) }
        closeNextWordsIfSelectionMoved(client: client)
        // 改错: its shortcut, and the keys of its window.
        if correctionTakesKey(key, client: client) {
            voiceOtherKey()  // a voice modifier that is held is part of a combination now
            cancelPendingTap(settledTo: key.flags)
            return true
        }
        // The Backspace or Esc that deleted shown voice text is held: its auto-repeat deletes
        // nothing more (issue #64, Windows `_voiceUndoKey`). A new press, or any other key, ends
        // that.
        if let undoKey = voiceUndoKey {
            if key.isRepeat, KeyMap.virtualKey(forKeyCode: key.keyCode) == undoKey {
                cancelPendingTap(settledTo: key.flags)
                return true
            }
            voiceUndoKey = nil
        }
        // Recognized text that is shown: Backspace and Esc delete it, Enter keeps it (without a
        // new line, or a message being sent); any other key keeps it and goes on.
        settleVoiceText(client: client)
        if shownVoiceText != nil {
            let alone = key.flags.isDisjoint(with: [.shift, .control, .option, .command])
            let virtualKey = KeyMap.virtualKey(forKeyCode: key.keyCode)
            if alone, let virtualKey, virtualKey == VK.back || virtualKey == VK.escape {
                deleteVoiceText(client: client)
                voiceUndoKey = virtualKey
                cancelPendingTap(settledTo: key.flags)
                return true
            }
            commitVoiceText(client: client)
            if alone, virtualKey == VK.returnKey {
                cancelPendingTap(settledTo: key.flags)
                return true
            }
        }
        // Issue #63: Backspace right after a pair of symbols was typed, with the caret still
        // between its halves, deletes both; the engine is not asked (Windows `_delete_auto_pair`).
        if let pair, deleteAutoPair(pair, key: key, client: client) {
            cancelPendingTap(settledTo: key.flags)
            return true
        }
        // 4. Command: the engine has no such bit. Commit what is typed, let the key through. The
        // engine never sees the key, so next words are closed here, and it is told before the next
        // key that one passed (`tellEngineAKeyPassed`).
        if key.flags.contains(.command) {
            voiceOtherKey()
            closeNextWords(hideWindow: true)
            endCompositionWithCommit(client: client, hideWindow: true, checkStale: false)
            keyPassedEngine = true  // after the commit: the key came after what it committed
            cancelPendingTap(settledTo: key.flags)
            dropLiveText()  // the application would take it for typed text
            return false
        }
        // 5. A key the engine has no code for (keypad =, Eisu / Kana, the context menu key): like
        // Command, what is typed is committed first, or the application's insertText would
        // replace the marked text and the engine would keep a composition nobody shows.
        guard let virtualKey = KeyMap.virtualKey(forKeyCode: key.keyCode) else {
            voiceOtherKey()
            closeNextWords(hideWindow: true)
            endCompositionWithCommit(client: client, hideWindow: true, checkStale: false)
            keyPassedEngine = true
            cancelPendingTap(settledTo: key.flags)
            dropLiveText()
            return false
        }
        var modifiers = KeyMap.engineModifiers(for: key.flags)
        // The voice shortcut is read here, as the Windows text service reads it; any other key
        // makes a combination of a voice modifier that is held.
        if let voiceKeys {
            voiceKeys.candidatesToPick = hasCandidatesToPick
            let isVoiceKey = voiceKeys.keyDown(
                virtualKey, modifiers: modifiers, isRepeat: key.isRepeat, time: clock(),
                send: { self.sendVoiceKey($0) })
            updateVoiceTick()
            if isVoiceKey {
                cancelPendingTap(settledTo: key.flags)  // the Control of Control+; is no tap
                return true
            }
        }
        // Option+Left / Option+Right in pinyin: by a character. After the voice shortcut, which is
        // compared with the keys as they are pressed.
        // Not in 混输, whose line has keys of its own.
        if isComposing, let status = lastImeStatus, !status.mixedTyping,
           let move = KeyMap.characterMoveModifiers(
               virtualKey, modifiers, pinyin: status.inputMode == .pinyin && !status.zhuyin) {
            modifiers = move
        }
        pendingTap = nil  // a key between the modifier's down and up: not a tap
        // Next words still awaited may already be held by the engine: the worker stores them
        // before it notifies, and the notification waits for the main queue, which is running this
        // key (SessionManager::next_words_done). A main-row digit would then type a word nobody
        // saw (with Control in learning mode, its translation) and Esc would be eaten with nothing
        // shown. Before those keys, whatever their modifiers, the engine forgets them
        // (`clearComposition` also moves the generation, so a result still on the worker is
        // dropped too); the key then goes on as with nothing open. Before an auto-repeat it is
        // `commitComposition`, which with nothing composing commits nothing and drops them the
        // same way, but does not make the engine forget that the key is down: a held
        // learning-mode digit or switch key would else act again, or reach the application.
        if isAwaitingNextWords, !isPredicting, !isComposing,
           virtualKey == VK.escape || (0x30...0x39).contains(virtualKey),
           let session = currentSession {
            _ = key.isRepeat ? session.commitComposition() : session.clearComposition()
        }
        let contextRead = readContextIfStarting(virtualKey: virtualKey, modifiers: modifiers,
                                                client: client)
        let caret = caretText(virtualKey: virtualKey, modifiers: modifiers, contextRead: contextRead,
                              client: client)
        // The engine drops next words still being computed at this key down
        // (SessionManager::process_key): a refresh that comes later is not for this place. Shown
        // next words are the engine's to handle (a digit picks, Esc closes, any other key closes
        // them and goes on as usual).
        isAwaitingNextWords = false

        // A shortcut the engine did not see came before this key: it hears of it first.
        tellEngineAKeyPassed(before: virtualKey, flags: key.flags)

        // 6. The key up of the same key first (not for a repeat): the engine tells a held key
        // from a new press by it, and a non-modifier key code cancels a pending Shift / Ctrl tap.
        if !key.isRepeat {
            guard let up = send(engineKey(virtualKey, modifiers, isKeyUp: true), client: client)
            else { return false }
            if up.status == .ok { apply(up, client: client, lenient: true) }
        }
        // 7. The key down, with what was read around the caret.
        var downKey = engineKey(virtualKey, modifiers, isKeyUp: false)
        downKey.caret = caret
        downKey.isRepeat = key.isRepeat
        guard let down = send(downKey, client: client)
        else { return false }
        // A digit that picked no next word went on to the engine and the application: the engine
        // has seen a key since the shortcut (`tellEngineAKeyPassed`).
        // The same for an arrow key, Tab or Space the next words left to the application (issue #87).
        if !down.eaten, (0x30...0x39).contains(virtualKey) || Self.nextWordKeys.contains(virtualKey) {
            keyPassedEngine = false
        }
        // The engine could not use the key, or there is no engine. The engine's own "rejected
        // while composing" answer is eaten already (`down.eaten`). A failure of the bridge (an
        // exception it swallowed) is not: while marked text is open the key is eaten all the same,
        // because Return, Space or a letter that reaches the application with the composition
        // still shown sends or types the wrong thing. Esc still ends the composition, so that a
        // key that always fails cannot trap the user.
        guard down.status == .ok || down.status == .staleCandidate else {
            if down.eaten { return true }
            guard isComposing else {
                dropLiveText()
                return false
            }
            if virtualKey == VK.escape { abandonComposition(client: client, hideWindow: true) }
            return true
        }
        // 9. Apply the answer.
        apply(down, client: client, lenient: false)
        takeVoiceIfEnded(down)
        // The engine switched the shape / punctuation already; the key must not reach the
        // application whatever `eaten` says.
        if down.eaten || down.result == .toggleShape || down.result == .togglePunct { return true }
        // No key keeps the text shown while speaking: one the application gets finds none.
        dropLiveText()
        return false
    }

    /// handle(_:client:) for a flagsChanged event: feeds the modifier keys to the engine (a Shift
    /// or Ctrl tap, Caps Lock) and applies what it answers (a commit when a switch ends a
    /// composition). Always false: a modifier change is never consumed.
    func handleFlagsChanged(_ event: ModifierEvent, client: TextClient) -> Bool {
        enterCall()
        defer { leaveCall() }
        bind(client)
        noteCapsLock(event.flags)
        let previous = tracker.flags
        let change = KeyMap.modifierKeyChange(keyCode: event.keyCode, flags: event.flags,
                                              previous: previous)
        // A modifier going down is a key and forgets a pair just typed; its release is not (the
        // Shift of "(" comes up after the pair: Windows clears the mark in _ProcessKeyEvent, which
        // key ups do not reach).
        if change?.isDown != false || change?.kind == .capsLock { autoPair = nil }
        let lockChanged = tracker.capsLockChanged(to: event.flags)
        // The state after the event is recorded when this call ends: the tap cancel below looks
        // at the state before it.
        defer { tracker.record(event.flags) }
        guard let change else { return false }
        if change.isDown || change.kind == .capsLock { isWindowHeldBack = false }
        defer { restoreWindow(client: client) }  // does nothing for a release while held back
        if askWhetherPrivate(client) {
            dropVoice(client: client)
            reportPrivateBox()
            return false
        }
        leavePrivateBox()

        if endIfStale(client: client, hideWindow: true) { cancelPendingTap(settledTo: event.flags) }
        // A modifier or Caps Lock going down keeps recognized text that is shown (Windows: any
        // other key).
        settleVoiceText(client: client)
        if change.isDown || change.kind == .capsLock { commitVoiceText(client: client) }
        // Next words shown where the selection no longer is are closed before the engine sees the
        // modifier: its answer carries the page (a modifier alone keeps it), which would show it
        // again at the new caret for the next digit. So are words still awaited, which it may bring.
        closeNextWordsIfSelectionMoved(client: client)
        dropLateNextWords(client: client)
        // The engine has no Command bit, so it cannot tell Cmd+Shift+<shortcut> (the application's
        // menu or the system takes the shortcut and no keyDown reaches IMK) from a lone Shift. A
        // Command change, and any other modifier change while Command is down, therefore cancels
        // a pending tap and goes no further.
        if change.kind == .command || (event.flags.contains(.command) && change.kind != .capsLock) {
            // A shortcut of the application's menu reaches no keyDown here: the press of Command
            // is all that shows it, so it counts as a key that passed.
            let pressed = change.kind == .command && change.isDown
            if pressed { keyPassedEngine = true }
            if change.kind != .command {
                if change.isDown { tracker.withheldDowns.insert(change.virtualKey) }
                else { tracker.withheldDowns.remove(change.virtualKey) }
            }
            voiceOtherKey()
            cancelPendingTap(settledTo: event.flags)
            if pressed { dropLiveText() }  // the shortcut must not find it: Cmd+S would save it
            return false
        }
        if !change.isDown, change.kind != .capsLock,
           tracker.withheldDowns.remove(change.virtualKey) != nil {
            return false  // its key down was withheld
        }
        let modifiers = KeyMap.engineModifiers(for: event.flags)
        let key: EngineKey
        if change.kind == .capsLock {
            // One key down for every change of the lock, with the lock after the change; the
            // engine toggles on the down. The key up is never sent.
            guard lockChanged else { return false }
            voiceOtherKey()
            key = engineKey(VK.capital, modifiers, isKeyUp: false)
        } else {
            let spoiled = trackTap(change, previous: previous, client: client)
            // The voice key first, as the Windows text service.
            if let voiceKeys {
                voiceKeys.candidatesToPick = hasCandidatesToPick
                voiceKeys.modifierKey(
                    change.virtualKey, isDown: change.isDown, modifiers: modifiers,
                    spoiled: spoiled, time: clock(), send: { self.sendVoiceKey($0) })
                updateVoiceTick()
            }
            key = engineKey(change.virtualKey, modifiers, isKeyUp: !change.isDown)
        }
        guard let answer = send(key, client: client),
              answer.status == .ok || answer.status == .staleCandidate else { return false }
        // The answer to a modifier event is believed as it is: a switch key or Caps Lock bound to
        // "clear" ends a composition without committing anything, and an
        // answer that were skipped for that would leave marked text the engine no longer has.
        apply(answer, client: client, lenient: false)
        takeVoiceIfEnded(answer)
        return false
    }

    /// commitComposition: (the system wants the composition ended: another input source, a click
    /// elsewhere on applications that send it). The engine commits what its window highlights
    /// (the first candidate after "nihao": 你好), which replaces the marked text, as the Windows
    /// text service does on Deactivate; with nothing composing it does nothing.
    ///
    /// It does not claim the registry (see `deactivate`); the window is hidden only when this
    /// adapter has it.
    func commitComposition(client: TextClient) {
        enterCall()
        defer { leaveCall() }
        self.client = client
        let ownsWindow = registry.active === self || registry.active == nil
        // Not for the insertion of 改错 itself, from which an application may call this.
        if !isWritingCorrection { closeCorrection() }
        endVoice(keepingTextIn: client)
        endCompositionWithCommit(client: client, hideWindow: ownsWindow)
        closeNextWords(hideWindow: ownsWindow)
        if ownsWindow, !isComposing { hideWindow() }  // composing: a key came in the middle
    }

    /// cancelComposition: drops the composition without committing it.
    func cancelComposition(client: TextClient) {
        enterCall()
        defer { leaveCall() }
        self.client = client
        let ownsWindow = registry.active === self || registry.active == nil
        dropVoice(client: client)
        // The engine is told even when this adapter shows nothing (next words included).
        if !isComposing, let session = currentSession { _ = session.clearComposition() }
        if !isComposing {
            // That also drops next words, shown (the window goes below when it is this
            // adapter's) or still awaited.
            isPredicting = false
            isAwaitingNextWords = false
            nextWordsSelection = nil
        }
        // The application asked for the letters to go: a stale composition is ended the same way.
        if endIfStale(client: client, hideWindow: ownsWindow, cancelling: true) { return }
        abandonComposition(client: client, hideWindow: ownsWindow)
    }

    /// The candidate window reported a click on candidate `index` of the page shown (the adapter
    /// registers this with the window itself; the controller does not call it). Public for
    /// tests.
    func candidateClicked(index: Int) {
        enterCall()
        defer { leaveCall() }
        autoPair = nil
        guard let client, !client.isSecureInputActive, let session = currentSession else { return }
        // The composition the window shows is not the application's any more: the click ends it
        // and picks nothing. The same for next words shown at a selection that moved since.
        if endIfStale(client: client, hideWindow: true) { return }
        if closeNextWordsIfSelectionMoved(client: client) { return }
        // A click on a next word asks for the next page (SessionManager::commit_next_word); a
        // click on a candidate of a composition brings none (SessionManager::select_candidate).
        let picksNextWord = isPredicting
        noteShortcutIfHeld(session)
        let answer = session.selectCandidate(index: index, revision: shownRevision)
        switch answer.status {
        case .ok, .staleCandidate:
            // A stale click shows the page that is current and picks nothing.
            apply(answer, client: client, lenient: false, commitMayBringNextWords: picksNextWord)
        case .invalidSession:
            renewSession(client: client)
        default:
            break
        }
    }

    /// Issue #69: a click on a cell of the expanded panel after the page, by its global index
    /// (cells of the page's own row come as `candidateClicked`). As a click on a candidate of a
    /// composition: never next words, and nothing while next words are shown (they have no panel).
    /// Public for tests.
    func globalCandidateClicked(index: Int) {
        enterCall()
        defer { leaveCall() }
        autoPair = nil
        guard let client, !client.isSecureInputActive, let session = currentSession else { return }
        if endIfStale(client: client, hideWindow: true) { return }
        guard isComposing, !isPredicting else { return }
        noteShortcutIfHeld(session)
        let answer = session.selectGlobalCandidate(index: index, revision: shownRevision)
        switch answer.status {
        case .ok, .staleCandidate:
            // A stale click shows what is current and picks nothing.
            apply(answer, client: client, lenient: false, commitMayBringNextWords: false)
        case .invalidSession:
            renewSession(client: client)
        default:
            break
        }
    }

    /// Issue #69: the expanded panel's button (open, close) or a wheel step over the open panel.
    /// The engine is told the window's state as with a key. Public for tests.
    func expandedPanelAction(_ action: ExpandedPanelAction) {
        enterCall()
        defer { leaveCall() }
        autoPair = nil
        guard let client, !client.isSecureInputActive, isComposing,
              let session = currentSession else { return }
        if endIfStale(client: client, hideWindow: true) { return }
        noteShortcutIfHeld(session)
        let answer = session.expandedPanel(action, candidateWindowVisible: window.isVisible,
                                           visibleCandidateCount: window.displayedCandidateCount,
                                           expandSupported: window.supportsExpandedPanel)
        switch answer.status {
        case .ok:
            apply(answer, client: client, lenient: false)
        case .invalidSession:
            renewSession(client: client)
        default:
            break  // nothing composed in the engine, or an action it does not know: nothing changes
        }
    }

    /// The window's page buttons. Public for tests.
    func pageRequested(_ direction: CandidatePageDirection) {
        enterCall()
        defer { leaveCall() }
        autoPair = nil
        guard let client, !client.isSecureInputActive else { return }
        if endIfStale(client: client, hideWindow: true) { return }
        let virtualKey = direction == .previous ? VK.prior : VK.next
        guard let answer = send(engineKey(virtualKey, [], isKeyUp: false), client: client),
              answer.status == .ok || answer.status == .staleCandidate else { return }
        apply(answer, client: client, lenient: false)
    }

    /// The engine's `candidatesDidChange` fired: refresh the page (the background sentence of
    /// a composition, the next words after a commit, a dictionary reload). The adapter registers
    /// this with the session itself. Public for tests.
    ///
    /// Next words always come this way: the answer to the commit has no page, the engine computes
    /// it on a worker and notifies. So a refresh is taken while a commit awaits them, as the
    /// Windows text service takes every refresh (text_service_candidate.cpp).
    func candidatesDidChange() {
        refreshIsDue = true
        guard callDepth == 0, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        while refreshIsDue {
            refreshIsDue = false
            let serial = callSerial
            refresh()
            if callSerial != serial { refreshIsDue = true }  // given up half-way, or out of date
        }
    }

    /// One refresh. It stops when a key or another call came in its middle (`callSerial`).
    private func refresh() {
        let serial = callSerial
        guard registry.active === self, let client, !client.isSecureInputActive,
              let session = currentSession else { return }
        guard isComposing || isPredicting || isAwaitingNextWords else { return }
        if endIfStale(client: client, hideWindow: true) || callSerial != serial { return }
        if closeNextWordsIfSelectionMoved(client: client) || callSerial != serial { return }
        if dropLateNextWords(client: client) || callSerial != serial { return }
        let answer = session.refreshCandidates()
        if answer.status == .processFailed, isComposing {
            // The engine has no composition (a dictionary reload could not keep it: English words,
            // an inline English run, letters that would mean something else; the refresh of a
            // session that composes nothing fails): the marked text must not stay. A reload that
            // keeps the composition answers OK and `apply` shows the new page.
            abandonComposition(client: client, hideWindow: true)
            return
        }
        guard answer.status == .ok else { return }
        apply(answer, client: client, lenient: false)
    }

    /// New settings are in force. The engine drops next words without a notification when the
    /// settings they come from change: shown ones are asked for again, and closed when they are
    /// gone.
    func settingsDidChange() {
        enterCall()
        defer { leaveCall() }
        if !settings().languageNotice { endLanguageNotice() }
        if registry.active === self, remembersPerApplication != settings().remembersPerApplication {
            remembersPerApplication.toggle()
            // One state for all or this application's own: maybe another than before.
            if let client, let session = currentSession {
                settlePrivateBox(client)
                readStatus(of: session)
            }
        }
        guard registry.active === self, isPredicting, !isComposing, let client,
              !client.isSecureInputActive, let session = currentSession else { return }
        if closeNextWordsIfSelectionMoved(client: client) { return }
        let answer = session.refreshCandidates()
        if answer.status == .ok, answer.predicting, settings().showsNextWords {
            apply(answer, client: client, lenient: false)
        } else {
            closeNextWords(hideWindow: true)
        }
    }

    /// A command of the input method's menu that changes the engine state (not Settings, About,
    /// Exit): the logic of the Windows TextService::_handle_ime_menu_command. The answer's commit
    /// (switching to English while composing) is applied to the client.
    func performMenuCommand(_ command: MenuCommand, client: TextClient?) {
        enterCall()
        defer { leaveCall() }
        if let client { bind(client) }
        switch command {
        case .settings, .about, .exit:
            return  // the application handles them; a window held back stays so
        default:
            break
        }
        isWindowHeldBack = false
        defer { if let shown = client ?? self.client { restoreWindow(client: shown) } }
        closeCorrection()
        checkBoxForMenu()
        guard let session = ensureSession(client: client ?? self.client) else { return }
        noteShortcutIfHeld(session)
        // A mode chosen in the menu ends a recording; recognized text that is shown stays.
        endVoice(keepingTextIn: client ?? self.client)
        if let target = client ?? self.client { endIfStale(client: target, hideWindow: true) }
        // A switch from the menu (Chinese / English above all) closes next words: the engine is
        // told, as the switch keys tell it.
        closeNextWords(hideWindow: true)

        // The state is shared by every program and may have changed in another one: the
        // engine's current state decides what a choice changes.
        var status = lastImeStatus ?? ImeStatus()
        let fetched = session.status()
        if fetched.status == .ok {
            status = fetched.imeStatus
            lastImeStatus = status
        }
        // What is typed goes on when its own method is chosen again: the engine would leave the words
        // being edited (issue #103) with nothing said to the application.
        // With a state for each application the engine is asked all the same: what is shown may stand in
        // for a choice that cannot be used now, and only the engine can tell (issue #134).
        let perApplication = settings().remembersPerApplication
        if isComposing, command.isChecked(in: status), !perApplication { return }
        let target = client ?? self.client

        func observe(_ answer: StatusOutput) -> Bool {
            guard answer.status == .ok else { return false }
            guard let target else {
                lastImeStatus = answer.imeStatus
                return true
            }
            // Issue #115: another method puts in what is being typed, as it is typed. The engine
            // computes no next words after it.
            if let committed = answer.committed {
                apply(committed, client: target, lenient: false, commitMayBringNextWords: false)
            }
            noteStatus(answer.imeStatus, client: target)
            return true
        }
        func endForSettingsChange() {
            if let target { endCompositionWithCommit(client: target, hideWindow: true, checkStale: false) }
        }
        func switchMode(_ mode: InputMode) -> Bool {
            if status.inputMode == mode, mode != .wubi || !perApplication { return true }
            return observe(session.switchInputMode(mode))
        }
        // The method did not change after all (not ticked in the settings): what the engine still
        // holds is shown again, or taken away when it holds nothing.
        func showWhatIsLeft() {
            if isComposing { refresh() }
        }

        switch command {
        case .chinese, .english, .traditional, .mixedTyping:
            // The language (SET_LANGUAGE): Windows' _handle_ime_menu_command since 1.9.0.
            if command.isChecked(in: status), !perApplication { break }
            let language: Language
            switch command {
            case .english: language = .english
            case .traditional: language = .traditional
            case .mixedTyping: language = .mixedTyping
            default: language = .simplified
            }
            // Like a switch key: an open composition is committed as typed.
            let answer = session.setLanguage(language)
            if answer.status == .ok, let target {
                // The engine computes no next words after this commit
                // (SessionManager::change_language).
                apply(answer, client: target, lenient: false, commitMayBringNextWords: false)
            } else if answer.status == .ok {
                lastImeStatus = answer.imeStatus
            }
        case .pinyin, .shuangpin:
            let style: PinyinStyle = command == .pinyin ? .full : .shuangpin
            // Two calls from Wubi: either answer may have what was typed. In Traditional the
            // engine takes them as Traditional's methods (zhuyin and 粵拼 included).
            if switchMode(.pinyin) {
                _ = observe(session.setPinyinStyle(style))
            }
            showWhatIsLeft()
        case .wubi, .cangjie5, .cangjie3, .quick3, .array30:
            // Simplified's Wubi is its mode; Traditional's tables are its methods (issue #76 S11).
            if command == .wubi && !status.traditional {
                _ = switchMode(.wubi)
            } else if let table = command.tableNumber {
                _ = observe(session.setTraditionalTable(table))
            }
            showWhatIsLeft()
        case .zhuyin, .jyutping:
            // Traditional's methods (issue #62 Z7 / J4): the engine sets the mode with the method.
            _ = observe(session.setTraditionalMethod(command == .zhuyin ? .zhuyin : .jyutping))
            showWhatIsLeft()
        case .englishWords, .englishLetters:
            // A choice of one, as the punctuation below.
            let words = command == .englishWords
            if words != status.englishWords || perApplication {
                if words != status.englishWords { endForSettingsChange() }
                _ = observe(session.setEnglishWords(words))
            }
        case .chinesePunct, .englishPunct:
            // A choice of one: the chosen item only switches when it is not already set.
            if (command == .chinesePunct) != status.chinesePunct {
                _ = observe(session.togglePunctuation())
            }
        case .halfShape, .fullShape:
            if (command == .fullShape) != status.fullShape {
                _ = observe(session.toggleFullShape())
            }
        case .settings, .about, .exit:
            break
        }
    }

    /// A left click of the menu bar button: the next ticked language, as a tapped Shift
    /// (SET_LANGUAGE; what the Windows language bar button does). What is typed is committed as it
    /// is, and next words are closed, as at every switch of the language. In 混输 nothing changes:
    /// only its own key and the menu lead out of it.
    func toggleChineseFromMenuBar() {
        enterCall()
        defer { leaveCall() }
        isWindowHeldBack = false
        defer { if let client { restoreWindow(client: client) } }
        closeCorrection()
        checkBoxForMenu()
        if let client { endIfStale(client: client, hideWindow: true) }
        guard let session = ensureSession(client: client) else { return }
        closeNextWords(hideWindow: true)
        noteShortcutIfHeld(session)
        var answer = session.setLanguage(.next)
        if answer.status == .invalidSession, let client,
           let fresh = renewSession(client: client) {
            answer = fresh.setLanguage(.next)
        }
        guard answer.status == .ok else { return }
        if let client {
            apply(answer, client: client, lenient: false, commitMayBringNextWords: false)
        } else {
            lastImeStatus = answer.imeStatus
        }
    }

    /// A choice of the menu bar button's menu: the input method menu's.
    func performMenuBarCommand(_ command: MenuCommand) {
        performMenuCommand(command, client: nil)
    }

    /// A menu command comes with no key before it, so what a key finds out first is looked at here:
    /// nothing of a composition is put into a password field, and the engine is told of one.
    private func checkBoxForMenu() {
        guard let client else { return }
        guard client.isSecureInputActive else { return leavePrivateBox() }  // before any switch
        dropVoice(client: client)
        closeNextWords(hideWindow: true)
        abandonComposition(client: client, hideWindow: true)
        reportPrivateBox()
    }

    /// Whether the input box is private, asked for a key. Secure input can always be asked, so there is
    /// no third answer. Only a box that was asked and is not private lets the engine's diagnostic log
    /// say what was typed; an open composition keeps the answer of its first key, unless the box has
    /// become private since (the Windows `_ask_box_for_log`).
    private func askWhetherPrivate(_ client: TextClient) -> Bool {
        let isPrivate = client.isSecureInputActive
        if isPrivate { typedMayBeLogged = false } else if !isComposing { typedMayBeLogged = true }
        return isPrivate
    }

    /// The input box is private (secure input): said once to the session, if there is one, so
    /// that the engine drops the context it holds and collects none (kContextPrivate). The next
    /// box that is read says it is new, whatever it is.
    private func reportPrivateBox() {
        guard !reportedPrivateBox, let session = currentSession else { return }
        reportedPrivateBox = session.setPrivateInput(true)
        contextClientIdentifier = nil
        if settings().remembersPerApplication { readStatus(of: session) }
    }

    /// The first key or activation outside secure input after a private box, also where no context
    /// is read (a terminal, nothing that wants it).
    private func leavePrivateBox() {
        guard reportedPrivateBox, let session = currentSession else { return }
        guard session.setPrivateInput(false) else { return }
        reportedPrivateBox = false
        // Nothing of a private box is remembered: the application's own state is back.
        if settings().remembersPerApplication { readStatus(of: session) }
    }

    private func settlePrivateBox(_ client: TextClient) {
        if client.isSecureInputActive { reportPrivateBox() } else { leavePrivateBox() }
    }

    // MARK: An input state for each application (issue #134)

    /// The states now, only stored: the user switched nothing.
    private func readStatus(of session: BridgeSession) {
        let answer = session.status()
        guard answer.status == .ok else { return }
        statusSerial &+= 1
        lastImeStatus = answer.imeStatus
    }

    /// Whose input state it is. A web application has a bundle identifier of its own.
    private func tellApplication(_ session: BridgeSession, _ client: TextClient?) {
        let bundle = client?.bundleIdentifier
        guard toldApplication != bundle else { return }
        toldApplication = bundle
        session.setApplicationIdentifier(bundle)
    }

    /// The client changed under this adapter, which `bind` has cleared up after.
    private func enterInputBox(_ client: TextClient) {
        guard let session = currentSession else { return }
        guard settings().remembersPerApplication else { return tellApplication(session, client) }
        // A language only switched to in a private box must not go along to another one.
        _ = session.focusOut()
        tellApplication(session, client)
        settlePrivateBox(client)
        readStatus(of: session)
    }

    /// The controller goes away (inputControllerWillClose, deinit): ends the composition if it
    /// can, ends the session, releases the registry and the handlers.
    func close() {
        enterCall()
        defer { leaveCall() }
        typedMayBeLogged = false
        autoPair = nil
        voiceUndoKey = nil
        let ownsWindow = registry.active === self || registry.active == nil
        closeCorrection()
        endVoice(keepingTextIn: client)
        keptVoiceText = ""
        if let client { endCompositionWithCommit(client: client, hideWindow: ownsWindow) }
        closeNextWords(hideWindow: ownsWindow)
        forgetMarkedText()
        if let session = currentSession {
            session.candidatesDidChange = nil
            session.correctionApplyRequested = nil
            session.end()
            currentSession = nil
        }
        reportedPrivateBox = false
        sentTextAfterCaret = false
        endLanguageNotice()
        indicator.hide()
        if ownsWindow { hideWindow() }
        stopWatch()
        releaseWindow()
        registry.release(self)
        tracker.reset()
        client = nil
    }

    /// The system says the user went elsewhere (App/SystemEvents.swift). Windows drops the
    /// recording and hides its windows when the input box loses the focus or another program
    /// comes to the front (`_clear_effective_edit_target`, ui_presentation_router.cc). Only the
    /// adapter that has the window acts.
    ///
    /// The composition is not ended here: `deactivateServer:` or `commitComposition:` do that,
    /// and they may come before or after this. Its window stays down until the user does
    /// something here again (`restoreWindow`).
    func systemDidChange(_ change: SystemChange) {
        enterCall()
        defer { leaveCall() }
        guard registry.active === self else { return }
        switch change {
        case .applicationActivated(let bundle):
            // The client's own application: nothing was left (a notification may come after the
            // typing in it began).
            if let bundle, bundle == client?.bundleIdentifier { return }
        case .applicationGone(let bundle):
            guard let bundle, bundle == client?.bundleIdentifier else { return }
        case .spaceChanged, .screenAway:
            break
        }
        closeCorrection()
        // The recording was for the input box left; recognized text that is shown stays in it.
        voiceKeys?.focusLost()
        stopVoiceTick()
        stopVoicePoll(cancel: true)
        closeNextWords(hideWindow: true)
        // Control+arrow: the system took the arrow, and only this tells that Control is no tap.
        cancelPendingTap(settledTo: tracker.flags)
        endLanguageNotice()
        indicator.hide()
        holdWindowBack()
    }

    /// The adapter lost the registry to another one: hides the window, ends its composition in
    /// its own client, forgets the modifier state. Called by the registry.
    func yieldFocus() {
        enterCall()
        defer { leaveCall() }
        typedMayBeLogged = false
        autoPair = nil
        voiceUndoKey = nil
        closeCorrection()
        endVoice(keepingTextIn: client)
        keptVoiceText = ""
        if let client { endCompositionWithCommit(client: client, hideWindow: true) }
        closeNextWords(hideWindow: true)
        cancelPendingTap(settledTo: [])
        tracker.reset()
        if let session = currentSession { _ = session.focusOut() }
        endLanguageNotice()
        indicator.hide()
        hideWindow()
        releaseWindow()
        lastCaretRect = nil
    }

    // MARK: Calls in the middle of one another
    // A question to the application (`markedRange`, `text(in:)`, `setMarkedText` ...) waits for its
    // answer, and InputMethodKit hands over the next key while it waits. A refresh of the
    // candidates that asks "is the marked text still mine?" can so be overtaken by a key that
    // marks more: the old answer then does not fit the new composition, which must not be taken
    // for one the application changed (the letters typed so far would be put into the text).
    //
    // What the user or the system does runs at once and counts in `callSerial`. What comes by
    // itself (a refresh, the watch, the voice poll) waits while one of those is under way, and
    // is given up, or begun again, when one came in its middle.

    /// Moves with every call of the user's or the system's.
    private var callSerial: UInt64 = 0
    /// How many of them are under way.
    private var callDepth = 0
    /// Moves with every change of what is marked: text marked, or the marking over.
    private var markedSerial: UInt64 = 0
    /// Text is being marked: what the application holds and what this adapter remembers of it do
    /// not fit together until it is done, so nobody judges by them.
    private var isMarking = false
    /// Moves with every state of the switches seen: an older answer does not go over a newer one.
    private var statusSerial: UInt64 = 0
    private var isRefreshing = false
    /// A refresh came while it could not be taken.
    private var refreshIsDue = false

    private func enterCall() {
        callSerial &+= 1
        callDepth += 1
    }

    private func leaveCall() {
        callDepth -= 1
        if callDepth == 0, refreshIsDue, !isRefreshing { candidatesDidChange() }
    }

    // MARK: Internals

    private let sessionFactory: BridgeSessionFactory
    private let window: CandidateWindow
    private let indicator: StatusIndicator
    private let registry: ActiveAdapterRegistry
    private let settings: @MainActor () -> AdapterSettings
    private var currentSession: BridgeSession?
    private var client: TextClient?

    private let voiceKeys: VoiceKeys?
    private let voiceTimers: VoiceTimerFactory
    /// The state of the modifier keys now (not of an event), to find a release that never came.
    private let modifierState: (@MainActor () -> ModifierFlags)?
    /// How many mouse buttons were pressed until now: a click while Shift or Control is held, which
    /// InputMethodKit does not tell.
    private let mouseClicks: (@MainActor () -> UInt32)?
    /// Where the pointer is (screen coordinates, y up): for the language notice only.
    private let pointer: (@MainActor () -> CGPoint?)?
    private var voicePoll: VoiceTimer?
    private var voiceTick: VoiceTimer?
    /// The client voice input was started in.
    private var voiceClient: TextClient?
    /// The selection right after the recognized text was marked.
    private var voiceTextSelection: NSRange?
    /// The client the recognized text is shown in.
    private var voiceTextClient: TextClient?
    /// Moves whenever `shownVoiceText` is set.
    private var shownVoiceSerial: UInt64 = 0
    /// This recording's text may be shown in the input box while speaking; false: on the voice bar.
    private var voiceLive = false
    private struct LiveVoiceText {
        var text: String
        /// The marked range and the selection the application told right after it was marked.
        var range: NSRange
        var selection: NSRange
        /// The length of the whole text then: with the marking gone and the same length, the
        /// application kept the text.
        var documentLength: Int?
    }
    private var liveVoice: LiveVoiceText?
    /// Moves with every change of `liveVoice`.
    private var liveSerial: UInt64 = 0
    private var capsLockOn = false

    private var tracker = ModifierTracker()
    /// A key went to the application past the engine (a Command shortcut, a key with no engine
    /// code) since the last commit: `tellEngineAKeyPassed`.
    private var keyPassedEngine = false
    private let clock: @MainActor () -> TimeInterval
    /// The Shift / Ctrl / Option press that may still become a tap: when it went down and where
    /// the selection was. The engine counts a tap by key order only; the time and the selection
    /// are the shell's to check (mac/ime/README.md, "Key model").
    private struct PendingTap {
        var virtualKey: UInt32
        var startedAt: TimeInterval
        var selection: NSRange
        var clicks: UInt32
    }
    private var pendingTap: PendingTap?
    /// The selection the client reported right after the last marked text update of the
    /// composition: an application that pins or misreports it reports the same afterwards, which
    /// is not a click.
    private var selectionAtStart: NSRange?
    /// The application tells its marked range (it did so right after the first marked text).
    private var reportsMarkedRange = true
    /// The length (UTF-16 units) and the content of the marked text last set.
    private var markedLength = 0
    private var lastMarked: MarkedText?
    /// The application gives back, for the marked range, exactly the text this adapter marked
    /// (checked after the first marked text and after every change of it). Only then is a
    /// different text in the marked range a sign that the application rewrote it.
    private var textFollowsMarked = false
    /// The revision of the page the window shows: sent back with a click (a cell of the expanded
    /// panel too: the panel is made with the page).
    private var shownRevision: UInt64 = 0
    /// Issue #63: the pair of symbols the last key typed with the caret moved back between them,
    /// for a Backspace right after it.
    private struct AutoPairMark {
        var client: String?
        var open: UInt16
        var close: UInt16
    }
    private var autoPair: AutoPairMark?
    /// The Backspace or Esc that deleted shown voice text: its auto-repeat is swallowed.
    private var voiceUndoKey: UInt32?
    /// The window calls this adapter back for clicks.
    private var handlersRegistered = false
    /// The last caret rectangle that was usable.
    private var lastCaretRect: CGRect?
    /// The client the context was last read for (to tell a new input box).
    private var contextClientIdentifier: String?
    /// The session holds a text after the caret.
    private var sentTextAfterCaret = false
    /// The text 改错 works on; nil while its window is closed or says only why there is none.
    private var correctionTarget: CorrectionTarget?
    /// The window says only that something is being typed or recorded: it takes no key.
    private var correctionSaysBusy = false
    /// The key the window of 改错 used: its auto-repeat goes nowhere else.
    private var usedCorrectionKey: UInt32?
    private var correctionWatch: VoiceTimer?
    /// The last look found the selection moved.
    private var correctionSelectionMoved = false
    private var isWritingCorrection = false
    /// The changes were given to the application, which has not shown them yet.
    private var correctionCheck: CorrectionCheck?
    private var correctionCheckTimer: VoiceTimer?
    /// What voice input put in last, until another key: 改错 takes all of it.
    private var keptVoiceText = ""
    /// The session has been told that the input box is private (`reportPrivateBox`).
    private var reportedPrivateBox = false
    /// What the session was told by `tellApplication`; a new one knows of none.
    private var toldApplication: String?
    /// `AdapterSettings.remembersPerApplication` when last looked at.
    private var remembersPerApplication = false
    /// This word's input box was asked and is not private (`askWhetherPrivate`).
    private var typedMayBeLogged = false
    /// The selection when the next words were shown: a selection that differs at the next key, a
    /// click or a refresh (the user clicked or moved the caret) closes them. macOS has no edit
    /// sink to say so as it happens (Windows: text_service_edit.cpp OnEndEdit).
    private var nextWordsSelection: NSRange?
    /// Where the commit whose next words are awaited left the caret, when the application told it right
    /// (`noteAwaitedPlace`): the words are for this place only. nil: unknown, they are shown.
    private var awaitedAt: AwaitedPlace?
    /// Where the open composition began, as the application said; nil: not told.
    private var markedStart: Int?

    private struct AwaitedPlace {
        var client: String?
        var selection: NSRange
    }

    private struct LanguageNoticeState {
        var language: Language
        /// When it was switched to.
        var since: TimeInterval
        var shown = false
        var looksLeft = 4
        /// Where the pointer was when the caret was first not found.
        var pointer: CGRect?
    }

    /// Issue #128: the language just switched to, until it is typed on (`noteStatus`).
    private var languageNotice: LanguageNoticeState?
    private var languageNoticeTimer: VoiceTimer?
    static let languageNoticeRetryInterval: TimeInterval = 0.045
    /// The looks end this long before the notice's time is over: also a short one is seen.
    static let languageNoticeReserve: TimeInterval = 0.09

    private let watchTimers: VoiceTimerFactory
    /// Looks at the application while a window is on screen (`watchTick`).
    private var watch: VoiceTimer?
    /// What the last look found, to act only on what two looks in a row find.
    private var lastFinding: WatchFinding?
    /// The line rectangle of the first character of the marked text: where the window of this
    /// marked text was last put by it (nil: never yet).
    private var followedRect: CGRect?
    /// A composition is open and its window is down because the user is elsewhere: it is not
    /// shown again by a refresh of the candidates or the release of a modifier.
    private var isWindowHeldBack = false
    /// Not 0: the watch took the window down itself and goes on looking, this many more times.
    private var returnLooksLeft = 0

    private enum WatchFinding {
        /// The application has no marked text any more.
        case compositionGone
        /// The marked text is there, the caret or its length is not as it was left.
        case caretLeft
        /// The application no longer tells what it told before (its field or window is gone).
        case clientSilent
        case secureInput
        /// The selection is not where the next words were shown.
        case nextWordsMoved
    }

    /// The rebinding done on every call: this adapter is the active one, `client` is the client
    /// of this call, the window sends its clicks here.
    private func bind(_ client: TextClient) {
        if let old = self.client, old !== client, isComposing, !isSameClient(old, client) {
            // The application changed under an open composition: end it where it is.
            endCompositionWithCommit(client: old, hideWindow: true)
        }
        let changed = self.client.map { !isSameClient($0, client) } ?? false
        // So does voice input: another input box ends it, and keeps shown text in the old one.
        if changed {
            closeCorrection()
            endVoice(keepingTextIn: self.client)
            keptVoiceText = ""
            voiceUndoKey = nil
            typedMayBeLogged = false
        }
        // Next words belong to the client they were committed in, the language shown to its caret.
        if changed {
            closeNextWords(hideWindow: true)
            endLanguageNotice()
        }
        self.client = client
        let wasActive = registry.active === self
        registry.claim(self)
        if !wasActive {
            lastCaretRect = nil
            window.resetPlacement()
            remembersPerApplication = settings().remembersPerApplication
        }
        if !wasActive || !handlersRegistered { registerWindowHandlers() }
        if changed { enterInputBox(client) }
        if changed, let session = currentSession, settings().reportsInputTarget,
           let app = client.bundleIdentifier {
            session.setInputTarget(app: app, windowTitle: "")
        }
    }

    private func isSameClient(_ a: TextClient, _ b: TextClient) -> Bool {
        if a === b { return true }
        if let x = a.clientIdentifier, let y = b.clientIdentifier { return x == y }
        return true  // cannot tell: no conclusion
    }

    private func registerWindowHandlers() {
        window.setHandlers(
            owner: self,
            onCandidateSelected: { [weak self] index in self?.candidateClicked(index: index) },
            onPageRequested: { [weak self] direction in self?.pageRequested(direction) },
            onGlobalCandidateSelected: { [weak self] index in self?.globalCandidateClicked(index: index) },
            onExpandedPanelAction: { [weak self] action in self?.expandedPanelAction(action) })
        handlersRegistered = true
    }

    private func releaseWindow() {
        window.clearHandlers(owner: self)
        handlersRegistered = false
    }

    private func hideWindow() {
        stopWatch()
        window.hide()
        isPredicting = false
    }

    // MARK: Closing without a key
    // Windows hears of a click or a scroll from the application (ITfTextEditSink::OnEndEdit,
    // OnCompositionTerminated, ITfTextLayoutSink::OnLayoutChange). InputMethodKit tells neither,
    // so while a window is on screen the application is asked every `watchInterval`.

    private func startWatch() {
        lastFinding = nil
        returnLooksLeft = 0
        guard watch == nil else { return }
        watch = watchTimers(Self.watchInterval) { [weak self] in self?.watchTick() }
    }

    private func stopWatch() {
        watch?.cancel()
        watch = nil
        lastFinding = nil
        returnLooksLeft = 0
        followedRect = nil
    }

    /// The window of an open composition goes down and is not shown again by itself.
    private func holdWindowBack() {
        stopWatch()
        guard isComposing else { return }
        isWindowHeldBack = true
        window.hide()
    }

    /// The same for what the watch finds, which may only be an application that is late with its
    /// answers: the watch goes on for a while and brings the window back (`watchTick`).
    private func holdWindowBackWatching(_ finding: WatchFinding) {
        guard isComposing else { return stopWatch() }
        isWindowHeldBack = true
        window.hide()
        returnLooksLeft = Self.watchReturnLooks
        lastFinding = finding
    }

    /// One look. It never changes the application's text: a composition whose marked text is
    /// still there is settled by the next key or call, as before (`endStaleComposition`), since
    /// settling it now would take the caret back from where the user just clicked.
    private func watchTick() {
        guard watch != nil, callDepth == 0, !isRefreshing else { return }
        let serial = callSerial
        let isDown = returnLooksLeft > 0 && !window.isVisible
        guard registry.active === self, let client, isComposing || isPredicting,
              window.isVisible || (isDown && isComposing)
        else {
            stopWatch()
            return
        }
        let (finding, marked) = look(client)
        guard callSerial == serial else { return }  // a key came meanwhile: the next look tells
        // Two looks in a row: an application may be asked in the middle of a change of its own.
        let confirmed = finding == lastFinding
        lastFinding = finding
        guard let finding else {
            if !isDown {
                followCaret(client: client, markedRange: marked)
            } else if confirmed {
                // The application agrees with the composition again.
                isWindowHeldBack = false
                placeWindow(client: client, cursorInMarked: lastMarked?.cursor ?? 0,
                            markedRange: marked)
                return
            }
            countReturnLook(isDown)
            return
        }
        if confirmed {
            switch finding {
            case .compositionGone:
                // OnCompositionTerminated: the engine forgets it, nothing is inserted or removed.
                endStaleComposition(client: client, hideWindow: true, cancelling: false)
                cancelPendingTap(settledTo: tracker.flags)
                return
            case .caretLeft:
                if !isDown { return holdWindowBackWatching(finding) }
            case .clientSilent, .secureInput:
                if finding == .secureInput { reportPrivateBox() }
                if !isDown {
                    closeNextWords(hideWindow: true)
                    return holdWindowBackWatching(finding)
                }
            case .nextWordsMoved:
                closeNextWords(hideWindow: true)
                return
            }
        }
        countReturnLook(isDown)
    }

    /// One of the looks for a window the watch took down is used up.
    private func countReturnLook(_ isDown: Bool) {
        guard isDown else { return }
        returnLooksLeft -= 1
        if returnLooksLeft == 0 { stopWatch() }
    }

    /// What is wrong with what the window stands by (nil when nothing is), and the marked range
    /// when it was asked for, so that one look asks for it once.
    private func look(_ client: TextClient) -> (finding: WatchFinding?, marked: NSRange?) {
        if client.isSecureInputActive { return (.secureInput, nil) }
        if !isComposing {
            // Next words (`_close_next_words`): an application that did not tell its selection
            // when they were shown is not judged.
            guard let shownAt = nextWordsSelection, shownAt.location != NSNotFound else {
                return (nil, nil)
            }
            let now = client.selectedRange()
            if now.location == NSNotFound { return (.clientSilent, nil) }
            return (now == shownAt ? nil : .nextWordsMoved, nil)
        }
        let marked = client.markedRange()
        if reportsMarkedRange {
            if marked.length == NSNotFound { return (.clientSilent, marked) }
            if marked.location == NSNotFound || marked.length == 0 {
                return (.compositionGone, marked)
            }
        }
        // The text is not read back here: only the key check does that.
        let stale = isCompositionStale(client: client, markedRange: marked, readingText: false)
        return (stale ? .caretLeft : nil, marked)
    }

    /// The application scrolled or its window moved: the window of a composition follows, as on
    /// Windows (OnLayoutChange). The next words stay where they are there too. Only the first
    /// character of the marked text is asked for (`CaretLocator`). A window that was placed
    /// without that rectangle (`followedRect` nil) goes there as soon as it is known.
    private func followCaret(client: TextClient, markedRange: NSRange?) {
        let serial = callSerial
        guard isComposing,
              let rect = CaretLocator.markedStartRect(client: client, markedRange: markedRange),
              callSerial == serial
        else { return }
        let moved = followedRect.map {
            abs($0.minX - rect.minX) >= 0.5 || abs($0.minY - rect.minY) >= 0.5
                || abs($0.height - rect.height) >= 0.5
        } ?? true
        if moved {
            window.move(toCaretRect: rect)
            lastCaretRect = rect
        }
        followedRect = rect
    }

    // MARK: Voice input
    // The Windows text service: tsf/src/text_service_voice.cpp and _send_voice_key.

    /// A voice key code for the engine, from the voice key reader. Not in secure input, and only
    /// while this adapter has the focus.
    private func sendVoiceKey(_ code: UInt32) -> VoiceState {
        guard let client, registry.active === self else { return .idle }
        guard !askWhetherPrivate(client) else {
            reportPrivateBox()
            return .idle
        }
        guard let session = ensureSession(client: client) else { return .idle }
        if code == VoiceKeyCode.press {
            // A press that may start a recording: the engine goes by the box it was last told of,
            // and the voice key types nothing, so it hears of this one now (a click from a
            // password field into this one told it nothing). Not while recording
            // (the press stops it) or composing (the composition's first key told it).
            if !isComposing, !isVoiceActive { reportBoxForVoice(client) }
            session.setVoiceAnchor(voiceAnchor(client: client),
                                   clientWindowLevel: client.windowLevel)
        }
        var key = engineKey(code, capsLockOn ? [.capsLock] : [], isKeyUp: false)
        key.expandSupported = false  // a voice key opens no panel
        guard let answer = send(key, client: client), answer.status == .ok else { return .idle }
        apply(answer, client: client, lenient: false)  // a composition is committed as typed
        takeVoiceIfEnded(answer)
        if answer.voiceState != .idle { closeNextWords(hideWindow: true) }
        return answer.voiceState
    }

    /// Where the voice bar goes: the caret; zeros when the application does not tell.
    private func voiceAnchor(client: TextClient) -> CGRect {
        let rect: CGRect?
        if isComposing, let marked = lastMarked {
            rect = CaretLocator.rect(client: client, markedRange: client.markedRange(),
                                     cursorInMarked: marked.cursor)
        } else {
            rect = CaretLocator.rectAtSelection(client: client)
        }
        return rect ?? lastCaretRect ?? .zero
    }

    private func noteCapsLock(_ flags: ModifierFlags) {
        capsLockOn = flags.contains(.capsLock)
    }

    private func voiceOtherKey() {
        guard let voiceKeys else { return }
        voiceKeys.candidatesToPick = hasCandidatesToPick
        voiceKeys.otherKey(time: clock(), send: { self.sendVoiceKey($0) })
        updateVoiceTick()
    }

    private func updateVoiceTick() {
        if voiceKeys?.needsTicks == true {
            if voiceTick == nil {
                voiceTick = voiceTimers(Self.voiceTickInterval) { [weak self] in
                    self?.voiceTickFired()
                }
            }
        } else {
            stopVoiceTick()
        }
    }

    private func stopVoiceTick() {
        voiceTick?.cancel()
        voiceTick = nil
    }

    private func voiceTickFired() {
        guard voiceTick != nil, let voiceKeys else { return }
        guard registry.active === self, let client else {
            voiceKeys.focusLost()
            stopVoiceTick()
            return
        }
        if client.isSecureInputActive {
            dropVoice(client: client)
            reportPrivateBox()
            return
        }
        let flags = modifierState?() ?? tracker.flags
        voiceKeys.candidatesToPick = hasCandidatesToPick
        voiceKeys.tick(time: clock(), held: { KeyMap.isModifierDown($0, in: flags) },
                       send: { self.sendVoiceKey($0) })
        updateVoiceTick()
    }

    private func startVoicePoll(client: TextClient) {
        guard voicePoll == nil else { return }
        keptVoiceText = ""
        voiceClient = client
        voiceLive = settings().voiceTextInBox && !reportedPrivateBox && !client.isSecureInputActive
        voicePoll = voiceTimers(Self.voicePollInterval) { [weak self] in self?.pollVoice() }
    }

    /// `cancel`: the recording or its untaken text is dropped. The text shown while speaking goes.
    private func stopVoicePoll(cancel: Bool) {
        guard voicePoll != nil else { return }
        voicePoll?.cancel()
        voicePoll = nil
        voiceLive = false
        dropLiveText()
        voiceClient = nil
        if cancel { currentSession?.cancelVoice() }
    }

    private func pollVoice() {
        guard voicePoll != nil, callDepth == 0 else { return }
        takeVoice()
    }

    /// The recording ended with this key (Esc): its text goes now, not at the next poll.
    private func takeVoiceIfEnded(_ answer: KeyOutput) {
        if liveVoice != nil, answer.voiceState == .idle { takeVoice() }
    }

    /// Asks where the recording is and shows what there is. `showingLive` false: the text while
    /// speaking is about to go.
    private func takeVoice(showingLive: Bool = true) {
        guard voicePoll != nil else { return }
        // Another input box (or none): the recording is dropped.
        guard registry.active === self, let client, let started = voiceClient,
              isSameClient(started, client), let session = currentSession else {
            stopVoicePoll(cancel: true)
            return
        }
        if client.isSecureInputActive {
            // The voice service sees it too, drops the recording and says why.
            _ = session.takeVoiceStatus(textInBox: false)
            stopVoicePoll(cancel: true)
            reportPrivateBox()
            return
        }
        let serial = callSerial
        settleLiveText()
        guard callSerial == serial, voicePoll != nil else { return }  // a key came meanwhile: the next poll
        let status = session.takeVoiceStatus(textInBox: voiceLive)
        switch status.state {
        case .listening, .recognizing:
            // Not while Command is held: a shortcut of the application's menu may come any moment.
            let command = (modifierState?() ?? tracker.flags).contains(.command)
            if voiceLive, showingLive, !command { showLiveText(status.text, client: started) }
        case .idle:
            stopVoicePoll(cancel: false)
        case .done, .doneCommit:
            // The final text takes the place of the one shown while speaking, with nothing between.
            if !status.text.isEmpty { forgetLiveText() }
            stopVoicePoll(cancel: false)
            if !status.text.isEmpty {
                showVoiceText(status.text, commit: status.state == .doneCommit, client: started)
            }
        }
    }

    // The text while speaking (`voice.text_in_box`; Windows `_show_live_text`, `_drop_live_text`).
    // It goes to the client the recording began in, and is no composition to anyone who asks
    // `isComposing`.

    private func forgetLiveText() {
        liveVoice = nil
        liveSerial &+= 1
    }

    private func showLiveText(_ text: String, client: TextClient) {
        if text == liveVoice?.text { return }
        if text.isEmpty { return dropLiveText() }  // taken back; the next words show again
        let calls = callSerial
        var last = liveVoice
        if last == nil {
            // Text that is selected stays until the final text replaces it: Esc could not bring it
            // back.
            let marked = client.markedRange()
            let hasMarked = marked.location != NSNotFound && marked.length != NSNotFound && marked.length > 0
            let selection = client.selectedRange()
            guard callSerial == calls else { return }
            guard !isComposing, shownVoiceText == nil, !hasMarked, selection.location != NSNotFound,
                  selection.length == 0 else {
                voiceLive = false  // on the voice bar, for the rest of this recording
                return
            }
            closeNextWords(hideWindow: true)
            endLanguageNotice()
            hideWindow()
            last = LiveVoiceText(text: "", range: selection, selection: selection)
        }
        guard var live = last else { return }
        let before = live.selection
        live.text = text
        liveVoice = live
        liveSerial &+= 1
        let serial = liveSerial
        client.setMarkedText(Self.voiceMarkedText(text), replacementRange: textRangeNotFound)
        guard liveSerial == serial else { return }
        let range = client.markedRange()
        let selection = client.selectedRange()
        let documentLength = client.documentLength
        guard liveSerial == serial else { return }
        guard range.location != NSNotFound, range.length != NSNotFound, range.length > 0 else {
            // A client that keeps no marked text.
            voiceLive = false
            forgetLiveText()
            client.clearMarkedText()
            return
        }
        liveVoice = LiveVoiceText(text: text, range: range, selection: selection, documentLength: documentLength)
        followTapSelection(from: before, to: selection)
    }

    /// The selection moved because this adapter wrote, not by a click: a modifier that is held may
    /// still become a tap (the one that stops the recording).
    private func followTapSelection(from before: NSRange, to after: NSRange) {
        if pendingTap?.selection == before { pendingTap?.selection = after }
    }

    /// The application ended the marking, or the caret was moved out of the text: it goes, and the
    /// recording goes on with its text on the voice bar.
    private func settleLiveText() {
        guard let live = liveVoice, let client = voiceClient else { return }
        let serial = liveSerial
        let marked = client.markedRange()
        if marked.length == NSNotFound { return }  // the application does not tell
        var left = marked.location == NSNotFound || marked.length == 0
        if !left {
            let selection = client.selectedRange()
            left = selection.location != NSNotFound && selection != live.selection
                && !Self.isInside(selection, marked)
        }
        guard left, liveSerial == serial else { return }
        voiceLive = false
        dropLiveText()
    }

    private static func isInside(_ selection: NSRange, _ range: NSRange) -> Bool {
        selection.location >= range.location && NSMaxRange(selection) <= NSMaxRange(range)
    }

    /// Takes the text shown while speaking out of the box it was put in: never inserted, and only
    /// while it is this adapter's. The caret stays where the user put it.
    private func dropLiveText() {
        guard let live = liveVoice else { return }
        forgetLiveText()
        guard let client = voiceClient else { return }
        let serial = liveSerial
        let marked = client.markedRange()
        let selection = client.selectedRange()
        guard liveSerial == serial else { return }
        let removed: NSRange
        if marked.length == NSNotFound {
            client.clearMarkedText()  // the application does not tell (any more)
            return
        } else if marked.location != NSNotFound, marked.length > 0 {
            guard marked.location == live.range.location || marked.length == live.range.length else { return }
            removed = marked
            client.clearMarkedText()
        } else {
            // The application ended the marking and may have kept the text as typed. It is taken out
            // where it stands, unless that would change something else. Only the length of the
            // document tells it from the same words of the user's after the caret.
            let takes = takesRanges(client.bundleIdentifier)
            guard mayReadText(client), takes != false, selection.length == 0 || takes == true,
                  live.documentLength != nil, client.documentLength == live.documentLength,
                  client.text(in: live.range) == live.text, liveSerial == serial else { return }
            removed = live.range
            client.insertText("", replacementRange: removed)
        }
        guard liveSerial == serial else { return }
        if selection.location != NSNotFound, selection != live.selection, !Self.isInside(selection, removed) {
            let before = selection.location < removed.location
            putCaretBack(selection, at: before ? selection.location : selection.location - removed.length,
                         client: client)
        } else if pendingTap != nil {
            followTapSelection(from: live.selection, to: client.selectedRange())
        }
    }

    /// The user put the caret (`selection`) elsewhere before this adapter wrote: back there. A
    /// selection of text cannot be restored (TextClient.moveCaret).
    private func putCaretBack(_ selection: NSRange, at location: Int, client: TextClient) {
        guard selection.location != NSNotFound, selection.length == 0, location >= 0,
              client.bundleIdentifier.map({ registry.caretMoves[$0] != false }) ?? false,
              client.selectedRange().location != location else { return }
        _ = client.moveCaret(to: location)
    }

    private static func voiceMarkedText(_ text: String) -> MarkedText {
        let length = text.utf16.count
        return MarkedText(text: text,
                          segments: [MarkedText.Segment(range: NSRange(location: 0, length: length), style: .plain)],
                          cursor: length)
    }

    /// The recognized text: shown underlined as marked text of its own; inserted at once when a
    /// pause ended the recording, and in a client that keeps no marked text (Windows: classic
    /// Win32 programs).
    private func showVoiceText(_ text: String, commit: Bool, client: TextClient) {
        closeNextWords(hideWindow: true)
        endCompositionWithCommit(client: client, hideWindow: true)
        commitVoiceText(client: client)
        hideWindow()
        if commit {
            keptVoiceText = text
            client.insertText(text, replacementRange: textRangeNotFound)
            return
        }
        // Noted first: a call that comes while the application is told or asked keeps or deletes it
        // as at any other time, and nothing is left to do here.
        shownVoiceText = text
        voiceTextClient = client
        voiceTextSelection = nil
        let serial = shownVoiceSerial
        client.setMarkedText(Self.voiceMarkedText(text), replacementRange: textRangeNotFound)
        guard shownVoiceSerial == serial else { return }
        let range = client.markedRange()
        let selection = client.selectedRange()
        guard shownVoiceSerial == serial else { return }
        guard range.location != NSNotFound, range.length != NSNotFound, range.length > 0 else {
            shownVoiceText = nil
            voiceTextClient = nil
            client.clearMarkedText()
            keptVoiceText = text
            client.insertText(text, replacementRange: textRangeNotFound)
            return
        }
        voiceTextSelection = selection
    }

    /// The box the recognized text is in, whichever one is asked about now.
    private func voiceTextBox(_ client: TextClient) -> TextClient {
        guard let shown = voiceTextClient, !isSameClient(shown, client) else { return client }
        return shown
    }

    /// The application may have taken the shown text over (no marked text any more: nothing is
    /// inserted, it has it or dropped it), or the caret was moved out of it (kept as it is, the
    /// caret where the user put it). The text while speaking: `settleLiveText`.
    private func settleVoiceText(client: TextClient) {
        settleLiveText()
        guard shownVoiceText != nil else { return }
        let client = voiceTextBox(client)
        let marked = client.markedRange()
        if marked.length == NSNotFound { return }
        if marked.location == NSNotFound || marked.length == 0 {
            keptVoiceText = shownVoiceText ?? ""  // counts only where it stands before the caret
            shownVoiceText = nil
            voiceTextClient = nil
            return
        }
        let selection = client.selectedRange()
        if selection.location != NSNotFound, selection != voiceTextSelection,
           selection.location < marked.location
            || selection.location > marked.location + marked.length {
            commitVoiceText(client: client)
            putCaretBack(selection, at: selection.location, client: client)
        }
    }

    /// Keeps the shown text. Not in secure input: it is removed there.
    private func commitVoiceText(client: TextClient) {
        guard let text = shownVoiceText else { return }
        let client = voiceTextBox(client)
        shownVoiceText = nil
        voiceTextClient = nil
        if client.isSecureInputActive {
            client.clearMarkedText()
        } else {
            keptVoiceText = text
            client.insertText(text, replacementRange: textRangeNotFound)
        }
    }

    private func deleteVoiceText(client: TextClient) {
        guard shownVoiceText != nil else { return }
        let client = voiceTextBox(client)
        shownVoiceText = nil
        voiceTextClient = nil
        client.clearMarkedText()
    }

    /// The input box is left (or a mode was chosen): the voice key forgets its presses, a
    /// recording is dropped, shown text stays.
    private func endVoice(keepingTextIn client: TextClient?) {
        voiceKeys?.focusLost()
        stopVoiceTick()
        stopVoicePoll(cancel: true)
        guard shownVoiceText != nil else { return }
        if let client {
            settleVoiceText(client: client)
            commitVoiceText(client: client)
        }
        shownVoiceText = nil
        voiceTextClient = nil
    }

    /// Everything of voice input goes, shown text included (secure input, cancelComposition).
    private func dropVoice(client: TextClient) {
        voiceKeys?.focusLost()
        stopVoiceTick()
        // A recording in a password field is dropped by the voice service, which says why.
        if voicePoll != nil, client.isSecureInputActive { _ = currentSession?.takeVoiceStatus(textInBox: false) }
        stopVoicePoll(cancel: true)
        deleteVoiceText(client: client)
    }

    // MARK: 改错
    // The Windows text service: tsf/src/text_service_correction.cpp. The engine decides what a key
    // does and what the window shows; here the text is read and replaced (Correction.swift).

    /// The window of 改错 is open for this adapter's session.
    var isCorrecting: Bool { currentSession?.correctionOpen ?? false }
    /// The changes are written and the application is still being asked whether it took them.
    var isCheckingCorrection: Bool { correctionCheck != nil }

    private func isCorrectionShortcut(_ key: KeyInput) -> Bool {
        let current = settings()
        guard current.correction.enabled, let shortcut = current.correctionShortcut,
              !key.flags.contains(.command),
              let virtualKey = KeyMap.virtualKey(forKeyCode: key.keyCode) else { return false }
        return shortcut.matches(virtualKey, KeyMap.engineModifiers(for: key.flags))
    }

    /// A key down for 改错: its shortcut, or a key its open window takes. Any other key closes the
    /// window and does its own work (false).
    private func correctionTakesKey(_ key: KeyInput, client: TextClient) -> Bool {
        let virtualKey = KeyMap.virtualKey(forKeyCode: key.keyCode)
        // Enter held after it put the changes in must not go on to the application (a new line, a
        // message sent), nor a held digit switch its change on and off. A held arrow goes on
        // through the changes.
        if let used = usedCorrectionKey {
            let isArrow = used == VK.left || used == VK.right
            if key.isRepeat, virtualKey == used, !(isArrow && isCorrecting) { return true }
            usedCorrectionKey = nil
        }
        if isCorrectionShortcut(key) {
            if !key.isRepeat { startCorrection(client: client) }
            return true
        }
        keptVoiceText = ""
        guard isCorrecting else { return false }
        if correctionSaysBusy {
            closeCorrection()
            return false
        }
        // The changes are on their way: a second Enter is not a new line, and the window only waits.
        if correctionCheck != nil, key.flags.isDisjoint(with: [.shift, .control, .option, .command]),
           virtualKey == VK.returnKey || virtualKey == VK.escape {
            usedCorrectionKey = virtualKey
            if virtualKey == VK.escape { closeCorrection() }
            return true
        }
        // The keys belong to what is typed.
        if !isComposing, let virtualKey,
           key.flags.isDisjoint(with: [.shift, .control, .option, .command]),
           let asked = Self.correctionKey(for: virtualKey) {
            let serial = callSerial
            let moved = correctionTarget.map { !$0.isWhereItWas(in: client) } ?? false
            guard callSerial == serial, !moved, let session = currentSession else {
                closeCorrection()
                return false
            }
            let answer = session.correctionKey(asked)
            if answer != .none { keyPassedEngine = true }
            switch answer {
            case .none:
                break
            case .eaten:
                usedCorrectionKey = virtualKey
                return true
            case .take:
                usedCorrectionKey = virtualKey
                applyCorrection(client: client)
                return true
            case .closed:
                usedCorrectionKey = virtualKey
                forgetCorrection()
                return true
            }
        }
        closeCorrection()
        return false
    }

    /// The code the window knows a key by: a digit of the keypad is a digit there. nil: not one of
    /// its keys.
    static func correctionKey(for virtualKey: UInt32) -> UInt32? {
        switch virtualKey {
        case VK.returnKey, VK.escape, VK.left, VK.right, VK.space, 0x30...0x39: return virtualKey
        case VK.numpad0...(VK.numpad0 + 9): return virtualKey - VK.numpad0 + 0x30
        default: return nil
        }
    }

    /// The shortcut: reads the text and opens the window. Pressed again it closes the window.
    private func startCorrection(client: TextClient) {
        if closeCorrection() { return }
        keyPassedEngine = true
        settleVoiceText(client: client)
        commitVoiceText(client: client)
        if isComposing || isVoiceActive { return tellCorrection(.busy, client: client) }
        closeNextWords(hideWindow: true)
        guard let session = ensureSession(client: client) else { return }
        // The engine goes by the box it was last told of, and this key types nothing.
        let serial = callSerial
        let limits = settings().correction
        sendContext(of: client, to: session, after: limits.afterChars)
        let found = CorrectionTarget.find(in: client, limits: limits, voice: keptVoiceText,
                                          startOfLastSentence: { session.startOfLastSentence(in: $0) })
        guard callSerial == serial else { return }  // another key came while the application was asked
        guard found.read == .text, let target = found.target else {
            return tellCorrection(found.read, client: client)
        }
        let rect = client.textRect(of: target.range) ?? CaretLocator.rectAtSelection(client: client)
        guard callSerial == serial else { return }
        correctionTarget = target
        session.beginCorrection(read: .text, text: target.text, textBefore: found.before,
                                textRect: rect ?? lastCaretRect ?? .zero,
                                clientWindowLevel: client.windowLevel)
        watchCorrection()
    }

    /// The window with only the reason why there is nothing to correct.
    private func tellCorrection(_ reason: CorrectionRead, client: TextClient) {
        guard let session = ensureSession(client: client) else { return }
        correctionTarget = nil
        correctionSaysBusy = reason == .busy
        // Not over the candidates of what is being typed.
        var place = voiceAnchor(client: client)
        if let candidates = window.shownFrame { place = place == .zero ? candidates : place.union(candidates) }
        session.beginCorrection(read: reason, text: "", textBefore: "", textRect: place,
                                clientWindowLevel: client.windowLevel)
        watchCorrection()
    }

    /// Replace was clicked.
    private func correctionApplyClicked() {
        enterCall()
        defer { leaveCall() }
        guard registry.active === self, let client, !isComposing, isCorrecting, correctionCheck == nil
        else { return }
        applyCorrection(client: client)
    }

    /// Writes the changes that are on and says how it went: the window closes, or says that the text
    /// has changed or that the application did not take them.
    private func applyCorrection(client: TextClient) {
        guard let session = currentSession, let target = correctionTarget else {
            closeCorrection()
            return
        }
        let edits = session.correctionEdits()
        guard !edits.isEmpty else {
            closeCorrection()
            return
        }
        let bundle = client.bundleIdentifier
        let serial = callSerial
        isWritingCorrection = true
        defer { isWritingCorrection = false }
        let written = target.write(edits, in: client, takesRanges: takesRanges(bundle),
                                   isOvertaken: { callSerial != serial })
        guard currentSession === session else { return }
        switch written {
        case .overtaken:
            closeCorrection()
        case .refused(let result):
            endCorrection(result)
        case .sent(let check):
            correctionTarget = nil
            correctionCheck = check
            let isDone = check.isDone(in: client)
            guard correctionCheck != nil else { return }  // a key closed the window meanwhile
            guard isDone else { return awaitCorrection() }
            // Behind the text, as after typing it.
            if bundle.map({ registry.caretMoves[$0] != false }) ?? false {
                let caret = client.selectedRange()
                guard correctionCheck != nil else { return }
                if caret.length == 0, caret.location != check.end { _ = client.moveCaret(to: check.end) }
            }
            endCorrection(.done)
        }
    }

    /// Whether the application follows a replacement range other than its selection; nil: not known.
    /// Not to be told from `caretMoves` false, which an application that answers late gets too.
    private func takesRanges(_ bundle: String?) -> Bool? {
        guard let bundle else { return nil }
        if registry.ignoresRanges.contains(bundle) { return false }
        if let moves = registry.caretMoves[bundle] { return moves ? true : nil }
        return Self.richTextBundleIdentifiers.contains(bundle) ? true : nil
    }

    /// Editors of formatted text made of the system's text views, which follow a replacement range.
    static let richTextBundleIdentifiers: Set<String> = [
        "com.apple.TextEdit", "com.apple.Notes", "com.apple.mail",
    ]

    /// Tells the window how the writing went: it closes, or says why until it is closed.
    private func endCorrection(_ result: CorrectionWrite) {
        correctionCheck = nil
        correctionCheckTimer?.cancel()
        correctionCheckTimer = nil
        correctionTarget = nil
        currentSession?.correctionWritten(result)
        if result == .done { forgetCorrection() }
    }

    static let correctionLookInterval: TimeInterval = 0.05
    static let correctionLooks = 20

    /// Looks again for about a second (longer on a busy Mac) before it says that the application did not take the changes.
    private func awaitCorrection() {
        var looksLeft = Self.correctionLooks
        correctionCheckTimer?.cancel()
        correctionCheckTimer = watchTimers(Self.correctionLookInterval) { [weak self] in
            guard let self, self.callDepth == 0, let check = self.correctionCheck else { return }
            guard self.isCorrecting, self.registry.active === self, let client = self.client,
                  !client.isSecureInputActive else {
                self.closeCorrection()
                return
            }
            looksLeft -= 1
            let serial = self.callSerial
            let isDone = check.isDone(in: client)
            guard self.callSerial == serial else { return }
            if isDone { return self.endCorrection(.done) }
            guard looksLeft <= 0 else { return }
            let isIgnored = check.wentToCaret(in: client)
            if isIgnored, let bundle = client.bundleIdentifier { self.registry.ignoresRanges.insert(bundle) }
            guard self.callSerial == serial else { return }
            self.endCorrection(.failed)
        }
    }

    /// Returns whether it was open.
    @discardableResult
    private func closeCorrection() -> Bool {
        forgetCorrection()
        guard let session = currentSession, session.correctionOpen else { return false }
        return session.closeCorrection()
    }

    private func forgetCorrection() {
        correctionTarget = nil
        correctionSaysBusy = false
        correctionCheck = nil
        correctionCheckTimer?.cancel()
        correctionCheckTimer = nil
        correctionWatch?.cancel()
        correctionWatch = nil
        correctionSelectionMoved = false
    }

    /// The window belongs to one place in the text: while it is open the application is asked, as
    /// for the candidate window, whether the selection is still there.
    private func watchCorrection() {
        correctionWatch?.cancel()
        correctionSelectionMoved = false
        correctionWatch = watchTimers(Self.correctionWatchInterval) { [weak self] in
            self?.correctionWatchTick()
        }
    }

    /// Not `watchInterval`: the candidate window may be watched at the same time.
    static let correctionWatchInterval: TimeInterval = 0.12

    private func correctionWatchTick() {
        guard correctionWatch != nil, callDepth == 0 else { return }
        guard isCorrecting else { return forgetCorrection() }  // closed by itself
        guard registry.active === self, let client else {
            closeCorrection()
            return
        }
        if client.isSecureInputActive, correctionTarget != nil {
            closeCorrection()
            reportPrivateBox()
            return
        }
        guard let target = correctionTarget else { return }
        let serial = callSerial
        let moved = !target.isWhereItWas(in: client)
        guard callSerial == serial else { return }
        // Two looks in a row, as `watchTick`.
        if moved, correctionSelectionMoved { closeCorrection() } else { correctionSelectionMoved = moved }
    }

    // MARK: Next words

    /// Closes the next words, shown or still awaited: the engine forgets them
    /// (`clearComposition`, which drops the page and any that is still being computed), so that a
    /// later digit can never pick a word nobody sees, and the window goes when `hideWindow`. The
    /// Windows `_close_next_words` (text_service_edit.cpp). Nothing when a composition is open
    /// or there are no next words.
    private func closeNextWords(hideWindow shouldHide: Bool) {
        guard !isComposing, isPredicting || isAwaitingNextWords else { return }
        isAwaitingNextWords = false
        nextWordsSelection = nil
        if let session = currentSession { _ = session.clearComposition() }
        if isPredicting {
            isPredicting = false
            stopWatch()
            if shouldHide { window.hide() }
        }
    }

    /// The caret right after a commit whose next words are still to come. It counts only when it is
    /// where the commit must have left it: some applications tell their selection late, and judged by
    /// an old one the words would never show. `start`: where the committed text went in. False: a key
    /// came in the middle of the question and shows something newer.
    private func noteAwaitedPlace(start: Int?, output: KeyOutput, client: TextClient) -> Bool {
        guard isAwaitingNextWords, let start, settings().showsNextWords else { return true }
        let serial = callSerial, marked = markedSerial
        let selection = client.selectedRange()
        guard markedSerial == marked else { return false }
        let end = start + output.commitText.utf16.count
        if callSerial == serial, isAwaitingNextWords, selection.length == 0,
           selection.location == end || selection.location == end + output.caretShift {
            awaitedAt = AwaitedPlace(client: client.clientIdentifier, selection: selection)
        }
        return true
    }

    /// Next words that come late (`candidatesDidChange`) are for the place of their commit: when the
    /// caret or the input box is another one by now, they are not shown and the engine forgets them.
    /// Returns whether they were dropped.
    @discardableResult
    private func dropLateNextWords(client: TextClient) -> Bool {
        guard isAwaitingNextWords, !isPredicting, !isComposing, let place = awaitedAt else { return false }
        let serial = callSerial
        let now = client.selectedRange()
        guard callSerial == serial else { return false }
        let moved = now.location != NSNotFound && now != place.selection
        let otherBox = place.client != nil && client.clientIdentifier != nil && place.client != client.clientIdentifier
        guard moved || otherBox else { return false }
        closeNextWords(hideWindow: true)
        return true
    }

    /// The selection is not where it was when the next words were shown (a click, the arrows the
    /// application took, a script): they are closed. An application that does not tell its
    /// selection is not judged. Returns whether they were closed.
    @discardableResult
    private func closeNextWordsIfSelectionMoved(client: TextClient) -> Bool {
        guard isPredicting, !isComposing, let shownAt = nextWordsSelection,
              shownAt.location != NSNotFound else { return false }
        let serial = callSerial
        let now = client.selectedRange()
        guard callSerial == serial, now.location != NSNotFound, now != shownAt else { return false }
        closeNextWords(hideWindow: true)
        return true
    }

    /// Shows a page of next words by the caret. No caret rectangle: no window, and the engine
    /// forgets the words (Windows hides them too, text_service_response.cpp "next_words_no_caret").
    /// Next words off in this adapter's settings (the engine's differ for a moment, or this copy
    /// did not parse): not shown, and the engine forgets them as well.
    private func showNextWords(_ content: CandidateWindowContent, revision: UInt64,
                               client: TextClient) {
        let serial = callSerial
        let caretRect = settings().showsNextWords ? CaretLocator.rectAtSelection(client: client) : nil
        let selection = caretRect == nil ? nil : client.selectedRange()
        guard callSerial == serial else { return }  // a key came meanwhile: no longer for this place
        guard let rect = caretRect else {
            isPredicting = true  // so that the close tells the engine
            closeNextWords(hideWindow: true)
            return
        }
        endLanguageNotice()
        isPredicting = true
        isAwaitingNextWords = false
        shownRevision = revision
        nextWordsSelection = selection
        lastCaretRect = rect
        window.update(content)
        if window.isVisible {
            window.move(toCaretRect: rect)
        } else {
            window.show(caretRect: rect, clientWindowLevel: client.windowLevel)
        }
        followedRect = nil
        startWatch()
    }

    /// The open composition's last answer showed no window (PR #88: composition only;
    /// or all of it locked with Tab).
    private var compositionHasNoWindow = false
    /// It had candidates.
    private var compositionHasCandidates = false

    /// `VoiceKeys.candidatesToPick`.
    private var hasCandidatesToPick: Bool {
        guard isComposing, compositionHasCandidates, !isVoiceActive, let status = lastImeStatus else { return false }
        return status.chineseMode && !status.mixedTyping
    }

    private func forgetMarkedText() {
        markedSerial &+= 1
        isMarking = false
        isComposing = false
        compositionHasNoWindow = false
        compositionHasCandidates = false
        isWindowHeldBack = false
        editsSentence = false
        markedLength = 0
        markedStart = nil
        lastMarked = nil
        selectionAtStart = nil
        reportsMarkedRange = true
        textFollowsMarked = false
        followedRect = nil  // text marked after a commit starts elsewhere
    }

    // MARK: Session

    private func ensureSession(client: TextClient?) -> BridgeSession? {
        if let currentSession { return currentSession }
        guard let fresh = sessionFactory() else {
            reportStartFailure(client: client)
            return nil
        }
        fresh.candidatesDidChange = { [weak self] in self?.candidatesDidChange() }
        fresh.correctionApplyRequested = { [weak self] in self?.correctionApplyClicked() }
        toldApplication = nil
        tellApplication(fresh, client ?? self.client)
        // Without a client the session stays as it starts: no plugin.
        if let asking = client ?? self.client { fresh.setPluginsAllowed(Self.allowsPlugins(asking)) }
        currentSession = fresh
        // A session made in a password field (by a menu command) hears of it before anything else.
        if let asking = client ?? self.client, asking.isSecureInputActive { reportPrivateBox() }
        return fresh
    }

    /// No model plugin gets anything from a terminal, nor from a client that cannot be told
    /// apart from one (no bundle identifier).
    private static func allowsPlugins(_ client: TextClient) -> Bool {
        guard let bundle = client.bundleIdentifier else { return false }
        return !ContextReader.terminalBundleIdentifiers.contains(bundle)
    }

    /// The engine does not run: said once, by the caret.
    private func reportStartFailure(client: TextClient?) {
        guard !registry.startFailureReported else { return }
        registry.startFailureReported = true
        guard let client else { return }
        let text = settings().uiLanguageIsChinese ? "知意未能启动" : "Zhiyi failed to start"
        indicator.show(text, caretRect: CaretLocator.rectAtSelection(client: client) ?? .zero,
                       clientWindowLevel: client.windowLevel)
    }

    /// The engine forgot the session: drop what is shown, make a new session.
    @discardableResult
    private func renewSession(client: TextClient) -> BridgeSession? {
        let wasComposing = isComposing
        forgetMarkedText()
        hideWindow()
        if wasComposing { client.clearMarkedText() }
        // The recording went with the session; text that was recognized is the user's.
        commitVoiceText(client: client)
        stopVoicePoll(cancel: false)
        forgetCorrection()
        if let old = currentSession {
            old.candidatesDidChange = nil
            old.correctionApplyRequested = nil
            old.end()
            currentSession = nil
        }
        reportedPrivateBox = false  // a new session has been told nothing
        sentTextAfterCaret = false
        contextClientIdentifier = nil
        return ensureSession(client: client)
    }

    /// One key to the engine; when the session is gone, a new one and the key again, once.
    private func send(_ key: EngineKey, client: TextClient) -> KeyOutput? {
        guard let session = ensureSession(client: client) else { return nil }
        var answer = session.processKey(key)
        if answer.status == .invalidSession {
            guard let fresh = renewSession(client: client) else { return nil }
            var again = key
            again.wasComposing = false
            again.candidateWindowVisible = false
            again.visibleCandidateCount = 0
            answer = fresh.processKey(again)
        }
        if answer.voiceState != .idle { startVoicePoll(client: client) }
        return answer
    }

    private func engineKey(_ virtualKey: UInt32, _ modifiers: EngineModifiers, isKeyUp: Bool)
        -> EngineKey {
        var key = EngineKey(virtualKey: virtualKey, modifiers: modifiers, isKeyUp: isKeyUp)
        key.candidateWindowVisible = window.isVisible
        key.visibleCandidateCount = window.displayedCandidateCount
        key.wasComposing = isComposing
        // Issue #69: every key down of a window that draws the panel (the engine ignores it on a key
        // up and checks the layout and style.expand_on_down itself).
        key.expandSupported = !isKeyUp && window.supportsExpandedPanel
        key.typedMayBeLogged = typedMayBeLogged
        return key
    }

    /// The keys next words that are shown may take, besides the digits and Esc: the arrow keys move the
    /// highlight, Tab types the first or the highlighted word, Space the highlighted one.
    private static let nextWordKeys: Set<UInt32> = [VK.left, VK.up, VK.right, VK.down, VK.tab, VK.space]

    // MARK: Keys the engine did not see

    /// The engine decides what a commit taught by the key after it: Backspace takes it back (the
    /// text was wrong), any other key keeps it, and the same key ends "the period after a number is
    /// a decimal point" (engine.cc Engine::process_key). The Windows text service sends it every
    /// shortcut (tsf/src/text_service_key.cpp `_ProcessKeyEvent`); a Command shortcut cannot be
    /// sent, so before the next key the engine gets a key down that is no key (`VK.noKey`), which
    /// does just that. Not while composing (nothing is left to take back), and not before a digit
    /// or Esc while next words are up: those are theirs, and this key down would drop them.
    private func tellEngineAKeyPassed(before virtualKey: UInt32, flags: ModifierFlags) {
        guard keyPassedEngine else { return }
        // A digit or Esc for next words that are shown is answered by the session without the
        // engine seeing it (SessionManager::process_key): the shortcut is still to be told,
        // before the key after. Words that are only awaited were already dropped above.
        if isPredicting, virtualKey == VK.escape || (0x30...0x39).contains(virtualKey) { return }
        // Issue #87: nor before an arrow key, Tab or Space, which move the highlight over the shown
        // words or type one (the engine closes them itself for those it leaves).
        if isPredicting, Self.nextWordKeys.contains(virtualKey) { return }
        keyPassedEngine = false
        guard !isComposing, let session = currentSession else { return }
        // The lock as it is: the engine takes the state of the Caps Lock from every key down.
        let lock = KeyMap.engineModifiers(for: flags).intersection(.capsLock)
        _ = session.processKey(EngineKey(virtualKey: VK.noKey, modifiers: lock, isKeyUp: false))
    }

    // MARK: Taps and stale compositions

    /// A non-modifier key up the engine ignores otherwise, but which ends a pending Shift / Ctrl
    /// tap. Only when a modifier is down; afterwards the tracker holds `current`.
    private func cancelPendingTap(settledTo current: ModifierFlags) {
        pendingTap = nil
        if tracker.hasModifierDown, let session = currentSession {
            _ = session.processKey(EngineKey(virtualKey: VK.noKey, isKeyUp: true))
        }
        tracker.settle(to: current)
    }

    /// Something the engine does not see was done while a modifier may be held (a menu command, a
    /// click on the candidate window): it is no tap when it comes up.
    private func noteShortcutIfHeld(_ session: BridgeSession) {
        if tracker.hasModifierDown { session.noteShortcut() }
    }

    /// Follows a Shift / Ctrl / Option change: a first modifier going down may start a tap; its
    /// up ends it. A press held longer than `tapTimeLimit` (a key that picks a candidate:
    /// `shortcuts.hold_ms` when that is longer), or with the selection moved meanwhile
    /// (Shift+click and Shift+drag extend a selection) or a mouse button pressed, is not a tap: the
    /// engine is told so by the key up it ignores (`VK.noKey`) before the modifier's own key up.
    /// Returns whether this release is no tap (for the voice key, which the shell reads itself).
    private func trackTap(_ change: ModifierKeyChange, previous: ModifierFlags,
                          client: TextClient) -> Bool {
        if change.isDown {
            let first = previous.isDisjoint(with: [.shift, .control, .option])
            pendingTap = first
                ? PendingTap(virtualKey: change.virtualKey, startedAt: clock(),
                             selection: client.selectedRange(), clicks: mouseClicks?() ?? 0)
                : nil
            return false
        }
        guard let tap = pendingTap, tap.virtualKey == change.virtualKey else { return false }
        pendingTap = nil
        // The engine judges a key that picks by `shortcuts.hold_ms`: not cut short here.
        let current = settings()
        let picks = hasCandidatesToPick && current.selectKeys.contains(change.virtualKey)
        let limit = picks ? max(Self.tapTimeLimit, current.holdLimit) : Self.tapTimeLimit
        var expired = clock() - tap.startedAt > limit
            || tap.clicks != (mouseClicks?() ?? 0)
        if !expired, tap.selection.location != NSNotFound {
            let now = client.selectedRange()
            expired = now.location != NSNotFound && now != tap.selection
        }
        if expired { cancelPendingTap(settledTo: previous) }
        return expired
    }

    /// The application dropped or moved the marked text (a click elsewhere, an autofill): the
    /// engine forgets the composition without committing anything (`endStaleComposition`).
    ///
    /// Applications differ in what they report, so a rule is used only where this client has
    /// shown it can follow it: a selection that lies outside the marked text counts only when it
    /// differs from the one reported right after the last change of the marked text (an
    /// application that pins the selection, or reports one relative to the marked text, reports
    /// the same one every time), and a marked range with no location counts only when the
    /// application gave a location at the start.
    private func isCompositionStale(client: TextClient, markedRange: NSRange? = nil,
                                    readingText: Bool = true) -> Bool {
        guard !isMarking else { return false }
        let serial = callSerial
        let stale = looksStale(client: client, markedRange: markedRange, readingText: readingText)
        // Answers from before and after another call do not belong together: they tell nothing.
        return stale && callSerial == serial
    }

    private func looksStale(client: TextClient, markedRange: NSRange?, readingText: Bool) -> Bool {
        guard isComposing else { return false }
        let marked = markedRange ?? client.markedRange()
        if marked.length == NSNotFound { return false }  // the application does not tell
        if marked.location == NSNotFound { return reportsMarkedRange }
        if marked.length != markedLength { return true }
        let selection = client.selectedRange()
        if selection.location != NSNotFound, selection != selectionAtStart {
            let lower = marked.location
            let upper = marked.location + markedLength
            if selection.location < lower || selection.location > upper { return true }
            if selection.length != NSNotFound, selection.length > 0,
               selection.location + selection.length > upper {
                return true
            }
        }
        // The text of the marked range is not what was marked (an application that changed it
        // on its own: autofill, undo, a script), judged only for an application that gave the
        // marked text back unchanged when it was set and cannot be told apart otherwise.
        // Never read in secure input or in a terminal (`mayReadText`).
        if readingText, textFollowsMarked, mayReadText(client), let shown = lastMarked?.text,
           let current = client.text(in: marked), current != shown {
            return true
        }
        return false
    }

    /// The adapter may ask the client for text: not in secure input (a password field may be the
    /// client by now) and not in a terminal (a command line, not prose). The same rule as the
    /// context read (`ContextReader`); it covers every read of text this adapter makes, the
    /// read-back of its own marked text and the settling of a stale composition included.
    private func mayReadText(_ client: TextClient) -> Bool {
        if client.isSecureInputActive { return false }
        if let bundle = client.bundleIdentifier,
           ContextReader.terminalBundleIdentifiers.contains(bundle) {
            return false
        }
        return true
    }

    /// Whether the application gives back, for its marked range, the text just marked.
    private func markedTextIsReadBack(_ marked: MarkedText, client: TextClient) -> Bool {
        guard mayReadText(client) else { return false }
        let range = client.markedRange()
        guard range.location != NSNotFound, range.length != NSNotFound,
              range.length == marked.text.utf16.count else { return false }
        return client.text(in: range) == marked.text
    }

    /// The composition is checked and, when it is stale, ended (`endStaleComposition`). Returns
    /// whether it was stale. The one check of every entry point: keys, modifier changes,
    /// activation, the window's clicks, the engine's refresh, the menu, `commitComposition`,
    /// `cancelComposition` and `deactivate`. `cancelling`: the caller was asked to drop the
    /// composition (`cancelComposition`), not to keep what was typed.
    @discardableResult
    private func endIfStale(client: TextClient, hideWindow shouldHide: Bool,
                            cancelling: Bool = false) -> Bool {
        guard isCompositionStale(client: client) else { return false }
        endStaleComposition(client: client, hideWindow: shouldHide, cancelling: cancelling)
        return true
    }

    /// The application dropped, moved or rewrote the marked text: the engine forgets the
    /// composition (nothing is committed or learned) and the adapter lets go of it, then what the
    /// application still has marked is settled so that the next composition does not replace it:
    ///
    /// * no marked range any more (or the application does not tell): nothing is inserted or
    ///   removed. A commit would land at the new caret, and `clearMarkedText` could replace the
    ///   user's selection.
    /// * the application rewrote the marked text on its own (it gave the text back truthfully
    ///   until now, and no longer gives the letters that were marked; never in secure input or a
    ///   terminal, where nothing is read): its own text stays where it is, as ordinary text.
    ///   That is the one place text that came from the client is put back, and it goes to the
    ///   range the client itself reported, replacing the very text it gave.
    /// * the marked range is the length that was marked: the adapter's own letters (never text
    ///   read from the client) become ordinary text where they are; for `cancelling`, and in
    ///   secure input, they are removed instead (the application asked for them to go, and a
    ///   password field must not get them). The placeholder is removed in every case.
    /// * the marked range has another length and the application did not prove that it gives
    ///   its text back: what is there is not known, so nothing is touched (a later marked text
    ///   will replace it: the application's own to sort out).
    ///
    /// The adapter lets go of the composition before it calls the client, so that a client that
    /// calls back from `insertText` finds nothing open.
    private func endStaleComposition(client: TextClient, hideWindow shouldHide: Bool,
                                     cancelling: Bool) {
        if let session = currentSession { _ = session.clearComposition() }
        let ours = lastMarked?.text
        let ownLength = markedLength
        let followed = textFollowsMarked
        forgetMarkedText()
        if shouldHide { hideWindow() }
        let serial = markedSerial
        let marked = client.markedRange()
        let marksMatch = marked.length == ownLength
        let proven = followed && mayReadText(client)
        let removeOwn = cancelling || client.isSecureInputActive
        // A key in the middle has begun a new composition: what is marked now is that one's.
        guard markedSerial == serial else { return }
        guard marked.location != NSNotFound, marked.length != NSNotFound, marked.length > 0 else {
            return
        }
        let held = proven ? client.text(in: marked) : nil
        guard markedSerial == serial else { return }
        if let held, !held.isEmpty, held != ours {
            client.insertText(held, replacementRange: textRangeNotFound)
            return
        }
        guard marksMatch, let ours else { return }
        if removeOwn || ours == MarkedText.placeholder {
            client.clearMarkedText()
        } else {
            client.insertText(ours, replacementRange: textRangeNotFound)
        }
    }

    // MARK: Ending a composition

    /// The engine commits what its window highlights and the client's marked text is replaced by
    /// it (`Context::commit_with_source`: the first candidate, the typed letters when there is
    /// none); without text from the engine the marked text is removed. Nothing happens when
    /// nothing is composing.
    private func endCompositionWithCommit(client: TextClient, hideWindow shouldHide: Bool,
                                          checkStale: Bool = true) {
        guard isComposing else { return }
        // The text is not where the engine thinks: a commit would land at the new caret.
        if checkStale, endIfStale(client: client, hideWindow: shouldHide) { return }
        let serial = callSerial
        let marking = markedSerial
        if let session = currentSession {
            let answer = session.commitComposition()
            // The engine computes no next words after this commit (SessionManager::commit_composition).
            if answer.status == .ok {
                apply(answer, client: client, lenient: false, commitMayBringNextWords: false)
            }
        }
        // A key in the middle of the insertion has begun a new composition: that one stays.
        if isComposing, callSerial == serial || markedSerial == marking {
            forgetMarkedText()
            client.clearMarkedText()
        }
        if shouldHide, !isComposing { hideWindow() }
    }

    /// Drops the composition without committing or learning anything: the engine clears it and
    /// the marked text is removed.
    private func abandonComposition(client: TextClient, hideWindow shouldHide: Bool) {
        if let session = currentSession, isComposing { _ = session.clearComposition() }
        if isComposing {
            forgetMarkedText()
            client.clearMarkedText()
        }
        if shouldHide, !isComposing { hideWindow() }
    }

    // MARK: Applying an answer

    /// One answer, in this order: the commit, the marked text, the removal of the marked text,
    /// the window, the language notice. A commit and the new preedit of one answer are therefore always
    /// inserted and marked in this order and never in two answers.
    ///
    /// `lenient` is for the answers to the key ups sent before a key down, which only change the
    /// composition by committing it: an answer that says "no composition and nothing committed"
    /// is not believed there (the answer to the key down that follows carries the truth), and one
    /// that changes nothing shown is not applied again. The answers to modifier events are not
    /// lenient: nothing follows them, and a switch key or Caps Lock bound to "clear" really
    /// ends a composition without a commit.
    ///
    /// `commitMayBringNextWords` false: the call that answered never makes the engine compute next
    /// words, so its commit awaits none. The engine does so in two places only: for a commit made by
    /// a key or a modifier event (SessionManager::process_key, the page buttons included) and for a
    /// picked next word (`commit_next_word`: a digit or a click). It does not for
    /// `commitComposition`, for `setChineseMode`, or for a click on a candidate of a composition.
    private func apply(_ output: KeyOutput, client: TextClient, lenient: Bool,
                       commitMayBringNextWords: Bool = true) {
        let hasCommit = !output.commitText.isEmpty
        let statusAtStart = statusSerial
        // Recognized text that is shown stays in the input box, whatever comes next. Typing goes on
        // while speaking: the recording may have ended just now, then its text comes first.
        if hasCommit || output.composing {
            if liveVoice != nil {
                takeVoice(showingLive: false)
                dropLiveText()
            }
            commitVoiceText(client: client)
        }
        if lenient && !hasCommit && !output.composing {
            noteStatus(output.imeStatus, client: client)
            return
        }

        // Where the commit goes in: over the marked text, or where a next word was picked.
        let start = isComposing ? markedStart : isPredicting ? nextWordsSelection?.location : nil

        // a. The commit replaces the marked text and ends the marking. With nothing left open the
        // engine may send next words later (`candidatesDidChange`). Awaited whatever this
        // adapter's settings say: the engine decides whether it computes them (its settings may be
        // newer, or this adapter's copy may not have parsed), and words it holds must be shown
        // or dropped, never left for a digit (`showNextWords` drops them when they are off here).
        // Awaited also when the same answer switches between Chinese and English: a switch key of
        // style "candidate" tapped in an English word commits the completion in Chinese mode, and
        // the engine computes the words after it (SessionManager::process_key decides by the mode
        // after the switch and by how the text was committed, which the answer does not say).
        // What this adapter remembers changes before the application is told: a key that comes in the
        // middle of the insertion finds things as they will be, and what it shows is newer.
        if hasCommit {
            forgetMarkedText()
            keyPassedEngine = false  // what passed came before this commit
            if !output.composing, !output.predicting, commitMayBringNextWords {
                isAwaitingNextWords = true
            }
            let serial = markedSerial
            client.insertText(output.commitText, replacementRange: textRangeNotFound)
            guard markedSerial == serial else { return }
        }
        // Issue #63: the caret goes back between a pair just typed, or over a closing symbol.
        if output.caretShift != 0, !output.composing {
            shiftCaret(output, client: client)
        }
        if hasCommit, !noteAwaitedPlace(start: start, output: output, client: client) { return }
        // A switch between Chinese and English closes the next words (docs/next-words.md). The
        // engine drops them itself, those still being computed too (the answer has no page, so
        // the window goes below); the close ends this adapter's wait for them. Not for a switch that
        // commits: the words it may bring are that commit's own (the Windows text service shows
        // them). No other `clearComposition` at a switch: in the middle of a held switch shortcut
        // it would make the engine forget that the key is down (Engine::clear_composition), and
        // the auto-repeat would switch back.
        // Issue #62: a switch between Simplified and Traditional is a language switch too.
        let modeChanged = lastImeStatus.map { $0.language != output.imeStatus.language } ?? false
        if modeChanged, isAwaitingNextWords, !hasCommit, !output.composing, !output.predicting {
            closeNextWords(hideWindow: true)
        }

        var content: CandidateWindowContent?
        var cursorInMarked = 0
        let current = settings()
        if output.composing {
            // b. The marked text, unless it is what is open already.
            editsSentence = output.sentence
            var shown = MarkedTextBuilder.present(output, preeditType: current.preeditType,
                                                  pinyinInCandidates: current.pinyinInCandidates,
                                                  drawsMarkedText: reportsMarkedRange)
            if lenient && isComposing && lastMarked == shown.marked && !hasCommit {
                noteStatus(output.imeStatus, client: client)
                return  // nothing changed
            }
            if isMarking || !(isComposing && lastMarked == shown.marked) {
                let starting = !isComposing
                markedSerial &+= 1
                let serial = markedSerial
                isMarking = true
                // Before the application is told: leaving in the middle must end this composition.
                isComposing = true
                markedLength = shown.marked.text.utf16.count
                lastMarked = shown.marked
                // A later key that came in the middle has shown something newer (or ended it).
                defer { if markedSerial == serial { isMarking = false } }
                client.setMarkedText(shown.marked, replacementRange: textRangeNotFound)
                guard markedSerial == serial else { return }
                // What this application reports right after each marked-text update when nobody
                // has touched the caret (some Electron editors report a relative selection whose
                // length grows with the marked text, e.g. {0, len} while markedRange is {2, len}).
                let selection = client.selectedRange()
                guard markedSerial == serial else { return }
                selectionAtStart = selection
                if starting {
                    let range = client.markedRange()
                    let reports = range.location != NSNotFound
                    let follows = markedTextIsReadBack(shown.marked, client: client)
                    guard markedSerial == serial else { return }
                    reportsMarkedRange = reports
                    markedStart = reports ? range.location : nil
                    textFollowsMarked = follows
                    // An application that shows no marked text (it gives no marked range back):
                    // the window shows what is typed (Windows composition_only_hides_window,
                    // ui_element_only), Shift+letter English included.
                    if !reportsMarkedRange {
                        shown = MarkedTextBuilder.present(output, preeditType: current.preeditType,
                                                          pinyinInCandidates: current.pinyinInCandidates,
                                                          drawsMarkedText: false)
                    }
                } else if textFollowsMarked {
                    // It stays a rule only while the application keeps giving the text back.
                    let follows = markedTextIsReadBack(shown.marked, client: client)
                    guard markedSerial == serial else { return }
                    textFollowsMarked = follows
                }
            }
            isComposing = true
            markedLength = shown.marked.text.utf16.count
            lastMarked = shown.marked
            content = shown.window
            compositionHasNoWindow = shown.window == nil
            compositionHasCandidates = !output.page.input.items.isEmpty
            cursorInMarked = shown.marked.cursor
        } else if isComposing {
            // c. Composing ended without a commit.
            forgetMarkedText()
            let serial = markedSerial
            client.clearMarkedText()
            guard markedSerial == serial else { return }
        }

        // d. The window.
        if output.composing, let content {
            isPredicting = false
            shownRevision = output.candidateRevision
            presentWindow(content, client: client, cursorInMarked: cursorInMarked)
        } else if !output.composing, output.predicting,
                  let content = MarkedTextBuilder.presentNextWords(output) {
            showNextWords(content, revision: output.candidateRevision, client: client)
        } else {
            hideWindow()
        }

        // e. The language, when it was switched.
        if statusSerial == statusAtStart { noteStatus(output.imeStatus, client: client) }
    }

    private func presentWindow(_ content: CandidateWindowContent, client: TextClient,
                               cursorInMarked: Int) {
        window.update(content)
        if isWindowHeldBack { return }  // a refresh while the user is elsewhere
        placeWindow(client: client, cursorInMarked: cursorInMarked)
    }

    /// The window of an open composition that is down with nothing holding it back: shown again,
    /// with what it last had. The user is back (a key or modifier going down, a menu command, an
    /// activation) and the call did not show it itself.
    private func restoreWindow(client: TextClient) {
        guard isComposing, !isWindowHeldBack, !window.isVisible, registry.active === self,
              !client.isSecureInputActive, let marked = lastMarked else { return }
        placeWindow(client: client, cursorInMarked: marked.cursor)
    }

    /// Shows the window by the caret, or moves it there, and watches it.
    private func placeWindow(client: TextClient, cursorInMarked: Int, markedRange: NSRange? = nil) {
        endLanguageNotice()  // the candidates take its place
        // A composition with no window (composition only, PR #88; all of it locked with Tab) has
        // none to bring back.
        if isComposing && compositionHasNoWindow { return }
        let serial = markedSerial
        let located = CaretLocator.locate(client: client,
                                          markedRange: markedRange ?? client.markedRange(),
                                          cursorInMarked: cursorInMarked)
        // While the application was asked, a key ended or changed the composition, or the user
        // went elsewhere: a window put up now would stay with nothing to close it.
        guard markedSerial == serial, !isWindowHeldBack, registry.active === self else { return }
        // An application may not give the rectangle of the marked text at the moment of a key and
        // give it a moment later. A window already put by it stays there: a move to a fallback
        // would be undone by the next look, a jump at every key.
        if !(window.isVisible && located.markedStart == nil && followedRect != nil) {
            let rect = located.rect
            if let rect { lastCaretRect = rect }
            if window.isVisible {
                if let rect { window.move(toCaretRect: rect) }
            } else {
                window.show(caretRect: rect ?? lastCaretRect ?? .zero,
                            clientWindowLevel: client.windowLevel)
            }
            followedRect = located.markedStart
        }
        startWatch()
    }

    // MARK: The language switched to
    // Issue #128, style.language_notice (tsf/src/text_service_language_notice.cpp): the menu bar
    // button always says the language; this says it once more where the user looks.

    /// Stores the switch states. When the user switched the language, shows it by the caret. The first
    /// state seen after activation is only stored. Caps Lock shows as English: it is no switch,
    /// nor is a switch under it.
    private func noteStatus(_ status: ImeStatus, client: TextClient) {
        let previous = lastImeStatus
        statusSerial &+= 1
        lastImeStatus = status
        guard settings().languageNotice, let previous, previous.language != status.language,
              !previous.capsLock, !status.capsLock else { return }
        endLanguageNotice()
        languageNotice = LanguageNoticeState(language: status.language, since: clock())
        if placeLanguageNotice(client: client) || languageNotice == nil { return }
        // Some applications know the caret only a moment later.
        languageNoticeTimer = watchTimers(Self.languageNoticeRetryInterval) { [weak self] in
            self?.languageNoticeTick()
        }
    }

    private func languageNoticeTick() {
        guard let notice = languageNotice, !notice.shown, let client, registry.active === self,
              notice.looksLeft > 0 else { return stopLanguageNoticeTimer() }
        guard callDepth == 0 else { return }
        languageNotice?.looksLeft -= 1
        if placeLanguageNotice(client: client) { stopLanguageNoticeTimer() }
    }

    /// Whether there is nothing more to look for. Where the caret stays unknown it is shown by the
    /// pointer, as it was at the first look, and stays there. That is a place for this notice only,
    /// never for the candidate window or a composition.
    private func placeLanguageNotice(client: TextClient) -> Bool {
        guard let language = languageNotice?.language, !client.isSecureInputActive else { return true }
        guard !isComposing, !isPredicting, liveVoice == nil, !isWindowHeldBack else { return false }
        let rect = CaretLocator.rectAtSelection(client: client)
        // While the application was asked, a key may have ended it.
        guard languageNotice?.language == language, !isComposing else { return true }
        var place = rect.flatMap { $0.height > 0 ? $0 : nil }
        if place == nil, let notice = languageNotice {
            if notice.pointer == nil, let point = pointer?() {
                languageNotice?.pointer = CGRect(x: point.x, y: point.y - 16, width: 1, height: 16)
            }
            let late = clock() - notice.since + Self.languageNoticeReserve >= settings().languageNoticeTime
            guard notice.looksLeft == 0 || late else { return false }
            place = languageNotice?.pointer
        }
        guard let place else { return true }
        languageNotice?.shown = true
        indicator.showLanguage(language, caretRect: place, clientWindowLevel: client.windowLevel,
                               duration: settings().languageNoticeTime)
        return true
    }

    private func endLanguageNotice() {
        stopLanguageNoticeTimer()
        guard let notice = languageNotice else { return }
        languageNotice = nil
        if notice.shown { indicator.hide() }
    }

    private func stopLanguageNoticeTimer() {
        languageNoticeTimer?.cancel()
        languageNoticeTimer = nil
    }

    // MARK: Context

    /// A key that may start text input with no composition open: tell the engine the text before
    /// the caret, or that this is another input box whose text is unknown. As the Windows text
    /// service (tsf/src/text_service_key.cpp `_ProcessKeyEvent`): only where the model
    /// recommends (Chinese mode, or English with word completion), and only for the keys of
    /// `startsTextInput`. Whatever is switched on: with no units to read (`contextReadUnits` 0) the
    /// box is reported with an empty text and the application is not asked. (A private box never
    /// gets here: `handleKeyDown` reports it.)
    /// Returns what was read when the application was asked for text (nil when it was not).
    @discardableResult
    private func readContextIfStarting(virtualKey: UInt32, modifiers: EngineModifiers,
                                       client: TextClient) -> ContextReader.Result? {
        // The state the engine last answered; before any answer the engine's default (Chinese).
        let status = lastImeStatus ?? ImeStatus()
        guard !isComposing, !isVoiceActive,
              Self.startsTextInput(virtualKey: virtualKey, modifiers: modifiers,
                                   mixed: status.mixedTyping) else { return nil }
        guard status.chineseMode || status.englishWords,
              let session = ensureSession(client: client) else { return nil }
        let result = sendContext(of: client, to: session)
        // With no units to read ContextReader answers an empty text without asking.
        return contextUnits > 0 ? result : nil
    }

    /// How many units before the caret are read: 混输 has a number of its own.
    private var contextUnits: Int {
        lastImeStatus?.mixedTyping == true ? settings().mixedContextReadUnits : settings().contextReadUnits
    }

    /// The text before the caret to the engine, or that this is another input box whose text is
    /// unknown; then the text after the caret, at least `after` units, when something wants it.
    /// Nothing in secure input; a terminal is a box whose text is unknown, which is all that the
    /// models on this computer need to hear (`ContextReader`). Returns what was read before it.
    @discardableResult
    private func sendContext(of client: TextClient, to session: BridgeSession, after: Int = 0)
        -> ContextReader.Result {
        let current = settings()
        let afterUnits = max(after, lastImeStatus?.mixedTyping == true ? current.mixedAfterCaretUnits
                                                                       : current.afterCaretUnits)
        let identifier = client.clientIdentifier ?? client.bundleIdentifier
        let newInputBox = identifier != contextClientIdentifier
        let result = ContextReader.read(from: client, maximum: contextUnits)
        switch result {
        case .skipped:
            if client.isSecureInputActive { return result }
            if newInputBox {
                session.setContext("", textRead: false, newInputBox: true)
                contextClientIdentifier = identifier
            }
            return result
        case .text(let text):
            session.setContext(text, textRead: true, newInputBox: false)
            sentTextAfterCaret = false
        case .unavailable:
            session.setContext("", textRead: false, newInputBox: newInputBox)
            if newInputBox { sentTextAfterCaret = false }
        }
        // What was sent for another place is taken back when nothing takes its place.
        let following = ContextReader.readAfter(from: client, maximum: afterUnits)
        if !following.isEmpty || sentTextAfterCaret {
            session.setTextAfterCaret(following)
            sentTextAfterCaret = !following.isEmpty
        }
        contextClientIdentifier = identifier
        return result
    }

    /// The box a recording would be for, before the voice key press goes to the engine (Windows
    /// `_report_box_for_voice`). A private state left from a password field is lifted; the text is
    /// read only for a voice plugin, as Windows does (the built-in recognizer takes none). Secure
    /// input is always known on macOS, so there is no box that cannot be asked.
    private func reportBoxForVoice(_ client: TextClient) {
        leavePrivateBox()
        guard settings().voicePluginChosen, let session = currentSession else { return }
        sendContext(of: client, to: session)
    }

    // MARK: Auto pair (issue #63) and the space before an English word
    // The Windows text service: tsf/src/text_service_key.cpp (types_symbol, the caret reads),
    // text_before_caret.cpp (read_caret_neighbors, caret_before_for_spacing), caret_edit.cpp
    // (shift_caret, delete_pair_around_caret).

    /// What is read around the caret for a key down: both neighbours for a key that types a symbol
    /// (auto pair), else the character before the caret for a letter that starts a composition
    /// (a space before an English word; in 混输 for every key that may start a line). Nothing in
    /// secure input or a terminal.
    private func caretText(virtualKey: UInt32, modifiers: EngineModifiers,
                           contextRead: ContextReader.Result?, client: TextClient) -> CaretText {
        let current = settings()
        guard !isVoiceActive, mayReadText(client) else { return CaretText() }
        if current.autoPairWanted, Self.typesSymbol(virtualKey: virtualKey, modifiers: modifiers) {
            return caretNeighbours(client: client)
        }
        let status = lastImeStatus ?? ImeStatus()
        let starts = status.mixedTyping
            ? Self.startsTextInput(virtualKey: virtualKey, modifiers: modifiers, mixed: true)
            : (0x41...0x5A).contains(virtualKey) && modifiers.isDisjoint(with: [.control, .alt])
        guard status.mixedTyping ? current.mixedCaretBeforeWanted : current.caretBeforeWanted,
              !isComposing, starts, status.chineseMode else { return CaretText() }
        let before: UInt32?
        switch contextRead {
        case .text(let text)?:
            // The text read for the model this key: its last code point (none: the start).
            before = text.unicodeScalars.last.map { Self.knownCharacter($0.value) } ?? 0
        case .skipped?:
            before = nil
        case .unavailable?, nil:
            before = characterBeforeSelection(client: client)
        }
        guard let before else { return CaretText() }
        return CaretText(beforeOnly: true, before: before)
    }

    /// The keys that type a symbol for auto pair (Windows `types_symbol`): a punctuation key of the
    /// main keyboard (VK_OEM_*), or Shift with a main-row digit; not with Control or Option. The
    /// keypad has keys of its own (KeyMap), which never count.
    static func typesSymbol(virtualKey: UInt32, modifiers: EngineModifiers) -> Bool {
        guard modifiers.isDisjoint(with: [.control, .alt]) else { return false }
        switch virtualKey {
        case 0xBA...0xC0, 0xDB...0xDF, VK.oem102:
            return true
        case 0x30...0x39:
            return modifiers.contains(.shift)
        default:
            return false
        }
    }

    /// The UTF-16 units on either side of the caret, or of the marked text while composing; 0 for
    /// the start or the end of the text. Unreadable (nothing sent) with text selected, when the
    /// application does not tell, and in an application where the caret cannot be moved back
    /// between a pair (`caretMovesBack`).
    private func caretNeighbours(client: TextClient) -> CaretText {
        guard caretMovesBack(client: client) else { return CaretText() }
        let range: NSRange
        if isComposing {
            range = client.markedRange()
            guard range.location != NSNotFound, range.length != NSNotFound, range.length > 0
            else { return CaretText() }
        } else {
            range = client.selectedRange()
            guard range.location != NSNotFound, range.length == 0 else { return CaretText() }
        }
        var before: UInt32 = 0
        if range.location > 0 {
            // Two units, so that the second half of a pair is seen as such.
            let start = max(0, range.location - 2)
            guard let text = client.text(in: NSRange(location: start, length: range.location - start)),
                  let last = text.utf16.last else { return CaretText() }
            before = Self.knownUnit(last)
        }
        let end = range.location + range.length
        var after: UInt32 = 0
        let length = ContextReader.toldLength(of: client, holding: end)
        if length.map({ end < $0 }) ?? true {
            let count = length.map { min(2, $0 - end) } ?? 2
            var text = client.text(in: NSRange(location: end, length: count))
            // The last character alone, where a range past the end is not answered.
            if text == nil, length == nil { text = client.text(in: NSRange(location: end, length: 1)) }
            // With a length that cannot be right, nothing to read is the end of the text.
            guard text != nil || (length == nil && client.documentLength != nil) else { return CaretText() }
            after = text?.utf16.first.map { Self.knownUnit($0) } ?? 0
        }
        return CaretText(readable: true, before: before, after: after)
    }

    /// The code point before the selection (a space before an English word), read alone: two
    /// units, so that a pair is joined. 0 at the start of the text; nil when it cannot be read.
    private func characterBeforeSelection(client: TextClient) -> UInt32? {
        let selection = client.selectedRange()
        guard selection.location != NSNotFound, selection.location >= 0 else { return nil }
        if selection.location == 0 { return 0 }
        let start = max(0, selection.location - 2)
        guard let text = client.text(in: NSRange(location: start, length: selection.location - start))
        else { return nil }
        return text.unicodeScalars.last.map { Self.knownCharacter($0.value) } ?? 0
    }

    /// An object (U+FFFC) or a character the application could not give whole (U+FFFD: half of a
    /// pair) counts as nothing (Windows: TS_CHAR_EMBEDDED and a lone half read as 0).
    private static func knownCharacter(_ value: UInt32) -> UInt32 {
        value == 0xFFFC || value == 0xFFFD ? 0 : value
    }

    private static func knownUnit(_ unit: UInt16) -> UInt32 {
        knownCharacter(UInt32(unit))
    }

    /// Whether symbols are paired in this application. Windows sends the neighbours only where it can
    /// move the caret (TSF can everywhere it can read); IMKTextInput has no call for it
    /// (TextClient.retype), so the first pair in an application is the try: `shiftCaret` keeps how
    /// it went and takes back what the failed one typed. The user's own text is never used to try it.
    /// Where it did not work nothing is read and symbols are not paired.
    private func caretMovesBack(client: TextClient) -> Bool {
        guard let bundle = client.bundleIdentifier else { return false }
        return registry.caretMoves[bundle] ?? true
    }

    /// Moves the caret by the answer's `caretShift` after its commit is inserted: back between the
    /// pair (and remembered for Backspace), or over the closing symbol. Only the shifts the Windows
    /// text service accepts; where the move fails the caret stays, and the application is not
    /// asked to pair again.
    private func shiftCaret(_ output: KeyOutput, client: TextClient) {
        let shift = output.caretShift
        let committed = Array(output.commitText.utf16)
        guard shift == 1 || (shift < 0 && -shift <= committed.count) else { return }
        let selection = client.selectedRange()
        // The application must show the commit inserted (the caret after it) before the caret
        // can be moved; one whose selection lags behind (or says nothing) counts as one where the
        // move did not work, unless it was seen to work before.
        guard selection.location != NSNotFound, selection.length == 0,
              selection.location >= committed.count, selection.location + shift >= 0 else {
            if let bundle = client.bundleIdentifier, registry.caretMoves[bundle] != true {
                registry.caretMoves[bundle] = false
            }
            return
        }
        let target = selection.location + shift
        // What the caret goes behind: the opening symbol just typed, or the closing one there is.
        let crossed = shift == 1 ? client.text(in: NSRange(location: selection.location, length: 1))
            : String(decoding: committed.dropLast(-shift).suffix(1), as: UTF16.self)
        let moved = crossed.map { $0.utf16.count == 1 && client.retype($0, endingAt: target) } ?? false
        // The first pair in an application is the try (caretMovesBack); a failure marks the
        // application at any time.
        if let bundle = client.bundleIdentifier, registry.caretMoves[bundle] != false {
            registry.caretMoves[bundle] = moved
        }
        guard moved else {
            if shift == 1 {
                typeClosing(crossed, caret: selection.location, client: client)
            } else {
                takeBackClosing(committed, shift: shift, caret: selection.location, client: client)
            }
            return
        }
        if shift == -1, committed.count >= 2 {
            autoPair = AutoPairMark(client: client.clientIdentifier ?? client.bundleIdentifier,
                                    open: committed[committed.count - 2],
                                    close: committed[committed.count - 1])
        }
    }

    /// Brackets, whose halves have a key each. Not the quotes: one key types both in turn, and the engine
    /// counts a pair as closed.
    private static let bracketPairs: Set<String> = [
        "（）", "《》", "〈〉", "【】", "〔〕", "〖〗", "｛｝", "［］", "()", "[]", "{}",
    ]

    /// The caret could not be moved over the closing symbol: it is typed, as where nothing is paired.
    private func typeClosing(_ closing: String?, caret: Int, client: TextClient) {
        guard let closing, client.selectedRange() == NSRange(location: caret, length: 0) else { return }
        client.insertText(closing, replacementRange: textRangeNotFound)
    }

    /// The first pair in an application turned out to leave the caret behind it: the closing bracket
    /// goes, as if nothing had been paired. Only what was just typed, and only where the
    /// application shows it before the caret.
    private func takeBackClosing(_ committed: [UInt16], shift: Int, caret: Int, client: TextClient) {
        guard shift == -1, committed.count >= 2, caret >= 2 else { return }
        let pair = Array(committed.suffix(2))
        guard Self.bracketPairs.contains(String(decoding: pair, as: UTF16.self)),
              client.selectedRange() == NSRange(location: caret, length: 0),
              let text = client.text(in: NSRange(location: caret - 2, length: 2)), Array(text.utf16) == pair
        else { return }
        // Not an empty insertion over the closing one: TextEdit leaves the text as it is (macOS 27.3).
        client.insertText(String(decoding: pair.prefix(1), as: UTF16.self),
                          replacementRange: NSRange(location: caret - 2, length: 2))
    }

    /// Backspace alone (Shift allowed) right after a pair was typed, nothing composed or recorded,
    /// in the same input box, the caret between the two halves with nothing selected: both go.
    private func deleteAutoPair(_ pair: AutoPairMark, key: KeyInput, client: TextClient) -> Bool {
        guard KeyMap.virtualKey(forKeyCode: key.keyCode) == VK.back,
              key.flags.isDisjoint(with: [.control, .option, .command]),
              !isComposing, !isVoiceActive, mayReadText(client),
              pair.client == (client.clientIdentifier ?? client.bundleIdentifier) else { return false }
        let selection = client.selectedRange()
        guard selection.location != NSNotFound, selection.location >= 1, selection.length == 0
        else { return false }
        let around = NSRange(location: selection.location - 1, length: 2)
        guard let text = client.text(in: around), Array(text.utf16) == [pair.open, pair.close]
        else { return false }
        client.insertText("", replacementRange: around)
        return true
    }

    /// The keys that may start text input (Windows `can_start_text_input`): no Control or Option,
    /// and a letter, a main-row digit, Space or a punctuation key (VK_OEM_*). Keypad keys, Return,
    /// Tab, the arrows and the function keys do not. `mixed`: 混输 is typed, where the digits of the
    /// keypad start a line too.
    static func startsTextInput(virtualKey: UInt32, modifiers: EngineModifiers,
                                mixed: Bool = false) -> Bool {
        guard modifiers.isDisjoint(with: [.control, .alt]) else { return false }
        switch virtualKey {
        case 0x41...0x5A, 0x30...0x39, VK.space,
             VK.oem1, VK.oemPlus, VK.oemComma, VK.oemMinus, VK.oemPeriod, VK.oem2, VK.oem3,
             VK.oem4, VK.oem5, VK.oem6, VK.oem7, Self.oem8, VK.oem102:
            return true
        case VK.numpad0...(VK.numpad0 + 9):
            return mixed
        default:
            return false
        }
    }

    /// VK_OEM_8: no key of an ANSI or ISO Mac keyboard maps to it (KeyMap), listed for parity.
    private static let oem8: UInt32 = 0xDF
}
