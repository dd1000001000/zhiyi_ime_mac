// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Issue #103, the words of a sentence are edited in ordinary typing: what the marked text and the
// window show of it. The keys: Scenario/WordEditingTests.swift.

import Foundation

private func sentence(line: Bool = true, zhuyin: Bool = false, candidates: [String] = []) -> KeyOutput {
    var ime = ImeStatus()
    ime.zhuyin = zhuyin
    ime.traditional = zhuyin
    var out = Out.composing("明天的例会", cursor: 5, focus: (3, 5), candidates: candidates, ime: ime)
    out.sentence = true
    guard line else { return out }
    var view = CandidateMixedView()
    view.open = true
    view.text = "明天的例会"
    view.focus = .init(3, 5)
    out.mixed = view
    return out
}

@MainActor
func registerSentenceTests() {
    typealias T = TestKit

    T.test("sentence: the marked text is the sentence with its marked word, in every style") {
        for type in ["composition", "preview"] {
            for zhuyin in [false, true] {
                for candidates in [[], ["立会", "例会"]] {
                    let shown = MarkedTextBuilder.present(sentence(zhuyin: zhuyin, candidates: candidates), preeditType: type)
                    T.expectEqual(shown.marked.text, "明天的例会", type)
                    let focused = shown.marked.segments.filter { $0.style == .focused }.map(\.range)
                    T.expectEqual(focused, [NSRange(location: 3, length: 2)], type)
                    T.expectEqual(shown.window?.page.items.count, candidates.count, "the line has a window of its own")
                    T.expectEqual(shown.window?.mixed?.text, "明天的例会")
                    T.expectNil(shown.window?.preedit)
                }
            }
        }
        var plain = sentence(line: false, candidates: ["立会"])
        T.expectEqual(MarkedTextBuilder.present(plain, preeditType: "preview").marked.text, "明天的例会")
        plain.sentence = false
        T.expectEqual(MarkedTextBuilder.present(plain, preeditType: "preview").marked.text, "立会", "without: the candidate")
    }

    T.test("sentence: Zhuyin's window goes with its list, the line brings it") {
        var out = sentence(line: false, zhuyin: true)
        out.compositionOnly = true
        T.expectNil(MarkedTextBuilder.present(out, preeditType: "composition").window)
        out = sentence(zhuyin: true)
        out.compositionOnly = true
        T.expect(MarkedTextBuilder.present(out, preeditType: "composition").window?.mixed != nil)
        // The engine sends the sentence's candidates also while the list is shut.
        out = sentence(zhuyin: true, candidates: ["明天的例會", "明天"])
        out.compositionOnly = true
        out.page.pageTotal = 3
        let shut = MarkedTextBuilder.present(out, preeditType: "composition").window
        T.expect(shut?.mixed != nil && shut?.page.items.isEmpty == true && shut?.pageTotal == 1, "a shut list offers nothing")
        out.compositionOnly = false
        T.expectEqual(MarkedTextBuilder.present(out, preeditType: "composition").window?.page.items.count, 2)
    }

    T.test("sentence: why a plugin does not work goes to the window") {
        let r = Rig()
        r.activate()
        var out = sentence()
        out.mixed?.trouble = "⚠ 我的模型：连不上"
        r.answerKeyDowns([out])
        r.key(KC.w)
        T.expect(r.adapter.editsSentence)
        T.expectEqual(r.window.lastContent?.mixed?.trouble, "⚠ 我的模型：连不上")
        r.answerKeyDowns([Out.composing("w", candidates: ["我"])])
        r.key(KC.w)
        T.expect(!r.adapter.editsSentence)
    }

    T.test("correction window: a notice too long for the row stands above the keys") {
        let screen = CGSize(width: 1000, height: 500)
        let height = CorrectionLayout.rowHeight(wrappedNotice: 36, keys: true)
        T.expectEqual(height, 36 + CorrectionLayout.rowGap + CorrectionLayout.rowHeight)
        T.expectEqual(CorrectionLayout.rowHeight(wrappedNotice: 36, keys: false), 36)
        T.expectEqual(CorrectionLayout.rowHeight(wrappedNotice: 16, keys: false), CorrectionLayout.rowHeight)
        let text = CGSize(width: 100, height: 20)
        let one = CorrectionLayout(text: text, textSize: 18, rowWidth: 200, screen: screen)
        let two = CorrectionLayout(text: text, textSize: 18, rowWidth: 528, rowHeight: height, screen: screen)
        T.expectEqual(two.size, CGSize(width: 560, height: one.size.height + 36 + CorrectionLayout.rowGap))
        T.expectEqual(two.seen, 20)
        let long = CorrectionLayout(text: CGSize(width: 500, height: 2000), textSize: 18, rowWidth: 528, rowHeight: height, screen: screen)
        T.expect(long.size.height <= screen.height * CorrectionLayout.maxHeightShare + 1, "the text gives way")
    }
}
