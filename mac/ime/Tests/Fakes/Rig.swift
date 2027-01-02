// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The harness the scenario tests use: an InputAdapter wired to a fake client, a fake window and
// indicator, a registry and a session factory that hands out FakeBridgeSessions. Several rigs can
// share one `World` (window, indicator, registry, log), which is what several controllers of one
// input method process share.

import CoreGraphics
import Foundation

/// kVK_* key codes (HIToolbox/Events.h), by position on an ANSI keyboard. Written out here so
/// that the tests do not use the table they test.
enum KC {
    static let a: UInt16 = 0, s: UInt16 = 1, d: UInt16 = 2, f: UInt16 = 3, h: UInt16 = 4
    static let g: UInt16 = 5, z: UInt16 = 6, x: UInt16 = 7, c: UInt16 = 8, v: UInt16 = 9
    static let b: UInt16 = 11, q: UInt16 = 12, w: UInt16 = 13, e: UInt16 = 14, r: UInt16 = 15
    static let y: UInt16 = 16, t: UInt16 = 17, o: UInt16 = 31, u: UInt16 = 32, i: UInt16 = 34
    static let p: UInt16 = 35, l: UInt16 = 37, j: UInt16 = 38, k: UInt16 = 40, n: UInt16 = 45
    static let m: UInt16 = 46

    static let digit1: UInt16 = 18, digit2: UInt16 = 19, digit3: UInt16 = 20, digit4: UInt16 = 21
    static let digit5: UInt16 = 23, digit6: UInt16 = 22, digit7: UInt16 = 26, digit8: UInt16 = 28
    static let digit9: UInt16 = 25, digit0: UInt16 = 29

    static let returnKey: UInt16 = 36, tab: UInt16 = 48, space: UInt16 = 49, delete: UInt16 = 51
    static let escape: UInt16 = 53
    static let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126
    static let pageUp: UInt16 = 116, pageDown: UInt16 = 121

    static let command: UInt16 = 55, rightCommand: UInt16 = 54
    static let shift: UInt16 = 56, rightShift: UInt16 = 60
    static let capsLock: UInt16 = 57
    static let option: UInt16 = 58, rightOption: UInt16 = 61
    static let control: UInt16 = 59, rightControl: UInt16 = 62
    static let function: UInt16 = 63

    /// The key code of a letter ("a" ... "z").
    static func letter(_ character: Character) -> UInt16 {
        let table: [Character: UInt16] = [
            "a": a, "b": b, "c": c, "d": d, "e": e, "f": f, "g": g, "h": h, "i": i, "j": j,
            "k": k, "l": l, "m": m, "n": n, "o": o, "p": p, "q": q, "r": r, "s": s, "t": t,
            "u": u, "v": v, "w": w, "x": x, "y": y, "z": z,
        ]
        return table[character] ?? 0
    }
}

/// Modifier flag values as an NSEvent carries them after one modifier key went down.
enum Flags {
    static let shiftDown: ModifierFlags = [.shift, .leftShift]
    static let rightShiftDown: ModifierFlags = [.shift, .rightShift]
    static let controlDown: ModifierFlags = [.control, .leftControl]
    static let rightControlDown: ModifierFlags = [.control, .rightControl]
    static let optionDown: ModifierFlags = [.option, .leftOption]
    static let rightOptionDown: ModifierFlags = [.option, .rightOption]
    static let commandDown: ModifierFlags = [.command, .leftCommand]
}

@MainActor
final class World {
    let log = CallLog()
    let window: FakeCandidateWindow
    let indicator: FakeStatusIndicator
    let registry = ActiveAdapterRegistry()
    var settings = AdapterSettings()
    /// The adapter's clock (seconds): the tests move it by hand.
    var now: TimeInterval = 1000
    /// The mouse buttons pressed.
    var clicks: UInt32 = 0
    /// Where the pointer is; nil: not known.
    var pointer: CGPoint?

    init() {
        window = FakeCandidateWindow(log: log)
        indicator = FakeStatusIndicator(log: log)
    }
}

@MainActor
final class Rig {
    let world: World
    let label: String
    let client: FakeTextClient
    private(set) var adapter: InputAdapter!
    /// The timers of the adapter's watch over a window on screen: fired by hand (`look`).
    let watchTimers = FakeTimers()

    /// The sessions the factory made, in order.
    private(set) var sessions: [FakeBridgeSession] = []
    private(set) var factoryCalls = 0
    /// false: the factory answers nil (the engine is not running).
    var factoryWorks = true
    /// The switch states a new session starts with.
    var initialStatus = ImeStatus()
    /// New sessions run the model engine instead of answering from scripts.
    var useModel = false
    /// Called with every new session (script it here).
    var onNewSession: ((FakeBridgeSession) -> Void)?

    var log: CallLog { world.log }
    var window: FakeCandidateWindow { world.window }
    var indicator: FakeStatusIndicator { world.indicator }
    var registry: ActiveAdapterRegistry { world.registry }
    var session: FakeBridgeSession { sessions[sessions.count - 1] }

    init(world: World = World(), label: String = "A", text: String = "", model: Bool = false,
         onNewSession: ((FakeBridgeSession) -> Void)? = nil,
         voiceKeys: VoiceKeys? = nil, voiceTimers: FakeTimers? = nil,
         modifierState: (@MainActor () -> ModifierFlags)? = nil) {
        self.world = world
        self.label = label
        self.client = FakeTextClient(log: world.log, name: "client-\(label)", text: text)
        self.client.clientIdentifier = "client-\(label)"
        self.useModel = model
        self.onNewSession = onNewSession
        self.adapter = InputAdapter(
            sessionFactory: { [unowned self] in self.makeSession() },
            window: world.window,
            indicator: world.indicator,
            registry: world.registry,
            settings: { [unowned world] in world.settings },
            clock: { [unowned world] in world.now },
            voiceKeys: voiceKeys,
            // Never a run loop timer in a test: they are fired by hand.
            voiceTimers: (voiceTimers ?? FakeTimers()).factory,
            modifierState: modifierState,
            mouseClicks: { [unowned world] in world.clicks },
            pointer: { [unowned world] in world.pointer },
            watchTimers: watchTimers.factory)
    }

    /// The adapter's watch looks `times` times at the application (nothing when it does not run).
    func look(_ times: Int = 1) {
        for _ in 0..<times { watchTimers.fire(InputAdapter.watchInterval) }
    }

    var isWatching: Bool { !watchTimers.running(InputAdapter.watchInterval).isEmpty }

    private func makeSession() -> BridgeSession? {
        factoryCalls += 1
        guard factoryWorks else { return nil }
        let made = FakeBridgeSession(id: UInt32(sessions.count + 1),
                                     label: "\(label)#\(sessions.count + 1)", log: log,
                                     ime: initialStatus, useModel: useModel)
        sessions.append(made)
        onNewSession?(made)
        return made
    }

    // MARK: Driving the adapter

    func activate() { adapter.activate(client: client) }
    func deactivate() { adapter.deactivate(client: client) }

    @discardableResult
    func key(_ code: UInt16, _ flags: ModifierFlags = [], repeat isRepeat: Bool = false) -> Bool {
        adapter.handleKeyDown(KeyInput(keyCode: code, flags: flags, isRepeat: isRepeat), client: client)
    }

    @discardableResult
    func flagsChanged(_ code: UInt16, _ flags: ModifierFlags) -> Bool {
        adapter.handleFlagsChanged(ModifierEvent(keyCode: code, flags: flags), client: client)
    }

    /// Presses the letter keys of `letters` (no flags), one key down each (activating first).
    func type(_ letters: String) {
        ensureSession()
        for character in letters { key(KC.letter(character)) }
    }

    func commitComposition() { adapter.commitComposition(client: client) }
    func cancelComposition() { adapter.cancelComposition(client: client) }
    func menu(_ command: MenuCommand, client: TextClient? = nil) {
        adapter.performMenuCommand(command, client: client ?? self.client)
    }

    // MARK: Scripting shortcuts

    /// Answers the next key downs with `outputs`, in order (a session is made first when needed).
    func answerKeyDowns(_ outputs: [KeyOutput]) {
        ensureSession().downScript.append(contentsOf: outputs)
    }

    func answerKeyUps(_ outputs: [KeyOutput]) {
        ensureSession().upScript.append(contentsOf: outputs)
    }

    /// The session, made by activating when there is none.
    @discardableResult
    func ensureSession() -> FakeBridgeSession {
        if sessions.isEmpty { activate() }
        return session
    }

    /// The model engine's preedit starts with a converted non-BMP character ("😀").
    func useFancyPreedit() {
        ensureSession().model?.fancyPrefix = true
    }

    /// Activates and puts the adapter into a composition of "ni" (scripted).
    func startComposition(_ preedit: String = "ni", candidates: [String] = ["你", "尼", "泥"],
                          revision: UInt64 = 1) {
        ensureSession().downScript.append(
            Out.composing(preedit, candidates: candidates, revision: revision))
        key(KC.n)
    }

    /// Everything the adapter asked of the sessions of this rig, as engine keys, since `mark`.
    func engineKeys(since mark: Int = 0) -> [EngineKey] {
        log.since(mark).compactMap { event in
            if case .session(let from, .key(let key)) = event, from.hasPrefix("\(label)#") { return key }
            return nil
        }
    }
}
