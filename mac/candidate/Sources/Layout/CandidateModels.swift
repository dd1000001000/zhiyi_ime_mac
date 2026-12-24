// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the candidate window is given, and the small pure helpers around it: labels, the
// learning mode translations (glosses), the page extent and text measurement.

import CoreGraphics
import Foundation

// MARK: - Input

/// One candidate of a page.
struct CandidateItem: Equatable {
    var text: String
    /// The hint shown in brackets after the text (the Wubi code, a pinyin hint). May be empty.
    var comment: String = ""
    /// Picked by the reranking model (a mark after the text). Off on macOS for now.
    var recommended = false
    /// Learning mode translation, encoded as in candidate_presentation.h: senses
    /// "label\u{1F}text" joined by "\u{1E}". The vertical layout shows it in a column after the
    /// candidates, the horizontal one under the candidate, wrapped onto more lines when long.
    var gloss: String = ""

    init(text: String, comment: String = "", recommended: Bool = false, gloss: String = "") {
        self.text = text
        self.comment = comment
        self.recommended = recommended
        self.gloss = gloss
    }

    /// The candidate as a row shows it: a custom phrase may have several lines, a row has one.
    /// Only what is drawn: the engine commits the text with its line breaks.
    var onOneLine: CandidateItem {
        var item = self
        item.text = oneLine(text)
        return item
    }
}

/// LF, VT, FF, CR, NEL and the Unicode line and paragraph separators: what AppKit starts a new
/// line at. Each is one UTF-16 unit.
func isLineBreak(_ scalar: Unicode.Scalar) -> Bool {
    (0x0A...0x0D).contains(scalar.value) || scalar.value == 0x85
        || scalar.value == 0x2028 || scalar.value == 0x2029
}

/// `text` with a space for every run of line breaks (Windows draws a row with DT_SINGLELINE).
func oneLine(_ text: String) -> String {
    guard text.unicodeScalars.contains(where: isLineBreak) else { return text }
    var result = String.UnicodeScalarView()
    var inBreak = false
    for scalar in text.unicodeScalars {
        let isBreak = isLineBreak(scalar)
        if !isBreak { result.append(scalar) } else if !inBreak { result.append(" ") }
        inBreak = isBreak
    }
    return String(result)
}

enum CandidateExtentState: Equatable {
    case exhausted
    case hasMore
    case indeterminate
}

/// How much of the candidate list the engine knows (CandidateExtent in candidate.h).
struct CandidateExtent: Equatable {
    var knownCount = 0
    var state = CandidateExtentState.exhausted
    var complete = true

    init(knownCount: Int = 0, state: CandidateExtentState = .exhausted, complete: Bool = true) {
        self.knownCount = knownCount
        self.state = state
        self.complete = complete
    }

    /// True when more candidates may follow the first `returnedEnd`.
    func mayContinue(returnedEnd: Int) -> Bool {
        knownCount > returnedEnd || state != .exhausted
    }
}

/// A page of candidates as the engine returns it (CandidatePresentationPage).
struct CandidatePageInput: Equatable {
    var pageOffset = 0
    var extent = CandidateExtent()
    /// Index of the highlighted candidate within the page, or -1.
    var highlighted = -1
    var items: [CandidateItem] = []

    init(items: [CandidateItem] = [], highlighted: Int = -1, pageOffset: Int = 0,
         extent: CandidateExtent = CandidateExtent()) {
        self.items = items
        self.highlighted = highlighted
        self.pageOffset = pageOffset
        self.extent = extent
    }
}

// MARK: - Labels and glosses

/// "1." ... "9." and "0." for the tenth (the 0 key); "a." "b." ... in V mode, where the digits
/// are input.
func candidateLabel(index: Int, letters: Bool = false) -> String {
    if letters {
        let value = 97 + index
        if index >= 0, let scalar = Unicode.Scalar(UInt32(value)) { return String(Character(scalar)) + "." }
        return "."
    }
    return String(((index + 1) % 10 + 10) % 10) + "."
}

/// Candidate.recommended's mark: the width kept after the text of a recommended candidate.
func recommendationMarkWidth(rowHeight: CGFloat) -> CGFloat {
    (rowHeight * 9 / 20).rounded(.down)
}

/// Learning mode translations are drawn at 80% of the candidate font, at least 8 points.
func glossFontPoint(fontSize: Int) -> Int {
    max(8, fontSize * 4 / 5)
}

struct GlossPart: Equatable {
    var label: String
    var text: String
}

private let glossSenseSeparator: Character = "\u{1E}"
private let glossLabelSeparator: Character = "\u{1F}"

/// The senses of an encoded gloss; a sense without text is dropped.
func decodeCandidateGloss(_ gloss: String) -> [GlossPart] {
    var parts: [GlossPart] = []
    for sense in gloss.split(separator: glossSenseSeparator, omittingEmptySubsequences: true) {
        var part: GlossPart
        if let split = sense.firstIndex(of: glossLabelSeparator) {
            part = GlossPart(label: String(sense[sense.startIndex..<split]),
                             text: String(sense[sense.index(after: split)...]))
        } else {
            part = GlossPart(label: "", text: String(sense))
        }
        if !part.text.isEmpty { parts.append(part) }
    }
    return parts
}

/// "n. now · adv. at present": the first `count` senses of an encoded translation.
func glossDisplayText(_ encoded: String, count: Int) -> String {
    var text = ""
    var used = 0
    for part in decodeCandidateGloss(encoded) {
        if used == count { break }
        used += 1
        if !text.isEmpty { text += " \u{00B7} " }
        if !part.label.isEmpty { text += part.label + " " }
        text += part.text
    }
    return text
}

/// A learning mode translation with all its senses, as the horizontal layout shows it: a sense's
/// label kept with its word by a no-break space, the senses joined by " · " (all_senses,
/// ui/src/layout.cc).
func glossAllSenses(_ encoded: String) -> String {
    var shown = ""
    for part in decodeCandidateGloss(encoded) {
        if !shown.isEmpty { shown += " \u{00B7} " }
        if !part.label.isEmpty { shown += part.label + "\u{00A0}" }
        shown += part.text
    }
    return shown
}

/// Chinese characters, kana and CJK punctuation: Chinese and Japanese have no spaces, so a line
/// may break before or after any of them.
private func glossBreaksAround(_ character: Character) -> Bool {
    guard let value = character.unicodeScalars.first?.value else { return false }
    return (0x3000...0x30FF).contains(value) || (0x3400...0x9FFF).contains(value)
        || (0xF900...0xFAFF).contains(value) || (0xFF00...0xFFEF).contains(value)
}

private func withoutTrailingSpaces(_ text: String) -> String {
    var result = text
    while result.last == " " { result.removeLast() }
    return result
}

/// A learning mode translation in lines at most `width` wide (wrap_gloss_lines, ui/src/layout.cc):
/// broken after a space or around a CJK character, inside a word only when the word alone is wider
/// (a character, with its combining marks, stays whole). A no-break space keeps a label with its
/// word ("v. develop"), and the " · " between senses stays with the word before it, so no line
/// starts with the dot. Lines lose their trailing spaces. `measure` gives a text's width.
func wrapGlossLines(_ text: String, width: CGFloat, measure: (String) -> CGFloat) -> [String] {
    let noBreakSpace: Character = "\u{00A0}"
    // The pieces a line may end after: a word with its space, or one CJK character.
    var pieces: [String] = []
    var piece = ""
    for character in text {
        if glossBreaksAround(character) {
            if !piece.isEmpty && piece.last != noBreakSpace {
                pieces.append(piece)
                piece = ""
            }
            piece.append(character)
            pieces.append(piece)
            piece = ""
            continue
        }
        piece.append(character)
        if character == " " {
            if (piece == " " || piece == "\u{00B7} ") && !pieces.isEmpty {
                pieces[pieces.count - 1] += piece
            } else {
                pieces.append(piece)
            }
            piece = ""
        }
    }
    if !piece.isEmpty { pieces.append(piece) }

    func fits(_ line: String) -> Bool { measure(withoutTrailingSpaces(line)) <= width }
    var lines: [String] = []
    var line = ""
    for next in pieces {
        if fits(line + next) {
            line += next
            continue
        }
        if !line.isEmpty { lines.append(withoutTrailingSpaces(line)) }
        line = ""
        if fits(next) {
            line = next
            continue
        }
        // One word wider than a line: broken where it must be.
        for character in next {
            if !line.isEmpty && !fits(line + String(character)) {
                lines.append(withoutTrailingSpaces(line))
                line = ""
            }
            line.append(character)
        }
    }
    line = withoutTrailingSpaces(line)
    if !line.isEmpty { lines.append(line) }
    return lines
}

// MARK: - Text measurement

/// A font as the layout asks for it. `size` is in points of the macOS coordinate space.
struct FontSpec: Hashable {
    var name: String
    var size: CGFloat
}

/// The layout measures text through this protocol so that it runs without fonts in tests. An
/// implementation returns the natural size of one line of text; the layout rounds up to whole
/// points itself.
protocol TextMeasuring {
    /// The advance width of `text` in `font`, including any font fallback.
    func width(of text: String, font: FontSpec) -> CGFloat
    /// The height of a line in `font` (ascent plus descent, without extra leading): the row
    /// height of the candidates.
    func lineHeight(of font: FontSpec) -> CGFloat
}

extension FontSpec {
    /// The font of `points` typographic points, the way Windows sizes it at 96 dpi (1 point is
    /// 4/3 logical pixels, rounded): a Windows logical pixel is one point here, so a 14 point
    /// candidate font is 19 points tall and keeps its proportions to the margins and gaps.
    init(name: String, typographicPoints points: Int) {
        let pixels = (points * 96 * 2 + 72) / 144  // MulDiv(points, 96, 72)
        self.init(name: name, size: CGFloat(pixels))
    }
}

/// Measurements rounded up to whole points: the layout is made of whole numbers like the
/// Windows one, and text is never clipped by a rounded-down rectangle.
struct RoundedMeasurer {
    let base: TextMeasuring

    func width(_ text: String, _ font: FontSpec) -> CGFloat {
        text.isEmpty ? 0 : max(0, base.width(of: text, font: font)).rounded(.up)
    }

    func lineHeight(_ font: FontSpec) -> CGFloat {
        max(0, base.lineHeight(of: font)).rounded(.up)
    }
}

// MARK: - Rect helpers (layout space: origin top left, y grows downward)

extension CGRect {
    init(left: CGFloat, top: CGFloat, right: CGFloat, bottom: CGFloat) {
        self.init(x: left, y: top, width: right - left, height: bottom - top)
    }

    var left: CGFloat { minX }
    var top: CGFloat { minY }
    var right: CGFloat { maxX }
    var bottom: CGFloat { maxY }

    /// The rectangle moved down by `dy`; a rectangle that was never set (all zero) stays so.
    func shiftedDown(_ dy: CGFloat) -> CGRect {
        self == .zero ? self : offsetBy(dx: 0, dy: dy)
    }
}

extension CGRect {
    func settingLeft(_ value: CGFloat) -> CGRect { CGRect(left: value, top: top, right: right, bottom: bottom) }
    func settingRight(_ value: CGFloat) -> CGRect { CGRect(left: left, top: top, right: value, bottom: bottom) }
    func settingBottom(_ value: CGFloat) -> CGRect { CGRect(left: left, top: top, right: right, bottom: value) }
    func shiftedRight(_ dx: CGFloat) -> CGRect { offsetBy(dx: dx, dy: 0) }
}
