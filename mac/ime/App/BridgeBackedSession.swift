// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// BridgeSession over ZYBSession: converts the Objective-C answers into the Swift contract types
// one to one (mac/ime/check_contract.sh type-checks it against ZhiyiBridge.h, Swift 6 with warnings
// as errors). Where a ZYB class is not a value, the conversion copies it, so no ZYB object escapes.

import Foundation
import ZhiyiBridge

extension ImeStatus {
    init(_ s: ZYBImeStatus) {
        self.init()
        chineseMode = s.chineseMode
        capsLock = s.capsLock
        fullShape = s.fullShape
        chinesePunct = s.chinesePunct
        englishWords = s.englishWords
        inputMode = InputMode(rawValue: s.inputMode.rawValue) ?? .pinyin
        // ZYBPinyinStyleInitials (retired, #79) and any style this build does not know: full.
        pinyinStyle = PinyinStyle(rawValue: s.pinyinStyle.rawValue) ?? .full
        shuangpinScheme = Int(s.shuangpinScheme)
        traditional = s.traditional
        zhuyin = s.zhuyin
        jyutping = s.jyutping
        table = Int(s.table)
        mixedTyping = s.mixedTyping
        mixedEnglish = s.mixedEnglish
        mixedReady = s.mixedReady
        revision = s.revision
    }
}
extension PreeditUnits {
    init(_ p: ZYBPreedit) {
        self.init(text: p.text, cursor: Int(p.cursor), convertedPrefix: Int(p.convertedPrefix), focusedStart: Int(p.focusedStart), focusedEnd: Int(p.focusedEnd), auxSuffix: Int(p.auxSuffix),
                  correctedKeys: p.correctedRanges.map { KeyRange($0.rangeValue.location, NSMaxRange($0.rangeValue)) })
    }
}
extension CandidateItem {
    init(_ c: ZYBCandidate) {
        self.init(text: c.text, comment: c.comment, recommended: c.recommended, gloss: c.gloss)
    }
}
extension ExpandedPanelInput {
    init(_ p: ZYBExpandedPanel) {
        self.init()
        revision = p.revision
        candidateRevision = p.candidateRevision
        allowed = p.allowed
        expandable = p.expandable
        open = p.open
        columns = p.columns
        row0Offset = p.row0Offset
        row0Count = p.row0Count
        gridOffset = p.gridOffset
        highlighted = p.highlighted
        firstIndex = p.firstIndex
        scrollRow = p.scrollRow
        knownRows = p.knownRows
        hasMore = p.hasMore
        cells = p.cells.map { CandidateItem($0.candidate) }
        places = p.cells.map { ExpandedCellPlace(row: $0.row, column: $0.column, span: $0.span) }
    }
}
extension CandidateMixedView {
    init(_ v: ZYBMixedView) {
        self.init()
        func span(_ range: NSRange) -> Span { Span(range.location, NSMaxRange(range)) }
        open = true
        candidateRevision = v.candidateRevision
        keys = v.keys
        focusedKeys = span(v.focusedKeys)
        keysCaret = v.keysCaret >= 0 ? v.keysCaret : nil
        text = v.text
        caret = v.caret >= 0 ? v.caret : nil
        focus = span(v.focus)
        groups = v.groups.map(\.intValue)
        unsure = v.unsure.map { span($0.rangeValue) }
        fixed = v.fixed.map { span($0.rangeValue) }
        changed = v.changed.map { span($0.rangeValue) }
        switch v.hint {
        case .convert: hint = .convert
        case .converted: hint = .converted
        case .correcting: hint = .correcting
        default: hint = .none
        }
        switch v.notice {
        case .loading: notice = .loading
        case .notUsed: notice = .notUsed
        case .starting: notice = .starting
        default: notice = .none
        }
        trouble = v.trouble
    }
}
extension CaretText {
    var bridged: ZYBCaretText {
        var flags: ZYBCaretTextFlags = []
        if readable { flags.insert(.read) }
        if beforeOnly { flags.insert(.beforeOnly) }
        return ZYBCaretText(flags: flags, before: before, after: after)
    }
}
extension CandidateExtentState {
    init(_ s: ZYBCandidateExtentState) {
        switch s {
        case .exhausted: self = .exhausted
        case .hasMore: self = .hasMore
        case .indeterminate: self = .indeterminate
        // Not a state this build knows: more may follow.
        @unknown default: self = .indeterminate
        }
    }
}
extension KeyOutput {
    init(_ r: ZYBKeyResult) {
        self.init()
        status = EngineStatus(rawValue: r.status.rawValue) ?? .processFailed
        result = EngineResult(rawValue: r.result.rawValue) ?? .rejected
        eaten = r.eaten
        keyHandled = r.keyHandled
        keyUpHandled = r.keyUpHandled
        commitText = r.commitText
        composing = r.composing
        predicting = r.predicting
        displayPreedit = PreeditUnits(r.displayPreedit)
        logicalPreedit = PreeditUnits(r.logicalPreedit)
        hasSyllableBoundaries = r.hasSyllableBoundaries
        auxError = r.auxError
        compositionOnly = r.compositionOnly
        var page = CandidatePage()
        page.input = CandidatePageInput(items: r.page.items.map { CandidateItem($0) },
            highlighted: r.page.highlighted, pageOffset: r.page.pageOffset,
            extent: CandidateExtent(knownCount: r.page.extentKnownCount, state: CandidateExtentState(r.page.extentState), complete: r.page.extentComplete))
        page.pageCurrent = Int(r.page.pageCurrent)
        page.pageTotal = Int(r.page.pageTotal)
        page.letterLabels = r.page.letterLabels
        self.page = page
        candidateRevision = r.candidateRevision
        imeStatus = ImeStatus(r.imeStatus)
        voiceState = VoiceState(rawValue: r.voiceState.rawValue) ?? .idle
        caretShift = r.caretShift
        expanded = r.expandedPanel.map { ExpandedPanelInput($0) }
        mixed = r.mixedView.map { CandidateMixedView($0) }
        sentence = r.sentence
    }
}
@MainActor
final class BridgeBackedSession: BridgeSession {
    let raw: ZYBSession
    init(_ s: ZYBSession) { raw = s }
    var sessionID: UInt32 { raw.sessionID }
    var candidatesDidChange: (@MainActor () -> Void)? {
        didSet {
            // The ObjC block is called on the main queue, never from inside a call of the session.
            raw.candidatesDidChange = candidatesDidChange == nil ? nil : { [weak self] in
                MainActor.assumeIsolated { self?.candidatesDidChange?() }
            }
        }
    }
    var correctionApplyRequested: (@MainActor () -> Void)? {
        didSet {
            raw.correctionApplyRequested = correctionApplyRequested == nil ? nil : { [weak self] in
                MainActor.assumeIsolated { self?.correctionApplyRequested?() }
            }
        }
    }
    func processKey(_ key: EngineKey) -> KeyOutput {
        KeyOutput(raw.processKey(code: key.virtualKey, modifiers: ZYBKeyModifiers(rawValue: key.modifiers.rawValue), isKeyUp: key.isKeyUp, isRepeat: key.isRepeat, candidateWindowVisible: key.candidateWindowVisible, visibleCandidateCount: UInt32(key.visibleCandidateCount), wasComposing: key.wasComposing,
                                 caretText: key.caret.bridged, expandedPanelSupported: key.expandSupported,
                                 typedMayBeLogged: key.typedMayBeLogged))
    }
    func selectCandidate(index: Int, revision: UInt64) -> KeyOutput { KeyOutput(raw.selectCandidate(index: index, revision: revision)) }
    func selectGlobalCandidate(index: Int, revision: UInt64) -> KeyOutput { KeyOutput(raw.selectGlobalCandidate(index: index, revision: revision)) }
    func expandedPanel(_ action: ExpandedPanelAction, candidateWindowVisible: Bool, visibleCandidateCount: Int, expandSupported: Bool) -> KeyOutput {
        // ExpandedPanelAction has the protocol's raw values, as ZYBExpandedPanelAction.
        guard let bridged = ZYBExpandedPanelAction(rawValue: action.rawValue) else {
            var failed = KeyOutput()
            failed.status = .processFailed
            return failed
        }
        return KeyOutput(raw.expandedPanel(bridged, candidateWindowVisible: candidateWindowVisible,
                                           visibleCandidateCount: UInt32(max(0, visibleCandidateCount)),
                                           expandedPanelSupported: expandSupported))
    }
    func commitComposition() -> KeyOutput { KeyOutput(raw.commitComposition()) }
    func clearComposition() -> KeyOutput { KeyOutput(raw.clearComposition()) }
    func focusIn() -> KeyOutput { KeyOutput(raw.focusIn()) }
    func focusOut() -> KeyOutput { KeyOutput(raw.focusOut()) }
    func refreshCandidates() -> KeyOutput { KeyOutput(raw.refreshCandidates()) }
    func setChineseMode(_ chinese: Bool) -> KeyOutput { KeyOutput(raw.setChineseMode(chinese)) }
    func setLanguage(_ language: Language) -> KeyOutput {
        // Language has the protocol's raw values, as ZYBLanguage.
        guard let bridged = ZYBLanguage(rawValue: language.rawValue) else {
            var failed = KeyOutput()
            failed.status = .processFailed
            return failed
        }
        return KeyOutput(raw.setLanguage(bridged))
    }
    func status() -> StatusOutput { so(raw.status()) }
    func toggleChinese() -> StatusOutput { so(raw.toggleChinese()) }
    func toggleFullShape() -> StatusOutput { so(raw.toggleFullShape()) }
    func togglePunctuation() -> StatusOutput { so(raw.togglePunctuation()) }
    func switchInputMode(_ mode: InputMode) -> StatusOutput { so(raw.switchInputMode(ZYBInputMode(rawValue: mode.rawValue)!)) }
    func setPinyinStyle(_ style: PinyinStyle) -> StatusOutput { so(raw.setPinyinStyle(ZYBPinyinStyle(rawValue: style.rawValue)!)) }
    func setEnglishWords(_ w: Bool) -> StatusOutput { so(raw.setEnglishWords(w)) }
    func setTraditionalMethod(_ method: TraditionalMethod) -> StatusOutput {
        so(raw.setTraditionalMethod(method == .zhuyin ? .zhuyin : .jyutping))
    }
    func setTraditionalTable(_ table: Int) -> StatusOutput { so(raw.setTraditionalTable(UInt(max(0, table)))) }
    func syncCapsLock(_ on: Bool) -> StatusOutput { so(raw.syncCapsLock(on)) }
    func setApplicationIdentifier(_ applicationIdentifier: String?) { raw.setApplicationIdentifier(applicationIdentifier) }
    func setContext(_ t: String, textRead: Bool, newInputBox: Bool) -> Bool { raw.setContext(t, textRead: textRead, newInputBox: newInputBox) }
    func setTextAfterCaret(_ t: String) -> Bool { raw.setTextAfterCaret(t) }
    func setInputTarget(app: String, windowTitle: String) -> Bool { raw.setInputTarget(app: app, windowTitle: windowTitle) }
    func setPrivateInput(_ p: Bool) -> Bool { raw.setPrivateInput(p) }
    func setPluginsAllowed(_ allowed: Bool) -> Bool { raw.setPluginsAllowed(allowed) }
    func noteShortcut() { raw.noteShortcut() }
    func takeVoiceStatus(textInBox: Bool) -> VoiceStatus {
        let status = raw.takeVoiceStatus(textInBox: textInBox)
        return VoiceStatus(state: VoiceState(rawValue: status.state.rawValue) ?? .idle, text: status.text)
    }
    func cancelVoice() { raw.cancelVoice() }
    func setVoiceAnchor(_ caret: CGRect, clientWindowLevel: Int) { raw.setVoiceAnchor(caret, clientWindowLevel: clientWindowLevel) }
    func beginCorrection(read: CorrectionRead, text: String, textBefore: String, textRect: CGRect, clientWindowLevel: Int) {
        raw.beginCorrection(read: ZYBCorrectionRead(rawValue: read.rawValue) ?? .unreadable, text: text, textBefore: textBefore,
                            textRect: textRect, clientWindowLevel: clientWindowLevel)
    }
    func startOfLastSentence(in textBeforeCaret: String) -> Int { ZYBSession.startOfLastSentence(in: textBeforeCaret) }
    var correctionOpen: Bool { raw.correctionOpen }
    func correctionKey(_ virtualKey: UInt32) -> CorrectionAnswer { CorrectionAnswer(rawValue: raw.correctionKey(virtualKey).rawValue) ?? .none }
    func correctionEdits() -> [CorrectionEdit] { raw.correctionEdits().map { CorrectionEdit(range: $0.range, text: $0.text) } }
    func correctionWritten(_ result: CorrectionWrite) { raw.correctionWritten(ZYBCorrectionWrite(rawValue: result.rawValue) ?? .failed) }
    func closeCorrection() -> Bool { raw.closeCorrection() }
    func end() { raw.end() }
    private func so(_ r: ZYBStatusResult) -> StatusOutput { var o = StatusOutput(); o.status = EngineStatus(rawValue: r.status.rawValue) ?? .processFailed; o.imeStatus = ImeStatus(r.imeStatus); o.committed = r.committed.map { KeyOutput($0) }; return o }
}

/// VoiceKeys over ZYBVoiceKeys (mac/core/voice_key.h reads the gestures).
@MainActor
final class BridgeVoiceKeys: VoiceKeys {
    private let raw: ZYBVoiceKeys
    init(_ keys: ZYBVoiceKeys) { raw = keys }

    var candidatesToPick: Bool {
        get { raw.candidatesToPick }
        set { raw.candidatesToPick = newValue }
    }

    private static func bridged(_ state: VoiceState) -> ZYBVoiceState { ZYBVoiceState(rawValue: state.rawValue) ?? .idle }

    func keyDown(_ virtualKey: UInt32, modifiers: EngineModifiers, isRepeat: Bool, time: TimeInterval, send: (UInt32) -> VoiceState) -> Bool {
        raw.keyDown(virtualKey, modifiers: ZYBKeyModifiers(rawValue: modifiers.rawValue), isRepeat: isRepeat, time: time, send: { Self.bridged(send($0)) })
    }
    func modifierKey(_ virtualKey: UInt32, isDown: Bool, modifiers: EngineModifiers, spoiled: Bool, time: TimeInterval, send: (UInt32) -> VoiceState) {
        raw.modifierKey(virtualKey, isDown: isDown, modifiers: ZYBKeyModifiers(rawValue: modifiers.rawValue), spoiled: spoiled, time: time, send: { Self.bridged(send($0)) })
    }
    func otherKey(time: TimeInterval, send: (UInt32) -> VoiceState) {
        raw.otherKey(time: time, send: { Self.bridged(send($0)) })
    }
    func tick(time: TimeInterval, held: (UInt32) -> Bool, send: (UInt32) -> VoiceState) {
        raw.tick(time: time, held: { held($0) }, send: { Self.bridged(send($0)) })
    }
    func focusLost() { raw.focusLost() }
    var needsTicks: Bool { raw.needsTicks }
}
