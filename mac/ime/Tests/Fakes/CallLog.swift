// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// One ordered log shared by the fake client, the fake windows and the fake sessions of a test, so
// that a test can say "the commit was inserted before the preedit was marked and before the window
// moved" with one search over one list.

import CoreGraphics
import Foundation

/// What the adapter asked of a BridgeSession (every method of the protocol).
enum SessionCall: Equatable {
    case key(EngineKey)
    case selectCandidate(Int, UInt64)
    case selectGlobalCandidate(Int, UInt64)
    case expandedPanel(ExpandedPanelAction, visible: Bool, count: Int, supported: Bool)
    case commitComposition
    case clearComposition
    case focusIn
    case focusOut
    case refreshCandidates
    case setChineseMode(Bool)
    case status
    case toggleChinese
    case toggleFullShape
    case togglePunctuation
    case switchInputMode(InputMode)
    case setPinyinStyle(PinyinStyle)
    case setEnglishWords(Bool)
    case setLanguage(Language)
    case setTraditionalMethod(TraditionalMethod)
    case setTraditionalTable(Int)
    case syncCapsLock(Bool)
    case setContext(String, textRead: Bool, newInputBox: Bool)
    case setInputTarget(app: String, windowTitle: String)
    case setPrivateInput(Bool)
    case setApplicationIdentifier(String?)
    case setPluginsAllowed(Bool)
    case takeVoiceStatus(textInBox: Bool)
    case noteShortcut
    case cancelVoice
    case setVoiceAnchor(CGRect, Int)
    case setTextAfterCaret(String)
    case beginCorrection(CorrectionRead, text: String, before: String)
    case correctionKey(UInt32)
    case correctionWritten(CorrectionWrite)
    case closeCorrection
    case end
}

@MainActor
final class CallLog {
    enum Event: Equatable {
        // The text client (every call that changes the field or asks for a place or for text).
        case insert(String, NSRange)
        case setMarked(MarkedText, NSRange)
        case clearMarked
        case lineRect(Int)
        case textRead(NSRange)
        case moveCaret(Int)
        // The candidate window.
        case windowUpdate(CandidateWindowContent)
        case windowShow(CGRect, Int)
        case windowMove(CGRect)
        case windowHide
        case windowReset
        case windowSetHandlers
        case windowClearHandlers
        // The indicator.
        case indicatorShow(String, CGRect, Int)
        case indicatorHide
        // A session; `label` tells the sessions of one test apart ("A#1" is the first session of
        // the rig labelled "A").
        case session(String, SessionCall)
    }

    private(set) var events: [Event] = []

    func record(_ event: Event) { events.append(event) }

    func clear() { events.removeAll() }

    /// A position in the log: `since(mark)` are the events after it.
    func mark() -> Int { events.count }

    func since(_ mark: Int) -> [Event] { Array(events[mark...]) }

    func firstIndex(from mark: Int = 0, where predicate: (Event) -> Bool) -> Int? {
        var index = mark
        while index < events.count {
            if predicate(events[index]) { return index }
            index += 1
        }
        return nil
    }

    func indices(from mark: Int = 0, where predicate: (Event) -> Bool) -> [Int] {
        var result: [Int] = []
        var index = mark
        while index < events.count {
            if predicate(events[index]) { result.append(index) }
            index += 1
        }
        return result
    }

    func count(from mark: Int = 0, where predicate: (Event) -> Bool) -> Int {
        indices(from: mark, where: predicate).count
    }
}

// MARK: - Event predicates

extension CallLog.Event {
    var isInsert: Bool { if case .insert = self { return true } else { return false } }
    var isSetMarked: Bool { if case .setMarked = self { return true } else { return false } }
    var isClearMarked: Bool { if case .clearMarked = self { return true } else { return false } }
    var isWindowUpdate: Bool { if case .windowUpdate = self { return true } else { return false } }
    var isWindowShow: Bool { if case .windowShow = self { return true } else { return false } }
    var isWindowMove: Bool { if case .windowMove = self { return true } else { return false } }
    var isWindowHide: Bool { if case .windowHide = self { return true } else { return false } }
    var isWindowPlacement: Bool { isWindowShow || isWindowMove }
    var isIndicatorShow: Bool { if case .indicatorShow = self { return true } else { return false } }
    var isIndicatorHide: Bool { if case .indicatorHide = self { return true } else { return false } }

    var sessionCall: SessionCall? {
        if case .session(_, let call) = self { return call }
        return nil
    }

    var engineKey: EngineKey? {
        if case .session(_, .key(let key)) = self { return key }
        return nil
    }

    var insertedText: String? {
        if case .insert(let text, _) = self { return text }
        return nil
    }
}
