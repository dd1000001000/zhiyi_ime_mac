// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Recording fakes of the candidate window and the state indicator. The window keeps the same
// handler-owner rule as the real panel: one owner at a time, a later setHandlers replaces the
// earlier, clearHandlers only counts when it comes from the current owner.

import CoreGraphics
import Foundation

@MainActor
final class FakeCandidateWindow: CandidateWindow {
    let trace: EventTrace
    private(set) var isVisible = false
    private(set) var displayedCandidateCount = 0
    /// What the window says it can draw (issue #69); a test sets it.
    var supportsExpandedPanel = false
    private(set) var lastContent: CandidateWindowContent?
    private(set) var lastCaretRect: CGRect?
    private(set) var lastWindowLevel: Int?
    private(set) var hideCount = 0
    private(set) var showCount = 0
    private(set) var moveCount = 0
    private(set) var resetCount = 0
    /// Weak, like a window that does not keep its owner alive.
    private(set) weak var handlerOwner: AnyObject?
    private var onCandidateSelected: (@MainActor (Int) -> Void)?
    private var onPageRequested: (@MainActor (CandidatePageDirection) -> Void)?
    private var onGlobalCandidateSelected: (@MainActor (Int) -> Void)?
    private var onExpandedPanelAction: (@MainActor (ExpandedPanelAction) -> Void)?

    init(trace: EventTrace) { self.trace = trace }

    func update(_ content: CandidateWindowContent) {
        trace.add(.windowUpdate(content))
        lastContent = content
        // An open panel: the page's own row (row 0), as the real window counts it.
        displayedCandidateCount = content.expanded.map { $0.open ? $0.row0Count : content.page.items.count }
            ?? content.page.items.count
    }

    func show(caretRect: CGRect, clientWindowLevel: Int) {
        trace.add(.windowShow(caretRect, level: clientWindowLevel))
        showCount += 1
        isVisible = true
        lastCaretRect = caretRect
        lastWindowLevel = clientWindowLevel
    }

    func move(toCaretRect caretRect: CGRect) {
        trace.add(.windowMove(caretRect))
        moveCount += 1
        lastCaretRect = caretRect
    }

    func hide() {
        trace.add(.windowHide)
        hideCount += 1
        isVisible = false
    }

    func resetPlacement() {
        trace.add(.windowResetPlacement)
        resetCount += 1
    }

    func setHandlers(owner: AnyObject,
                     onCandidateSelected: @escaping @MainActor (Int) -> Void,
                     onPageRequested: @escaping @MainActor (CandidatePageDirection) -> Void,
                     onGlobalCandidateSelected: @escaping @MainActor (Int) -> Void,
                     onExpandedPanelAction: @escaping @MainActor (ExpandedPanelAction) -> Void) {
        trace.add(.windowSetHandlers)
        handlerOwner = owner
        self.onCandidateSelected = onCandidateSelected
        self.onPageRequested = onPageRequested
        self.onGlobalCandidateSelected = onGlobalCandidateSelected
        self.onExpandedPanelAction = onExpandedPanelAction
    }

    func clearHandlers(owner: AnyObject) {
        trace.add(.windowClearHandlers)
        guard handlerOwner === owner else { return }
        handlerOwner = nil
        onCandidateSelected = nil
        onPageRequested = nil
        onGlobalCandidateSelected = nil
        onExpandedPanelAction = nil
    }

    // MARK: The user clicks the window

    /// Returns false when nobody listens.
    @discardableResult
    func userClicksCandidate(_ index: Int) -> Bool {
        guard let handler = onCandidateSelected else { return false }
        handler(index)
        return true
    }

    @discardableResult
    func userClicksPage(_ direction: CandidatePageDirection) -> Bool {
        guard let handler = onPageRequested else { return false }
        handler(direction)
        return true
    }

    /// A click on a cell of the expanded panel after the page (its global index).
    @discardableResult
    func userClicksPanelCell(globalIndex: Int) -> Bool {
        guard let handler = onGlobalCandidateSelected else { return false }
        handler(globalIndex)
        return true
    }

    /// The panel's button, or a wheel step over the open panel.
    @discardableResult
    func userUsesPanel(_ action: ExpandedPanelAction) -> Bool {
        guard let handler = onExpandedPanelAction else { return false }
        handler(action)
        return true
    }

    var hasHandlers: Bool { onCandidateSelected != nil }
}

@MainActor
final class FakeStatusIndicator: StatusIndicator {
    let trace: EventTrace
    private(set) var shown: [(text: String, caretRect: CGRect, level: Int)] = []
    private(set) var hideCount = 0

    init(trace: EventTrace) { self.trace = trace }

    func show(_ text: String, caretRect: CGRect, clientWindowLevel: Int) {
        trace.add(.indicatorShow(text, caretRect, level: clientWindowLevel))
        shown.append((text, caretRect, clientWindowLevel))
    }

    func showLanguage(_ language: Language, caretRect: CGRect, clientWindowLevel: Int, duration: TimeInterval) {
        show(LanguageNoticeLook.text(language), caretRect: caretRect, clientWindowLevel: clientWindowLevel)
    }

    func hide() {
        trace.add(.indicatorHide)
        hideCount += 1
    }

    var texts: [String] { shown.map(\.text) }
}
