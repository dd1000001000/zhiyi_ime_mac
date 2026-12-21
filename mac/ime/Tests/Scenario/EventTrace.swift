// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// One ordered log shared by every fake of a scenario, so that a test can say "the commit is inserted
// before the new marked text" or "the key up goes to the engine before the key down".

import CoreGraphics
import Foundation

/// A call the adapter made on a BridgeSession.
enum SessionCall: Equatable {
    case key(EngineKey)
    case select(index: Int, revision: UInt64)
    case selectGlobal(index: Int, revision: UInt64)
    case expandedPanel(ExpandedPanelAction, visible: Bool, count: Int, supported: Bool)
    case commit
    case clear
    case focusIn
    case focusOut
    case refresh
    case setChinese(Bool)
    case status
    case toggleChinese
    case toggleFullShape
    case togglePunctuation
    case switchInputMode(InputMode)
    case setPinyinStyle(PinyinStyle)
    case setEnglishWords(Bool)
    case setLanguage(Language)
    case tickLanguage(Language, Bool)
    case setTraditionalMethod(TraditionalMethod)
    case setTraditionalTable(Int)
    case syncCapsLock(Bool)
    case setContext(String, textRead: Bool, newInputBox: Bool)
    case setInputTarget(app: String, windowTitle: String)
    case setPrivate(Bool)
    case setPluginsAllowed(Bool)
    case end
}

enum TraceEvent: Equatable {
    case session(UInt32, SessionCall)
    case insert(client: String, text: String, range: NSRange)
    case mark(client: String, text: MarkedText, replacement: NSRange)
    case unmark(client: String)
    case moveCaret(client: String, to: Int)
    case windowUpdate(CandidateWindowContent)
    case windowShow(CGRect, level: Int)
    case windowMove(CGRect)
    case windowHide
    case windowResetPlacement
    case windowSetHandlers
    case windowClearHandlers
    case indicatorShow(String, CGRect, level: Int)
    case indicatorHide
}

@MainActor
final class EventTrace {
    private(set) var events: [TraceEvent] = []

    func add(_ event: TraceEvent) { events.append(event) }
    func clear() { events.removeAll() }
    var count: Int { events.count }

    /// Events from `start` on (take `count` before an action, then `since` it).
    func since(_ start: Int) -> [TraceEvent] { Array(events[min(start, events.count)...]) }

    // MARK: Queries

    func calls(of session: UInt32? = nil, since start: Int = 0) -> [SessionCall] {
        since(start).compactMap {
            if case .session(let id, let call) = $0, session == nil || id == session { return call }
            return nil
        }
    }

    /// Every EngineKey sent, in order (all sessions unless one is given).
    func keys(of session: UInt32? = nil, since start: Int = 0) -> [EngineKey] {
        calls(of: session, since: start).compactMap {
            if case .key(let key) = $0 { return key }
            return nil
        }
    }

    func insertedTexts(since start: Int = 0) -> [String] {
        since(start).compactMap {
            if case .insert(_, let text, _) = $0 { return text }
            return nil
        }
    }

    func markedTexts(since start: Int = 0) -> [MarkedText] {
        since(start).compactMap {
            if case .mark(_, let text, _) = $0 { return text }
            return nil
        }
    }

    func windowUpdates(since start: Int = 0) -> [CandidateWindowContent] {
        since(start).compactMap {
            if case .windowUpdate(let content) = $0 { return content }
            return nil
        }
    }

    func indicatorTexts(since start: Int = 0) -> [String] {
        since(start).compactMap {
            if case .indicatorShow(let text, _, _) = $0 { return text }
            return nil
        }
    }

    func firstIndex(since start: Int = 0, where predicate: (TraceEvent) -> Bool) -> Int? {
        for index in start..<events.count where predicate(events[index]) { return index }
        return nil
    }

    func lastIndex(since start: Int = 0, where predicate: (TraceEvent) -> Bool) -> Int? {
        for index in stride(from: events.count - 1, through: start, by: -1) where predicate(events[index]) {
            return index
        }
        return nil
    }

    func contains(since start: Int = 0, where predicate: (TraceEvent) -> Bool) -> Bool {
        firstIndex(since: start, where: predicate) != nil
    }

    // Common predicates, so that tests read as sentences.
    static func isKey(_ event: TraceEvent, vk: UInt32? = nil, up: Bool? = nil) -> Bool {
        guard case .session(_, .key(let key)) = event else { return false }
        if let vk, key.virtualKey != vk { return false }
        if let up, key.isKeyUp != up { return false }
        return true
    }

    static func isInsert(_ event: TraceEvent, text: String? = nil) -> Bool {
        guard case .insert(_, let inserted, _) = event else { return false }
        return text == nil || inserted == text
    }

    static func isMark(_ event: TraceEvent) -> Bool {
        if case .mark = event { return true }
        return false
    }

    static func isUnmark(_ event: TraceEvent) -> Bool {
        if case .unmark = event { return true }
        return false
    }

    static func isCall(_ event: TraceEvent, _ call: SessionCall) -> Bool {
        if case .session(_, let actual) = event { return actual == call }
        return false
    }

    static func isWindowHide(_ event: TraceEvent) -> Bool { event == .windowHide }
}
