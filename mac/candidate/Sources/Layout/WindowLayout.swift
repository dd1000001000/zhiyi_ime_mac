// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The whole candidate window: preedit line, candidate rows (or the expanded panel), page buttons,
// the panel's button and scroll bar, border and the window size, and what a point in it means
// (hover, click). Port of CandidateWindow::update_content and rebuild_render_context in
// ui/src/candidate_window.cc (Windows 1.8.3; the line of 混输: 1.9.3), without any window.

import CoreGraphics
import Foundation

/// What the pointer is over, or what a click does.
enum CandidateHit: Equatable {
    case none
    case candidate(Int)  // CandidateRow.index
    case previousPage
    case nextPage
    /// Issue #69: the expanded panel's open / close button.
    case expandButton
    /// Issue #69: a click on a cell of the expanded panel after the page (its global index);
    /// `clickAction` only (the hover of such a cell is `.candidate` with its place in the rows).
    case globalCandidate(Int)
    /// 混输: a group of the sentence (its place in `CandidateMixedView.groups`).
    case mixedGroup(Int)
}

enum CandidatePageDirection: Equatable {
    case previous
    case next
}

/// Everything that decides the look of one frame of the candidate window.
struct CandidateWindowInput {
    var page: CandidatePageInput
    /// The page the user is on and how many pages there are (1 when only this one is known).
    /// The window shows its buttons when there is more than one page.
    var pageCurrent = 1
    var pageTotal = 1
    var preedit: PreeditInput?
    /// V mode: the labels are letters.
    var letterLabels = false
    /// The aux code typed matches nothing: the candidates are greyed and none is highlighted.
    var auxError = false
    /// A skin's picture at the left of the preedit line.
    var preeditIcon: PreeditIconMetrics?
    /// The width of the visible area of the screen the window is on, for the width limit; <= 0
    /// when unknown.
    var screenWidth: CGFloat = 0
    /// Horizontal learning mode: the lines of translations under the candidates the window has
    /// shown since it was shown (they never shrink while it shows). The layout keeps at least one
    /// when the style is in learning mode.
    var minGlossLines = 0
    /// Issue #69: the expanded panel as the engine describes it; nil without one.
    var expanded: ExpandedPanelInput?
    /// What the window keeps while the panel stays open on this page (`CandidateWindowMemory`):
    /// its width (0: the first frame), its grid rows (0: as many as the engine assumes), the first
    /// row of the last frame (-1: none) and the gloss band's lines.
    var expandedPanelWidth: CGFloat = 0
    var expandedGridRows = 0
    var expandedFirstRow = -1
    var minExpandedGlossLines = 0
    /// 混输: the line above the page, in place of the preedit; ignored unless it is open.
    var mixed: CandidateMixedView?
    var mixedTexts = CandidateMixedTexts()
    /// The width the window keeps until the line ends (`CandidateWindowMemory`).
    var minMixedWidth: CGFloat = 0

    init(page: CandidatePageInput, pageCurrent: Int = 1, pageTotal: Int = 1,
         preedit: PreeditInput? = nil, letterLabels: Bool = false, screenWidth: CGFloat = 0,
         auxError: Bool = false, preeditIcon: PreeditIconMetrics? = nil,
         expanded: ExpandedPanelInput? = nil) {
        self.page = page
        self.pageCurrent = pageCurrent
        self.pageTotal = pageTotal
        self.preedit = preedit
        self.letterLabels = letterLabels
        self.screenWidth = screenWidth
        self.auxError = auxError
        self.preeditIcon = preeditIcon
        self.expanded = expanded
    }

    /// Whether the expanded panel is drawn open: horizontal, the view open with columns and the page
    /// having candidates, and the view made for this page (it is drawn on its own page only).
    func expandedPanelOpens(_ style: CandidateStyle) -> Bool {
        guard style.orientation == .horizontal, let view = expanded else { return false }
        return view.open && view.columns > 0 && !page.items.isEmpty && view.row0Offset == page.pageOffset
    }
}

/// The result: sizes and rectangles in window content coordinates (origin top left, y down).
struct CandidateWindowLayout: Equatable {
    var rows: [CandidateRow] = []
    /// The size of the window, border included.
    var size: CGSize = .zero
    var rowHeight: CGFloat = 0
    var config = LayoutConfig()
    var orientation = CandidateOrientation.vertical

    var preedit: PreeditGeometry?
    var preeditText: String = ""
    var preeditCursor = 0
    /// 混输: the line above the rows; there is no `preedit` then.
    var mixed: CandidateMixedLayout?

    var highlighted = -1
    /// The aux code matches nothing: the candidates are drawn greyed.
    var candidatesGreyed = false
    var pageCurrent = 1
    /// The page count after the engine's extent was taken into account (a page of unknown end
    /// counts one more).
    var pageTotal = 1
    var previousButtonRect: CGRect = .zero
    var nextButtonRect: CGRect = .zero

    /// The candidates of the page the window shows (what the engine is told is visible): the rows
    /// of the closed window, the page's row of the open panel whether it is scrolled into view or
    /// not.
    var row0Count = 0
    /// Issue #69: the expanded panel is drawn open (`rows` are its cells).
    var expandedOpen = false
    /// The panel's button: closed, after the page buttons (or the last candidate) when the panel
    /// can open; open, at the top of the right column. Zero: none.
    var expandButtonRect: CGRect = .zero
    /// The button closes the panel (drawn as an up arrow).
    var expandButtonOpen = false
    /// The panel's scroll bar; a zero track: none.
    var scrollbarTrackRect: CGRect = .zero
    var scrollbarThumbRect: CGRect = .zero
    /// The open panel's numbers, kept by the window while it stays open: its width, its grid rows,
    /// the first row shown, what one more grid row adds to the height.
    var panelWidth: CGFloat = 0
    var gridRows = 0
    var firstRow = 0
    var gridRowPitch: CGFloat = 0
    /// The lines of translations: under the candidates (closed, horizontal) or in the open panel's
    /// band.
    var glossLines = 0

    var isEmpty: Bool { rows.isEmpty && preedit == nil && mixed == nil }

    var showsPageButtons: Bool { pageTotal > 1 && !rows.isEmpty }

    /// What the pointer is over at `point`. The page buttons count even when they are
    /// disabled (at the first and last page); the drawing greys them out.
    func hit(at point: CGPoint) -> CandidateHit {
        if expandButtonRect.contains(point) { return .expandButton }
        if previousButtonRect.contains(point) { return .previousPage }
        if nextButtonRect.contains(point) { return .nextPage }
        for row in rows where row.highlightRect.contains(point) { return .candidate(row.index) }
        return mixedGroup(at: point)
    }

    /// What a click at `point` does: the panel's button, a page button only when there is a page in
    /// that direction, then the candidate under the point (a cell of the panel after the page by its
    /// global index). `.none` when it does nothing.
    func clickAction(at point: CGPoint) -> CandidateHit {
        if rows.isEmpty { return mixedGroup(at: point) }
        if expandButtonRect.contains(point) { return .expandButton }
        if previousButtonRect.contains(point) && canPage(.previous) { return .previousPage }
        if nextButtonRect.contains(point) && canPage(.next) { return .nextPage }
        for row in rows where row.highlightRect.contains(point) {
            if let global = row.globalIndex { return .globalCandidate(global) }
            return .candidate(row.index)
        }
        return mixedGroup(at: point)
    }

    private func mixedGroup(at point: CGPoint) -> CandidateHit {
        mixed?.group(at: point).map { .mixedGroup($0) } ?? .none
    }

    /// What a click on the panel's button asks for.
    var expandButtonAction: ExpandedPanelAction { expandButtonOpen ? .close : .open }

    /// The rectangle to redraw when the hover changes from or to `hit`.
    func rect(for hit: CandidateHit) -> CGRect {
        switch hit {
        case .none, .mixedGroup: return .zero  // a group does not change under the pointer
        case .previousPage: return previousButtonRect
        case .nextPage: return nextButtonRect
        case .expandButton: return expandButtonRect
        case .candidate(let index): return rows.first(where: { $0.index == index })?.highlightRect ?? .zero
        case .globalCandidate(let global):
            return rows.first(where: { $0.globalIndex == global })?.highlightRect ?? .zero
        }
    }
}

/// Lays out the whole window. Pure: all text measurement goes through `measurer`.
func calculateCandidateWindowLayout(_ input: CandidateWindowInput, style: CandidateStyle,
                                    theme: Theme, measurer base: TextMeasuring) -> CandidateWindowLayout {
    let m = RoundedMeasurer(base: base)
    let cfg = style.layout.resolved(forScreenWidth: input.screenWidth)
    let items = input.page.items
    var pageTotal = input.pageTotal
    let horizontal = style.orientation == .horizontal
    // Horizontal learning mode: the translations' lines never shrink while the window shows, and
    // one is kept from the start, so typing does not make the window jump.
    let minGlossLines = max(input.minGlossLines, style.learningMode ? 1 : 0)
    // Issue #69: the expanded panel (horizontal only), drawn on its own page.
    let expandedOpen = input.expandedPanelOpens(style)
    let view = input.expanded ?? ExpandedPanelInput()
    // The closed bar keeps the button's room while the panel is on for the session, drawn or not
    // (expandable), so the bar's width never depends on it (#81).
    let expandButtonWidth = horizontal && (expandedOpen || view.allowed || view.expandable)
        ? expandedButtonWidth() : 0
    var expanded = ExpandedLayoutResult()

    func rowsLayout(pageTotal: Int) -> CandidateLayoutResult {
        if expandedOpen {
            var request = ExpandedLayoutRequest(row0: items, view: view)
            request.fontName = style.fontName
            request.fontSize = style.fontSize
            request.config = cfg
            request.letterLabels = input.letterLabels
            request.typeScale = theme.typeScale
            request.minGlossLines = max(minGlossLines, input.minExpandedGlossLines)
            request.pageTotal = pageTotal
            request.panelWidth = input.expandedPanelWidth
            request.gridRows = input.expandedGridRows > 0 ? input.expandedGridRows
                : ExpandedPanelLimits.visibleGridRows
            // The engine scrolls for the rows it assumes; with fewer the window scrolls itself.
            request.firstRow = request.gridRows < ExpandedPanelLimits.visibleGridRows && input.expandedFirstRow >= 0
                ? input.expandedFirstRow : view.scrollRow
            expanded = calculateExpandedLayout(request, measurer: base)
            return CandidateLayoutResult(rows: expanded.rows, width: expanded.width, height: expanded.height,
                                         rowHeight: expanded.rowHeight, glossLines: expanded.glossLines)
        }
        switch style.orientation {
        case .horizontal:
            return calculateHorizontalLayout(items: items, fontName: style.fontName,
                                             fontSize: style.fontSize, config: cfg,
                                             pageTotal: pageTotal, letterLabels: input.letterLabels,
                                             typeScale: theme.typeScale, minGlossLines: minGlossLines,
                                             expandButtonWidth: expandButtonWidth, measurer: base)
        case .vertical:
            return calculateVerticalLayout(items: items, fontName: style.fontName,
                                           fontSize: style.fontSize, config: cfg,
                                           letterLabels: input.letterLabels,
                                           typeScale: theme.typeScale, measurer: base)
        }
    }
    var lr = rowsLayout(pageTotal: pageTotal)

    // The engine may know of more candidates than this page shows: then there is a next page,
    // and the buttons (and the room for them) appear or go.
    let extent = input.page.extent
    if extent.knownCount > 0 || extent.state != .exhausted {
        let visible = expandedOpen ? expanded.row0Count : lr.rows.count
        let hasNext = extent.mayContinue(returnedEnd: input.page.pageOffset + visible)
        let adjusted = input.pageCurrent + (hasNext ? 1 : 0)
        let navigationVisibilityChanged = (pageTotal > 1) != (adjusted > 1)
        pageTotal = adjusted
        if navigationVisibilityChanged { lr = rowsLayout(pageTotal: pageTotal) }
    }

    var layout = CandidateWindowLayout()
    layout.config = cfg
    layout.orientation = style.orientation
    layout.pageCurrent = input.pageCurrent
    // The open panel has no page buttons: it scrolls.
    layout.pageTotal = expandedOpen ? 1 : pageTotal
    if expandedOpen {
        // The panel's own highlight (the page's is row 0's).
        layout.highlighted = input.auxError ? -1 : expanded.highlighted
    } else {
        layout.highlighted = lr.rows.isEmpty || input.auxError ? -1 : input.page.highlighted
    }
    layout.candidatesGreyed = input.auxError && !lr.rows.isEmpty
    layout.expandedOpen = expandedOpen
    layout.row0Count = expandedOpen ? expanded.row0Count : lr.rows.count
    layout.glossLines = lr.glossLines
    if expandedOpen {
        layout.panelWidth = expanded.panelWidth
        layout.gridRows = expanded.gridRows
        layout.firstRow = expanded.firstRow
        layout.gridRowPitch = expanded.gridRowPitch
        layout.expandButtonRect = expanded.expandButtonRect
        layout.expandButtonOpen = true
        layout.scrollbarTrackRect = expanded.scrollbarTrackRect
        layout.scrollbarThumbRect = expanded.scrollbarThumbRect
    }

    // The list goes under the preedit or the line of 混输.
    func moveListDown(_ shift: CGFloat) {
        lr.rows = lr.rows.map { row in
            var moved = row
            moved.labelRect = row.labelRect.shiftedDown(shift)
            moved.textRect = row.textRect.shiftedDown(shift)
            moved.commentRect = row.commentRect.shiftedDown(shift)
            moved.highlightRect = row.highlightRect.shiftedDown(shift)
            moved.markRect = row.markRect.shiftedDown(shift)
            moved.glossRect = row.glossRect.shiftedDown(shift)
            return moved
        }
        layout.expandButtonRect = layout.expandButtonRect.shiftedDown(shift)
        layout.scrollbarTrackRect = layout.scrollbarTrackRect.shiftedDown(shift)
        layout.scrollbarThumbRect = layout.scrollbarThumbRect.shiftedDown(shift)
    }

    let mixedView = input.mixed.flatMap { $0.open ? $0 : nil }
    if let mixedView {
        var request = CandidateMixedRequest(
            view: mixedView, texts: input.mixedTexts, config: cfg,
            font: FontSpec(name: style.fontName, typographicPoints: style.fontSize),
            smallFont: FontSpec(name: theme.fontName, typographicPoints: theme.preeditFontSize))
        var kept = input.minMixedWidth
        if input.screenWidth > 0 { kept = min(kept, input.screenWidth - max(0, cfg.borderWidth) * 2) }
        request.minWidth = max(lr.width, kept)
        request.listBelow = !lr.rows.isEmpty
        let mixed = calculateMixedLayout(request, measurer: base)
        moveListDown(mixed.height)
        // The panel's button and scroll bar stay at the right edge under a line wider than the panel.
        let widened = mixed.width - lr.width
        for part in [\CandidateWindowLayout.expandButtonRect, \.scrollbarTrackRect, \.scrollbarThumbRect]
        where layout[keyPath: part] != .zero {
            layout[keyPath: part] = layout[keyPath: part].shiftedRight(widened)
        }
        lr.width = mixed.width
        lr.height = mixed.height + (request.listBelow ? lr.height : cfg.marginY * 2)
        layout.mixed = mixed
    }

    // The preedit line goes above the candidates.
    if mixedView == nil, let preedit = input.preedit, !preedit.text.isEmpty {
        let font = FontSpec(name: theme.fontName, typographicPoints: theme.preeditFontSize)
        let textHeight = m.lineHeight(font)
        let geometry = calculatePreeditGeometry(
            preedit, config: cfg, rowHeight: lr.rowHeight, textHeight: textHeight,
            currentWidth: lr.width, auxError: input.auxError, markAuxError: theme.highContrast,
            icon: input.preeditIcon, measure: { m.width($0, font) })
        let shift = geometry.contentHeight + cfg.spacing
        moveListDown(shift)
        lr.width = max(lr.width, geometry.requiredWidth)
        lr.rowHeight = lr.rowHeight > 0 ? lr.rowHeight : textHeight
        lr.height += shift
        layout.preedit = geometry
        layout.preeditText = preedit.text
        layout.preeditCursor = preedit.cursor
    }

    layout.rows = lr.rows
    layout.rowHeight = lr.rowHeight

    // The page buttons: after the last candidate in a horizontal layout, under the last row in
    // a vertical one.
    let nav = PageNavigationMetrics.standard
    if layout.pageTotal > 1, let last = lr.rows.last {
        let w = nav.buttonWidth
        if style.orientation == .vertical {
            let height = last.textRect.height
            let y = last.textRect.bottom
            let x = cfg.marginX
            layout.previousButtonRect = CGRect(left: x, top: y, right: x + w, bottom: y + height)
            layout.nextButtonRect = CGRect(left: x + w + nav.gap, top: y,
                                           right: x + w + nav.gap + w, bottom: y + height)
        } else {
            let height = last.highlightRect.height
            let y = last.highlightRect.top
            let x = last.highlightRect.right + nav.leadingGap
            layout.previousButtonRect = CGRect(left: x, top: y, right: x + w, bottom: y + height)
            layout.nextButtonRect = CGRect(left: x + w + nav.gap, top: y,
                                           right: x + w + nav.gap + w, bottom: y + height)
        }
    }
    // Issue #69: the closed bar's open button, after the page buttons (or the last candidate when
    // there are none), as tall as them.
    if !expandedOpen && view.expandable && horizontal, let last = lr.rows.last {
        var button: CGRect
        if layout.pageTotal > 1 {
            let next = layout.nextButtonRect
            button = CGRect(left: next.right + nav.gap, top: next.top, right: next.right + nav.gap, bottom: next.bottom)
        } else {
            let edge = last.highlightRect
            button = CGRect(left: edge.right + nav.leadingGap, top: edge.top, right: edge.right + nav.leadingGap,
                            bottom: edge.bottom)
        }
        layout.expandButtonRect = button.settingRight(button.left + expandedButtonWidth())
        layout.expandButtonOpen = false
    }
    if layout.expandButtonRect.right > lr.width {
        lr.width = layout.expandButtonRect.right + cfg.marginX
    }
    if layout.pageTotal > 1 && layout.nextButtonRect.right > lr.width {
        lr.width = layout.nextButtonRect.right + cfg.marginX
    }
    if style.orientation == .vertical && layout.pageTotal > 1 && !lr.rows.isEmpty {
        // With a skin the row of the buttons keeps the full vertical margin under it.
        let navBottom = layout.nextButtonRect.bottom
            + (style.skinApplied ? cfg.marginY : cfg.hilitePaddingY)
        if navBottom > lr.height { lr.height = navBottom }
    }

    layout.mixed?.setWidth(lr.width, margin: cfg.marginX)

    // The border widens the window; the content keeps its coordinates.
    let border = cfg.borderWidth > 0 ? cfg.borderWidth : 0
    layout.size = CGSize(width: lr.width + border * 2, height: lr.height + border * 2)
    return layout
}

/// What the window keeps from one frame to the next (CandidateWindow's kept_gloss_lines_,
/// kept_expanded_gloss_lines_ and expanded_* members): the lines of translations it has shown, and
/// while the expanded panel stays open on one page its width, grid rows and first row. Pure, so
/// that the panel's frame-to-frame rules are tested without a window.
struct CandidateWindowMemory: Equatable {
    private(set) var keptGlossLines = 0
    private(set) var keptExpandedGlossLines = 0
    private(set) var panelWidth: CGFloat = 0
    /// 0: not fitted to the screen yet.
    private(set) var gridRows = 0
    private(set) var firstRow = -1
    private(set) var row0Offset = -1
    /// 混输: the window becomes no narrower until the line ends.
    private(set) var mixedWidth: CGFloat = 0

    /// Puts what is kept into `input` before it is laid out. A panel that is closed, or open on
    /// another page, starts afresh.
    mutating func prepare(_ input: inout CandidateWindowInput, style: CandidateStyle) {
        let open = input.expandedPanelOpens(style)
        let offset = open ? (input.expanded?.row0Offset ?? -1) : -1
        if !open || offset != row0Offset {
            panelWidth = 0
            gridRows = 0
            firstRow = -1
            keptExpandedGlossLines = 0
        }
        row0Offset = offset
        input.minGlossLines = keptGlossLines
        input.minExpandedGlossLines = keptExpandedGlossLines
        input.expandedPanelWidth = panelWidth
        input.expandedGridRows = gridRows
        input.expandedFirstRow = firstRow
        input.minMixedWidth = mixedWidth
    }

    /// Keeps what `layout` showed. When the panel has just opened, `fitGridRows` says how many grid
    /// rows fit by the caret (`fitExpandedPanel`); true when that differs from what was laid out, and
    /// the caller lays out again (after `prepare`). The panel's width stays from now on.
    mutating func record(_ layout: CandidateWindowLayout, fitGridRows: (CandidateWindowLayout) -> Int) -> Bool {
        mixedWidth = layout.mixed?.width ?? 0
        // The panel's band lines stay with the panel; the bar keeps its own (closing the panel
        // shows the bar as tall as before).
        if layout.expandedOpen {
            keptExpandedGlossLines = max(keptExpandedGlossLines, layout.glossLines)
        } else {
            keptGlossLines = max(keptGlossLines, layout.glossLines)
            return false
        }
        panelWidth = layout.panelWidth
        if gridRows == 0 {
            gridRows = fitGridRows(layout)
            if gridRows != layout.gridRows { return true }
        }
        firstRow = layout.firstRow
        return false
    }

    /// The window was hidden: the translations' lines and the width of a line of 混输 start afresh.
    mutating func hidden() {
        mixedWidth = 0
        keptGlossLines = 0
        keptExpandedGlossLines = 0
    }
}
