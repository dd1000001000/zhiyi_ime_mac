// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Fakes of the candidate window and the state indicator: they record every call in the shared log
// and keep the state the adapter reads (`isVisible`, `displayedCandidateCount`). The window keeps
// the handlers the way the real one does: one owner at a time.

import CoreGraphics
import Foundation

@MainActor
final class FakeCandidateWindow: CandidateWindow {
    let log: CallLog

    private(set) var isVisible = false
    var frame: CGRect?
    var shownFrame: CGRect? { isVisible ? frame : nil }
    private(set) var displayedCandidateCount = 0
    /// What the window says it can draw (issue #69); a test sets it.
    var supportsExpandedPanel = false
    private(set) var lastContent: CandidateWindowContent?
    private(set) var lastShownRect: CGRect?
    private(set) var lastMovedRect: CGRect?
    private(set) var lastClientWindowLevel: Int?
    private(set) var showCount = 0
    private(set) var moveCount = 0
    private(set) var hideCount = 0
    private(set) var resetCount = 0
    private(set) var updateCount = 0

    private(set) var handlerOwner: AnyObject?
    private var onSelected: (@MainActor (Int) -> Void)?
    private var onPage: (@MainActor (CandidatePageDirection) -> Void)?
    private var onGlobal: (@MainActor (Int) -> Void)?
    private var onPanel: (@MainActor (ExpandedPanelAction) -> Void)?

    init(log: CallLog) { self.log = log }

    func update(_ content: CandidateWindowContent) {
        updateCount += 1
        lastContent = content
        // An open panel: the page's own row (row 0), as the real window counts it.
        displayedCandidateCount = content.expanded.map { $0.open ? $0.row0Count : content.page.items.count }
            ?? content.page.items.count
        log.record(.windowUpdate(content))
    }

    func show(caretRect: CGRect, clientWindowLevel: Int) {
        showCount += 1
        isVisible = true
        lastShownRect = caretRect
        lastClientWindowLevel = clientWindowLevel
        log.record(.windowShow(caretRect, clientWindowLevel))
    }

    func move(toCaretRect caretRect: CGRect) {
        moveCount += 1
        lastMovedRect = caretRect
        log.record(.windowMove(caretRect))
    }

    func hide() {
        hideCount += 1
        isVisible = false
        log.record(.windowHide)
    }

    func resetPlacement() {
        resetCount += 1
        log.record(.windowReset)
    }

    func setHandlers(owner: AnyObject,
                     onCandidateSelected: @escaping @MainActor (Int) -> Void,
                     onPageRequested: @escaping @MainActor (CandidatePageDirection) -> Void,
                     onGlobalCandidateSelected: @escaping @MainActor (Int) -> Void,
                     onExpandedPanelAction: @escaping @MainActor (ExpandedPanelAction) -> Void) {
        handlerOwner = owner
        onSelected = onCandidateSelected
        onPage = onPageRequested
        onGlobal = onGlobalCandidateSelected
        onPanel = onExpandedPanelAction
        log.record(.windowSetHandlers)
    }

    func clearHandlers(owner: AnyObject) {
        log.record(.windowClearHandlers)
        guard handlerOwner === owner else { return }
        handlerOwner = nil
        onSelected = nil
        onPage = nil
        onGlobal = nil
        onPanel = nil
    }

    // The user clicks in the window: goes to whoever owns the handlers now.
    func userClicksCandidate(_ index: Int) { onSelected?(index) }
    func userClicksPageButton(_ direction: CandidatePageDirection) { onPage?(direction) }
    func userClicksPanelCell(globalIndex: Int) { onGlobal?(globalIndex) }
    func userUsesPanel(_ action: ExpandedPanelAction) { onPanel?(action) }
    var hasHandlers: Bool { onSelected != nil }
}

@MainActor
final class FakeStatusIndicator: StatusIndicator {
    let log: CallLog
    private(set) var shown: [(text: String, rect: CGRect, level: Int)] = []
    private(set) var hideCount = 0

    init(log: CallLog) { self.log = log }

    func show(_ text: String, caretRect: CGRect, clientWindowLevel: Int) {
        shown.append((text, caretRect, clientWindowLevel))
        log.record(.indicatorShow(text, caretRect, clientWindowLevel))
    }

    private(set) var durations: [TimeInterval] = []
    func showLanguage(_ language: Language, caretRect: CGRect, clientWindowLevel: Int, duration: TimeInterval) {
        durations.append(duration)
        show(LanguageNoticeLook.text(language), caretRect: caretRect, clientWindowLevel: clientWindowLevel)
    }

    func hide() {
        hideCount += 1
        log.record(.indicatorHide)
    }

    var texts: [String] { shown.map { $0.text } }
}
