// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Reading the text before the caret (README "Composition model" rule 8):
// off by default (on with laya.enable), at most 256 UTF-16 units, cut on a character boundary, a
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
        r.world.settings.readsContext = enabled
        return r
    }

    T.test("context: off by default nothing is read and nothing is sent") {
        let r = rig(text: "你好世界", enabled: false)
        r.answerKeyDowns([Out.composing("n", candidates: ["你"])])
        r.key(KC.n)
        T.expect(r.client.textRequests.isEmpty)
        T.expect(contexts(r).isEmpty)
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
        T.expect(contexts(r).allSatisfy { !$0.textRead })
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
}
