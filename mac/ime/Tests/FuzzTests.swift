// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A differential fuzz test. Random sequences of keys, modifier events, system calls, application
// actions (an application that drops its marked text, a click that moves the caret), focus changes
// between two adapters that share one window, secure input and menu commands drive two adapters
// over the model engine (ModelEngine.swift). After every step the adapter's view of the world is
// compared with an oracle built from the engine model:
//   * the field holds exactly the text the engine committed, plus the marked text it shows;
//   * the marked text is never empty while composing, and the placeholder is never inserted;
//   * a composition of the engine is a composition of the adapter, and the other way round;
//   * key ups never outnumber key downs of a key, a non-repeat key is exactly "up, down" and a
//     repeat exactly "down", a modifier event is exactly one key, and secure input sends nothing;
//   * the candidate window is hidden unless somebody composes, and a key that leaves a
//     composition leaves its window.
// A failure prints the seed and the sequence so that it can be replayed with `--seed`.

import CoreGraphics
import Foundation

struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }

    mutating func next() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// 0..<bound
    mutating func below(_ bound: Int) -> Int { Int(next() % UInt64(bound)) }

    mutating func chance(_ percent: Int) -> Bool { below(100) < percent }

    mutating func pick<T>(_ items: [T]) -> T { items[below(items.count)] }
}

@MainActor
final class FuzzRun {
    struct Keyboard {
        var shift = false, control = false, option = false, command = false, caps = false

        var flags: ModifierFlags {
            var flags: ModifierFlags = []
            if shift { flags.formUnion([.shift, .leftShift]) }
            if control { flags.formUnion([.control, .leftControl]) }
            if option { flags.formUnion([.option, .leftOption]) }
            if command { flags.formUnion([.command, .leftCommand]) }
            if caps { flags.insert(.capsLock) }
            return flags
        }

        /// A modifier whose key up the engine must see before focus may change.
        var heldForEngine: Bool { shift || control || option }
    }

    let seed: UInt64
    var rng: SplitMix64
    let world: World
    let rigs: [Rig]
    var target = 0
    var keyboard = Keyboard()
    var lastKey: (code: UInt16, flags: ModifierFlags)?
    var secure = false
    /// Shift / Control / Option keys that went down while Command was held: the adapter gives the
    /// engine neither their down nor their up.
    var withheld: Set<UInt16> = []
    var trace: [String] = []
    var failure: String?
    let usesRanges: Bool

    /// Per rig: what the field held that the engine did not commit (the text the test set up and
    /// what the application did to the field), as a length in UTF-16 units.
    var baseUnits: [Int]
    var tampered: [Bool]
    /// The application moved the caret or resized the marked text and kept it: when the adapter
    /// then drops its composition (nothing is committed, README stale rule) the application's
    /// marked text stays in the field until the next composition replaces it.
    var ghostAllowed: [Bool]
    var ghostSeen: [Bool]

    init(seed: UInt64) {
        self.seed = seed
        var rng = SplitMix64(seed: seed)
        let world = World()
        world.settings.languageNotice = true
        let usesRanges = !rng.chance(12)
        let a = Rig(world: world, label: "A", text: "abc", model: true)
        let b = Rig(world: world, label: "B", text: "xyz", model: true)
        for rig in [a, b] {
            rig.client.caretReport = rng.chance(50) ? .insideMarked : .endOfMarked
            rig.client.reportsSelection = !rng.chance(10)
            rig.client.reportsMarkedRange = usesRanges
            rig.client.windowLevel = 3 + rng.below(20)
        }
        let fancyA = rng.chance(40)
        let fancyB = rng.chance(40)
        self.world = world
        self.usesRanges = usesRanges
        self.rigs = [a, b]
        self.rng = rng
        self.baseUnits = [3, 3]
        self.tampered = [false, false]
        self.ghostAllowed = [false, false]
        self.ghostSeen = [false, false]
        // Both adapters start activated; B activated last, so it holds the registry.
        a.ensureSession()
        b.ensureSession()
        if fancyA { a.useFancyPreedit() }
        if fancyB { b.useFancyPreedit() }
        self.target = 1
    }

    var current: Rig { rigs[target] }

    // MARK: Operations

    private func note(_ text: String) { trace.append(text) }


    private func newRealKeys(_ rig: Rig, from before: Int) -> [EngineKey] {
        let all = rig.sessions.flatMap { $0.keys }
        return Array(all.dropFirst(before)).filter { $0.virtualKey != VK.noKey }
    }

    private func keyCount(_ rig: Rig) -> Int { rig.sessions.reduce(0) { $0 + $1.keys.count } }

    private static let plainKeys: [UInt16] = [
        KC.space, KC.returnKey, KC.delete, KC.escape, KC.digit1, KC.digit2, KC.digit3, KC.left,
        KC.right, KC.up, KC.down, KC.pageUp, KC.pageDown, KC.tab,
    ]

    private func fail(_ message: String) {
        if failure == nil { failure = message }
    }

    func step() {
        let roll = rng.below(100)
        let rig = current
        switch roll {
        case 0..<30:
            let code = KC.letter(Character(Unicode.Scalar(UInt8(97 + rng.below(26)))))
            pressKey(code, rig: rig, repeatKey: false)
        case 30..<38:
            if let last = lastKey {
                pressKey(last.code, rig: rig, repeatKey: true, flags: last.flags)
            } else {
                pressKey(KC.a, rig: rig, repeatKey: false)
            }
        case 38..<52:
            pressKey(rng.pick(Self.plainKeys), rig: rig, repeatKey: false)
        case 52..<56:
            pressKey(rng.pick([63, 102, 104, 200]), rig: rig, repeatKey: false)
        case 56..<68:
            toggleModifier(rig)
        case 68..<72:
            note("system commitComposition")
            lastKey = nil
            let before = keyCount(rig)
            rig.commitComposition()
            if !newRealKeys(rig, from: before).isEmpty { fail("commitComposition sent a key") }
        case 72..<75:
            note("system cancelComposition")
            lastKey = nil
            rig.cancelComposition()
        case 75..<80:
            tamper(rig)
        case 80..<83:
            if !keyboard.heldForEngine {
                note("deactivate + activate")
                lastKey = nil
                rig.deactivate()
                rig.activate()
            }
        case 83..<87:
            if !keyboard.heldForEngine {
                target = 1 - target
                lastKey = nil
                note("focus moves to \(current.label)")
                if rng.chance(50) { current.activate() }
            }
        case 87..<90:
            if !keyboard.heldForEngine {
                secure.toggle()
                note("secure input \(secure)")
                for rig in rigs { rig.client.isSecureInputActive = secure }
                lastKey = nil
            }
        case 90..<95:
            click(rig)
        default:
            menu(rig)
        }
        check()
        if rng.chance(25) { withoutAKey() }
    }

    /// What reaches the adapter with no key: its watch over a window on screen, and the system's
    /// notice that the user is elsewhere. Neither may change what a field holds.
    private func withoutAKey() {
        let before = rigs.map { ($0.client.string, $0.client.marked) }
        if rng.chance(80) {
            note("the watch looks twice")
            for rig in rigs { rig.look(2) }
        } else {
            let change = rng.pick([SystemChange.spaceChanged, .screenAway,
                                   .applicationActivated(bundleIdentifier: "com.example.Other"),
                                   .applicationGone(bundleIdentifier: "com.apple.TextEdit")])
            note("system \(change)")
            lastKey = nil
            for rig in rigs { rig.adapter.systemDidChange(change) }
        }
        for (index, rig) in rigs.enumerated() where rig.client.string != before[index].0
            || rig.client.marked != before[index].1 {
            fail("\(rig.label): the field changed without a key")
        }
        check()
    }

    private func pressKey(_ code: UInt16, rig: Rig, repeatKey: Bool, flags: ModifierFlags? = nil) {
        let flags = flags ?? keyboard.flags
        note("key \(code) flags \(flags.rawValue)\(repeatKey ? " repeat" : "")")
        let before = keyCount(rig)
        let eaten = rig.key(code, flags, repeat: repeatKey)
        lastKey = (code, flags)
        // A key brings the window of a composition back, whatever took it down.
        if rig.adapter.isComposing && !secure && !world.window.isVisible {
            fail("composing after a key with no window")
        }
        let vk = KeyMap.virtualKey(forKeyCode: code)
        let processed = !secure && !flags.contains(.command) && vk != nil
        let keys = newRealKeys(rig, from: before)
        if !processed {
            if eaten { fail("a key that must pass through was eaten") }
            if !keys.isEmpty { fail("keys were sent to the engine: \(keys)") }
            return
        }
        guard let virtualKey = vk else { return }
        if repeatKey {
            if keys.count != 1 || keys[0].isKeyUp || keys[0].virtualKey != virtualKey {
                fail("a repeat must be one key down, got \(keys)")
            }
        } else {
            if keys.count != 2 || !keys[0].isKeyUp || keys[1].isKeyUp
                || keys[0].virtualKey != virtualKey || keys[1].virtualKey != virtualKey {
                fail("a key press must be key up then key down, got \(keys)")
            }
        }
    }

    private func toggleModifier(_ rig: Rig) {
        lastKey = nil
        let which = rng.below(5)
        let before = keyCount(rig)
        var expectsKey = !secure
        let code: UInt16
        switch which {
        case 0: keyboard.shift.toggle(); code = KC.shift
        case 1: keyboard.control.toggle(); code = KC.control
        case 2: keyboard.option.toggle(); code = KC.option
        case 3: keyboard.command.toggle(); code = KC.command; expectsKey = false
        default: keyboard.caps.toggle(); code = KC.capsLock
        }
        // While Command is down a modifier change only cancels a pending tap.
        if which < 3 && !secure {
            let isDown = which == 0 ? keyboard.shift : which == 1 ? keyboard.control : keyboard.option
            if keyboard.command {
                if isDown { withheld.insert(code) } else { withheld.remove(code) }
                expectsKey = false
            } else if !isDown, withheld.remove(code) != nil {
                expectsKey = false
            }
        }
        note("modifier key \(code) -> flags \(keyboard.flags.rawValue)")
        let eaten = rig.flagsChanged(code, keyboard.flags)
        if eaten { fail("a modifier event was eaten") }
        let keys = newRealKeys(rig, from: before)
        if expectsKey {
            if keys.count != 1 { fail("a modifier event must be one engine key, got \(keys)") }
            if code == KC.capsLock, let key = keys.first, key.isKeyUp || key.virtualKey != VK.capital {
                fail("caps lock must be a key down of VK_CAPITAL, got \(key)")
            }
        } else if !keys.isEmpty {
            fail("this modifier event must send nothing, got \(keys)")
        }
    }

    private func tamper(_ rig: Rig) {
        guard usesRanges else { return }
        lastKey = nil
        let index = rigs.firstIndex { $0 === rig } ?? 0
        let client = rig.client
        switch rng.below(4) {
        case 0:
            note("application removes the marked text")
            client.applicationRemovesMarkedText()
        case 1:
            note("application unmarks the text and keeps it")
            client.applicationUnmarksKeepingText()
        case 2:
            let units = client.string.utf16.count
            let location = rng.below(units + 1)
            note("user moves the caret to \(location)")
            client.userSelects(NSRange(location: location, length: 0))
            ghostAllowed[index] = true
        default:
            note("application resizes the marked text")
            client.applicationResizesMarked(to: 1 + rng.below(4))
            ghostAllowed[index] = true
        }
        tampered[index] = true
        resync(index)
    }

    /// The field's text that is not marked and not the engine's commits becomes the base.
    private func resync(_ index: Int) {
        let rig = rigs[index]
        let committed = rig.session.model?.commits.reduce(0) { $0 + $1.utf16.count } ?? 0
        baseUnits[index] = rig.client.stableString.utf16.count - committed - settledUnits(rig)
    }

    /// What the adapter inserted that the engine did not commit: the letters of a stale
    /// composition that the application still held as marked text, made ordinary text where
    /// they are (README "Composition model" 5).
    private func settledUnits(_ rig: Rig) -> Int {
        let inserted = rig.client.insertedTexts.reduce(0) { $0 + $1.utf16.count }
        let committed = rig.session.model?.commits.reduce(0) { $0 + $1.utf16.count } ?? 0
        return max(0, inserted - committed)
    }

    private func click(_ rig: Rig) {
        lastKey = nil
        // Clicking a window of an adapter whose field the application changed under it is outside
        // what the adapter is specified to survive.
        if tampered.contains(true) { return }
        if rng.chance(70) {
            let index = rng.below(4)
            note("click candidate \(index)")
            world.window.userClicksCandidate(index)
        } else {
            let direction: CandidatePageDirection = rng.chance(50) ? .next : .previous
            note("page button \(direction)")
            world.window.userClicksPageButton(direction)
        }
    }

    private func menu(_ rig: Rig) {
        lastKey = nil
        let command = rng.pick([MenuCommand.english, .chinese, .fullShape, .halfShape, .pinyin, .wubi,
                                .chinesePunct, .englishPunct, .englishWords])
        note("menu \(command)")
        let before = keyCount(rig)
        rig.menu(command)
        if keyCount(rig) != before { fail("a menu command sent a key") }
    }

    // MARK: The oracle

    private func check() {
        // Marked text structure and the placeholder, over the whole log.
        for event in world.log.events {
            switch event {
            case .setMarked(let marked, _):
                if marked.text.isEmpty { fail("empty marked text") }
                if styleString(marked) == nil { fail("segments do not cover \(marked)") }
                if marked.cursor < 0 || marked.cursor > marked.text.utf16.count { fail("cursor outside \(marked)") }
            case .insert(let text, _):
                if text == MarkedText.placeholder || text.isEmpty { fail("inserted \(text.debugDescription)") }
            case .indicatorShow(let text, _, _):
                if !["中", "英"].contains(text) { fail("indicator text \(text)") }
            default:
                break
            }
        }
        // Key ups never outnumber key downs of a key.
        for rig in rigs {
            for session in rig.sessions {
                var downs: [UInt32: Int] = [:]
                var ups: [UInt32: Int] = [:]
                for key in session.realKeys {
                    if key.isKeyUp { ups[key.virtualKey, default: 0] += 1 } else { downs[key.virtualKey, default: 0] += 1 }
                }
                for (vk, count) in ups where count > downs[vk, default: 0] {
                    fail("\(count) key ups of \(vk) for \(downs[vk, default: 0]) key downs")
                }
            }
        }
        // Per adapter: the engine's composition is the adapter's, and the field shows it.
        for (index, rig) in rigs.enumerated() {
            guard let model = rig.session.model else { continue }
            let expectedMarked: String? = model.isComposing ? model.preeditText : nil
            let ghostNow = ghostAllowed[index] && !model.isComposing && rig.client.hasMarkedText
            let consistent = rig.adapter.isComposing == model.isComposing
                && (rig.client.markedString == expectedMarked || ghostNow)
            if tampered[index] {
                // The application changed the field behind the adapter's back: the checks start
                // again when the adapter has caught up with it.
                if !consistent { continue }
                tampered[index] = false
            }
            if ghostAllowed[index] {
                let ghostNow = !model.isComposing && rig.client.hasMarkedText
                if ghostNow {
                    ghostSeen[index] = true
                } else if ghostSeen[index] || (!model.isComposing && !rig.client.hasMarkedText) {
                    // The next composition replaced the leftover, or it went away.
                    ghostAllowed[index] = false
                    ghostSeen[index] = false
                }
            }
            let ghost = ghostAllowed[index] && !model.isComposing && rig.client.hasMarkedText
            if rig.adapter.isComposing != model.isComposing {
                fail("\(rig.label): adapter composing \(rig.adapter.isComposing), engine \(model.isComposing)")
            }
            let committed = model.commits.reduce(0) { $0 + $1.utf16.count }
            let stable = rig.client.stableString.utf16.count
            let expectedStable = baseUnits[index] + committed + settledUnits(rig)
            if stable != expectedStable {
                fail("\(rig.label): field holds \(stable) units, expected \(expectedStable) (commits \(model.commits))")
            }
            if !ghost && rig.client.markedString != expectedMarked {
                fail("\(rig.label): marked \(String(describing: rig.client.markedString)), engine preedit \(String(describing: expectedMarked))")
            }
        }
        // The window shows only while somebody composes.
        if world.window.isVisible && !rigs.contains(where: { $0.adapter.isComposing }) {
            fail("the candidate window is visible and nobody composes")
        }
        // A window on screen is watched, by one adapter; a hidden one at most by the adapter
        // that composes and waits to show it again.
        let watching = rigs.filter(\.isWatching)
        if world.window.isVisible ? watching.count != 1
            : watching.count > 1 || watching.contains(where: { !$0.adapter.isComposing }) {
            fail("window visible \(world.window.isVisible), \(watching.count) adapters watching")
        }
    }

    func runAll(steps: Int) -> String? {
        for _ in 0..<steps {
            step()
            if failure != nil { break }
        }
        guard let failure = failure else { return nil }
        let tail = trace.suffix(40).joined(separator: "\n    ")
        return "seed \(seed): \(failure)\n  last steps:\n    \(tail)"
    }
}

@MainActor
func registerFuzzTests(seedCount: Int, steps: Int, firstSeed: UInt64) {
    typealias T = TestKit

    T.test("fuzz: \(seedCount) random sequences of \(steps) steps keep every invariant (--seed N replays one)") {
        var failed = 0
        for offset in 0..<seedCount {
            let run = FuzzRun(seed: firstSeed + UInt64(offset))
            if let message = run.runAll(steps: steps) {
                failed += 1
                if failed <= 3 { T.fail(message) }
            }
        }
        T.expect(failed == 0, "\(failed) of \(seedCount) sequences failed")
    }
}
