// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Reading the text before the caret (README "Composition model" rule 8):
// no text by default (contextReadUnits 0: only the box is reported), else at most that many UTF-16 units, cut on a character boundary, a
// fallback when the text cannot be read, never in a terminal and never in secure input; as the
// Windows text service, only before a key that may start text input and only in Chinese mode or
// English with word completion (tsf/src/text_service_key.cpp `_ProcessKeyEvent`).

import Foundation

@MainActor
func registerContextTests() {
    typealias T = TestKit

    struct Context: Equatable {
        var text: String
        var textRead: Bool
        var newInputBox: Bool
    }

    func contexts(_ r: Rig) -> [Context] {
        r.sessions.flatMap { session in
            session.calls.compactMap { call -> Context? in
                if case .setContext(let text, let read, let newBox) = call {
                    return Context(text: text, textRead: read, newInputBox: newBox)
                }
                return nil
            }
        }
    }

    func rig(text: String, caret: Int? = nil, enabled: Bool = true) -> Rig {
        let r = Rig(text: text)
        r.client.setText(text, caret: caret)
        r.world.settings.contextReadUnits = enabled ? ContextReader.maximumUnits : 0
        return r
    }

    T.test("context: by default nothing is read, and the box is still reported") {
        let r = rig(text: "你好世界", enabled: false)
        r.answerKeyDowns([Out.composing("n", candidates: ["你"])])
        r.key(KC.n)
        T.expect(r.client.textRequests.isEmpty)
        T.expectEqual(contexts(r), [Context(text: "", textRead: true, newInputBox: false)])
    }

    T.test("context: the text before the caret is sent when a composition starts, before the key") {
        let r = rig(text: "你好世界")
        r.answerKeyDowns([Out.composing("n", candidates: ["你"])])
        let mark = r.log.mark()
        r.key(KC.n)
        T.expectEqual(contexts(r), [Context(text: "你好世界", textRead: true, newInputBox: false)])
        let events = r.log.since(mark)
        let context = events.firstIndex { event in
            if case .session(_, .setContext) = event { return true }
            return false
        }
        let down = events.firstIndex { $0.engineKey?.isKeyUp == false }
        T.expect(context != nil && down != nil)
        if let context = context, let down = down { T.expect(context < down, "the model needs it for the first letter") }
    }

    T.test("context: only the text before the caret, not after it") {
        let r = rig(text: "abcdef", caret: 3)
        r.answerKeyDowns([Out.composing("n", candidates: ["你"])])
        r.key(KC.n)
        T.expectEqual(contexts(r).first?.text, "abc")
    }

    T.test("context: before the start of a selection") {
        let r = rig(text: "abcdef", caret: 2)
        r.client.userSelects(NSRange(location: 2, length: 3))
        r.answerKeyDowns([Out.composing("n", candidates: ["你"])])
        r.key(KC.n)
        T.expectEqual(contexts(r).first?.text, "ab")
    }

    T.test("context: once for a composition, not for every key of it") {
        let r = rig(text: "好")
        r.answerKeyDowns([Out.composing("n", candidates: ["你"]), Out.composing("ni", candidates: ["你"]),
                          Out.composing("nih", candidates: ["你"])])
        r.type("nih")
        T.expectEqual(contexts(r).count, 1)
    }

    T.test("context: a new composition reads again") {
        let r = rig(text: "好")
        r.answerKeyDowns([Out.composing("n", candidates: ["你"]), Out.commit("你"),
                          Out.composing("n", candidates: ["你"])])
        r.type("n")
        r.key(KC.space)
        r.key(KC.n)
        T.expectEqual(contexts(r).count, 2)
    }

    T.test("context: at most 256 UTF-16 units") {
        let text = String(repeating: "字", count: 300)
        let r = rig(text: text)
        r.answerKeyDowns([Out.composing("n", candidates: ["你"])])
        r.key(KC.n)
        T.expectEqual(contexts(r).first?.text, String(repeating: "字", count: 256))
        for range in r.client.textRequests {
            T.expect(range.length <= 256, "requested \(range)")
            T.expectEqual(range.location + range.length, 300, "the request ends at the caret")
        }
    }

    T.test("context: the cut never splits a surrogate pair") {
        // 150 emoji (300 units) and a letter: units 45 of the last 256 would be a low surrogate.
        let text = String(repeating: "😀", count: 150) + "a"
        let r = rig(text: text)
        r.answerKeyDowns([Out.composing("n", candidates: ["你"])])
        r.key(KC.n)
        guard let sent = contexts(r).first else { T.fail("no context sent"); return }
        T.expect(sent.textRead)
        T.expect(sent.text.utf16.count <= 256, "\(sent.text.utf16.count) units")
        T.expect(!sent.text.unicodeScalars.contains("\u{FFFD}"), "no broken character")
        T.expect(text.hasSuffix(sent.text), "it is the end of the text before the caret")
        T.expect(sent.text.hasSuffix("a"))
        T.expect(sent.text.utf16.count >= 254, "only one unit is given up")
    }

    T.test("context: a short text before the caret is sent whole") {
        let r = rig(text: "x")
        r.answerKeyDowns([Out.composing("n", candidates: ["你"])])
        r.key(KC.n)
        T.expectEqual(contexts(r).first?.text, "x")
    }

    T.test("context: an empty field sends an empty text as read") {
        let r = rig(text: "")
        r.answerKeyDowns([Out.composing("n", candidates: ["你"])])
        r.key(KC.n)
        let sent = contexts(r)
        T.expectEqual(sent.count, 1)
        T.expectEqual(sent.first?.text, "")
        T.expectEqual(sent.first?.newInputBox, false)
    }

    T.test("context: text that cannot be read says so; a new input box is told once per client") {
        let r = rig(text: "你好")
        r.client.textReadable = false
        r.answerKeyDowns([Out.composing("n", candidates: ["你"]), Out.commit("你"),
                          Out.composing("n", candidates: ["你"])])
        r.key(KC.n)
        r.key(KC.space)
        r.key(KC.n)
        let sent = contexts(r)
        T.expectEqual(sent.count, 2)
        T.expectEqual(sent.first, Context(text: "", textRead: false, newInputBox: true))
        T.expectEqual(sent.last, Context(text: "", textRead: false, newInputBox: false))
    }

    T.test("context: another client whose text cannot be read is a new input box again") {
        let r = rig(text: "你好")
        r.client.textReadable = false
        r.answerKeyDowns([Out.composing("n", candidates: ["你"]), Out.commit("你"),
                          Out.composing("n", candidates: ["你"])])
        r.key(KC.n)
        r.key(KC.space)
        let other = FakeTextClient(log: r.log, name: "other", text: "x")
        other.clientIdentifier = "other"
        other.textReadable = false
        _ = r.adapter.handleKeyDown(KeyInput(keyCode: KC.n), client: other)
        let sent = contexts(r)
        T.expectEqual(sent.count, 2)
        T.expectEqual(sent.last, Context(text: "", textRead: false, newInputBox: true))
    }

    T.test("context: never in a terminal") {
        let r = rig(text: "ls -la")
        r.client.bundleIdentifier = "com.apple.Terminal"
        r.answerKeyDowns([Out.composing("n", candidates: ["你"])])
        r.key(KC.n)
        r.key(KC.i)
        // No text at all: the marked range's read-back is a read too (`totalTextReads`).
        T.expectEqual(r.client.totalTextReads, 0, "\(r.client.textRequests) \(r.client.markedTextReads)")
        T.expectEqual(contexts(r), [Context(text: "", textRead: false, newInputBox: true)],
                      "a box whose text is unknown, said once")
    }

    T.test("context: never in secure input") {
        let r = rig(text: "password")
        r.client.isSecureInputActive = true
        r.activate()
        r.key(KC.n)
        T.expectEqual(r.client.totalTextReads, 0)
        T.expect(contexts(r).isEmpty)
    }

    // MARK: Which keys and which modes (Windows `can_start_text_input`)

    /// One key with nothing composing, the engine passing it; whether the context was sent.
    func sendsContext(_ code: UInt16, _ flags: ModifierFlags = [], status: ImeStatus = ImeStatus()) -> Bool {
        let r = rig(text: "你好")
        r.initialStatus = status
        r.ensureSession()
        r.key(code, flags)
        return !contexts(r).isEmpty
    }

    T.test("context: the keys that may start text input read it: letters, main-row digits, Space, punctuation") {
        let starting: [(String, UInt16)] = [
            ("a", KC.a), ("z", KC.z), ("1", KC.digit1), ("0", KC.digit0), ("Space", KC.space),
            (";", 41), ("=", 24), (",", 43), ("-", 27), (".", 47), ("/", 44), ("`", 50),
            ("[", 33), ("\\", 42), ("]", 30), ("'", 39), ("ISO §", 10),
        ]
        for (name, code) in starting {
            T.expect(sendsContext(code), "\(name) reads the context")
        }
        T.expect(sendsContext(KC.digit1, Flags.shiftDown), "Shift+1 (！) reads it")
    }

    T.test("context: other keys do not: Control and Option combinations, the keypad, Return, Tab, arrows, Esc, Backspace") {
        let others: [(String, UInt16, ModifierFlags)] = [
            ("Ctrl+A", KC.a, Flags.controlDown), ("Option+A", KC.a, Flags.optionDown),
            ("Ctrl+1", KC.digit1, Flags.controlDown), ("keypad 1", 83, []), ("keypad +", 69, []),
            ("Return", KC.returnKey, []), ("Tab", KC.tab, []), ("Left", KC.left, []),
            ("Esc", KC.escape, []), ("Backspace", KC.delete, []), ("F1", 122, []),
        ]
        for (name, code, flags) in others {
            T.expect(!sendsContext(code, flags), "\(name) reads no context")
        }
    }

    T.test("context: only where the model recommends: Chinese mode, or English with word completion") {
        var chinese = ImeStatus()
        chinese.englishWords = false
        T.expect(sendsContext(KC.a, status: chinese), "Chinese mode")
        var englishWords = ImeStatus()
        englishWords.chineseMode = false
        englishWords.englishWords = true
        T.expect(sendsContext(KC.a, status: englishWords), "English word completion")
        var englishLetters = ImeStatus()
        englishLetters.chineseMode = false
        englishLetters.englishWords = false
        T.expect(!sendsContext(KC.a, status: englishLetters), "English letter by letter: none")
        T.expect(!sendsContext(KC.space, status: englishLetters), "nor for Space there")
    }

    T.test("context: before any answer of the engine (it started at the key) the engine's default, Chinese, reads it") {
        // The engine did not run when the field was activated (no session, no state); it starts
        // at the key (ServiceHost's retry), whose context is read as for Chinese mode.
        let r = rig(text: "你好")
        r.factoryWorks = false
        r.activate()
        T.expect(r.sessions.isEmpty && r.adapter.lastImeStatus == nil)
        r.factoryWorks = true
        r.onNewSession = { $0.downScript.append(Out.composing("n", candidates: ["你"])) }
        r.key(KC.n)
        T.expectEqual(r.sessions.count, 1, "the session is made at the key")
        T.expectEqual(contexts(r), [Context(text: "你好", textRead: true, newInputBox: false)])
    }

    T.test("context: the mode is the engine's last answer, which a switch changes") {
        let r = rig(text: "你好")
        var englishLetters = ImeStatus()
        englishLetters.chineseMode = false
        englishLetters.englishWords = false
        r.initialStatus = englishLetters
        r.ensureSession()
        var chinese = englishLetters
        chinese.chineseMode = true
        // The key a passes in English; the engine's answer to the next key says Chinese again.
        r.answerKeyDowns([Out.idle(ime: englishLetters), Out.idle(ime: chinese),
                          Out.composing("n", candidates: ["你"], ime: chinese)])
        r.key(KC.a)
        T.expect(contexts(r).isEmpty, "English letters: no context")
        r.key(KC.b)  // its answer switches to Chinese
        r.key(KC.n)
        T.expectEqual(contexts(r).count, 1, "Chinese again: read")
    }

    T.test("context: not while composing, also for Space and digits") {
        let r = rig(text: "你好")
        r.answerKeyDowns([Out.composing("n", candidates: ["你"]), Out.composing("n", candidates: ["你"]),
                          Out.commit("你")])
        r.key(KC.n)
        r.key(KC.digit2)
        r.key(KC.space)
        T.expectEqual(contexts(r).count, 1, "only the first key")
    }

    // MARK: what a model plugin may be given

    func pluginReports(_ r: Rig) -> [Bool] {
        r.sessions.flatMap { session in
            session.calls.compactMap { call -> Bool? in
                if case .setPluginsAllowed(let allowed) = call { return allowed }
                return nil
            }
        }
    }

    T.test("plugins: allowed for an ordinary application, before any text is read") {
        let r = rig(text: "你好")
        r.activate()
        T.expect(!pluginReports(r).isEmpty && pluginReports(r).allSatisfy { $0 }, "\(pluginReports(r))")
        let calls = r.session.calls
        let told = calls.firstIndex(of: .setPluginsAllowed(true))
        let read = calls.firstIndex { if case .setContext = $0 { return true } else { return false } }
        T.expect(told != nil && (read == nil || told! < read!), "\(calls)")
    }

    T.test("plugins: never for a terminal") {
        for bundle in ["com.apple.Terminal", "com.googlecode.iterm2", "org.tabby"] {
            let r = rig(text: "你好")
            r.client.bundleIdentifier = bundle
            r.activate()
            r.answerKeyDowns([Out.composing("n", candidates: ["你"])])
            r.key(KC.n)
            T.expect(!pluginReports(r).isEmpty && pluginReports(r).allSatisfy { !$0 }, "\(bundle)")
        }
        let unknown = rig(text: "你好")
        unknown.client.bundleIdentifier = nil
        unknown.activate()
        T.expect(!pluginReports(unknown).contains(true), "a client that cannot be told from a terminal")
    }

    // MARK: private boxes and the units read

    func privateReports(_ r: Rig) -> [Bool] {
        r.sessions.flatMap { session in
            session.calls.compactMap { call -> Bool? in
                if case .setPrivateInput(let isPrivate) = call { return isPrivate }
                return nil
            }
        }
    }

    T.test("context: a password field is reported private once, and the box after it as a new one") {
        let r = rig(text: "你好")
        r.client.textReadable = false
        r.answerKeyDowns([Out.composing("n", candidates: ["你"]), Out.commit("你"),
                          Out.composing("n", candidates: ["你"])])
        r.key(KC.n)
        r.key(KC.space)
        let reads = r.client.totalTextReads
        r.client.isSecureInputActive = true
        r.key(KC.n)
        r.key(KC.i)
        r.flagsChanged(KC.shift, Flags.shiftDown)
        r.flagsChanged(KC.shift, [])
        T.expectEqual(privateReports(r), [true], "once")
        T.expectEqual(r.client.totalTextReads, reads, "nothing read in the password field")
        // The same client again, still unreadable: it says "new box", or the engine would keep
        // taking it for the private one.
        r.client.isSecureInputActive = false
        r.key(KC.n)
        T.expectEqual(privateReports(r), [true, false])
        T.expectEqual(contexts(r).last, Context(text: "", textRead: false, newInputBox: true))
    }

    T.test("context: a password field is reported also where no context is read, and left again") {
        let r = rig(text: "x", enabled: false)
        r.ensureSession()
        r.client.isSecureInputActive = true
        r.key(KC.n)
        r.client.isSecureInputActive = false
        r.client.bundleIdentifier = "com.apple.Terminal"
        r.key(KC.n)
        T.expectEqual(privateReports(r), [true, false])
        T.expectEqual(contexts(r), [Context(text: "", textRead: false, newInputBox: true)])
    }

    /// Everything that reads or uses text is off, in the language `status` says.
    func plainRig(_ status: ImeStatus = ImeStatus()) -> Rig {
        let r = rig(text: "secret", enabled: false)
        r.initialStatus = status
        r.ensureSession()
        return r
    }
    func english() -> ImeStatus {
        var status = ImeStatus()
        status.chineseMode = false
        status.englishWords = false
        return status
    }

    T.test("private: reported with everything off, by a key in every language, a modifier and the menus") {
        let ways: [(String, ImeStatus, (Rig) -> Void)] = [
            ("Chinese", ImeStatus(), { $0.key(KC.n) }),
            ("direct English", english(), { $0.key(KC.n) }),
            ("a key that types nothing", english(), { $0.key(KC.left) }),
            ("modifier", ImeStatus(), { $0.flagsChanged(KC.shift, Flags.shiftDown) }),
            ("menu", ImeStatus(), { $0.adapter.performMenuCommand(.fullShape, client: $0.client) }),
            ("menu bar", ImeStatus(), { $0.adapter.performMenuBarCommand(.fullShape) }),
            ("menu bar click", ImeStatus(), { $0.adapter.toggleChineseFromMenuBar() }),
        ]
        for (name, status, act) in ways {
            let r = plainRig(status)
            r.client.isSecureInputActive = true
            act(r)
            act(r)
            T.expectEqual(privateReports(r), [true], name)
            r.client.isSecureInputActive = false
            act(r)
            T.expectEqual(privateReports(r), [true, false], "\(name): left")
            T.expectEqual(r.client.totalTextReads, 0, name)
        }
    }

    T.test("private: a session made in a password field hears of it before anything else is asked") {
        let r = rig(text: "x", enabled: false)
        r.client.isSecureInputActive = true
        r.adapter.performMenuCommand(.fullShape, client: r.client)
        T.expectEqual(r.sessions.count, 1)
        let calls = r.session.calls
        let told = calls.firstIndex(of: .setPrivateInput(true))
        let asked = calls.firstIndex(of: .status)
        T.expect(told != nil && asked != nil && told! < asked!, "\(calls)")
    }

    T.test("private: a menu command puts nothing of a composition into a password field") {
        let r = plainRig()
        r.startComposition("ni")
        r.client.isSecureInputActive = true
        r.adapter.performMenuCommand(.wubi, client: r.client)
        T.expectEqual(r.session.count(of: .commitComposition), 0)
        T.expectEqual(r.client.insertedTexts, [])
        T.expect(!r.adapter.isComposing && !r.client.hasMarkedText)
    }

    // MARK: what the diagnostic log may say (EngineKey.typedMayBeLogged)

    T.test("log: the keys of an ordinary box may be logged; a key made without asking may not") {
        T.expect(!EngineKey(virtualKey: 0x4E).typedMayBeLogged, "the default")
        for status in [ImeStatus(), english()] {
            let r = plainRig(status)
            r.key(KC.n)
            let keys = r.session.realKeys
            T.expect(!keys.isEmpty && keys.allSatisfy { $0.typedMayBeLogged }, "\(keys)")
        }
    }

    T.test("log: no key after a box is left until the next one is asked, and none that was not typed") {
        let r = plainRig()
        r.key(KC.n)
        r.adapter.deactivate(client: r.client)
        r.flagsChanged(KC.shift, Flags.shiftDown)
        T.expect(r.session.realKeys.last?.typedMayBeLogged == true, "asked again")
        r.key(KC.a, Flags.commandDown)  // cancels the tap with a key of the adapter's own
        r.key(KC.n)
        let own = r.session.keys.filter { $0.virtualKey == VK.noKey }
        T.expect(!own.isEmpty && own.allSatisfy { !$0.typedMayBeLogged }, "\(own)")
    }

    T.test("log: a password field sends no key, and the word after it may be logged again") {
        let r = plainRig()
        r.answerKeyDowns([Out.composing("n", candidates: ["你"])])
        r.key(KC.n)
        r.client.isSecureInputActive = true
        let before = r.session.realKeys.count
        r.key(KC.i)
        T.expectEqual(r.session.realKeys.count, before)
        r.client.isSecureInputActive = false
        r.key(KC.n)
        T.expect(r.session.realKeys.last?.typedMayBeLogged == true)
    }

    T.test("log: the geometry log writes nothing, and makes no message, in secure input") {
        var made = 0
        func message() -> String { made += 1; return "caret" }
        Log.geometry(message(), isPrivate: { true })
        T.expectEqual(made, 0)
        Log.geometry(message(), isPrivate: { false })
        T.expectEqual(made, 1)
    }

    T.test("context: a password field is reported at the focus, and the focus elsewhere lifts it, before any key") {
        let r = rig(text: "x")
        r.client.isSecureInputActive = true
        r.activate()
        T.expectEqual(privateReports(r), [true])
        r.client.isSecureInputActive = false
        r.activate()
        T.expectEqual(privateReports(r), [true, false])
        T.expect(contexts(r).isEmpty)
        T.expectEqual(r.client.totalTextReads, 0)
        T.expect(r.sessions.allSatisfy { $0.keys.isEmpty })
    }

    T.test("context: no units to read still report the box, without asking for text") {
        let r = rig(text: "你好")
        r.world.settings.contextReadUnits = 0
        r.answerKeyDowns([Out.composing("n", candidates: ["你"])])
        r.key(KC.n)
        T.expectEqual(r.client.textRequests.count, 0)
        T.expectEqual(contexts(r), [Context(text: "", textRead: true, newInputBox: false)])
    }

    T.test("context: as many units as the settings say are read") {
        let r = rig(text: String(repeating: "好", count: 600))
        r.world.settings.contextReadUnits = 400
        r.answerKeyDowns([Out.composing("n", candidates: ["你"])])
        r.key(KC.n)
        T.expectEqual(contexts(r).first?.text.utf16.count, 400)
    }

    T.test("next words: new settings under which the engine dropped them close the window") {
        for dropped in [true, false] {
            let world = World()
            world.settings.showsNextWords = true
            let r = Rig(world: world)
            r.startComposition("ni")
            r.answerKeyDowns([Out.commit("你")])
            r.key(KC.space)
            var words = Out.composing("", candidates: ["好", "们"], revision: 2)
            words.composing = false
            words.predicting = true
            let shown = words
            r.session.responder = { call in call == .refreshCandidates ? shown : nil }
            r.session.candidatesDidChange?()
            T.expect(r.adapter.isPredicting && r.window.isVisible, "setup: next words shown")
            if dropped {
                var gone = KeyOutput()
                gone.status = .processFailed  // refreshCandidates with nothing to show
                let answer = gone
                r.session.responder = { call in call == .refreshCandidates ? answer : nil }
            }
            r.adapter.settingsDidChange()
            T.expectEqual(r.adapter.isPredicting, !dropped)
            T.expectEqual(r.window.isVisible, !dropped)
            T.expect(!r.adapter.isComposing, "no composition either way")
        }
    }
}
