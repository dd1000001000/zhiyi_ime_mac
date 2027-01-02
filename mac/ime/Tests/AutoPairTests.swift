// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the adapter reads around the caret and what it does with the engine's caret moves: auto
// pair (issue #63; Windows tsf/src/text_service_key.cpp types_symbol and read_caret_neighbors,
// caret_edit.cpp shift_caret and delete_pair_around_caret) and the character before the caret
// for a space before an English word (Windows caret_before_for_spacing). The engine's own rules
// (which symbols pair, when a space goes in) are not the adapter's and are not tested here.

import Foundation

@MainActor
func registerAutoPairTests() {
    typealias T = TestKit

    /// kVK_ANSI_Comma, kVK_ANSI_LeftBracket.
    let comma: UInt16 = 43
    let leftBracket: UInt16 = 33

    func pairRig(text: String = "ab", caret: Int? = nil) -> Rig {
        let r = Rig(text: text)
        r.world.settings.autoPairWanted = true
        if let caret { r.client.setText(text, caret: caret) }
        r.activate()
        return r
    }

    func lastDown(_ r: Rig) -> EngineKey? { r.session.realKeys.last { !$0.isKeyUp } }

    func unit(_ character: Character) -> UInt32 { UInt32(String(character).utf16.first!) }

    // MARK: Reading both neighbours

    T.test("auto pair: a symbol key sends the units on both sides of the caret, its key up none") {
        let r = pairRig(text: "abcd", caret: 2)
        r.key(comma)
        T.expectEqual(lastDown(r)?.caret, CaretText(readable: true, before: unit("b"), after: unit("c")))
        let up = r.session.realKeys.first { $0.isKeyUp }
        T.expectEqual(up?.caret, CaretText(), "the key up sent first carries nothing")
        T.expectEqual(r.client.caretMoves, [], "the user's text is not used to try the caret")
        T.expectEqual(r.client.selection, NSRange(location: 2, length: 0))
        T.expectEqual(r.client.string, "abcd")
    }

    T.test("auto pair: the start and the end of the text are 0") {
        let atEnd = pairRig(text: "ab")
        atEnd.key(comma)
        T.expectEqual(lastDown(atEnd)?.caret, CaretText(readable: true, before: unit("b"), after: 0))
        let atStart = pairRig(text: "ab", caret: 0)
        atStart.key(comma)
        T.expectEqual(lastDown(atStart)?.caret, CaretText(readable: true, before: 0, after: unit("a")))
    }

    T.test("auto pair: in a web page, which tells the length 0, the closing one there is seen") {
        for (text, caret, after) in [("（x）", 2, "）"), ("（x）yz", 2, "）"), ("（x）", 0, "（")] as [(String, Int, Character)] {
            let r = pairRig(text: text, caret: caret)
            r.client.pinnedLength = 0
            r.key(comma)
            T.expectEqual(lastDown(r)?.caret.after, unit(after), "\(text) \(caret)")
            T.expectEqual(lastDown(r)?.caret.readable, true, "\(text) \(caret)")
        }
        for text in ["", "ab"] {
            let r = pairRig(text: text)
            r.client.pinnedLength = 0
            r.key(comma)
            T.expectEqual(lastDown(r)?.caret, CaretText(readable: true, before: text.isEmpty ? 0 : unit("b"), after: 0), text)
        }
        let r = pairRig(text: "abcd", caret: 2)
        r.client.pinnedLength = 0
        T.expectEqual(ContextReader.readAfter(from: r.client, maximum: 1), "c")
    }

    T.test("auto pair: the first pair's own move is the try") {
        for movable in [true, false] {
            let r = pairRig(text: "")
            r.client.caretMovable = movable
            var pair = Out.commit("（）")
            pair.caretShift = -1
            r.answerKeyDowns([pair])
            r.key(KC.digit9, Flags.shiftDown)
            T.expectEqual(lastDown(r)?.caret, CaretText(readable: true, before: 0, after: 0), "\(movable)")
            T.expectEqual(r.client.caretMoves, [1], "\(movable)")
            T.expectEqual(r.client.string, movable ? "（）" : "（", "the closing one is taken back (\(movable))")
            T.expectEqual(r.client.selection, NSRange(location: 1, length: 0))
            T.expectEqual(r.registry.caretMoves["com.apple.TextEdit"], movable)
            r.key(comma)
            T.expectEqual(lastDown(r)?.caret.readable, movable, "known now (\(movable))")
        }
    }

    T.test("auto pair: where the caret does not move, quotes stay as typed") {
        let r = pairRig(text: "")
        r.client.caretMovable = false
        var pair = Out.commit("“”")
        pair.caretShift = -1
        r.answerKeyDowns([pair])
        r.key(KC.digit9, Flags.shiftDown)
        T.expectEqual(r.client.string, "“”")
        T.expectEqual(r.client.selection, NSRange(location: 2, length: 0))
    }

    T.test("auto pair: in an empty box an application whose selection lags behind the pair is not asked again") {
        // Chromium-like: the selection is told late, so after the pair it still says (0,0).
        let r = pairRig(text: "")
        r.client.pinnedSelection = NSRange(location: 0, length: 0)
        var pair = Out.commit("（）")
        pair.caretShift = -1
        r.answerKeyDowns([pair])
        r.key(KC.digit9, Flags.shiftDown)
        T.expectEqual(lastDown(r)?.caret, CaretText(readable: true, before: 0, after: 0))
        T.expectEqual(r.client.caretMoves, [], "the caret is not moved from where it is not")
        T.expectEqual(r.registry.caretMoves["com.apple.TextEdit"], false, "the try counts as failed")
        r.key(comma)
        T.expectEqual(lastDown(r)?.caret, CaretText(), "not paired again in this application")
    }

    T.test("auto pair: what the first pair showed holds for the application, not for the input box") {
        for movable in [true, false] {
            let world = World()
            world.settings.autoPairWanted = true
            let first = Rig(world: world, label: "A", text: "ab")
            first.client.caretMovable = movable
            first.activate()
            var pair = Out.commit("（）")
            pair.caretShift = -1
            first.answerKeyDowns([pair])
            first.key(KC.digit9, Flags.shiftDown)
            T.expectEqual(first.client.string, movable ? "ab（）" : "ab（")
            T.expectEqual(first.client.caretMoves, [3])
            let second = Rig(world: world, label: "B", text: "xy")
            second.activate()
            second.key(comma)
            T.expectEqual(second.client.caretMoves, [])
            T.expectEqual(lastDown(second)?.caret.readable, movable, "\(movable)")
        }
    }

    T.test("auto pair: a closing symbol the caret cannot step over is typed") {
        let r = pairRig(text: "a）b", caret: 1)
        r.client.caretMovable = false
        var over = Out.commit("")
        over.caretShift = 1
        r.answerKeyDowns([over])
        r.key(KC.digit0, Flags.shiftDown)
        T.expectEqual(r.client.string, "a））b")
        T.expectEqual(r.client.selection, NSRange(location: 2, length: 0))
    }

    T.test("auto pair: Shift with a digit and the punctuation keys read; letters, Control and Option do not") {
        let r = pairRig(text: "ab")
        r.key(KC.digit9, Flags.shiftDown)
        T.expect(lastDown(r)?.caret.readable == true, "Shift+9")
        r.key(leftBracket)
        T.expect(lastDown(r)?.caret.readable == true, "[")
        for (code, flags) in [(KC.digit9, ModifierFlags()), (KC.a, ModifierFlags()),
                              (comma, Flags.controlDown), (comma, Flags.optionDown)] {
            r.key(code, flags)
            T.expectEqual(lastDown(r)?.caret, CaretText(), "\(code) \(flags.rawValue)")
        }
        T.expect(InputAdapter.typesSymbol(virtualKey: VK.oem102, modifiers: []))
        T.expect(!InputAdapter.typesSymbol(virtualKey: 0x6E, modifiers: []), "the keypad's decimal key")
    }

    T.test("auto pair: off in the settings, nothing is read or moved") {
        let r = Rig(text: "ab")
        r.activate()
        r.key(comma)
        T.expectEqual(lastDown(r)?.caret, CaretText())
        T.expectEqual(r.client.caretMoves, [])
        T.expectEqual(r.client.textRequests, [])
    }

    T.test("auto pair: nothing is read with text selected, in a terminal, or when the application does not tell") {
        let selected = pairRig(text: "abcd")
        selected.key(comma)  // the caret is known to move
        selected.client.userSelects(NSRange(location: 1, length: 2))
        selected.key(comma)
        T.expectEqual(lastDown(selected)?.caret, CaretText(), "a selection")

        let terminal = pairRig(text: "ab")
        terminal.client.bundleIdentifier = "com.apple.Terminal"
        terminal.key(comma)
        T.expectEqual(lastDown(terminal)?.caret, CaretText(), "a terminal")
        T.expectEqual(terminal.client.caretMoves, [])
        T.expectEqual(terminal.client.totalTextReads, 0)

        let silent = pairRig(text: "ab")
        silent.key(comma)
        silent.client.textReadable = false
        silent.key(comma)
        T.expectEqual(lastDown(silent)?.caret, CaretText(), "no text")
    }

    T.test("auto pair: while composing, the units on both sides of the marked text") {
        let r = pairRig(text: "abcd", caret: 2)
        r.answerKeyDowns([Out.composing("ni", candidates: ["你"])])
        r.key(KC.n)
        r.key(comma)
        T.expectEqual(lastDown(r)?.caret, CaretText(readable: true, before: unit("b"), after: unit("c")))
    }

    T.test("auto pair: composing in an application known not to move the caret reads nothing") {
        let r = pairRig(text: "abcd", caret: 2)
        r.registry.caretMoves["com.apple.TextEdit"] = false
        r.answerKeyDowns([Out.composing("ni", candidates: ["你"])])
        r.key(KC.n)
        r.key(comma)
        T.expectEqual(lastDown(r)?.caret, CaretText())
        T.expectEqual(r.client.caretMoves, [])
    }

    T.test("auto pair: the second half of a character pair before the caret, an object as 0") {
        let r = pairRig(text: "a😀", caret: 3)
        r.client.setText("a\u{FFFC}b", caret: 2)
        r.key(comma)
        T.expectEqual(lastDown(r)?.caret, CaretText(readable: true, before: 0, after: unit("b")))
        r.client.setText("a😀", caret: 3)
        r.key(comma)
        T.expectEqual(lastDown(r)?.caret.before, 0xDE00, "the low surrogate of 😀")
    }

    // MARK: The engine's caret moves

    T.test("auto pair: a pair committed with a shift of -1 puts the caret between its halves") {
        let r = pairRig(text: "ab")
        var pair = Out.commit("《》")
        pair.caretShift = -1
        r.answerKeyDowns([pair])
        T.expect(r.key(comma))
        T.expectEqual(r.client.string, "ab《》")
        T.expectEqual(r.client.selection, NSRange(location: 3, length: 0))
    }

    T.test("auto pair: with no commit a shift of 1 steps over the closing symbol") {
        let r = pairRig(text: "a》", caret: 1)
        var skip = Out.idle(eaten: true, result: .accepted)
        skip.caretShift = 1
        r.answerKeyDowns([skip])
        T.expect(r.key(comma, Flags.shiftDown))
        T.expectEqual(r.client.string, "a》")
        T.expectEqual(r.client.selection, NSRange(location: 2, length: 0))
    }

    T.test("auto pair: a shift the Windows text service would not take is ignored") {
        let r = pairRig(text: "ab")
        var wrong = Out.commit("《》")
        wrong.caretShift = -3
        var two = Out.idle(eaten: true)
        two.caretShift = 2
        r.answerKeyDowns([wrong, two])
        r.key(comma)
        r.key(comma)
        T.expectEqual(r.client.selection, NSRange(location: 4, length: 0))
        T.expectEqual(r.client.caretMoves, [])
    }

    T.test("auto pair: a move that fails takes the closing one back, and the application is read no more") {
        let r = pairRig(text: "ab")
        r.registry.caretMoves["com.apple.TextEdit"] = true
        r.client.caretMovable = false
        var pair = Out.commit("《》")
        pair.caretShift = -1
        r.answerKeyDowns([pair])
        r.key(comma)
        T.expectEqual(r.client.string, "ab《")
        T.expectEqual(r.client.selection, NSRange(location: 3, length: 0))
        T.expectEqual(r.registry.caretMoves["com.apple.TextEdit"], false)
        r.key(comma)
        T.expectEqual(lastDown(r)?.caret, CaretText())
    }

    // MARK: Backspace right after a pair

    func typedPair() -> Rig {
        let r = pairRig(text: "ab")
        var pair = Out.commit("（）")
        pair.caretShift = -1
        r.answerKeyDowns([pair])
        r.key(KC.digit9, Flags.shiftDown)
        r.session.forgetCalls()
        return r
    }

    T.test("auto pair: Backspace right after a pair deletes both halves, without the engine") {
        let r = typedPair()
        T.expect(r.key(KC.delete))
        T.expectEqual(r.client.string, "ab")
        T.expectEqual(r.client.selection, NSRange(location: 2, length: 0))
        T.expectEqual(r.session.realKeys, [], "the engine is not asked")
        // Once: the next Backspace is an ordinary key.
        r.key(KC.delete)
        T.expectEqual(r.session.keyDowns.count, 1)
    }

    T.test("auto pair: the release of the Shift that typed the pair keeps it") {
        let r = pairRig(text: "ab")
        var pair = Out.commit("（）")
        pair.caretShift = -1
        r.answerKeyDowns([Out.idle(), pair])  // the Shift down, then the key
        r.flagsChanged(KC.shift, Flags.shiftDown)
        r.key(KC.digit9, Flags.shiftDown)
        r.flagsChanged(KC.shift, [])
        T.expect(r.key(KC.delete))
        T.expectEqual(r.client.string, "ab")
    }

    T.test("auto pair: any key or modifier in between, or another place, keeps the closing half") {
        let other = typedPair()
        other.key(KC.left)
        other.client.userSelects(NSRange(location: 3, length: 0))
        other.key(KC.delete)
        T.expectEqual(other.client.string, "ab（）", "a key in between: the engine has the Backspace")

        let modifier = typedPair()
        modifier.flagsChanged(KC.shift, Flags.shiftDown)
        modifier.flagsChanged(KC.shift, [])
        modifier.key(KC.delete)
        T.expectEqual(modifier.client.string, "ab（）", "a modifier in between")

        let moved = typedPair()
        moved.client.userSelects(NSRange(location: 4, length: 0))
        moved.key(KC.delete)
        T.expectEqual(moved.client.string, "ab（）", "the caret is no longer between")

        let control = typedPair()
        control.key(KC.delete, Flags.controlDown)
        T.expectEqual(control.client.string, "ab（）", "Control+Backspace")
    }

    // MARK: The character before the caret (a space before an English word)

    func spaceRig(text: String = "use") -> Rig {
        let r = Rig(text: text)
        r.world.settings.caretBeforeWanted = true
        r.activate()
        return r
    }

    T.test("auto space: the letter that starts a composition sends the character before the caret") {
        let r = spaceRig()
        r.answerKeyDowns([Out.composing("p", candidates: ["p"])])
        r.key(KC.p)
        T.expectEqual(lastDown(r)?.caret, CaretText(beforeOnly: true, before: unit("e")))
        T.expectEqual(r.session.realKeys.first { $0.isKeyUp }?.caret, CaretText(), "not on the key up")
        r.key(KC.y)
        T.expectEqual(lastDown(r)?.caret, CaretText(), "only the first letter")
        T.expectEqual(r.client.caretMoves, [], "nothing is moved for it")
    }

    T.test("auto space: from the text read for the model, without a second read") {
        let r = spaceRig(text: "abc")
        r.world.settings.contextReadUnits = ContextReader.maximumUnits
        r.key(KC.w)
        T.expectEqual(lastDown(r)?.caret, CaretText(beforeOnly: true, before: unit("c")))
        T.expectEqual(r.client.textRequests.count, 1, "the context read only")
    }

    T.test("auto space: with no units to read for the model, read alone") {
        let r = spaceRig(text: "abc")
        r.world.settings.contextReadUnits = 0
        r.key(KC.w)
        T.expectEqual(lastDown(r)?.caret, CaretText(beforeOnly: true, before: unit("c")))
    }

    T.test("auto space: the start of the field is 0, a character pair is joined, an object is 0") {
        let start = spaceRig(text: "")
        start.key(KC.w)
        T.expectEqual(lastDown(start)?.caret, CaretText(beforeOnly: true, before: 0))
        let emoji = spaceRig(text: "a😀")
        emoji.key(KC.w)
        T.expectEqual(lastDown(emoji)?.caret, CaretText(beforeOnly: true, before: 0x1F600))
        let object = spaceRig(text: "a\u{FFFC}")
        object.key(KC.w)
        T.expectEqual(lastDown(object)?.caret, CaretText(beforeOnly: true, before: 0))
    }

    T.test("auto space: with text selected, the character before the selection") {
        let r = spaceRig(text: "use it")
        r.client.userSelects(NSRange(location: 4, length: 2))
        r.key(KC.w)
        T.expectEqual(lastDown(r)?.caret, CaretText(beforeOnly: true, before: unit(" ")))
    }

    T.test("auto space: nothing in English mode, with Control, off, in a terminal or unreadable") {
        let english = spaceRig()
        english.initialStatus.chineseMode = false
        english.session.imeStatus.chineseMode = false
        english.session.forgetCalls()
        _ = english.adapter.menuStatus()
        english.key(KC.w)
        T.expectEqual(lastDown(english)?.caret, CaretText(), "English mode")

        let control = spaceRig()
        control.key(KC.w, Flags.controlDown)
        T.expectEqual(lastDown(control)?.caret, CaretText(), "Control")

        let off = Rig(text: "use")
        off.activate()
        off.key(KC.w)
        T.expectEqual(lastDown(off)?.caret, CaretText(), "off")

        let terminal = spaceRig()
        terminal.client.bundleIdentifier = "com.apple.Terminal"
        terminal.key(KC.w)
        T.expectEqual(lastDown(terminal)?.caret, CaretText(), "a terminal")
        T.expectEqual(terminal.client.totalTextReads, 0)

        let unreadable = spaceRig()
        unreadable.client.textReadable = false
        unreadable.key(KC.w)
        T.expectEqual(lastDown(unreadable)?.caret, CaretText(), "the application gives no text")
    }
}
