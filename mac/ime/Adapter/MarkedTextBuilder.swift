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
    /// given": everything after the converted prefix) after the converted prefix. The corrected
    /// keys (issue #64) are not clamped: a range that is not on character boundaries, not after
    /// the converted prefix, empty, or reaching into the aux suffix is dropped and the others stay,
    /// as in the Windows text service (engine_response.cpp).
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
        result.correctedKeys = KeyRange.within(preedit.correctedKeys, result.convertedPrefix,
                                               count - result.auxSuffix)
            .filter {
                Utf16Offsets.boundary($0.begin, in: text) == $0.begin
                    && Utf16Offsets.boundary($0.end, in: text) == $0.end
            }
        return result
    }

    /// `text` as one marked text; the placeholder when `text` is empty.
    /// `auxError`: the aux suffix matches nothing, and is marked as the part in error (Windows
    /// underlines it in the application the same way). The corrected keys (issue #64) are parts
    /// of their own, `.corrected`, wherever they fall in the text after the converted prefix
    /// (Windows: apply_composition_display_attributes, the grey text inside the focus).
    private static func marked(from preedit: PreeditUnits, auxError: Bool = false) -> MarkedText {
        let normal = normalized(preedit)
        let count = normal.text.utf16.count
        guard count > 0 else { return placeholder() }
        var segments: [MarkedText.Segment] = []
        func add(_ from: Int, _ to: Int, _ style: MarkedText.Style) {
            guard to > from else { return }
            // The corrected keys cut the part they fall in.
            if style != .converted, style != .error,
               let keys = normal.correctedKeys.first(where: { $0.begin < to && from < $0.end }) {
                let lower = max(from, keys.begin)
                let upper = min(to, keys.end)
                add(from, lower, style)
                segments.append(MarkedText.Segment(range: NSRange(location: lower, length: upper - lower),
                                                   style: .corrected))
                add(upper, to, style)
                return
            }
            segments.append(MarkedText.Segment(range: NSRange(location: from, length: to - from),
                                               style: style))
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

    /// A preedit without line breaks: a phrase of several lines locked with Tab or picked in part is
    /// in it, and a field of one line would drop the breaks, or show only the first line, and give
    /// back another text than was marked. A space for every break, so that the offsets stay.
    private static func withoutLineBreaks(_ preedit: PreeditUnits) -> PreeditUnits {
        guard preedit.text.unicodeScalars.contains(where: isLineBreak) else { return preedit }
        var result = preedit
        result.text = String(String.UnicodeScalarView(
            preedit.text.unicodeScalars.map { isLineBreak($0) ? " " : $0 }))
        return result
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
        // The corrected keys (issue #64) that the units check keeps.
        let corrected = normalized(display).correctedKeys
        return PreeditInput(text: text, cursor: bytes(display.cursor),
                            convertedPrefix: bytes(display.convertedPrefix),
                            focusedStart: bytes(display.focusedStart),
                            focusedEnd: bytes(display.focusedEnd),
                            hasSyllableBoundaries: hasSyllableBoundaries,
                            auxSuffixBytes: suffix == 0 ? 0 : text.utf8.count - bytes(count - suffix),
                            correctedKeys: corrected.map { KeyRange(bytes($0.begin), bytes($0.end)) })
    }

    /// The marked text and the window content of a composing answer. `preeditType` is
    /// style.preedit_type: "preview" shows the converted prefix and the highlighted candidate in
    /// the application and the preedit line in the window; anything else is "composition".
    /// `pinyinInCandidates` is style.pinyin_in_candidates: the window shows the preedit line above
    /// the candidates in Chinese mode too (the marked text is the same; Windows popup_shows_preedit).
    ///
    /// Zhuyin (issue #62) always uses "composition": its sentence, the syllable being typed, the
    /// words picked in place and the caret inside the sentence are only seen in the marked text,
    /// and "preview" would put a candidate there instead. PR #88 `compositionOnly` (English begun
    /// by Shift+letter that has no words to offer; Zhuyin while its list is shut): no window while the marked text shows what
    /// is typed (tsf/src/preedit_mode.h composition_only_hides_window). `drawsMarkedText`: false
    /// when the application does not show marked text (it gives no marked range back, as Windows'
    /// ui_element_only programs draw no composition): the window then stays, the only place the
    /// typing is seen.
    ///
    /// Without candidates (a code nothing matches, letters no candidate has) the window stays and
    /// shows the typed line alone, as on Windows (popup_shows_preedit). Only when all of the text
    /// is converted (locked with Tab, nothing typed after it) is there nothing for it to say: no
    /// window then either, under the same condition that the marked text shows the text. That case
    /// is a deliberate Mac difference: the Windows window shows the locked text once more.
    ///
    /// 混输 is "composition" as well, and the window is always there while its line is open: it shows
    /// the line, where the letters became words and the hints, with or without candidates.
    ///
    /// So is a sentence whose words are being edited, in any method (issue #103, `KeyOutput.sentence`;
    /// Windows preedit_type_shown): the marked word is seen only there.
    ///
    /// Line breaks (phrases of several lines) are shown as spaces; the commit keeps them.
    ///
    /// Zhuyin forced to "composition" in the preview style is a deliberate Mac difference: the
    /// Windows 1.9.0 text service applies style.preedit_type to Zhuyin as to any method
    /// (tsf/src/preedit_mode.h has no Zhuyin case); on macOS the marked text is the one place its
    /// sentence and the caret inside it are seen and edited.
    static func present(_ output: KeyOutput, preeditType: String,
                        pinyinInCandidates: Bool = false,
                        drawsMarkedText: Bool = true) -> Presentation {
        var output = output
        output.logicalPreedit = withoutLineBreaks(output.logicalPreedit)
        output.displayPreedit = withoutLineBreaks(output.displayPreedit)
        let items = output.page.input.items
        let line = output.mixed.flatMap { $0.open ? $0 : nil }
        let preview = preeditType == "preview" && !output.imeStatus.zhuyin
            && !output.imeStatus.mixedTyping && !output.sentence && line == nil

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
            let text = prefix + oneLine(candidate.text)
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
        if let line {
            // Zhuyin with a word marked and its list shut: the digits type, so its candidates are not
            // offered; the line alone.
            if output.compositionOnly {
                return Presentation(marked: markedText,
                                    window: CandidateWindowContent(page: CandidatePageInput(items: [], highlighted: -1),
                                                                   mixed: line))
            }
            return Presentation(
                marked: markedText,
                window: CandidateWindowContent(page: output.page.input,
                                               pageCurrent: output.page.pageCurrent,
                                               pageTotal: output.page.pageTotal,
                                               letterLabels: output.page.letterLabels,
                                               auxError: output.auxError,
                                               expanded: panel(of: output), mixed: line))
        }
        // Where the application shows the typing itself, a composition-only answer has no window, nor
        // has text that is converted to its end with no candidates (locked with Tab).
        // With the placeholder (the preview style's empty inline text), or in an application that
        // shows no marked text, the window is the only place it is seen, and stays.
        let typedUnits = output.displayPreedit.text.utf16.count
        let allConverted = items.isEmpty && typedUnits > 0
            && output.displayPreedit.convertedPrefix >= typedUnits
        if output.compositionOnly || allConverted, drawsMarkedText,
           markedText.text != MarkedText.placeholder {
            return Presentation(marked: markedText, window: nil)
        }

        // Without candidates the window still shows what is being typed (English typed inline,
        // a code nothing matches), so typing always has the input method's window.
        let preedit = (preview || items.isEmpty || (pinyinInCandidates && output.imeStatus.chineseMode))
            ? popupPreedit(output.displayPreedit, hasSyllableBoundaries: output.hasSyllableBoundaries)
            : nil
        let window: CandidateWindowContent?
        if !items.isEmpty || preedit != nil {
            window = CandidateWindowContent(page: output.page.input,
                                            pageCurrent: output.page.pageCurrent,
                                            pageTotal: output.page.pageTotal,
                                            preedit: preedit,
                                            letterLabels: output.page.letterLabels,
                                            auxError: output.auxError,
                                            expanded: panel(of: output))
        } else {
            window = nil
        }
        return Presentation(marked: markedText, window: window)
    }

    /// The expanded panel the window gets: the engine's view when the panel is on for the session
    /// (its closed bar keeps the button's room) or open (server_app.cc set_expanded_view).
    private static func panel(of output: KeyOutput) -> ExpandedPanelInput? {
        guard let view = output.expanded, view.allowed || view.open else { return nil }
        return view
    }

    /// The window content of next words (a page with no composition): never an expanded panel.
    static func presentNextWords(_ output: KeyOutput) -> CandidateWindowContent? {
        guard !output.page.input.items.isEmpty else { return nil }
        return CandidateWindowContent(page: output.page.input,
                                      pageCurrent: output.page.pageCurrent,
                                      pageTotal: output.page.pageTotal, preedit: nil,
                                      letterLabels: output.page.letterLabels)
    }
}
