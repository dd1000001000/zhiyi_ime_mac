// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the window of 改错 shows, its bottom row and its sizes (server/src/correction_painter.cc).
// Pure: the App layer measures the text and draws.

import CoreGraphics
import Foundation

/// One piece of the shown text.
struct CorrectionRun: Equatable, Sendable {
    enum Kind: Int, Equatable, Sendable {
        case plain = 0
        /// Not looked at yet.
        case grey = 1
        /// The number of a change that is on, and of one that is off.
        case number = 2
        case numberOff = 3
        case removed = 4
        case added = 5
    }

    /// UTF-16 units of the shown text.
    var range: NSRange
    var kind: Kind
    /// The change a click switches; -1: none.
    var change: Int
}

struct CorrectionLabels: Equatable, Sendable {
    var apply = ""
    var cancel = ""
    var copy = ""
    var skipOne = ""
    var skipThis = ""
    var restoreThis = ""
    var select = ""
    var space = ""
}

struct CorrectionContent: Equatable, Sendable {
    /// The text with every change as number, old and new text. "": only the notice, in a small box
    /// that closes after `messageSeconds`.
    var shownText = ""
    var runs: [CorrectionRun] = []
    /// For each change whether it is on.
    var changesOn: [Bool] = []
    /// The change the arrow keys are at; -1: none.
    var current = -1
    var revealCurrent = false
    /// The model still works or loads.
    var working = false
    var notice = ""
    var canApply = false
    var canCopy = false
    var correctedText = ""
    var messageSeconds: TimeInterval = 3
    var labels = CorrectionLabels()

    /// A change in words, for a screen reader: the old and the new text.
    func spoken(change: Int) -> String {
        let text = shownText as NSString
        func words(_ kind: CorrectionRun.Kind) -> String {
            runs.filter { $0.change == change && $0.kind == kind && NSMaxRange($0.range) <= text.length }
                .map { text.substring(with: $0.range) }.joined()
        }
        return "\(change + 1): \(words(.removed)) → \(words(.added))"
    }

    /// What a screen reader is told of this content: the change just switched (`before`: which were
    /// on), else the present one, the notice, or all changes.
    func announcement(before: [Bool]) -> String {
        func words(_ change: Int) -> String {
            let isOff = changesOn.indices.contains(change) && !changesOn[change]
            return spoken(change: change) + (isOff ? ", \(labels.skipThis)" : "")
        }
        let switched = before.count == changesOn.count
            ? changesOn.indices.filter { before[$0] != changesOn[$0] } : []
        if switched.count == 1 { return words(switched[0]) }
        if current >= 0 { return words(current) }
        return notice.isEmpty ? changesOn.indices.map(words).joined(separator: ", ") : notice
    }
}

/// The window, as the App layer makes it. It never takes the focus. The closures are its clicks.
@MainActor
protocol CorrectionWindow: AnyObject {
    var isVisible: Bool { get }
    var onToggle: ((Int) -> Void)? { get set }
    var onApply: (() -> Void)? { get set }
    var onClose: (() -> Void)? { get set }
    /// Another text: `show` follows. `textRect` in screen coordinates (y up), zeros: unknown.
    func open(at textRect: CGRect, windowLevel: Int)
    func show(_ content: CorrectionContent)
    func hide()
}

/// The bottom row: the notice, then the keys with their words.
struct CorrectionRowPart: Equatable, Sendable {
    enum Target: Equatable, Sendable { case none, apply, copy, cancel }

    var key = ""
    var label = ""
    var target = Target.none

    static func row(of view: CorrectionContent) -> [CorrectionRowPart] {
        var row: [CorrectionRowPart] = []
        if !view.notice.isEmpty { row.append(CorrectionRowPart(label: view.notice)) }
        guard !view.shownText.isEmpty else { return row }
        let labels = view.labels
        if view.canApply { row.append(CorrectionRowPart(key: "Enter", label: labels.apply, target: .apply)) }
        if view.canCopy { row.append(CorrectionRowPart(key: labels.copy, target: .copy)) }
        let count = view.changesOn.count
        if !view.working, !view.canCopy, count > 0 {
            let present = view.changesOn.indices.contains(view.current) ? view.current : 0
            let thisOne = view.changesOn[present] ? labels.skipThis : labels.restoreThis
            if count == 1 {
                row.append(CorrectionRowPart(key: "1", label: thisOne))
            } else if count <= 9 {
                row.append(CorrectionRowPart(key: "1–\(count)", label: labels.skipOne))
            } else {
                row.append(CorrectionRowPart(key: "← →", label: labels.select))
                row.append(CorrectionRowPart(key: labels.space,
                                             label: view.current >= 0 ? thisOne : labels.skipThis))
            }
        }
        row.append(CorrectionRowPart(key: "Esc", label: labels.cancel, target: .cancel))
        return row
    }
}

/// Sizes in points, and what follows from the measured text.
struct CorrectionLayout: Equatable, Sendable {
    static let padding = CGSize(width: 16, height: 12)
    static let radius: CGFloat = 10
    static let maxWidth: CGFloat = 560
    /// Of the usable height of the screen.
    static let maxHeightShare: CGFloat = 0.6
    static let rowFontSize: CGFloat = 13
    static let rowHeight: CGFloat = 26
    static let rowGap: CGFloat = 8
    static let keyPadding: CGFloat = 6
    static let labelGap: CGFloat = 5
    static let buttonGap: CGFloat = 14
    /// Between the window and the text it is about.
    static let textGap: CGFloat = 6
    static let wheelStep: CGFloat = 48

    static func textSize(fontPoints: Int) -> CGFloat { min(40, max(12, CGFloat(fontPoints) * 96 / 72)) }

    /// The widest a line of text may be on a screen `width` wide.
    static func textWidth(screenWidth width: CGFloat) -> CGFloat {
        max(1, min(maxWidth, width) - 2 * padding.width)
    }

    var size: CGSize
    /// How much of the text's height is seen.
    var seen: CGFloat
    var textHeight: CGFloat

    /// The height of the bottom row when its notice is too long for one line and wraps to
    /// `noticeHeight`: it then stands above the keys, if there are any.
    static func rowHeight(wrappedNotice noticeHeight: CGFloat, keys: Bool) -> CGFloat {
        keys ? noticeHeight + rowGap + rowHeight : max(rowHeight, noticeHeight)
    }

    /// `text`: the size of the laid out text, nil for a notice alone.
    init(text: CGSize?, textSize: CGFloat, rowWidth: CGFloat, rowHeight: CGFloat = Self.rowHeight, screen: CGSize) {
        let most = min(Self.maxWidth, screen.width)
        let around = 2 * Self.padding.height + rowHeight + (text == nil ? 0 : Self.rowGap)
        textHeight = text?.height ?? 0
        seen = min(textHeight, max(screen.height * Self.maxHeightShare - around, textSize * 2))
        size = CGSize(width: min(most, (max(text?.width ?? 0, rowWidth) + 2 * Self.padding.width).rounded(.up)),
                      height: (around + seen).rounded(.up))
    }

    /// The scroll position nearest to `scroll` that is allowed and, with `reveal` (the present
    /// change, top and bottom in the text), shows the change.
    func scroll(_ scroll: CGFloat, reveal: ClosedRange<CGFloat>? = nil) -> CGFloat {
        var result = scroll
        if let reveal { result = min(max(result, reveal.upperBound - seen), reveal.lowerBound) }
        return min(max(result, 0), max(0, textHeight - seen))
    }

    /// The bar that shows how much is seen: its top from the top of the text, and its length.
    func scrollBar(at scroll: CGFloat) -> (top: CGFloat, length: CGFloat)? {
        guard textHeight > seen else { return nil }
        let length = max(16, seen * seen / textHeight)
        return ((seen - length) * scroll / (textHeight - seen), length)
    }
}
