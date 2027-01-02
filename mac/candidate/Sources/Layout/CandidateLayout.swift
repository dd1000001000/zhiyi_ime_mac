// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Candidate rows: where the label, text, comment, learning gloss and highlight of every
// candidate go, in the horizontal and the vertical layout. Port of ui/src/layout.cc (Windows
// 1.8.3; the expanded panel of the horizontal layout is in ExpandedLayout.swift).
//
// Coordinates are points with the origin at the top left of the window content and y growing
// downward (an NSView with isFlipped = true draws them as they are). Every number is a whole
// number: the text measurements are rounded up to whole points before they are used.

import CoreGraphics
import Foundation

/// A candidate laid out in a window.
struct CandidateRow: Equatable {
    /// Index within the page (0 is the first candidate; its label is "1."). In the expanded panel,
    /// the row's place in `rows` (hover and highlight go by it).
    var index: Int
    var label: String
    /// The text as drawn: shortened in the middle when it is the only candidate and too wide.
    var text: String
    /// The comment as drawn, with its brackets: " (hint)". Empty when there is none.
    var comment: String
    var labelRect: CGRect
    var textRect: CGRect
    /// Zero when there is no comment.
    var commentRect: CGRect
    /// The area that is highlighted, hovered and clicked.
    var highlightRect: CGRect
    var recommended: Bool
    /// The space kept after the text of a recommended candidate for its mark; zero otherwise.
    var markRect: CGRect
    /// The translation as drawn ("n. now · adv. at present"). Vertical: one line in a column
    /// after the candidates. Horizontal: under the candidate, its lines split by "\n", each
    /// `glossLineHeight` tall from the top of `glossRect`.
    var gloss: String
    var glossRect: CGRect
    /// The height of one line of a horizontal translation; 0 in the vertical layout.
    var glossLineHeight: CGFloat = 0
    /// Issue #69: a cell of the expanded panel after the page: its global index, by which a click
    /// selects it. Nil for the page's own candidates (`index`).
    var globalIndex: Int? = nil
    /// Issue #69: the expanded panel labels only the highlight's row; the others keep the room.
    var labelHidden = false

    /// Every rectangle of the row moved down by `dy`.
    mutating func moveDown(_ dy: CGFloat) {
        for part in [\CandidateRow.labelRect, \.textRect, \.commentRect, \.highlightRect, \.markRect, \.glossRect] {
            self[keyPath: part] = self[keyPath: part].shiftedDown(dy)
        }
    }

    /// Where each line of the translation is drawn: the vertical layout's one line in `glossRect`,
    /// or the horizontal layout's lines one under another (gloss_lines, render_context.h).
    var glossLines: [(text: String, rect: CGRect)] {
        if gloss.isEmpty { return [] }
        if glossLineHeight <= 0 { return [(gloss, glossRect)] }
        var top = glossRect.top
        return gloss.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            let rect = CGRect(left: glossRect.left, top: top, right: glossRect.right,
                              bottom: top + glossLineHeight)
            top += glossLineHeight
            return (String(line), rect)
        }
    }
}

struct CandidateLayoutResult: Equatable {
    var rows: [CandidateRow] = []
    var width: CGFloat = 0
    var height: CGFloat = 0
    /// The measured height of one line of the candidate font.
    var rowHeight: CGFloat = 0
    /// Horizontal: the lines of learning mode translations under the candidates (0: none).
    var glossLines = 0
}

/// The size of the labels and the comments relative to the candidate font.
struct TypeScale: Equatable {
    var label: Double = 1
    var comment: Double = 1

    /// The built-in 1.8.0 look (kGlassLabelScale, kGlassAnnotationScale).
    static let builtIn = TypeScale(label: 0.80, comment: 0.74)

    /// The font of the labels or the comments for a candidate font of `points` typographic points
    /// (LayoutFont, ui/src/layout.cc: the scaled size in pixels, rounded).
    static func font(name: String, points: Int, scale: Double) -> FontSpec {
        if scale == 1 { return FontSpec(name: name, typographicPoints: points) }
        return FontSpec(name: name, size: CGFloat((Double(points) * scale * 96 / 72 + 0.5).rounded(.down)))
    }
}

/// The size of the previous / next page buttons.
struct PageNavigationMetrics: Equatable {
    var buttonWidth: CGFloat = 16
    var gap: CGFloat = 2
    /// Space between the last candidate and the buttons (horizontal layout).
    var leadingGap: CGFloat = 4

    static let standard = PageNavigationMetrics()
}

/// How far the glyphs of a text reach down when the renderer draws it with its top at the top of
/// a rectangle, and the layout makes the rows tall enough for that. Implemented by the measurer of
/// the AppKit layer; the font-less test measurers do not, and their rows are one font line high.
protocol TextExtentMeasuring: TextMeasuring {
    /// The distance from the top of the line to the lowest point drawn, at least the line height:
    /// glyphs of fallback fonts (emoji, symbols, tall marks of other scripts) reach below the line
    /// of the font they were asked in.
    func drawnHeight(of text: String, font: FontSpec) -> CGFloat
}

func formatCandidateComment(_ comment: String) -> String {
    comment.isEmpty ? "" : " (" + comment + ")"
}

/// The height of every row: one line of `font`, or more when the glyphs that will be drawn reach
/// below that line. A candidate can carry an emoji, a symbol or a mark of another script that the
/// font does not have; the system draws it with a fallback font whose glyph is taller than the
/// line of the first font, and the row rectangles are also what the text is clipped to. A
/// measurer that knows (`TextExtentMeasuring`) tells how far the drawn glyphs reach; the others
/// give one line. All rows have the same height, so a page with an emoji is not uneven.
func rowHeight(_ m: RoundedMeasurer, font: FontSpec,
                       texts: [(text: String, font: FontSpec)]) -> CGFloat {
    var height = m.lineHeight(font)
    guard let extents = m.base as? TextExtentMeasuring else { return height }
    for entry in texts where !entry.text.isEmpty {
        height = max(height, max(0, extents.drawnHeight(of: entry.text, font: entry.font)).rounded(.up))
    }
    return height
}

func renderSlack(rowHeight: CGFloat) -> CGFloat {
    max(2, (rowHeight / 4).rounded(.down))
}

func candidateContentRight(_ row: CandidateRow) -> CGFloat {
    row.comment.isEmpty ? row.textRect.right : row.commentRect.right
}

/// `text` shortened to fit `availableWidth` with an ellipsis in the middle: 70% of the room
/// goes to the beginning, 30% to the end. Returns `text` itself when it fits.
///
/// `keepLast` (the expanded panel's narrow cells, issue #69): keep at least the last character
/// when the room is so small that the 30% share would hold none, so the cut is still in the
/// middle; and the room the split leaves unused goes to the beginning.
func truncateMiddle(_ text: String, font: FontSpec, availableWidth: CGFloat,
                    measurer: RoundedMeasurer, keepLast: Bool = false) -> String {
    if measurer.width(text, font) <= availableWidth { return text }

    let characters = Array(text)
    let ellipsis = "\u{2026}"
    let ellipsisWidth = measurer.width(ellipsis, font)
    let target = max(0, availableWidth - ellipsisWidth)
    let prefixTarget = (target * 7 / 10).rounded(.down)
    let suffixTarget = target - prefixTarget

    func longest(_ limit: CGFloat, slice: (Int) -> String) -> Int {
        var low = 0, high = characters.count, best = 0
        while low <= high {
            let middle = (low + high) / 2
            if measurer.width(slice(middle), font) <= limit {
                best = middle
                low = middle + 1
            } else {
                high = middle - 1
            }
        }
        return best
    }
    var bestPrefix = longest(prefixTarget) { String(characters[0..<$0]) }
    var bestSuffix = longest(suffixTarget) { String(characters[(characters.count - $0)...]) }
    if keepLast && bestSuffix == 0 && characters.count > 1 {
        // The last character takes the room the 70/30 split left over, else one of the start's.
        let lastWidth = measurer.width(String(characters[characters.count - 1]), font)
        let prefixWidth = measurer.width(String(characters[0..<bestPrefix]), font)
        if prefixWidth + lastWidth <= target {
            bestSuffix = 1
        } else if bestPrefix > 1 {
            bestPrefix -= 1
            bestSuffix = 1
        }
    }
    if keepLast {
        let suffixWidth = measurer.width(String(characters[(characters.count - bestSuffix)...]), font)
        while bestPrefix + bestSuffix < characters.count
            && measurer.width(String(characters[0..<(bestPrefix + 1)]), font) + suffixWidth <= target {
            bestPrefix += 1
        }
    }
    if bestPrefix + bestSuffix >= characters.count { return text }
    return String(characters[0..<bestPrefix]) + ellipsis
        + String(characters[(characters.count - bestSuffix)...])
}

// MARK: - Horizontal

/// All candidates on one row. A candidate that does not fit the width ends the row (the page
/// then shows fewer candidates: see `rows.count`), except the first one, which is always shown
/// and shortened in the middle when it alone is too wide. `pageTotal` > 1 reserves room for the
/// page buttons at the end of the row.
///
/// Learning mode translations go under their candidates, wrapped onto more lines when long; the
/// page gets the lines its longest one needs, at least `minGlossLines` (the window keeps the height
/// while typing). Kept lines the page does not use are spare height: the row is centred over them
/// and the highlight does not cover them. No translation on the page and `minGlossLines` 0: no gloss lines.
/// `expandButtonWidth` > 0 (issue #69): room for the expanded panel's open / close button after the
/// page buttons, kept like theirs.
func calculateHorizontalLayout(items: [CandidateItem], fontName: String, fontSize: Int,
                               config cfg: LayoutConfig, pageTotal: Int = 1,
                               letterLabels: Bool = false, typeScale: TypeScale = TypeScale(),
                               minGlossLines: Int = 0, expandButtonWidth: CGFloat = 0,
                               measurer base: TextMeasuring) -> CandidateLayoutResult {
    let items = items.map(\.onOneLine)
    let m = RoundedMeasurer(base: base)
    let font = FontSpec(name: fontName, typographicPoints: fontSize)
    // The row height follows the candidate font: the smaller texts sit on its baseline.
    let labelFont = TypeScale.font(name: fontName, points: fontSize, scale: typeScale.label)
    let commentFont = TypeScale.font(name: fontName, points: fontSize, scale: typeScale.comment)
    var result = CandidateLayoutResult()
    let rh = items.isEmpty ? m.lineHeight(font)
        : rowHeight(m, font: font, texts: items.flatMap { [($0.text, font), (formatCandidateComment($0.comment), font)] })
    result.rowHeight = rh
    if items.isEmpty {
        result.width = cfg.minWidth
        result.height = rh + cfg.marginY * 2
        return result
    }
    let slack = renderSlack(rowHeight: rh)

    var maxW = cfg.maxWidth > 0 ? cfg.maxWidth : 600
    var navExtra: CGFloat = 0
    let pageArrows = pageTotal > 1
    if pageArrows || expandButtonWidth > 0 {
        let nav = PageNavigationMetrics.standard
        var buttonsWidth = pageArrows ? nav.buttonWidth * 2 + nav.gap : 0
        if expandButtonWidth > 0 { buttonsWidth += (pageArrows ? nav.gap : 0) + expandButtonWidth }
        let overlap = cfg.hilitePaddingX + nav.leadingGap - cfg.candidateSpacing
        navExtra = buttonsWidth + max(0, overlap)
        maxW = max(1, maxW - navExtra)
    }
    var minW = max(0, cfg.minWidth - navExtra)
    if minW > maxW { minW = maxW }

    // Learning mode translations: under the candidate in the smaller font, in lines at most ten
    // times the gloss line height wide (200 points at 14 points), where most translations fit on
    // one line.
    let glossFont = FontSpec(name: fontName, typographicPoints: glossFontPoint(fontSize: fontSize))
    let glossLineHeight = m.lineHeight(glossFont)
    let glossWrapWidth = glossLineHeight * 10
    var shownLines = 0  // of the page's longest translation

    var x = cfg.marginX
    let y = cfg.marginY

    for (i, item) in items.enumerated() {
        let label = candidateLabel(index: i, letters: letterLabels)
        let labelWidth = m.width(label, labelFont)
        let comment = formatCandidateComment(item.comment)
        let textWidth = m.width(item.text, font)
        let commentWidth = m.width(comment, commentFont)

        let markWidth = item.recommended ? recommendationMarkWidth(rowHeight: rh) : 0
        let cellTextWidth = textWidth + commentWidth + slack + markWidth

        // All senses, never cut: a long translation takes more lines.
        var gloss: [String] = []
        var glossWidth: CGFloat = 0
        if !item.gloss.isEmpty {
            gloss = wrapGlossLines(glossAllSenses(item.gloss), width: glossWrapWidth) { m.width($0, glossFont) }
            for line in gloss { glossWidth = max(glossWidth, m.width(line, glossFont)) }
            // Room for the renderer: the drawn text can be a little wider than it was measured.
            if glossWidth > 0 { glossWidth += slack + (glossWidth / 20).rounded(.down) }
        }
        // The translation starts under the label, so the candidate is as wide as the wider of the two.
        let totalWidth = max(labelWidth + cfg.hiliteSpacing + cellTextWidth, glossWidth)

        // The first candidate is always added; a later one that does not fit ends the row.
        if x > cfg.marginX && x + totalWidth + cfg.candidateSpacing > maxW + cfg.marginX { break }

        let textLeft = x + labelWidth + cfg.hiliteSpacing
        var row = CandidateRow(
            index: i, label: label, text: item.text, comment: comment,
            labelRect: CGRect(left: x, top: y, right: x + labelWidth, bottom: y + rh),
            textRect: CGRect(left: textLeft, top: y, right: textLeft + textWidth + slack, bottom: y + rh),
            commentRect: .zero, highlightRect: .zero, recommended: item.recommended,
            markRect: .zero, gloss: "", glossRect: .zero)
        if !comment.isEmpty {
            row.commentRect = CGRect(left: textLeft + textWidth, top: y,
                                     right: textLeft + textWidth + commentWidth + slack, bottom: y + rh)
        }
        let right = candidateContentRight(row)
        row.markRect = CGRect(left: right, top: y, right: right + markWidth, bottom: y + rh)
        if !gloss.isEmpty {
            row.gloss = gloss.joined(separator: "\n")
            row.glossLineHeight = glossLineHeight
            row.glossRect = CGRect(left: x, top: y + rh, right: x + glossWidth,
                                   bottom: y + rh + CGFloat(gloss.count) * glossLineHeight)
            shownLines = max(shownLines, gloss.count)
        }
        let bounds = CGRect(left: row.labelRect.left, top: y, right: max(right + markWidth, row.glossRect.right),
                            bottom: y + rh)
        row.highlightRect = bounds.insetBy(dx: -cfg.hilitePaddingX, dy: -cfg.hilitePaddingY)
        result.rows.append(row)
        x += totalWidth + cfg.candidateSpacing
    }

    // Every candidate's box takes the page's gloss lines, its own translation at their top. The
    // lines only kept (minGlossLines) are spare height: the row is centred in it.
    let glossLines = max(shownLines, minGlossLines)
    let glossHeight = CGFloat(glossLines) * glossLineHeight
    let rowOffset = (CGFloat(glossLines - shownLines) * glossLineHeight / 2).rounded(.down)
    for i in result.rows.indices {
        result.rows[i].highlightRect = result.rows[i].highlightRect.settingBottom(
            result.rows[i].highlightRect.bottom + CGFloat(shownLines) * glossLineHeight)
        result.rows[i].moveDown(rowOffset)
    }
    result.glossLines = glossLines

    // Only one candidate fits: shorten it in the middle when it is wider than the window.
    if result.rows.count == 1 {
        var row = result.rows[0]
        let available = maxW - cfg.marginX * 2 - (row.textRect.left - row.labelRect.left)
            - cfg.candidateSpacing
        let commentWidth = row.comment.isEmpty ? 0 : m.width(row.comment, commentFont)
        let mainWidth = max(0, available - commentWidth - slack)
        let shortened = truncateMiddle(row.text, font: font, availableWidth: mainWidth, measurer: m)
        if shortened != row.text {
            row.text = shortened
            let width = m.width(shortened, font)
            row.textRect = CGRect(left: row.textRect.left, top: row.textRect.top,
                                  right: row.textRect.left + width + slack, bottom: row.textRect.bottom)
            if !row.comment.isEmpty {
                let left = row.textRect.left + width
                row.commentRect = CGRect(left: left, top: row.commentRect.top,
                                         right: left + commentWidth + slack, bottom: row.commentRect.bottom)
            }
            let markWidth = row.markRect.width
            let markLeft = candidateContentRight(row)
            row.markRect = CGRect(left: markLeft, top: row.markRect.top,
                                  right: markLeft + markWidth, bottom: row.markRect.bottom)
            row.highlightRect = CGRect(left: row.highlightRect.left, top: row.highlightRect.top,
                                       right: max(row.markRect.right, row.glossRect.right) + cfg.hilitePaddingX,
                                       bottom: row.highlightRect.bottom)
            result.rows[0] = row
        }
    }

    // The width follows the last candidate, within [min, max]; the page buttons come on top.
    var contentWidth = cfg.marginX
    if let last = result.rows.last {
        contentWidth = max(candidateContentRight(last), last.markRect.right, last.glossRect.right) + cfg.candidateSpacing
    }
    var width = contentWidth + cfg.marginX
    if width > maxW { width = maxW }
    if width < minW { width = minW }
    result.width = width + navExtra
    result.height = rh + glossHeight + cfg.marginY * 2
    return result
}

// MARK: - Vertical

/// One candidate per row, in columns: labels, texts (with comments), and the learning mode
/// translations, which give way first when the window is too narrow. Rows past
/// `config.maxHeight` are left out. The width follows the content, not `minWidth`.
func calculateVerticalLayout(items: [CandidateItem], fontName: String, fontSize: Int,
                             config cfg: LayoutConfig, letterLabels: Bool = false,
                             typeScale: TypeScale = TypeScale(),
                             measurer base: TextMeasuring) -> CandidateLayoutResult {
    let items = items.map(\.onOneLine)
    let m = RoundedMeasurer(base: base)
    let font = FontSpec(name: fontName, typographicPoints: fontSize)
    let labelFont = TypeScale.font(name: fontName, points: fontSize, scale: typeScale.label)
    let commentFont = TypeScale.font(name: fontName, points: fontSize, scale: typeScale.comment)
    var result = CandidateLayoutResult()
    let glossFont = FontSpec(name: fontName, typographicPoints: glossFontPoint(fontSize: fontSize))
    let rh = items.isEmpty ? m.lineHeight(font) : rowHeight(m, font: font, texts: items.flatMap {
        [($0.text, font), (formatCandidateComment($0.comment), font),
         (glossDisplayText($0.gloss, count: Int.max), glossFont)]
    })
    result.rowHeight = rh
    if items.isEmpty {
        result.width = cfg.minWidth
        result.height = rh + cfg.marginY * 2
        return result
    }
    let slack = renderSlack(rowHeight: rh)
    let maxW = cfg.maxWidth > 0 ? cfg.maxWidth : 600
    let maxH = cfg.maxHeight > 0 ? cfg.maxHeight : 0  // 0: no limit

    // Learning mode translations: a column after the candidates in a smaller font, with the
    // senses that fit.
    var senseCounts = [Int](repeating: 0, count: items.count)
    var widestGloss: CGFloat = 0

    // First pass: the widest label and text columns.
    var widestLabel: CGFloat = 0, widestText: CGFloat = 0
    for (i, item) in items.enumerated() {
        let labelWidth = m.width(candidateLabel(index: i, letters: letterLabels), labelFont)
        let comment = formatCandidateComment(item.comment)
        let textWidth = m.width(item.text, font) + m.width(comment, commentFont) + slack
            + (item.recommended ? recommendationMarkWidth(rowHeight: rh) : 0)
        widestLabel = max(widestLabel, labelWidth)
        widestText = max(widestText, textWidth)
        if !item.gloss.isEmpty {
            senseCounts[i] = decodeCandidateGloss(item.gloss).count
            let glossWidth = m.width(glossDisplayText(item.gloss, count: senseCounts[i]), glossFont)
            widestGloss = max(widestGloss, glossWidth)
        }
    }

    // Room for the renderer: the drawn text can be a little wider than it was measured.
    let glossSlack: CGFloat = widestGloss > 0 ? slack + (widestGloss / 20).rounded(.down) : 0
    widestGloss += glossSlack
    let textX = cfg.marginX + widestLabel + cfg.hiliteSpacing
    let glossGap: CGFloat = widestGloss > 0 ? (rh * 3 / 5).rounded(.down) : 0

    // Clamp the columns to the available space: the translations give way first.
    let availableTextWidth = maxW - textX - cfg.hilitePaddingX - cfg.marginX
    if widestGloss > 0 && widestText + glossGap + widestGloss > availableTextWidth {
        widestGloss = max(rh * 4, availableTextWidth - widestText - glossGap)
    }
    if widestText + glossGap + widestGloss > availableTextWidth {
        widestText = max(0, availableTextWidth - glossGap - widestGloss)
    }
    let glossX = textX + widestText + glossGap

    // Second pass: the rows, until the height limit.
    var y = cfg.marginY
    for (i, item) in items.enumerated() {
        if maxH > 0 && y + rh + cfg.marginY > maxH { break }

        let comment = formatCandidateComment(item.comment)
        let textWidth = m.width(item.text, font)
        let textRight = comment.isEmpty ? textX + widestText : textX + textWidth + slack
        var row = CandidateRow(
            index: i, label: candidateLabel(index: i, letters: letterLabels), text: item.text,
            comment: comment,
            labelRect: CGRect(left: cfg.marginX, top: y, right: cfg.marginX + widestLabel, bottom: y + rh),
            textRect: CGRect(left: textX, top: y, right: textRight, bottom: y + rh),
            commentRect: .zero, highlightRect: .zero, recommended: item.recommended,
            markRect: .zero, gloss: "", glossRect: .zero)
        if !comment.isEmpty {
            let commentWidth = m.width(comment, commentFont)
            row.commentRect = CGRect(left: textX + textWidth, top: y,
                                     right: textX + textWidth + commentWidth + slack, bottom: y + rh)
        }
        if item.recommended {
            let right = comment.isEmpty ? textX + textWidth + slack : row.commentRect.right
            row.markRect = CGRect(left: right, top: y,
                                  right: right + recommendationMarkWidth(rowHeight: rh), bottom: y + rh)
        }
        if senseCounts[i] > 0 {
            // Drop senses from the end until the rest fit; one sense is kept.
            var count = senseCounts[i]
            row.gloss = glossDisplayText(item.gloss, count: count)
            while count > 1 && m.width(row.gloss, glossFont) + glossSlack > widestGloss {
                count -= 1
                row.gloss = glossDisplayText(item.gloss, count: count)
            }
            row.glossRect = CGRect(left: glossX, top: y, right: glossX + widestGloss, bottom: y + rh)
        }
        let bounds = CGRect(left: row.labelRect.left, top: y,
                            right: widestGloss > 0 ? glossX + widestGloss : textX + widestText,
                            bottom: y + rh)
        row.highlightRect = bounds.insetBy(dx: -cfg.hilitePaddingX, dy: -cfg.hilitePaddingY)
        result.rows.append(row)
        y += rh + cfg.rowSpacing
    }

    // Only one row: shorten its text in the middle when it is wider than its column.
    if result.rows.count == 1 {
        var row = result.rows[0]
        let commentWidth = row.comment.isEmpty ? 0 : m.width(row.comment, commentFont)
        let mainWidth = max(0, widestText - commentWidth - slack)
        let shortened = truncateMiddle(row.text, font: font, availableWidth: mainWidth, measurer: m)
        if shortened != row.text {
            row.text = shortened
            let width = m.width(shortened, font)
            row.textRect = CGRect(left: row.textRect.left, top: row.textRect.top,
                                  right: row.textRect.left + width + slack, bottom: row.textRect.bottom)
            if !row.comment.isEmpty {
                let left = row.textRect.left + width
                row.commentRect = CGRect(left: left, top: row.commentRect.top,
                                         right: left + commentWidth + slack, bottom: row.commentRect.bottom)
            }
            result.rows[0] = row
        }
    }

    // The width follows the content: minWidth is a floor of the horizontal layout only, and
    // would leave an empty strip to the right of short words. The preedit and the page buttons
    // widen the window on their own.
    result.width = (widestGloss > 0 ? glossX + widestGloss : textX + widestText)
        + cfg.hilitePaddingX + cfg.marginX
    if cfg.maxWidth > 0 && result.width > cfg.maxWidth { result.width = cfg.maxWidth }
    if !result.rows.isEmpty { y -= cfg.rowSpacing }
    result.height = y + cfg.marginY
    return result
}
