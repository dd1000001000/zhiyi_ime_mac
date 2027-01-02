// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Numbers in these tests come from the FixedWidthMeasurer of TestKit.swift. With the default
// 14 point font (19 points tall): a Latin character is 9.5 wide, a Chinese one 19, a line is 23
// high, and the slack after text is max(2, 23 / 4) = 5. The defaults of LayoutConfig apply
// (margins 12, hilite padding 4 x 2, spacings 4 / 8, border 1, minimum width 160).

import CoreGraphics
import Foundation

private let measurer = FixedWidthMeasurer()

private func items(_ texts: String...) -> [CandidateItem] { texts.map { CandidateItem(text: $0) } }

private func horizontal(_ list: [CandidateItem], config: LayoutConfig = LayoutConfig(), pageTotal: Int = 1,
                        letters: Bool = false, minGlossLines: Int = 0,
                        expandButtonWidth: CGFloat = 0) -> CandidateLayoutResult {
    calculateHorizontalLayout(items: list, fontName: "Test", fontSize: 14, config: config,
                              pageTotal: pageTotal, letterLabels: letters, minGlossLines: minGlossLines,
                              expandButtonWidth: expandButtonWidth, measurer: measurer)
}

/// Character counts as widths: wrapping rules without fonts.
private func countWidth(_ text: String) -> CGFloat { CGFloat(text.count) }

private func vertical(_ list: [CandidateItem], config: LayoutConfig = LayoutConfig()) -> CandidateLayoutResult {
    calculateVerticalLayout(items: list, fontName: "Test", fontSize: 14, config: config, measurer: measurer)
}

@MainActor
func registerLayoutTests() {
    typealias T = TestKit

    T.test("labels: digits 1-9 then 0, letters in V mode") {
        T.expectEqual((0..<10).map { candidateLabel(index: $0) }.joined(separator: " "),
                      "1. 2. 3. 4. 5. 6. 7. 8. 9. 0.")
        T.expectEqual(candidateLabel(index: 0, letters: true), "a.")
        T.expectEqual(candidateLabel(index: 7, letters: true), "h.")
    }

    T.test("line breaks: a candidate of several lines is one row, a space for each run of breaks") {
        T.expectEqual(oneLine("a\nb"), "a b")
        T.expectEqual(oneLine("a\r\n\r\nb\rc\u{2028}d\u{2029}e\u{85}f\u{0B}g\u{0C}h"), "a b c d e f g h")
        T.expectEqual(oneLine("你 好"), "你 好")
        T.expectEqual(oneLine("\n"), " ")
        let broken = CandidateItem(text: "ab\ncd", comment: "x", recommended: true, gloss: "g")
        T.expectEqual(broken.onOneLine, CandidateItem(text: "ab cd", comment: "x", recommended: true, gloss: "g"))
        for layout in [{ horizontal($0) }, { vertical($0) }] as [([CandidateItem]) -> CandidateLayoutResult] {
            let one = layout(items("ab cd", "e")), two = layout(items("ab\r\ncd", "e"))
            T.expectEqual(two.rows.map(\.text), ["ab cd", "e"])
            T.expectEqual(two.rows.map(\.textRect), one.rows.map(\.textRect), "measured as it is drawn")
            T.expectEqual(two.width, one.width)
            T.expectEqual(two.height, one.height)
        }
    }

    T.test("gloss: senses are split, labelled and cut to a count") {
        let encoded = "n.\u{1F}now\u{1E}adv.\u{1F}at present\u{1E}\u{1E}plain\u{1E}v.\u{1F}"
        let parts = decodeCandidateGloss(encoded)
        // A sense with no text (the last) and an empty sense are dropped.
        T.expectEqual(parts.map(\.label), ["n.", "adv.", ""])
        T.expectEqual(parts.map(\.text), ["now", "at present", "plain"])
        T.expectEqual(glossDisplayText(encoded, count: 2), "n. now \u{00B7} adv. at present")
        T.expectEqual(glossDisplayText(encoded, count: 1), "n. now")
        T.expectEqual(glossDisplayText(encoded, count: 0), "")
        T.expectEqual(glossDisplayText(encoded, count: 9), "n. now \u{00B7} adv. at present \u{00B7} plain")
        T.expectEqual(decodeCandidateGloss("").count, 0)
    }

    T.test("extent: more candidates may follow unless the list is exhausted at the page end") {
        T.expect(CandidateExtent(knownCount: 5, state: .exhausted).mayContinue(returnedEnd: 3))
        T.expect(!CandidateExtent(knownCount: 3, state: .exhausted).mayContinue(returnedEnd: 3))
        T.expect(CandidateExtent(knownCount: 3, state: .indeterminate, complete: false).mayContinue(returnedEnd: 3))
    }

    T.test("auto width: 960 points or 80% of the screen, whichever is less") {
        T.expectEqual(autoMaximumWidth(screenWidth: 1000), 800)
        T.expectEqual(autoMaximumWidth(screenWidth: 1100), 880)
        T.expectEqual(autoMaximumWidth(screenWidth: 1200), 960)
        T.expectEqual(autoMaximumWidth(screenWidth: 3000), 960)
        T.expectEqual(autoMaximumWidth(screenWidth: 0), 0)
        T.expectEqual(autoMaximumWidth(screenWidth: 1, scale: 1), 1)  // never below one point
    }

    T.test("resolved config: the screen limits the width, an explicit maximum is kept when smaller") {
        var cfg = LayoutConfig()
        cfg.borderWidth = 1
        T.expectEqual(cfg.resolved(forScreenWidth: 1000).maxWidth, 798)   // 800 - 2 * border
        T.expectEqual(cfg.resolved(forScreenWidth: 0).maxWidth, 0)        // unknown screen: untouched
        cfg.maxWidth = 500
        T.expectEqual(cfg.resolved(forScreenWidth: 1000).maxWidth, 500)
        cfg.maxWidth = 100_000
        cfg.minWidth = 100_000
        let clamped = cfg.resolved(forScreenWidth: 1000)
        T.expectEqual(clamped.maxWidth, 998)    // never wider than the screen
        T.expectEqual(clamped.minWidth, 998)
    }

    T.test("horizontal: exact rectangles of two short candidates") {
        let result = horizontal(items("ab", "cd"))
        T.expectEqual(result.rowHeight, 23)
        T.expectEqual(result.rows.count, 2)
        let first = result.rows[0], second = result.rows[1]
        T.expectEqual(first.label, "1.")
        T.expectRect(first.labelRect, left: 12, top: 12, right: 31, bottom: 35)
        T.expectRect(first.textRect, left: 35, top: 12, right: 59, bottom: 35)       // 19 + slack 5
        T.expectRect(first.highlightRect, left: 8, top: 10, right: 63, bottom: 37)   // padded 4 x 2
        T.expectEqual(first.commentRect, .zero)
        T.expectEqual(first.glossRect, .zero)
        T.expectRect(second.labelRect, left: 67, top: 12, right: 86, bottom: 35)
        T.expectRect(second.textRect, left: 90, top: 12, right: 114, bottom: 35)
        // Content ends at 114 + candidate spacing 8 + margin 12 = 134, but the minimum is 160.
        T.expectEqual(result.width, 160)
        T.expectEqual(result.height, 23 + 24)
    }

    T.test("horizontal: the comment follows the text in brackets and widens the cell") {
        var item = CandidateItem(text: "低")
        let plain = horizontal([item], config: { var c = LayoutConfig(); c.minWidth = 0; return c }())
        item.comment = "a"
        var cfg = LayoutConfig()
        cfg.minWidth = 0
        let hinted = horizontal([item], config: cfg)
        let row = hinted.rows[0]
        T.expectEqual(row.text, "低")
        T.expectEqual(row.comment, " (a)")
        T.expectRect(row.commentRect, left: 54, top: 12, right: 97, bottom: 35)  // 4 * 9.5 + 5, from the text end
        T.expectEqual(row.highlightRect.right, 97 + 4)
        T.expectEqual(hinted.width - plain.width, 38)
    }

    T.test("horizontal: a candidate that does not fit ends the row, the first one never does") {
        var cfg = LayoutConfig()
        cfg.maxWidth = 100
        let list = items("abc", "this candidate must not fit after the first", "x")
        let result = horizontal(list, config: cfg)
        T.expectEqual(result.rows.map(\.index), [0])   // "x" would fit, but the row has ended
        T.expect(result.width <= 100)

        // Even a first candidate that is too wide is shown, shortened.
        let wide = horizontal(items(String(repeating: "w", count: 80)), config: cfg)
        T.expectEqual(wide.rows.count, 1)
        T.expect(wide.rows[0].text.contains("\u{2026}"))
    }

    T.test("horizontal: a single long candidate is shortened in the middle, 70% / 30%") {
        var cfg = LayoutConfig()
        cfg.maxWidth = 200
        let text = "窗口太窄的时候中间部分会被省略"
        let result = horizontal(items(text), config: cfg)
        let row = result.rows[0]
        // Room for the text: 200 - 24 - 23 - 8 - slack 5 = 140; the ellipsis takes 10;
        // 70% of 130 is 91 points: 4 characters in front; 39 points: 2 characters behind.
        T.expectEqual(row.text, "窗口太窄\u{2026}省略")
        T.expectEqual(row.textRect.width, 6 * 19 + 10 + 5)
        T.expect(result.width <= 200)
        T.expectEqual(result.width, 35 + 129 + 8 + 12)   // text starts at 35
    }

    T.test("horizontal: the width floor and ceiling apply, the page buttons come on top") {
        var cfg = LayoutConfig()
        cfg.minWidth = 300
        T.expectEqual(horizontal(items("ab"), config: cfg).width, 300)
        T.expectEqual(horizontal(items("ab"), config: cfg, pageTotal: 2).width, 300)  // 300 - 34 + 34
        cfg.minWidth = 0
        cfg.maxWidth = 120
        let navigation = horizontal(items("a-fairly-long-candidate"), config: cfg, pageTotal: 3)
        T.expect(navigation.width <= 120, "buttons must stay inside the maximum, got \(navigation.width)")
        let plain = horizontal(items("ab", "cd"), config: { var c = LayoutConfig(); c.minWidth = 0; return c }())
        let paged = horizontal(items("ab", "cd"), config: { var c = LayoutConfig(); c.minWidth = 0; return c }(),
                               pageTotal: 2)
        T.expectEqual(paged.width - plain.width, 34)   // two 16 point buttons and a 2 point gap
    }

    T.test("horizontal: letters label the candidates in V mode") {
        let result = horizontal(items("a", "b"), letters: true)
        T.expectEqual(result.rows.map(\.label), ["a.", "b."])
    }

    T.test("horizontal: no candidates leaves an empty window of the minimum width") {
        let result = horizontal([])
        T.expectEqual(result.rows.count, 0)
        T.expectEqual(result.width, 160)
        T.expectEqual(result.height, 47)
    }

    T.test("horizontal: a recommended candidate keeps room for its mark after the text") {
        var item = CandidateItem(text: "ab")
        item.recommended = true
        var cfg = LayoutConfig()
        cfg.minWidth = 0
        let marked = horizontal([item], config: cfg)
        let plain = horizontal(items("ab"), config: cfg)
        let row = marked.rows[0]
        T.expectEqual(row.markRect.width, 10)   // 23 * 9 / 20
        T.expectEqual(row.markRect.left, row.textRect.right)
        T.expectEqual(row.highlightRect.right, row.markRect.right + 4)
        T.expectEqual(marked.width - plain.width, 10)
    }

    T.test("vertical: columns line up and the width follows the longest row, not the minimum") {
        let result = vertical(items("ab", "cdef"))
        T.expectEqual(result.rows.count, 2)
        T.expectRect(result.rows[0].labelRect, left: 12, top: 12, right: 31, bottom: 35)
        T.expectRect(result.rows[0].textRect, left: 35, top: 12, right: 78, bottom: 35)  // widest text 43
        T.expectRect(result.rows[0].highlightRect, left: 8, top: 10, right: 82, bottom: 37)
        T.expectRect(result.rows[1].highlightRect, left: 8, top: 37, right: 82, bottom: 64)
        T.expectEqual(result.rows[1].textRect.left, result.rows[0].textRect.left)
        T.expectEqual(result.width, 35 + 43 + 4 + 12)
        T.expectEqual(result.height, 12 + 27 + 27 - 4 + 12)

        var cfg = LayoutConfig()
        cfg.minWidth = 400
        T.expectEqual(vertical(items("ab", "cdef"), config: cfg).width, result.width)
    }

    T.test("vertical: a comment sits right after its own text, not in a column") {
        var item = CandidateItem(text: "ab")
        item.comment = "x"
        let result = vertical([item, CandidateItem(text: "cdef")])
        let row = result.rows[0]
        T.expectEqual(row.commentRect.left, row.textRect.left + 19)
        T.expectEqual(row.textRect.right, row.textRect.left + 19 + 5)
    }

    T.test("vertical: rows beyond the height limit are left out") {
        var cfg = LayoutConfig()
        cfg.maxHeight = 100
        let result = vertical(items("a", "b", "c", "d", "e"), config: cfg)
        // Rows start at 12, 39 and 66; the third needs 66 + 23 + 12 = 101 points.
        T.expectEqual(result.rows.count, 2)
        T.expect(result.height <= 100)
    }

    T.test("vertical: the translation is a column after the candidates, with the senses that fit") {
        var item = CandidateItem(text: "你好")
        item.gloss = "int.\u{1F}hello\u{1E}n.\u{1F}hi"
        let wide = vertical([item])
        let row = wide.rows[0]
        // Gloss font: 11 points -> 15 -> 7.5 wide characters; 18 characters = 135, + slack 5 + 6.
        T.expectEqual(row.gloss, "int. hello \u{00B7} n. hi")
        T.expectRect(row.glossRect, left: 91, top: 12, right: 91 + 146, bottom: 35)
        T.expectEqual(row.highlightRect.right, 91 + 146 + 4)
        T.expectEqual(wide.width, 91 + 146 + 4 + 12)

        // A narrower window drops senses from the end, keeping at least one.
        var cfg = LayoutConfig()
        cfg.maxWidth = 210
        let narrow = vertical([item], config: cfg)
        T.expectEqual(narrow.rows[0].gloss, "int. hello")
        T.expect(narrow.width <= 210)
    }

    // Windows 1.8.3 (note 24 §3.3): the horizontal layout used to drop translations; it now puts
    // them under the candidate, wrapped, and the page takes the lines of its longest one.
    T.test("horizontal: a translation goes under its candidate, from the label, all senses") {
        var item = CandidateItem(text: "你好")
        item.gloss = "int.\u{1F}hello"
        let result = horizontal([item])
        let row = result.rows[0]
        // The label and the word keep a no-break space; one line of the 15 point gloss font, 19 high.
        T.expectEqual(row.gloss, "int.\u{00A0}hello")
        T.expectEqual(row.glossLineHeight, 19)
        // 10 characters of 7.5 = 75, + slack 5 + 75 / 20.
        T.expectRect(row.glossRect, left: 12, top: 35, right: 95, bottom: 54)
        // The highlight reaches over the translation, in width and height.
        T.expectRect(row.highlightRect, left: 8, top: 10, right: 99, bottom: 56)
        T.expectEqual(result.glossLines, 1)
        T.expectEqual(result.height, 23 + 19 + 24)
        T.expectEqual(row.glossLines.map(\.text), ["int.\u{00A0}hello"])

        // Two senses, the dot between them; a candidate without one keeps the page's lines in its box.
        var two = CandidateItem(text: "好")
        two.gloss = "adj.\u{1F}good\u{1E}adv.\u{1F}well"
        let page = horizontal([two, CandidateItem(text: "号")])
        T.expectEqual(page.rows[0].gloss, "adj.\u{00A0}good \u{00B7} adv.\u{00A0}well")
        T.expectEqual(page.rows[1].gloss, "")
        T.expectEqual(page.rows[1].glossRect, .zero)
        T.expectEqual(page.rows[1].highlightRect.bottom, page.rows[0].highlightRect.bottom)
    }

    T.test("horizontal: a long translation wraps at ten gloss lines' width; every box takes the page's lines") {
        var long = CandidateItem(text: "发")
        // 190 points of 7.5 point characters: 25 a line.
        long.gloss = "v.\u{1F}develop\u{1E}v.\u{1F}send out\u{1E}v.\u{1F}issue\u{1E}v.\u{1F}become"
        let result = horizontal([long, CandidateItem(text: "法")])
        let row = result.rows[0]
        let lines = row.glossLines
        T.expect(lines.count >= 2, "\(lines.map(\.text))")
        T.expectEqual(result.glossLines, lines.count)
        for line in lines {
            T.expect(CGFloat(line.text.count) * 7.5 <= 190, line.text)
            T.expect(!line.text.hasPrefix("\u{00B7}") && !line.text.hasSuffix(" "), line.text)
            T.expectEqual(line.rect.height, 19)
        }
        T.expectEqual(lines.map(\.text).joined(separator: " "), glossAllSenses(long.gloss))
        T.expectEqual(row.glossRect.height, CGFloat(lines.count) * 19)
        T.expectEqual(result.height, 23 + CGFloat(lines.count) * 19 + 24)
        T.expectEqual(result.rows[1].highlightRect.bottom, row.highlightRect.bottom)
        // The candidate is as wide as its translation; the next one starts after it.
        T.expect(result.rows[1].labelRect.left >= row.glossRect.right + 8)
    }

    T.test("horizontal: the gloss lines a page keeps (minGlossLines) without any translation") {
        let none = horizontal(items("ab", "cd"))
        let kept = horizontal(items("ab", "cd"), minGlossLines: 1)
        T.expectEqual(none.glossLines, 0)
        T.expectEqual(kept.glossLines, 1)
        T.expectEqual(kept.height - none.height, 19)
        // The line is only kept: the row is centred in the height and its box does not reach over it.
        let was = none.rows[1], now = kept.rows[1]
        for part in [\CandidateRow.labelRect, \.textRect, \.highlightRect] {
            T.expectEqual(now[keyPath: part], was[keyPath: part].offsetBy(dx: 0, dy: 9))
        }
        T.expectEqual(kept.rows[0].gloss, "")
        T.expectEqual(kept.width, none.width)
    }

    T.test("horizontal: of the lines kept the page's own are highlighted, the others are spare height around the row") {
        var item = CandidateItem(text: "你好")
        item.gloss = "int.\u{1F}hello"
        let alone = horizontal([item])
        let kept = horizontal([item], minGlossLines: 3)
        T.expectEqual(kept.glossLines, 3)
        T.expectEqual(kept.height - alone.height, 38)
        let was = alone.rows[0], now = kept.rows[0]
        for part in [\CandidateRow.labelRect, \.textRect, \.glossRect, \.highlightRect] {
            T.expectEqual(now[keyPath: part], was[keyPath: part].offsetBy(dx: 0, dy: 19))
        }
        T.expectEqual(now.commentRect, .zero)
    }

    T.test("horizontal: a single shortened candidate's box still covers its translation") {
        var cfg = LayoutConfig()
        cfg.maxWidth = 120
        var item = CandidateItem(text: String(repeating: "w", count: 60))
        item.gloss = "n.\u{1F}" + String(repeating: "x", count: 10)
        let result = horizontal([item], config: cfg)
        let row = result.rows[0]
        T.expect(row.text.contains("\u{2026}"))
        T.expect(row.highlightRect.right >= row.glossRect.right + 4, "\(row.highlightRect) \(row.glossRect)")
    }

    T.test("gloss wrap: labels stay with their word, the dot with the word before, CJK breaks anywhere") {
        T.expectEqual(wrapGlossLines("v.\u{00A0}develop the land", width: 10, measure: countWidth),
                      ["v.\u{00A0}develop", "the land"])
        T.expectEqual(wrapGlossLines("aaaa \u{00B7} bbbb", width: 6, measure: countWidth), ["aaaa \u{00B7}", "bbbb"])
        T.expectEqual(wrapGlossLines("中文字符", width: 2, measure: countWidth), ["中文", "字符"])
        T.expectEqual(wrapGlossLines("n.\u{00A0}中文", width: 4, measure: countWidth), ["n.\u{00A0}中", "文"])
        // A word wider than a line is broken by characters (a character with its mark stays whole).
        T.expectEqual(wrapGlossLines("abcdefghij", width: 4, measure: countWidth), ["abcd", "efgh", "ij"])
        T.expectEqual(wrapGlossLines("e\u{301}e\u{301}e\u{301}", width: 2, measure: countWidth),
                      ["e\u{301}e\u{301}", "e\u{301}"])
        // Trailing spaces go; a text that fits is one line; nothing gives nothing.
        T.expectEqual(wrapGlossLines("ab  ", width: 10, measure: countWidth), ["ab"])
        T.expectEqual(wrapGlossLines("ab cd", width: 10, measure: countWidth), ["ab cd"])
        T.expectEqual(wrapGlossLines("", width: 10, measure: countWidth), [])
        T.expectEqual(glossAllSenses("n.\u{1F}now\u{1E}\u{1F}plain"), "n.\u{00A0}now \u{00B7} plain")
    }

    T.test("horizontal: the expanded panel's button takes room after the page buttons, kept like theirs") {
        var cfg = LayoutConfig()
        cfg.minWidth = 0
        let plain = horizontal(items("ab", "cd"), config: cfg)
        let button = horizontal(items("ab", "cd"), config: cfg, expandButtonWidth: 16)
        let paged = horizontal(items("ab", "cd"), config: cfg, pageTotal: 2)
        let both = horizontal(items("ab", "cd"), config: cfg, pageTotal: 2, expandButtonWidth: 16)
        T.expectEqual(button.width - plain.width, 16)   // the button, no gap before it
        T.expectEqual(both.width - paged.width, 16 + 2) // the button after a 2 point gap
    }

    T.test("vertical: a single long text is shortened to its column") {
        var cfg = LayoutConfig()
        cfg.maxWidth = 150
        let result = vertical(items(String(repeating: "w", count: 60)), config: cfg)
        T.expect(result.rows[0].text.contains("\u{2026}"))
        T.expect(result.width <= 150)
    }

    T.test("truncateMiddle: unchanged when it fits, never splits a character") {
        let rounded = RoundedMeasurer(base: measurer)
        let font = FontSpec(name: "Test", typographicPoints: 14)
        T.expectEqual(truncateMiddle("abc", font: font, availableWidth: 100, measurer: rounded), "abc")
        // Six family emoji: each is one character of five scalars (76 points here).
        let emoji = String(repeating: "👨‍👩‍👧", count: 6)
        let shortened = truncateMiddle(emoji, font: font, availableWidth: 300, measurer: rounded)
        T.expect(shortened.contains("\u{2026}"))
        T.expect(shortened.hasPrefix("👨‍👩‍👧"))
        T.expect(shortened.hasSuffix("👨‍👩‍👧"))
        // Nothing fits: only the ellipsis stays.
        T.expectEqual(truncateMiddle("abcdef", font: font, availableWidth: 0, measurer: rounded), "\u{2026}")
    }

    T.test("window: the preedit line pushes the candidates down and widens the window") {
        let style = CandidateStyle()
        let theme = Theme(style: style, catalog: ThemeCatalog())
        let page = CandidatePageInput(items: items("ab", "cd"), highlighted: 0)
        let without = calculateCandidateWindowLayout(
            CandidateWindowInput(page: page), style: style, theme: theme, measurer: measurer)
        let with = calculateCandidateWindowLayout(
            CandidateWindowInput(page: page, preedit: .plain("ni")), style: style, theme: theme,
            measurer: measurer)
        // Preedit font 12 points -> 16: line 20 high, as tall as a candidate row (23; Windows 1.8.3
        // has no padding for a box around the focused part any more); plus the 10 point gap.
        T.expectEqual(with.rows[0].labelRect.top - without.rows[0].labelRect.top, 33)
        T.expectEqual(with.size.height - without.size.height, 33)
        T.expectEqual(with.size.width, without.size.width)   // "ni" is narrow: 75 + border
        // The line runs from margin to margin of the vertical window (75 wide).
        T.expectRect(with.preedit?.rect ?? .zero, left: 12, top: 12, right: 63, bottom: 35)

        let long = calculateCandidateWindowLayout(
            CandidateWindowInput(page: page, preedit: .plain(String(repeating: "m", count: 40))),
            style: style, theme: theme, measurer: measurer)
        // Text 320 and its last glyph's slack (5, kept in the window since Windows 1.8.3) between
        // the margins, border 2.
        T.expectEqual(long.size.width, 12 + 40 * 8 + 5 + 12 + 2)
    }

    T.test("window: a border widens the window but not the content coordinates") {
        var style = CandidateStyle()
        let theme = Theme()
        let page = CandidatePageInput(items: items("ab"))
        style.layout.borderWidth = 0
        let flat = calculateCandidateWindowLayout(CandidateWindowInput(page: page), style: style, theme: theme,
                                                  measurer: measurer)
        style.layout.borderWidth = 3
        let framed = calculateCandidateWindowLayout(CandidateWindowInput(page: page), style: style, theme: theme,
                                                    measurer: measurer)
        T.expectEqual(framed.size.width - flat.size.width, 6)
        T.expectEqual(framed.size.height - flat.size.height, 6)
        T.expectEqual(framed.rows[0].labelRect, flat.rows[0].labelRect)
    }

    T.test("window: the page buttons sit under the last row (vertical) or after it (horizontal)") {
        var style = CandidateStyle()
        let theme = Theme()
        let page = CandidatePageInput(items: items("ab", "cd", "ef"))
        let vertical = calculateCandidateWindowLayout(
            CandidateWindowInput(page: page, pageCurrent: 1, pageTotal: 3), style: style, theme: theme,
            measurer: measurer)
        T.expectRect(vertical.previousButtonRect, left: 12, top: 89, right: 28, bottom: 112)
        T.expectRect(vertical.nextButtonRect, left: 30, top: 89, right: 46, bottom: 112)
        // The window grows by the button row: it ends 2 points below the buttons, plus the border.
        T.expectEqual(vertical.size.height, 114 + 2)

        style.orientation = .horizontal
        let horizontal = calculateCandidateWindowLayout(
            CandidateWindowInput(page: CandidatePageInput(items: items("ab", "cd")), pageCurrent: 1, pageTotal: 2),
            style: style, theme: theme, measurer: measurer)
        // After the last highlight (right edge 118) and the 4 point gap; as tall as a highlight.
        T.expectRect(horizontal.previousButtonRect, left: 122, top: 10, right: 138, bottom: 37)
        T.expectRect(horizontal.nextButtonRect, left: 140, top: 10, right: 156, bottom: 37)
        T.expectEqual(horizontal.size.width, 168 + 2)

        let single = calculateCandidateWindowLayout(
            CandidateWindowInput(page: page, pageCurrent: 1, pageTotal: 1), style: style, theme: theme,
            measurer: measurer)
        T.expectEqual(single.previousButtonRect, .zero)
        T.expect(!single.showsPageButtons)
    }

    T.test("window: the engine's extent decides whether there is a next page") {
        let style = CandidateStyle()
        let theme = Theme()
        func layout(extent: CandidateExtent, offset: Int, current: Int, total: Int) -> CandidateWindowLayout {
            calculateCandidateWindowLayout(
                CandidateWindowInput(page: CandidatePageInput(items: items("a", "b"), pageOffset: offset, extent: extent),
                                     pageCurrent: current, pageTotal: total),
                style: style, theme: theme, measurer: measurer)
        }
        T.expectEqual(layout(extent: CandidateExtent(knownCount: 9, state: .hasMore), offset: 0, current: 1, total: 1).pageTotal, 2)
        T.expectEqual(layout(extent: CandidateExtent(knownCount: 2, state: .exhausted), offset: 0, current: 1, total: 4).pageTotal, 1)
        T.expectEqual(layout(extent: CandidateExtent(knownCount: 2, state: .indeterminate, complete: false),
                             offset: 0, current: 1, total: 1).pageTotal, 2)
        // Last page of a list: previous only.
        let last = layout(extent: CandidateExtent(knownCount: 4, state: .exhausted), offset: 2, current: 2, total: 2)
        T.expectEqual(last.pageTotal, 2)
        T.expect(last.showsPageButtons)
        // No extent information at all: the caller's page count stays.
        T.expectEqual(layout(extent: CandidateExtent(), offset: 0, current: 2, total: 5).pageTotal, 5)
    }

    T.test("window: when the engine only knows that more exist, the next page button works") {
        // No candidate beyond this page is counted: the extent state alone says more may come.
        let states: [CandidateExtentState] = [.hasMore, .indeterminate]
        for orientation: CandidateOrientation in [.vertical, .horizontal] {
            var style = CandidateStyle()
            style.orientation = orientation
            for state in states {
                for known in [0, 2] {
                    for (offset, current) in [(0, 1), (2, 2)] {
                        let what = "\(orientation) \(state) known \(known) page \(current)"
                        let window = calculateCandidateWindowLayout(
                            CandidateWindowInput(
                                page: CandidatePageInput(
                                    items: items("a", "b"), pageOffset: offset,
                                    extent: CandidateExtent(knownCount: known == 0 ? 0 : offset + known,
                                                            state: state, complete: false)),
                                pageCurrent: current, pageTotal: current),
                            style: style, theme: Theme(), measurer: measurer)
                        T.expect(window.showsPageButtons, what)
                        T.expectEqual(window.pageTotal, current + 1, what)
                        T.expect(window.canPage(.next), what)
                        T.expectEqual(window.canPage(.previous), current > 1, what)
                        let button = window.nextButtonRect
                        T.expectEqual(window.clickAction(at: CGPoint(x: button.midX, y: button.midY)),
                                      .nextPage, what)
                        T.expect(button.maxX <= window.size.width && button.maxY <= window.size.height,
                                 "inside the window: " + what)
                    }
                }
            }
        }
    }

    T.test("window: the screen width limits a very long candidate") {
        var style = CandidateStyle()
        style.orientation = .horizontal
        let page = CandidatePageInput(items: items(String(repeating: "w", count: 500)))
        let layout = calculateCandidateWindowLayout(
            CandidateWindowInput(page: page, screenWidth: 400), style: style, theme: Theme(), measurer: measurer)
        // 80% of 400 = 320, content 318 and the border make 320.
        T.expect(layout.size.width <= 320, "width \(layout.size.width)")
        T.expect(layout.rows[0].text.contains("\u{2026}"))
    }

    T.test("window: hover and click find candidates and page buttons") {
        let style = CandidateStyle()
        let page = CandidatePageInput(items: items("ab", "cd", "ef"), highlighted: 1)
        func layout(current: Int, total: Int) -> CandidateWindowLayout {
            calculateCandidateWindowLayout(CandidateWindowInput(page: page, pageCurrent: current, pageTotal: total),
                                           style: style, theme: Theme(), measurer: measurer)
        }
        let middle = layout(current: 2, total: 3)
        T.expectEqual(middle.highlighted, 1)
        T.expectEqual(middle.hit(at: CGPoint(x: 40, y: 20)), .candidate(0))
        T.expectEqual(middle.hit(at: CGPoint(x: 40, y: 50)), .candidate(1))
        T.expectEqual(middle.hit(at: CGPoint(x: 40, y: 80)), .candidate(2))
        T.expectEqual(middle.hit(at: CGPoint(x: 3, y: 3)), .none)
        T.expectEqual(middle.hit(at: CGPoint(x: 20, y: 100)), .previousPage)
        T.expectEqual(middle.hit(at: CGPoint(x: 38, y: 100)), .nextPage)
        T.expectEqual(middle.clickAction(at: CGPoint(x: 20, y: 100)), .previousPage)
        T.expectEqual(middle.clickAction(at: CGPoint(x: 38, y: 100)), .nextPage)
        T.expectEqual(middle.clickAction(at: CGPoint(x: 40, y: 50)), .candidate(1))
        T.expectEqual(middle.rect(for: .candidate(2)), middle.rows[2].highlightRect)

        // On the first page the previous button hovers but does not act; on the last, the next one.
        let first = layout(current: 1, total: 3)
        T.expectEqual(first.hit(at: CGPoint(x: 20, y: 100)), .previousPage)
        T.expectEqual(first.clickAction(at: CGPoint(x: 20, y: 100)), .none)
        let last = layout(current: 3, total: 3)
        T.expectEqual(last.clickAction(at: CGPoint(x: 38, y: 100)), .none)
        T.expectEqual(last.clickAction(at: CGPoint(x: 20, y: 100)), .previousPage)

        // The far edge of a highlight belongs to the next point, as for any half-open rectangle.
        let row = middle.rows[0].highlightRect
        T.expectEqual(middle.hit(at: CGPoint(x: row.maxX - 0.5, y: row.minY + 1)), .candidate(0))
        T.expectEqual(middle.hit(at: CGPoint(x: row.maxX, y: row.minY + 1)), .none)
    }

    T.test("window: with no candidates, the highlight is -1 and nothing can be clicked") {
        let layout = calculateCandidateWindowLayout(
            CandidateWindowInput(page: CandidatePageInput(items: [], highlighted: 3), preedit: .plain("x")),
            style: CandidateStyle(), theme: Theme(), measurer: measurer)
        T.expectEqual(layout.highlighted, -1)
        T.expectEqual(layout.clickAction(at: CGPoint(x: 30, y: 30)), .none)
        T.expect(layout.preedit != nil)
        T.expect(!layout.isEmpty)
    }
}
