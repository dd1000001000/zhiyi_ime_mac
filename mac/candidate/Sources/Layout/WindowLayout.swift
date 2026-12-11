// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The whole candidate window: preedit line, candidate rows, page buttons, border and the window
// size, and what a point in it means (hover, click). Port of CandidateWindow::update and
// rebuild_render_context in ui/src/candidate_window.cc, without any window.

import CoreGraphics
import Foundation

/// What the pointer is over.
enum CandidateHit: Equatable {
    case none
    case candidate(Int)  // CandidateRow.index
    case previousPage
    case nextPage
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
    /// The width of the screen the window is on, for the width limit; <= 0 when unknown.
    var screenWidth: CGFloat = 0

    init(page: CandidatePageInput, pageCurrent: Int = 1, pageTotal: Int = 1,
         preedit: PreeditInput? = nil, letterLabels: Bool = false, screenWidth: CGFloat = 0,
         auxError: Bool = false, preeditIcon: PreeditIconMetrics? = nil) {
        self.page = page
        self.pageCurrent = pageCurrent
        self.pageTotal = pageTotal
        self.preedit = preedit
        self.letterLabels = letterLabels
        self.screenWidth = screenWidth
        self.auxError = auxError
        self.preeditIcon = preeditIcon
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

    var highlighted = -1
    /// The aux code matches nothing: the candidates are drawn greyed.
    var candidatesGreyed = false
    var pageCurrent = 1
    /// The page count after the engine's extent was taken into account (a page of unknown end
    /// counts one more).
    var pageTotal = 1
    var previousButtonRect: CGRect = .zero
    var nextButtonRect: CGRect = .zero

    var isEmpty: Bool { rows.isEmpty && preedit == nil }

    var showsPageButtons: Bool { pageTotal > 1 && !rows.isEmpty }

    /// What the pointer is over at `point`. The page buttons count even when they are
    /// disabled (at the first and last page); the drawing greys them out.
    func hit(at point: CGPoint) -> CandidateHit {
        if previousButtonRect.contains(point) { return .previousPage }
        if nextButtonRect.contains(point) { return .nextPage }
        for row in rows where row.highlightRect.contains(point) { return .candidate(row.index) }
        return .none
    }

    /// What a click at `point` does: a page button only when there is a page in that direction,
    /// then the candidate under the point. `.none` when it does nothing.
    func clickAction(at point: CGPoint) -> CandidateHit {
        if rows.isEmpty { return .none }
        if previousButtonRect.contains(point) && canPage(.previous) { return .previousPage }
        if nextButtonRect.contains(point) && canPage(.next) { return .nextPage }
        for row in rows where row.highlightRect.contains(point) { return .candidate(row.index) }
        return .none
    }

    /// The rectangle to redraw when the hover changes from or to `hit`.
    func rect(for hit: CandidateHit) -> CGRect {
        switch hit {
        case .none: return .zero
        case .previousPage: return previousButtonRect
        case .nextPage: return nextButtonRect
        case .candidate(let index): return rows.first(where: { $0.index == index })?.highlightRect ?? .zero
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

    func rowsLayout(pageTotal: Int) -> CandidateLayoutResult {
        switch style.orientation {
        case .horizontal:
            return calculateHorizontalLayout(items: items, fontName: style.fontName,
                                             fontSize: style.fontSize, config: cfg,
                                             pageTotal: pageTotal, letterLabels: input.letterLabels,
                                             typeScale: theme.typeScale, measurer: base)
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
        let visible = lr.rows.count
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
    layout.pageTotal = pageTotal
    layout.highlighted = lr.rows.isEmpty || input.auxError ? -1 : input.page.highlighted
    layout.candidatesGreyed = input.auxError && !lr.rows.isEmpty

    // The preedit line goes above the candidates.
    if let preedit = input.preedit, !preedit.text.isEmpty {
        let font = FontSpec(name: theme.fontName, typographicPoints: theme.preeditFontSize)
        let textHeight = m.lineHeight(font)
        let geometry = calculatePreeditGeometry(
            preedit, config: cfg, rowHeight: lr.rowHeight, textHeight: textHeight,
            currentWidth: lr.width, auxError: input.auxError, markAuxError: theme.highContrast,
            icon: input.preeditIcon, measure: { m.width($0, font) })
        let shift = geometry.contentHeight + cfg.spacing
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
    if layout.pageTotal > 1, let last = lr.rows.last {
        let nav = PageNavigationMetrics.standard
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
    if layout.pageTotal > 1 && layout.nextButtonRect.right > lr.width {
        lr.width = layout.nextButtonRect.right + cfg.marginX
    }
    if style.orientation == .vertical && layout.pageTotal > 1 && !lr.rows.isEmpty {
        // With a skin the row of the buttons keeps the full vertical margin under it.
        let navBottom = layout.nextButtonRect.bottom
            + (style.skinApplied ? cfg.marginY : cfg.hilitePaddingY)
        if navBottom > lr.height { lr.height = navBottom }
    }

    // The border widens the window; the content keeps its coordinates.
    let border = cfg.borderWidth > 0 ? cfg.borderWidth : 0
    layout.size = CGSize(width: lr.width + border * 2, height: lr.height + border * 2)
    return layout
}
