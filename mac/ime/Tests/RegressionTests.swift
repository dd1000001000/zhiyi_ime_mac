// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Regression tests, one for each fixed defect. Every test here fails without its fix:
//   * Caps Lock (bound to "clear") during a composition,
//   * a Command change while Shift is down, and the tap limits (time, selection),
//   * a failure of the bridge while composing,
//   * an application that pins its selection or does not tell its marked range,
//   * the input method menu while composing.
// (Secure input and keys without a VK are in KeyDownTests.swift.)

import Foundation

@MainActor
func registerFixTests() {
    typealias T = TestKit

    func cancels(_ r: Rig) -> Int {
        r.session.keys.filter { $0.virtualKey == VK.noKey && $0.isKeyUp }.count
    }

    // MARK: Caps Lock ends a composition

    T.test("fix caps: Caps Lock during a composition (binding clear) removes the marked text") {
        let r = Rig(model: true)
        r.ensureSession()
        r.session.model?.capsClearsComposition = true
        r.type("nihao")
        T.expect(r.adapter.isComposing)
        T.expect(r.window.isVisible)
        T.expect(!r.flagsChanged(KC.capsLock, [.capsLock]))
        T.expect(!r.adapter.isComposing, "the engine reset the composition")
        T.expect(!r.client.hasMarkedText, "no ghost marked text")
        T.expect(!r.window.isVisible)
        T.expect(r.client.insertedTexts.isEmpty, "clear commits nothing")
        // The key after it is a plain one: it starts a new composition (with the lock on the
        // engine passes letters through, which the model does not do; Return is what shows it).
        T.expect(!r.key(KC.returnKey, [.capsLock]), "Return is not eaten by a composition that is gone")
    }

    T.test("fix caps: the answer to Caps Lock is believed when it says the composition ended") {
        let r = Rig()
        r.startComposition("ni")
        r.answerKeyDowns([Out.idle(eaten: true, ime: ImeStatus())])
        r.flagsChanged(KC.capsLock, [.capsLock])
        T.expect(!r.adapter.isComposing)
        T.expect(!r.client.hasMarkedText)
        T.expect(!r.window.isVisible)
    }

    T.test("fix caps: a modifier event whose answer keeps the composition leaves it alone") {
        let r = Rig(model: true)
        r.type("ni")
        let marks = r.client.markedHistory.count
        r.flagsChanged(KC.control, Flags.controlDown)
        r.flagsChanged(KC.control, [])
        T.expect(r.adapter.isComposing)
        T.expectEqual(r.client.markedHistory.count, marks, "the marked text is not set again")
    }

    // MARK: A key in the middle of a question to the application

    let questions: [(String, FakeTextClient.Question)] = [
        ("marked range", .markedRange), ("selection", .selectedRange), ("text", .text),
        ("rectangle", .lineRect),
    ]
    let ownCalls: [(String, @MainActor (Rig) -> Void)] = [
        ("refresh", { $0.session.candidatesDidChange?() }),
        ("watch", { $0.look(1) }),
        ("two looks", { $0.look(2) }),
    ]
    for (asked, question) in questions {
        for (call, run) in ownCalls {
            T.test("fix overtaken: a letter typed while a \(call) asks for the \(asked) goes on") {
                let r = Rig(text: "abc", model: true)
                r.type("nih")
                r.client.whileAsked = (question, { [unowned r] in r.type("a") })
                run(r)
                r.client.whileAsked = nil
                T.expect(r.client.insertedTexts.isEmpty, "no letters are put into the text")
                T.expect(r.adapter.isComposing)
                let before = r.client.markedString ?? ""
                r.type("o")
                T.expect(r.client.insertedTexts.isEmpty)
                T.expect((r.client.markedString ?? "").count > before.count, "one composition")
                T.expect(r.window.isVisible)
            }
            T.test("fix overtaken: Return typed while a \(call) asks for the \(asked) ends it") {
                let r = Rig(text: "abc", model: true)
                r.type("nih")
                r.client.whileAsked = (question, { [unowned r] in r.key(KC.returnKey) })
                run(r)
                let ended = r.client.whileAsked == nil
                r.client.whileAsked = nil
                if !ended { r.key(KC.returnKey) }
                T.expectEqual(r.client.insertedTexts.count, 1, "committed once")
                T.expect(!r.adapter.isComposing && !r.client.hasMarkedText)
                T.expect(!r.window.isVisible, "no window is left behind")
            }
        }
    }

    T.test("fix overtaken: a refresh that comes in the middle of a key is taken after it") {
        let r = Rig(model: true)
        r.type("ni")
        r.session.forgetCalls()
        r.client.whileAsked = (.markedRange, { [unowned r] in
            r.session.candidatesDidChange?()
            T.expect(!r.session.has(.refreshCandidates), "not in the middle")
        })
        r.type("h")
        T.expect(r.session.has(.refreshCandidates))
        T.expect(r.adapter.isComposing && r.client.insertedTexts.isEmpty)
    }

    T.test("fix overtaken: a letter typed while the one before is being marked") {
        let r = Rig(text: "abc", model: true)
        r.type("n")
        var nested = false
        r.client.onSetMarkedText = { [unowned r] _ in
            if nested { return }
            nested = true
            r.type("h")
        }
        r.type("i")
        r.client.onSetMarkedText = nil
        r.type("a")
        T.expect(r.client.insertedTexts.isEmpty)
        r.key(KC.returnKey)
        T.expectEqual(r.client.insertedTexts.count, 1)
        T.expect(!r.window.isVisible)
    }

    T.test("fix overtaken: leaving while the text is being marked loses nothing") {
        let r = Rig(text: "abc", model: true)
        r.activate()
        r.client.onSetMarkedText = { [unowned r] _ in r.adapter.systemDidChange(.spaceChanged) }
        r.type("n")
        r.client.onSetMarkedText = nil
        T.expect(r.adapter.isComposing, "the marked text is still this adapter's")
        T.expect(!r.window.isVisible, "the user is elsewhere")
        r.commitComposition()
        T.expect(!r.client.hasMarkedText)
        T.expect(!r.window.isVisible)
    }

    /// Runs `act` once, in the middle of the next setMarkedText or insertText.
    func whileMarking(_ r: Rig, _ act: @escaping @MainActor (Rig) -> Void) {
        r.client.onSetMarkedText = { [unowned r] _ in r.client.onSetMarkedText = nil; act(r) }
    }
    func whileInserting(_ r: Rig, _ act: @escaping @MainActor (Rig) -> Void) {
        r.client.onInsertText = { [unowned r] _ in r.client.onInsertText = nil; act(r) }
    }
    let endings: [(String, @MainActor (Rig) -> Void)] = [
        ("deactivation", { $0.deactivate() }), ("commitComposition", { $0.commitComposition() }),
        ("cancelComposition", { $0.cancelComposition() }), ("Backspace", { $0.key(KC.delete) }),
    ]
    for (name, end) in endings {
        T.test("fix overtaken: \(name) while the first letter is being marked ends it") {
            let r = Rig(text: "abc", model: true)
            r.activate()
            whileMarking(r, end)
            r.type("n")
            T.expect(!r.client.hasMarkedText && !r.adapter.isComposing)
            T.expect(!r.window.isVisible)
        }
    }

    T.test("fix overtaken: leaving while the first letter asks leaves no window") {
        for (_, question) in questions {
            let r = Rig(text: "abc", model: true)
            r.activate()
            r.world.settings.contextReadUnits = 64
            r.client.whileAsked = (question, { [unowned r] in r.deactivate() })
            r.type("n")
            T.expect(!r.window.isVisible, "\(question)")
        }
    }

    let commits: [(String, @MainActor (Rig) -> Void)] = [
        ("Space", { $0.key(KC.space) }), ("Return", { $0.key(KC.returnKey) }),
        ("commitComposition", { $0.commitComposition() }),
    ]
    for (name, commit) in commits {
        T.test("fix overtaken: a letter typed while \(name) inserts begins the next word") {
            let r = Rig(text: "abc", model: true)
            r.type("ni")
            whileInserting(r) { $0.type("h") }
            commit(r)
            T.expect(r.adapter.isComposing && r.window.isVisible)
            T.expectEqual(r.client.markedString, r.session.model?.buffer)
            T.expectEqual(r.client.insertedTexts.count, 1)
            T.expect(r.key(KC.digit1), "a digit picks a candidate")
            T.expect(!r.client.hasMarkedText)
        }
    }

    T.test("fix overtaken: leaving while a commit is inserted loses nothing") {
        let r = Rig(text: "abc", model: true)
        r.type("ni")
        whileInserting(r) { $0.adapter.systemDidChange(.spaceChanged) }
        r.commitComposition()
        T.expect(!r.adapter.isComposing && !r.client.hasMarkedText && !r.window.isVisible)
        T.expectEqual(r.client.insertedTexts.count, 1)
    }

    T.test("fix overtaken: a language switched while the window is placed is not undone") {
        let r = Rig(text: "abc", model: true)
        r.type("n")
        r.client.whileAsked = (.lineRect, { [unowned r] in
            r.flagsChanged(KC.shift, Flags.shiftDown)
            r.flagsChanged(KC.shift, [])
        })
        r.type("i")
        T.expectEqual(r.adapter.lastImeStatus?.chineseMode, r.session.model?.ime.chineseMode)
    }

    // MARK: Command and a pending tap

    T.test("fix tap: Shift, Command down, Command up, Shift up is not a tap") {
        // Cmd+Shift+<shortcut> taken by the menu or the system: only flagsChanged arrives.
        let r = Rig(model: true)
        r.activate()
        r.flagsChanged(KC.shift, Flags.shiftDown)
        r.flagsChanged(KC.command, [.shift, .leftShift, .command, .leftCommand])
        r.flagsChanged(KC.command, Flags.shiftDown)
        r.flagsChanged(KC.shift, [])
        T.expectEqual(r.session.model?.taps, [])
        T.expectEqual(r.session.model?.ime.chineseMode, true)
        T.expect(cancels(r) >= 1, "the Command change cancelled the tap")
    }

    T.test("fix tap: Command held first, then Shift tapped, is not a tap and sends no Shift key") {
        let r = Rig(model: true)
        r.activate()
        r.flagsChanged(KC.command, Flags.commandDown)
        r.flagsChanged(KC.shift, [.command, .leftCommand, .shift, .leftShift])
        r.flagsChanged(KC.shift, Flags.commandDown)
        r.flagsChanged(KC.command, [])
        T.expectEqual(r.session.model?.taps, [])
        T.expect(r.session.realKeys.isEmpty, "\(r.session.realKeys)")
    }

    T.test("fix tap: Shift released after Command was released first is not a tap") {
        let r = Rig(model: true)
        r.activate()
        r.flagsChanged(KC.command, Flags.commandDown)
        r.flagsChanged(KC.shift, [.command, .leftCommand, .shift, .leftShift])
        r.flagsChanged(KC.command, Flags.shiftDown)
        r.flagsChanged(KC.shift, [])
        T.expectEqual(r.session.model?.taps, [])
        T.expect(r.session.realKeys.allSatisfy { !$0.isKeyUp }, "no key up without its key down")
    }

    T.test("fix tap: a plain Shift tap still works after a Command combination") {
        let r = Rig(model: true)
        r.activate()
        r.flagsChanged(KC.command, Flags.commandDown)
        r.flagsChanged(KC.command, [])
        r.flagsChanged(KC.shift, Flags.shiftDown)
        r.flagsChanged(KC.shift, [])
        T.expectEqual(r.session.model?.taps, [VK.leftShift])
    }

    // MARK: Tap time and selection

    T.test("fix tap: Shift held longer than the limit is not a tap") {
        let r = Rig(model: true)
        r.activate()
        r.flagsChanged(KC.shift, Flags.shiftDown)
        r.world.now += InputAdapter.tapTimeLimit + 0.1
        r.flagsChanged(KC.shift, [])
        T.expectEqual(r.session.model?.taps, [])
        T.expectEqual(r.session.model?.ime.chineseMode, true)
        T.expect(cancels(r) >= 1)
    }

    T.test("fix tap: Shift released within the limit is a tap") {
        let r = Rig(model: true)
        r.activate()
        r.flagsChanged(KC.shift, Flags.shiftDown)
        r.world.now += InputAdapter.tapTimeLimit - 0.1
        r.flagsChanged(KC.shift, [])
        T.expectEqual(r.session.model?.taps, [VK.leftShift])
    }

    T.test("fix tap: Ctrl held longer than the limit is not a tap either") {
        let r = Rig(model: true)
        r.activate()
        r.flagsChanged(KC.control, Flags.controlDown)
        r.world.now += 2
        r.flagsChanged(KC.control, [])
        T.expectEqual(r.session.model?.taps, [])
    }

    T.test("fix tap: the selection changing between Shift down and up (Shift+click) is not a tap") {
        let r = Rig(model: true)
        r.client.setText("abcdef", caret: 6)
        r.activate()
        r.flagsChanged(KC.shift, Flags.shiftDown)
        r.client.userSelects(NSRange(location: 2, length: 4))
        r.flagsChanged(KC.shift, [])
        T.expectEqual(r.session.model?.taps, [])
        T.expectEqual(r.session.model?.ime.chineseMode, true)
        T.expect(cancels(r) >= 1)
    }

    T.test("fix tap: an application that does not tell its selection still gets taps") {
        let r = Rig(model: true)
        r.client.reportsSelection = false
        r.activate()
        r.flagsChanged(KC.shift, Flags.shiftDown)
        r.flagsChanged(KC.shift, [])
        T.expectEqual(r.session.model?.taps, [VK.leftShift])
    }

    T.test("fix tap: the second tap after an expired press is a tap again") {
        let r = Rig(model: true)
        r.activate()
        r.flagsChanged(KC.shift, Flags.shiftDown)
        r.world.now += 5
        r.flagsChanged(KC.shift, [])
        r.flagsChanged(KC.shift, Flags.shiftDown)
        r.world.now += 0.1
        r.flagsChanged(KC.shift, [])
        T.expectEqual(r.session.model?.taps, [VK.leftShift])
    }

    // MARK: A failure of the bridge while composing

    func failingDowns(_ r: Rig) {
        r.session.responder = { call in
            if case .key(let key) = call, !key.isKeyUp { return Out.failed(.processFailed) }
            return nil
        }
    }

    T.test("fix failure: a failed key while composing is eaten and the composition stays") {
        for code in [KC.returnKey, KC.space, KC.a, KC.digit1] {
            let r = Rig()
            r.startComposition("ni")
            failingDowns(r)
            T.expect(r.key(code), "key code \(code) must not reach the application")
            T.expect(r.adapter.isComposing)
            T.expect(r.client.hasMarkedText)
        }
    }

    T.test("fix failure: a failed key with no composition goes to the application") {
        let r = Rig()
        r.ensureSession()
        failingDowns(r)
        T.expect(!r.key(KC.a))
        T.expect(!r.key(KC.returnKey))
    }

    T.test("fix failure: Esc still ends a composition whose keys all fail") {
        let r = Rig()
        r.startComposition("ni")
        failingDowns(r)
        T.expect(r.key(KC.escape))
        T.expect(!r.adapter.isComposing)
        T.expect(!r.client.hasMarkedText)
        T.expect(!r.window.isVisible)
        T.expectEqual(r.session.count(of: .clearComposition), 1)
    }

    T.test("fix failure: the engine's own eaten failure is still eaten") {
        let r = Rig()
        r.startComposition("ni")
        r.session.responder = { call in
            if case .key(let key) = call, !key.isKeyUp {
                var out = Out.failed(.processFailed)
                out.eaten = true
                return out
            }
            return nil
        }
        T.expect(r.key(KC.tab))
        T.expect(r.adapter.isComposing)
    }

    // MARK: Applications that misreport the selection or the marked range

    T.test("fix stale: a selection that is pinned outside the marked text does not drop the composition") {
        let r = Rig(model: true)
        r.client.setText("abc", caret: 3)
        r.client.pinnedSelection = NSRange(location: 0, length: 1)
        r.type("nih")
        T.expect(r.adapter.isComposing)
        T.expectEqual(r.client.markedString, "nih", "n and i were not lost")
        T.expectEqual(r.client.string, "abcnih")
        T.expectEqual(r.session.count(of: .clearComposition), 0)
    }

    T.test("fix stale: a click elsewhere is still noticed after the first marked text") {
        let r = Rig(model: true)
        r.client.setText("abc", caret: 3)
        r.type("n")
        r.client.userSelects(NSRange(location: 0, length: 0))
        r.key(KC.i)
        T.expectEqual(r.session.count(of: .clearComposition), 1)
        T.expectEqual(r.client.markedString, "i", "a new composition")
    }

    T.test("fix stale: a click is noticed in an application whose selection stays put until a click") {
        let r = Rig(model: true)
        r.client.setText("abc", caret: 3)
        r.client.pinnedSelection = NSRange(location: 3, length: 0)
        r.type("ni")
        T.expect(r.adapter.isComposing)
        r.client.pinnedSelection = NSRange(location: 0, length: 0)
        r.key(KC.h)
        T.expectEqual(r.session.count(of: .clearComposition), 1)
    }

    T.test("fix stale: a relative selection that grows with each marked update does not drop the composition") {
        let r = Rig(model: true)
        r.client.setText("ab", caret: 2)
        // First letter: selection sits at marked range {2, 1}; subsequent updates: editor reports
        // relative selection {0, len} while markedRange stays at {2, len} (observed in macOS QQ).
        r.client.onSetMarkedText = { [weak client = r.client] marked in
            let len = marked.text.utf16.count
            client?.pinnedSelection = len == 1
                ? NSRange(location: 2, length: 1)
                : NSRange(location: 0, length: len)
        }
        r.type("yij")
        T.expect(r.adapter.isComposing)
        T.expectEqual(r.client.markedString, "yij")
        T.expectEqual(r.session.count(of: .clearComposition), 0)
        // A real click elsewhere still invalidates the composition.
        r.client.pinnedSelection = NSRange(location: 1, length: 0)
        r.key(KC.i)
        T.expectEqual(r.session.count(of: .clearComposition), 1)
        T.expectEqual(r.client.markedString, "i")
    }

    T.test("fix stale: an application that cannot tell its marked range does not drop every key") {
        let r = Rig(model: true)
        r.client.setText("abc", caret: 3)
        r.client.marksAreInvisible = true
        r.type("nih")
        T.expect(r.adapter.isComposing)
        T.expectEqual(r.client.markedString, "nih")
        T.expectEqual(r.session.count(of: .clearComposition), 0)
    }

    T.test("fix stale: a dropped marked range is still noticed where the application reports it") {
        let r = Rig(model: true)
        r.client.setText("abc", caret: 3)
        r.type("ni")
        r.client.applicationUnmarksKeepingText()
        r.key(KC.h)
        T.expectEqual(r.session.count(of: .clearComposition), 1)
    }

    // MARK: A refresh the engine cannot answer ends the composition the shell shows

    T.test("fix reload: a refresh the engine fails ends the composition the shell still shows") {
        // After a reload the bridge fires candidatesDidChange; the engine has no composition, so
        // refreshCandidates answers "failed". The marked text must not stay (the next key would
        // replace it and lose the letters).
        let r = Rig()
        r.startComposition("ni")
        r.session.responder = { call in
            if case .refreshCandidates = call { return Out.failed(.processFailed) }
            return nil
        }
        r.session.candidatesDidChange?()
        T.expect(!r.adapter.isComposing)
        T.expect(!r.client.hasMarkedText)
        T.expect(!r.window.isVisible)
        T.expect(r.client.insertedTexts.isEmpty, "nothing is committed: the engine has nothing")
    }

    T.test("fix reload: a refresh with nothing shown does nothing") {
        let r = Rig()
        r.ensureSession()
        r.session.responder = { _ in Out.failed(.processFailed) }
        let before = r.client.clearCount
        r.session.candidatesDidChange?()
        T.expectEqual(r.client.clearCount, before)
    }

    // MARK: The menu while composing

    T.test("fix menu: an input mode, pinyin style or English word choice commits the composition first") {
        let cases: [(MenuCommand, String)] = [
            // (Windows 1.8.3 retired the initials-only style, #79. Since 1.9.0 English's words and
            // letters are a choice of one: letters is the item that changes words.)
            (.wubi, "wubi"), (.shuangpin, "shuangpin"), (.englishLetters, "englishletters"),
        ]
        for (command, name) in cases {
            let r = Rig()
            r.initialStatus.englishWords = true
            r.startComposition("ni")
            let mark = r.log.mark()
            r.menu(command)
            T.expectEqual(r.session.count(of: .commitComposition), 1, name)
            T.expectEqual(r.client.insertedTexts, ["ni"], name)
            T.expect(!r.adapter.isComposing, name)
            T.expect(!r.client.hasMarkedText, name)
            T.expect(!r.window.isVisible, name)
            // The commit comes before the settings change.
            let order = r.log.since(mark).compactMap { event -> String? in
                if case .session(_, let call) = event {
                    switch call {
                    case .commitComposition: return "commit"
                    case .switchInputMode, .setPinyinStyle, .setEnglishWords: return "switch"
                    default: return nil
                    }
                }
                return nil
            }
            T.expectEqual(order.first, "commit", name)
        }
    }

    T.test("fix menu: a choice that changes nothing leaves the composition alone") {
        let r = Rig()
        r.startComposition("ni")
        r.menu(.pinyin)  // already pinyin, full pinyin
        T.expect(r.adapter.isComposing)
        T.expect(r.client.hasMarkedText)
        T.expectEqual(r.session.count(of: .commitComposition), 0)
    }
    // MARK: Stale composition at every entry point (README "Composition model" 5)

    /// "abc" with the caret behind it; "ni" typed through the model engine; then `change`.
    func staleModelRig(_ change: (FakeTextClient) -> Void) -> Rig {
        let r = Rig(model: true)
        r.client.setText("abc", caret: 3)
        r.type("ni")
        change(r.client)
        return r
    }

    /// The application ended the marking and kept the text, and the user moved the caret.
    func movedOnKeepingText(_ client: FakeTextClient) {
        client.applicationUnmarksKeepingText()
        client.userSelects(NSRange(location: 0, length: 0))
    }

    /// The application dropped the marked text (and its letters) and the user moved the caret.
    func movedOnDroppingText(_ client: FakeTextClient) {
        client.applicationRemovesMarkedText()
        client.userSelects(NSRange(location: 1, length: 0))
    }

    /// What a stale composition leaves behind, whichever call finds it: nothing inserted, nothing
    /// committed, the engine told to forget, the adapter and the window let go.
    func expectEnded(_ r: Rig, text: String, _ label: String,
                     file: StaticString = #filePath, line: UInt = #line) {
        T.expectEqual(r.client.string, text, label, file: file, line: line)
        T.expect(r.client.insertedTexts.isEmpty, "\(label): inserted \(r.client.insertedTexts)",
                 file: file, line: line)
        T.expect(!r.session.has(.commitComposition), label, file: file, line: line)
        T.expect(r.session.has(.clearComposition), label, file: file, line: line)
        T.expect(!r.adapter.isComposing, label, file: file, line: line)
        T.expect(!r.client.hasMarkedText, label, file: file, line: line)
        T.expect(!r.window.isVisible, label, file: file, line: line)
    }

    T.test("fix stale: commitComposition after the application dropped the marked text inserts nothing") {
        for change in [movedOnKeepingText, movedOnDroppingText] {
            let r = staleModelRig(change)
            let text = r.client.string
            r.commitComposition()
            expectEnded(r, text: text, "commit")
        }
    }

    T.test("fix stale: deactivate after the application dropped the marked text inserts nothing") {
        for change in [movedOnKeepingText, movedOnDroppingText] {
            let r = staleModelRig(change)
            let text = r.client.string
            r.deactivate()
            expectEnded(r, text: text, "deactivate")
            T.expect(r.session.has(.focusOut))
        }
    }

    T.test("fix stale: cancelComposition after the application dropped the marked text removes nothing") {
        for change in [movedOnKeepingText, movedOnDroppingText] {
            let r = staleModelRig(change)
            let text = r.client.string
            let cleared = r.client.clearCount
            r.cancelComposition()
            expectEnded(r, text: text, "cancel")
            T.expectEqual(r.client.clearCount, cleared, "clearMarkedText is not sent to a field with no marked text")
        }
    }

    T.test("fix stale: activate finds a composition the application no longer shows") {
        let r = staleModelRig(movedOnKeepingText)
        r.activate()
        T.expect(!r.adapter.isComposing)
        T.expect(!r.window.isVisible)
        T.expect(r.session.has(.clearComposition))
        T.expectEqual(r.client.string, "abcni")
        T.expect(r.client.insertedTexts.isEmpty)
    }

    T.test("fix stale: a candidate click, the page buttons and a refresh find it too") {
        let clicks: [(String, (Rig) -> Void)] = [
            ("click", { $0.window.userClicksCandidate(0) }),
            ("page", { $0.window.userClicksPageButton(.next) }),
            ("refresh", { $0.session.candidatesDidChange?() }),
        ]
        for (name, act) in clicks {
            let r = staleModelRig(movedOnKeepingText)
            act(r)
            expectEnded(r, text: "abcni", name)
            T.expect(r.session.keyDowns.count == 2,
                     "\(name): no key reached the engine after the letters")
        }
    }

    T.test("fix stale: a menu command that commits finds it too") {
        let r = staleModelRig(movedOnKeepingText)
        r.menu(.wubi)
        T.expect(!r.adapter.isComposing)
        T.expectEqual(r.client.string, "abcni")
        T.expect(r.client.insertedTexts.isEmpty)
        T.expect(!r.session.has(.commitComposition))
    }

    T.test("fix stale: another input source (commitComposition) with the text where it was commits as before") {
        // Nothing moved: the engine commits what its window highlights.
        let r = staleModelRig { _ in }
        r.commitComposition()
        T.expectEqual(r.session.count(of: .commitComposition), 1)
        T.expectEqual(r.client.string, "abcni")
        T.expect(!r.client.hasMarkedText)
        T.expect(!r.adapter.isComposing)
    }

    T.test("fix stale: marked text left behind is made ordinary text, and the next letters do not replace it") {
        // The user clicked elsewhere; the application kept "ni" marked.
        let r = staleModelRig { $0.userSelects(NSRange(location: 0, length: 0)) }
        T.expectEqual(r.client.markedString, "ni")
        r.key(KC.h)
        T.expect(r.session.has(.clearComposition))
        T.expect(!r.session.has(.commitComposition), "nothing is committed, so nothing is learned")
        T.expectEqual(r.client.insertedTexts, ["ni"], "the letters become ordinary text where they are")
        T.expectEqual(r.client.string, "abcnih", "the letters were not overwritten")
        T.expectEqual(r.client.markedString, "h", "a new composition")
        T.expect(r.adapter.isComposing)
    }

    T.test("fix stale: marked text left behind is settled by commitComposition and deactivate as well") {
        let r = staleModelRig { $0.userSelects(NSRange(location: 0, length: 0)) }
        r.commitComposition()
        T.expectEqual(r.client.string, "abcni")
        T.expectEqual(r.client.insertedTexts, ["ni"])
        T.expect(!r.session.has(.commitComposition))
        let d = staleModelRig { $0.userSelects(NSRange(location: 0, length: 0)) }
        d.deactivate()
        T.expectEqual(d.client.string, "abcni")
        T.expect(!d.session.has(.commitComposition))
        T.expect(!d.client.hasMarkedText)
    }

    T.test("fix stale: the text of the marked range changed with the same length") {
        let r = staleModelRig { $0.applicationReplacesMarkedContent(with: "xx") }
        T.expectEqual(r.client.markedRange(), NSRange(location: 3, length: 2))
        r.key(KC.h)
        T.expect(r.session.has(.clearComposition))
        T.expect(!r.session.has(.commitComposition))
        T.expectEqual(r.client.insertedTexts, ["xx"], "what the application put there stays as it is")
        T.expectEqual(r.client.string, "abcxxh")
        T.expectEqual(r.client.markedString, "h")
    }

    T.test("fix stale: the same text in the marked range is not stale, and the read-back is not a context read") {
        let r = staleModelRig { _ in }
        r.type("hao")
        T.expect(!r.session.has(.clearComposition))
        T.expectEqual(r.client.markedString, "nihao")
        T.expect(r.client.textRequests.isEmpty, "only the marked range was read: \(r.client.textRequests)")
    }

    T.test("fix stale: an application that cannot give the text back is never judged by it") {
        let r = Rig(model: true)
        r.client.setText("abc", caret: 3)
        r.client.textReadable = false
        r.type("ni")
        r.client.applicationReplacesMarkedContent(with: "xx")
        r.type("h")
        T.expect(!r.session.has(.clearComposition))
        T.expect(r.adapter.isComposing)
        T.expectEqual(r.client.markedString, "nih")
    }

    T.test("fix stale: an application that gave the text back wrong at the start is never judged by it") {
        // It reads back nothing at the first marked text (text(in:) fails then), and the
        // composition is judged by the ranges only, as before.
        let r = Rig(model: true)
        r.client.setText("abc", caret: 3)
        r.client.textReadable = false
        r.type("n")
        r.client.textReadable = true
        r.client.applicationReplacesMarkedContent(with: "x")
        r.type("i")
        T.expect(!r.session.has(.clearComposition))
        T.expectEqual(r.client.markedString, "ni")
    }

    T.test("fix stale: an application that stops giving the text back is no longer judged by it") {
        let r = Rig(model: true)
        r.client.setText("abc", caret: 3)
        r.type("n")
        r.client.textReadable = false
        r.type("i")  // the read-back after this marked text fails: the rule is off from here
        r.client.textReadable = true
        r.client.applicationReplacesMarkedContent(with: "xx")
        r.type("h")
        T.expect(!r.session.has(.clearComposition))
    }

    T.test("fix stale: a pinned selection and a hidden marked range still do not end the composition") {
        let pinned = Rig(model: true)
        pinned.client.setText("abc", caret: 3)
        pinned.client.pinnedSelection = NSRange(location: 0, length: 1)
        pinned.type("ni")
        pinned.commitComposition()
        T.expectEqual(pinned.session.count(of: .commitComposition), 1, "committed as before")
        T.expectEqual(pinned.client.string, "abcni")
        let hidden = Rig(model: true)
        hidden.client.setText("abc", caret: 3)
        hidden.client.marksAreInvisible = true
        hidden.type("ni")
        hidden.commitComposition()
        T.expectEqual(hidden.session.count(of: .commitComposition), 1, "committed as before")
    }

    // MARK: A dictionary reload under an open composition

    T.test("fix reload: the engine keeps the composition, a key before the notice loses nothing") {
        let r = Rig(model: true)
        r.client.setText("abc", caret: 3)
        r.type("ni")
        r.session.model?.reload(keepComposition: true)
        r.type("h")  // typed before the shell hears of the reload
        T.expectEqual(r.client.markedString, "nih")
        T.expectEqual(r.client.string, "abcnih")
        T.expect(!r.session.has(.clearComposition))
    }

    T.test("fix reload: the notice of a kept composition shows the new page and keeps the marked text") {
        let r = Rig(model: true)
        r.client.setText("abc", caret: 3)
        r.type("ni")
        r.session.model?.reload(keepComposition: true)
        r.session.candidatesDidChange?()
        T.expect(r.adapter.isComposing)
        T.expectEqual(r.client.markedString, "ni")
        T.expect(r.window.isVisible)
        // A click on the page shown after the notice is accepted: the adapter uses its revision.
        r.window.userClicksCandidate(0)
        T.expect(!r.adapter.isComposing)
        T.expectEqual(r.client.insertedTexts.count, 1)
    }

    T.test("fix reload: a composition the engine could not keep is ended by the notice, as before") {
        let r = Rig(model: true)
        r.client.setText("abc", caret: 3)
        r.type("ni")
        r.session.model?.reload(keepComposition: false)
        r.session.candidatesDidChange?()
        T.expect(!r.adapter.isComposing)
        T.expectEqual(r.client.string, "abc", "the marked letters are removed, not left behind")
        T.expect(!r.window.isVisible)
        T.expect(r.client.insertedTexts.isEmpty)
    }

    // MARK: The highlight and the page across a kept reload

    /// "ni" typed through the model, the highlight moved twice and a page turned: what the window
    /// shows before the reload.
    func reloadRigMovedOn() -> (Rig, shown: String, page: Int, highlighted: Int) {
        let r = Rig(model: true)
        r.client.setText("abc", caret: 3)
        r.type("ni")
        r.key(KC.pageDown)
        r.key(KC.down)
        r.key(KC.down)
        let content = r.window.lastContent!
        return (r, content.page.items[content.page.highlighted].text, content.pageCurrent,
                content.page.highlighted)
    }

    T.test("fix reload: a key before the notice acts on the highlighted candidate and page that are shown") {
        let (r, shown, page, highlighted) = reloadRigMovedOn()
        T.expectEqual(page, 2)
        T.expectEqual(highlighted, 2)
        r.session.model?.reload(keepComposition: true)
        r.key(KC.space)  // before the shell hears of the reload
        T.expectEqual(r.client.insertedTexts, [shown], "Space commits the word the window showed")
        T.expect(!r.adapter.isComposing)
    }

    T.test("fix reload: the notice of a kept composition shows the same page and highlight") {
        let (r, _, page, highlighted) = reloadRigMovedOn()
        r.session.model?.reload(keepComposition: true)
        r.session.candidatesDidChange?()
        T.expect(r.adapter.isComposing)
        T.expectEqual(r.window.lastContent?.pageCurrent, page)
        T.expectEqual(r.window.lastContent?.page.highlighted, highlighted)
        T.expectEqual(r.client.markedString, "ni", "the marked text is the same")
        // A digit after the notice picks from the page shown.
        let third = r.window.lastContent!.page.items[2].text
        r.key(KC.digit3)
        T.expectEqual(r.client.insertedTexts, [third])
    }

    T.test("fix reload: a composition the engine dropped starts again at the first page") {
        let (r, _, _, _) = reloadRigMovedOn()
        r.session.model?.reload(keepComposition: false)
        r.session.candidatesDidChange?()
        T.expect(!r.adapter.isComposing)
        T.expectEqual(r.client.string, "abc")
        r.type("ni")
        T.expectEqual(r.window.lastContent?.pageCurrent, 1)
        T.expectEqual(r.window.lastContent?.page.highlighted, 0)
    }

    // MARK: What the adapter reads from the client, and what it puts back

    /// "ni" is marked after "abc" and the user clicked elsewhere (the application kept "ni"
    /// marked): the composition is stale and the marked range is still ours, with the same length.
    func staleWithLettersLeft(_ prepare: (FakeTextClient) -> Void = { _ in }) -> Rig {
        let r = Rig(model: true)
        r.client.setText("abc", caret: 3)
        prepare(r.client)
        r.type("ni")
        r.client.userSelects(NSRange(location: 0, length: 0))
        return r
    }

    T.test("fix stale text: a client whose text(in:) says something else than what was marked is not trusted") {
        // From the start: it never gives the marked text back, so no text rule applies to it, and
        // what it answers never reaches the document.
        for end in ["commit", "deactivate", "key"] {
            let r = staleWithLettersLeft { $0.textAnswer = { _, _ in "ZZ" } }
            switch end {
            case "commit": r.commitComposition()
            case "deactivate": r.deactivate()
            default: r.key(KC.h)
            }
            T.expect(r.session.has(.clearComposition), end)
            T.expect(!r.client.insertedTexts.contains("ZZ"), "\(end): \(r.client.insertedTexts)")
            T.expect(r.client.insertedTexts.first == "ni", "\(end): the letters this adapter marked are settled")
            T.expect(!r.client.string.contains("ZZ"), end)
        }
        let r = staleWithLettersLeft { $0.textAnswer = { _, _ in "ZZ" } }
        r.cancelComposition()
        T.expectEqual(r.client.insertedTexts, [], "cancel: nothing is inserted")
        T.expectEqual(r.client.string, "abc", "cancel: the letters go")
        T.expect(!r.client.hasMarkedText)
        // It does not judge a composition by the text either: the same text answer with the
        // selection left alone is not stale.
        let calm = Rig(model: true)
        calm.client.setText("abc", caret: 3)
        calm.client.textAnswer = { _, _ in "ZZ" }
        calm.type("nih")
        T.expect(calm.adapter.isComposing)
        T.expect(!calm.session.has(.clearComposition))
    }

    T.test("fix stale text: cancelComposition of a stale composition removes the letters, it does not insert them") {
        let r = staleWithLettersLeft()
        r.cancelComposition()
        T.expect(r.session.has(.clearComposition))
        T.expect(!r.session.has(.commitComposition))
        T.expectEqual(r.client.insertedTexts, [])
        T.expectEqual(r.client.string, "abc")
        T.expect(!r.client.hasMarkedText)
        T.expect(!r.adapter.isComposing)
        T.expect(!r.window.isVisible)
    }

    T.test("fix stale text: text the application rewrote itself stays, on commit, deactivate and cancel alike") {
        for end in ["commit", "deactivate", "cancel"] {
            let r = Rig(model: true)
            r.client.setText("abc", caret: 3)
            r.type("ni")
            r.client.applicationReplacesMarkedContent(with: "xx")
            switch end {
            case "commit": r.commitComposition()
            case "deactivate": r.deactivate()
            default: r.cancelComposition()
            }
            T.expect(r.session.has(.clearComposition), end)
            T.expect(!r.session.has(.commitComposition), end)
            T.expectEqual(r.client.insertedTexts, ["xx"], end)
            T.expectEqual(r.client.string, "abcxx", end)
            T.expect(!r.client.hasMarkedText, end)
            T.expect(!r.adapter.isComposing, end)
        }
    }

    T.test("fix stale text: a client that was truthful and then answers something else is judged once, then trusted no more") {
        let r = Rig(model: true)
        r.client.setText("abc", caret: 3)
        r.type("ni")
        // The application reports marked text as before but its text(in:) now says "ZZ".
        r.client.textAnswer = { _, _ in "ZZ" }
        r.key(KC.h)
        T.expect(r.session.has(.clearComposition), "judged stale by the text rule")
        T.expect(!r.session.has(.commitComposition))
        // What it gave stays where it is (its own text, over its own range), and nothing of it
        // is learned.
        T.expectEqual(r.client.insertedTexts, ["ZZ"])
        // The rule is off for the new composition: it must give the marked text back again.
        T.expect(r.adapter.isComposing)
        let clears = r.session.count(of: .clearComposition)
        r.key(KC.h)
        T.expectEqual(r.session.count(of: .clearComposition), clears, "no longer judged by what it says")
    }

    /// Terminals and secure input: the adapter asks the client for no text at all, the marked
    /// range's read-back included (`totalTextReads`; `textRequests` alone does not see that one).
    T.test("fix stale text: a terminal is never read, at any entry point") {
        for bundle in ["com.apple.Terminal", "com.googlecode.iterm2"] {
            let r = Rig(model: true)
            r.client.bundleIdentifier = bundle
            r.client.setText("abc", caret: 3)
            r.type("ni")
            r.key(KC.h)
            T.expectEqual(r.client.totalTextReads, 0, "\(bundle): typing")
            // The application rewrote the marked text: no text rule, so nothing notices it.
            r.client.applicationReplacesMarkedContent(with: "xxx")
            r.key(KC.a)
            T.expect(!r.session.has(.clearComposition), bundle)
            T.expectEqual(r.client.totalTextReads, 0, "\(bundle): a rewritten marked text")
            // Stale by the ranges: the ways out are still there, and read nothing either.
            let acts: [(Rig) -> Void] = [
                { $0.commitComposition() }, { $0.cancelComposition() }, { $0.deactivate() },
                { $0.activate() }, { $0.key(KC.b) }, { $0.window.userClicksCandidate(0) },
            ]
            for act in acts {
                let t = staleWithLettersLeft { $0.bundleIdentifier = bundle }
                act(t)
                T.expectEqual(t.client.totalTextReads, 0, "\(bundle): a stale composition")
                T.expect(t.session.has(.clearComposition), bundle)
            }
        }
    }

    T.test("fix stale text: a client that calls back from insertText finds no composition open") {
        // The adapter lets go of the composition before it calls the client: what an application
        // does in reaction to the text it was given (the system asking to commit, a key) meets an
        // adapter with nothing open, and the letters are settled once.
        for end in ["commit", "deactivate", "key", "cancel"] {
            let r = staleWithLettersLeft()
            var seenComposing: [Bool] = []
            r.client.onInsertText = { [unowned r] _ in
                seenComposing.append(r.adapter.isComposing)
                r.commitComposition()
            }
            switch end {
            case "commit": r.commitComposition()
            case "deactivate": r.deactivate()
            case "key": r.key(KC.h)
            default: r.cancelComposition()
            }
            if end == "cancel" {
                // The application asked for the letters to go: they are removed, nothing is
                // inserted, so nothing calls back.
                T.expectEqual(r.client.insertedTexts, [], end)
                T.expectEqual(seenComposing, [], end)
                continue
            }
            T.expectEqual(r.client.insertedTexts.first, "ni", "\(end): the letters are settled")
            T.expectEqual(r.client.insertedTexts.count, 1, "\(end): once, not again from the callback")
            T.expectEqual(seenComposing, [false], "\(end): the adapter had let go before the call")
            T.expectEqual(r.session.count(of: .clearComposition), 1, end)
            T.expect(!r.session.has(.commitComposition), "\(end): nothing was committed by the engine")
            T.expect(r.client.string.hasPrefix("abcni"), "\(end): \(r.client.string)")
        }
    }

    T.test("fix stale text: a stale composition that shows the placeholder removes it, it does not insert it") {
        // The engine's preedit is empty (the placeholder, one full-width space, is what is
        // marked), the application kept it marked and the user clicked elsewhere.
        for end in ["commit", "deactivate", "key", "cancel", "click"] {
            let r = Rig(text: "abc")
            r.answerKeyDowns([Out.composing("", candidates: ["吗"])])
            r.key(KC.a)
            T.expectEqual(r.client.markedString, MarkedText.placeholder, end)
            r.client.userSelects(NSRange(location: 0, length: 0))
            let cleared = r.client.clearCount
            switch end {
            case "commit": r.commitComposition()
            case "deactivate": r.deactivate()
            case "key": r.key(KC.h)
            case "cancel": r.cancelComposition()
            default: r.window.userClicksCandidate(0)
            }
            T.expect(r.session.has(.clearComposition), end)
            T.expect(!r.client.insertedTexts.contains(MarkedText.placeholder), "\(end): \(r.client.insertedTexts)")
            T.expectEqual(r.client.clearCount, cleared + 1, "\(end): the marked placeholder is removed")
            T.expectEqual(r.client.string, "abc", end)
            T.expect(!r.client.hasMarkedText, end)
            T.expect(!r.adapter.isComposing, end)
        }
    }

    T.test("fix stale text: secure input is never read, and a stale composition's letters are removed, not inserted") {
        let acts: [(String, (Rig) -> Void)] = [
            ("commit", { $0.commitComposition() }), ("cancel", { $0.cancelComposition() }),
            ("deactivate", { $0.deactivate() }), ("key", { $0.key(KC.h) }),
            ("click", { $0.window.userClicksCandidate(0) }),
            ("page", { $0.window.userClicksPageButton(.next) }),
            ("refresh", { $0.session.candidatesDidChange?() }),
            ("menu", { $0.menu(.wubi) }), ("modifier", { $0.flagsChanged(KC.shift, Flags.shiftDown) }),
        ]
        for (name, act) in acts {
            let r = staleWithLettersLeft()
            let before = r.client.totalTextReads
            r.client.isSecureInputActive = true
            act(r)
            T.expectEqual(r.client.totalTextReads, before, "\(name): no text read in secure input")
            T.expect(!r.client.insertedTexts.contains("ni"), "\(name): the letters are not inserted: \(r.client.insertedTexts)")
        }
        // A composition that is stale when the secure input is on: the letters go.
        let r = staleWithLettersLeft()
        r.client.isSecureInputActive = true
        r.commitComposition()
        T.expectEqual(r.client.string, "abc")
        T.expectEqual(r.client.insertedTexts, [])
        T.expect(!r.adapter.isComposing)
    }
}
