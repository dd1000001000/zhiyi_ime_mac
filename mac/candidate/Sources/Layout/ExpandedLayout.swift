// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Issue #69: the expanded candidate panel of the horizontal layout. Port of
// calculate_expanded_layout and expanded_unit_width (ui/src/layout.cc), ui/include/cxxime/
// expanded_layout.h and expanded_button_width (ui/src/expanded_layout.cc), Windows 1.8.3.
//
// Every row is a row of `view.columns` equal cells, the columns lined up from row 0 down. The
// engine places the candidates (`view.places`): a long one spans several cells, one wider than a
// whole row is cut in the middle; a comment is drawn whole or not at all. Row 0 starts at the
// page's first candidate. Learning mode: only the highlight's row shows translations, in a band of
// gloss lines right under that row, the rows after it moved down; the band is as tall on every
// row, so the height stays as the highlight moves. Only the highlight's row has labels ("1." ...
// by place in the row); the other rows keep their room. The whole panel scrolls: `gridRows` + 1
// rows from `firstRow` on, row 0 only while `firstRow` is 0. A column at the right holds the close
// button (top) and, under it, a scroll bar when the list has more rows than show.
//
// The layout has the Windows window's non-glass metrics (the macOS window has one geometry); the
// built-in look's smaller labels and comments come in through `typeScale`.

import CoreGraphics
import Foundation

/// What the expanded panel is laid out from.
struct ExpandedLayoutRequest {
    /// The page shown (its candidates).
    var row0: [CandidateItem]
    /// Open, with its cells and their places.
    var view: ExpandedPanelInput
    var fontName = "Microsoft YaHei UI"
    var fontSize = 14
    /// `rowSpacing` is the grid's row gap, `expandedCellMinWidth` the narrowest cell; `maxWidth`
    /// does not bound the panel.
    var config = LayoutConfig()
    var letterLabels = false
    var typeScale = TypeScale()
    /// The gloss band's least lines (learning mode: the most the window has shown).
    var minGlossLines = 0
    /// The closed bar's page count: the panel is at least as wide as the closed bar with its page
    /// buttons and its button.
    var pageTotal = 1
    /// The panel's width, fixed while it is open (no jitter while it scrolls, #81): 0 on the first
    /// frame after opening (computed: the wider of the closed bar and `columns` cells of a label and
    /// `expandedCellUnits` units, at least `expandedCellMinWidth` each), then what that frame gave.
    var panelWidth: CGFloat = 0
    /// Grid rows under row 0: `ExpandedPanelLimits.visibleGridRows`, fewer (not below
    /// `minGridRows`) when the window has no room by the caret.
    var gridRows = ExpandedPanelLimits.visibleGridRows
    /// The first row to show, row 0 counted (0: the bar on top). The layout moves it as little as
    /// keeps the highlight's row on screen and the rows inside the list.
    var firstRow = 0

    init(row0: [CandidateItem], view: ExpandedPanelInput) {
        self.row0 = row0
        self.view = view
    }
}

/// The laid out panel (ExpandedLayout).
struct ExpandedLayoutResult: Equatable {
    /// The cells shown, row by row (`index` = the place in this array): row 0's page candidates
    /// first when it shows (no global index, their index also their place on the page), then the
    /// others (with their global index).
    var rows: [CandidateRow] = []
    /// The page's candidates (the window's visible count), shown or not.
    var row0Count = 0
    /// Row 0 is on screen (`firstRow` 0): its rows come first.
    var row0Shown = true
    /// The highlight's place in `rows`; -1 when it is not on screen.
    var highlighted = -1
    /// The window content's width (== `panelWidth`).
    var width: CGFloat = 0
    var height: CGFloat = 0
    var rowHeight: CGFloat = 0
    /// The gloss band's lines (0: none) under the highlight's row.
    var glossLines = 0
    /// To pass back while the panel stays open.
    var panelWidth: CGFloat = 0
    /// The rows shown: `firstRow` ... `firstRow + gridRows` (0 = row 0).
    var firstRow = 0
    /// The rows shown less one (the grid rows under row 0).
    var gridRows = 0
    /// What one more grid row adds to the height.
    var gridRowPitch: CGFloat = 0
    /// The close button at the top of the right column.
    var expandButtonRect: CGRect = .zero
    /// Zero: no scroll bar (every known row shows).
    var scrollbarTrackRect: CGRect = .zero
    var scrollbarThumbRect: CGRect = .zero
}

/// The open / close button's width: a page button's (expanded_button_width).
func expandedButtonWidth() -> CGFloat { PageNavigationMetrics.standard.buttonWidth }

/// One display unit of the panel's cells in points (a cell holds `expandedCellUnits`): half the
/// text font's "中", or more where the comment font draws a character wider than the engine's
/// count allows (`expandedHintAdvance` at `expandedHintPercent`). So any candidate the engine
/// counts at some units fits in its cells, text and comment, in every skin and font.
func expandedUnitWidth(textFont: FontSpec, commentFont: FontSpec, measurer m: RoundedMeasurer) -> CGFloat {
    var unit = ((m.width("\u{4E2D}", textFont) + 1) / 2).rounded(.down)
    func bound(_ codePoint: UInt32) {
        guard let scalar = Unicode.Scalar(codePoint) else { return }
        let advance = m.width(String(Character(scalar)), commentFont)
        // advance <= units * unit, units = hint advance * percent / 50000.
        let room = CGFloat(expandedHintAdvance(codePoint) * expandedHintPercent)
        guard advance > 0, room > 0 else { return }
        unit = max(unit, ((advance * 50000 + room - 1) / room).rounded(.down))
    }
    for codePoint in UInt32(0x20)...UInt32(0x7E) { bound(codePoint) }
    let others: [UInt32] = [0x00B7, 0x0101, 0x00E1, 0x01CE, 0x00E0, 0x0113, 0x00E9, 0x011B, 0x00E8,
                            0x012B, 0x00ED, 0x01D0, 0x00EC, 0x014D, 0x00F3, 0x01D2, 0x00F2,
                            0x016B, 0x00FA, 0x01D4, 0x00F9, 0x00FC, 0x01D6, 0x01D8, 0x01DA, 0x01DC,
                            0x4E2D]
    for codePoint in others { bound(codePoint) }
    return unit
}

/// Lays out the open panel. Pure: all text measurement goes through `measurer`.
func calculateExpandedLayout(_ request: ExpandedLayoutRequest,
                             measurer base: TextMeasuring) -> ExpandedLayoutResult {
    var result = ExpandedLayoutResult()
    let view = request.view
    let cfg = request.config
    let m = RoundedMeasurer(base: base)
    let columns = min(max(view.columns, 1), ExpandedPanelLimits.maximumColumns)

    // The page: the candidates the closed bar showed (the window's visible count).
    var row0 = request.row0
    var row0Count = row0.count
    if view.row0Count > 0 { row0Count = min(row0Count, view.row0Count) }
    row0 = Array(row0.prefix(row0Count))
    // The closed bar of the same candidates: the row height and its width (the panel is at least
    // as wide).
    let bar = calculateHorizontalLayout(
        items: row0, fontName: request.fontName, fontSize: request.fontSize, config: cfg,
        pageTotal: request.pageTotal, letterLabels: request.letterLabels, typeScale: request.typeScale,
        minGlossLines: request.minGlossLines, expandButtonWidth: expandedButtonWidth(), measurer: base)
    result.row0Count = row0Count
    result.rowHeight = bar.rowHeight
    let rh = bar.rowHeight
    let slack = renderSlack(rowHeight: rh)

    let font = FontSpec(name: request.fontName, typographicPoints: request.fontSize)
    let labelFont = TypeScale.font(name: request.fontName, points: request.fontSize,
                                   scale: request.typeScale.label)
    let commentFont = TypeScale.font(name: request.fontName, points: request.fontSize,
                                     scale: request.typeScale.comment)

    // Equal cells: every column's label as wide as the widest, so a row's text does not move when
    // it gets or loses its labels. A cell holds a label and `expandedCellUnits` display units, at
    // least the skin's narrowest cell.
    var labelWidth: CGFloat = 0
    for column in 0..<columns {
        labelWidth = max(labelWidth, m.width(candidateLabel(index: column, letters: request.letterLabels), labelFont))
    }
    let innerGap = max(0, cfg.candidateSpacing - cfg.hilitePaddingX * 2)
    // Outside the cells: what the closed bar has left of its first highlight; then a column at the
    // right for the close button (top) and the thin scroll bar (under it), whose room is always
    // kept: the cells do not change width when the bar shows.
    let side = max(0, cfg.marginX - cfg.hilitePaddingX)
    let nav = PageNavigationMetrics.standard
    let barWidth: CGFloat = 4
    let columnWidth = max(barWidth, nav.buttonWidth)
    let columnGap: CGFloat = 4
    var panel = request.panelWidth
    if panel <= 0 {
        // Measured on the first frame only: the panel's width (so its cells) stays while it is open.
        // Every cell its full size (three characters are never cut), so maxWidth does not narrow
        // the panel; a long candidate never widens it (it spans cells, cut in the middle only when
        // wider than a row).
        let unit = expandedUnitWidth(textFont: font, commentFont: commentFont, measurer: m)
        let minCell = max(cfg.expandedCellMinWidth,
                          labelWidth + cfg.hiliteSpacing + CGFloat(expandedCellUnits) * unit + slack
                              + cfg.hilitePaddingX * 2 + innerGap)
        panel = side * 2 + CGFloat(columns) * minCell - innerGap + columnGap + columnWidth
        panel = max(bar.width, panel)
    }
    result.panelWidth = panel
    result.width = panel
    let gridLeft = side
    let gridRight = panel - side - columnGap - columnWidth
    let cellWidth = max(1, ((gridRight - gridLeft + innerGap) / CGFloat(columns)).rounded(.down))

    // The cells' rows, and the highlight's.
    let cellCount = min(view.cells.count, view.places.count)
    var highlightRow = -1
    var lastRow = max(0, view.knownRows - 1)
    for i in 0..<cellCount {
        lastRow = max(lastRow, view.places[i].row)
        if view.firstIndex + i == view.highlighted { highlightRow = view.places[i].row }
    }

    // Learning mode: the translations of the highlighted row's cells only, wrapped to the cells
    // they span, in a band of glossLines lines right under that row; the rows after it move down by
    // the band. The band is as tall wherever the highlight is (at least minGlossLines, which the
    // window keeps at the most lines it has shown), so the panel's height does not change as the
    // highlight goes from row to row.
    let glossFont = FontSpec(name: request.fontName, typographicPoints: glossFontPoint(fontSize: request.fontSize))
    let glossLineHeight = m.lineHeight(glossFont)
    var glosses = [[String]](repeating: [], count: cellCount)
    var shownLines = 0  // of the row's longest translation: its boxes reach over these only
    for i in 0..<cellCount {
        guard highlightRow >= 0, view.places[i].row == highlightRow, !view.cells[i].gloss.isEmpty else { continue }
        let span = min(max(view.places[i].span, 1), columns)
        let width = CGFloat(span) * cellWidth - innerGap - cfg.hilitePaddingX * 2 - slack
        glosses[i] = wrapGlossLines(glossAllSenses(view.cells[i].gloss),
                                    width: max(1, (width * 20 / 21).rounded(.down))) { m.width($0, glossFont) }
        shownLines = max(shownLines, glosses[i].count)
    }
    let glossLines = max(shownLines, request.minGlossLines)
    let glossHeight = CGFloat(glossLines) * glossLineHeight

    // Rows on screen: row 0 and gridRows rows under it, fewer when the list has fewer. The whole
    // panel scrolls: from `first` on, row 0 only when first is 0.
    var gridRows = min(max(request.gridRows, 1), ExpandedPanelLimits.visibleGridRows)
    if !view.hasMore { gridRows = min(gridRows, max(1, lastRow)) }
    let shownRows = gridRows + 1
    var first = max(0, request.firstRow)
    if !view.hasMore && first + shownRows - 1 > lastRow { first = max(0, lastRow - shownRows + 1) }
    // Not before the cells.
    if cellCount > 0 { first = max(first, view.places[0].row) }
    if highlightRow >= 0 && highlightRow < first { first = highlightRow }
    if highlightRow >= first + shownRows { first = highlightRow - shownRows + 1 }
    result.firstRow = first
    result.gridRows = gridRows
    result.row0Shown = first == 0

    // One cell: label, text and comment in the box of the columns it spans, labels on the
    // highlight's row only. The text goes before its comment: the comment shows only when the whole
    // text fits with it. A candidate wider than its cells (a whole row) is cut in the middle.
    func makeCell(_ candidate: CandidateItem, row: Int, place: ExpandedCellPlace, placeInRow: Int,
                  top: CGFloat) -> CandidateRow {
        let candidate = candidate.onOneLine
        let span = min(max(place.span, 1), columns)
        let column = min(max(place.column, 0), columns - span)
        let left = gridLeft + CGFloat(column) * cellWidth
        let right = left + CGFloat(span) * cellWidth - innerGap
        let contentLeft = left + cfg.hilitePaddingX
        let contentRightEdge = right - cfg.hilitePaddingX
        let labelRect = CGRect(left: contentLeft, top: top, right: contentLeft + labelWidth, bottom: top + rh)
        let textLeft = contentLeft + labelWidth + cfg.hiliteSpacing
        let markWidth = candidate.recommended ? recommendationMarkWidth(rowHeight: rh) : 0
        var comment = formatCandidateComment(candidate.comment)
        var commentWidth = comment.isEmpty ? 0 : m.width(comment, commentFont)
        let room = contentRightEdge - textLeft - slack - markWidth
        if commentWidth > 0 && m.width(candidate.text, font) + commentWidth > room {
            comment = ""
            commentWidth = 0
        }
        let text = truncateMiddle(candidate.text, font: font, availableWidth: max(0, room - commentWidth),
                                  measurer: m, keepLast: true)
        let textWidth = m.width(text, font)
        var cell = CandidateRow(
            index: result.rows.count, label: candidateLabel(index: placeInRow, letters: request.letterLabels),
            text: text, comment: comment, labelRect: labelRect,
            textRect: CGRect(left: textLeft, top: top, right: textLeft + textWidth + slack, bottom: top + rh),
            commentRect: .zero,
            highlightRect: CGRect(left: left, top: top - cfg.hilitePaddingY, right: right,
                                  bottom: top + rh + cfg.hilitePaddingY),
            recommended: candidate.recommended, markRect: .zero, gloss: "", glossRect: .zero)
        cell.labelHidden = row != highlightRow
        if !comment.isEmpty {
            cell.commentRect = CGRect(left: textLeft + textWidth, top: top,
                                      right: textLeft + textWidth + commentWidth + slack, bottom: top + rh)
        }
        let contentEnd = candidateContentRight(cell)
        cell.markRect = CGRect(left: contentEnd, top: top, right: contentEnd + markWidth, bottom: top + rh)
        return cell
    }

    // The rows one pitch apart from the top, the gloss band under the highlighted row (its boxes
    // reach down over its translations). Scrolled, the rows start at the top and the panel keeps its
    // height. Row 0's page candidates go by their place on the page (as the closed bar's); every
    // other cell by its global index.
    let pitch = rh + cfg.hilitePaddingY * 2 + cfg.rowSpacing
    result.gridRowPitch = pitch
    let bandAfter = highlightRow >= first ? highlightRow - first : shownRows
    var rowStart = view.firstIndex  // the global index of the row's first candidate
    for i in 0..<cellCount {
        let global = view.firstIndex + i
        let place = view.places[i]
        if i == 0 || place.row != view.places[i - 1].row { rowStart = global }
        let k = place.row - first
        if k < 0 || k >= shownRows { continue }
        let top = cfg.marginY + CGFloat(k) * pitch + (k > bandAfter ? glossHeight : 0)
        var cell = makeCell(view.cells[i], row: place.row, place: place, placeInRow: global - rowStart, top: top)
        let pagePlace = global - view.row0Offset
        if place.row == 0 && global < view.gridOffset && pagePlace >= 0 {
            cell.index = pagePlace
        } else {
            cell.globalIndex = global
        }
        if !glosses[i].isEmpty {
            cell.gloss = glosses[i].joined(separator: "\n")
            cell.glossLineHeight = glossLineHeight
            cell.glossRect = CGRect(left: cell.labelRect.left, top: top + rh,
                                    right: cell.highlightRect.right - cfg.hilitePaddingX,
                                    bottom: top + rh + CGFloat(glosses[i].count) * glossLineHeight)
        }
        if place.row == highlightRow {
            cell.highlightRect = cell.highlightRect.settingBottom(
                cell.highlightRect.bottom + CGFloat(shownLines) * glossLineHeight)
        }
        if global == view.highlighted { result.highlighted = result.rows.count }
        result.rows.append(cell)
    }
    result.glossLines = glossLines
    // The same height however far it scrolls and wherever the highlight is (no jitter, #81).
    result.height = cfg.marginY * 2 + glossHeight + CGFloat(gridRows) * pitch + rh

    // The close button at the top of the right column, centred on the top row's text, whichever
    // row that is.
    let buttonHeight = rh + cfg.hilitePaddingY * 2
    let buttonTop = cfg.marginY + (rh / 2).rounded(.down) - (buttonHeight / 2).rounded(.down)
    result.expandButtonRect = CGRect(left: panel - side - nav.buttonWidth, top: buttonTop,
                                     right: panel - side, bottom: buttonTop + buttonHeight)

    // The scroll bar under the button: only when the list has more rows than show. One more row
    // counts for a list that may go on.
    let totalRows = max(lastRow, first + shownRows - 1) + 1 + (view.hasMore ? 1 : 0)
    if totalRows > shownRows {
        let trackTop = max(cfg.marginY + pitch - cfg.hilitePaddingY, result.expandButtonRect.bottom + 2)
        let trackBottom = result.height - cfg.marginY + cfg.hilitePaddingY
        let barLeft = panel - side - ((columnWidth + barWidth) / 2).rounded(.down)
        result.scrollbarTrackRect = CGRect(left: barLeft, top: trackTop, right: barLeft + barWidth,
                                           bottom: trackBottom)
        let trackHeight = trackBottom - trackTop
        let thumbHeight = max(12, (trackHeight * CGFloat(shownRows) / CGFloat(totalRows)).rounded(.down))
        let thumbTop = trackTop + ((trackHeight - thumbHeight) * CGFloat(first)
            / CGFloat(max(1, totalRows - shownRows))).rounded(.towardZero)
        result.scrollbarThumbRect = CGRect(left: barLeft, top: thumbTop, right: barLeft + barWidth,
                                           bottom: min(trackBottom, thumbTop + thumbHeight))
    }
    return result
}
