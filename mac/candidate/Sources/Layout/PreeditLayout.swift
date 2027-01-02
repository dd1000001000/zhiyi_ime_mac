// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The preedit line shown inside the candidate window (the letters typed so far, the part that is
// being converted set off by small gaps, syllable separators, corrected keys, the aux code and a
// text cursor). Port of the preedit part of CandidateWindow::update_content in
// ui/src/candidate_window.cc (Windows 1.8.3).
//
// Offsets (cursor, converted prefix, focused range) are byte offsets into the UTF-8 text, as the
// engine gives them.

import CoreGraphics
import Foundation

/// Issue #64: a stretch of typed keys the highlighted candidate reads as other letters (shared
/// KeyRange): offsets into the preedit, `end` after the last one.
struct KeyRange: Equatable, Sendable {
    var begin: Int
    var end: Int

    init(_ begin: Int, _ end: Int) {
        self.begin = begin
        self.end = end
    }

    /// Those inside `begin`..<`end` (key_ranges_within). It is only a look: a range that is not goes,
    /// the others stay.
    static func within(_ ranges: [KeyRange], _ begin: Int, _ end: Int) -> [KeyRange] {
        ranges.filter { begin <= $0.begin && $0.begin < $0.end && $0.end <= end }
    }
}

struct PreeditInput: Equatable {
    var text: String
    var cursor: Int
    var convertedPrefix: Int
    var focusedStart: Int
    var focusedEnd: Int
    var hasSyllableBoundaries: Bool
    /// The aux-code lead key and letters at the end of the text, in bytes; 0 for none.
    var auxSuffixBytes: Int
    /// Issue #64: the typed keys the highlighted candidate reads as other letters (the typos it
    /// corrected), in bytes and in order. They are drawn faded and struck through.
    var correctedKeys: [KeyRange]

    /// Offsets are moved back onto a character boundary, and a focused range that does not fit
    /// the text (or is empty at 0) becomes "no focus" (an empty range at the end). A corrected range
    /// is checked as given, before any of that, as the Windows window checks it
    /// (candidate_window.cc, update_content): one that is empty, starts before the converted part
    /// ends, or ends past the text or inside the aux suffix is dropped, not cut down to fit.
    /// One that passes is then moved back onto character boundaries, and is dropped if that empties
    /// it. The others stay.
    init(text: String, cursor: Int, convertedPrefix: Int = 0, focusedStart: Int? = nil,
         focusedEnd: Int? = nil, hasSyllableBoundaries: Bool = false, auxSuffixBytes: Int = 0,
         correctedKeys: [KeyRange] = []) {
        let bytes = Array(text.utf8)
        func clamp(_ offset: Int) -> Int {
            var value = min(max(0, offset), bytes.count)
            while value > 0 && value < bytes.count && (bytes[value] & 0xC0) == 0x80 { value -= 1 }
            return value
        }
        self.text = text
        self.cursor = clamp(cursor)
        self.convertedPrefix = clamp(convertedPrefix)
        var start = clamp(focusedStart ?? bytes.count)
        var end = clamp(focusedEnd ?? bytes.count)
        if start < self.convertedPrefix || end < start {
            start = bytes.count
            end = bytes.count
        } else if start == 0 && end == 0 && !bytes.isEmpty {
            start = bytes.count
            end = bytes.count
        }
        self.focusedStart = start
        self.focusedEnd = end
        self.hasSyllableBoundaries = hasSyllableBoundaries
        // A suffix that reaches into the converted part is not one (candidate_window.cc).
        if auxSuffixBytes > 0 && auxSuffixBytes <= bytes.count - self.convertedPrefix {
            self.auxSuffixBytes = bytes.count - clamp(bytes.count - auxSuffixBytes)
        } else {
            self.auxSuffixBytes = 0
        }
        self.correctedKeys = KeyRange.within(correctedKeys, self.convertedPrefix,
                                             bytes.count - self.auxSuffixBytes)
            .map { KeyRange(clamp($0.begin), clamp($0.end)) }
            .filter { $0.begin < $0.end }
    }

    /// The text with the cursor at its end and nothing converted or focused.
    static func plain(_ text: String) -> PreeditInput {
        PreeditInput(text: text, cursor: text.utf8.count)
    }
}

enum PreeditRunKind: Equatable {
    case converted
    case active
    case separator
    /// The aux-code lead key and letters, in the accent colour, or in the warning colour when they
    /// match no candidate.
    case auxSuffix
    case auxError
    /// Issue #64: typed keys the highlighted candidate reads as other letters, faded and struck
    /// through.
    case corrected
}

/// A piece of the preedit drawn in one style.
struct PreeditRun: Equatable {
    var text: String
    var rect: CGRect
    var kind: PreeditRunKind
    /// Inside the focused part (the part being converted). Since Windows 1.8.3 it has no box and no
    /// colour of its own; the cursor's idle colour still depends on it (`cursorInFocus`).
    var focused: Bool
}

/// The preedit line, in window content coordinates, before the candidates are moved below it.
struct PreeditGeometry: Equatable {
    var runs: [PreeditRun] = []
    /// The line itself, from margin to margin; zero when there is no preedit.
    var rect: CGRect = .zero
    /// The text cursor (zero at the end of the text, or when it does not fit).
    var cursorRect: CGRect = .zero
    var cursorInFocus = false
    /// Where a skin's picture before the text goes; zero without one.
    var iconRect: CGRect = .zero
    /// The height of the line: the text, at least a candidate row and the skin's picture.
    var contentHeight: CGFloat = 0
    /// The width the line needs (to the right edge of its content plus the margin).
    var requiredWidth: CGFloat = 0
    /// The line was wider than the window: it is scrolled so that its end (or the cursor) shows,
    /// and its first run is an ellipsis.
    var scrolled = false
}

/// A skin's picture at the left of the preedit line: its drawn size and the gap to the text, in
/// points. The text moves right by both.
struct PreeditIconMetrics: Equatable {
    var width: CGFloat
    var height: CGFloat
    var gap: CGFloat
}

/// Fixed gaps of the preedit cursor, in points.
enum PreeditMetrics {
    /// The width of the text cursor (the Windows minimum, 2 DIPs; macOS has no caret width setting).
    static let cursorWidth: CGFloat = 2
    static let cursorTextGap: CGFloat = 1
    static let cursorHeightPercent = 80
}

private func slack(_ height: CGFloat) -> CGFloat { max(2, (height / 4).rounded(.down)) }

private func appendRuns(_ runs: inout [PreeditRun], text: String, kind: PreeditRunKind,
                        hasSyllableBoundaries: Bool, focused: Bool, top: CGFloat, height: CGFloat,
                        x: inout CGFloat, measure: (String) -> CGFloat) {
    let bytes = Array(text.utf8)
    var begin = 0
    while begin < bytes.count {
        var separator: Int? = nil
        if hasSyllableBoundaries && kind != .converted {
            separator = bytes[begin...].firstIndex(of: UInt8(ascii: "'"))
        }
        let end = separator ?? bytes.count
        if end > begin {
            let piece = String(decoding: bytes[begin..<end], as: UTF8.self)
            let width = measure(piece)
            runs.append(PreeditRun(
                text: piece,
                rect: CGRect(left: x, top: top, right: x + width + slack(height), bottom: top + height),
                kind: kind, focused: focused))
            x += width
        }
        guard let separatorIndex = separator else { break }
        let width = measure("'")
        runs.append(PreeditRun(
            text: "'",
            rect: CGRect(left: x, top: top, right: x + width + slack(height), bottom: top + height),
            kind: .separator, focused: focused))
        x += width
        begin = separatorIndex + 1
    }
}

/// The runs over bytes [begin, end) of the preedit become `kind` (the aux suffix, the corrected
/// keys of issue #64); a run across either end is split there, each piece but the last as wide as
/// its text (mark_preedit_runs, ui/src/candidate_window.cc).
private func markRuns(_ runs: [PreeditRun], begin: Int, end: Int, kind: PreeditRunKind,
                      measure: (String) -> CGFloat) -> [PreeditRun] {
    var adjusted: [PreeditRun] = []
    var runBegin = 0
    for original in runs {
        let bytes = Array(original.text.utf8)
        let runEnd = runBegin + bytes.count
        var from = runBegin
        var left = original.rect.left
        for to in [begin, end, runEnd] {
            if to <= from || to > runEnd { continue }
            var piece = original
            piece.text = String(decoding: bytes[(from - runBegin)..<(to - runBegin)], as: UTF8.self)
            if from >= begin && to <= end { piece.kind = kind }
            let right = to < runEnd ? left + measure(piece.text) : original.rect.right
            piece.rect = CGRect(left: left, top: original.rect.top, right: right, bottom: original.rect.bottom)
            left = right
            adjusted.append(piece)
            from = to
        }
        runBegin = runEnd
    }
    return adjusted
}

/// An aux code that matches nothing under "Increase contrast", where the colours do not tell: a
/// "×" after the preedit (append_aux_error_mark, ui/src/candidate_window.cc).
private func appendAuxErrorMark(_ runs: inout [PreeditRun], measure: (String) -> CGFloat) {
    guard let last = runs.last else { return }
    let mark = "\u{00D7}"
    let left = last.rect.left + measure(last.text)
    runs.append(PreeditRun(
        text: mark,
        rect: CGRect(left: left, top: last.rect.top, right: left + measure(mark) + slack(last.rect.height),
                     bottom: last.rect.bottom),
        kind: .auxError, focused: last.focused))
}

/// Opens a gap of `slotWidth` at byte offset `cursor` for the text cursor: later runs move
/// right, and a run that contains the cursor is split in two.
private func insertCursorSlot(_ runs: [PreeditRun], cursor: Int, caretX: CGFloat, slotWidth: CGFloat,
                              measure: (String) -> CGFloat) -> [PreeditRun] {
    var adjusted: [PreeditRun] = []
    var runBegin = 0
    var inserted = false
    for original in runs {
        let runEnd = runBegin + original.text.utf8.count
        if inserted || cursor == runBegin {
            inserted = true
            var shifted = original
            shifted.rect = original.rect.shiftedRight(slotWidth)
            adjusted.append(shifted)
        } else if cursor > runBegin && cursor < runEnd {
            inserted = true
            let bytes = Array(original.text.utf8)
            let split = cursor - runBegin
            var prefix = original
            prefix.text = String(decoding: bytes[0..<split], as: UTF8.self)
            prefix.rect = original.rect.settingRight(original.rect.left + measure(prefix.text))
            adjusted.append(prefix)

            var suffix = original
            suffix.text = String(decoding: bytes[split...], as: UTF8.self)
            let left = caretX + slotWidth
            suffix.rect = CGRect(left: left, top: original.rect.top,
                                 right: left + measure(suffix.text) + slack(original.rect.height),
                                 bottom: original.rect.bottom)
            adjusted.append(suffix)
        } else {
            adjusted.append(original)
        }
        runBegin = runEnd
    }
    return adjusted
}

/// Lays the preedit out. `rowHeight` is the height of a candidate row (the preedit line is at
/// least that tall); `measure` measures text in the preedit font and `measuredHeight` is that
/// font's line height; `currentWidth` is the width the candidate rows already need (the line may
/// widen the window up to `config.maxWidth`). `auxError`: the aux suffix matches no candidate;
/// `markAuxError` adds a "×" after the text for it (Increase contrast, where the warning colour
/// is not drawn). `icon`: a skin's picture before the text.
///
/// As Windows 1.8.3: the focused part has no box, only a gap of `preeditBoundaryGap` on each side
/// where there is text beside it; a line wider than the window scrolls so that its end, or the
/// cursor, shows, with an ellipsis at the left (#61).
func calculatePreeditGeometry(_ preedit: PreeditInput, config cfg: LayoutConfig, rowHeight: CGFloat,
                              textHeight measuredHeight: CGFloat, currentWidth: CGFloat,
                              cursorWidth: CGFloat = PreeditMetrics.cursorWidth,
                              auxError: Bool = false, markAuxError: Bool = false,
                              icon: PreeditIconMetrics? = nil,
                              measure: (String) -> CGFloat) -> PreeditGeometry {
    var geometry = PreeditGeometry()
    let bytes = Array(preedit.text.utf8)
    func sub(_ from: Int, _ to: Int) -> String { String(decoding: bytes[from..<to], as: UTF8.self) }

    let convertedGap = max(0, cfg.preeditConfirmedGap)
    let boundaryGap = max(0, cfg.preeditBoundaryGap)
    let cursorTextGap = max(1, PreeditMetrics.cursorTextGap)
    let cursorSlotWidth = cursorWidth + cursorTextGap * 2

    let textHeight = measuredHeight > 0 ? measuredHeight : rowHeight
    let rowH = rowHeight > 0 ? rowHeight : textHeight
    let iconSpace = icon.map { $0.width + $0.gap } ?? 0
    let textLeft = cfg.marginX + iconSpace
    let contentHeight = max(textHeight, rowH, icon?.height ?? 0)
    let textTop = cfg.marginY + ((contentHeight - textHeight) / 2).rounded(.down)
    var x = textLeft
    if let icon {
        let top = cfg.marginY + ((contentHeight - icon.height) / 2).rounded(.down)
        geometry.iconRect = CGRect(x: cfg.marginX, y: top, width: icon.width, height: icon.height)
    }

    let converted = min(preedit.convertedPrefix, bytes.count)
    let focusedStart = max(converted, min(preedit.focusedStart, bytes.count))
    let focusedEnd = max(focusedStart, min(preedit.focusedEnd, bytes.count))
    let convertedText = sub(0, converted)
    let beforeFocus = sub(converted, focusedStart)
    let focusedText = sub(focusedStart, focusedEnd)
    let afterFocus = sub(focusedEnd, bytes.count)
    let boundaries = preedit.hasSyllableBoundaries

    if !convertedText.isEmpty {
        appendRuns(&geometry.runs, text: convertedText, kind: .converted,
                   hasSyllableBoundaries: boundaries, focused: false, top: textTop,
                   height: textHeight, x: &x, measure: measure)
        x += convertedGap
    }
    appendRuns(&geometry.runs, text: beforeFocus, kind: .active, hasSyllableBoundaries: boundaries,
               focused: false, top: textTop, height: textHeight, x: &x, measure: measure)
    if !focusedText.isEmpty {
        if !beforeFocus.isEmpty { x += boundaryGap }
        appendRuns(&geometry.runs, text: focusedText, kind: .active,
                   hasSyllableBoundaries: boundaries, focused: true, top: textTop,
                   height: textHeight, x: &x, measure: measure)
        if focusedEnd < bytes.count { x += boundaryGap }
    }
    appendRuns(&geometry.runs, text: afterFocus, kind: .active, hasSyllableBoundaries: boundaries,
               focused: false, top: textTop, height: textHeight, x: &x, measure: measure)
    // PreeditInput has checked all of these against the text: the corrected keys first, then the
    // aux suffix after them.
    for keys in preedit.correctedKeys {
        geometry.runs = markRuns(geometry.runs, begin: keys.begin, end: keys.end,
                                 kind: .corrected, measure: measure)
    }
    if preedit.auxSuffixBytes > 0 {
        geometry.runs = markRuns(geometry.runs, begin: bytes.count - preedit.auxSuffixBytes,
                                 end: bytes.count, kind: auxError ? .auxError : .auxSuffix,
                                 measure: measure)
        if auxError && markAuxError { appendAuxErrorMark(&geometry.runs, measure: measure) }
    }

    // x of the text cursor in front of the character at byte offset `cursor`.
    func cursorX(_ cursor: Int) -> CGFloat {
        let cursor = min(cursor, bytes.count)
        var position = textLeft
        if cursor < converted { return position + measure(sub(0, cursor)) }
        position += measure(convertedText)
        if !convertedText.isEmpty { position += convertedGap }
        if cursor < focusedStart { return position + measure(sub(converted, cursor)) }
        position += measure(beforeFocus)
        if !beforeFocus.isEmpty && !focusedText.isEmpty { position += boundaryGap }
        if cursor <= focusedEnd { return position + measure(sub(focusedStart, cursor)) }
        if !focusedText.isEmpty { position += measure(focusedText) + boundaryGap }
        return position + measure(sub(focusedEnd, cursor))
    }

    let drawsCursor = preedit.cursor < bytes.count
    var cursorSlotRight: CGFloat? = nil  // the right edge of the cursor's slot, when it is drawn
    if drawsCursor {
        let caretX = cursorX(preedit.cursor)
        cursorSlotRight = caretX + cursorSlotWidth
        geometry.cursorInFocus = !focusedText.isEmpty && preedit.cursor >= focusedStart
            && preedit.cursor <= focusedEnd
        let height = max(1, ((textHeight * CGFloat(PreeditMetrics.cursorHeightPercent) + 50) / 100)
            .rounded(.down))
        let top = textTop + ((textHeight - height) / 2).rounded(.down)
        geometry.cursorRect = CGRect(left: caretX + cursorTextGap, top: top,
                                     right: caretX + cursorTextGap + cursorWidth, bottom: top + height)
        geometry.runs = insertCursorSlot(geometry.runs, cursor: preedit.cursor, caretX: caretX,
                                         slotWidth: cursorSlotWidth, measure: measure)
        x += cursorSlotWidth
    }

    // The window is wide enough for the last glyph's overhang (the run's slack) too.
    let lineRight = max(x, geometry.runs.last?.rect.right ?? x)
    var requiredWidth = lineRight + cfg.marginX
    if cfg.maxWidth > 0 { requiredWidth = min(requiredWidth, cfg.maxWidth) }
    geometry.requiredWidth = requiredWidth
    geometry.contentHeight = contentHeight

    // Everything stays between the margins of the (possibly widened) window.
    let width = max(currentWidth, requiredWidth)
    var clipLeft = textLeft
    let clipRight = max(clipLeft, width - cfg.marginX)

    // A line wider than the window (a long sentence typed with the pinyin line on, #61) scrolls so
    // its end, or the cursor, stays in view: everything moves left, runs left of the line drop
    // off, the first one kept loses its leading characters, and an ellipsis at the left says the
    // line goes on.
    var ellipsis: PreeditRun? = nil
    let keepRight = cursorSlotRight.map { min(x, $0) } ?? lineRight
    if keepRight > clipRight {
        let mark = "\u{2026}"
        let ellipsisWidth = measure(mark) + slack(textHeight)
        let runsLeft = min(clipRight, clipLeft + ellipsisWidth)
        let shift = keepRight - clipRight
        if geometry.cursorRect.width > 0 { geometry.cursorRect = geometry.cursorRect.shiftedRight(-shift) }
        var kept: [PreeditRun] = []
        for original in geometry.runs {
            var run = original
            run.rect = run.rect.shiftedRight(-shift)
            if run.rect.left < runsLeft {
                let textRight = run.rect.left + measure(run.text)
                if textRight <= runsLeft { continue }
                // Leading characters go, one code point at a time, until the rest starts inside.
                var rest = Substring.UnicodeScalarView(run.text.unicodeScalars)
                var restWidth: CGFloat = 0
                while !rest.isEmpty {
                    rest.removeFirst()
                    restWidth = measure(String(rest))
                    if textRight - restWidth >= runsLeft { break }
                }
                if rest.isEmpty { continue }
                run.text = String(rest)
                run.rect = run.rect.settingLeft(textRight - restWidth)
            }
            kept.append(run)
        }
        geometry.runs = kept
        ellipsis = PreeditRun(text: mark,
                              rect: CGRect(left: clipLeft, top: textTop, right: runsLeft,
                                           bottom: textTop + textHeight),
                              kind: .separator, focused: false)
        clipLeft = runsLeft
        geometry.scrolled = true
    }
    func clip(_ rect: CGRect) -> CGRect {
        let left = min(max(rect.left, clipLeft), clipRight)
        let right = min(max(rect.right, left), clipRight)
        return CGRect(left: left, top: rect.top, right: right, bottom: rect.bottom)
    }
    if drawsCursor {
        geometry.cursorRect = clip(geometry.cursorRect)
        if geometry.cursorRect.width <= 0 || geometry.cursorRect.height <= 0 { geometry.cursorRect = .zero }
    }
    geometry.runs = geometry.runs.map { run in
        var clipped = run
        clipped.rect = clip(run.rect)
        return clipped
    }
    if let ellipsis { geometry.runs.insert(ellipsis, at: 0) }
    geometry.rect = CGRect(left: cfg.marginX, top: cfg.marginY, right: width - cfg.marginX,
                           bottom: cfg.marginY + contentHeight)
    return geometry
}
