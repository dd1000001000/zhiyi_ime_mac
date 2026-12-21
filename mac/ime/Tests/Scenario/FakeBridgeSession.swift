// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A scripted engine session. It models what the real one does where the adapter depends on it:
//  * it remembers the composition it last showed (`shown`), and a key up, focusIn and the like
//    answer with that same composition, because the real engine reports the state of the session in
//    every answer (an answer with `composing == false` would make the adapter close the marked text);
//  * answers to key downs come from `keyScript` (first in, first out), then from `onKeyDown`, and
//    when both are empty the key is not handled and the composition stays as it is;
//  * the switch states change as the real ones do (the toggles flip, switchInputMode sets ...).
// `invalid` makes every call answer `.invalidSession`.
//
// With `modelsNextWords` it also keeps next words as SessionManager does (session_manager.cc
// process_key, commit_brings_next_words, schedule_next_words, next_words_done, refresh_candidates,
// commit_next_word):
//  * only two things start a request on the "worker" (`scheduledGeneration`): a commit made by
//    `processKey` that leaves no composition and passes commit_brings_next_words, and a picked next
//    word. `commitComposition`, `setChineseMode` and a click on a composition candidate start none.
//    commit_brings_next_words: the text has a letter or a character above ASCII; in Chinese mode
//    (the mode AFTER a switch made by the same key) it was committed as a candidate (`commitsAreRaw`
//    false), in English mode it ends with a space. A switch key of style "candidate" tapped in an
//    English word therefore brings Chinese next words; "code" commits raw letters and brings none;
//  * the test finishes the request with `finishNextWords`, which keeps the words only when no key
//    down, clear, commit or focus out came since (`nextGeneration`) and then notifies;
//  * a main-row digit picks one of the words held (English ones with a space) and asks for the next
//    page; with `learningMode` Control+digit types the word's translation (`nextWordGlosses`; with
//    `digitsTypeTranslation` the two are swapped; no translation: eaten, the page stays); Shift, Alt
//    and, without learning mode, Control make a digit pick nothing. Esc drops the words (eaten), a
//    modifier key keeps them, any other key down drops them and is answered as usual;
//  * a switch between Chinese and English, or the Caps Lock key, drops the words held, but not a
//    request still on the worker (the server moves the generation then only when it held words);
//  * a click picks a word; `refreshCandidates` answers the page, or fails with nothing open.

import CoreGraphics
import Foundation

@MainActor
final class FakeBridgeSession: BridgeSession {
    let sessionID: UInt32
    let trace: EventTrace
    var candidatesDidChange: (@MainActor () -> Void)?

    private(set) var ended = false
    var invalid = false

    /// The composition the engine shows now (what echo answers carry).
    private(set) var shown = KeyOutput()
    var imeStatus = ImeStatus()

    /// Answers for the next key downs, in order.
    var keyScript: [KeyOutput] = []
    /// Answers for the next key ups (modifier events included), in order; empty: echo.
    var keyUpScript: [KeyOutput] = []
    /// Called for a key down when `keyScript` is empty; nil: echo.
    var onKeyDown: ((EngineKey) -> KeyOutput?)?
    var onSelect: ((Int, UInt64) -> KeyOutput?)?
    /// Overrides of the other answers (nil: the default behaviour described in each method).
    var commitAnswer: KeyOutput?
    var clearAnswer: KeyOutput?
    var setChineseAnswer: KeyOutput?
    /// The answer of refreshCandidates(); nil: echo.
    var refreshAnswer: KeyOutput?
    /// The text `commitComposition()` commits when the engine has a composition and no
    /// `commitAnswer`: the typed letters without the engine's syllable marks.
    var rawTyped: String?

    // MARK: Next words (see the header)

    var modelsNextWords = false
    /// "zh" or "en": the language of the next words (`entry.next_lang`), by the mode at the commit.
    private(set) var nextWordsLanguage = "zh"
    /// The commits `processKey` answers now are raw letters, punctuation or digits, not a picked
    /// candidate (the CommitSource of the engine, which its answer does not carry).
    var commitsAreRaw = false
    /// learning_mode_shown and learning.digits_type_translation.
    var learningMode = false
    var digitsTypeTranslation = false
    /// The translations the window shows by the next words (learning mode); a word not here has none.
    var nextWordGlosses: [String: String] = [:]
    /// The words the session holds (`entry.next_words`).
    private(set) var heldNextWords: [String] = []
    /// `entry.next_generation`.
    private(set) var nextGeneration = 0
    /// The generation of the request on the worker, nil when none was made.
    private(set) var scheduledGeneration: Int?
    private var nextRevision: UInt64 = 500

    init(id: UInt32, trace: EventTrace) {
        self.sessionID = id
        self.trace = trace
    }

    private func log(_ call: SessionCall) { trace.add(.session(sessionID, call)) }

    private var failedAnswer: KeyOutput {
        var out = KeyOutput()
        out.status = .invalidSession
        return out
    }

    /// The answer of a call that did not change the composition.
    func echo(eaten: Bool = false) -> KeyOutput {
        var out = shown
        out.status = .ok
        out.result = .accepted
        out.eaten = eaten
        out.keyHandled = false
        out.keyUpHandled = false
        out.commitText = ""
        out.imeStatus = imeStatus
        return out
    }

    /// Takes an answer as the new state of the session.
    private func adopt(_ out: KeyOutput) -> KeyOutput {
        guard out.status == .ok else { return out }
        var state = out
        state.commitText = ""
        state.eaten = false
        state.result = .accepted
        state.keyHandled = false
        state.keyUpHandled = false
        if !out.composing && !out.predicting {
            state.displayPreedit = PreeditUnits()
            state.logicalPreedit = PreeditUnits()
            state.page = CandidatePage()
        }
        shown = state
        imeStatus = out.imeStatus
        return out
    }

    private var typedLetters: String {
        rawTyped ?? shown.logicalPreedit.text.replacingOccurrences(of: "'", with: "")
    }

    // MARK: Next words

    private static let modifierKeys: Set<UInt32> = [
        VK.shift, VK.control, VK.menu, VK.leftShift, VK.rightShift, VK.leftControl, VK.rightControl,
        VK.leftMenu, VK.rightMenu, VK.leftWin, VK.rightWin, VK.capital,
    ]

    private func dropNextWords() {
        heldNextWords = []
        nextGeneration += 1
    }

    private func scheduleNextWords() {
        heldNextWords = []
        nextGeneration += 1
        scheduledGeneration = nextGeneration
    }

    /// The page of the words held (fill_next_words_presentation).
    private func nextWordsAnswer(eaten: Bool) -> KeyOutput {
        var out = Reply.closed(eaten: eaten, status: imeStatus)
        out.predicting = !heldNextWords.isEmpty
        if out.predicting {
            out.page.input = CandidatePageInput(items: heldNextWords.map { CandidateItem(text: $0) },
                                                highlighted: 0)
        }
        out.candidateRevision = nextRevision
        return out
    }

    /// commit_next_word: the word (English with a space) or its translation, and the next page is
    /// asked for. A translation that is not there: the key does nothing and the page stays.
    private func commitNextWord(_ index: Int, translation: Bool = false) -> KeyOutput {
        let word = heldNextWords[index]
        var text = nextWordsLanguage == "en" ? word + " " : word
        if translation {
            guard let gloss = nextWordGlosses[word] else {
                var out = nextWordsAnswer(eaten: true)
                out.keyHandled = true
                return out
            }
            text = gloss
        }
        nextRevision += 1
        scheduleNextWords()
        var out = Reply.commit(text, status: imeStatus)
        out.keyHandled = true
        out.candidateRevision = nextRevision
        shown = KeyOutput()
        return out
    }

    /// The worker is done (next_words_done): the words are kept and the client is told, unless a
    /// key or a close came since the request. Returns whether they were kept and told.
    @discardableResult
    func finishNextWords(_ words: [String], notify: Bool = true) -> Bool {
        guard let scheduled = scheduledGeneration, scheduled == nextGeneration, !shown.composing,
              !words.isEmpty, !ended else { return false }
        scheduledGeneration = nil
        heldNextWords = words
        nextRevision += 1
        if notify { candidatesDidChange?() }
        return true
    }

    /// The part of SessionManager::process_key before the engine. nil: the key goes on.
    private func nextWordsKey(_ key: EngineKey) -> KeyOutput? {
        guard modelsNextWords, !key.isKeyUp, !Self.modifierKeys.contains(key.virtualKey) else { return nil }
        if !heldNextWords.isEmpty, !shown.composing {
            let combined = !key.modifiers.isDisjoint(with: [.shift, .control, .alt])
            let control = key.modifiers.contains(.control)
            let noPick = !key.modifiers.isDisjoint(with: [.shift, .alt]) || (control && !learningMode)
            var index = -1
            if !noPick, key.virtualKey >= 0x31, key.virtualKey <= 0x39 { index = Int(key.virtualKey - 0x31) }
            if !noPick, key.virtualKey == 0x30 { index = 9 }
            if index >= 0, index < heldNextWords.count {
                let swapped = learningMode && digitsTypeTranslation
                return commitNextWord(index, translation: learningMode && control != swapped)
            }
            if key.virtualKey == VK.escape, !combined {
                dropNextWords()
                var out = nextWordsAnswer(eaten: true)
                out.keyHandled = true
                return out
            }
        }
        dropNextWords()
        return nil
    }

    /// commit_brings_next_words (session_manager.cc).
    private func commitBringsNextWords(_ text: String, chinese: Bool) -> Bool {
        if text.isEmpty { return false }
        if chinese {
            if commitsAreRaw { return false }
        } else if !text.hasSuffix(" ") {
            return false
        }
        return text.unicodeScalars.contains { $0.value >= 0x80 || $0.properties.isAlphabetic }
    }

    /// After the engine: a switch between Chinese and English, or the Caps Lock key, drops the words
    /// held; words still held go with the answer; then a commit with nothing left open may ask for
    /// next words (the order of process_key).
    private func afterKey(_ out: KeyOutput, key: EngineKey, chineseBefore: Bool) -> KeyOutput {
        guard modelsNextWords, out.status == .ok else { return out }
        let capsLockDown = key.virtualKey == VK.capital && !key.isKeyUp
        if out.imeStatus.chineseMode != chineseBefore || capsLockDown, !heldNextWords.isEmpty {
            dropNextWords()
        }
        var answer = out
        if !out.composing, !heldNextWords.isEmpty {
            let page = nextWordsAnswer(eaten: out.eaten)
            answer.predicting = true
            answer.page = page.page
            answer.candidateRevision = page.candidateRevision
        }
        let chinese = out.imeStatus.chineseMode
        if !out.composing, commitBringsNextWords(out.commitText, chinese: chinese) {
            nextWordsLanguage = chinese ? "zh" : "en"
            scheduleNextWords()
        }
        return answer
    }

    // MARK: Keys

    func processKey(_ key: EngineKey) -> KeyOutput {
        log(.key(key))
        if ended || invalid { return failedAnswer }
        let chineseBefore = imeStatus.chineseMode
        let engine = { (out: KeyOutput) in self.afterKey(out, key: key, chineseBefore: chineseBefore) }
        if key.isKeyUp {
            if !keyUpScript.isEmpty { return engine(adopt(keyUpScript.removeFirst())) }
            return engine(echo())
        }
        if let handled = nextWordsKey(key) { return handled }
        if !keyScript.isEmpty { return engine(adopt(keyScript.removeFirst())) }
        if let out = onKeyDown?(key) { return engine(adopt(out)) }
        return engine(echo())
    }

    func selectCandidate(index: Int, revision: UInt64) -> KeyOutput {
        log(.select(index: index, revision: revision))
        if ended || invalid { return failedAnswer }
        if modelsNextWords, !heldNextWords.isEmpty, !shown.composing, index >= 0,
           index < heldNextWords.count {
            return commitNextWord(index)
        }
        if let out = onSelect?(index, revision) { return adopt(out) }
        if revision != shown.candidateRevision {
            var out = echo(eaten: true)
            out.status = .staleCandidate
            return out
        }
        guard index >= 0, index < shown.page.input.items.count else { return echo(eaten: true) }
        return adopt(Reply.commit(shown.page.input.items[index].text))
    }

    /// A click on a cell of the expanded panel; `onSelectGlobal` answers, else a stale revision is
    /// stale and a cell of the shown panel is committed.
    var onSelectGlobal: ((Int, UInt64) -> KeyOutput?)?
    /// Answers the panel's button and wheel; nil: what is shown, or a failure with nothing open.
    var onPanelAction: ((ExpandedPanelAction) -> KeyOutput?)?

    func selectGlobalCandidate(index: Int, revision: UInt64) -> KeyOutput {
        log(.selectGlobal(index: index, revision: revision))
        if ended || invalid { return failedAnswer }
        if let out = onSelectGlobal?(index, revision) { return adopt(out) }
        if revision != shown.candidateRevision {
            var out = echo(eaten: true)
            out.status = .staleCandidate
            return out
        }
        guard let view = shown.expanded, index - view.firstIndex >= 0,
              index - view.firstIndex < view.cells.count else { return echo(eaten: true) }
        return adopt(Reply.commit(view.cells[index - view.firstIndex].text))
    }

    func expandedPanel(_ action: ExpandedPanelAction, candidateWindowVisible: Bool,
                       visibleCandidateCount: Int, expandSupported: Bool) -> KeyOutput {
        log(.expandedPanel(action, visible: candidateWindowVisible, count: visibleCandidateCount,
                           supported: expandSupported))
        if ended || invalid { return failedAnswer }
        if let out = onPanelAction?(action) { return adopt(out) }
        guard shown.composing else {
            var out = KeyOutput()
            out.status = .processFailed
            out.imeStatus = imeStatus
            return out
        }
        return echo()
    }

    func commitComposition() -> KeyOutput {
        log(.commit)
        if ended || invalid { return failedAnswer }
        if modelsNextWords { dropNextWords() }
        if let commitAnswer { return adopt(commitAnswer) }
        if shown.composing { return adopt(Reply.commit(typedLetters, eaten: false)) }
        return echo()
    }

    func clearComposition() -> KeyOutput {
        log(.clear)
        if ended || invalid { return failedAnswer }
        if modelsNextWords { dropNextWords() }
        if let clearAnswer { return adopt(clearAnswer) }
        return adopt(Reply.closed(eaten: false, status: imeStatus))
    }

    func focusIn() -> KeyOutput {
        log(.focusIn)
        if ended || invalid { return failedAnswer }
        return echo()
    }

    func focusOut() -> KeyOutput {
        log(.focusOut)
        if ended || invalid { return failedAnswer }
        if modelsNextWords { dropNextWords() }
        return echo()
    }

    func refreshCandidates() -> KeyOutput {
        log(.refresh)
        if ended || invalid { return failedAnswer }
        if modelsNextWords, !shown.composing {
            if !heldNextWords.isEmpty { return nextWordsAnswer(eaten: false) }
            var failed = KeyOutput()
            failed.status = .processFailed
            return failed
        }
        if let refreshAnswer { return adopt(refreshAnswer) }
        return echo()
    }

    // MARK: Switch states

    func setChineseMode(_ chinese: Bool) -> KeyOutput {
        log(.setChinese(chinese))
        if ended || invalid { return failedAnswer }
        imeStatus.chineseMode = chinese
        if let setChineseAnswer { return adopt(setChineseAnswer) }
        if shown.composing { return adopt(Reply.commit(typedLetters, eaten: false, status: imeStatus)) }
        return echo()
    }

    /// Whether Traditional is ticked in the settings (SET_LANGUAGE kHant is refused when not).
    var traditionalTicked = true
    /// Whether Simplified is ticked in the settings (SET_LANGUAGE kHans is refused when not).
    var simplifiedTicked = true
    /// Whether Traditional's data is installed (tickLanguage answers .noData when not).
    var traditionalDataInstalled = true
    /// tickLanguage(_, write: true) queued the settings patch that ticks the language; the test
    /// applies it (`applyLanguageTick`), as the writer would.
    private(set) var languageTickQueued: Language?

    /// As SessionManager::tick_language.
    func tickLanguage(_ language: Language, write: Bool) -> LanguageTick {
        log(.tickLanguage(language, write))
        if ended || invalid { return .failed }
        let ticked: Bool
        switch language {
        case .traditional:
            if !traditionalDataInstalled { return .noData }
            ticked = traditionalTicked
        case .simplified:
            ticked = simplifiedTicked
        default:
            return .failed
        }
        if ticked { return .ticked }
        if !write { return .notTicked }
        languageTickQueued = language
        return .queued
    }

    /// The writer applied the queued tick: the language is ticked from now on.
    func applyLanguageTick() {
        switch languageTickQueued {
        case .traditional?: traditionalTicked = true
        case .simplified?: simplifiedTicked = true
        default: break
        }
        languageTickQueued = nil
    }

    /// Issue #62: every language is ticked (Next: Simplified, English, Traditional); a change
    /// commits the letters typed, as setChineseMode.
    func setLanguage(_ language: Language) -> KeyOutput {
        log(.setLanguage(language))
        if ended || invalid { return failedAnswer }
        var wanted = language
        if wanted == .next {
            wanted = imeStatus.language == .simplified ? .english
                : imeStatus.language == .english ? .traditional : .simplified
        }
        guard wanted != imeStatus.language else { return echo() }
        // A language not ticked in the settings: the engine stays where it is.
        if wanted == .traditional && !traditionalTicked { return echo() }
        if wanted == .simplified && !simplifiedTicked { return echo() }
        imeStatus.chineseMode = wanted != .english
        imeStatus.traditional = wanted == .traditional
        if shown.composing { return adopt(Reply.commit(typedLetters, eaten: false, status: imeStatus)) }
        return echo()
    }

    private func statusAnswer() -> StatusOutput {
        var out = StatusOutput()
        out.status = (ended || invalid) ? .invalidSession : .ok
        out.imeStatus = imeStatus
        return out
    }

    func status() -> StatusOutput {
        log(.status)
        return statusAnswer()
    }

    func toggleChinese() -> StatusOutput {
        log(.toggleChinese)
        if !(ended || invalid) { imeStatus.chineseMode.toggle() }
        return statusAnswer()
    }

    func toggleFullShape() -> StatusOutput {
        log(.toggleFullShape)
        if !(ended || invalid) { imeStatus.fullShape.toggle() }
        return statusAnswer()
    }

    func togglePunctuation() -> StatusOutput {
        log(.togglePunctuation)
        if !(ended || invalid) { imeStatus.chinesePunct.toggle() }
        return statusAnswer()
    }

    func switchInputMode(_ mode: InputMode) -> StatusOutput {
        log(.switchInputMode(mode))
        if !(ended || invalid) { imeStatus.inputMode = mode }
        return statusAnswer()
    }

    func setPinyinStyle(_ style: PinyinStyle) -> StatusOutput {
        log(.setPinyinStyle(style))
        if !(ended || invalid) { imeStatus.pinyinStyle = style }
        return statusAnswer()
    }

    func setEnglishWords(_ wordCompletion: Bool) -> StatusOutput {
        log(.setEnglishWords(wordCompletion))
        if !(ended || invalid) { imeStatus.englishWords = wordCompletion }
        return statusAnswer()
    }

    func setTraditionalMethod(_ method: TraditionalMethod) -> StatusOutput {
        log(.setTraditionalMethod(method))
        if !(ended || invalid) {
            imeStatus.zhuyin = method == .zhuyin
            imeStatus.jyutping = method == .jyutping
            imeStatus.inputMode = .pinyin
        }
        return statusAnswer()
    }

    func setTraditionalTable(_ table: Int) -> StatusOutput {
        log(.setTraditionalTable(table))
        guard table >= 0, table < TableNumber.count else {
            var out = statusAnswer()
            if out.status == .ok { out.status = .processFailed }
            return out
        }
        if !(ended || invalid) {
            imeStatus.zhuyin = false
            imeStatus.jyutping = false
            imeStatus.inputMode = .wubi
            imeStatus.table = table
        }
        return statusAnswer()
    }

    func syncCapsLock(_ on: Bool) -> StatusOutput {
        log(.syncCapsLock(on))
        if !(ended || invalid) { imeStatus.capsLock = on }
        return statusAnswer()
    }

    // MARK: Context

    @discardableResult
    func setContext(_ textBeforeCaret: String, textRead: Bool, newInputBox: Bool) -> Bool {
        log(.setContext(textBeforeCaret, textRead: textRead, newInputBox: newInputBox))
        return !(ended || invalid)
    }

    @discardableResult
    func setInputTarget(app: String, windowTitle: String) -> Bool {
        log(.setInputTarget(app: app, windowTitle: windowTitle))
        return !(ended || invalid)
    }

    @discardableResult
    func setPrivateInput(_ isPrivate: Bool) -> Bool {
        log(.setPrivate(isPrivate))
        return true
    }

    @discardableResult
    func setPluginsAllowed(_ allowed: Bool) -> Bool {
        log(.setPluginsAllowed(allowed))
        return !(ended || invalid)
    }

    func end() {
        log(.end)
        ended = true
    }
}

/// Hands out FakeBridgeSessions the way BridgeBackedSession's factory does.
@MainActor
final class FakeSessionFactory {
    let trace: EventTrace
    private(set) var sessions: [FakeBridgeSession] = []
    /// false: the engine is not running, the factory answers nil.
    var available = true
    /// Called for each new session before the adapter sees it (set its script or state here).
    var configure: ((FakeBridgeSession) -> Void)?
    /// Key answers scripted before the adapter made its session; the next session gets them.
    var pendingKeyScript: [KeyOutput] = []
    /// Shared by every factory of one process so that session ids stay unique in a trace.
    private static var nextID: UInt32 = 100

    init(trace: EventTrace) { self.trace = trace }

    var makeCount: Int { sessions.count }
    var last: FakeBridgeSession? { sessions.last }

    /// The BridgeSessionFactory to give the adapter.
    var factory: BridgeSessionFactory {
        { [self] in self.make() }
    }

    func make() -> BridgeSession? {
        guard available else { return nil }
        FakeSessionFactory.nextID += 1
        let session = FakeBridgeSession(id: FakeSessionFactory.nextID, trace: trace)
        session.keyScript = pendingKeyScript
        pendingKeyScript = []
        configure?(session)
        sessions.append(session)
        return session
    }
}

// MARK: - Answers

/// Builders of the answers a script gives. Every offset is in UTF-16 units, as the contract says.
enum Reply {
    /// A composition is open. `cursor` defaults to the end of the text; `focus` to nothing.
    static func composing(_ text: String, cursor: Int? = nil, converted: Int = 0,
                          focus: Range<Int>? = nil, candidates: [String] = [], highlighted: Int = 0,
                          revision: UInt64 = 1, commit: String = "", eaten: Bool = true,
                          status: ImeStatus = ImeStatus()) -> KeyOutput {
        var out = KeyOutput()
        out.status = .ok
        out.result = commit.isEmpty ? .accepted : .committed
        out.eaten = eaten
        out.composing = true
        out.commitText = commit
        let end = text.utf16.count
        out.displayPreedit = PreeditUnits(text: text, cursor: cursor ?? end, convertedPrefix: converted,
                                          focusedStart: focus?.lowerBound ?? converted,
                                          focusedEnd: focus?.upperBound ?? end)
        var logical = out.displayPreedit
        logical.text = text.replacingOccurrences(of: "'", with: "")
        logical.cursor = min(logical.cursor, logical.text.utf16.count)
        out.logicalPreedit = logical
        out.hasSyllableBoundaries = text.contains("'")
        var page = CandidatePage()
        page.input = CandidatePageInput(items: candidates.map { CandidateItem(text: $0) },
                                        highlighted: candidates.isEmpty ? -1 : highlighted)
        out.page = page
        out.candidateRevision = revision
        out.imeStatus = status
        return out
    }

    /// A commit and nothing left open.
    static func commit(_ text: String, eaten: Bool = true, status: ImeStatus = ImeStatus()) -> KeyOutput {
        var out = KeyOutput()
        out.status = .ok
        out.result = .committed
        out.eaten = eaten
        out.commitText = text
        out.imeStatus = status
        return out
    }

    /// The composition is over and nothing is committed (Esc).
    static func closed(eaten: Bool = true, status: ImeStatus = ImeStatus()) -> KeyOutput {
        var out = KeyOutput()
        out.status = .ok
        out.result = .accepted
        out.eaten = eaten
        out.imeStatus = status
        return out
    }

    /// The key is not the engine's: no composition, not eaten.
    static func passThrough(status: ImeStatus = ImeStatus()) -> KeyOutput {
        var out = KeyOutput()
        out.status = .ok
        out.result = .rejected
        out.eaten = false
        out.imeStatus = status
        return out
    }

    /// The engine switched the shape or punctuation itself and left the key to the shell.
    static func toggle(_ result: EngineResult, status: ImeStatus = ImeStatus()) -> KeyOutput {
        var out = Reply.passThrough(status: status)
        out.result = result
        out.keyHandled = true
        return out
    }

    static func invalid() -> KeyOutput {
        var out = KeyOutput()
        out.status = .invalidSession
        return out
    }

    /// The same, with the next words.
    static func predicting(_ words: [String], eaten: Bool = true) -> KeyOutput {
        var out = Reply.closed(eaten: eaten)
        out.predicting = true
        out.page.input = CandidatePageInput(items: words.map { CandidateItem(text: $0) }, highlighted: 0)
        return out
    }
}
