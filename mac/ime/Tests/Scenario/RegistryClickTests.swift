// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Two controllers at once (the registry), clicks and paging from the candidate window.

import CoreGraphics
import Foundation

@MainActor
func registerRegistryTests() {
    typealias T = TestKit

    /// A second adapter with its own session factory and its own client.
    struct Second {
        let adapter: InputAdapter
        let sessions: FakeSessionFactory
        let client: FakeTextClient
    }
    func second(_ rig: ScenarioRig) -> Second {
        let factory = FakeSessionFactory(trace: rig.trace)
        return Second(adapter: rig.makeAdapter(factory: factory), sessions: factory, client: rig.makeClient("B"))
    }

    T.test("registry: claiming makes the adapter the active one") {
        let rig = ScenarioRig()
        T.expect(rig.registry.active === rig.adapter)
        let other = second(rig)
        other.adapter.activate(client: other.client)
        T.expect(rig.registry.active === other.adapter)
    }

    T.test("registry: the replaced adapter ends its composition in its own client and hides the window") {
        let rig = ScenarioRig()
        rig.type(KC.n, answer: Reply.composing("ni'hao", candidates: ["你好"]))
        let a = rig.session
        let other = second(rig)
        other.sessions.pendingKeyScript = [Reply.composing("x", candidates: ["叉"])]
        let mark = rig.trace.count
        T.expect(other.adapter.handleKeyDown(KeyInput(keyCode: KC.a), client: other.client),
                 "the key of the second application is its own")
        T.expect(rig.registry.active === other.adapter, "a key claims the registry without an activation")
        T.expect(rig.trace.calls(of: a.sessionID, since: mark).contains(.commit), "A's composition is ended")
        T.expectEqual(rig.client.text, "nihao", "committed as typed in A's own client")
        T.expectEqual(rig.client.markedRange().location, NSNotFound)
        T.expect(!rig.adapter.isComposing)
        T.expectEqual(other.client.markedString, "x", "B's composition is not touched by A's end")
        T.expect(rig.window.isVisible, "the window shows B's candidates")
        T.expectEqual(rig.window.lastContent?.page.items.map(\.text), ["叉"])
    }

    T.test("registry: the replaced adapter's window goes away when the new one shows none") {
        let rig = ScenarioRig()
        rig.startComposition("ni")
        T.expect(rig.window.isVisible)
        let other = second(rig)
        other.sessions.pendingKeyScript = [Reply.passThrough()]
        _ = other.adapter.handleKeyDown(KeyInput(keyCode: KC.a), client: other.client)
        T.expect(!rig.window.isVisible)
        T.expect(!rig.adapter.isComposing)
    }

    T.test("registry: the window's clicks go to the adapter that claimed it last") {
        let rig = ScenarioRig()
        rig.startComposition("ni", candidates: ["你", "尼"], revision: 3)
        let a = rig.session
        let other = second(rig)
        other.sessions.pendingKeyScript = [Reply.composing("x", candidates: ["叉", "插"], revision: 8)]
        _ = other.adapter.handleKeyDown(KeyInput(keyCode: KC.a), client: other.client)
        let b = other.sessions.last!
        let mark = rig.trace.count
        T.expect(rig.window.userClicksCandidate(1))
        T.expect(rig.trace.calls(of: b.sessionID, since: mark).contains(.select(index: 1, revision: 8)))
        T.expect(!rig.trace.calls(of: a.sessionID, since: mark).contains { if case .select = $0 { return true } else { return false } })
        T.expectEqual(other.client.text, "插")
    }

    T.test("registry: a late deactivate of the replaced adapter leaves the new owner alone") {
        let rig = ScenarioRig()
        rig.startComposition("ni")
        let other = second(rig)
        other.sessions.pendingKeyScript = [Reply.composing("x", candidates: ["叉"])]
        _ = other.adapter.handleKeyDown(KeyInput(keyCode: KC.a), client: other.client)
        // The system tells the first controller it is deactivated after the second one was used.
        rig.adapter.deactivate(client: rig.client)
        T.expect(rig.registry.active === other.adapter)
        T.expect(rig.window.handlerOwner === other.adapter)
        T.expect(rig.window.isVisible, "the window of the new owner stays")
        T.expectEqual(other.client.markedString, "x")
    }

    T.test("registry: the second activation after a deactivation takes the window back") {
        let rig = ScenarioRig()
        rig.adapter.deactivate(client: rig.client)
        T.expect(rig.registry.active == nil)
        rig.adapter.activate(client: rig.client)
        T.expect(rig.registry.active === rig.adapter)
        T.expect(rig.window.handlerOwner === rig.adapter)
    }

    T.test("registry: claiming twice does not yield the adapter to itself") {
        let rig = ScenarioRig()
        rig.startComposition("ni")
        let mark = rig.trace.count
        rig.registry.claim(rig.adapter)
        rig.registry.claim(rig.adapter)
        T.expect(rig.adapter.isComposing)
        T.expectEqual(rig.client.markedString, "ni")
        T.expect(!rig.trace.calls(since: mark).contains(.commit))
    }

    T.test("registry: release counts only for the active adapter, and the reference is weak") {
        let rig = ScenarioRig(activate: false)
        let registry = ActiveAdapterRegistry()
        @MainActor func make() -> InputAdapter {
            InputAdapter(sessionFactory: rig.sessions.factory, window: rig.window, indicator: rig.indicator,
                         registry: registry, settings: { AdapterSettings() })
        }
        var first: InputAdapter? = make()
        let other = make()
        registry.claim(first!)
        T.expect(registry.active === first)
        registry.release(other)
        T.expect(registry.active === first, "another adapter cannot release it")
        registry.release(first!)
        T.expect(registry.active == nil)
        registry.claim(first!)
        first = nil
        T.expect(registry.active == nil, "the registry does not keep an adapter alive")
    }
}

@MainActor
func registerCandidateClickTests() {
    typealias T = TestKit

    T.test("click: the index and the revision of the page shown go to the engine, the answer is applied") {
        let rig = ScenarioRig()
        rig.startComposition("ni", candidates: ["你", "尼", "泥"], revision: 7)
        let mark = rig.trace.count
        T.expect(rig.window.userClicksCandidate(2))
        T.expect(rig.trace.calls(since: mark).contains(.select(index: 2, revision: 7)))
        T.expectEqual(rig.client.text, "泥")
        T.expect(!rig.adapter.isComposing)
        T.expect(!rig.window.isVisible)
    }

    T.test("click: the adapter's own entry point does the same") {
        let rig = ScenarioRig()
        rig.startComposition("ni", candidates: ["你", "尼"], revision: 4)
        let mark = rig.trace.count
        rig.adapter.candidateClicked(index: 1)
        T.expect(rig.trace.calls(since: mark).contains(.select(index: 1, revision: 4)))
        T.expectEqual(rig.client.text, "尼")
    }

    T.test("click: the revision follows the page of the last answer") {
        let rig = ScenarioRig()
        rig.startComposition("ni", candidates: ["你"], revision: 1)
        rig.type(KC.h, answer: Reply.composing("nih", candidates: ["你好", "泥好"], revision: 2))
        let mark = rig.trace.count
        rig.window.userClicksCandidate(1)
        T.expect(rig.trace.calls(since: mark).contains(.select(index: 1, revision: 2)))
    }

    T.test("click: a stale page: the engine's page is shown, nothing is picked") {
        let rig = ScenarioRig()
        rig.startComposition("ni", candidates: ["你", "尼"], revision: 7)
        rig.session.onSelect = { _, _ in
            var out = Reply.composing("ni", candidates: ["新一", "新二"], revision: 9)
            out.status = .staleCandidate
            return out
        }
        let mark = rig.trace.count
        rig.window.userClicksCandidate(0)
        T.expectEqual(rig.trace.insertedTexts(since: mark), [], "nothing is picked")
        T.expectEqual(rig.window.lastContent?.page.items.map(\.text), ["新一", "新二"], "the new page is shown")
        T.expect(rig.adapter.isComposing)
        T.expect(rig.window.isVisible)
        T.expectEqual(rig.client.markedString, "ni", "the composition stays")
        // The next click carries the new revision.
        var revisions: [UInt64] = []
        rig.session.onSelect = { _, revision in
            revisions.append(revision)
            return nil
        }
        rig.window.userClicksCandidate(1)
        T.expectEqual(revisions, [9])
    }

    T.test("click: a click that leaves a composition (segmented selection) updates the marked text") {
        let rig = ScenarioRig()
        rig.startComposition("nihao", candidates: ["你", "尼"], revision: 1)
        rig.session.onSelect = { _, _ in
            Reply.composing("你hao", converted: 1, focus: 1..<4, candidates: ["好"], revision: 2)
        }
        rig.window.userClicksCandidate(0)
        T.expectEqual(rig.client.markedString, "你hao")
        T.expectEqual(styleMap(rig.trace.markedTexts().last!), "cfff")
        T.expect(rig.adapter.isComposing)
    }

    T.test("click: with nothing open, a click changes nothing") {
        // The window is hidden then, so a click can only be a late one. Whether the adapter asks
        // the engine anyway is not specified; the field must stay as it is.
        let rig = ScenarioRig(text: "abc")
        let mark = rig.trace.count
        rig.adapter.candidateClicked(index: 0)
        T.expectEqual(rig.trace.insertedTexts(since: mark), [])
        T.expectEqual(rig.client.text, "abc")
        T.expect(!rig.adapter.isComposing)
        T.expect(!rig.window.isVisible)
    }

    T.test("paging: the page buttons are the Page Up / Page Down keys with the window visible") {
        let rig = ScenarioRig()
        rig.startComposition("ni", candidates: ["你", "尼", "泥"])
        var mark = rig.trace.count
        T.expect(rig.window.userClicksPage(.next))
        var down = rig.trace.keys(since: mark).filter { !$0.isKeyUp }
        T.expectEqual(down.map(\.virtualKey), [VK.next])
        T.expectEqual(down.first?.candidateWindowVisible, true)
        T.expectEqual(down.first?.visibleCandidateCount, 3)
        mark = rig.trace.count
        rig.adapter.pageRequested(.previous)
        down = rig.trace.keys(since: mark).filter { !$0.isKeyUp }
        T.expectEqual(down.map(\.virtualKey), [VK.prior])
    }

    T.test("paging: the new page of the answer is shown") {
        let rig = ScenarioRig()
        rig.startComposition("ni", candidates: ["你", "尼"])
        var page2 = Reply.composing("ni", candidates: ["拟", "逆", "腻"], revision: 2)
        page2.page.pageCurrent = 2
        page2.page.pageTotal = 2
        rig.session.keyScript = [page2]
        rig.window.userClicksPage(.next)
        T.expectEqual(rig.window.lastContent?.page.items.map(\.text), ["拟", "逆", "腻"])
        T.expectEqual(rig.window.lastContent?.pageCurrent, 2)
    }
    /// A composing answer with an open expanded panel (issue #69): three cells on the bar, two more.
    func withPanel(_ revision: UInt64) -> KeyOutput {
        var out = Reply.composing("ni", candidates: ["你", "尼", "泥"], revision: revision)
        var view = ExpandedPanelInput()
        view.candidateRevision = revision
        view.allowed = true
        view.expandable = true
        view.open = true
        view.columns = 3
        view.row0Count = 3
        view.highlighted = 3
        view.cells = ["你", "尼", "泥", "呢", "妮"].map { CandidateItem(text: $0) }
        view.places = (0..<5).map { ExpandedCellPlace(row: $0 / 3, column: $0 % 3) }
        out.expanded = view
        return out
    }

    T.test("panel: a cell click goes to the adapter that claimed the window last, with its revision") {
        let rig = ScenarioRig()
        rig.type(KC.n, answer: withPanel(3))
        let a = rig.session
        let factory = FakeSessionFactory(trace: rig.trace)
        let otherAdapter = rig.makeAdapter(factory: factory)
        let otherClient = rig.makeClient("B")
        factory.pendingKeyScript = [withPanel(8)]
        _ = otherAdapter.handleKeyDown(KeyInput(keyCode: KC.a), client: otherClient)
        let b = factory.last!
        let mark = rig.trace.count
        T.expect(rig.window.userClicksPanelCell(globalIndex: 4))
        T.expect(rig.trace.calls(of: b.sessionID, since: mark).contains(.selectGlobal(index: 4, revision: 8)))
        T.expect(!rig.trace.calls(of: a.sessionID, since: mark).contains { if case .selectGlobal = $0 { return true } else { return false } })
        T.expectEqual(otherClient.text, "妮")
        T.expect(!rig.window.isVisible)
    }

    T.test("panel: the button goes to the engine with the bar's count, and its answer is drawn") {
        let rig = ScenarioRig()
        rig.window.supportsExpandedPanel = true
        rig.type(KC.n, answer: withPanel(2))
        var closed = withPanel(2)
        closed.expanded?.open = false
        rig.session.onPanelAction = { action in action == .close ? closed : nil }
        let mark = rig.trace.count
        T.expect(rig.window.userUsesPanel(.close))
        T.expect(rig.trace.calls(of: rig.session.sessionID, since: mark)
            .contains(.expandedPanel(.close, visible: true, count: 3, supported: true)))
        T.expectEqual(rig.window.lastContent?.expanded?.open, false)
        T.expectEqual(rig.client.markedString, "ni", "the composition stays")
    }
}

