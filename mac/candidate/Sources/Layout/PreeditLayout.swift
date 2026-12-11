// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The preedit line shown inside the candidate window (the letters typed so far, with the part
// that is being converted highlighted, syllable separators and a text cursor). Port of the
// preedit part of CandidateWindow::update in ui/src/candidate_window.cc.
//
// Offsets (cursor, converted prefix, focused range) are byte offsets into the UTF-8 text, as the
// engine gives them.

import CoreGraphics
import Foundation

struct PreeditInput: Equatable {
    var text: String
    var cursor: Int
    var convertedPrefix: Int
    var focusedStart: Int
    var focusedEnd: Int
    var hasSyllableBoundaries: Bool
    /// The aux-code lead key and letters at the end of the text, in bytes; 0 for none.
    var auxSuffixBytes: Int

    /// Offsets are moved back onto a character boundary, and a focused range that does not fit
    /// the text (or is empty at 0) becomes "no focus" (an empty range at the end).
    init(text: String, cursor: Int, convertedPrefix: Int = 0, focusedStart: Int? = nil,
         focusedEnd: Int? = nil, hasSyllableBoundaries: Bool = false, auxSuffixBytes: Int = 0) {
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
}

/// A piece of the preedit drawn in one style.
struct PreeditRun: Equatable {
    var text: String
    var rect: CGRect
    var kind: PreeditRunKind
    var focused: Bool
}

/// The preedit line, in window content coordinates, before the candidates are moved below it.
struct PreeditGeometry: Equatable {
    var runs: [PreeditRun] = []
    /// The line itself, from margin to margin; zero when there is no preedit.
    var rect: CGRect = .zero
    /// The highlighted part (zero when nothing is focused).
    var activeRect: CGRect = .zero
    /// The text cursor (zero at the end of the text, or when it does not fit).
    var cursorRect: CGRect = .zero
    var cursorInFocus = false
    var cornerRadius: CGFloat = 0
    var borderWidth: CGFloat = 0
    /// Where a skin's picture before the text goes; zero without one.
    var iconRect: CGRect = .zero
    /// The height of the line including the highlight padding.
    var contentHeight: CGFloat = 0
    /// The width the line needs (to the right edge of its content plus the margin).
    var requiredWidth: CGFloat = 0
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
    static let cursorBorderGap: CGFloat = 1
    static let cursorTextGap: CGFloat = 1
    static let cursorHeightPercent = 80
}

private func appendRuns(_ runs: inout [PreeditRun], text: String, kind: PreeditRunKind,
                        hasSyllableBoundaries: Bool, focused: Bool, top: CGFloat, height: CGFloat,
                        x: inout CGFloat, measure: (String) -> CGFloat) {
    let bytes = Array(text.utf8)
    let slack = max(2, (height / 4).rounded(.down))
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
                rect: CGRect(left: x, top: top, right: x + width + slack, bottom: top + height),
                kind: kind, focused: focused))
            x += width
        }
        guard let separatorIndex = separator else { break }
        let width = measure("'")
        runs.append(PreeditRun(
            text: "'",
            rect: CGRect(left: x, top: top, right: x + width + slack, bottom: top + height),
            kind: .separator, focused: focused))
        x += width
        begin = separatorIndex + 1
    }
}

/// Gives the bytes from `suffixStart` on the kind `kind`; a run that contains that offset is split
/// there (mark_preedit_aux_suffix, ui/src/candidate_window.cc).
private func markAuxSuffix(_ runs: [PreeditRun], from suffixStart: Int, kind: PreeditRunKind,
                           measure: (String) -> CGFloat) -> [PreeditRun] {
    var adjusted: [PreeditRun] = []
    var runBegin = 0
    for original in runs {
        let runEnd = runBegin + original.text.utf8.count
        if suffixStart > runBegin && suffixStart < runEnd {
            let bytes = Array(original.text.utf8)
            let split = suffixStart - runBegin
            var prefix = original
            prefix.text = String(decoding: bytes[0..<split], as: UTF8.self)
            let prefixWidth = measure(prefix.text)
            prefix.rect = original.rect.settingRight(original.rect.left + prefixWidth)
            adjusted.append(prefix)

            var suffix = original
            suffix.text = String(decoding: bytes[split...], as: UTF8.self)
            suffix.kind = kind
            let left = original.rect.left + prefixWidth
            suffix.rect = CGRect(left: left, top: original.rect.top,
                                 right: left + measure(suffix.text) + max(2, (original.rect.height / 4).rounded(.down)),
                                 bottom: original.rect.bottom)
            adjusted.append(suffix)
        } else {
            var run = original
            if runBegin >= suffixStart { run.kind = kind }
            adjusted.append(run)
        }
        runBegin = runEnd
    }
    return adjusted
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
            let height = original.rect.height
            suffix.rect = CGRect(left: left, top: original.rect.top,
                                 right: left + measure(suffix.text) + max(2, (height / 4).rounded(.down)),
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
func calculatePreeditGeometry(_ preedit: PreeditInput, config cfg: LayoutConfig, rowHeight: CGFloat,
                              textHeight measuredHeight: CGFloat, currentWidth: CGFloat,
                              cursorWidth: CGFloat = PreeditMetrics.cursorWidth,
                              auxError: Bool = false, markAuxError: Bool = false,
                              icon: PreeditIconMetrics? = nil,
                              measure: (String) -> CGFloat) -> PreeditGeometry {
    var geometry = PreeditGeometry()
    let bytes = Array(preedit.text.utf8)
    func sub(_ from: Int, _ to: Int) -> String { String(decoding: bytes[from..<to], as: UTF8.self) }

    let paddingX = max(0, cfg.preeditHighlightPaddingX)
    let paddingY = max(0, cfg.preeditHighlightPaddingY)
    let convertedGap = max(0, cfg.preeditConfirmedGap)
    let boundaryGap = max(0, cfg.preeditBoundaryGap)
    geometry.cornerRadius = max(0, cfg.preeditHighlightCorner)
    geometry.borderWidth = max(0, cfg.preeditHighlightBorderWidth)
    let cursorBorderGap = max(1, PreeditMetrics.cursorBorderGap)
    let cursorTextGap = max(1, PreeditMetrics.cursorTextGap)
    let cursorSlotWidth = cursorWidth + cursorTextGap * 2
    let cursorSafeInset = ((geometry.borderWidth + 1) / 2).rounded(.down) + cursorBorderGap
    let cursorHorizontalSafeInset = cursorSafeInset + geometry.cornerRadius
    let focusedPaddingLeft = max(paddingX, cursorHorizontalSafeInset)
    let focusedPaddingRight = max(paddingX, cursorHorizontalSafeInset)

    let textHeight = measuredHeight > 0 ? measuredHeight : rowHeight
    let rowH = rowHeight > 0 ? rowHeight : textHeight
    let iconSpace = icon.map { $0.width + $0.gap } ?? 0
    let textLeft = cfg.marginX + iconSpace
    let contentHeight = max(textHeight + paddingY * 2, rowH, icon?.height ?? 0)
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
    let focusLeft = x
    if !focusedText.isEmpty {
        x += focusedPaddingLeft
        appendRuns(&geometry.runs, text: focusedText, kind: .active,
                   hasSyllableBoundaries: boundaries, focused: true, top: textTop,
                   height: textHeight, x: &x, measure: measure)
        geometry.activeRect = CGRect(left: focusLeft, top: textTop - paddingY,
                                     right: x + focusedPaddingRight,
                                     bottom: textTop + textHeight + paddingY)
        x = focusedEnd < bytes.count ? geometry.activeRect.right + boundaryGap
                                     : geometry.activeRect.right
    }
    appendRuns(&geometry.runs, text: afterFocus, kind: .active, hasSyllableBoundaries: boundaries,
               focused: false, top: textTop, height: textHeight, x: &x, measure: measure)
    if preedit.auxSuffixBytes > 0 {
        geometry.runs = markAuxSuffix(geometry.runs, from: bytes.count - preedit.auxSuffixBytes,
                                      kind: auxError ? .auxError : .auxSuffix, measure: measure)
        if auxError && markAuxError, let last = geometry.runs.last {
            let width = measure("\u{00D7}")
            geometry.runs.append(PreeditRun(
                text: "\u{00D7}",
                rect: CGRect(left: x, top: last.rect.top,
                             right: x + width + max(2, (last.rect.height / 4).rounded(.down)),
                             bottom: last.rect.bottom),
                kind: .auxError, focused: false))
            x += width
        }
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
        if !focusedText.isEmpty { position += focusedPaddingLeft }
        if cursor <= focusedEnd { return position + measure(sub(focusedStart, cursor)) }
        position += measure(focusedText) + focusedPaddingRight + boundaryGap
        return position + measure(sub(focusedEnd, cursor))
    }

    let drawsCursor = preedit.cursor < bytes.count
    if drawsCursor {
        let caretX = cursorX(preedit.cursor)
        geometry.cursorInFocus = !focusedText.isEmpty && preedit.cursor >= focusedStart
            && preedit.cursor <= focusedEnd
        var safeTop = textTop
        var safeBottom = textTop + textHeight
        if geometry.cursorInFocus {
            safeTop = max(safeTop, geometry.activeRect.top + cursorSafeInset)
            safeBottom = min(safeBottom, geometry.activeRect.bottom - cursorSafeInset)
        }
        let available = safeBottom - safeTop
        let desired = max(1, ((textHeight * CGFloat(PreeditMetrics.cursorHeightPercent) + 50) / 100)
            .rounded(.down))
        if available > 0 {
            let height = min(desired, available)
            let centered = textTop + ((textHeight - height) / 2).rounded(.down)
            let top = min(max(centered, safeTop), safeBottom - height)
            geometry.cursorRect = CGRect(left: caretX + cursorTextGap, top: top,
                                         right: caretX + cursorTextGap + cursorWidth,
                                         bottom: top + height)
        }
        geometry.runs = insertCursorSlot(geometry.runs, cursor: preedit.cursor, caretX: caretX,
                                         slotWidth: cursorSlotWidth, measure: measure)
        x += cursorSlotWidth
        if geometry.cursorInFocus {
            geometry.activeRect = geometry.activeRect.settingRight(geometry.activeRect.right + cursorSlotWidth)
        } else if !focusedText.isEmpty && preedit.cursor < focusedStart {
            geometry.activeRect = geometry.activeRect.shiftedRight(cursorSlotWidth)
        }
    }

    var requiredWidth = x + cfg.marginX
    if cfg.maxWidth > 0 { requiredWidth = min(requiredWidth, cfg.maxWidth) }
    geometry.requiredWidth = requiredWidth
    geometry.contentHeight = contentHeight

    // Everything stays between the margins of the (possibly widened) window.
    let width = max(currentWidth, requiredWidth)
    let clipLeft = textLeft
    let clipRight = max(clipLeft, width - cfg.marginX)
    func clip(_ rect: CGRect) -> CGRect {
        let left = min(max(rect.left, clipLeft), clipRight)
        let right = min(max(rect.right, left), clipRight)
        return CGRect(left: left, top: rect.top, right: right, bottom: rect.bottom)
    }
    geometry.activeRect = clip(geometry.activeRect)
    if geometry.activeRect.right <= geometry.activeRect.left { geometry.cursorInFocus = false }
    if drawsCursor {
        let cursorRectWidth = geometry.cursorRect.width
        var cursorClipLeft = clipLeft
        var cursorClipRight = clipRight
        if geometry.cursorInFocus {
            cursorClipLeft = max(cursorClipLeft, geometry.activeRect.left + cursorHorizontalSafeInset)
            cursorClipRight = min(cursorClipRight, geometry.activeRect.right - cursorHorizontalSafeInset)
        }
        if cursorClipRight - cursorClipLeft <= 0 || cursorRectWidth <= 0 {
            geometry.cursorRect = .zero
        } else {
            let left = max(geometry.cursorRect.left, cursorClipLeft)
            let right = min(geometry.cursorRect.right, cursorClipRight)
            geometry.cursorRect = right <= left
                ? .zero
                : CGRect(left: left, top: geometry.cursorRect.top, right: right,
                         bottom: geometry.cursorRect.bottom)
        }
    }
    geometry.runs = geometry.runs.map { run in
        var clipped = run
        clipped.rect = clip(run.rect)
        return clipped
    }
    geometry.rect = CGRect(left: cfg.marginX, top: cfg.marginY, right: width - cfg.marginX,
                           bottom: cfg.marginY + contentHeight)
    return geometry
}
