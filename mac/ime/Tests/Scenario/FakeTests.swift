// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The fakes are the instruments of every other test, so they are checked first. These tests do not
// touch the adapter and pass whatever state it is in.

import CoreGraphics
import Foundation

@MainActor
func registerFakeTests() {
    typealias T = TestKit

    func marked(_ text: String, cursor: Int) -> MarkedText {
        MarkedText(text: text, segments: [.init(range: NSRange(location: 0, length: text.utf16.count),
                                                style: .plain)], cursor: cursor)
    }

    T.test("fake client: insert at the caret, replace the marked text") {
        let trace = EventTrace()
        let client = FakeTextClient(trace: trace, text: "ab", caret: 1)
        client.setMarkedText(marked("ni", cursor: 2), replacementRange: textRangeNotFound)
        T.expectEqual(client.text, "anib")
        T.expectEqual(client.markedRange(), NSRange(location: 1, length: 2))
        T.expectEqual(client.selectedRange(), NSRange(location: 3, length: 0))
        client.setMarkedText(marked("nih", cursor: 3), replacementRange: textRangeNotFound)
        T.expectEqual(client.text, "anihb")
        T.expectEqual(client.markedRange(), NSRange(location: 1, length: 3))
        client.insertText("你", replacementRange: textRangeNotFound)
        T.expectEqual(client.text, "a你b")
        T.expectEqual(client.markedRange().location, NSNotFound)
        T.expectEqual(client.selectedRange(), NSRange(location: 2, length: 0))
    }

    T.test("fake client: caret variants after setMarkedText") {
        let trace = EventTrace()
        let inside = FakeTextClient(trace: trace)
        inside.setMarkedText(marked("nihao", cursor: 2), replacementRange: textRangeNotFound)
        T.expectEqual(inside.selectedRange(), NSRange(location: 2, length: 0))
        let atEnd = FakeTextClient(trace: trace)
        atEnd.caretReport = .atEndOfMarked
        atEnd.setMarkedText(marked("nihao", cursor: 2), replacementRange: textRangeNotFound)
        T.expectEqual(atEnd.selectedRange(), NSRange(location: 5, length: 0))
    }

    T.test("fake client: clearMarkedText removes the text, does not insert") {
        let trace = EventTrace()
        let client = FakeTextClient(trace: trace, text: "ab", caret: 1)
        client.setMarkedText(marked("ni", cursor: 2), replacementRange: textRangeNotFound)
        client.clearMarkedText()
        T.expectEqual(client.text, "ab")
        T.expectEqual(client.markedRange().location, NSNotFound)
        T.expectEqual(client.selectedRange(), NSRange(location: 1, length: 0))
    }

    T.test("fake client: UTF-16 positions with a non-BMP character") {
        let trace = EventTrace()
        let client = FakeTextClient(trace: trace)
        client.setMarkedText(marked("𠮷ni", cursor: 4), replacementRange: textRangeNotFound)
        T.expectEqual(client.markedRange(), NSRange(location: 0, length: 4))
        T.expectEqual(client.markedString, "𠮷ni")
        T.expectEqual(client.text(in: NSRange(location: 0, length: 2)), "𠮷")
        T.expectEqual(client.text(in: NSRange(location: 0, length: 9)), nil)
    }

    T.test("fake client: variants that do not tell, and the application dropping the marking") {
        let trace = EventTrace()
        let client = FakeTextClient(trace: trace)
        client.setMarkedText(marked("ni", cursor: 2), replacementRange: textRangeNotFound)
        client.tellsMarkedRange = false
        T.expectEqual(client.markedRange().length, NSNotFound)
        client.tellsMarkedRange = true
        client.tellsSelection = false
        T.expectEqual(client.selectedRange().location, NSNotFound)
        client.tellsSelection = true
        client.appDropsMarkedText()
        T.expectEqual(client.markedRange(), NSRange(location: NSNotFound, length: 0))
        T.expectEqual(client.text, "ni")
    }

    T.test("fake window: one handler owner at a time, a stranger cannot clear") {
        let trace = EventTrace()
        let window = FakeCandidateWindow(trace: trace)
        let first = NSObject(), second = NSObject()
        var received: [String] = []
        window.setHandlers(owner: first, onCandidateSelected: { received.append("first \($0)") },
                           onPageRequested: { _ in }, onGlobalCandidateSelected: { received.append("first g\($0)") },
                           onExpandedPanelAction: { _ in received.append("first panel") })
        window.setHandlers(owner: second, onCandidateSelected: { received.append("second \($0)") },
                           onPageRequested: { _ in }, onGlobalCandidateSelected: { received.append("second g\($0)") },
                           onExpandedPanelAction: { _ in received.append("second panel") })
        window.userClicksCandidate(3)
        window.userClicksPanelCell(globalIndex: 12)
        window.userUsesPanel(.stepNext)
        window.clearHandlers(owner: first)
        window.userClicksCandidate(4)
        window.clearHandlers(owner: second)
        T.expect(!window.userClicksCandidate(5))
        T.expect(!window.userClicksPanelCell(globalIndex: 13))
        T.expect(!window.userUsesPanel(.close))
        T.expectEqual(received, ["second 3", "second g12", "second panel", "second 4"])
    }

    T.test("fake session: key up echoes the composition, key down follows the script") {
        let trace = EventTrace()
        let session = FakeBridgeSession(id: 7, trace: trace)
        session.keyScript = [Reply.composing("ni", candidates: ["你"])]
        let down = session.processKey(EngineKey(virtualKey: 0x4E))
        T.expect(down.composing && down.eaten && down.status == .ok)
        let up = session.processKey(EngineKey(virtualKey: 0x4E, isKeyUp: true))
        T.expect(up.composing, "a key up carries the open composition")
        T.expectEqual(up.displayPreedit.text, "ni")
        T.expect(!up.eaten && up.commitText.isEmpty)
        let unscripted = session.processKey(EngineKey(virtualKey: 0x4F))
        T.expect(unscripted.composing && !unscripted.eaten, "an unscripted key is not handled")
    }

    T.test("fake session: commit gives the typed letters, clear drops them, end invalidates") {
        let trace = EventTrace()
        let session = FakeBridgeSession(id: 7, trace: trace)
        session.keyScript = [Reply.composing("ni'hao", candidates: ["你好"])]
        _ = session.processKey(EngineKey(virtualKey: 0x4E))
        let commit = session.commitComposition()
        T.expectEqual(commit.commitText, "nihao")
        T.expect(!commit.composing)
        session.keyScript = [Reply.composing("ni")]
        _ = session.processKey(EngineKey(virtualKey: 0x4E))
        let clear = session.clearComposition()
        T.expect(clear.commitText.isEmpty && !clear.composing && clear.status == .ok)
        session.end()
        T.expectEqual(session.processKey(EngineKey(virtualKey: 0x4E)).status, .invalidSession)
        T.expectEqual(session.status().status, .invalidSession)
    }

    T.test("fake session: switch states change like the engine's") {
        let trace = EventTrace()
        let session = FakeBridgeSession(id: 7, trace: trace)
        T.expect(session.toggleChinese().imeStatus.chineseMode == false)
        T.expect(session.toggleFullShape().imeStatus.fullShape)
        T.expect(session.togglePunctuation().imeStatus.chinesePunct == false)
        T.expectEqual(session.switchInputMode(.wubi).imeStatus.inputMode, .wubi)
        T.expectEqual(session.setPinyinStyle(.shuangpin).imeStatus.pinyinStyle, .shuangpin)
        T.expect(session.setPrivateInput(true))
    }

    T.test("fake session: a stale click answers staleCandidate") {
        let trace = EventTrace()
        let session = FakeBridgeSession(id: 7, trace: trace)
        session.keyScript = [Reply.composing("ni", candidates: ["你", "尼"], revision: 5)]
        _ = session.processKey(EngineKey(virtualKey: 0x4E))
        let stale = session.selectCandidate(index: 1, revision: 4)
        T.expectEqual(stale.status, .staleCandidate)
        T.expect(stale.commitText.isEmpty)
        let fine = session.selectCandidate(index: 1, revision: 5)
        T.expectEqual(fine.commitText, "尼")
    }

    T.test("scenario rig: pending script reaches a session made later") {
        let rig = ScenarioRig(activate: false)
        rig.sessions.pendingKeyScript = [Reply.composing("ni")]
        _ = rig.sessions.make()
        T.expectEqual(rig.sessions.last?.keyScript.count, 1)
    }

    T.test("style map: coverage and overlap are detected") {
        let ok = MarkedText(text: "你好ni", segments: [.init(range: NSRange(location: 0, length: 2), style: .converted),
                                                     .init(range: NSRange(location: 2, length: 2), style: .focused)],
                            cursor: 4)
        T.expectEqual(styleMap(ok), "ccff")
        let gap = MarkedText(text: "abc", segments: [.init(range: NSRange(location: 0, length: 1), style: .plain)],
                             cursor: 3)
        T.expectEqual(styleMap(gap), ".??")
        let overlap = MarkedText(text: "abc", segments: [.init(range: NSRange(location: 0, length: 2), style: .plain),
                                                        .init(range: NSRange(location: 1, length: 2), style: .focused)],
                                 cursor: 3)
        T.expectEqual(styleMap(overlap), "overlap")
    }
}
