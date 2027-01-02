// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A scripted BridgeSession. Every call is recorded (here and in the shared log) and answered by
//   1. `responder`, when it answers something other than nil, else
//   2. the model engine, when `model` is set (ModelEngine.swift), else
//   3. the scripts `downScript` / `upScript` (one answer for each key down / key up, in order), else
//   4. a default that changes nothing: the last answer without its commit text, `eaten` false.
// A session that `isDead` answers `.invalidSession` to everything, like a session that was ended.

import Foundation

@MainActor
final class FakeBridgeSession: BridgeSession {
    let sessionID: UInt32
    let label: String
    private let log: CallLog

    var candidatesDidChange: (@MainActor () -> Void)?

    private(set) var calls: [SessionCall] = []
    /// What the engine knows of the composition now (the last OK answer, without text to insert).
    private(set) var snapshot = Out.idle()
    var isDead = false
    private(set) var ended = false

    var model: ModelEngine?
    var downScript: [KeyOutput] = []
    var upScript: [KeyOutput] = []
    var responder: (@MainActor (SessionCall) -> KeyOutput?)?

    private var plainStatus = ImeStatus()
    var imeStatus: ImeStatus {
        get { model?.ime ?? plainStatus }
        set {
            if model != nil { model?.ime = newValue } else { plainStatus = newValue }
            snapshot.imeStatus = newValue
        }
    }

    init(id: UInt32, label: String, log: CallLog, ime: ImeStatus = ImeStatus(), useModel: Bool = false) {
        self.sessionID = id
        self.label = label
        self.log = log
        if useModel {
            var engine = ModelEngine()
            engine.ime = ime
            model = engine
        }
        plainStatus = ime
        snapshot = Out.idle(ime: ime)
    }

    // MARK: What the adapter asked

    /// The engine keys, in order.
    var keys: [EngineKey] {
        calls.compactMap { if case .key(let key) = $0 { return key } else { return nil } }
    }

    /// The keys that are not the tap-cancelling VK.noKey.
    var realKeys: [EngineKey] { keys.filter { $0.virtualKey != VK.noKey } }

    var keyDowns: [EngineKey] { keys.filter { !$0.isKeyUp } }

    func count(of call: SessionCall) -> Int { calls.filter { $0 == call }.count }

    func has(_ call: SessionCall) -> Bool { calls.contains(call) }

    /// Forgets the recorded calls (not the state).
    func forgetCalls() { calls.removeAll() }

    // MARK: Answering

    private func record(_ call: SessionCall) {
        calls.append(call)
        log.record(.session(label, call))
    }

    private func remember(_ out: KeyOutput) -> KeyOutput {
        if out.status == .ok || out.status == .staleCandidate {
            var kept = out
            kept.commitText = ""
            kept.eaten = false
            kept.keyHandled = false
            kept.voiceState = .idle  // only a scripted answer says that something records
            snapshot = kept
            plainStatus = out.imeStatus
        }
        return out
    }

    private func unchanged() -> KeyOutput {
        var out = snapshot
        out.status = .ok
        out.commitText = ""
        out.eaten = false
        out.keyHandled = false
        out.imeStatus = imeStatus
        return out
    }

    private func answerKeyOutput(_ call: SessionCall, model step: (inout ModelEngine) -> KeyOutput,
                                 fallback: () -> KeyOutput) -> KeyOutput {
        if isDead || ended { return Out.failed(.invalidSession) }
        if let responded = responder?(call) { return remember(responded) }
        if model != nil {
            var engine = model!
            let out = step(&engine)
            model = engine
            return remember(out)
        }
        return remember(fallback())
    }

    func processKey(_ key: EngineKey) -> KeyOutput {
        let call = SessionCall.key(key)
        record(call)
        if isDead || ended { return Out.failed(.invalidSession) }
        if let responded = responder?(call) { return remember(responded) }
        if model != nil {
            var engine = model!
            let out = engine.process(key)
            model = engine
            return remember(out)
        }
        if key.isKeyUp {
            if !upScript.isEmpty { return remember(upScript.removeFirst()) }
        } else if !downScript.isEmpty {
            return remember(downScript.removeFirst())
        }
        return unchanged()
    }

    func selectCandidate(index: Int, revision: UInt64) -> KeyOutput {
        let call = SessionCall.selectCandidate(index, revision)
        record(call)
        return answerKeyOutput(call, model: { $0.selectCandidate(index: index, revision: revision) }) {
            guard snapshot.composing else { return unchanged() }
            if revision != snapshot.candidateRevision {
                var stale = unchanged()
                stale.status = .staleCandidate
                return stale
            }
            let items = snapshot.page.input.items
            guard index >= 0, index < items.count else { return unchanged() }
            return Out.commit(items[index].text, ime: imeStatus)
        }
    }

    func selectGlobalCandidate(index: Int, revision: UInt64) -> KeyOutput {
        let call = SessionCall.selectGlobalCandidate(index, revision)
        record(call)
        // The model engine has no expanded panel: it changes nothing.
        return answerKeyOutput(call, model: { $0.refresh() }) {
            guard snapshot.composing else { return unchanged() }
            if revision != snapshot.candidateRevision {
                var stale = unchanged()
                stale.status = .staleCandidate
                return stale
            }
            guard let view = snapshot.expanded, index - view.firstIndex >= 0,
                  index - view.firstIndex < view.cells.count else { return unchanged() }
            return Out.commit(view.cells[index - view.firstIndex].text, ime: imeStatus)
        }
    }

    func expandedPanel(_ action: ExpandedPanelAction, candidateWindowVisible: Bool,
                       visibleCandidateCount: Int, expandSupported: Bool) -> KeyOutput {
        let call = SessionCall.expandedPanel(action, visible: candidateWindowVisible,
                                             count: visibleCandidateCount, supported: expandSupported)
        record(call)
        // Nothing composed: the engine refuses it (ZYBStatusProcessFailed).
        return answerKeyOutput(call, model: { engine in
            engine.isComposing ? engine.refresh() : Out.failed(.processFailed)
        }) {
            snapshot.composing ? unchanged() : Out.failed(.processFailed)
        }
    }

    func commitComposition() -> KeyOutput {
        record(.commitComposition)
        return answerKeyOutput(.commitComposition, model: { $0.commitComposition() }) {
            guard snapshot.composing else { return unchanged() }
            return Out.commit(snapshot.logicalPreedit.text, eaten: false, ime: imeStatus)
        }
    }

    func clearComposition() -> KeyOutput {
        record(.clearComposition)
        return answerKeyOutput(.clearComposition, model: { $0.clearComposition() }) {
            Out.idle(ime: imeStatus)
        }
    }

    func focusIn() -> KeyOutput {
        record(.focusIn)
        return answerKeyOutput(.focusIn, model: { $0.refresh() }) { unchanged() }
    }

    func focusOut() -> KeyOutput {
        record(.focusOut)
        return answerKeyOutput(.focusOut, model: { engine in
            engine.forgetModifiers()
            return engine.refresh()
        }) { unchanged() }
    }

    func refreshCandidates() -> KeyOutput {
        record(.refreshCandidates)
        return answerKeyOutput(.refreshCandidates, model: { $0.refresh() }) { unchanged() }
    }

    func setChineseMode(_ chinese: Bool) -> KeyOutput {
        record(.setChineseMode(chinese))
        return answerKeyOutput(.setChineseMode(chinese), model: { $0.setChineseMode(chinese) }) {
            var ime = imeStatus
            ime.chineseMode = chinese
            imeStatus = ime
            if snapshot.composing {
                return Out.commit(snapshot.logicalPreedit.text, eaten: false, ime: ime)
            }
            return Out.idle(ime: ime)
        }
    }

    /// Without the model engine: every language is ticked, and the letters typed are committed
    /// when the language changes (SessionManager::change_language).
    func setLanguage(_ language: Language) -> KeyOutput {
        record(.setLanguage(language))
        return answerKeyOutput(.setLanguage(language), model: { $0.setLanguage(language) }) {
            var ime = imeStatus
            var wanted = language
            if wanted == .next { wanted = ime.language == .simplified ? .english
                                     : ime.language == .english ? .traditional : .simplified }
            guard wanted != ime.language else { return unchanged() }
            ime.mixedTyping = wanted == .mixedTyping
            ime.chineseMode = wanted != .english
            ime.traditional = wanted == .traditional
            imeStatus = ime
            if snapshot.composing {
                return Out.commit(snapshot.logicalPreedit.text, eaten: false, ime: ime)
            }
            return Out.idle(ime: ime)
        }
    }

    // MARK: Switch states

    private func statusAnswer(_ call: SessionCall, change: (inout ImeStatus) -> Void) -> StatusOutput {
        record(call)
        if isDead || ended { return Out.statusOutput(imeStatus, status: .invalidSession) }
        var ime = imeStatus
        change(&ime)
        ime.revision += 1
        imeStatus = ime
        return Out.statusOutput(ime)
    }

    /// Another method: what is typed goes in as it is typed (SessionManager::commit_before_method).
    private func methodAnswer(_ call: SessionCall, change: (inout ImeStatus) -> Void) -> StatusOutput {
        let before = imeStatus
        var answer = statusAnswer(call, change: change)
        func method(_ s: ImeStatus) -> [Int] {
            [s.inputMode.rawValue, s.pinyinStyle.rawValue, s.zhuyin ? 1 : 0, s.jyutping ? 1 : 0, s.table].map { Int($0) }
        }
        guard answer.status == .ok, method(before) != method(imeStatus) else { return answer }
        if model != nil {
            guard model!.isComposing else { return answer }
            answer.committed = remember(model!.commitAsTyped())
        } else if snapshot.composing {
            answer.committed = remember(Out.commit(snapshot.logicalPreedit.text, eaten: false, ime: imeStatus))
        }
        return answer
    }

    func status() -> StatusOutput { statusAnswer(.status) { _ in } }
    func toggleChinese() -> StatusOutput { statusAnswer(.toggleChinese) { $0.chineseMode.toggle() } }
    func toggleFullShape() -> StatusOutput { statusAnswer(.toggleFullShape) { $0.fullShape.toggle() } }
    func togglePunctuation() -> StatusOutput {
        statusAnswer(.togglePunctuation) { $0.chinesePunct.toggle() }
    }
    func switchInputMode(_ mode: InputMode) -> StatusOutput {
        methodAnswer(.switchInputMode(mode)) { $0.inputMode = mode }
    }
    func setPinyinStyle(_ style: PinyinStyle) -> StatusOutput {
        methodAnswer(.setPinyinStyle(style)) { $0.pinyinStyle = style }
    }
    func setEnglishWords(_ wordCompletion: Bool) -> StatusOutput {
        statusAnswer(.setEnglishWords(wordCompletion)) { $0.englishWords = wordCompletion }
    }
    func setTraditionalMethod(_ method: TraditionalMethod) -> StatusOutput {
        methodAnswer(.setTraditionalMethod(method)) {
            $0.zhuyin = method == .zhuyin
            $0.jyutping = method == .jyutping
            $0.inputMode = .pinyin
        }
    }
    func setTraditionalTable(_ table: Int) -> StatusOutput {
        guard table >= 0, table < TableNumber.count else {
            record(.setTraditionalTable(table))
            return Out.statusOutput(imeStatus, status: .processFailed)
        }
        return methodAnswer(.setTraditionalTable(table)) {
            $0.zhuyin = false
            $0.jyutping = false
            $0.inputMode = .wubi
            $0.table = table
        }
    }
    func syncCapsLock(_ on: Bool) -> StatusOutput {
        statusAnswer(.syncCapsLock(on)) { $0.capsLock = on }
    }

    // MARK: Context and target

    /// The states each application has, when it has its own (issue #134).
    var statusOf: [String: ImeStatus] = [:]

    func setApplicationIdentifier(_ applicationIdentifier: String?) {
        record(.setApplicationIdentifier(applicationIdentifier))
        if let applicationIdentifier, let own = statusOf[applicationIdentifier] { imeStatus = own }
    }

    @discardableResult
    func setContext(_ textBeforeCaret: String, textRead: Bool, newInputBox: Bool) -> Bool {
        record(.setContext(textBeforeCaret, textRead: textRead, newInputBox: newInputBox))
        return !(isDead || ended)
    }

    @discardableResult
    func setInputTarget(app: String, windowTitle: String) -> Bool {
        record(.setInputTarget(app: app, windowTitle: windowTitle))
        return !(isDead || ended)
    }

    @discardableResult
    func setPrivateInput(_ isPrivate: Bool) -> Bool {
        record(.setPrivateInput(isPrivate))
        return true
    }

    @discardableResult
    func setPluginsAllowed(_ allowed: Bool) -> Bool {
        record(.setPluginsAllowed(allowed))
        return !(isDead || ended)
    }

    // MARK: Voice input

    /// One answer for each takeVoiceStatus, in order; then idle.
    var voiceStatuses: [VoiceStatus] = []

    func takeVoiceStatus(textInBox: Bool) -> VoiceStatus {
        record(.takeVoiceStatus(textInBox: textInBox))
        return voiceStatuses.isEmpty ? VoiceStatus(state: .idle) : voiceStatuses.removeFirst()
    }

    func noteShortcut() { record(.noteShortcut) }

    func cancelVoice() { record(.cancelVoice) }

    func setVoiceAnchor(_ caret: CGRect, clientWindowLevel: Int) {
        record(.setVoiceAnchor(caret, clientWindowLevel))
    }

    @discardableResult
    func setTextAfterCaret(_ text: String) -> Bool {
        record(.setTextAfterCaret(text))
        return !(isDead || ended)
    }

    // MARK: 改错

    var correctionApplyRequested: (@MainActor () -> Void)?
    private(set) var correctionOpen = false
    private(set) var correctionRect: CGRect?
    /// What the window's keys answer; the rest is `.closed`, which closes it.
    var correctionAnswers: [UInt32: CorrectionAnswer] = [:]
    var edits: [CorrectionEdit] = []

    func beginCorrection(read: CorrectionRead, text: String, textBefore: String, textRect: CGRect,
                         clientWindowLevel: Int) {
        record(.beginCorrection(read, text: text, before: textBefore))
        correctionRect = textRect
        correctionOpen = true
    }

    /// Behind the last "。" that is not the end.
    func startOfLastSentence(in textBeforeCaret: String) -> Int {
        let units = Array(textBeforeCaret.utf16)
        let stop = "。".utf16.first!
        return (units.dropLast().lastIndex(of: stop) ?? -1) + 1
    }

    func correctionKey(_ virtualKey: UInt32) -> CorrectionAnswer {
        record(.correctionKey(virtualKey))
        guard correctionOpen else { return .none }
        let answer = correctionAnswers[virtualKey] ?? .closed
        if answer == .closed || answer == .none { correctionOpen = false }
        return answer
    }

    func correctionEdits() -> [CorrectionEdit] { edits }

    func correctionWritten(_ result: CorrectionWrite) {
        record(.correctionWritten(result))
        if result == .done { correctionOpen = false }
    }

    @discardableResult
    func closeCorrection() -> Bool {
        record(.closeCorrection)
        defer { correctionOpen = false }
        return correctionOpen
    }

    func end() {
        record(.end)
        correctionOpen = false
        ended = true
    }
}
