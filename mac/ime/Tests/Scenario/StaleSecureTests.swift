// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The stale composition check (README "Composition model" 5) and secure input (README "Secure input").

import CoreGraphics
import Foundation

@MainActor
func registerStaleTests() {
    typealias T = TestKit

    /// A rig with the composition "ni" open in a field holding "abc" (marked range (3, 2)).
    func composingRig(report: FakeTextClient.CaretReport = .insideMarked) -> ScenarioRig {
        let rig = ScenarioRig(text: "abc", caret: 3)
        rig.client.caretReport = report
        rig.startComposition("ni")
        return rig
    }

    /// `composingRig` with the client set up before the composition starts.
    func composingRigWith(_ prepare: (FakeTextClient) -> Void) -> ScenarioRig {
        let rig = ScenarioRig(text: "abc", caret: 3)
        prepare(rig.client)
        rig.startComposition("ni")
        return rig
    }

    T.test("stale: the application dropped the marked text: nothing is committed, the key goes on as typed") {
        let rig = composingRig()
        T.expectEqual(rig.client.markedRange(), NSRange(location: 3, length: 2))
        rig.client.appDropsMarkedText()
        let mark = rig.trace.count
        rig.session.keyScript = [Reply.composing("a", candidates: ["啊"])]
        T.expect(rig.key(KC.a))
        let events = rig.trace.since(mark)
        let clear = events.firstIndex { EventTrace.isCall($0, .clear) }
        let firstKey = events.firstIndex { EventTrace.isKey($0) }
        T.expect(clear != nil, "clearComposition: \(events)")
        if let clear, let firstKey { T.expect(clear < firstKey, "before any key of this press") }
        T.expect(!events.contains { EventTrace.isCall($0, .commit) }, "no commit: the application already ended it")
        T.expect(!events.contains { EventTrace.isInsert($0) })
        let hide = events.firstIndex { EventTrace.isWindowHide($0) }
        T.expect(hide != nil, "the window is hidden")
        let down = rig.trace.keys(since: mark).last
        T.expectEqual(down?.wasComposing, false, "the key is handled as with no composition")
        T.expectEqual(down?.candidateWindowVisible, false)
    }

    T.test("stale: the caret moved out of the marked text") {
        for target in [0, 1, 2, 6, 40] {
            let rig = composingRig()
            rig.client.moveSelection(to: target)
            let mark = rig.trace.count
            rig.session.keyScript = [Reply.closed(eaten: false)]
            rig.key(KC.a)
            T.expect(rig.trace.calls(since: mark).contains(.clear), "caret at \(target)")
            T.expect(!rig.trace.calls(since: mark).contains(.commit), "caret at \(target)")
            T.expect(!rig.adapter.isComposing, "caret at \(target)")
        }
    }

    T.test("stale: a selection that reaches out of the marked text") {
        let rig = composingRig()
        rig.client.moveSelection(to: 4, length: 5)
        let mark = rig.trace.count
        rig.key(KC.a)
        T.expect(rig.trace.calls(since: mark).contains(.clear))
    }

    T.test("stale: the length of the marked range differs from what was set") {
        let rig = composingRig()
        rig.client.appChangesMarkedRange(to: NSRange(location: 3, length: 5))
        let mark = rig.trace.count
        rig.key(KC.a)
        T.expect(rig.trace.calls(since: mark).contains(.clear))
        let rig2 = composingRig()
        rig2.client.appChangesMarkedRange(to: NSRange(location: 3, length: 1))
        let mark2 = rig2.trace.count
        rig2.key(KC.a)
        T.expect(rig2.trace.calls(since: mark2).contains(.clear))
    }

    T.test("stale: a caret inside or at the end of the marked text is not stale, whichever the application reports") {
        for report in [FakeTextClient.CaretReport.insideMarked, .atEndOfMarked] {
            let rig = composingRig(report: report)
            for position in [3, 4, 5] {
                // The closed interval [markedLocation, markedLocation + length].
                rig.client.moveSelection(to: position)
                let mark = rig.trace.count
                rig.type(KC.h, answer: Reply.composing("nih", candidates: ["你好"]))
                T.expect(!rig.trace.calls(since: mark).contains(.clear), "\(report), caret at \(position)")
                T.expect(!rig.trace.calls(since: mark).contains(.commit), "\(report), caret at \(position)")
                rig.client.moveSelection(to: 3)
                // Back to the length of "ni" for the next round.
                rig.session.keyScript = [Reply.composing("ni", candidates: ["你"])]
                rig.key(KC.delete)
            }
            T.expect(rig.adapter.isComposing, "\(report)")
        }
    }

    T.test("stale: typing two keys under either caret report is not stale") {
        for report in [FakeTextClient.CaretReport.insideMarked, .atEndOfMarked] {
            let rig = composingRig(report: report)
            var mark = rig.trace.count
            rig.type(KC.h, answer: Reply.composing("nih", candidates: ["你好"]))
            rig.type(KC.a, answer: Reply.composing("niha", candidates: ["你好啊"]))
            rig.type(KC.o, answer: Reply.composing("nihao", candidates: ["你好"]))
            T.expect(!rig.trace.calls(since: mark).contains(.clear), "\(report)")
            T.expectEqual(rig.client.markedString, "nihao")
            mark = rig.trace.count
        }
    }

    T.test("stale: the application that does not tell its marked range gives no conclusion") {
        let rig = composingRig()
        rig.client.tellsMarkedRange = false
        rig.client.moveSelection(to: 0)
        let mark = rig.trace.count
        rig.type(KC.h, answer: Reply.composing("nih", candidates: ["你好"]))
        T.expect(!rig.trace.calls(since: mark).contains(.clear))
        T.expect(rig.adapter.isComposing)
        T.expectEqual(rig.trace.keys(since: mark).last?.wasComposing, true)
    }

    T.test("stale: the application that does not tell its selection gives no conclusion about it") {
        let rig = composingRig()
        rig.client.tellsSelection = false
        let mark = rig.trace.count
        rig.type(KC.h, answer: Reply.composing("nih", candidates: ["你好"]))
        T.expect(!rig.trace.calls(since: mark).contains(.clear))
        T.expect(rig.adapter.isComposing)
    }

    T.test("stale: no composition, no check and no clear") {
        let rig = ScenarioRig(text: "abc")
        let mark = rig.trace.count
        rig.key(KC.a)
        rig.key(KC.b)
        T.expect(!rig.trace.calls(since: mark).contains(.clear))
    }

    T.test("stale: a modifier event is checked too") {
        let rig = composingRig()
        rig.client.appDropsMarkedText()
        let mark = rig.trace.count
        T.expect(!rig.modifier(KC.leftShift, FL.leftShiftDown))
        T.expect(rig.trace.calls(since: mark).contains(.clear))
        T.expect(!rig.trace.calls(since: mark).contains(.commit))
        T.expect(!rig.window.isVisible)
        T.expect(!rig.adapter.isComposing)
    }

    T.test("stale: it cancels a pending tap") {
        let rig = ScenarioRig(text: "abc", caret: 3)
        rig.modifier(KC.leftShift, FL.leftShiftDown)
        rig.session.keyScript = [Reply.composing("ni", candidates: ["你"])]
        rig.key(KC.n, FL.leftShiftDown)
        rig.client.appDropsMarkedText()
        let mark = rig.trace.count
        rig.key(KC.a, FL.leftShiftDown)
        let events = rig.trace.since(mark)
        let clear = events.firstIndex { EventTrace.isCall($0, .clear) }
        let cancel = events.firstIndex { EventTrace.isKey($0, vk: VK.noKey, up: true) }
        T.expect(clear != nil && cancel != nil, "\(events)")
        if let clear, let cancel { T.expect(clear < cancel, "after the clear") }
    }

    T.test("stale: the check follows the client that is bound now") {
        // Another client has no marked text: a composition cannot be open in it.
        let rig = composingRig()
        let other = rig.makeClient("B", text: "xyz")
        let mark = rig.trace.count
        rig.key(KC.a, client: other)
        T.expect(rig.trace.calls(since: mark).contains(.clear) ||
                 rig.trace.since(mark).contains { EventTrace.isCall($0, .commit) },
                 "the composition of the old client is ended, not carried into the new one")
        T.expectEqual(other.text, "xyz", "nothing from the old composition lands in the other client")
    }

    // MARK: Every entry point looks at the application's text (README "Composition model" 5)

    T.test("stale: commitComposition and deactivate after the marked text was dropped insert nothing") {
        for how in ["commit", "deactivate"] {
            let rig = composingRig()
            rig.client.appDropsMarkedText()          // "abcni" stays as ordinary text
            rig.client.moveSelection(to: 1)
            let mark = rig.trace.count
            if how == "commit" { rig.adapter.commitComposition(client: rig.client) }
            else { rig.adapter.deactivate(client: rig.client) }
            T.expectEqual(rig.trace.insertedTexts(since: mark), [], how)
            T.expectEqual(rig.client.text, "abcni", how)
            T.expect(!rig.trace.calls(since: mark).contains(.commit), how)
            T.expect(rig.trace.calls(since: mark).contains(.clear), how)
            T.expect(!rig.adapter.isComposing, how)
            T.expect(!rig.window.isVisible, how)
        }
    }

    T.test("stale: cancelComposition, a click and the page buttons find it too") {
        let acts: [(String, (ScenarioRig) -> Void)] = [
            ("cancel", { $0.adapter.cancelComposition(client: $0.client) }),
            ("click", { $0.adapter.candidateClicked(index: 0) }),
            ("page", { $0.adapter.pageRequested(.next) }),
            ("refresh", { $0.adapter.candidatesDidChange() }),
        ]
        for (name, act) in acts {
            let rig = composingRig()
            rig.client.appDropsMarkedText()
            rig.client.moveSelection(to: 0)
            let mark = rig.trace.count
            act(rig)
            T.expectEqual(rig.trace.insertedTexts(since: mark), [], name)
            T.expectEqual(rig.client.text, "abcni", name)
            T.expectEqual(rig.trace.keys(since: mark), [], "\(name): no key to the engine")
            T.expect(!rig.trace.calls(since: mark).contains(.commit), name)
            T.expect(!rig.adapter.isComposing, name)
            T.expect(!rig.window.isVisible, name)
        }
    }

    T.test("stale: activate and a menu command that commits find it too") {
        let rig = composingRig()
        rig.client.appDropsMarkedText()
        rig.adapter.activate(client: rig.client)
        T.expect(!rig.adapter.isComposing)
        let menu = composingRig()
        menu.client.appDropsMarkedText()
        let mark = menu.trace.count
        menu.adapter.performMenuCommand(.wubi, client: menu.client)
        T.expect(!menu.adapter.isComposing)
        T.expectEqual(menu.trace.insertedTexts(since: mark), [])
        T.expect(!menu.trace.calls(since: mark).contains(.commit))
    }

    T.test("stale: marked text left behind is settled where it is; the next composition starts after it") {
        let rig = composingRig()
        rig.client.moveSelection(to: 0)           // the application kept "ni" marked
        let mark = rig.trace.count
        rig.session.keyScript = [Reply.composing("h", candidates: ["黑"])]
        T.expect(rig.key(KC.h))
        T.expectEqual(rig.trace.insertedTexts(since: mark), ["ni"])
        T.expect(!rig.trace.calls(since: mark).contains(.commit), "nothing is committed or learned")
        T.expectEqual(rig.client.text, "abcnih", "the letters were not overwritten")
        T.expectEqual(rig.client.markedString, "h")
    }

    T.test("stale: the marked text rewritten with the same length is detected") {
        let rig = composingRig()
        rig.client.appReplacesMarkedContent(with: "xx")
        let mark = rig.trace.count
        rig.session.keyScript = [Reply.composing("h", candidates: ["黑"])]
        rig.key(KC.h)
        T.expect(rig.trace.calls(since: mark).contains(.clear))
        T.expect(!rig.trace.calls(since: mark).contains(.commit))
        T.expectEqual(rig.client.text, "abcxxh")
        T.expectEqual(rig.client.markedString, "h")
    }

    T.test("stale: text that cannot be read back, or did not match at the start, is never judged") {
        let unreadable = ScenarioRig(text: "abc", caret: 3)
        unreadable.client.textReadable = false
        unreadable.startComposition("ni")
        unreadable.client.appReplacesMarkedContent(with: "xx")
        let mark = unreadable.trace.count
        unreadable.type(KC.h, answer: Reply.composing("nih", candidates: ["你好"]))
        T.expect(!unreadable.trace.calls(since: mark).contains(.clear))
        T.expect(unreadable.adapter.isComposing)
        // It could be read, but not at the first marked text.
        let late = ScenarioRig(text: "abc", caret: 3)
        late.client.textReadable = false
        late.startComposition("ni")
        late.client.textReadable = true
        late.client.appReplacesMarkedContent(with: "xx")
        let mark2 = late.trace.count
        late.type(KC.h, answer: Reply.composing("nih", candidates: ["你好"]))
        T.expect(!late.trace.calls(since: mark2).contains(.clear))
    }

    T.test("stale: reading the marked text back is not a read of the context") {
        let rig = composingRig()
        rig.type(KC.h, answer: Reply.composing("nih", candidates: ["你好"]))
        T.expectEqual(rig.client.readRanges, [])
        T.expect(!rig.client.markedTextReads.isEmpty)
    }

    T.test("stale: a client whose text(in:) answers something else than what was marked is not trusted") {
        // From the start (no text rule for it), whatever it answers never reaches the document.
        for end in ["commit", "deactivate"] {
            let rig = composingRigWith { $0.textAnswer = { _, _ in "ZZ" } }
            rig.client.moveSelection(to: 0)           // the application kept "ni" marked
            let mark = rig.trace.count
            if end == "commit" { rig.adapter.commitComposition(client: rig.client) }
            else { rig.adapter.deactivate(client: rig.client) }
            T.expectEqual(rig.trace.insertedTexts(since: mark), ["ni"], end)
            T.expectEqual(rig.client.text, "abcni", end)
            T.expect(!rig.trace.calls(since: mark).contains(.commit), end)
        }
        let rig = composingRigWith { $0.textAnswer = { _, _ in "ZZ" } }
        rig.client.moveSelection(to: 0)
        let mark = rig.trace.count
        rig.adapter.cancelComposition(client: rig.client)
        T.expectEqual(rig.trace.insertedTexts(since: mark), [], "cancel inserts nothing")
        T.expectEqual(rig.client.text, "abc", "cancel removes the letters")
        T.expect(rig.client.markedString == nil)
        T.expect(!rig.adapter.isComposing)
    }

    T.test("stale: text the application rewrote itself stays, whichever call finds it") {
        for end in ["commit", "deactivate", "cancel"] {
            let rig = composingRig()
            rig.client.appReplacesMarkedContent(with: "xx")
            let mark = rig.trace.count
            switch end {
            case "commit": rig.adapter.commitComposition(client: rig.client)
            case "deactivate": rig.adapter.deactivate(client: rig.client)
            default: rig.adapter.cancelComposition(client: rig.client)
            }
            T.expectEqual(rig.trace.insertedTexts(since: mark), ["xx"], end)
            T.expectEqual(rig.client.text, "abcxx", end)
            T.expect(!rig.trace.calls(since: mark).contains(.commit), end)
            T.expect(!rig.adapter.isComposing, end)
        }
    }

    T.test("stale: cancelComposition removes the letters that are left behind") {
        let rig = composingRig()
        rig.client.moveSelection(to: 0)
        let mark = rig.trace.count
        rig.adapter.cancelComposition(client: rig.client)
        T.expectEqual(rig.trace.insertedTexts(since: mark), [])
        T.expectEqual(rig.client.text, "abc")
        T.expect(rig.trace.calls(since: mark).contains(.clear))
        T.expect(!rig.trace.calls(since: mark).contains(.commit))
    }

    T.test("stale: a terminal is never read, the marked text's read-back included") {
        for bundle in ["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable"] {
            let rig = composingRigWith { $0.bundleIdentifierValue = bundle }
            rig.type(KC.h, answer: Reply.composing("nih", candidates: ["你好"]))
            rig.client.appReplacesMarkedContent(with: "xxx")
            rig.type(KC.a, answer: Reply.composing("niha", candidates: ["你"]))
            T.expect(!rig.trace.calls().contains(.clear), "\(bundle): the text rule is off")
            T.expectEqual(rig.client.totalTextReads, 0, bundle)
            // Stale by the ranges: every way out, no read.
            let acts: [(ScenarioRig) -> Void] = [
                { $0.adapter.commitComposition(client: $0.client) },
                { $0.adapter.cancelComposition(client: $0.client) },
                { $0.adapter.deactivate(client: $0.client) },
                { $0.adapter.activate(client: $0.client) },
                { $0.adapter.candidateClicked(index: 0) },
                { $0.adapter.pageRequested(.next) },
                { $0.adapter.candidatesDidChange() },
                { _ = $0.key(KC.b) },
            ]
            for act in acts {
                let stale = composingRigWith { $0.bundleIdentifierValue = bundle }
                stale.client.moveSelection(to: 0)
                act(stale)
                T.expect(!stale.adapter.isComposing, bundle)
                T.expectEqual(stale.client.totalTextReads, 0, bundle)
            }
        }
    }

    T.test("stale: secure input is never read, and the letters of a stale composition are removed") {
        let acts: [(String, (ScenarioRig) -> Void)] = [
            ("commit", { $0.adapter.commitComposition(client: $0.client) }),
            ("cancel", { $0.adapter.cancelComposition(client: $0.client) }),
            ("deactivate", { $0.adapter.deactivate(client: $0.client) }),
            ("click", { $0.adapter.candidateClicked(index: 0) }),
            ("page", { $0.adapter.pageRequested(.next) }),
            ("refresh", { $0.adapter.candidatesDidChange() }),
            ("menu", { $0.adapter.performMenuCommand(.wubi, client: $0.client) }),
            ("key", { _ = $0.key(KC.b) }),
            ("modifier", { _ = $0.modifier(KC.leftShift, FL.leftShiftDown) }),
        ]
        for (name, act) in acts {
            let rig = composingRig()
            rig.client.moveSelection(to: 0)
            let reads = rig.client.totalTextReads
            rig.client.secure = true
            let mark = rig.trace.count
            act(rig)
            T.expectEqual(rig.client.totalTextReads, reads, "\(name): no read in secure input")
            T.expect(!rig.trace.insertedTexts(since: mark).contains("ni"), name)
            // The window's clicks, its page buttons and the engine's refresh do nothing at all in
            // secure input; the modifier event neither. The others end the stale composition and
            // remove the letters.
            let untouched = ["click", "page", "refresh", "modifier"].contains(name)
            T.expectEqual(rig.client.text, untouched ? "abcni" : "abc", name)
        }
    }

    T.test("reload: the engine keeps the composition: a key before the notice loses no letter") {
        let rig = composingRig()
        // The engine swapped its dictionaries and read "ni" again: the next key continues it.
        rig.type(KC.h, answer: Reply.composing("nih", candidates: ["你好"], revision: 2))
        T.expectEqual(rig.client.markedString, "nih")
        T.expectEqual(rig.client.text, "abcnih")
        rig.session.refreshAnswer = Reply.composing("nih", candidates: ["你好"], revision: 3)
        rig.adapter.candidatesDidChange()
        T.expectEqual(rig.client.markedString, "nih")
        T.expect(rig.adapter.isComposing)
    }
}

@MainActor
func registerSecureInputTests() {
    typealias T = TestKit

    T.test("secure: no key reaches the engine and nothing is eaten") {
        let rig = ScenarioRig()
        rig.client.secure = true
        let mark = rig.trace.count
        for code in [KC.a, KC.n, KC.space, KC.returnKey, KC.digit1] {
            T.expect(!rig.key(code), "key code \(code)")
        }
        T.expectEqual(rig.trace.calls(since: mark), [.setPrivate(true)],
                      "only the report that the box is private, once")
        T.expect(!rig.window.isVisible)
    }

    T.test("secure: a composition that is open is dropped, not committed, and the key passes") {
        let rig = ScenarioRig()
        rig.startComposition("ni")
        rig.client.secure = true
        let mark = rig.trace.count
        T.expect(!rig.key(KC.a))
        T.expectEqual(rig.trace.keys(since: mark), [])
        T.expect(!rig.trace.calls(since: mark).contains(.commit), "nothing is inserted or learned")
        T.expect(rig.trace.calls(since: mark).contains(.clear))
        T.expectEqual(rig.trace.insertedTexts(since: mark), [])
        T.expectEqual(rig.client.text, "")
        T.expectEqual(rig.client.markedRange().location, NSNotFound)
        T.expect(!rig.adapter.isComposing)
        T.expect(!rig.window.isVisible)
    }

    T.test("secure: a modifier change reaches no engine, and the engine finds out the state after") {
        let rig = ScenarioRig()
        rig.client.secure = true
        let mark = rig.trace.count
        T.expect(!rig.modifier(KC.leftShift, FL.leftShiftDown))
        T.expectEqual(rig.trace.calls(since: mark), [.setPrivate(true)])
        rig.client.secure = false
        let mark2 = rig.trace.count
        T.expect(!rig.modifier(KC.leftShift, []))
        let keys = rig.trace.keys(since: mark2)
        T.expectEqual(keys.map(\.virtualKey), [0xA0], "the previous state was kept while secure")
        T.expectEqual(keys.map(\.isKeyUp), [true])
    }

    T.test("secure: when the secure input ends, keys go to the engine again") {
        let rig = ScenarioRig()
        rig.client.secure = true
        rig.key(KC.a)
        rig.client.secure = false
        let mark = rig.trace.count
        rig.key(KC.a)
        T.expectEqual(rig.trace.keys(since: mark).count, 2)
    }

    T.test("secure: a Command combination still passes") {
        let rig = ScenarioRig()
        rig.client.secure = true
        let mark = rig.trace.count
        T.expect(!rig.key(KC.c, FL.leftCommandDown))
        T.expectEqual(rig.trace.calls(since: mark), [.setPrivate(true)])
    }
}
