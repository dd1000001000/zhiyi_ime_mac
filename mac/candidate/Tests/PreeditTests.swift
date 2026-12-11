// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The preedit uses the 12 point font of the default style: 16 points, a Latin character is 8
// wide and a line is 20 high; the line is padded to 24 and starts at y = 12 (text at y = 14).

import CoreGraphics
import Foundation

private let measurer = FixedWidthMeasurer()

@MainActor
private func windowLayout(_ preedit: PreeditInput, style: CandidateStyle = CandidateStyle(),
                          texts: [String] = ["candidate"]) -> CandidateWindowLayout {
    calculateCandidateWindowLayout(
        CandidateWindowInput(page: CandidatePageInput(items: texts.map { CandidateItem(text: $0) }),
                             preedit: preedit),
        style: style, theme: Theme(style: style, catalog: ThemeCatalog()), measurer: measurer)
}

/// A page of `texts` with the first highlighted, and an aux suffix of `suffix` bytes on `text`.
@MainActor
private func auxLayout(_ text: String, suffix: Int, error: Bool, texts: [String] = ["candidate", "two"],
                       cursor: Int? = nil, pageCurrent: Int = 1, highContrast: Bool = false,
                       preedit: Bool = true) -> CandidateWindowLayout {
    let style = CandidateStyle()
    var theme = Theme(style: style, catalog: ThemeCatalog())
    theme.highContrast = highContrast
    let input = CandidateWindowInput(
        page: CandidatePageInput(items: texts.map { CandidateItem(text: $0) }, highlighted: 0),
        pageCurrent: pageCurrent, pageTotal: pageCurrent + 1,
        preedit: preedit ? PreeditInput(text: text, cursor: cursor ?? text.utf8.count, auxSuffixBytes: suffix) : nil,
        auxError: error)
    return calculateCandidateWindowLayout(input, style: style, theme: theme, measurer: measurer)
}

@MainActor
func registerPreeditTests() {
    typealias T = TestKit

    T.test("aux code: the suffix runs are split off in their own kind, the rest stays") {
        let layout = auxLayout("ni'hao;ab", suffix: 3, error: false)
        let runs = layout.preedit?.runs ?? []
        T.expectEqual(runs.map(\.text).joined(), "ni'hao;ab")
        T.expectEqual(runs.filter { $0.kind == .auxSuffix }.map(\.text).joined(), ";ab")
        T.expectEqual(runs.filter { $0.kind == .active }.map(\.text), ["ni'hao"])
        // The split runs meet: the suffix starts where its prefix ends.
        if runs.count == 2 { T.expectEqual(runs[1].rect.left, runs[0].rect.left + 6 * 8) }
        T.expectEqual(layout.highlighted, 0)
        T.expect(!layout.candidatesGreyed)
    }

    T.test("aux code matching nothing: error runs, no highlight, a greyed list, no other change of size") {
        let fine = auxLayout("ni;zz", suffix: 3, error: false)
        let layout = auxLayout("ni;zz", suffix: 3, error: true)
        T.expectEqual(layout.preedit?.runs.filter { $0.kind == .auxError }.map(\.text).joined() ?? "", ";zz")
        T.expectEqual(layout.highlighted, -1)
        T.expect(layout.candidatesGreyed)
        T.expectEqual(layout.rows.count, 2)
        T.expectEqual(layout.size, fine.size)
        // Without the preedit line (composition mode) the list is greyed all the same.
        let listOnly = auxLayout("", suffix: 0, error: true, preedit: false)
        T.expect(listOnly.preedit == nil && listOnly.candidatesGreyed && listOnly.highlighted == -1)
    }

    T.test("aux code: page 2 of a greyed list keeps its page buttons and has no highlight") {
        let layout = auxLayout("ni;zz", suffix: 3, error: true, pageCurrent: 2)
        T.expect(layout.showsPageButtons && layout.canPage(.previous) && layout.canPage(.next))
        T.expectEqual(layout.highlighted, -1)
        T.expect(layout.candidatesGreyed)
    }

    T.test("aux code: with Increase contrast an error also has a cross after the text, inside the window") {
        let plain = auxLayout("ni;zz", suffix: 3, error: true, texts: ["a"])
        let marked = auxLayout("ni;zz", suffix: 3, error: true, texts: ["a"], highContrast: true)
        T.expect(plain.preedit?.runs.contains { $0.text == "\u{00D7}" } == false)
        guard let runs = marked.preedit?.runs, let last = runs.last, runs.count > 1 else {
            T.expect(false, "no runs")
            return
        }
        T.expectEqual(last.text, "\u{00D7}")
        T.expectEqual(last.kind, .auxError)
        T.expect(last.rect.left >= runs[runs.count - 2].rect.left + 3 * 8, "after the suffix")
        T.expect(last.rect.width >= 8, "not clipped away: \(last.rect)")
        // No mark on a suffix that matches.
        let matching = auxLayout("ni;zz", suffix: 3, error: false, highContrast: true)
        T.expect(matching.preedit?.runs.contains { $0.text == "\u{00D7}" } == false)
        // The cursor inside the text moves the mark with the runs.
        let cursor = auxLayout("ni;zz", suffix: 3, error: true, texts: ["a"], cursor: 1, highContrast: true)
        T.expect((cursor.preedit?.runs.last?.rect.left ?? 0) > last.rect.left)
    }

    T.test("aux code: a suffix that does not fit the text is none, and it starts on a character") {
        T.expectEqual(PreeditInput(text: "abc", cursor: 3, auxSuffixBytes: 4).auxSuffixBytes, 0)
        T.expectEqual(PreeditInput(text: "abc", cursor: 3, auxSuffixBytes: -1).auxSuffixBytes, 0)
        T.expectEqual(PreeditInput(text: "ab;", cursor: 3, convertedPrefix: 2, auxSuffixBytes: 2).auxSuffixBytes, 0)
        T.expectEqual(PreeditInput(text: "a\u{4F60}", cursor: 4, auxSuffixBytes: 2).auxSuffixBytes, 3)
    }

    T.test("preedit icon of a skin: the text moves right by the icon and its gap, the line is as tall as it") {
        let style = CandidateStyle()
        let theme = Theme()
        let page = CandidatePageInput(items: [CandidateItem(text: "candidate")])
        let preedit = PreeditInput(text: "abc", cursor: 1)
        let without = calculateCandidateWindowLayout(
            CandidateWindowInput(page: page, preedit: preedit), style: style, theme: theme, measurer: measurer)
        let with = calculateCandidateWindowLayout(
            CandidateWindowInput(page: page, preedit: preedit,
                                 preeditIcon: PreeditIconMetrics(width: 30, height: 30, gap: 6)),
            style: style, theme: theme, measurer: measurer)
        guard let a = without.preedit, let b = with.preedit else {
            T.expect(false, "no preedit")
            return
        }
        T.expectEqual(a.iconRect, .zero)
        T.expectEqual(b.contentHeight, 30)
        T.expectRect(b.iconRect, left: 12, top: 12, right: 42, bottom: 42)
        T.expectEqual(b.runs[0].rect.left, a.runs[0].rect.left + 36)
        T.expectEqual(b.cursorRect.left, a.cursorRect.left + 36)
        T.expectEqual(with.rows[0].textRect.top - without.rows[0].textRect.top, 30 - a.contentHeight)
    }

    T.test("preedit input: offsets move to character boundaries and bad focus means none") {
        let text = "你好ab"   // 3 + 3 + 2 bytes
        let input = PreeditInput(text: text, cursor: 4, convertedPrefix: 1, focusedStart: 3, focusedEnd: 99)
        T.expectEqual(input.cursor, 3)           // inside 好: back to its start
        T.expectEqual(input.convertedPrefix, 0)  // inside 你
        T.expectEqual(input.focusedStart, 3)
        T.expectEqual(input.focusedEnd, 8)       // clamped to the length

        // A focus that starts before the converted part, or ends before it starts: none.
        let backwards = PreeditInput(text: "abcd", cursor: 0, convertedPrefix: 2, focusedStart: 1, focusedEnd: 3)
        T.expectEqual(backwards.focusedStart, 4)
        T.expectEqual(backwards.focusedEnd, 4)
        // An empty focus at 0 is none as well.
        let empty = PreeditInput(text: "abcd", cursor: 0, focusedStart: 0, focusedEnd: 0)
        T.expectEqual(empty.focusedStart, 4)
        // No focus given: none, with the cursor at the end.
        let plain = PreeditInput.plain("abc")
        T.expectEqual(plain.cursor, 3)
        T.expectEqual(plain.focusedStart, 3)
        T.expectEqual(plain.focusedEnd, 3)
    }

    T.test("preedit: plain text is one run on the preedit line, no highlight, no cursor") {
        let layout = windowLayout(.plain("abcd"))
        let preedit = layout.preedit!
        T.expectEqual(preedit.runs.count, 1)
        T.expectRect(preedit.runs[0].rect, left: 12, top: 14, right: 12 + 32 + 5, bottom: 34)
        T.expectEqual(preedit.runs[0].kind, .active)
        T.expect(!preedit.runs[0].focused)
        T.expectEqual(preedit.activeRect.width, 0)
        T.expectEqual(preedit.cursorRect, .zero)
        T.expectEqual(preedit.contentHeight, 24)
    }

    T.test("preedit: syllable marks stay outside the highlighted syllable") {
        let converted = "华锐"
        let text = converted + "ji'shu"
        let n = converted.utf8.count
        let input = PreeditInput(text: text, cursor: n, convertedPrefix: n, focusedStart: n,
                                 focusedEnd: n + 2, hasSyllableBoundaries: true)
        let preedit = windowLayout(input).preedit!
        T.expect(preedit.activeRect.width > 0)
        T.expect(preedit.cursorInFocus)
        T.expect(preedit.cursorRect.width >= 2)
        T.expect(preedit.cursorRect.left > preedit.activeRect.left)
        T.expect(preedit.cursorRect.height < preedit.activeRect.height)
        T.expectEqual(preedit.runs.first?.kind, .converted)
        T.expectEqual(preedit.runs.first?.text, converted)
        let separator = preedit.runs.first(where: { $0.kind == .separator })
        T.expect(separator != nil)
        T.expect((separator?.rect.left ?? 0) > preedit.activeRect.right)
        T.expect(separator?.focused == false)
        T.expect(preedit.runs.contains(where: { $0.focused && $0.text == "ji" }))
        // The converted text is followed by the 6 point gap, then the padded highlight.
        let focused = preedit.runs.first(where: { $0.focused })!
        T.expect(focused.rect.left >= preedit.activeRect.left + 4)
    }

    T.test("preedit: without syllable boundaries an apostrophe is just a letter") {
        let preedit = windowLayout(PreeditInput(text: "don't", cursor: 5)).preedit!
        T.expectEqual(preedit.runs.map(\.text), ["don't"])
        let split = windowLayout(PreeditInput(text: "ni'hao", cursor: 6, hasSyllableBoundaries: true)).preedit!
        T.expectEqual(split.runs.map(\.text), ["ni", "'", "hao"])
        T.expectEqual(split.runs.map(\.kind), [.active, .separator, .active])
    }

    T.test("preedit: the cursor opens a slot and splits the run it is in") {
        let input = PreeditInput(text: "ni'hao", cursor: 4, hasSyllableBoundaries: true)  // before the "a"
        let preedit = windowLayout(input).preedit!
        T.expectEqual(preedit.runs.map(\.text), ["ni", "'", "h", "ao"])
        T.expect(preedit.cursorRect.width >= 2)
        let suffix = preedit.runs.last!
        // One point of gap between the cursor and the text that follows it.
        T.expect(preedit.cursorRect.right + 1 <= suffix.rect.left)
        let prefix = preedit.runs[2]
        T.expect(prefix.rect.right <= preedit.cursorRect.left)

        // At a run boundary nothing is split: the later runs just move right.
        let atStart = windowLayout(PreeditInput(text: "ni'hao", cursor: 0, hasSyllableBoundaries: true)).preedit!
        T.expectEqual(atStart.runs.map(\.text), ["ni", "'", "hao"])
        T.expect(atStart.cursorRect.right + 1 <= atStart.runs[0].rect.left)

        // Chinese text: the cursor between two characters.
        let chinese = windowLayout(PreeditInput(text: "你好", cursor: 3)).preedit!
        T.expectEqual(chinese.runs.map(\.text), ["你", "好"])
        T.expect(chinese.cursorRect.right + 1 <= chinese.runs[1].rect.left)
    }

    T.test("preedit: the slot is as wide as the cursor plus its gaps") {
        let plain = windowLayout(PreeditInput(text: "abcd", cursor: 4)).preedit!
        let inside = windowLayout(PreeditInput(text: "abcd", cursor: 2)).preedit!
        T.expectEqual(inside.requiredWidth - plain.requiredWidth, 2 + 1 + 1)
    }

    T.test("preedit: the highlight and the cursor use the configured padding, border and corner") {
        var style = CandidateStyle()
        style.layout.preeditHighlightPaddingX = 9
        style.layout.preeditHighlightPaddingY = 5
        style.layout.preeditBoundaryGap = 7
        style.layout.preeditHighlightCorner = 11
        style.layout.preeditHighlightBorderWidth = 3
        let input = PreeditInput(text: "ji'shu", cursor: 0, focusedStart: 0, focusedEnd: 2, hasSyllableBoundaries: true)
        let preedit = windowLayout(input, style: style).preedit!
        T.expectEqual(preedit.cornerRadius, 11)
        T.expectEqual(preedit.borderWidth, 3)
        // The highlight is the text plus 5 above and below.
        T.expectEqual(preedit.activeRect.height, 20 + 10)
        let focused = preedit.runs.first(where: { $0.focused })!
        T.expectEqual(focused.rect.top - preedit.activeRect.top, 5)
        let separator = preedit.runs.first(where: { $0.kind == .separator })!
        T.expectEqual(separator.rect.left - preedit.activeRect.right, 7)
        // The cursor keeps clear of the rounded corner and the border: the safe inset is
        // (3 + 1) / 2 + 1 = 3 from top and bottom, plus the 11 corner at the sides.
        T.expect(preedit.cursorRect.top >= preedit.activeRect.top + 3)
        T.expect(preedit.cursorRect.bottom <= preedit.activeRect.bottom - 3)
        T.expect(preedit.cursorRect.left >= preedit.activeRect.left + 3 + 11)
        // The cursor is 80% of the text height (16 of 20), centred in the line.
        T.expectEqual(preedit.cursorRect.height, 16)
    }

    T.test("preedit: a cursor outside the highlight is not in focus") {
        let input = PreeditInput(text: "ji'shu", cursor: 3, focusedStart: 0, focusedEnd: 2, hasSyllableBoundaries: true)
        let preedit = windowLayout(input).preedit!
        T.expect(!preedit.cursorInFocus)
        T.expect(preedit.cursorRect.width >= 2)
        // A cursor in front of the highlight moves it along.
        let before = windowLayout(PreeditInput(text: "xyji", cursor: 0, focusedStart: 2, focusedEnd: 4)).preedit!
        let reference = windowLayout(PreeditInput(text: "xyji", cursor: 4, focusedStart: 2, focusedEnd: 4)).preedit!
        T.expectEqual(before.activeRect.left - reference.activeRect.left, 4)
        T.expect(!before.cursorInFocus)
    }

    T.test("preedit: long text is clipped between the margins and the cursor may disappear") {
        var style = CandidateStyle()
        style.layout.maxWidth = 160
        style.layout.preeditHighlightPaddingX = 20
        let text = String(repeating: "w", count: 128)
        let input = PreeditInput(text: text, cursor: 64, focusedStart: 0, focusedEnd: 128)
        let layout = windowLayout(input, style: style)
        let preedit = layout.preedit!
        // The text is 1024 points wide: the window is as wide as allowed (160 and the border),
        // and nothing leaves the area between the 12 point margins.
        T.expectEqual(layout.size.width, 162)
        T.expect(preedit.activeRect.right <= 148)
        for run in preedit.runs {
            T.expect(run.rect.left >= 12, "run starts at \(run.rect.left)")
            T.expect(run.rect.right <= 148, "run ends at \(run.rect.right)")
        }
        // A cursor that is clipped away leaves no sliver.
        T.expect(preedit.cursorRect == .zero
                 || (preedit.cursorRect.left >= 12 && preedit.cursorRect.right <= 148))
        // Near the left edge the cursor still fits and the text after it starts beyond it.
        let near = windowLayout(PreeditInput(text: text, cursor: 5, focusedStart: 0, focusedEnd: 128), style: style)
        T.expect((near.preedit?.cursorRect.width ?? 0) > 0)
        let suffix = near.preedit?.runs.last
        T.expect((near.preedit?.cursorRect.right ?? 0) + 1 <= (suffix?.rect.left ?? 0))
    }

    T.test("preedit: the window is at least as wide as the preedit asks, up to the maximum") {
        var style = CandidateStyle()
        let text = String(repeating: "m", count: 60)   // 480 points
        let wide = windowLayout(.plain(text), style: style)
        T.expect(wide.size.width >= 12 + 480 + 12)
        style.layout.maxWidth = 300
        let capped = windowLayout(.plain(text), style: style)
        T.expect(capped.size.width <= 300 + 2)
    }

    T.test("preedit: a taller preedit font makes the line taller than the candidate rows") {
        var style = CandidateStyle()
        style.layout.labelFontPoint = 30   // 40 points, 44 high
        let layout = windowLayout(.plain("ab"), style: style)
        T.expectEqual(layout.preedit?.contentHeight, 44 + 4)
        T.expectEqual(layout.rows[0].labelRect.top, 12 + 48 + 10)
    }
}
