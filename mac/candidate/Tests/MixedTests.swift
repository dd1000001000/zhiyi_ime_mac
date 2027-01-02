// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// 混输: the line above the candidates, its rows, marks, hint row and clicks, the window around it and
// what the window keeps while the line is open. With the FixedWidthMeasurer a Chinese character of the
// sentence is 19 wide, a letter 9.5 and a row 23 high; in the small font 16, 8 and 20.

import CoreGraphics
import Foundation

private typealias Span = CandidateMixedView.Span

private let sentence = "明天上午的例会改到三点，你先把 slides 发给我，我再看一下 budget 那一页"
private let sentenceGroups = ["明天", "上午的", "例会", "改到", "三点", "你先", "把", "slides", "发给我", "我再", "看一下", "budget", "那一页"]

private func span(_ part: String, in text: String) -> Span {
    let range = text.range(of: part)!
    return Span(text.utf16.distance(from: text.startIndex, to: range.lowerBound),
                text.utf16.distance(from: text.startIndex, to: range.upperBound))
}

private func converted(_ text: String) -> CandidateMixedView {
    var view = CandidateMixedView()
    view.open = true
    view.keys = "mingtian de lihui"
    view.text = text
    view.hint = .converted
    return view
}

private func layout(_ view: CandidateMixedView, maxWidth: CGFloat = 0, minWidth: CGFloat = 0, listBelow: Bool = false,
                    texts: CandidateMixedTexts = CandidateMixedTexts()) -> CandidateMixedLayout {
    var request = CandidateMixedRequest(view: view, font: FontSpec(name: "test", size: 19),
                                        smallFont: FontSpec(name: "test", size: 16))
    request.config.maxWidth = maxWidth
    request.texts = texts
    request.minWidth = minWidth
    request.listBelow = listBelow
    return calculateMixedLayout(request, measurer: FixedWidthMeasurer())
}

/// The texts of these kinds, row by row.
private func rows(_ layout: CandidateMixedLayout, _ paints: [CandidateMixedPaint]) -> [String] {
    var rows: [String] = []
    var top: CGFloat = -1
    for text in layout.texts where paints.contains(text.paint) {
        if text.rect.top != top { rows.append("") }
        top = text.rect.top
        rows[rows.count - 1] += text.text
    }
    return rows
}

private func sentenceRows(_ layout: CandidateMixedLayout) -> [String] { rows(layout, [.text, .pillText]) }
private func hints(_ layout: CandidateMixedLayout) -> String { rows(layout, [.hint]).joined() }

private func rects(_ shapes: [CandidateMixedShape], _ paint: CandidateMixedPaint) -> [CGRect] {
    shapes.filter { $0.paint == paint }.map(\.rect)
}

private func rect(_ layout: CandidateMixedLayout, _ text: String) -> CGRect {
    layout.texts.first { $0.text == text }?.rect ?? .zero
}

private func windowInput(_ view: CandidateMixedView?, words: [String] = [], highlighted: Int = 0) -> CandidateWindowInput {
    var input = CandidateWindowInput(page: CandidatePageInput(items: words.map { CandidateItem(text: $0) },
                                                              highlighted: words.isEmpty ? -1 : highlighted),
                                     screenWidth: 1280)
    input.mixed = view
    return input
}

private func window(_ input: CandidateWindowInput, _ orientation: CandidateOrientation = .horizontal) -> CandidateWindowLayout {
    var style = CandidateStyle()
    style.orientation = orientation
    return calculateCandidateWindowLayout(input, style: style, theme: Theme(), measurer: FixedWidthMeasurer())
}

@MainActor
func registerMixedTests() {
    typealias T = TestKit

    T.test("mixed: letters with the caret at the end and between two of them") {
        var view = CandidateMixedView()
        view.open = true
        view.text = "mingtian kaihui"
        view.caret = 15
        view.hint = .convert
        var l = layout(view)
        T.expectEqual(sentenceRows(l), ["mingtian kaihui"])
        T.expectEqual(hints(l), "TabConvert")
        T.expectEqual(rects(l.over, .keyBox).count, 1)
        T.expect(l.behind.isEmpty && rects(l.over, .divider).isEmpty && l.groups.isEmpty)
        // 15 letters: 142.5, the caret one point after them.
        T.expectEqual(rects(l.over, .caret), [CGRect(x: 12 + 143 + 1, y: 12, width: 2, height: 23)])
        let end = rect(l, "mingtian kaihui").right
        view.caret = 3
        l = layout(view)
        T.expectEqual(sentenceRows(l), ["mingtian kaihui"])
        T.expectEqual(rects(l.over, .caret).count, 1)
        T.expect(abs(rects(l.over, .caret)[0].midX - rect(l, "gtian kaihui").left) <= 1, "the caret between n and g")
        T.expect(abs(rect(l, "gtian kaihui").right - end) <= 1, "the caret does not move the letters after it")
        view.text = ""
        view.caret = 0
        l = layout(view)
        T.expectEqual(rects(l.over, .caret).count, 1, "an empty line has its caret")
        T.expectEqual(l.height, 23 + 5 + 6 + 24)
    }

    T.test("mixed: right after the conversion the caret is behind the sentence and no word is marked") {
        var view = converted("明天的例会")
        view.focus = CandidateMixedView.Span()
        view.caret = 5
        var l = layout(view)
        let end = rect(l, "明天的例会").right
        T.expectEqual(rects(l.over, .caret).map(\.left), [end + 1])
        T.expect(rects(l.behind, .pill).isEmpty)
        view.focus = span("例会", in: view.text)
        view.caret = nil
        l = layout(view)
        T.expect(rects(l.over, .caret).isEmpty && rects(l.behind, .pill).count == 1)
    }

    T.test("mixed: letters, divider, sentence, marks and hints from the top") {
        var view = converted("明天的例会改到三点")
        view.unsure = [span("例会", in: view.text)]
        view.fixed = [span("明天", in: view.text)]
        view.changed = [span("三点", in: view.text)]
        let l = layout(view)
        let keys = rect(l, "mingtian de lihui"), word = rect(l, "例会"), first = rect(l, "明天")
        let divider = rects(l.over, .divider)[0]
        T.expect(keys.bottom <= divider.top && divider.bottom <= word.top, "\(keys) \(divider) \(word)")
        T.expect(word.bottom + 2 <= rect(l, "Enter").top)
        T.expect(rects(l.over, .caret).isEmpty)
        let dots = rects(l.over, .unsure)
        T.expectEqual(dots.count, 10, "38 points")
        T.expect(dots.allSatisfy { $0.left >= word.left && $0.right <= word.right && $0.top == word.bottom && $0.size == CGSize(width: 2, height: 2) })
        T.expectEqual(rects(l.over, .fixed), [CGRect(left: first.left, top: first.bottom, right: first.right, bottom: first.bottom + 2)])
        T.expectEqual(rects(l.behind, .changed), [rect(l, "三点")])
        T.expectEqual(divider.right, l.width - 12)
    }

    T.test("mixed: the focused group is a pill without marks, its letters are tinted") {
        var view = converted("明天的例会")
        view.focus = span("例会", in: view.text)
        view.unsure = [view.focus]
        view.changed = [view.focus]
        view.focusedKeys = span("lihui", in: view.keys)
        let l = layout(view)
        let word = rect(l, "例会")
        T.expectEqual(rects(l.behind, .pill), [CGRect(left: word.left - 4, top: word.top, right: word.right + 4, bottom: word.bottom)])
        T.expectEqual(l.texts.first { $0.text == "例会" }?.paint, .pillText)
        T.expect(rects(l.over, .unsure).isEmpty && rects(l.behind, .changed).isEmpty)
        let keys = rect(l, "lihui")
        T.expectEqual(rects(l.behind, .keysFocus), [CGRect(left: keys.left - 3, top: keys.top, right: keys.right + 3, bottom: keys.bottom)])
    }

    T.test("mixed: long lines wrap between groups and the focus moves no word") {
        var view = converted(sentence)
        view.groups = sentenceGroups.map { span($0, in: sentence).begin }
        for width in stride(from: CGFloat(220), through: 500, by: 20) {
            view.focus = Span()
            let plain = layout(view, maxWidth: width)
            let lines = sentenceRows(plain)
            T.expect(lines.count > 1 && lines.joined() == sentence, "\(width): \(lines)")
            for line in lines { T.expect(sentenceGroups.contains { line.hasPrefix($0) }, "\(width): \(line)") }
            T.expect(plain.width <= width, "\(width): \(plain.width)")
            for group in sentenceGroups {
                view.focus = span(group, in: sentence)
                let l = layout(view, maxWidth: width)
                T.expectEqual(sentenceRows(l), lines, "\(width) \(group)")
                T.expect(rects(l.behind, .pill).allSatisfy { $0.right <= width - 12 }, "\(width) \(group)")
                T.expectEqual(l.height, plain.height)
            }
        }
    }

    T.test("mixed: breaks without groups, punctuation, long words, whole characters") {
        var view = converted("jintian xiawu women qu kan dianying ba")
        var lines = sentenceRows(layout(view, maxWidth: 150))
        T.expect(lines.count > 1 && lines.joined() == view.text && lines.dropLast().allSatisfy { $0.hasSuffix(" ") }, "\(lines)")
        for width in stride(from: CGFloat(70), to: 200, by: 7) {
            view.text = "去，去去，去去去，去去去去（去去）去去去去去，去"
            lines = sentenceRows(layout(view, maxWidth: width))
            T.expect(lines.joined() == view.text && !lines.contains { $0.hasPrefix("，") || $0.hasPrefix("）") || $0.hasSuffix("（") },
                     "\(width): \(lines)")
            view.text = "👨‍👩‍👧𠮷👍🏽🇨🇳é👨‍👩‍👧𠮷👍🏽🇨🇳é"
            lines = sentenceRows(layout(view, maxWidth: width))
            T.expect(lines.joined() == view.text && lines.map(\.count).reduce(0, +) == view.text.count, "\(width): \(lines)")
            view.text = String(repeating: "abcdefghij", count: 5)
            T.expectEqual(sentenceRows(layout(view, maxWidth: width)).joined(), view.text)
        }
    }

    T.test("mixed: positions outside the text or inside a character do no harm") {
        var view = converted("好👍\n的")
        view.unsure = [Span(2, 3), Span(9, 12), Span(-5, 1), Span(3, 1)]
        view.focus = Span(4, 99)
        view.caret = 2
        view.keysCaret = -1
        view.groups = [0, 2, 50]
        let l = layout(view)
        T.expectEqual(sentenceRows(l), ["好👍 的"], "a line break is a space")
        T.expectEqual(rects(l.over, .caret).count, 2)
        T.expectEqual(l.texts.filter { $0.paint == .pillText }.map(\.text), ["的"])
        T.expect(l.texts.contains { $0.text == "👍" }, "\(l.texts.map(\.text))")
    }

    T.test("mixed: a mark goes on in the next row") {
        var view = converted(sentence)
        let lines = sentenceRows(layout(view, maxWidth: 220))
        view.unsure = [Span(0, sentence.utf16.count)]
        var l = layout(view, maxWidth: 220)
        T.expectEqual(sentenceRows(l), lines)
        T.expectEqual(Set(rects(l.over, .unsure).map(\.top)).count, lines.count)
        view.unsure = []
        view.focus = Span(0, sentence.utf16.count)
        l = layout(view, maxWidth: 220)
        T.expectEqual(rects(l.behind, .pill).count, lines.count)
    }

    T.test("mixed: the hint row") {
        var view = converted("明天的例会")
        T.expectEqual(hints(layout(view)), "EnterInsert← → ↓Change word↑Fix letters")
        T.expectEqual(hints(layout(view, minWidth: 700)), "EnterInsert← → ↓Change word↑Fix lettersEscBack to letters")
        view.notice = .loading
        T.expectEqual(hints(layout(view)), "Waiting for the advanced modelEnterInsert← → ↓Change word")
        view.notice = .notUsed
        T.expectEqual(hints(layout(view, minWidth: 900)), "Advanced model not used this timeEnterInsert← → ↓Change word↑Fix letters")
        view.notice = .starting
        T.expectEqual(hints(layout(view, minWidth: 900)), "The plugin is still startingEnterInsert← → ↓Change word↑Fix letters")
        view.notice = .none
        view.hint = .correcting
        T.expectEqual(hints(layout(view)), "TabDoneEscCancel")
        view.hint = .none
        T.expectEqual(hints(layout(view)), "")
        view.hint = .converted
        let narrow = layout(view, maxWidth: 200)
        T.expect(narrow.width <= 200 && narrow.texts.allSatisfy { $0.rect.right <= 200 }, hints(narrow))
    }

    T.test("mixed: why the user's own model does not work stands where a notice would") {
        let trouble = "⚠ 我的模型：连不上"
        var view = converted("明天的例会")
        view.trouble = trouble
        T.expectEqual(hints(layout(view, minWidth: 900)), trouble + "EnterInsert← → ↓Change word↑Fix letters", "with no notice")
        view.notice = .notUsed
        T.expect(hints(layout(view)).hasPrefix(trouble), "in its place")
        view.notice = .loading
        T.expect(hints(layout(view)).hasPrefix("Waiting for the advanced modelEnter"), "loading comes first")
        view.notice = .starting
        T.expectEqual(hints(layout(view, minWidth: 900)), "The plugin is still startingEnterInsert← → ↓Change word↑Fix letters",
                      "the trouble is of the run before")
        view.notice = .none
        view.hint = .convert
        T.expectEqual(hints(layout(view)), trouble + "TabConvert")
        // 64 bytes at most come from the engine: whole in any usual window, its middle gone in a narrow one.
        view.trouble = "⚠ " + String(repeating: "长", count: 20)
        T.expect(hints(layout(view, maxWidth: 958)).hasPrefix(view.trouble))
        let narrow = layout(view, maxWidth: 200)
        T.expect(hints(narrow).hasPrefix("⚠ 长") && hints(narrow).contains("…"), hints(narrow))
        T.expect(narrow.width <= 200 && narrow.texts.allSatisfy { $0.rect.right <= 200 })
        view.hint = .none
        T.expectEqual(hints(layout(view)), "", "no row without hints")
    }

    T.test("mixed: a line of text alone, without letters, hints or words") {
        for orientation in [CandidateOrientation.horizontal, .vertical] {
            var view = CandidateMixedView()
            view.open = true
            view.text = "明天的例會"
            view.focus = span("例會", in: view.text)
            let alone = window(windowInput(view), orientation)
            let mixed = alone.mixed!
            T.expectEqual(mixed.texts.map(\.text), ["明天的", "例會"])
            T.expectEqual(rects(mixed.behind, .pill).count, 1)
            T.expect(rects(mixed.over, .divider).isEmpty && !alone.isEmpty && alone.rows.isEmpty)
            T.expect(alone.size.height > 23 && alone.size.width >= mixed.width, "\(alone.size)")
            let listed = window(windowInput(view, words: ["例會", "立會"]), orientation)
            T.expectEqual(rects(listed.mixed!.over, .divider).count, 1, "above the words")
            T.expectEqual(listed.rows.count, 2)
        }
    }

    T.test("comments: why a plugin does not work is drawn whole after its candidate") {
        let comment = "⚠ 我的翻译插件：连不上服务器 · good"
        for orientation in [CandidateOrientation.horizontal, .vertical] {
            var input = windowInput(nil, words: ["好", "号", "浩"])
            input.page.items[0].comment = comment
            let l = window(input, orientation)
            let row = l.rows[0]
            T.expectEqual(row.comment, " (" + comment + ")")
            let needed = CGFloat(row.comment.count) * 8
            T.expect(row.commentRect.width >= needed && row.commentRect.right <= l.size.width, "\(row.commentRect) \(l.size)")
            T.expectEqual(l.rows.count, 3)
            T.expect(l.size.width <= 960, "\(l.size)")
        }
    }

    T.test("mixed: the caret in the letters, in every row of them") {
        var view = converted(sentence)
        view.keys = "mingtian shangwu de lihui gaidao san dian, ni xian ba slides fa gei wo"
        view.hint = .correcting
        for caret in 0...view.keys.utf16.count {
            view.keysCaret = caret
            view.focusedKeys = Span(caret / 9 * 9, min(caret / 9 * 9 + 9, view.keys.utf16.count))
            let l = layout(view, maxWidth: 220)
            T.expectEqual(rows(l, [.keys]).joined(), view.keys)
            let carets = rects(l.over, .caret)
            T.expect(carets.count == 1 && carets[0].left >= 11 && carets[0].right <= 210
                         && carets[0].bottom <= rects(l.over, .divider)[0].top, "\(caret): \(carets)")
        }
        view.focusedKeys = span("lihui", in: view.keys)
        for caret in [view.focusedKeys.begin, view.focusedKeys.end] {
            view.keysCaret = caret
            let l = layout(view)
            let pill = rects(l.behind, .keysFocus)[0], bar = rects(l.over, .caret)[0]
            T.expect(pill.left < bar.left && bar.right <= pill.right, "at the ends of the pill: \(bar) \(pill)")
        }
        view.keys = ""
        view.keysCaret = 0
        view.focusedKeys = Span()
        T.expectEqual(rects(layout(view).over, .caret).count, 1, "every letter deleted")
    }

    T.test("mixed: the words of the hint row by their keys") {
        let texts = CandidateMixedTexts { ["mixed.hint_convert": "转换", "mixed.notice_loading": "高级模型加载中",
                                           "mixed.notice_starting": "插件还在启动", "mixed.hint_done": ""][$0] }
        T.expectEqual(texts.convert, "转换")
        T.expectEqual(texts.loading, "高级模型加载中")
        T.expectEqual(texts.starting, "插件还在启动")
        T.expectEqual(texts.done, "Done", "an empty text is none")
        for language in ["zh-CN", "zh-TW", "en-US"] {
            let url = URL(fileURLWithPath: T.repositoryRoot).appendingPathComponent("data/ui.\(language).json")
            guard let data = try? Data(contentsOf: url), let table = JSONValue.parse(data) else {
                T.expect(false, "data/ui.\(language).json"); continue
            }
            var missing: [String] = []
            _ = CandidateMixedTexts { key in
                let text = table[key]?.stringValue
                if text == nil { missing.append(key) }
                return text
            }
            T.expect(missing.isEmpty, "\(language): \(missing)")
        }
    }

    T.test("mixed: the window with the line alone, and with words under it") {
        for orientation in [CandidateOrientation.horizontal, .vertical] {
            var view = converted("明天的例会")
            var input = windowInput(view)
            input.preedit = PreeditInput(text: "mingtian", cursor: 8)
            let alone = window(input, orientation)
            T.expect(alone.rows.isEmpty && alone.preedit == nil && !alone.isEmpty, "the preedit is not drawn too")
            T.expectEqual(alone.size.height, alone.mixed!.height + 24 + 2)
            T.expectEqual(alone.size.width, alone.mixed!.width + 2)

            view.hint = .none
            view.focus = span("例会", in: view.text)
            let plain = window(windowInput(nil, words: ["例会", "立会", "理会"]), orientation)
            let listed = window(windowInput(view, words: ["例会", "立会", "理会"]), orientation)
            let shift = listed.mixed!.height
            T.expectEqual(listed.rows.map(\.textRect), plain.rows.map { $0.textRect.offsetBy(dx: 0, dy: shift) })
            T.expectEqual(listed.size.height, plain.size.height + shift)
            let dividers = rects(listed.mixed!.over, .divider)
            T.expect(dividers.count == 2 && dividers.allSatisfy { $0.right == listed.size.width - 2 - 12 }, "\(dividers)")
            T.expect(dividers[1].top >= listed.mixed!.texts.last!.rect.bottom && dividers[1].bottom <= listed.rows[0].highlightRect.top,
                     "\(dividers[1]) \(listed.rows[0].highlightRect)")
        }
        var closed = converted("明天")
        closed.open = false
        T.expect(window(windowInput(closed, words: ["明天"])).mixed == nil, "a view that is not open")
    }

    T.test("mixed: clicks on groups, on words and beside them") {
        var view = converted(sentence)
        view.groups = sentenceGroups.map { span($0, in: sentence).begin }
        view.focus = span("例会", in: sentence)
        view.hint = .none
        var input = windowInput(view, words: ["例会", "立会", "理会"])
        input.screenWidth = 420
        for orientation in [CandidateOrientation.horizontal, .vertical] {
            let l = window(input, orientation)
            let mixed = l.mixed!
            T.expect(Set(mixed.groups.map(\.group)) == Set(sentenceGroups.indices), "\(mixed.groups)")
            for part in mixed.groups {
                let point = CGPoint(x: part.rect.midX, y: part.rect.midY)
                T.expectEqual(l.clickAction(at: point), .mixedGroup(part.group))
                T.expectEqual(l.hit(at: point), .mixedGroup(part.group))
            }
            for (i, a) in mixed.groups.enumerated() {
                for b in mixed.groups.dropFirst(i + 1) {
                    T.expect(a.rect.intersection(b.rect).width <= 0 || a.rect.intersection(b.rect).height <= 0, "\(a) \(b)")
                }
            }
            T.expectEqual(mixed.groups.first { $0.group == 2 }?.rect, rects(mixed.behind, .pill)[0], "the pill is its group's")
            for row in l.rows {
                T.expectEqual(l.clickAction(at: CGPoint(x: row.textRect.midX, y: row.textRect.midY)), .candidate(row.index))
            }
            T.expectEqual(l.clickAction(at: CGPoint(x: 14, y: 14)), .none, "the letters")
            T.expectEqual(l.rect(for: .mixedGroup(1)), .zero, "no hover")
        }
        view.hint = .converted
        let alone = window(windowInput(view))
        let part = alone.mixed!.groups[3].rect
        T.expectEqual(alone.clickAction(at: CGPoint(x: part.midX, y: part.midY)), .mixedGroup(3), "without words")
    }

    T.test("mixed: the expanded panel under a wider line keeps its button and bar at the right") {
        var view = converted(sentence + sentence)
        view.hint = .none
        var panel = ExpandedPanelInput()
        panel.allowed = true
        panel.open = true
        panel.columns = 3
        panel.row0Count = 3
        panel.gridOffset = 3
        panel.highlighted = 0
        panel.cells = (0..<40).map { CandidateItem(text: "词\($0)") }
        panel.places = (0..<40).map { ExpandedCellPlace(row: $0 / 3, column: $0 % 3) }
        panel.knownRows = 14
        var input = windowInput(view, words: ["词0", "词1", "词2"])
        input.expanded = panel
        let l = window(input)
        input.mixed = nil
        let plain = window(input)
        let wider = l.size.width - plain.size.width
        T.expect(l.expandedOpen && wider > 0 && l.scrollbarTrackRect.width > 0, "\(wider)")
        let shift = l.mixed!.height
        T.expectEqual(l.expandButtonRect, plain.expandButtonRect.offsetBy(dx: wider, dy: shift))
        T.expectEqual(l.scrollbarTrackRect, plain.scrollbarTrackRect.offsetBy(dx: wider, dy: shift))
        T.expectEqual(l.scrollbarThumbRect, plain.scrollbarThumbRect.offsetBy(dx: wider, dy: shift))
        T.expectEqual(l.panelWidth, plain.panelWidth, "the panel itself is as wide")
    }

    T.test("mixed: the window gets no narrower until the line ends") {
        var memory = CandidateWindowMemory()
        let style = CandidateStyle()
        func frame(_ view: CandidateMixedView?, screen: CGFloat = 1280) -> CGFloat {
            var input = windowInput(view)
            input.screenWidth = screen
            memory.prepare(&input, style: style)
            let l = window(input)
            _ = memory.record(l) { $0.gridRows }
            return l.size.width
        }
        let long = frame(converted(sentence)), short = converted("明天")
        T.expectEqual(frame(short), long)
        T.expect(frame(short, screen: 500) <= 500, "a narrower screen")
        _ = frame(converted(sentence))
        _ = frame(nil)
        let fresh = frame(short)
        T.expect(fresh < long, "a new line")
        _ = frame(converted(sentence))
        memory.hidden()
        T.expectEqual(frame(short), fresh, "hidden")
    }

    T.test("mixed: changed words are marked once") {
        var marks = CandidateMixedMarks()
        var view = converted("明天的例会")
        T.expect(!marks.show(view).restart)
        view.changed = [Span(0, 2)]
        var shown = marks.show(view)
        T.expect(shown.restart && shown.view?.changed == view.changed)
        shown = marks.show(view)
        T.expect(!shown.restart && shown.view?.changed == view.changed, "the time goes on")
        marks.expire()
        shown = marks.show(view)
        T.expect(!shown.restart && shown.view?.changed == [], "the same marks do not come back")
        view.changed = [Span(3, 5)]
        T.expect(marks.show(view).restart && marks.show(view).view?.changed == view.changed)
        T.expect(marks.show(nil).restart, "the line ended")
        T.expect(marks.show(view).restart, "the same marks in a new line")

        T.expectEqual(CandidateStyle(config: JSONValue.parse("{}")!).mixedChangedMilliseconds, 1200)
        for (value, wanted) in [(300, 300), (-1, 0), (99_999, 10_000)] {
            let json = "{\"playground\":{\"uni\":{\"mixed\":{\"changed_ms\":\(value)}}}}"
            T.expectEqual(CandidateStyle(config: JSONValue.parse(json)!).mixedChangedMilliseconds, wanted)
        }
    }

    T.test("mixed: colours") {
        let url = URL(fileURLWithPath: T.repositoryRoot).appendingPathComponent("data/themes.json")
        let catalog = ThemeCatalog(json: try! Data(contentsOf: url))!
        let palette = HighContrastPalette(window: RGBColor(red: 0, green: 0, blue: 0), windowText: RGBColor(red: 255, green: 255, blue: 255),
                                          highlight: RGBColor(red: 0, green: 255, blue: 255), highlightText: RGBColor(red: 0, green: 0, blue: 0))
        for name in catalog.order {
            var style = CandidateStyle()
            style.themeName = name
            let theme = Theme(style: style, catalog: catalog)
            T.expect(ColorMath.contrastRatio(theme.mixedColor(.unsure).bgr, theme.background.bgr) >= 2.5,
                     "\(name): \(ColorMath.contrastRatio(theme.mixedColor(.unsure).bgr, theme.background.bgr))")
            T.expectEqual(theme.mixedColor(.keysFocus), theme.hilitedBack.withAlpha(56))
            T.expectEqual(theme.mixedColor(.pillText), theme.hilitedText)
            let glass = theme.forGlass()
            if !glass.builtIn { T.expectEqual(glass.mixedColor(.changed), glass.hoverBack, "a veil weaker than the pill") }
            let plain = theme.forRendering(highContrast: palette)
            T.expectEqual(plain.mixedColor(.unsure), palette.windowText)
            T.expectEqual(plain.mixedColor(.divider), palette.windowText)
        }
        T.expectEqual(Theme.azureFallback(style: CandidateStyle()).unsure, Theme.unsureOnDark)
        var skin = SkinLook(json: JSONValue.parse("{\"id\":\"a\",\"folder\":\"/\",\"base\":\"moon_light\",\"colors\":{\"hover_background\":\"#11223344\"}}")!)
        let hover = RGBColor(red: 0x11, green: 0x22, blue: 0x33, alpha: 0x44)
        T.expectEqual(skin.map { Theme().applying($0, backgroundPicture: false).mixedColor(.changed) }, hover)
        T.expectEqual(skin.map { Theme().applying($0, backgroundPicture: false).forRendering(highContrast: palette).mixedColor(.changed) },
                      palette.highlight.withAlpha(56))
        skin = SkinLook(json: JSONValue.parse("{\"id\":\"a\",\"folder\":\"/\",\"base\":\"moon_light\",\"colors\":{}}")!)
        T.expectEqual(skin.map { Theme().applying($0, backgroundPicture: false).mixedColor(.changed) }, Theme().hilitedBack.withAlpha(56))
    }
}
