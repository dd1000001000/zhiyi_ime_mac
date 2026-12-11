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
        pinyinStyle = PinyinStyle(rawValue: s.pinyinStyle.rawValue) ?? .full
        shuangpinScheme = Int(s.shuangpinScheme)
        revision = s.revision
    }
}
extension PreeditUnits {
    init(_ p: ZYBPreedit) {
        self.init(text: p.text, cursor: Int(p.cursor), convertedPrefix: Int(p.convertedPrefix), focusedStart: Int(p.focusedStart), focusedEnd: Int(p.focusedEnd), auxSuffix: Int(p.auxSuffix))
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
        var page = CandidatePage()
        page.input = CandidatePageInput(items: r.page.items.map { CandidateItem(text: $0.text, comment: $0.comment, recommended: $0.recommended, gloss: $0.gloss) },
            highlighted: r.page.highlighted, pageOffset: r.page.pageOffset,
            extent: CandidateExtent(knownCount: r.page.extentKnownCount, state: CandidateExtentState(r.page.extentState), complete: r.page.extentComplete))
        page.pageCurrent = Int(r.page.pageCurrent)
        page.pageTotal = Int(r.page.pageTotal)
        page.letterLabels = r.page.letterLabels
        self.page = page
        candidateRevision = r.candidateRevision
        imeStatus = ImeStatus(r.imeStatus)
        voiceState = VoiceState(rawValue: r.voiceState.rawValue) ?? .idle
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
    func processKey(_ key: EngineKey) -> KeyOutput {
        KeyOutput(raw.processKey(code: key.virtualKey, modifiers: ZYBKeyModifiers(rawValue: key.modifiers.rawValue), isKeyUp: key.isKeyUp, candidateWindowVisible: key.candidateWindowVisible, visibleCandidateCount: UInt32(key.visibleCandidateCount), wasComposing: key.wasComposing))
    }
    func selectCandidate(index: Int, revision: UInt64) -> KeyOutput { KeyOutput(raw.selectCandidate(index: index, revision: revision)) }
    func commitComposition() -> KeyOutput { KeyOutput(raw.commitComposition()) }
    func clearComposition() -> KeyOutput { KeyOutput(raw.clearComposition()) }
    func focusIn() -> KeyOutput { KeyOutput(raw.focusIn()) }
    func focusOut() -> KeyOutput { KeyOutput(raw.focusOut()) }
    func refreshCandidates() -> KeyOutput { KeyOutput(raw.refreshCandidates()) }
    func setChineseMode(_ chinese: Bool) -> KeyOutput { KeyOutput(raw.setChineseMode(chinese)) }
    func status() -> StatusOutput { so(raw.status()) }
    func toggleChinese() -> StatusOutput { so(raw.toggleChinese()) }
    func toggleFullShape() -> StatusOutput { so(raw.toggleFullShape()) }
    func togglePunctuation() -> StatusOutput { so(raw.togglePunctuation()) }
    func switchInputMode(_ mode: InputMode) -> StatusOutput { so(raw.switchInputMode(ZYBInputMode(rawValue: mode.rawValue)!)) }
    func setPinyinStyle(_ style: PinyinStyle) -> StatusOutput { so(raw.setPinyinStyle(ZYBPinyinStyle(rawValue: style.rawValue)!)) }
    func setEnglishWords(_ w: Bool) -> StatusOutput { so(raw.setEnglishWords(w)) }
    func syncCapsLock(_ on: Bool) -> StatusOutput { so(raw.syncCapsLock(on)) }
    func setContext(_ t: String, textRead: Bool, newInputBox: Bool) -> Bool { raw.setContext(t, textRead: textRead, newInputBox: newInputBox) }
    func setInputTarget(app: String, windowTitle: String) -> Bool { raw.setInputTarget(app: app, windowTitle: windowTitle) }
    func setPrivateInput(_ p: Bool) -> Bool { raw.setPrivateInput(p) }
    func setPluginsAllowed(_ allowed: Bool) -> Bool { raw.setPluginsAllowed(allowed) }
    func takeVoiceStatus() -> VoiceStatus {
        let status = raw.takeVoiceStatus()
        return VoiceStatus(state: VoiceState(rawValue: status.state.rawValue) ?? .idle, text: status.text)
    }
    func cancelVoice() { raw.cancelVoice() }
    func setVoiceAnchor(_ caret: CGRect, clientWindowLevel: Int) { raw.setVoiceAnchor(caret, clientWindowLevel: clientWindowLevel) }
    func end() { raw.end() }
    private func so(_ r: ZYBStatusResult) -> StatusOutput { var o = StatusOutput(); o.status = EngineStatus(rawValue: r.status.rawValue) ?? .processFailed; o.imeStatus = ImeStatus(r.imeStatus); return o }
}

/// VoiceKeys over ZYBVoiceKeys (mac/core/voice_key.h reads the gestures).
@MainActor
final class BridgeVoiceKeys: VoiceKeys {
    private let raw: ZYBVoiceKeys
    init(_ keys: ZYBVoiceKeys) { raw = keys }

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
