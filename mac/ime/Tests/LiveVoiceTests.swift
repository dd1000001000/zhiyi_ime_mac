// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// voice.text_in_box (issue #117): the text shown in the input box while the user speaks. The cases
// are those of the Windows text service (test/tsf/text_service_voice_test.cc), and what only macOS
// has: an application that ends the marking on a click and keeps the text, commitComposition, and
// clients that keep no marked text or do not follow a range.

import Foundation

@MainActor
func registerLiveVoiceTests() {
    typealias T = TestKit
    let inBox = SessionCall.takeVoiceStatus(textInBox: true)
    let onBar = SessionCall.takeVoiceStatus(textInBox: false)

    /// Nothing of the text while speaking is left, and nothing was ever typed with it.
    @MainActor func expectGone(_ v: VoiceRig, _ text: String, _ what: String) {
        T.expectNil(v.adapter.liveVoiceText, what)
        T.expectNil(v.adapter.shownVoiceText, what)
        T.expectEqual(v.client.string, text, what)
        T.expect(!v.client.hasMarkedText, what)
    }

    T.test("live voice: off, the engine is not asked for it and the box stays as it is") {
        let v = VoiceRig(text: "ab")
        v.startRecording()
        v.hear("one")
        T.expect(v.session.has(onBar) && !v.session.has(inBox))
        expectGone(v, "ab", "off")
        T.expectEqual(v.client.markedHistory, [])
    }

    T.test("live voice: the text grows and shrinks in one marked text, the same one is not written again") {
        let v = VoiceRig(text: "ab")
        v.say("")
        T.expect(v.session.has(inBox))
        T.expectEqual(v.client.markedHistory.count, 0)
        v.hear("one")
        v.hear("one too three")
        v.hear("one two")
        let writes = v.client.markedHistory.count
        v.hear("one two")
        T.expectEqual(v.client.markedHistory.count, writes)
        v.hear("one two four", .recognizing)
        T.expectEqual(v.client.markedString, "one two four")
        T.expectEqual(v.client.string, "abone two four")
        T.expectEqual(v.client.clearCount, 0, "replaced whole, never taken out in between")
        T.expectEqual(v.client.insertedTexts, [])
        T.expectEqual(v.adapter.liveVoiceText, "one two four")
        T.expectNil(v.adapter.shownVoiceText)
        T.expect(!v.adapter.isComposing)
        v.hear("")
        expectGone(v, "ab", "taken back")
        v.hear("five")
        T.expectEqual(v.client.string, "abfive")
        v.hear("", .idle)
        expectGone(v, "ab", "idle")
        T.expect(!v.polling)
    }

    T.test("live voice: the final text takes its place and waits for a key as before") {
        for (key, left) in [(KC.returnKey, "abone two"), (KC.delete, "ab"), (KC.escape, "ab")] {
            let v = VoiceRig(text: "ab")
            v.say("one too")
            v.finish("one two")
            T.expect(!v.polling)
            T.expectNil(v.adapter.liveVoiceText)
            T.expectEqual(v.adapter.shownVoiceText, "one two")
            T.expectEqual(v.client.markedString, "one two")
            T.expectEqual(v.client.clearCount, 0)
            T.expect(v.rig.key(key))
            T.expectEqual(v.client.string, left)
            T.expect(!v.client.hasMarkedText)
        }
    }

    T.test("live voice: a long text (issue #124: up to 8000 bytes) is shown, kept and typed whole") {
        let long = String(repeating: "今天开会说了三件事。", count: 266)  // 7980 bytes
        T.expectEqual(long.utf8.count, 7980)
        let v = VoiceRig(text: "ab")
        v.say(String(long.dropLast(5)))
        T.expectEqual(v.client.markedString, String(long.dropLast(5)))
        v.finish(long)
        T.expectEqual(v.client.markedString, long)
        T.expect(v.rig.key(KC.returnKey))
        T.expectEqual(v.client.string, "ab" + long)
        T.expect(!v.client.hasMarkedText)

        let pause = VoiceRig(text: "ab")
        pause.say("one")
        pause.finish(long, commit: true)
        T.expectEqual(pause.client.insertedTexts, [long])
        expectGone(pause, "ab" + long, "inserted")
    }

    T.test("live voice: a pause inserts over it with nothing in between") {
        let v = VoiceRig(text: "ab")
        v.say("one too")
        let mark = v.rig.log.mark()
        v.finish("one two", commit: true)
        T.expectEqual(v.rig.log.since(mark).filter { $0.isInsert || $0.isSetMarked || $0.isClearMarked },
                      [.insert("one two", textRangeNotFound)])
        expectGone(v, "abone two", "inserted")
    }

    T.test("live voice: a recording that ends without a text takes it away") {
        for state in [VoiceState.idle, .done, .doneCommit] {
            let v = VoiceRig(text: "ab")
            v.say("half")
            v.hear("", state)
            expectGone(v, "ab", "\(state)")
            T.expect(!v.polling, "\(state)")
            T.expectEqual(v.client.insertedTexts, [], "\(state)")
            v.say("next")
            T.expectEqual(v.client.string, "abnext", "the next recording is a clean one")
        }
    }

    T.test("live voice: no key keeps it or ends the recording") {
        let v = VoiceRig(text: "ab")
        v.rig.world.settings.contextReadUnits = ContextReader.maximumUnits
        v.say("half")
        let writes = v.client.markedHistory.count
        for code in [KC.n, KC.space, KC.returnKey, KC.delete, KC.left] {
            T.expect(v.rig.key(code), "\(code)")
            T.expectEqual(v.adapter.liveVoiceText, "half", "\(code)")
            T.expectEqual(v.client.markedString, "half", "\(code)")
        }
        v.rig.flagsChanged(KC.shift, Flags.shiftDown)
        v.rig.flagsChanged(KC.shift, [])
        T.expectEqual(v.client.markedString, "half")
        T.expectEqual(v.client.markedHistory.count, writes)
        T.expectEqual(v.client.insertedTexts, [])
        T.expect(v.polling)
        T.expectEqual(v.client.totalTextReads, 0, "never read as the text before the caret")
    }

    T.test("live voice: Esc takes it away at once") {
        let v = VoiceRig(text: "ab")
        v.say("half")
        v.session.responder = { call in
            if case .key(let key) = call, !key.isKeyUp { return Out.idle(eaten: true) }
            return nil
        }
        v.session.voiceStatuses = []  // the engine dropped it: idle
        T.expect(v.rig.key(KC.escape))
        expectGone(v, "ab", "Esc")
        T.expect(!v.polling)
        T.expectEqual(v.client.insertedTexts, [])
    }

    T.test("live voice: a key the application gets finds none of it, and it comes back") {
        for (code, flags) in [(KC.c, Flags.commandDown), (UInt16(102), ModifierFlags())] {
            let v = VoiceRig(text: "ab")
            v.say("half")
            T.expect(!v.rig.key(code, flags))
            expectGone(v, "ab", "\(code)")
            T.expect(v.polling, "\(code)")
            v.hear("half of")
            T.expectEqual(v.client.markedString, "half of", "\(code)")
        }
    }

    T.test("live voice: what the engine types while it is shown comes after the final text") {
        for ended in [true, false] {
            let v = VoiceRig(text: "ab")
            v.say("half")
            v.session.voiceStatuses = [ended ? VoiceStatus(state: .done, text: "all")
                                             : VoiceStatus(state: .listening, text: "half of")]
            v.session.responder = { call in
                guard case .key(let key) = call, !key.isKeyUp else { return nil }
                return Out.composing("ni", candidates: ["你"])
            }
            v.rig.key(KC.n)
            T.expectEqual(v.client.stableString, ended ? "aball" : "ab", "\(ended)")
            T.expectEqual(v.client.markedString, "ni", "\(ended)")
            T.expectNil(v.adapter.liveVoiceText)
            T.expect(v.adapter.isComposing)
            v.hear("half of it")
            T.expectEqual(v.client.markedString, "ni", "typing keeps the box")
        }
    }

    T.test("live voice: selected text, marked text, or a selection not told keep it on the bar") {
        let cases: [(String, (FakeTextClient) -> Void)] = [
            ("selected", { $0.userSelects(NSRange(location: 0, length: 2)) }),
            ("not told", { $0.reportsSelection = false }),
            ("marked", { $0.lateMarkedRange = NSRange(location: 0, length: 1) }),
        ]
        for (name, prepare) in cases {
            let v = VoiceRig(text: "ab")
            prepare(v.client)
            v.say("half")
            expectGone(v, "ab", name)
            T.expectEqual(v.client.markedHistory, [], name)
            v.client.userSelects(NSRange(location: 2, length: 0))
            v.client.reportsSelection = true
            v.client.lateMarkedRange = nil
            v.session.forgetCalls()
            v.hear("half of")
            T.expectEqual(v.session.calls, [onBar], "\(name): for the rest of this recording")
            expectGone(v, "ab", name)
        }
    }

    T.test("live voice: a client that keeps no marked text has it on the bar and the final text at once") {
        let v = VoiceRig(text: "ab")
        v.client.marksAreInvisible = true
        v.say("half")
        expectGone(v, "ab", "invisible")
        v.session.forgetCalls()
        v.hear("half of")
        T.expectEqual(v.session.calls, [onBar])
        v.finish("all")
        T.expectEqual(v.client.string, "aball")
    }

    T.test("live voice: every way out of the box takes it away and drops the recording once") {
        let endings: [(String, (VoiceRig) -> Void)] = [
            ("deactivate", { $0.rig.deactivate() }),
            ("commitComposition", { $0.rig.commitComposition() }),
            ("cancelComposition", { $0.rig.cancelComposition() }),
            ("menu", { $0.rig.menu(.english) }),
            ("close", { $0.adapter.close() }),
            ("another controller", { _ = VoiceRig(world: $0.rig.world, label: "B") }),
            ("another program", { $0.adapter.systemDidChange(.applicationActivated(bundleIdentifier: "other")) }),
            ("secure input", { $0.client.isSecureInputActive = true; $0.rig.key(KC.n) }),
            ("secure input, poll", { $0.client.isSecureInputActive = true; $0.timers.fire(VoiceRig.poll) }),
        ]
        for (name, end) in endings {
            let v = VoiceRig(text: "ab")
            let session = v.session
            v.say("half")
            session.forgetCalls()
            end(v)
            expectGone(v, "ab", name)
            T.expectEqual(v.client.insertedTexts, [], name)
            T.expect(!v.polling, name)
            T.expectEqual(session.count(of: .cancelVoice), 1, name)
            T.expect(!session.has(inBox), name)
        }
    }

    T.test("live voice: another box of the same controller gets nothing of it") {
        let v = VoiceRig(text: "ab")
        v.say("half")
        v.session.forgetCalls()
        let other = FakeTextClient(log: v.rig.log, name: "other", text: "cd")
        other.clientIdentifier = "other"
        _ = v.adapter.handleKeyDown(KeyInput(keyCode: KC.n, flags: [], isRepeat: false), client: other)
        expectGone(v, "ab", "the old box")
        T.expectEqual(v.session.count(of: .cancelVoice), 1)
        T.expectEqual(other.string, "cd")
        T.expectEqual(other.markedHistory, [])
        T.expectEqual(other.clearCount, 0)
    }

    T.test("live voice: a service that forgot the session takes it away") {
        let v = VoiceRig(text: "ab")
        v.say("half")
        v.session.isDead = true
        v.rig.key(KC.n)
        expectGone(v, "ab", "lost")
        T.expect(!v.polling)
    }

    // A click in a Cocoa text view: the marking ends and the text stays as if it were typed.
    T.test("live voice: text the application keeps on a click is taken out, the recording goes on") {
        let v = VoiceRig(text: "abcd")
        v.client.userSelects(NSRange(location: 2, length: 0))
        v.say("half")
        T.expectEqual(v.client.string, "abhalfcd")
        for (clicked, caret) in [(1, 1), (8, 4), (4, 2)] {
            let v = VoiceRig(text: "abcd")
            v.client.userSelects(NSRange(location: 2, length: 0))
            v.say("half")
            v.client.applicationUnmarksKeepingText()
            v.client.userSelects(NSRange(location: clicked, length: 0))
            v.session.forgetCalls()
            v.hear("half of")
            expectGone(v, "abcd", "\(clicked)")
            T.expectEqual(v.client.selection, NSRange(location: caret, length: 0), "the caret stays: \(clicked)")
            T.expect(v.polling)
            T.expectEqual(v.session.calls, [onBar], "\(clicked)")
            v.finish("all")  // at the new caret, as without it
            T.expectEqual(v.client.markedRange(), NSRange(location: caret, length: 3), "\(clicked)")
        }
    }

    T.test("live voice: nothing is taken out where the application's text is another one") {
        let cases: [(String, (FakeTextClient) -> Void)] = [
            ("removed", { $0.applicationRemovesMarkedText() }),
            ("removed, the same words after it", {
                $0.applicationRemovesMarkedText()
                T.expectEqual($0.text(in: NSRange(location: 2, length: 2)), "xx")
            }),
        ]
        for (name, change) in cases {
            let v = VoiceRig(text: "abxx")
            v.client.userSelects(NSRange(location: 2, length: 0))
            v.say("xx")
            change(v.client)
            v.hear("xx y")
            expectGone(v, "abxx", name)
            T.expectEqual(v.client.insertedTexts, [], name)
            T.expect(v.polling, name)
        }
    }

    T.test("live voice: with the length not told nothing is taken out by range") {
        for kept in [false, true] {
            let v = VoiceRig(text: "abxx")
            v.client.reportsLength = false
            v.client.userSelects(NSRange(location: 2, length: 0))
            v.say("xx")
            if kept { v.client.applicationUnmarksKeepingText() } else { v.client.applicationRemovesMarkedText() }
            v.hear("xx y")
            // Which of the two it was cannot be told: the user's own "xx" may be what stands there.
            expectGone(v, kept ? "abxxxx" : "abxx", "\(kept)")
            T.expectEqual(v.client.insertedTexts, [], "\(kept)")
            T.expect(v.polling, "\(kept)")
        }
    }

    T.test("live voice: the caret moved out of it takes it away and stays where it is") {
        for (clicked, caret) in [(0, 0), (8, 4)] {
            let v = VoiceRig(text: "abcd")
            v.client.userSelects(NSRange(location: 2, length: 0))
            v.say("half")
            v.client.userSelects(NSRange(location: clicked, length: 0))
            v.session.forgetCalls()
            v.hear("half of")
            expectGone(v, "abcd", "\(clicked)")
            T.expectEqual(v.client.selection, NSRange(location: caret, length: 0), "\(clicked)")
            T.expect(v.polling)
            T.expectEqual(v.session.calls, [onBar])
        }
        // Inside it nothing happens, nor where the application always tells the same selection.
        let inside = VoiceRig(text: "ab")
        inside.say("half")
        inside.client.userSelects(NSRange(location: 3, length: 0))
        inside.hear("half of")
        T.expectEqual(inside.client.markedString, "half of")
        let pinned = VoiceRig(text: "ab")
        pinned.client.pinnedSelection = NSRange(location: 0, length: 0)
        pinned.say("half")
        pinned.hear("half of")
        T.expectEqual(pinned.client.markedString, "half of")
    }

    T.test("live voice: the final text kept after a click leaves the caret where the user put it") {
        for leave in [false, true] {
            let v = VoiceRig(text: "abcdef")
            v.say("half")
            v.finish("all")
            v.client.userSelects(NSRange(location: 1, length: 0))
            if leave { v.rig.deactivate() } else { v.rig.commitComposition() }
            T.expectEqual(v.client.string, "abcdefall", "\(leave)")
            T.expectEqual(v.client.insertedTexts.filter { !$0.isEmpty }, ["all"], "\(leave)")
            T.expectEqual(v.client.selection, NSRange(location: 1, length: 0), "\(leave)")
        }
    }

    T.test("live voice: the final text stays in its own box, whichever client the call is for") {
        let v = VoiceRig(text: "ab")
        v.say("half")
        v.finish("all")
        let other = FakeTextClient(log: v.rig.log, name: "other")
        other.clientIdentifier = "other"
        v.adapter.deactivate(client: other)
        T.expectEqual(v.client.string, "aball")
        T.expect(!v.client.hasMarkedText)
        T.expectEqual(other.insertedTexts, [])
    }

    T.test("live voice: a key that comes while the application is being told wins") {
        let v = VoiceRig(text: "ab")
        v.say("half")
        v.client.onSetMarkedText = { [unowned v] _ in
            v.client.onSetMarkedText = nil
            v.rig.commitComposition()
        }
        v.hear("half of")
        expectGone(v, "ab", "ended in the middle")
        T.expect(!v.polling)
        T.expectEqual(v.session.count(of: .cancelVoice), 1)
    }

    /// The final text "all" after "ab"; `inner` runs from inside its setMarkedText, or while the
    /// application is asked for `question` after it.
    @MainActor func finishing(live: Bool, while question: FakeTextClient.Question? = nil,
                              _ inner: @escaping (VoiceRig) -> Void) -> VoiceRig {
        let v = VoiceRig(text: "ab")
        if live { v.say("half") } else { v.startRecording() }
        v.session.responder = { call in
            guard case .key(let key) = call, !key.isKeyUp else { return nil }
            return Out.composing("ni", candidates: ["你"])
        }
        v.client.onSetMarkedText = { [unowned v] text in
            guard text.text == "all" else { return }
            v.client.onSetMarkedText = nil
            if let question {
                v.client.whileAsked = (question, { [unowned v] in inner(v) })
            } else {
                inner(v)
            }
        }
        v.finish("all")
        return v
    }

    T.test("live voice: a key in the middle of the final text keeps it and types after it") {
        for live in [true, false] {
            for question in [nil, FakeTextClient.Question.markedRange, .selectedRange] {
                let what = "\(live) \(String(describing: question))"
                let v = finishing(live: live, while: question) { $0.rig.key(KC.n) }
                T.expectNil(v.adapter.shownVoiceText, what)
                T.expectEqual(v.client.stableString, "aball", what)
                T.expectEqual(v.client.markedString, "ni", what)
                T.expect(v.adapter.isComposing, what)
                v.rig.key(KC.n)
                T.expectEqual(v.client.string, "aballni", "\(what): the next key")
            }
        }
    }

    T.test("live voice: the box left in the middle of the final text keeps it once") {
        for live in [true, false] {
            for unmarks in [true, false] {
                for leave in [true, false] {
                    let what = "\(live) \(unmarks) \(leave)"
                    let v = finishing(live: live) {
                        if unmarks { $0.client.applicationUnmarksKeepingText() }
                        if leave { $0.rig.deactivate() } else { $0.rig.commitComposition() }
                    }
                    expectGone(v, "aball", what)
                    T.expectEqual(v.client.insertedTexts, unmarks ? [] : ["all"], what)
                }
            }
        }
    }

    T.test("live voice: Esc in the middle of the final text deletes it, a modifier's release changes nothing") {
        let v = finishing(live: true) { $0.rig.key(KC.escape) }
        expectGone(v, "ab", "Esc")
        let other = finishing(live: true) { $0.rig.flagsChanged(KC.shift, []) }
        T.expectEqual(other.adapter.shownVoiceText, "all")
        T.expectEqual(other.client.markedString, "all")
        T.expect(other.rig.key(KC.returnKey))
        T.expectEqual(other.client.string, "aball")
    }

    // A shortcut of the application's menu (Cmd+S) sends no keyDown.
    T.test("live voice: the press of Command takes it away, and it comes back after the release") {
        let v = VoiceRig(text: "ab")
        v.say("half")
        v.heldFlags = Flags.commandDown
        v.rig.flagsChanged(KC.command, Flags.commandDown)
        expectGone(v, "ab", "Command")
        T.expect(v.polling)
        v.hear("half of")
        expectGone(v, "ab", "held")
        v.heldFlags = []
        v.rig.flagsChanged(KC.command, [])
        v.hear("half of")
        T.expectEqual(v.client.markedString, "half of")
        T.expectEqual(v.client.insertedTexts, [])
    }

    T.test("live voice: its writing does not spoil the tap that stops the recording") {
        let v = VoiceRig(text: "ab")
        v.say("half")
        v.rig.flagsChanged(KC.rightOption, Flags.rightOptionDown)
        v.hear("half of")
        v.rig.world.now += 0.2
        v.rig.flagsChanged(KC.rightOption, [])
        T.expectEqual(v.keys.calls.last, .modifier(VK.rightMenu, isDown: false, spoiled: false))
        v.rig.flagsChanged(KC.rightOption, Flags.rightOptionDown)
        v.client.userSelects(NSRange(location: 0, length: 0))
        v.rig.flagsChanged(KC.rightOption, [])
        T.expectEqual(v.keys.calls.last, .modifier(VK.rightMenu, isDown: false, spoiled: true), "a click does")
    }

    T.test("live voice: the correction window says busy and it stays") {
        let v = VoiceRig(text: "ab")
        v.rig.world.settings.correction.enabled = true
        v.rig.world.settings.correctionShortcut = KeyShortcut("Ctrl+Alt+G")
        v.say("half")
        T.expect(v.rig.key(KC.letter("g"), [.control, .leftControl, .option, .leftOption]))
        T.expect(v.session.calls.contains(.beginCorrection(.busy, text: "", before: "")), "\(v.session.calls)")
        T.expectEqual(v.client.markedString, "half")
        T.expect(v.polling)
    }
}

// shortcuts.select_second_third (issue #98): the engine picks when a Shift or Control comes up; here
// the ups reach it, their text goes in, and what is no tap is told.
@MainActor
func registerSelectKeyTests() {
    typealias T = TestKit

    T.test("select keys: each Shift and Control goes to the engine, and the text of its release goes in") {
        for (code, down, virtualKey) in [(KC.shift, Flags.shiftDown, VK.leftShift),
                                         (KC.rightShift, Flags.rightShiftDown, VK.rightShift),
                                         (KC.control, Flags.controlDown, VK.leftControl),
                                         (KC.rightControl, Flags.rightControlDown, VK.rightControl)] {
            let r = Rig(text: "ab")
            r.startComposition("ni")
            r.session.responder = { call in
                guard case .key(let key) = call, key.isKeyUp, key.virtualKey == virtualKey else { return nil }
                return Out.commit("尼")
            }
            let before = r.session.keys.count
            r.flagsChanged(code, down)
            T.expectEqual(r.client.markedString, "ni", "\(code)")
            r.flagsChanged(code, [])
            let sent = r.session.keys.dropFirst(before)
            T.expectEqual(sent.map(\.virtualKey), [virtualKey, virtualKey], "\(code)")
            T.expectEqual(sent.map(\.isKeyUp), [false, true], "\(code)")
            T.expectEqual(r.client.string, "ab尼", "\(code)")
            T.expect(!r.adapter.isComposing && !r.client.hasMarkedText && !r.window.isVisible, "\(code)")
        }
    }

    /// The keys after `mark`, "x" for the one that ends a tap.
    @MainActor func names(_ r: Rig, _ mark: Int) -> [String] {
        r.session.keys.dropFirst(mark).map { $0.virtualKey == VK.noKey ? "x" : $0.isKeyUp ? "up" : "down" }
    }

    T.test("select keys: a mouse button pressed while Shift is held ends the tap") {
        let r = Rig()
        r.startComposition("ni")
        let mark = r.session.keys.count
        r.flagsChanged(KC.shift, Flags.shiftDown)
        r.world.clicks += 1  // the selection did not move: only the button tells
        r.flagsChanged(KC.shift, [])
        T.expectEqual(names(r, mark), ["down", "x", "up"])
        let next = r.session.keys.count
        r.flagsChanged(KC.shift, Flags.shiftDown)
        r.flagsChanged(KC.shift, [])
        T.expectEqual(names(r, next), ["down", "up"], "the next one is a tap")
    }

    T.test("select keys: a key that picks is a tap for as long as shortcuts.hold_ms says") {
        // (what is typed, the key's limit, held for, a tap)
        let shift: [UInt32] = [VK.leftShift, VK.rightShift]
        let cases: [(String, Bool, [UInt32], TimeInterval, TimeInterval, Bool)] = [
            ("within", true, shift, 1.5, 0.7, true),
            ("beyond", true, shift, 1.5, 1.6, false),
            ("a short limit is the engine's to judge", true, shift, 0.1, 0.4, true),
            ("not a key that picks", true, [VK.leftControl, VK.rightControl], 1.5, 0.7, false),
            ("nothing typed", false, shift, 1.5, 0.7, false),
        ]
        for (name, typed, keys, limit, held, isTap) in cases {
            let r = Rig()
            r.world.settings.selectKeys = keys
            r.world.settings.holdLimit = limit
            if typed { r.startComposition("ni") } else { r.activate() }
            let mark = r.session.keys.count
            r.flagsChanged(KC.shift, Flags.shiftDown)
            r.world.now += held
            r.flagsChanged(KC.shift, [])
            T.expectEqual(names(r, mark), isTap ? ["down", "up"] : ["down", "x", "up"], name)
        }
    }

    // Control+arrow: the system takes the arrow, only the change of the Space tells.
    T.test("select keys: a change of the Space while Control is held ends the tap") {
        let r = Rig()
        r.startComposition("ni")
        let mark = r.session.keys.count
        r.flagsChanged(KC.control, Flags.controlDown)
        r.adapter.systemDidChange(.spaceChanged)
        r.flagsChanged(KC.control, [])
        T.expectEqual(names(r, mark), ["down", "x", "up"])
        T.expect(r.adapter.isComposing)
        let next = r.session.keys.count
        r.adapter.systemDidChange(.spaceChanged)
        r.flagsChanged(KC.control, Flags.controlDown)
        r.flagsChanged(KC.control, [])
        T.expectEqual(names(r, next), ["down", "up"], "the next one is a tap")
    }

    T.test("select keys: a click on the window while Shift is held is told before it picks") {
        for held in [true, false] {
            let r = Rig()
            r.startComposition("ni")
            if held { r.flagsChanged(KC.shift, Flags.shiftDown) }
            r.session.forgetCalls()
            r.adapter.candidateClicked(index: 1)
            T.expectEqual(r.session.calls.filter { $0 == .noteShortcut || $0 == .selectCandidate(1, 1) },
                          held ? [.noteShortcut, .selectCandidate(1, 1)] : [.selectCandidate(1, 1)])
        }
    }

    T.test("select keys: the voice key reader hears when there are candidates to pick") {
        @MainActor func heard(_ prepare: (VoiceRig) -> Void) -> Bool {
            let v = VoiceRig()
            prepare(v)
            v.rig.flagsChanged(KC.rightShift, Flags.rightShiftDown)
            return v.keys.candidatesToPick
        }
        T.expect(!heard { _ in }, "nothing is typed")
        T.expect(heard { $0.rig.startComposition("ni") }, "candidates")
        T.expect(!heard { $0.rig.startComposition("ni", candidates: []) }, "no candidates")
        func composing(_ change: (inout ImeStatus) -> Void) -> KeyOutput {
            var ime = ImeStatus()
            change(&ime)
            return Out.composing("ni", candidates: ["你", "尼"], ime: ime)
        }
        for (name, out) in [("English", composing { $0.chineseMode = false }), ("混输", composing { $0.mixedTyping = true })] {
            T.expect(!heard { $0.rig.answerKeyDowns([out]); $0.rig.key(KC.n) }, name)
        }
        T.expect(!heard { $0.say("half") }, "recording")

        // Said again before every call, the ticks of a held one included.
        let v = VoiceRig()
        v.rig.startComposition("ni")
        v.keys.onModifier = { [unowned keys = v.keys] _, down, _ in keys.needsTicks = down }
        v.rig.flagsChanged(KC.rightShift, Flags.rightShiftDown)
        v.heldFlags = Flags.rightShiftDown
        v.keys.candidatesToPick = false
        v.timers.fire(VoiceRig.tick)
        T.expect(v.keys.candidatesToPick, "tick")
        v.keys.candidatesToPick = false
        v.rig.key(KC.n)
        T.expect(v.keys.candidatesToPick, "key")
    }

    T.test("select keys: ; and ' are the engine's codes by position, on any layout") {
        T.expectEqual(KeyMap.virtualKey(forKeyCode: 41), VK.oem1)
        T.expectEqual(KeyMap.virtualKey(forKeyCode: 39), VK.oem7)
        T.expectEqual(VK.oem1, 0xBA)
        T.expectEqual(VK.oem7, 0xDE)
    }
}

// Issue #115: choosing another method while something is typed puts it in as it is typed.
@MainActor
func registerMethodCommitTests() {
    typealias T = TestKit

    T.test("method: what is typed goes in as it is typed, for every other method") {
        let commands: [(MenuCommand, traditional: Bool)] = [
            (.wubi, false), (.shuangpin, false), (.zhuyin, true), (.jyutping, true), (.cangjie5, true), (.array30, true),
        ]
        for (command, traditional) in commands {
            let r = Rig(text: "ab")
            r.initialStatus.traditional = traditional
            r.answerKeyDowns([Out.composing("nihao", candidates: ["你好"], ime: r.initialStatus)])
            r.key(KC.n)
            r.menu(command)
            T.expectEqual(r.client.string, "abnihao", "\(command)")
            T.expect(!r.adapter.isComposing && !r.client.hasMarkedText && !r.window.isVisible, "\(command)")
            T.expect(!r.session.has(.commitComposition), "\(command)")
            T.expect(!r.adapter.isAwaitingNextWords, "\(command): the engine computes none")
        }
    }

    // Wubi to shuangpin takes two calls; the text can be in either answer.
    T.test("method: of two calls in a row the one with the text puts it in, once") {
        let r = Rig()
        r.initialStatus.inputMode = .wubi
        r.answerKeyDowns([Out.composing("wq", candidates: ["你"], ime: r.initialStatus)])
        r.ensureSession()
        r.key(KC.n)
        r.menu(.shuangpin)
        T.expectEqual(r.client.insertedTexts, ["wq"])
        T.expect(r.session.has(.switchInputMode(.pinyin)) && r.session.has(.setPinyinStyle(.shuangpin)))

        let later = Rig()  // the mode is right already: the style's answer has it
        later.startComposition("ni")
        later.menu(.shuangpin)
        T.expectEqual(later.client.insertedTexts, ["ni"])
        T.expect(!later.adapter.isComposing)
    }

    T.test("method: with nothing typed only the state changes") {
        let r = Rig()
        r.activate()
        r.menu(.wubi)
        T.expectEqual(r.client.insertedTexts, [])
        T.expectEqual(r.adapter.lastImeStatus?.inputMode, .wubi)
    }
}
