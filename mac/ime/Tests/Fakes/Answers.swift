// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Builders of the engine's answers (KeyOutput) for scripted sessions. Offsets are UTF-16 units,
// as the contract says; `Out.utf16(_)` counts them.

import Foundation

enum Out {
    static func utf16(_ text: String) -> Int { text.utf16.count }

    /// A failed call: the status and nothing else.
    static func failed(_ status: EngineStatus) -> KeyOutput {
        var out = KeyOutput()
        out.status = status
        return out
    }

    /// An OK answer with no composition and nothing to insert.
    static func idle(eaten: Bool = false, result: EngineResult = .rejected,
                     ime: ImeStatus = ImeStatus()) -> KeyOutput {
        var out = KeyOutput()
        out.status = .ok
        out.result = result
        out.eaten = eaten
        out.imeStatus = ime
        return out
    }

    /// Text to insert and no composition after it.
    static func commit(_ text: String, eaten: Bool = true, ime: ImeStatus = ImeStatus()) -> KeyOutput {
        var out = idle(eaten: eaten, result: .committed, ime: ime)
        out.commitText = text
        return out
    }

    /// A composition. `preedit` is the display preedit; `cursor` (default: the end), `prefix` (the
    /// converted part) and `focus` (default: after the prefix up to the end) are UTF-16 offsets.
    /// `candidates` are the page; `commit` is text to insert before the new preedit.
    static func composing(_ preedit: String, cursor: Int? = nil, prefix: Int = 0,
                          focus: (Int, Int)? = nil, commit: String = "",
                          candidates: [String] = [], highlighted: Int = 0, eaten: Bool = true,
                          revision: UInt64 = 1, pages: (current: Int, total: Int) = (1, 1),
                          letterLabels: Bool = false, ime: ImeStatus = ImeStatus(),
                          result: EngineResult = .accepted,
                          status: EngineStatus = .ok) -> KeyOutput {
        var out = KeyOutput()
        out.status = status
        out.result = result
        out.eaten = eaten
        out.commitText = commit
        out.composing = true
        var units = PreeditUnits()
        units.text = preedit
        units.cursor = cursor ?? utf16(preedit)
        units.convertedPrefix = prefix
        units.focusedStart = focus?.0 ?? prefix
        units.focusedEnd = focus?.1 ?? utf16(preedit)
        out.displayPreedit = units
        out.logicalPreedit = units
        var page = CandidatePage()
        page.input = CandidatePageInput(items: candidates.map { CandidateItem(text: $0) },
                                        highlighted: candidates.isEmpty ? -1 : highlighted)
        page.pageCurrent = pages.current
        page.pageTotal = pages.total
        page.letterLabels = letterLabels
        out.page = page
        out.candidateRevision = revision
        out.imeStatus = ime
        return out
    }

    /// An answer to a request that changes only the switch states.
    static func statusOutput(_ ime: ImeStatus, status: EngineStatus = .ok) -> StatusOutput {
        var out = StatusOutput()
        out.status = status
        out.imeStatus = ime
        return out
    }

    /// The UTF-8 offset of a UTF-16 offset of `text` (what PreeditInput wants).
    static func utf8Offset(of utf16Offset: Int, in text: String) -> Int {
        let units = Array(text.utf16)
        let clamped = min(max(0, utf16Offset), units.count)
        return String(decoding: units[0..<clamped], as: UTF16.self).utf8.count
    }

    /// The preedit line of the window for a KeyOutput's display preedit: UTF-8 offsets.
    static func windowPreedit(_ out: KeyOutput) -> PreeditInput {
        let units = out.displayPreedit
        return PreeditInput(text: units.text,
                            cursor: utf8Offset(of: units.cursor, in: units.text),
                            convertedPrefix: utf8Offset(of: units.convertedPrefix, in: units.text),
                            focusedStart: utf8Offset(of: units.focusedStart, in: units.text),
                            focusedEnd: utf8Offset(of: units.focusedEnd, in: units.text),
                            hasSyllableBoundaries: out.hasSyllableBoundaries)
    }
}

/// The style of every UTF-16 unit of a marked text, as a string of "c" (converted), "f" (focused),
/// "p" (plain), "e" (in error) and "x" (corrected keys); nil when the segments do not cover the text exactly once, in order.
func styleString(_ marked: MarkedText) -> String? {
    let length = marked.text.utf16.count
    var result = ""
    var position = 0
    for segment in marked.segments {
        guard segment.range.location == position, segment.range.length >= 0 else { return nil }
        let letter: String
        switch segment.style {
        case .plain: letter = "p"
        case .converted: letter = "c"
        case .focused: letter = "f"
        case .error: letter = "e"
        case .corrected: letter = "x"
        }
        result += String(repeating: letter, count: segment.range.length)
        position += segment.range.length
    }
    return position == length ? result : nil
}
