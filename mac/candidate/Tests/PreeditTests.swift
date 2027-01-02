// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The preedit uses the 12 point font of the default style: 16 points, a Latin character is 8
// wide and a line is 20 high. The line is as tall as a candidate row (23: the 19 point candidate
// font) and starts at y = 12, the text centred in it at y = 13. Since Windows 1.8.3 the focused
// part has no box and the line no padding for one (note 28 §2).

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

    T.test("aux code: the error starts in the middle of the preedit, the cursor before, in and after it") {
        for cursor in [2, 5, 8] {
            let layout = auxLayout("wo`rmmen", suffix: 6, error: true, cursor: cursor)
            let runs = layout.preedit?.runs ?? []
            T.expectEqual(runs.filter { $0.kind == .auxError }.map(\.text).joined(), "`rmmen", "cursor \(cursor)")
            T.expectEqual(runs.filter { $0.kind != .auxError }.map(\.text).joined(), "wo", "cursor \(cursor)")
            T.expectEqual(layout.highlighted, -1)
        }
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

    T.test("preedit: plain text is one run on the preedit line, no box, no cursor") {
        let layout = windowLayout(.plain("abcd"))
        let preedit = layout.preedit!
        T.expectEqual(preedit.runs.count, 1)
        // The line is a candidate row tall (23), the 20 point text centred in it.
        T.expectRect(preedit.runs[0].rect, left: 12, top: 13, right: 12 + 32 + 5, bottom: 33)
        T.expectEqual(preedit.runs[0].kind, .active)
        T.expect(!preedit.runs[0].focused)
        T.expectEqual(preedit.cursorRect, .zero)
        T.expectEqual(preedit.contentHeight, 23)
        T.expect(!preedit.scrolled)
    }

    T.test("preedit: syllable marks stay outside the focused syllable, one gap after it") {
        let converted = "华锐"
        let text = converted + "ji'shu"
        let n = converted.utf8.count
        let input = PreeditInput(text: text, cursor: n, convertedPrefix: n, focusedStart: n,
                                 focusedEnd: n + 2, hasSyllableBoundaries: true)
        let preedit = windowLayout(input).preedit!
        T.expect(preedit.cursorInFocus)
        T.expect(preedit.cursorRect.width >= 2)
        T.expectEqual(preedit.runs.first?.kind, .converted)
        T.expectEqual(preedit.runs.first?.text, converted)
        let separator = preedit.runs.first(where: { $0.kind == .separator })
        T.expect(separator != nil)
        T.expect(separator?.focused == false)
        T.expect(preedit.runs.contains(where: { $0.focused && $0.text == "ji" }))
        // The converted text (32) and its 6 point gap, then the cursor's 4 point slot and the
        // focused syllable without a gap before it (nothing typed is before it), then the
        // boundary gap (1) and the mark.
        let focused = preedit.runs.first(where: { $0.focused })!
        T.expectEqual(focused.rect.left, 12 + 32 + 6 + 4)
        T.expectEqual(preedit.cursorRect.left, 12 + 32 + 6 + 1)
        T.expectEqual((separator?.rect.left ?? 0) - (focused.rect.left + 16), 1)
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

    // Windows 1.8.3 (note 28 §2) dropped the box and its four layout keys: preedit_boundary_gap now
    // is the gap on each side of the focused part where there is text beside it, and the cursor is
    // centred on the text instead of being kept inside the box.
    T.test("preedit: the focused part has the boundary gap on each side with text beside it; the cursor is centred") {
        var style = CandidateStyle()
        style.layout.preeditBoundaryGap = 7
        let middle = PreeditInput(text: "ab'cd'ef", cursor: 8, focusedStart: 3, focusedEnd: 5,
                                  hasSyllableBoundaries: true)
        let runs = windowLayout(middle, style: style).preedit!.runs
        T.expectEqual(runs.map(\.text), ["ab", "'", "cd", "'", "ef"])
        T.expectEqual(runs.map(\.focused), [false, false, true, false, false])
        T.expectEqual(runs[2].rect.left - (runs[1].rect.left + 8), 7)
        T.expectEqual(runs[3].rect.left - (runs[2].rect.left + 16), 7)
        // At the start of the text no gap before it; at the end none after it.
        let first = windowLayout(PreeditInput(text: "cd'ef", cursor: 5, focusedStart: 0, focusedEnd: 2,
                                              hasSyllableBoundaries: true), style: style).preedit!.runs
        T.expectEqual(first[0].rect.left, 12)
        T.expectEqual(first[1].rect.left - (first[0].rect.left + 16), 7)
        let last = windowLayout(PreeditInput(text: "ab'cd", cursor: 5, focusedStart: 3, focusedEnd: 5,
                                             hasSyllableBoundaries: true), style: style).preedit!
        // The width ends after the last glyph's slack (5): Windows 1.8.3 keeps its overhang in the window.
        T.expectEqual(last.requiredWidth, 12 + 16 + 8 + 7 + 16 + 5 + 12)
        // The cursor is 80% of the text height (16 of 20), centred on the text (top 13).
        let cursor = windowLayout(PreeditInput(text: "ji'shu", cursor: 0, focusedStart: 0, focusedEnd: 2,
                                               hasSyllableBoundaries: true), style: style).preedit!
        T.expect(cursor.cursorInFocus)
        T.expectEqual(cursor.cursorRect.height, 16)
        T.expectEqual(cursor.cursorRect.top, 13 + 2)
    }

    T.test("preedit: a cursor outside the highlight is not in focus") {
        let input = PreeditInput(text: "ji'shu", cursor: 3, focusedStart: 0, focusedEnd: 2, hasSyllableBoundaries: true)
        let preedit = windowLayout(input).preedit!
        T.expect(!preedit.cursorInFocus)
        T.expect(preedit.cursorRect.width >= 2)
        // A cursor in front of the focused part moves it along by its slot.
        let before = windowLayout(PreeditInput(text: "xyji", cursor: 0, focusedStart: 2, focusedEnd: 4)).preedit!
        let reference = windowLayout(PreeditInput(text: "xyji", cursor: 4, focusedStart: 2, focusedEnd: 4)).preedit!
        let focusedLeft = { (p: PreeditGeometry) in p.runs.first(where: { $0.focused })?.rect.left ?? 0 }
        T.expectEqual(focusedLeft(before) - focusedLeft(reference), 4)
        T.expect(!before.cursorInFocus)
    }

    // Windows 1.8.3 (#61, note 24 §4.2): a line wider than the window used to be cut at the right,
    // where one types; now it scrolls so that its end, or the cursor, shows, with an ellipsis at
    // the left.
    T.test("preedit: a long line scrolls to the cursor, with an ellipsis at the left, inside the margins") {
        var style = CandidateStyle()
        style.layout.maxWidth = 160
        let text = String(repeating: "w", count: 128)
        let input = PreeditInput(text: text, cursor: 64, focusedStart: 0, focusedEnd: 128)
        let layout = windowLayout(input, style: style)
        let preedit = layout.preedit!
        // The text is 1024 points wide: the window is as wide as allowed (160 and the border),
        // and nothing leaves the area between the 12 point margins.
        T.expectEqual(layout.size.width, 162)
        T.expect(preedit.scrolled)
        T.expectEqual(preedit.runs.first?.text, "\u{2026}")
        T.expectEqual(preedit.runs.first?.kind, .separator)
        // The ellipsis takes its width and the slack (8 + 5) from the left margin.
        T.expectRect(preedit.runs[0].rect, left: 12, top: 13, right: 25, bottom: 33)
        for run in preedit.runs {
            T.expect(run.rect.left >= 12, "run starts at \(run.rect.left)")
            T.expect(run.rect.right <= 148, "run ends at \(run.rect.right)")
        }
        for run in preedit.runs.dropFirst() { T.expect(run.rect.left >= 25, "\(run.rect)") }
        // The cursor's slot ends at the right edge: the cursor shows.
        T.expectRect(preedit.cursorRect, left: 145, top: 15, right: 147, bottom: 31)

        // The cursor at the end: the last letter shows at the right edge, whole.
        let end = windowLayout(PreeditInput(text: text, cursor: 128, focusedStart: 0, focusedEnd: 128),
                               style: style).preedit!
        T.expect(end.scrolled)
        T.expectEqual(end.runs.first?.text, "\u{2026}")
        T.expectEqual(end.runs.last?.rect.right, 148)
        let tail = end.runs.last?.text ?? ""
        T.expect(!tail.isEmpty && tail.allSatisfy { $0 == "w" }, tail)
        // The kept text starts after the ellipsis and ends at the right edge with its slack.
        T.expectEqual((end.runs.last?.rect.left ?? 0) + CGFloat(tail.count) * 8 + 5, 148)
        T.expect((end.runs.last?.rect.left ?? 0) >= 25)

        // A line that fits is not scrolled and has no ellipsis.
        let short = windowLayout(PreeditInput(text: "wwww", cursor: 2), style: style).preedit!
        T.expect(!short.scrolled && !short.runs.contains { $0.text == "\u{2026}" })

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
        T.expectEqual(layout.preedit?.contentHeight, 44)
        T.expectEqual(layout.rows[0].labelRect.top, 12 + 44 + 10)
    }

    T.test("corrected keys (#64): split off in their own kind, inside a run, across a mark, before the aux code") {
        @MainActor func runs(_ input: PreeditInput) -> [PreeditRun] { windowLayout(input).preedit?.runs ?? [] }
        // Inside one run: each piece but the last as wide as its text, the last keeps the run's end.
        let inside = runs(PreeditInput(text: "nihao", cursor: 5, correctedKeys: [KeyRange(1, 3)]))
        T.expectEqual(inside.map(\.text), ["n", "ih", "ao"])
        T.expectEqual(inside.map(\.kind), [.active, .corrected, .active])
        if inside.count == 3 {
            T.expectRect(inside[0].rect, left: 12, top: 13, right: 20, bottom: 33)
            T.expectRect(inside[1].rect, left: 20, top: 13, right: 36, bottom: 33)
            T.expectRect(inside[2].rect, left: 36, top: 13, right: 12 + 40 + 5, bottom: 33)
        }
        // Across a syllable mark (w'i): every run in the range.
        let across = runs(PreeditInput(text: "w'i", cursor: 3, hasSyllableBoundaries: true,
                                       correctedKeys: [KeyRange(0, 3)]))
        T.expectEqual(across.map(\.text), ["w", "'", "i"])
        T.expectEqual(across.map(\.kind), [.corrected, .corrected, .corrected])
        // Right before an aux code.
        let aux = runs(PreeditInput(text: "ni;ab", cursor: 5, auxSuffixBytes: 3, correctedKeys: [KeyRange(0, 2)]))
        T.expectEqual(aux.map(\.text), ["ni", ";ab"])
        T.expectEqual(aux.map(\.kind), [.corrected, .auxSuffix])
    }

    T.test("corrected keys: several in one line, each split off, a bad one dropped and the others kept") {
        let input = PreeditInput(text: "wieshnme", cursor: 8, correctedKeys: [KeyRange(1, 3), KeyRange(4, 6)])
        let shown = windowLayout(input).preedit?.runs ?? []
        T.expectEqual(shown.map(\.text), ["w", "ie", "s", "hn", "me"])
        T.expectEqual(shown.map(\.kind), [.active, .corrected, .active, .corrected, .active])
        // The line is as wide as without the marks.
        let plain = windowLayout(PreeditInput(text: "wieshnme", cursor: 8)).preedit?.runs ?? []
        T.expectEqual(shown.last?.rect.right, plain.last?.rect.right)
        T.expectEqual(PreeditInput(text: "wieshnme", cursor: 8,
                                   correctedKeys: [KeyRange(1, 3), KeyRange(5, 5), KeyRange(6, 9), KeyRange(4, 6)])
                          .correctedKeys, [KeyRange(1, 3), KeyRange(4, 6)])
        // Across two syllables with a mark between them.
        let two = windowLayout(PreeditInput(text: "zhogn'gou", cursor: 9, focusedStart: 0, focusedEnd: 9,
                                            hasSyllableBoundaries: true,
                                            correctedKeys: [KeyRange(3, 5), KeyRange(7, 9)])).preedit?.runs ?? []
        T.expectEqual(two.filter { $0.kind == .corrected }.map(\.text), ["gn", "ou"])
    }

    T.test("corrected keys (#64): a range that is empty, reversed, in the converted part or the aux code is none") {
        func range(_ input: PreeditInput) -> [Int] { input.correctedKeys.flatMap { [$0.begin, $0.end] } }
        T.expectEqual(range(PreeditInput(text: "nihao", cursor: 5, correctedKeys: [KeyRange(2, 4)])), [2, 4])
        T.expectEqual(range(PreeditInput(text: "nihao", cursor: 5, correctedKeys: [KeyRange(3, 3)])), [])
        T.expectEqual(range(PreeditInput(text: "nihao", cursor: 5, correctedKeys: [KeyRange(4, 2)])), [])
        // Checked as given, as the Windows window does: a range outside the text is none, not cut
        // down to fit.
        T.expectEqual(range(PreeditInput(text: "nihao", cursor: 5, correctedKeys: [KeyRange(-1, 2)])), [])
        T.expectEqual(range(PreeditInput(text: "nihao", cursor: 5, correctedKeys: [KeyRange(2, 9)])), [])
        T.expectEqual(range(PreeditInput(text: "nihao", cursor: 5, correctedKeys: [KeyRange(2, 5)])), [2, 5])
        T.expectEqual(range(PreeditInput(text: "你hao", cursor: 6, convertedPrefix: 3,
                                         correctedKeys: [KeyRange(1, 5)])), [])
        T.expectEqual(range(PreeditInput(text: "ni;ab", cursor: 5, auxSuffixBytes: 3,
                                         correctedKeys: [KeyRange(1, 4)])), [])
        // Offsets move back onto a character.
        T.expectEqual(range(PreeditInput(text: "a你b", cursor: 5, correctedKeys: [KeyRange(2, 4)])), [1, 4])
        // ... and a range inside one character, so moved, is empty: none.
        T.expectEqual(range(PreeditInput(text: "a你b", cursor: 5, correctedKeys: [KeyRange(2, 3)])), [])
        // Nothing marked without a range.
        T.expect(!(windowLayout(.plain("nihao")).preedit?.runs.contains { $0.kind == .corrected } ?? true))
    }
}
