// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// 混输: where the parts of a CandidateMixedView go. Port of ui/src/mixed_layout.cc. From the top: the
// typed letters, a divider, the sentence, the hint row, and a divider when the words of a group
// follow. The view draws `behind`, `texts` and `over` in this order.

import CoreGraphics
import Foundation

/// What a part is; `Theme.mixedColor` gives its colour.
enum CandidateMixedPaint: Equatable {
    case text, keys, hint, pillText                       // texts
    case pill, keysFocus, changed                         // filled behind the text
    case caret, unsure, fixed, divider, keyBox            // over it; keyBox: an outline
}

struct CandidateMixedShape: Equatable {
    var paint: CandidateMixedPaint
    var rect: CGRect
    var radius: CGFloat = 0
}

struct CandidateMixedText: Equatable {
    var paint: CandidateMixedPaint
    var rect: CGRect
    var text: String
    /// In the font of the letters and the hints, not in that of the sentence.
    var smallFont = false
}

/// The part of a group in one row of the sentence: a group that wraps has several.
struct CandidateMixedGroupRect: Equatable {
    /// The place in `CandidateMixedView.groups`.
    var group: Int
    var rect: CGRect
}

struct CandidateMixedLayout: Equatable {
    /// The whole sentence, for screen readers.
    var sentence = ""
    /// Of the window, without its border.
    var width: CGFloat = 0
    /// Without the window's margins; how far a list below moves down.
    var height: CGFloat = 0
    var font = FontSpec(name: "", size: 0)
    var smallFont = FontSpec(name: "", size: 0)
    var behind: [CandidateMixedShape] = []
    var texts: [CandidateMixedText] = []
    var over: [CandidateMixedShape] = []
    var groups: [CandidateMixedGroupRect] = []

    /// The window became wider (the list, its page buttons): the dividers go to its right margin.
    mutating func setWidth(_ width: CGFloat, margin: CGFloat) {
        self.width = width
        for i in over.indices where over[i].paint == .divider {
            over[i].rect = over[i].rect.settingRight(width - margin)
        }
    }

    /// The group at `point`; nil when there is none.
    func group(at point: CGPoint) -> Int? {
        groups.first { $0.rect.contains(point) }?.group
    }
}

struct CandidateMixedRequest {
    var view: CandidateMixedView
    var texts = CandidateMixedTexts()
    /// `maxWidth`: where long lines wrap; 0: they do not.
    var config = LayoutConfig()
    var font: FontSpec
    var smallFont: FontSpec
    /// The window is not narrower.
    var minWidth: CGFloat = 0
    /// The words of a group follow: a divider and its room.
    var listBelow = false
}

/// A text of the view with its marks, cut into characters: a line never breaks inside one.
private struct MixedLine {
    typealias Span = CandidateMixedView.Span

    let units: [UInt16]
    /// Where each character begins, and the end of the text.
    let starts: [Int]
    var caret: Int?
    var focus = Span()
    var unsure: [Span] = []
    var fixed: [Span] = []
    var changed: [Span] = []
    var groups: [Int] = []

    init(_ text: String) {
        // A line break would start a new row in AppKit. Each is one unit, so the positions hold.
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars { scalars.append(isLineBreak(scalar) ? " " : scalar) }
        let line = String(scalars)
        units = Array(line.utf16)
        var starts = [0]
        for character in line { starts.append(starts[starts.count - 1] + character.utf16.count) }
        self.starts = starts
    }

    static func keys(_ view: CandidateMixedView) -> MixedLine {
        var line = MixedLine(view.keys)
        line.focus = line.whole(view.focusedKeys)
        line.caret = view.keysCaret.map(line.start(of:))
        return line
    }

    static func sentence(_ view: CandidateMixedView) -> MixedLine {
        var line = MixedLine(view.text)
        line.focus = line.whole(view.focus)
        line.caret = view.caret.map(line.start(of:))
        line.unsure = view.unsure.map(line.whole)
        line.fixed = view.fixed.map(line.whole)
        line.changed = view.changed.map(line.whole)
        line.groups = view.groups.map(line.start(of:))
        return line
    }

    var length: Int { units.count }

    func substring(_ begin: Int, _ end: Int) -> String {
        begin < end ? String(decoding: units[begin..<end], as: UTF16.self) : ""
    }

    /// The place in `starts` of the last character that begins at or before `position`.
    func character(at position: Int) -> Int {
        var low = 0, high = starts.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if starts[middle] <= position { low = middle } else { high = middle - 1 }
        }
        return low
    }

    /// The beginning of the character `position` is in, inside the text.
    func start(of position: Int) -> Int { starts[character(at: position)] }

    /// The span with the characters it touches whole, inside the text.
    func whole(_ span: Span) -> Span {
        if span.isEmpty { return Span() }
        let begin = start(of: span.begin)
        var end = start(of: span.end)
        if end < span.end, end < length { end = starts[character(at: end) + 1] }
        return Span(begin, end)
    }

    /// Whether a line may end before `at`, the beginning of a character: after a space, or beside a
    /// Chinese character, but never with punctuation at the wrong end of a line.
    func mayBreak(at: Int) -> Bool {
        let before = units[at - 1], after = units[at]
        let space: UInt16 = 0x20
        if after == space { return false }
        if before == space { return true }
        if Self.notFirst.contains(after) || Self.notLast.contains(before) { return false }
        return Self.isWide(before) || Self.isWide(after)
    }

    private static let notFirst = Set("，。、；：？！）」』》】”’…—,.;:?!)".utf16)
    private static let notLast = Set("（「『《【“‘(".utf16)

    /// Chinese characters, bopomofo and full-width punctuation (surrogates: the rarer characters, emoji).
    private static func isWide(_ unit: UInt16) -> Bool {
        (0x2E80...0x9FFF).contains(unit) || (0xD800...0xDFFF).contains(unit)
            || (0xF900...0xFAFF).contains(unit) || (0xFF00...0xFFEF).contains(unit)
    }

    /// The rows of the line, each no wider than `width`; a row ends between two groups where it can.
    func rows(width: CGFloat, measure: (String) -> CGFloat) -> [Span] {
        var rows: [Span] = []
        var first = 0  // in `starts`
        let last = starts.count - 1
        while first < last {
            let begin = starts[first]
            // The most characters that fit, at least one.
            var fit = first + 1, high = last
            if measure(substring(begin, length)) <= width { fit = last }
            while fit < high {
                let middle = (fit + high + 1) / 2
                if measure(substring(begin, starts[middle])) <= width { fit = middle } else { high = middle - 1 }
            }
            while fit < last && units[starts[fit]] == 0x20 { fit += 1 }  // spaces hang over the edge
            if fit < last {
                var any: Int?, group: Int?
                var at = fit
                while at > first && group == nil {
                    let position = starts[at]
                    if mayBreak(at: position) {
                        if any == nil { any = at }
                        if groups.isEmpty || units[position - 1] == 0x20 || groups.contains(position) { group = at }
                    }
                    at -= 1
                }
                // A very long group does not leave a row half empty.
                if let group, starts[group] > begin + (starts[fit] - begin) / 2 { fit = group } else if let any { fit = any }
            }
            rows.append(Span(begin, starts[fit]))
            first = fit
        }
        // A line that was emptied keeps its height and its caret.
        return rows.isEmpty ? [Span()] : rows
    }
}

private struct MixedBuilder {
    typealias Span = CandidateMixedView.Span

    let request: CandidateMixedRequest
    let measurer: RoundedMeasurer
    let left: CGFloat
    /// The widest a row may be.
    let limit: CGFloat
    var y: CGFloat
    var right: CGFloat = 0
    var layout = CandidateMixedLayout()

    init(_ request: CandidateMixedRequest, measurer: RoundedMeasurer) {
        self.request = request
        self.measurer = measurer
        let cfg = request.config
        left = cfg.marginX
        y = cfg.marginY
        limit = max(1, cfg.maxWidth > 0 ? cfg.maxWidth - cfg.marginX * 2 : CGFloat(1 << 20))
        layout.font = request.font
        layout.smallFont = request.smallFont
        layout.sentence = request.view.text
    }

    mutating func build() -> CandidateMixedLayout {
        let view = request.view
        let cfg = request.config
        if !view.keys.isEmpty || view.keysCaret != nil {
            place(.keys(view), small: true)
            divider(above: (cfg.spacing / 2).rounded(.down))
        }
        place(.sentence(view), small: false)
        if view.hint != .none {
            y += 6
            hints()
        }
        if request.listBelow { divider(above: (cfg.spacing / 3).rounded(.down)) }  // as under the typed letters
        layout.height = y - cfg.marginY
        layout.setWidth(max(right + cfg.marginX, request.minWidth), margin: cfg.marginX)
        return layout
    }

    private mutating func place(_ line: MixedLine, small: Bool) {
        let font = small ? request.smallFont : request.font
        let pad: CGFloat = small ? 3 : 4  // at both sides of the focused group
        let height = rowHeight(measurer, font: font, texts: [(line.substring(0, line.length), font)])
        // The room of the pill is always kept: moving it never moves words to another row.
        let rows = line.rows(width: max(1, limit - pad * 2)) { measurer.width($0, font) }
        for (i, row) in rows.enumerated() {
            placeRow(line, row, last: i == rows.count - 1, small: small, font: font, pad: pad, height: height)
            y += height + (small ? 0 : 5)  // under the sentence: the lines of its words
        }
    }

    private mutating func placeRow(_ line: MixedLine, _ row: Span, last: Bool, small: Bool, font: FontSpec,
                                   pad: CGFloat, height: CGFloat) {
        // Cut at every mark: each piece has one look.
        var cuts = [row.begin, row.end]
        var marks = line.unsure + line.fixed + line.changed + [line.focus]
        if let caret = line.caret { marks.append(Span(caret, caret)) }
        for mark in marks {
            for at in [mark.begin, mark.end] where at > row.begin && at < row.end { cuts.append(at) }
        }
        cuts = Array(Set(cuts)).sorted()

        let edge = left + limit
        let top = y
        let focus = Span(max(line.focus.begin, row.begin), min(line.focus.end, row.end))
        // Measured from the beginning of the row, so that a cut in the middle of a word (the caret)
        // does not move what follows it.
        func x(_ at: Int, afterPad: Bool = false) -> CGFloat {
            var x = left + measurer.base.width(of: line.substring(row.begin, at), font: font).rounded()
            if !focus.isEmpty {
                if at > focus.begin || (afterPad && at == focus.begin) { x += pad }
                if at > focus.end || (afterPad && at == focus.end) { x += pad }
            }
            return x
        }
        func area(_ from: CGFloat, _ to: CGFloat) -> CGRect {
            CGRect(left: from, top: top, right: max(from, min(to, edge)), bottom: top + height)
        }

        if !focus.isEmpty {
            layout.behind.append(CandidateMixedShape(
                paint: small ? .keysFocus : .pill, rect: area(x(focus.begin), x(focus.end) + pad),
                radius: request.config.roundCorner))
        }
        for (begin, end) in zip(cuts, cuts.dropFirst()) {
            let focused = focus.contains(begin)
            let text = line.substring(begin, end)
            let from = x(begin, afterPad: true)
            let rect = CGRect(left: from, top: top, right: from + measurer.width(text, font), bottom: top + height)
            layout.texts.append(CandidateMixedText(paint: small ? .keys : focused ? .pillText : .text, rect: rect,
                                                   text: text, smallFont: small))
            if focused { continue }
            let word = area(from, x(end))
            func has(_ spans: [Span]) -> Bool { spans.contains { $0.contains(begin) } }
            if has(line.changed) {
                layout.behind.append(CandidateMixedShape(paint: .changed, rect: word, radius: request.config.roundCorner))
            }
            if has(line.fixed) {
                layout.over.append(CandidateMixedShape(
                    paint: .fixed, rect: CGRect(left: word.left, top: word.bottom, right: word.right, bottom: word.bottom + 2)))
            } else if has(line.unsure) {
                // A dotted line of squares.
                var dot = word.left
                while dot + 2 <= word.right {
                    layout.over.append(CandidateMixedShape(
                        paint: .unsure, rect: CGRect(x: dot, y: word.bottom, width: 2, height: 2)))
                    dot += 4
                }
            }
        }
        if let caret = line.caret, caret >= row.begin, caret < row.end || (last && caret == row.end) {
            let width = PreeditMetrics.cursorWidth
            // Between two letters; after the last one with a little room. At either end of the focused
            // group it is on its pill, beside the letters.
            let atEnd = caret == focus.end && !focus.isEmpty
            let offset = caret == line.length || atEnd ? 1 : -(width / 2).rounded(.down)
            let from = min(x(caret, afterPad: !atEnd) + offset, edge)
            layout.over.append(CandidateMixedShape(
                paint: .caret, rect: CGRect(left: from, top: top, right: from + width, bottom: top + height)))
            right = max(right, from + width)
        }
        for (i, begin) in line.groups.enumerated() {
            let end = i + 1 < line.groups.count ? line.groups[i + 1] : line.length
            let part = Span(max(begin, row.begin), min(end, row.end))
            if part.isEmpty { continue }
            // The pill belongs to its group with both its sides.
            layout.groups.append(CandidateMixedGroupRect(group: i, rect: area(
                x(part.begin, afterPad: part.begin == focus.end), x(part.end, afterPad: part.end == focus.end))))
        }
        right = max(right, min(x(row.end, afterPad: true), edge))
    }

    /// A line across the window, `above` below the last row (its right end: `setWidth`).
    private mutating func divider(above: CGFloat) {
        layout.over.append(CandidateMixedShape(paint: .divider, rect: CGRect(x: left, y: y + above, width: 0, height: 1)))
        y += request.config.spacing
    }

    /// [Enter] 上屏  [← → ↓] 改词组  [↑] 改字母  [Esc] 变回字母. The last is there when it makes the window
    /// no wider, and not beside a notice.
    private mutating func hints() {
        let font = request.smallFont
        let texts = request.texts
        let view = request.view
        let line = measurer.lineHeight(font)
        let height = line + 4
        let top = y
        let start = left, edge = left + limit
        let above = max(right, request.minWidth - request.config.marginX)
        var x = left

        func add(_ key: String, _ label: String, ifRoom: Bool = false) {
            let box = key.isEmpty ? 0 : measurer.width(key, font) + 10
            let labelLeft = x + (box > 0 ? box + 4 : 0)
            // The first is always there: a plugin's trouble wider than the window loses its middle.
            let label = x > start ? label
                : truncateMiddle(label, font: font, availableWidth: max(1, edge - labelLeft), measurer: measurer)
            let labelRight = labelLeft + measurer.width(label, font)
            if x > start && labelRight > edge { return }  // no room (a very narrow screen)
            if ifRoom && labelRight > above { return }
            func place(_ text: String, _ from: CGFloat, _ to: CGFloat) {
                layout.texts.append(CandidateMixedText(
                    paint: .hint, rect: CGRect(left: from, top: top + 2, right: to, bottom: top + 2 + line), text: text,
                    smallFont: true))
            }
            if box > 0 {
                layout.over.append(CandidateMixedShape(
                    paint: .keyBox, rect: CGRect(x: x, y: top, width: box, height: height), radius: 4))
                place(key, x + 5, x + box - 5)
            }
            place(label, labelLeft, labelRight)
            right = max(right, min(labelRight, edge))
            x = labelRight + 12
        }
        let notice = view.notice != .none || !view.trouble.isEmpty
        if view.notice == .loading {
            add("", texts.loading)
        } else if view.notice == .starting {
            add("", texts.starting)
        } else if notice {
            add("", view.trouble.isEmpty ? texts.notUsed : view.trouble)
        }
        switch view.hint {
        case .convert:
            add("Tab", texts.convert)
        case .correcting:
            add("Tab", texts.done)
            add("Esc", texts.cancel)
        case .converted, .none:
            add("Enter", texts.commit)
            add("← → ↓", texts.change)
            add("↑", texts.correct, ifRoom: notice)
            if !notice { add("Esc", texts.letters, ifRoom: true) }
        }
        y += height
    }
}

/// Lays out the line. Pure: all text measurement goes through `measurer`.
func calculateMixedLayout(_ request: CandidateMixedRequest, measurer base: TextMeasuring) -> CandidateMixedLayout {
    var builder = MixedBuilder(request, measurer: RoundedMeasurer(base: base))
    return builder.build()
}

extension Theme {
    /// The colour of a part of the line, some with alpha (mixed_color, ui/src/mixed_layout.cc).
    func mixedColor(_ paint: CandidateMixedPaint) -> RGBColor {
        switch paint {
        case .text: return text
        case .keys: return preeditText
        case .hint, .keyBox: return commentText
        case .pillText: return hilitedText
        case .pill: return hilitedBack
        case .keysFocus, .changed:
            if let skinHover { return skinHover }
            // The selection of such a window is a veil already.
            return softSelection ? hoverBack : hilitedBack.withAlpha(56)
        case .caret, .fixed: return preeditCursor
        case .unsure: return unsure
        case .divider: return highContrast ? border : preeditDivider
        }
    }
}
