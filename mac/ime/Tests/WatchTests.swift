// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Closing without a key (mac/ime/README.md): what the adapter does while a window is on screen
// when the user clicks or scrolls in the application, goes to another application or Space, or
// the field goes away, with no key at all. The expected behaviour is the Windows text service's
// (text_service_edit.cpp OnEndEdit, OnCompositionTerminated, text_service_layout.cpp
// OnLayoutChange, text_service_focus.cpp _clear_effective_edit_target), except that a marked text
// the application still holds is not touched before the next key.

import CoreGraphics
import Foundation

private let other = "com.example.Other"
private let own = "com.apple.TextEdit"  // FakeTextClient's default

/// Calls that change what the application holds.
private func edits(_ events: [CallLog.Event]) -> [CallLog.Event] {
    events.filter { $0.isInsert || $0.isSetMarked || $0.isClearMarked }
}

@MainActor
func registerWatchTests() {
    typealias T = TestKit

    /// "abc" in the field, then a composition "ni" whose window is shown.
    func composing(_ world: World = World(), label: String = "A") -> Rig {
        let rig = Rig(world: world, label: label, text: "abc")
        rig.startComposition()
        T.expect(rig.window.isVisible && rig.adapter.isComposing, "setup: composing with a window")
        return rig
    }

    /// A commit, then next words 好 们 shown by the caret.
    func predicting(configure: (Rig) -> Void = { _ in }) -> Rig {
        let world = World()
        world.settings.showsNextWords = true
        let rig = Rig(world: world, text: "abc")
        configure(rig)
        rig.startComposition()
        rig.answerKeyDowns([Out.commit("你")])
        rig.key(KC.space)
        T.expect(!rig.window.isVisible && !rig.isWatching, "setup: a commit leaves no window")
        var words = Out.composing("", candidates: ["好", "们"], revision: 2)
        words.composing = false
        words.predicting = true
        rig.session.responder = { call in call == .refreshCandidates ? words : nil }
        rig.session.candidatesDidChange?()
        T.expect(rig.window.isVisible && rig.adapter.isPredicting, "setup: next words shown")
        rig.session.responder = nil
        rig.session.forgetCalls()
        return rig
    }

    // MARK: The watch itself

    T.test("watch: runs only while a window is on screen") {
        let rig = Rig(text: "abc")
        rig.activate()
        T.expect(!rig.isWatching)
        rig.startComposition()
        T.expectEqual(rig.watchTimers.running(0.1).count, 1)
        rig.answerKeyDowns([Out.composing("nih", candidates: ["你好"], revision: 2)])
        rig.key(KC.h)
        T.expectEqual(rig.watchTimers.running(0.1).count, 1, "one timer, not one per key")
        rig.answerKeyDowns([Out.commit("你好")])
        rig.key(KC.space)
        T.expect(!rig.isWatching, "after the commit")
        rig.startComposition()
        rig.deactivate()
        T.expect(!rig.isWatching, "after deactivation")
        rig.activate()
        rig.startComposition()
        rig.adapter.close()
        T.expect(!rig.isWatching, "after close")
    }

    T.test("watch: an untouched composition is left alone, and the application is only asked") {
        let rig = composing()
        rig.session.forgetCalls()
        let mark = rig.log.mark()
        rig.look(10)
        T.expect(rig.window.isVisible && rig.adapter.isComposing && rig.isWatching)
        T.expect(edits(rig.log.since(mark)).isEmpty)
        T.expectEqual(rig.log.since(mark).filter(\.isWindowPlacement).count, 0)
        T.expect(rig.session.calls.isEmpty)
    }

    // MARK: Clicks

    T.test("watch: a click outside the composition takes the window down without a key") {
        let rig = composing()
        rig.session.forgetCalls()
        let mark = rig.log.mark()
        rig.client.userSelects(NSRange(location: 0, length: 0))
        rig.look()
        T.expect(rig.window.isVisible, "one look is not enough")
        rig.look()
        T.expect(!rig.window.isVisible)
        T.expect(rig.isWatching, "to bring it back")
        // The application's text is not touched (settling it would take the caret back).
        T.expect(edits(rig.log.since(mark)).isEmpty, "\(edits(rig.log.since(mark)))")
        T.expect(!rig.session.has(.commitComposition))
        // The next key settles it as before: the engine forgets, the letters stay as text.
        rig.key(KC.h)
        T.expect(rig.session.has(.clearComposition))
        T.expectEqual(rig.client.insertedTexts, ["ni"])
    }

    T.test("watch: a click inside the composition keeps the window") {
        let rig = composing()
        rig.client.userSelects(NSRange(location: 3, length: 0))
        rig.look(5)
        rig.client.userSelects(NSRange(location: 4, length: 1))
        rig.look(5)
        T.expect(rig.window.isVisible && rig.adapter.isComposing)
    }

    T.test("watch: what one look alone finds is not acted on") {
        let rig = composing()
        let inside = rig.client.selectedRange()
        for _ in 0..<5 {
            rig.client.userSelects(NSRange(location: 0, length: 0))
            rig.look()
            rig.client.userSelects(inside)
            rig.look()
        }
        T.expect(rig.window.isVisible)
    }

    T.test("watch: a click that ends the marking ends the composition, text and caret left alone") {
        for removes in [false, true] {
            let rig = composing()
            rig.session.forgetCalls()
            if removes { rig.client.applicationRemovesMarkedText() }
            else { rig.client.applicationUnmarksKeepingText() }
            let text = rig.client.string
            let mark = rig.log.mark()
            rig.look(2)
            T.expect(!rig.window.isVisible, "removes \(removes)")
            T.expect(!rig.adapter.isComposing)
            T.expect(!rig.isWatching)
            T.expectEqual(rig.session.count(of: .clearComposition), 1)
            T.expect(!rig.session.has(.commitComposition), "nothing is learned")
            T.expect(edits(rig.log.since(mark)).isEmpty)
            T.expectEqual(rig.client.string, text)
        }
    }

    T.test("watch: marked text of another length, the application keeps it: window down only") {
        let rig = composing()
        rig.client.applicationResizesMarked(to: 1)
        let mark = rig.log.mark()
        rig.look(2)
        T.expect(!rig.window.isVisible)
        T.expect(rig.adapter.isComposing)
        T.expect(edits(rig.log.since(mark)).isEmpty)
    }

    T.test("watch: an application that stops answering (its window is gone) loses the window") {
        let rig = composing()
        rig.client.reportsMarkedRange = false
        rig.client.reportsSelection = false
        let mark = rig.log.mark()
        rig.look(2)
        T.expect(!rig.window.isVisible)
        T.expect(edits(rig.log.since(mark)).isEmpty)
    }

    T.test("watch: applications that never tell, or pin the selection, are not judged") {
        for variant in 0..<3 {
            let rig = Rig(text: "abc")
            if variant == 0 { rig.client.reportsMarkedRange = false }
            if variant == 1 { rig.client.marksAreInvisible = true }
            if variant == 2 { rig.client.pinnedSelection = NSRange(location: 0, length: 0) }
            rig.startComposition()
            rig.look(5)
            T.expect(rig.window.isVisible && rig.adapter.isComposing, "variant \(variant)")
        }
    }

    // MARK: Scrolling

    T.test("watch: the window of a composition follows a scroll, asking for index 0 only") {
        let rig = composing()
        var shift: CGFloat = 0
        rig.client.lineRectProvider = { index in
            FakeTextClient.defaultRect(index: index).offsetBy(dx: 0, dy: shift)
        }
        let before = rig.client.lineRectRequests.count
        rig.look(3)
        T.expectEqual(rig.window.moveCount, 0, "nothing moved")
        shift = -40
        rig.look()
        T.expectEqual(rig.window.moveCount, 1)
        // The first character of the marked text, at document index 3.
        T.expectEqual(rig.window.lastMovedRect, FakeTextClient.defaultRect(index: 3).offsetBy(dx: 0, dy: -40))
        rig.look(3)
        T.expectEqual(rig.window.moveCount, 1)
        T.expect(rig.client.lineRectRequests.dropFirst(before).allSatisfy { $0 == 0 },
                 "\(rig.client.lineRectRequests.dropFirst(before))")
        T.expect(rig.window.isVisible)
    }

    T.test("watch: a scroll before the first look is followed too") {
        let rig = composing()
        rig.client.lineRectProvider = { FakeTextClient.defaultRect(index: $0).offsetBy(dx: 0, dy: 55) }
        rig.look()
        T.expectEqual(rig.window.moveCount, 1)
    }

    T.test("watch: without a rectangle at index 0 the window stays where it is") {
        let rig = composing()
        rig.client.lineRectProvider = { index in index == 3 ? nil : FakeTextClient.defaultRect(index: index) }
        let before = rig.client.lineRectRequests.count
        rig.look(4)
        T.expectEqual(rig.window.moveCount, 0)
        T.expect(rig.window.isVisible)
        T.expect(rig.client.lineRectRequests.dropFirst(before).allSatisfy { $0 == 0 })
    }

    // MARK: Coming back

    /// The application still reports the marked range of one unit less: it is late.
    func makeLate(_ rig: Rig) {
        let range = rig.client.marked!
        rig.client.lateMarkedRange = NSRange(location: range.location, length: range.length - 1)
    }

    T.test("watch: a client that was only late gets the window back, text and engine untouched") {
        let rig = composing()
        rig.session.forgetCalls()
        let mark = rig.log.mark()
        makeLate(rig)
        rig.look(2)
        T.expect(!rig.window.isVisible, "setup: taken down")
        rig.look(3)
        T.expect(!rig.window.isVisible)
        rig.client.lateMarkedRange = nil
        rig.look()
        T.expect(!rig.window.isVisible, "one look is not enough to come back either")
        rig.look()
        T.expect(rig.window.isVisible && rig.adapter.isComposing && rig.isWatching)
        T.expectEqual(rig.window.lastShownRect, FakeTextClient.defaultRect(index: 3))
        T.expect(edits(rig.log.since(mark)).isEmpty)
        T.expect(rig.session.calls.isEmpty, "\(rig.session.calls)")
        // And it is watched as before.
        rig.client.userSelects(NSRange(location: 0, length: 0))
        rig.look(2)
        T.expect(!rig.window.isVisible)
    }

    T.test("watch: the window comes back after a click back, a client or secure input that ends") {
        let clicked = composing()
        let inside = clicked.client.selectedRange()
        clicked.client.userSelects(NSRange(location: 0, length: 0))
        clicked.look(2)
        T.expect(!clicked.window.isVisible)
        clicked.client.userSelects(inside)
        clicked.look(2)
        T.expect(clicked.window.isVisible)

        let silent = composing()
        silent.client.reportsMarkedRange = false
        silent.look(2)
        T.expect(!silent.window.isVisible)
        silent.client.reportsMarkedRange = true
        silent.look(2)
        T.expect(silent.window.isVisible)

        let secure = composing()
        secure.client.isSecureInputActive = true
        secure.look(6)
        T.expect(!secure.window.isVisible, "never in secure input")
        secure.client.isSecureInputActive = false
        secure.look(2)
        T.expect(secure.window.isVisible)
    }

    T.test("watch: the wait for a client that stays away ends, and what vanishes meanwhile is seen") {
        let rig = composing()
        makeLate(rig)
        rig.look(2)
        rig.look(InputAdapter.watchReturnLooks - 1)
        T.expect(rig.isWatching, "still waiting")
        rig.look()
        T.expect(!rig.isWatching, "given up")
        rig.client.lateMarkedRange = nil
        rig.look(5)
        T.expect(!rig.window.isVisible)

        let gone = composing()
        makeLate(gone)
        gone.look(2)
        gone.session.forgetCalls()
        gone.client.lateMarkedRange = nil
        gone.client.applicationUnmarksKeepingText()
        gone.look(2)
        T.expect(!gone.adapter.isComposing && !gone.isWatching)
        T.expectEqual(gone.session.count(of: .clearComposition), 1)
    }

    T.test("watch: a refresh while the watch has the window down does not show it by itself") {
        let rig = composing()
        rig.client.userSelects(NSRange(location: 0, length: 0))
        rig.look(2)
        rig.flagsChanged(KC.shift, [])
        T.expect(!rig.window.isVisible, "nor does a modifier release")
    }

    T.test("system: what the notice took down the watch does not bring back") {
        for lateFirst in [false, true] {
            let rig = composing()
            if lateFirst {
                makeLate(rig)
                rig.look(2)
                rig.client.lateMarkedRange = nil
            }
            rig.adapter.systemDidChange(.spaceChanged)
            T.expect(!rig.isWatching, "lateFirst \(lateFirst)")
            rig.look(5)
            T.expect(!rig.window.isVisible, "lateFirst \(lateFirst)")
        }
    }

    // MARK: Placement and cost

    T.test("watch: a window placed without the marked rectangle goes there once it is known") {
        // No rectangle at all, and only one before the cursor, at the time of the key.
        for onlyStartMissing in [false, true] {
            let rig = Rig(text: "abc")
            rig.client.lineRectProvider = { index in
                onlyStartMissing && index != 3 ? FakeTextClient.defaultRect(index: index) : nil
            }
            rig.startComposition()
            T.expect(rig.window.isVisible, "setup")
            rig.look()
            T.expectEqual(rig.window.moveCount, 0)
            rig.client.lineRectProvider = { FakeTextClient.defaultRect(index: $0) }
            rig.look()
            T.expectEqual(rig.window.moveCount, 1, "onlyStartMissing \(onlyStartMissing)")
            T.expectEqual(rig.window.lastMovedRect, FakeTextClient.defaultRect(index: 3))
            rig.look(3)
            T.expectEqual(rig.window.moveCount, 1)
        }
    }

    /// An application that does not give the rectangle of the first character at the moment of a
    /// key (`onlyStartMissing`: but gives that of another one), and does a moment later.
    func atKeyTime(onlyStartMissing: Bool) -> (Int) -> CGRect? {
        { index in onlyStartMissing && index != 3 ? FakeTextClient.defaultRect(index: index) : nil }
    }

    T.test("watch: a marked rectangle known only a moment after each key makes no jump per key") {
        for onlyStartMissing in [false, true] {
            let rig = Rig(text: "abc")
            rig.client.lineRectProvider = atKeyTime(onlyStartMissing: onlyStartMissing)
            rig.startComposition()
            rig.client.lineRectProvider = { FakeTextClient.defaultRect(index: $0) }
            rig.look()
            T.expectEqual(rig.window.moveCount, 1, "the first placement is corrected")
            for (preedit, revision) in [("nih", UInt64(2)), ("niha", 3), ("nihao", 4)] {
                rig.client.lineRectProvider = atKeyTime(onlyStartMissing: onlyStartMissing)
                rig.answerKeyDowns([Out.composing(preedit, candidates: ["你好"], revision: revision)])
                rig.key(KC.h)
                rig.client.lineRectProvider = { FakeTextClient.defaultRect(index: $0) }
                rig.look()
            }
            T.expect(rig.window.isVisible)
            T.expectEqual(rig.window.moveCount, 1, "onlyStartMissing \(onlyStartMissing)")
            // The line of the composition moved meanwhile (a wrap): followed at the next look.
            rig.client.lineRectProvider = { FakeTextClient.defaultRect(index: $0).offsetBy(dx: 0, dy: -20) }
            rig.look()
            T.expectEqual(rig.window.moveCount, 2)
            T.expectEqual(rig.window.lastMovedRect,
                          FakeTextClient.defaultRect(index: 3).offsetBy(dx: 0, dy: -20))
        }
    }

    T.test("watch: marked text that is new after a commit is not left at the old one's place") {
        let rig = composing()
        rig.look()
        rig.client.lineRectProvider = { index in index == 4 ? nil : FakeTextClient.defaultRect(index: index) }
        rig.answerKeyDowns([Out.composing("hao", commit: "你", candidates: ["好"], revision: 2)])
        rig.key(KC.h)
        T.expectEqual(rig.client.marked?.location, 4, "setup")
        T.expectEqual(rig.window.moveCount, 1, "moved with the caret, to what the application gives")
        T.expect(rig.window.lastMovedRect != FakeTextClient.defaultRect(index: 3))
    }

    T.test("watch: an application that never gives the marked rectangle: the window goes with each key") {
        let rig = Rig(text: "abc")
        var line: CGFloat = 0
        rig.client.lineRectProvider = { index in
            index == 3 ? nil : FakeTextClient.defaultRect(index: index).offsetBy(dx: 0, dy: line)
        }
        rig.startComposition()
        rig.look(2)
        line = -20
        rig.answerKeyDowns([Out.composing("nih", candidates: ["你好"], revision: 2)])
        rig.key(KC.h)
        T.expectEqual(rig.window.moveCount, 1)
        T.expectEqual(rig.window.lastMovedRect?.minY, FakeTextClient.defaultRect(index: 0).minY - 20)
    }

    T.test("watch: a window that is down is shown at a key without the marked rectangle too") {
        let rig = composing()
        let inside = rig.client.selectedRange()
        rig.client.userSelects(NSRange(location: 0, length: 0))
        rig.look(2)
        T.expect(!rig.window.isVisible, "setup: taken down")
        rig.client.userSelects(inside)
        rig.client.lineRectProvider = atKeyTime(onlyStartMissing: true)
        rig.answerKeyDowns([Out.composing("nih", candidates: ["你好"], revision: 2)])
        rig.key(KC.h)
        T.expect(rig.window.isVisible && rig.isWatching)
    }

    T.test("watch: one look asks for each range and the rectangle once") {
        let rig = composing()
        let marked = rig.client.markedRangeRequests
        let selected = rig.client.selectedRangeRequests
        let rects = rig.client.lineRectRequests.count
        rig.look(4)
        T.expectEqual(rig.client.markedRangeRequests - marked, 4)
        T.expectEqual(rig.client.selectedRangeRequests - selected, 4)
        T.expectEqual(rig.client.lineRectRequests.count - rects, 4)
    }

    // MARK: Next words

    T.test("watch: next words close when the caret goes elsewhere, and the engine forgets them") {
        let rig = predicting()
        T.expect(rig.isWatching)
        rig.look(5)
        T.expect(rig.window.isVisible, "the caret did not move")
        let mark = rig.log.mark()
        rig.client.userSelects(NSRange(location: 1, length: 0))
        rig.look()
        T.expect(rig.window.isVisible)
        rig.look()
        T.expect(!rig.window.isVisible)
        T.expect(!rig.adapter.isPredicting && !rig.isWatching)
        T.expectEqual(rig.session.count(of: .clearComposition), 1)
        T.expect(edits(rig.log.since(mark)).isEmpty)
    }

    T.test("watch: next words close when the field no longer tells its selection") {
        let rig = predicting()
        rig.client.reportsSelection = false
        rig.look(2)
        T.expect(!rig.window.isVisible)
        T.expectEqual(rig.session.count(of: .clearComposition), 1)
    }

    T.test("watch: next words stay put on a scroll, as on Windows") {
        let rig = predicting()
        let moves = rig.window.moveCount
        rig.client.lineRectProvider = { FakeTextClient.defaultRect(index: $0).offsetBy(dx: 0, dy: -40) }
        rig.look(5)
        T.expectEqual(rig.window.moveCount, moves)
        T.expect(rig.window.isVisible)
    }

    T.test("watch: next words stay in an application that always reports the same selection") {
        // The window needs a selection to be shown by, so this application tells one and pins it.
        let rig = predicting(configure: { $0.client.pinnedSelection = NSRange(location: 0, length: 0) })
        rig.client.userSelects(NSRange(location: 1, length: 0))
        rig.look(5)
        T.expect(rig.window.isVisible)
    }

    T.test("watch: secure input takes the windows down") {
        let rig = composing()
        rig.client.isSecureInputActive = true
        let mark = rig.log.mark()
        rig.look(2)
        T.expect(!rig.window.isVisible)
        T.expect(edits(rig.log.since(mark)).isEmpty)

        let words = predicting()
        words.client.isSecureInputActive = true
        words.look(2)
        T.expect(!words.window.isVisible)
        T.expectEqual(words.session.count(of: .clearComposition), 1)
    }

    // MARK: The system's notifications

    T.test("system: another application, Space or a sleeping screen takes the window down") {
        let changes: [SystemChange] = [
            .applicationActivated(bundleIdentifier: other), .applicationActivated(bundleIdentifier: nil),
            .applicationGone(bundleIdentifier: own), .spaceChanged, .screenAway,
        ]
        for change in changes {
            let rig = composing()
            rig.session.forgetCalls()
            let mark = rig.log.mark()
            rig.adapter.systemDidChange(change)
            T.expect(!rig.window.isVisible, "\(change)")
            T.expect(!rig.isWatching, "\(change)")
            T.expect(rig.adapter.isComposing, "the composition is the system's to end: \(change)")
            T.expect(edits(rig.log.since(mark)).isEmpty, "\(change)")
            T.expect(rig.session.calls.isEmpty, "\(change): \(rig.session.calls)")
        }
    }

    T.test("system: the client's own application, and another one going away, change nothing") {
        for change: SystemChange in [.applicationActivated(bundleIdentifier: own),
                                     .applicationGone(bundleIdentifier: other),
                                     .applicationGone(bundleIdentifier: nil)] {
            let rig = composing()
            rig.adapter.systemDidChange(change)
            T.expect(rig.window.isVisible && rig.isWatching, "\(change)")
        }
    }

    T.test("system: next words, shown or awaited, are dropped and the engine told") {
        let shown = predicting()
        shown.adapter.systemDidChange(.spaceChanged)
        T.expect(!shown.window.isVisible && !shown.adapter.isPredicting)
        T.expectEqual(shown.session.count(of: .clearComposition), 1)

        let world = World()
        world.settings.showsNextWords = true
        let awaited = Rig(world: world)
        awaited.startComposition()
        awaited.answerKeyDowns([Out.commit("你")])
        awaited.key(KC.space)
        T.expect(awaited.adapter.isAwaitingNextWords)
        awaited.session.forgetCalls()
        awaited.adapter.systemDidChange(.applicationActivated(bundleIdentifier: other))
        T.expect(!awaited.adapter.isAwaitingNextWords)
        T.expectEqual(awaited.session.count(of: .clearComposition), 1)
        awaited.session.candidatesDidChange?()
        T.expect(!awaited.window.isVisible)
        T.expect(!awaited.session.has(.refreshCandidates))
    }

    T.test("system: a window taken down stays down until a key") {
        let rig = composing()
        rig.adapter.systemDidChange(.spaceChanged)
        // A refresh of the candidates (the long sentence, a translation).
        rig.session.responder = { call in
            call == .refreshCandidates ? Out.composing("ni", candidates: ["拟"], revision: 3) : nil
        }
        rig.session.candidatesDidChange?()
        T.expect(!rig.window.isVisible, "a refresh does not show it")
        rig.session.responder = nil
        // The release of a modifier held while leaving (Control of Control+arrow).
        rig.session.upScript = [Out.composing("ni", candidates: ["你"], revision: 3)]
        rig.flagsChanged(KC.control, [])
        T.expect(!rig.window.isVisible, "a modifier release does not show it")
        rig.answerKeyDowns([Out.composing("nih", candidates: ["你好"], revision: 4)])
        rig.key(KC.h)
        T.expect(rig.window.isVisible && rig.isWatching, "a key shows it")
        T.expectEqual(rig.window.lastContent?.page.items.map(\.text), ["你好"])
    }

    T.test("system: a modifier pressed after the return shows the window again") {
        let rig = composing()
        rig.adapter.systemDidChange(.spaceChanged)
        rig.session.responder = { call in
            if case .key = call { return Out.composing("ni", candidates: ["你"], revision: 1) }
            return nil
        }
        rig.flagsChanged(KC.shift, Flags.shiftDown)
        T.expect(rig.window.isVisible)
    }

    T.test("system: what else shows it again: a menu command, activation, a Command press") {
        let ways: [(String, @MainActor (Rig) -> Void)] = [
            ("menu", { $0.menu(.fullShape) }),
            ("activation", { $0.activate() }),
            ("Command press", { $0.flagsChanged(KC.command, Flags.commandDown) }),
            ("Shift press with Command down", {
                $0.flagsChanged(KC.shift, Flags.commandDown.union(Flags.shiftDown))
            }),
        ]
        for (name, act) in ways {
            let rig = composing()
            rig.adapter.systemDidChange(.spaceChanged)
            act(rig)
            T.expect(rig.adapter.isComposing, "\(name): the composition stays")
            T.expect(rig.window.isVisible && rig.isWatching, name)
            T.expectEqual(rig.window.lastShownRect, FakeTextClient.defaultRect(index: 3), name)
        }
        let release = composing()
        release.flagsChanged(KC.command, Flags.commandDown)
        release.adapter.systemDidChange(.spaceChanged)
        release.flagsChanged(KC.command, [])
        T.expect(!release.window.isVisible, "Command-Tab ends with a release")
        let secure = composing()
        secure.adapter.systemDidChange(.spaceChanged)
        secure.client.isSecureInputActive = true
        secure.activate()
        T.expect(!secure.window.isVisible, "not in secure input")
    }

    T.test("system: Settings, About and Exit of the menu do not end the hold") {
        for command: MenuCommand in [.settings, .about, .exit] {
            let rig = composing()
            rig.adapter.systemDidChange(.spaceChanged)
            rig.menu(command)
            T.expect(!rig.window.isVisible && !rig.isWatching, "\(command)")
            rig.session.responder = { call in
                call == .refreshCandidates ? Out.composing("ni", candidates: ["拟"], revision: 3) : nil
            }
            rig.session.candidatesDidChange?()
            T.expect(!rig.window.isVisible, "\(command): nor does a refresh after it")
            rig.session.responder = nil
            rig.session.upScript = [Out.composing("ni", candidates: ["你"], revision: 3)]
            rig.flagsChanged(KC.control, [])
            T.expect(!rig.window.isVisible, "\(command): nor a modifier release")
        }
    }

    T.test("system: a key the engine rejects while composing shows the window again") {
        let rig = composing()
        rig.adapter.systemDidChange(.spaceChanged)
        var rejected = Out.idle(eaten: true)
        rejected.status = .processFailed
        rig.answerKeyDowns([rejected])
        T.expect(rig.key(KC.a, Flags.optionDown), "setup: eaten")
        T.expect(rig.adapter.isComposing)
        T.expect(rig.window.isVisible && rig.isWatching)
        T.expectEqual(rig.window.lastContent?.page.items.map(\.text), ["你", "尼", "泥"])
    }

    T.test("system: deactivation after the notice still commits the composition") {
        let rig = composing()
        rig.adapter.systemDidChange(.applicationActivated(bundleIdentifier: other))
        rig.deactivate()
        T.expect(rig.session.has(.commitComposition))
        T.expectEqual(rig.client.insertedTexts, ["ni"])
        // The next composition shows its window.
        rig.activate()
        rig.startComposition()
        T.expect(rig.window.isVisible)
    }

    T.test("system: only the adapter that has the window acts") {
        let world = World()
        let first = composing(world, label: "A")
        let second = composing(world, label: "B")
        first.session.forgetCalls()
        first.adapter.systemDidChange(.spaceChanged)
        T.expect(second.window.isVisible)
        T.expect(first.session.calls.isEmpty)
        T.expect(!first.isWatching, "the one that yielded watches nothing")
    }

    // MARK: Voice input (Windows: _clear_effective_edit_target drops the recording)

    @MainActor final class VoiceParts {
        let keys = FakeVoiceKeys()
        let timers = FakeTimers()
    }

    @MainActor func recording() -> (Rig, VoiceParts) {
        let parts = VoiceParts()
        let rig = Rig(text: "abc", voiceKeys: parts.keys, voiceTimers: parts.timers)
        rig.activate()
        rig.session.responder = { call in
            guard case .key(let key) = call, key.virtualKey == VoiceKeyCode.press else { return nil }
            var out = Out.idle(eaten: true)
            out.voiceState = .listening
            return out
        }
        parts.keys.onKeyDown = { _, send in
            _ = send(VoiceKeyCode.press)
            return true
        }
        rig.key(KC.v, Flags.controlDown)
        parts.keys.onKeyDown = nil
        rig.session.responder = nil
        rig.session.forgetCalls()
        parts.keys.forgetCalls()
        T.expect(rig.adapter.isVoiceActive, "setup: recording")
        return (rig, parts)
    }

    T.test("system: a recording is dropped when the user goes elsewhere") {
        for change: SystemChange in [.applicationActivated(bundleIdentifier: other),
                                     .applicationGone(bundleIdentifier: own), .spaceChanged, .screenAway] {
            let (rig, parts) = recording()
            parts.keys.needsTicks = true
            rig.adapter.systemDidChange(change)
            T.expect(!rig.adapter.isVoiceActive, "\(change)")
            T.expectEqual(rig.session.count(of: .cancelVoice), 1, "\(change)")
            T.expect(parts.keys.count(.focusLost) >= 1, "\(change)")
            T.expect(parts.timers.running(0.1).isEmpty, "\(change)")
        }
    }

    T.test("system: a recording goes on for the client's own application, and over a click") {
        let (rig, _) = recording()
        rig.adapter.systemDidChange(.applicationActivated(bundleIdentifier: own))
        rig.client.userSelects(NSRange(location: 0, length: 0))
        rig.look(5)
        T.expect(rig.adapter.isVoiceActive)
        T.expect(!rig.session.has(.cancelVoice))
    }

    T.test("system: recognized text that is shown stays marked") {
        let (rig, parts) = recording()
        rig.session.voiceStatuses = [VoiceStatus(state: .done, text: "好的")]
        parts.timers.fire(0.1)
        T.expectEqual(rig.adapter.shownVoiceText, "好的")
        let mark = rig.log.mark()
        rig.adapter.systemDidChange(.spaceChanged)
        T.expectEqual(rig.adapter.shownVoiceText, "好的")
        T.expect(edits(rig.log.since(mark)).isEmpty)
    }
}
