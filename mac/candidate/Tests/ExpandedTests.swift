// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Issue #69, the expanded candidate panel: its types, the layout of the open panel, the closed
// bar's button, the window around them and what the window keeps from frame to frame.
//
// Numbers come from the FixedWidthMeasurer of TestKit.swift: the 14 point font is 19 points, a
// line 23 high, a Latin character 9.5 wide (10 rounded up), a Chinese one 19. The display unit of
// a cell is then 24 points: the measurer draws ',' and '·' (291 thousandths of an em in the
// engine's count, 74 % of it 215) half an em wide (10 points), so 10 * 50000 / 21534 rounds up to
// 24. A cell is label 19 + gap 4 + 6 units + slack 5 + padding 8 = 180 points; the panel of five
// columns is side 8 + 5 * 180 + 4 + the button column 16 + side 8 = 936 wide.

import CoreGraphics
import Foundation

private let measurer = FixedWidthMeasurer()

/// A panel view of `cells` (text, span) flowing into rows of `columns` cells as the engine packs
/// them (pack_expanded_rows); row 0 is the page.
private func panelView(_ cells: [(String, Int)], columns: Int = 5, highlighted: Int = 0,
                       scrollRow: Int = 0, knownRows: Int? = nil, hasMore: Bool = false,
                       gloss: String = "") -> ExpandedPanelInput {
    var view = ExpandedPanelInput()
    view.allowed = true
    view.open = true
    view.columns = columns
    var used = columns
    var row = -1
    for (text, span) in cells {
        let width = min(max(span, 1), columns)
        if used + width > columns {
            row += 1
            used = 0
        }
        view.places.append(ExpandedCellPlace(row: row, column: used, span: width))
        view.cells.append(CandidateItem(text: text, gloss: gloss))
        used += width
    }
    let pageCount = view.places.filter { $0.row == 0 }.count
    view.row0Offset = 0
    view.row0Count = pageCount
    view.gridOffset = pageCount
    view.highlighted = highlighted
    view.firstIndex = 0
    view.scrollRow = scrollRow
    view.knownRows = knownRows ?? (row + 1)
    view.hasMore = hasMore
    return view
}

private func ones(_ count: Int, _ text: (Int) -> String = { "c\($0)" }) -> [(String, Int)] {
    (0..<count).map { (text($0), 1) }
}

private func expanded(_ view: ExpandedPanelInput, config: LayoutConfig = LayoutConfig(), panelWidth: CGFloat = 0,
                      gridRows: Int = ExpandedPanelLimits.visibleGridRows, firstRow: Int? = nil,
                      minGlossLines: Int = 0) -> ExpandedLayoutResult {
    var request = ExpandedLayoutRequest(row0: Array(view.cells.prefix(view.row0Count)), view: view)
    request.fontName = "Test"
    request.config = config
    request.panelWidth = panelWidth
    request.gridRows = gridRows
    request.firstRow = firstRow ?? view.scrollRow
    request.minGlossLines = minGlossLines
    return calculateExpandedLayout(request, measurer: measurer)
}

private func horizontalStyle() -> CandidateStyle {
    var style = CandidateStyle()
    style.orientation = .horizontal
    return style
}

/// The window around a panel view; the page is row 0 of the view.
@MainActor
private func window(_ view: ExpandedPanelInput, style: CandidateStyle = horizontalStyle(), pageOffset: Int = 0,
                    pageTotal: Int = 1, preedit: PreeditInput? = nil, auxError: Bool = false) -> CandidateWindowLayout {
    let page = CandidatePageInput(items: Array(view.cells.prefix(view.row0Count)), highlighted: 0,
                                  pageOffset: pageOffset)
    return calculateCandidateWindowLayout(
        CandidateWindowInput(page: page, pageCurrent: 1, pageTotal: pageTotal, preedit: preedit,
                             auxError: auxError, expanded: view),
        style: style, theme: Theme(), measurer: measurer)
}

private func center(_ rect: CGRect) -> CGPoint { CGPoint(x: rect.midX, y: rect.midY) }

@MainActor
func registerExpandedTests() {
    typealias T = TestKit

    T.test("expanded: the engine's count of a comment character, as the C++ table has it") {
        T.expectEqual(expandedHintAdvance(0x20), 346)        // ' '
        T.expectEqual(expandedHintAdvance(0x61), 603)        // 'a'
        T.expectEqual(expandedHintAdvance(0x01DA), 666)      // 'ǚ' counts as 'u'
        T.expectEqual(expandedHintAdvance(0x00E9), 617)      // 'é' counts as 'e'
        T.expectEqual(expandedHintAdvance(0x00B7), 291)      // '·'
        T.expectEqual(expandedHintAdvance(0x4E2D), 1050)     // '中'
        T.expectEqual(expandedHintAdvance(0x7E), 792)        // '~', the last of the table
        T.expectEqual(ExpandedPanelAction.open.rawValue, 1)
        T.expectEqual(ExpandedPanelAction.stepPrevious.rawValue, 4)
        T.expectEqual(ExpandedPanelLimits.visibleGridRows, 4)
    }

    T.test("expanded: a candidate of several lines is one cell of one line") {
        let broken = expanded(panelView([("a\nb", 1), ("c", 1)])), plain = expanded(panelView([("a b", 1), ("c", 1)]))
        T.expectEqual(broken.rows.map(\.text), ["a b", "c"])
        T.expectEqual(broken, plain)
    }

    T.test("expanded: the highlight's row, -1 when closed or off the cells") {
        var view = panelView(ones(12), highlighted: 7)
        T.expectEqual(view.highlightRow, 1)
        view.highlighted = 12
        T.expectEqual(view.highlightRow, -1)
        view.highlighted = -1
        T.expectEqual(view.highlightRow, -1)
        view.highlighted = 3
        view.open = false
        T.expectEqual(view.highlightRow, -1)
    }

    T.test("expanded: the unit of a cell is half a '中', or what the comment font needs") {
        let m = RoundedMeasurer(base: measurer)
        let font = FontSpec(name: "Test", typographicPoints: 14)
        T.expectEqual(expandedUnitWidth(textFont: font, commentFont: font, measurer: m), 24)
        // A comment font at 74 % (the built-in look, 14 points) draws ',' 7 wide: 17.
        let small = TypeScale.font(name: "Test", points: 14, scale: 0.74)
        T.expectEqual(expandedUnitWidth(textFont: font, commentFont: small, measurer: m), 17)
    }

    T.test("expanded: equal cells in columns, a long candidate spans cells, the panel's size") {
        let view = panelView(ones(5) + [("x", 1), ("wide", 2), ("y", 1)] + ones(3))
        let layout = expanded(view)
        T.expectEqual(layout.panelWidth, 936)
        T.expectEqual(layout.width, 936)
        T.expectEqual(layout.rowHeight, 23)
        T.expectEqual(layout.gridRowPitch, 23 + 4 + 4)
        // Three rows of the list (x, wide, y and c0 fill row 1): two grid rows under row 0.
        T.expectEqual(layout.gridRows, 2)
        T.expectEqual(layout.height, 12 * 2 + 2 * 31 + 23)
        T.expectEqual(layout.rows.count, 11)
        // Row 0: five cells of 180 from x = 8, on the closed bar's line.
        for (i, row) in layout.rows.prefix(5).enumerated() {
            T.expectRect(row.highlightRect, left: 8 + CGFloat(i) * 180, top: 10, right: 8 + CGFloat(i + 1) * 180,
                         bottom: 37)
            T.expectEqual(row.labelRect.left, 12 + CGFloat(i) * 180)
        }
        // Row 1: "x" in column 0, "wide" over columns 1 and 2, "y" in column 3.
        let wide = layout.rows[6]
        T.expectEqual(wide.text, "wide")
        T.expectEqual(wide.highlightRect.left, 8 + 180)
        T.expectEqual(wide.highlightRect.width, 360)
        T.expectEqual(layout.rows[7].highlightRect.left, 8 + 3 * 180)
        T.expectEqual(wide.highlightRect.top, 10 + 31)
        // The button at the top of the right column, centred on the top row's text.
        T.expectRect(layout.expandButtonRect, left: 936 - 8 - 16, top: 10, right: 936 - 8, bottom: 37)
        // Every known row shows: no scroll bar.
        T.expectEqual(layout.scrollbarTrackRect, .zero)
    }

    T.test("expanded: row 0 goes by its place on the page, the other cells by their global index") {
        let layout = expanded(panelView(ones(12), highlighted: 6))
        T.expect(layout.row0Shown)
        T.expectEqual(layout.row0Count, 5)
        T.expectEqual(layout.rows.prefix(5).map(\.index), [0, 1, 2, 3, 4])
        T.expect(layout.rows.prefix(5).allSatisfy { $0.globalIndex == nil })
        T.expectEqual(layout.rows.dropFirst(5).map { $0.globalIndex ?? -1 }, Array(5..<12))
        T.expectEqual(layout.rows.dropFirst(5).map(\.index), Array(5..<12))
        T.expectEqual(layout.highlighted, 6)
        // Labels on the highlight's row only, numbered by the place in that row.
        T.expect(layout.rows.prefix(5).allSatisfy(\.labelHidden))
        T.expectEqual(layout.rows[5...9].map(\.labelHidden), [false, false, false, false, false])
        T.expectEqual(layout.rows[5...9].map(\.label), ["1.", "2.", "3.", "4.", "5."])
        T.expect(layout.rows[10...].allSatisfy(\.labelHidden))
    }

    // Windows 1.9.6 (#145): the letters as typed may be one item more than the first row holds. The bar
    // shows it at the end of the page, the open panel at the start of the second row.
    T.test("expanded: an item of the page that the first row has no room for begins the second") {
        let view = panelView(ones(5) + [("nihaoma", 1)] + ones(4), highlighted: 5)
        T.expectEqual(view.row0Count, 5)
        var request = ExpandedLayoutRequest(row0: ones(5).map { CandidateItem(text: $0.0) } + [CandidateItem(text: "nihaoma")],
                                            view: view)
        request.fontName = "Test"
        request.gridRows = ExpandedPanelLimits.visibleGridRows
        let layout = calculateExpandedLayout(request, measurer: measurer)
        T.expectEqual(layout.row0Count, 5)
        T.expectEqual(layout.rows.count, 10, "once, not in both rows")
        let keys = layout.rows[5]
        T.expectEqual(keys.text, "nihaoma")
        T.expectEqual(keys.globalIndex, 5, "a click on it goes by its global index")
        T.expectEqual(keys.highlightRect.left, 8)
        T.expect(keys.highlightRect.top > layout.rows[4].highlightRect.top)
        T.expectEqual(keys.label, "1.")
        T.expect(!keys.labelHidden && layout.rows[4].labelHidden)
        T.expectEqual(layout.highlighted, 5)
    }

    T.test("expanded: a candidate wider than its cells is cut in the middle, its last character kept") {
        let long = String(repeating: "中", count: 59) + "尾"
        let layout = expanded(panelView(ones(5) + [(long, 5), ("中文字", 1), ("中文字中文字", 1)]))
        let cut = layout.rows[5]
        T.expect(cut.text.contains("\u{2026}"), cut.text)
        T.expect(cut.text.hasSuffix("尾"), cut.text)
        T.expect(cut.textRect.right <= cut.highlightRect.right - 4, "\(cut.textRect) \(cut.highlightRect)")
        // Three, even six characters fit one cell whole.
        T.expectEqual(layout.rows[6].text, "中文字")
        T.expectEqual(layout.rows[7].text, "中文字中文字")
        // keepLast: a narrow room keeps the last character where the plain 70 / 30 cut keeps none.
        let m = RoundedMeasurer(base: measurer)
        let font = FontSpec(name: "Test", typographicPoints: 14)
        T.expectEqual(truncateMiddle("中文字符串尾", font: font, availableWidth: 50, measurer: m), "中\u{2026}")
        T.expectEqual(truncateMiddle("中文字符串尾", font: font, availableWidth: 50, measurer: m, keepLast: true),
                      "中\u{2026}尾")
        // No room for the last one beside the start: the start gives a character up for it.
        T.expectEqual(truncateMiddle("abcdefg中", font: font, availableWidth: 40, measurer: m), "ab\u{2026}")
        T.expectEqual(truncateMiddle("abcdefg中", font: font, availableWidth: 40, measurer: m, keepLast: true),
                      "a\u{2026}中")
    }

    T.test("expanded: a comment shows only when the whole text fits with it") {
        var view = panelView(ones(5) + [("中文字中文字中", 1), ("中", 1)])
        view.cells[5].comment = "abcdef"
        view.cells[6].comment = "zh"
        let layout = expanded(view)
        T.expectEqual(layout.rows[5].comment, "")
        T.expectEqual(layout.rows[5].commentRect, .zero)
        T.expectEqual(layout.rows[5].text, "中文字中文字中")
        T.expectEqual(layout.rows[6].comment, " (zh)")
        T.expectEqual(layout.rows[6].commentRect.left, layout.rows[6].textRect.left + 19)
    }

    T.test("expanded: the narrowest cell of a skin, and a width that stays while the panel is open") {
        var cfg = LayoutConfig()
        cfg.expandedCellMinWidth = 300
        let wide = expanded(panelView(ones(10)), config: cfg)
        T.expectEqual(wide.panelWidth, 8 + 5 * 300 + 4 + 16 + 8)
        T.expectEqual(wide.rows[1].highlightRect.left - wide.rows[0].highlightRect.left, 300)
        // The width of the first frame comes back: the cells do not move however the content changes.
        let first = expanded(panelView(ones(10)))
        let second = expanded(panelView(ones(10) { "中文字\($0)" }), panelWidth: first.panelWidth)
        T.expectEqual(second.panelWidth, first.panelWidth)
        T.expectEqual(second.rows.map(\.highlightRect), first.rows.map(\.highlightRect))
        // The panel is never narrower than the closed bar of the same page.
        let bar = calculateHorizontalLayout(items: (0..<5).map { CandidateItem(text: "\($0)") }, fontName: "Test",
                                            fontSize: 14, config: LayoutConfig(),
                                            expandButtonWidth: 16, measurer: measurer)
        T.expect(first.panelWidth >= bar.width)
    }

    T.test("expanded: learning mode shows the highlight row's translations in a band; the height stays") {
        let view = panelView(ones(20), highlighted: 0, gloss: "n.\u{1F}word")
        let top = expanded(view)
        var lower = view
        lower.highlighted = 11
        let down = expanded(lower)
        T.expectEqual(top.glossLines, 1)
        T.expectEqual(down.glossLines, 1)
        T.expectEqual(top.height, down.height)
        T.expectEqual(top.height, 12 * 2 + 19 + 3 * 31 + 23)
        // Only the highlight's row has translations, under each cell, from its label.
        T.expect(top.rows.prefix(5).allSatisfy { $0.gloss == "n.\u{00A0}word" && $0.glossLineHeight == 19 })
        T.expect(top.rows.dropFirst(5).allSatisfy { $0.gloss.isEmpty })
        T.expectEqual(top.rows[0].glossRect.left, top.rows[0].labelRect.left)
        T.expectEqual(top.rows[0].glossRect.top, top.rows[0].textRect.bottom)
        // The band lies under the highlight's row: the rows after it move down by it, its boxes reach
        // over it.
        T.expectEqual(top.rows[5].textRect.top - top.rows[0].textRect.top, 31 + 19)
        T.expectEqual(top.rows[0].highlightRect.bottom, 37 + 19)
        T.expectEqual(down.rows[5].textRect.top - down.rows[0].textRect.top, 31)
        T.expectEqual(down.rows[15].textRect.top - down.rows[10].textRect.top, 31 + 19)
        T.expectEqual(down.rows.filter { !$0.gloss.isEmpty }.map { $0.globalIndex ?? -1 }, Array(10..<15))
        // The lines kept by the window hold the band where the highlight's row has none.
        let plain = expanded(panelView(ones(20)), minGlossLines: 1)
        T.expectEqual(plain.height, top.height)
        // That band is only spare height: the boxes reach over the translations shown.
        T.expectEqual(plain.rows[0].highlightRect.bottom, 37)
        T.expectEqual(plain.rows[5].textRect.top - plain.rows[0].textRect.top, 31 + 19)
        T.expectEqual(expanded(view, minGlossLines: 3).rows[0].highlightRect.bottom, 37 + 19)
    }

    T.test("expanded: a short list shows its rows only; a long one scrolls with the highlight and has a bar") {
        let short = expanded(panelView(ones(7)))
        T.expectEqual(short.gridRows, 1)
        T.expectEqual(short.scrollbarTrackRect, .zero)

        // Ten rows; the highlight on row 6: the panel scrolls as little as shows it (rows 2 to 6).
        let long = expanded(panelView(ones(50), highlighted: 32))
        T.expectEqual(long.gridRows, 4)
        T.expectEqual(long.firstRow, 2)
        T.expect(!long.row0Shown)
        T.expectEqual(long.rows.count, 25)
        T.expectEqual(long.rows.first?.globalIndex, 10)
        T.expect(long.rows.allSatisfy { $0.globalIndex != nil })
        T.expectEqual(long.highlighted, 22)
        T.expectEqual(long.rows[long.highlighted].globalIndex, 32)
        // The same height as from the top: no jitter while it scrolls.
        let fromTop = expanded(panelView(ones(50), highlighted: 0))
        T.expectEqual(long.height, fromTop.height)
        T.expectEqual(fromTop.firstRow, 0)
        // The bar under the button, the thumb inside the track, lower when scrolled.
        let track = long.scrollbarTrackRect
        T.expect(track.height > 0 && track.top >= long.expandButtonRect.bottom + 2)
        T.expectEqual(track.width, 4)
        T.expectEqual(track.left, 936 - 8 - 10)
        T.expectEqual(track.bottom, long.height - 12 + 2)
        for layout in [long, fromTop] {
            let thumb = layout.scrollbarThumbRect
            T.expect(thumb.top >= track.top && thumb.bottom <= track.bottom, "\(thumb) in \(track)")
            T.expectEqual(thumb.height, max(12, (track.height * 5 / 10).rounded(.down)))
        }
        T.expectEqual(fromTop.scrollbarThumbRect.top, track.top)
        T.expect(long.scrollbarThumbRect.top > fromTop.scrollbarThumbRect.top)
        // A list that may go on counts one row more.
        let more = expanded(panelView(ones(25), hasMore: true))
        T.expect(more.scrollbarTrackRect.height > 0)
        // The engine's scroll row, kept while the highlight is on screen; fewer grid rows by the caret.
        let scrolled = expanded(panelView(ones(50), highlighted: 32, scrollRow: 3))
        T.expectEqual(scrolled.firstRow, 3)
        let fewer = expanded(panelView(ones(50), highlighted: 32), gridRows: 2, firstRow: 4)
        T.expectEqual(fewer.gridRows, 2)
        T.expectEqual(fewer.firstRow, 4)
        T.expectEqual(fewer.height, 12 * 2 + 2 * 31 + 23)
    }

    T.test("window: the closed bar keeps the button's room while the panel is allowed; the button when expandable") {
        var view = panelView(ones(5) { "ab\($0)" })
        view.open = false
        let allowed = window(view)
        view.expandable = true
        let expandable = window(view)
        T.expectEqual(allowed.size, expandable.size)
        T.expectEqual(allowed.expandButtonRect, .zero)
        let last = expandable.rows[4].highlightRect
        T.expectRect(expandable.expandButtonRect, left: last.right + 4, top: last.top, right: last.right + 20,
                     bottom: last.bottom)
        T.expect(!expandable.expandButtonOpen)
        T.expect(expandable.size.width >= expandable.expandButtonRect.right + 12)
        T.expect(!expandable.expandedOpen)
        T.expectEqual(expandable.row0Count, 5)
        // Without the panel the bar is narrower by the button.
        var off = view
        off.allowed = false
        off.expandable = false
        let none = window(off)
        T.expectEqual(allowed.size.width - none.size.width, 16)
        // With page buttons the button comes after them.
        let paged = window(view, pageTotal: 2)
        T.expectEqual(paged.expandButtonRect.left, paged.nextButtonRect.right + 2)
        T.expectEqual(paged.expandButtonRect.height, paged.nextButtonRect.height)
        T.expect(paged.size.width >= paged.expandButtonRect.right + 12)
        // Click and hover: the button opens the panel.
        let point = center(expandable.expandButtonRect)
        T.expectEqual(expandable.hit(at: point), .expandButton)
        T.expectEqual(expandable.clickAction(at: point), .expandButton)
        T.expectEqual(expandable.expandButtonAction, .open)
        T.expectEqual(expandable.rect(for: .expandButton), expandable.expandButtonRect)
        // The vertical layout has no panel and no button.
        view.open = true
        let vertical = window(view, style: CandidateStyle())
        T.expect(!vertical.expandedOpen && vertical.expandButtonRect == .zero)
    }

    T.test("window: the open panel, its button and bar, no page buttons, the page's count") {
        let view = panelView(ones(50), highlighted: 6)
        let open = window(view, pageTotal: 3)
        T.expect(open.expandedOpen)
        T.expectEqual(open.row0Count, 5)
        T.expect(open.rows.count > 5)
        T.expect(!open.showsPageButtons)
        T.expectEqual(open.previousButtonRect, .zero)
        T.expect(open.expandButtonOpen)
        T.expectEqual(open.expandButtonAction, .close)
        T.expect(open.scrollbarTrackRect.height > 0)
        T.expectEqual(open.highlighted, 6)
        T.expectEqual(open.panelWidth, 936)
        T.expectEqual(open.size.width, 936 + 2)
        T.expectEqual(open.gridRows, 4)
        T.expectEqual(open.gridRowPitch, 31)
        // Clicks: a page candidate by its place, a later cell by its global index, the button.
        T.expectEqual(open.clickAction(at: center(open.rows[2].highlightRect)), .candidate(2))
        T.expectEqual(open.clickAction(at: center(open.rows[7].highlightRect)), .globalCandidate(7))
        T.expectEqual(open.hit(at: center(open.rows[7].highlightRect)), .candidate(7))
        T.expectEqual(open.clickAction(at: center(open.expandButtonRect)), .expandButton)
        T.expectEqual(open.rect(for: .globalCandidate(7)), open.rows[7].highlightRect)
        // An aux code that matches nothing: no highlight.
        T.expectEqual(window(view, auxError: true).highlighted, -1)
        // The preedit line moves everything down, the button and the bar too.
        let typed = window(view, preedit: .plain("ni"))
        let shift = typed.rows[0].textRect.top - open.rows[0].textRect.top
        T.expect(shift > 0)
        T.expectEqual(typed.expandButtonRect, open.expandButtonRect.offsetBy(dx: 0, dy: shift))
        T.expectEqual(typed.scrollbarTrackRect, open.scrollbarTrackRect.offsetBy(dx: 0, dy: shift))
        T.expectEqual(typed.scrollbarThumbRect, open.scrollbarThumbRect.offsetBy(dx: 0, dy: shift))
        // A view made for another page is drawn closed, its button's room kept.
        let other = window(view, pageOffset: 5)
        T.expect(!other.expandedOpen)
        T.expectEqual(other.rows.count, 5)
        var closed = view
        closed.open = false
        T.expectEqual(other.size, window(closed, pageOffset: 5).size)
    }

    T.test("memory: gloss lines never shrink while shown; the open panel keeps width, rows and first row") {
        let style = horizontalStyle()
        var memory = CandidateWindowMemory()
        func frame(_ view: ExpandedPanelInput?, items: [CandidateItem], offset: Int = 0,
                   fit: Int? = nil) -> (CandidateWindowLayout, Bool, CandidateWindowInput) {
            var input = CandidateWindowInput(page: CandidatePageInput(items: items, highlighted: 0, pageOffset: offset),
                                             expanded: view)
            memory.prepare(&input, style: style)
            let layout = calculateCandidateWindowLayout(input, style: style, theme: Theme(), measurer: measurer)
            let again = memory.record(layout) { fit ?? $0.gridRows }
            return (layout, again, input)
        }
        // Closed: a translation's line is kept for the next page without one.
        var glossed = CandidateItem(text: "好")
        glossed.gloss = "adj.\u{1F}good"
        let (first, _, _) = frame(nil, items: [glossed])
        let (second, _, input) = frame(nil, items: [CandidateItem(text: "号")])
        T.expectEqual(first.glossLines, 1)
        T.expectEqual(input.minGlossLines, 1)
        T.expectEqual(second.glossLines, 1)
        T.expectEqual(second.size.height, first.size.height)
        memory.hidden()
        let (third, _, _) = frame(nil, items: [CandidateItem(text: "号")])
        T.expectEqual(third.glossLines, 0)

        // Open: two rows fit by the caret, so the window lays out again with them.
        let view = panelView(ones(50), highlighted: 6)
        let page = Array(view.cells.prefix(5))
        let (opened, again, firstInput) = frame(view, items: page, fit: 2)
        T.expectEqual(firstInput.expandedPanelWidth, 0)
        T.expectEqual(firstInput.expandedGridRows, 0)
        T.expectEqual(opened.gridRows, 4)
        T.expect(again)
        let (fitted, more, fittedInput) = frame(view, items: page)
        T.expect(!more)
        T.expectEqual(fittedInput.expandedGridRows, 2)
        T.expectEqual(fittedInput.expandedPanelWidth, 936)
        T.expectEqual(fitted.gridRows, 2)
        T.expect(fitted.size.height < opened.size.height)
        // The next frame keeps the rows, the width and the first row.
        let (_, _, keptInput) = frame(view, items: page)
        T.expectEqual(keptInput.expandedGridRows, 2)
        T.expectEqual(keptInput.expandedFirstRow, fitted.firstRow)
        // Another page, or the panel closed: afresh.
        var moved = view
        moved.row0Offset = 5
        let (_, _, movedInput) = frame(moved, items: page, offset: 5)
        T.expectEqual(movedInput.expandedGridRows, 0)
        T.expectEqual(movedInput.expandedPanelWidth, 0)
        let (_, _, closedInput) = frame(nil, items: page)
        T.expectEqual(closedInput.expandedGridRows, 0)
        T.expectEqual(closedInput.expandedFirstRow, -1)
    }
}
