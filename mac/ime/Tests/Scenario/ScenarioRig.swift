// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The harness of the scenario tests: one adapter wired to the fakes, the key codes the scenarios
// use (literal NSEvent key codes, so that a mistake in KeyMap cannot hide a mistake in the
// adapter), and helpers that type keys and read the trace.

import CoreGraphics
import Foundation

/// NSEvent key codes (kVK_*), by position.
enum KC {
    static let a: UInt16 = 0, s: UInt16 = 1, d: UInt16 = 2, h: UInt16 = 4, z: UInt16 = 6
    static let c: UInt16 = 8, b: UInt16 = 11, i: UInt16 = 34, o: UInt16 = 31, n: UInt16 = 45
    static let digit1: UInt16 = 18, digit2: UInt16 = 19
    static let returnKey: UInt16 = 36, tab: UInt16 = 48, space: UInt16 = 49, delete: UInt16 = 51
    static let escape: UInt16 = 53
    static let comma: UInt16 = 43, period: UInt16 = 47
    static let pageUp: UInt16 = 116, pageDown: UInt16 = 121
    static let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126
    static let home: UInt16 = 115, end: UInt16 = 119, forwardDelete: UInt16 = 117
    // Keys with no engine code.
    static let fn: UInt16 = 63, eisu: UInt16 = 102, kana: UInt16 = 104
    // Modifier keys (flagsChanged).
    static let leftCommand: UInt16 = 55, rightCommand: UInt16 = 54
    static let leftShift: UInt16 = 56, rightShift: UInt16 = 60
    static let capsLock: UInt16 = 57
    static let leftOption: UInt16 = 58, rightOption: UInt16 = 61
    static let leftControl: UInt16 = 59, rightControl: UInt16 = 62
}

/// Flag states as NSEvent reports them, with the device-dependent bit of the physical key.
enum FL {
    static let leftShiftDown: ModifierFlags = [.shift, .leftShift]
    static let rightShiftDown: ModifierFlags = [.shift, .rightShift]
    static let bothShiftsDown: ModifierFlags = [.shift, .leftShift, .rightShift]
    static let leftControlDown: ModifierFlags = [.control, .leftControl]
    static let rightControlDown: ModifierFlags = [.control, .rightControl]
    static let leftOptionDown: ModifierFlags = [.option, .leftOption]
    static let rightOptionDown: ModifierFlags = [.option, .rightOption]
    static let leftCommandDown: ModifierFlags = [.command, .leftCommand]
    static let rightCommandDown: ModifierFlags = [.command, .rightCommand]
    static let capsOn: ModifierFlags = [.capsLock]
}

/// The Windows code of an upper case letter.
func vkLetter(_ letter: Character) -> UInt32 { UInt32(letter.asciiValue!) }

@MainActor
private final class InertTimer: VoiceTimer {
    func cancel() {}
}

@MainActor
final class ScenarioRig {
    let trace = EventTrace()
    let registry = ActiveAdapterRegistry()
    let window: FakeCandidateWindow
    let indicator: FakeStatusIndicator
    let sessions: FakeSessionFactory
    let client: FakeTextClient
    var settings = AdapterSettings()
    private(set) var adapter: InputAdapter!

    init(text: String = "", caret: Int? = nil, activate: Bool = true) {
        window = FakeCandidateWindow(trace: trace)
        indicator = FakeStatusIndicator(trace: trace)
        sessions = FakeSessionFactory(trace: trace)
        client = FakeTextClient(name: "A", trace: trace, text: text, caret: caret)
        adapter = makeAdapter()
        if activate { adapter.activate(client: client) }
    }

    /// Another adapter on the same window, indicator and registry (another application), with its
    /// own session factory when one is given.
    func makeAdapter(factory: FakeSessionFactory? = nil) -> InputAdapter {
        let factory = factory ?? sessions
        // No run loop timer in a test: the watch over a window is tested in ../WatchTests.swift.
        return InputAdapter(sessionFactory: factory.factory, window: window, indicator: indicator,
                            registry: registry, settings: { [unowned self] in self.settings },
                            watchTimers: { _, _ in InertTimer() })
    }

    func makeClient(_ name: String, text: String = "") -> FakeTextClient {
        FakeTextClient(name: name, trace: trace, text: text)
    }

    /// The newest session made (at activation or at the first key). When the adapter made none the
    /// test fails (and a detached session keeps the run going).
    var session: FakeBridgeSession {
        if let last = sessions.last { return last }
        TestKit.fail("the adapter has made no session")
        return FakeBridgeSession(id: 1, trace: trace)
    }

    // MARK: Input

    @discardableResult
    func key(_ code: UInt16, _ flags: ModifierFlags = [], repeat isRepeat: Bool = false,
             client: FakeTextClient? = nil, adapter: InputAdapter? = nil) -> Bool {
        (adapter ?? self.adapter).handleKeyDown(KeyInput(keyCode: code, flags: flags, isRepeat: isRepeat),
                                                client: client ?? self.client)
    }

    @discardableResult
    func modifier(_ code: UInt16, _ flags: ModifierFlags, client: FakeTextClient? = nil,
                  adapter: InputAdapter? = nil) -> Bool {
        (adapter ?? self.adapter).handleFlagsChanged(ModifierEvent(keyCode: code, flags: flags),
                                                     client: client ?? self.client)
    }

    /// Scripts the answer of the next key down and types the key.
    @discardableResult
    func type(_ code: UInt16, _ flags: ModifierFlags = [], answer: KeyOutput) -> Bool {
        if let last = sessions.last {
            last.keyScript.append(answer)
        } else {
            sessions.pendingKeyScript.append(answer)
        }
        return key(code, flags)
    }

    /// Opens a composition "ni" with candidates (the window is shown by the adapter).
    func startComposition(_ text: String = "ni", candidates: [String] = ["你", "尼", "泥"],
                          revision: UInt64 = 1) {
        type(KC.n, answer: Reply.composing(text, candidates: candidates, revision: revision))
    }
}

/// The style of each UTF-16 unit of a marked text: "." plain, "c" converted, "f" focused, "e" in error,
/// "x" corrected keys, "?" a unit
/// no segment covers; "overlap" or "out-of-range" when the segments are wrong (the contract says
/// they cover the text completely, in order, without gaps or overlaps).
func styleMap(_ marked: MarkedText) -> String {
    let total = marked.text.utf16.count
    var map = Array(repeating: Character("?"), count: total)
    var seen = Array(repeating: 0, count: total)
    var position = 0
    for segment in marked.segments {
        let range = segment.range
        guard range.location >= 0, range.length >= 0, range.location + range.length <= total else {
            return "out-of-range"
        }
        if range.length > 0 && range.location < position { return "overlap" }
        position = range.location + range.length
        let symbol: Character
        switch segment.style {
        case .plain: symbol = "."
        case .converted: symbol = "c"
        case .focused: symbol = "f"
        case .error: symbol = "e"
        case .corrected: symbol = "x"
        }
        for unit in range.location..<(range.location + range.length) {
            map[unit] = symbol
            seen[unit] += 1
        }
    }
    if seen.contains(where: { $0 > 1 }) { return "overlap" }
    return String(map)
}
