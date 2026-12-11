// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// From an engine answer to what is shown: the marked text of the application (UTF-16 offsets, as
// NSRange has them) and the content of the candidate window (UTF-8 offsets, as PreeditInput has
// them). The decision is that of tsf/src/preedit_mode.h (decide_preedit) with inline_preedit
// always on. Pure: no AppKit.

import CoreGraphics
import Foundation

/// UTF-16 offset helpers: every offset the engine sends is trusted only after it is moved onto a
/// character boundary.
enum Utf16Offsets {
    /// `offset` clamped into the text and moved back off the middle of a surrogate pair.
    static func boundary(_ offset: Int, in text: String) -> Int {
        let units = text.utf16
        let count = units.count
        var value = max(0, min(offset, count))
        if value == 0 || value == count { return value }
        let index = units.index(units.startIndex, offsetBy: value)
        if index.samePosition(in: text.unicodeScalars) == nil { value -= 1 }
        return value
    }

    /// The UTF-8 byte offset of a UTF-16 offset.
    static func utf8Offset(ofUTF16 offset: Int, in text: String) -> Int {
        let value = boundary(offset, in: text)
        let units = text.utf16
        let index = units.index(units.startIndex, offsetBy: value)
        return text.utf8.distance(from: text.utf8.startIndex, to: index)
    }
}

/// What one answer shows.
struct Presentation: Equatable {
    var marked: MarkedText
    /// The candidate window content; nil when the window has nothing to show (no candidates and
    /// no preedit line).
    var window: CandidateWindowContent?
}

enum MarkedTextBuilder {
    /// The preedit with its offsets clamped and ordered as `normalize_preedit_text` does: cursor
    /// inside the text, converted prefix before the cursor, and the focused part (0, 0 means "not
    /// given": everything after the converted prefix) after the converted prefix.
    static func normalized(_ preedit: PreeditUnits) -> PreeditUnits {
        let text = preedit.text
        let count = text.utf16.count
        var result = preedit
        result.cursor = Utf16Offsets.boundary(min(preedit.cursor, count), in: text)
        result.convertedPrefix = Utf16Offsets.boundary(min(preedit.convertedPrefix, result.cursor),
                                                       in: text)
        var start = preedit.focusedStart
        var end = preedit.focusedEnd
        if start == 0 && end == 0 {
            start = result.convertedPrefix
            end = count
        }
        start = max(result.convertedPrefix, Utf16Offsets.boundary(start, in: text))
        end = max(start, Utf16Offsets.boundary(end, in: text))
        result.focusedStart = start
        result.focusedEnd = end
        result.auxSuffix = max(0, min(preedit.auxSuffix, count - result.convertedPrefix))
        return result
    }

    /// `text` as one marked text; the placeholder when `text` is empty.
    /// `auxError`: the aux suffix matches nothing, and is marked as the part in error (Windows
    /// underlines it in the application the same way).
    private static func marked(from preedit: PreeditUnits, auxError: Bool = false) -> MarkedText {
        let normal = normalized(preedit)
        let count = normal.text.utf16.count
        guard count > 0 else { return placeholder() }
        var segments: [MarkedText.Segment] = []
        func add(_ from: Int, _ to: Int, _ style: MarkedText.Style) {
            if to > from {
                segments.append(MarkedText.Segment(range: NSRange(location: from, length: to - from),
                                                   style: style))
            }
        }
        // The parts before the one in error end where it begins.
        let end = auxError ? count - normal.auxSuffix : count
        add(0, min(normal.convertedPrefix, end), .converted)
        add(normal.convertedPrefix, min(normal.focusedStart, end), .plain)
        add(normal.focusedStart, min(normal.focusedEnd, end), .focused)
        add(normal.focusedEnd, end, .plain)
        add(end, count, .error)
        return MarkedText(text: normal.text, segments: segments, cursor: normal.cursor)
    }

    private static func placeholder() -> MarkedText {
        let text = MarkedText.placeholder
        return MarkedText(
            text: text,
            segments: [MarkedText.Segment(range: NSRange(location: 0, length: text.utf16.count),
                                          style: .plain)],
            cursor: text.utf16.count)
    }

    /// The preedit line of the candidate window: byte offsets of the display preedit.
    private static func popupPreedit(_ display: PreeditUnits, hasSyllableBoundaries: Bool)
        -> PreeditInput? {
        guard !display.text.isEmpty else { return nil }
        let text = display.text
        func bytes(_ offset: Int) -> Int { Utf16Offsets.utf8Offset(ofUTF16: offset, in: text) }
        // The aux suffix is a number of UTF-16 units at the end of the text.
        let count = text.utf16.count
        let suffix = max(0, min(display.auxSuffix, count))
        return PreeditInput(text: text, cursor: bytes(display.cursor),
                            convertedPrefix: bytes(display.convertedPrefix),
                            focusedStart: bytes(display.focusedStart),
                            focusedEnd: bytes(display.focusedEnd),
                            hasSyllableBoundaries: hasSyllableBoundaries,
                            auxSuffixBytes: suffix == 0 ? 0 : text.utf8.count - bytes(count - suffix))
    }

    /// The marked text and the window content of a composing answer. `preeditType` is
    /// style.preedit_type: "preview" shows the converted prefix and the highlighted candidate in
    /// the application and the preedit line in the window; anything else is "composition".
    static func present(_ output: KeyOutput, preeditType: String) -> Presentation {
        let items = output.page.input.items
        let preview = preeditType == "preview"

        let markedText: MarkedText
        if preview, output.auxError {
            // No candidate is chosen: the typed text, which is what Enter commits.
            markedText = marked(from: output.logicalPreedit, auxError: true)
        } else if preview, !items.isEmpty {
            let highlighted = output.page.input.highlighted
            let candidate = items[highlighted >= 0 && highlighted < items.count ? highlighted : 0]
            let logical = normalized(output.logicalPreedit)
            let prefixEnd = Utf16Offsets.boundary(logical.convertedPrefix, in: logical.text)
            let prefix = String(logical.text.utf16.prefix(prefixEnd)) ?? ""
            let text = prefix + candidate.text
            let count = text.utf16.count
            markedText = count == 0
                ? placeholder()
                : MarkedText(text: text,
                             segments: [MarkedText.Segment(range: NSRange(location: 0, length: count),
                                                           style: .focused)],
                             cursor: count)
        } else if preview {
            // No candidate: a converted prefix keeps the raw rest inline, else only the window
            // shows what is typed and the application gets the placeholder.
            let logical = output.logicalPreedit
            markedText = normalized(logical).convertedPrefix > 0 ? marked(from: logical)
                                                                  : placeholder()
        } else {
            markedText = marked(from: output.displayPreedit, auxError: output.auxError)
        }

        // Without candidates the window still shows what is being typed (English typed inline,
        // a code nothing matches), so typing always has the input method's window.
        let preedit = (preview || items.isEmpty)
            ? popupPreedit(output.displayPreedit, hasSyllableBoundaries: output.hasSyllableBoundaries)
            : nil
        let window: CandidateWindowContent?
        if !items.isEmpty || preedit != nil {
            window = CandidateWindowContent(page: output.page.input,
                                            pageCurrent: output.page.pageCurrent,
                                            pageTotal: output.page.pageTotal,
                                            preedit: preedit,
                                            letterLabels: output.page.letterLabels,
                                            auxError: output.auxError)
        } else {
            window = nil
        }
        return Presentation(marked: markedText, window: window)
    }

    /// The window content of next words (a page with no composition).
    static func presentNextWords(_ output: KeyOutput) -> CandidateWindowContent? {
        guard !output.page.input.items.isEmpty else { return nil }
        return CandidateWindowContent(page: output.page.input,
                                      pageCurrent: output.page.pageCurrent,
                                      pageTotal: output.page.pageTotal, preedit: nil,
                                      letterLabels: output.page.letterLabels)
    }
}
