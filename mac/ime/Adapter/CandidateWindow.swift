// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// CONTRACT FILE. What the adapter needs of the candidate window and of the state
// indicator. The real ones are App/ extensions over `CandidatePanel` (mac/candidate/Sources/
// AppKit) and the indicator panel; tests use fakes that record the calls.
//
// One candidate window serves the whole process (a single NSPanel); the active adapter owns it
// (`setHandlers`), and a new owner replaces the old one. No AppKit here.

import CoreGraphics
import Foundation

/// What the candidate window shows (the arguments of CandidatePanel.update).
struct CandidateWindowContent: Equatable {
    var page: CandidatePageInput
    var pageCurrent = 1
    var pageTotal = 1
    /// The preedit line inside the window (UTF-8 byte offsets, as PreeditInput has them), nil for
    /// none. Shown when the engine has no candidates, or in the popup preedit modes.
    var preedit: PreeditInput?
    var letterLabels = false
    /// The aux code typed matches nothing: the candidates are greyed and none is highlighted.
    var auxError = false
    /// Issue #69: the expanded panel of the horizontal layout as the engine describes it (the
    /// closed bar's button too); nil when the panel is off for the session, and for next words.
    var expanded: ExpandedPanelInput?
    /// The line of 混输, in place of the preedit line; `page` then holds the words of its group.
    var mixed: CandidateMixedView?

    init(page: CandidatePageInput, pageCurrent: Int = 1, pageTotal: Int = 1,
         preedit: PreeditInput? = nil, letterLabels: Bool = false, auxError: Bool = false,
         expanded: ExpandedPanelInput? = nil, mixed: CandidateMixedView? = nil) {
        self.page = page
        self.pageCurrent = pageCurrent
        self.pageTotal = pageTotal
        self.preedit = preedit
        self.letterLabels = letterLabels
        self.auxError = auxError
        self.expanded = expanded
        self.mixed = mixed
    }
}

@MainActor
protocol CandidateWindow: AnyObject {
    var isVisible: Bool { get }
    /// Where the window is, in screen coordinates; nil when it is not shown or does not tell.
    var shownFrame: CGRect? { get }
    /// The number of candidates the last `update` put on the window (what the engine is told as
    /// the visible candidate count while the window is shown). While the expanded panel is open it
    /// stays the count of row 0, the page's own row (the panel's `row0Count`), never the cells of
    /// the grid under it.
    var displayedCandidateCount: Int { get }
    /// Issue #69: the window draws the expanded panel of the horizontal layout (and sends its
    /// clicks, button and wheel steps back). A fixed property of the window, not of what it shows
    /// now: the engine is told it with every key down, the first key of a composition (window not
    /// yet shown) included, so that the closed bar keeps the button's room from the start (#81).
    var supportsExpandedPanel: Bool { get }

    /// Sets what is shown and resizes the window; moves a visible window so that it stays by the
    /// caret. Shows nothing by itself.
    func update(_ content: CandidateWindowContent)
    /// Shows the window by the caret. `caretRect`: screen coordinates, y up (what
    /// IMKTextInput gives); `clientWindowLevel`: the application window's level, the panel goes
    /// one above it.
    func show(caretRect: CGRect, clientWindowLevel: Int)
    /// Follows the caret of a visible window.
    func move(toCaretRect caretRect: CGRect)
    func hide()
    /// A new input context: forget above / below.
    func resetPlacement()

    /// The window reports a click on a candidate (its index on the page) and a click on a page
    /// button to `owner`'s handlers; with the expanded panel also a click on a cell after the page
    /// (its global index) and the panel's button or a wheel step over the open panel. One owner at
    /// a time: a later call replaces the earlier.
    func setHandlers(owner: AnyObject,
                     onCandidateSelected: @escaping @MainActor (Int) -> Void,
                     onPageRequested: @escaping @MainActor (CandidatePageDirection) -> Void,
                     onGlobalCandidateSelected: @escaping @MainActor (Int) -> Void,
                     onExpandedPanelAction: @escaping @MainActor (ExpandedPanelAction) -> Void)
    /// Removes the handlers when `owner` is the current owner; otherwise does nothing.
    func clearHandlers(owner: AnyObject)
}

extension CandidateWindow {
    var shownFrame: CGRect? { nil }
}

/// The small panel by the caret: the language just switched to (LanguageNotice.swift), and once that
/// Zhiyi failed to start.
@MainActor
protocol StatusIndicator: AnyObject {
    /// Shows `text` by the caret and removes it by itself after a moment (about 0.8 s); a call
    /// while it shows replaces the text and restarts the time.
    func show(_ text: String, caretRect: CGRect, clientWindowLevel: Int)
    /// The same for the language switched to, for `duration` seconds and in its own look.
    func showLanguage(_ language: Language, caretRect: CGRect, clientWindowLevel: Int, duration: TimeInterval)
    func hide()
}
