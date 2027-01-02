// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A fake text field behind the TextClient protocol. It models what the adapter can see of an
// application: the text (UTF-16 units), the selection, the marked range, the way marked text
// replaces and is replaced, and the ways applications differ: where they report the caret while
// there is marked text (inside it or at its end), and whether they report ranges or text at all.
// It also has the actions of the application's user (a click elsewhere, an application that drops
// the marked text) which the adapter has to notice by itself.

import CoreGraphics
import Foundation

@MainActor
final class FakeTextClient: TextClient {
    /// Where the application puts the selection after setMarkedText.
    enum CaretReport {
        /// At the selectionRange the input method gave (marked location + cursor): Cocoa text views.
        case insideMarked
        /// At the end of the marked text.
        case endOfMarked
    }

    let log: CallLog
    let name: String

    // The field.
    private(set) var units: [UInt16] = []
    private(set) var selection = NSRange(location: 0, length: 0)
    /// nil: no marked text.
    private(set) var marked: NSRange?

    // What this application is like.
    var caretReport = CaretReport.insideMarked
    /// false: markedRange() answers "I do not tell" (NSNotFound for both).
    var reportsMarkedRange = true
    /// false: selectedRange() answers "I do not tell".
    var reportsSelection = true
    /// Not nil: selectedRange() always answers this (an application that pins the selection).
    var pinnedSelection: NSRange?
    /// true: while there is marked text markedRange() answers {NSNotFound, 0} ("none"), as an
    /// application does that cannot tell its marked range.
    var marksAreInvisible = false
    /// Not nil: markedRange() answers this: an application that is late with what was marked last.
    var lateMarkedRange: NSRange?
    /// How often the ranges were asked for (what one look of the adapter's watch costs).
    private(set) var markedRangeRequests = 0
    private(set) var selectedRangeRequests = 0
    /// false: text(in:) answers nil.
    var textReadable = true
    /// Not nil: text(in:) answers what this returns for the range (and the text really there, or
    /// nil), whatever the field holds: a client that gives back something else than what is
    /// marked (normalised, delayed, wrong).
    var textAnswer: ((NSRange, String?) -> String?)?
    /// Not nil: text(in:) knows only so many units on either side of the selection and answers with
    /// those of them that are in the range (Chromium).
    var knownAround: Int?
    /// true: after an insertion with a replacement range the queries give the text and the selection
    /// from before it, until this is false again (Chromium, for a moment).
    var isLate = false { didSet { if !isLate { old = nil } } }
    private var old: (units: [UInt16], selection: NSRange)?
    /// true: insertText ignores the replacement range.
    var ignoresRanges = false
    /// Not nil: called at the end of every insertText, once the field holds the text: an
    /// application that reacts to the new text by calling the input method (the system's
    /// commitComposition, a key) from inside the call.
    var onInsertText: ((String) -> Void)?
    /// Not nil: called at the end of every setMarkedText, once the field holds the marked text.
    var onSetMarkedText: ((MarkedText) -> Void)?
    /// Not nil: called once, when the application is asked for the named thing and has its answer
    /// ready: a key that InputMethodKit hands over while the input method waits for that answer.
    var whileAsked: (question: Question, run: () -> Void)?
    enum Question { case markedRange, selectedRange, text, lineRect }
    private func asked(_ question: Question) {
        guard let pending = whileAsked, pending.question == question else { return }
        whileAsked = nil
        pending.run()
    }
    var bundleIdentifier: String? = "com.apple.TextEdit"
    var clientIdentifier: String? = "client-1"
    var windowLevel = 5
    var isSecureInputActive = false
    /// false: documentLength answers nil ("I do not tell").
    var reportsLength = true
    /// documentLength answers this whatever the text is (a web page: 0).
    var pinnedLength: Int?
    /// false: moveCaret leaves the selection where it is (an application that ignores the
    /// replacement range of an empty insertion).
    var caretMovable = true
    /// Every moveCaret target, in order.
    private(set) var caretMoves: [Int] = []
    /// The rectangle of the line at an index. nil answers "none".
    var lineRectProvider: (Int) -> CGRect? = { FakeTextClient.defaultRect(index: $0) }

    // What the adapter did, per client (the shared log has the same calls in order).
    private(set) var insertedTexts: [String] = []
    private(set) var markedHistory: [MarkedText] = []
    private(set) var clearCount = 0
    private(set) var lineRectRequests: [Int] = []
    private(set) var textRequests: [NSRange] = []
    /// Reads of the marked range (the adapter checks that the application kept the marked text).
    private(set) var markedTextReads: [NSRange] = []
    /// Every call of text(in:), the marked range's included: what a terminal and secure input
    /// must keep at zero.
    var totalTextReads: Int { textRequests.count + markedTextReads.count }
    private(set) var insertReplacementRanges: [NSRange] = []
    private(set) var markReplacementRanges: [NSRange] = []

    init(log: CallLog, name: String = "client", text: String = "") {
        self.log = log
        self.name = name
        self.units = Array(text.utf16)
        self.selection = NSRange(location: units.count, length: 0)
    }

    /// The rectangle every fake client answers by default: a caret one point wide, 18 high, at an x
    /// that tells the index, so that a test can see which index the adapter asked for.
    static func defaultRect(index: Int) -> CGRect {
        CGRect(x: 100 + CGFloat(index) * 8, y: 300, width: 1, height: 18)
    }

    // MARK: Observing the field

    var string: String { String(decoding: units, as: UTF16.self) }

    var markedString: String? {
        guard let marked = marked else { return nil }
        return String(decoding: units[marked.location..<(marked.location + marked.length)],
                      as: UTF16.self)
    }

    /// The text without the marked part: what is committed.
    var stableString: String {
        guard let marked = marked else { return string }
        var rest = units
        rest.removeSubrange(marked.location..<(marked.location + marked.length))
        return String(decoding: rest, as: UTF16.self)
    }

    var hasMarkedText: Bool { marked != nil }

    // MARK: Setting the field up and acting as the user

    /// Replaces the whole field (no marked text) and puts the caret at `caret` (default: the end).
    func setText(_ text: String, caret: Int? = nil) {
        units = Array(text.utf16)
        marked = nil
        selection = NSRange(location: caret ?? units.count, length: 0)
    }

    /// The user clicks elsewhere or moves the caret: the selection changes, the marked text (if any)
    /// stays as it is, which is what an application that does not end the composition does.
    func userSelects(_ range: NSRange) { selection = range }

    /// The application drops the marked text and its content (the composition was cancelled by the
    /// application).
    func applicationRemovesMarkedText() {
        guard let marked = marked else { return }
        units.removeSubrange(marked.location..<(marked.location + marked.length))
        selection = NSRange(location: marked.location, length: 0)
        self.marked = nil
    }

    /// The application keeps the text of the composition as ordinary text and ends the marking
    /// (what many applications do on a click).
    func applicationUnmarksKeepingText() {
        guard let marked = marked else { return }
        selection = NSRange(location: marked.location + marked.length, length: 0)
        self.marked = nil
    }

    /// The application changes the extent of the marked range (the text was edited in place).
    func applicationResizesMarked(to length: Int) {
        guard let marked = marked else { return }
        let old = marked.length
        if length > old {
            units.insert(contentsOf: [UInt16](repeating: 0x78, count: length - old),
                         at: marked.location + old)
        } else if length < old {
            units.removeSubrange((marked.location + length)..<(marked.location + old))
        }
        self.marked = NSRange(location: marked.location, length: length)
    }

    /// The application replaces the text of the marked range by `text` and keeps it marked (an
    /// autofill, an undo, a script). The selection stays where it was.
    func applicationReplacesMarkedContent(with text: String) {
        guard let marked = marked else { return }
        let new = Array(text.utf16)
        units.replaceSubrange(marked.location..<(marked.location + marked.length), with: new)
        self.marked = NSRange(location: marked.location, length: new.count)
    }

    /// The user types a character with no input method (the field has no marked text).
    func userTypes(_ text: String) {
        let new = Array(text.utf16)
        units.replaceSubrange(selection.location..<(selection.location + selection.length), with: new)
        selection = NSRange(location: selection.location + new.count, length: 0)
    }

    // MARK: TextClient

    func selectedRange() -> NSRange {
        let answer = selectedRangeNow()
        asked(.selectedRange)
        return answer
    }

    private func selectedRangeNow() -> NSRange {
        selectedRangeRequests += 1
        if let pinnedSelection { return pinnedSelection }
        return reportsSelection ? old?.selection ?? selection : textRangeNotFound
    }

    func markedRange() -> NSRange {
        let answer = markedRangeNow()
        asked(.markedRange)
        return answer
    }

    private func markedRangeNow() -> NSRange {
        markedRangeRequests += 1
        if let lateMarkedRange { return lateMarkedRange }
        guard reportsMarkedRange else { return textRangeNotFound }
        if marksAreInvisible { return NSRange(location: NSNotFound, length: 0) }
        return marked ?? NSRange(location: NSNotFound, length: 0)
    }

    func text(in range: NSRange) -> String? {
        let answer = textNow(in: range)
        asked(.text)
        return answer
    }

    private func textNow(in range: NSRange) -> String? {
        // The adapter reads back its own marked text to see whether the application changed it.
        // That is not a read of the context: it is counted apart.
        if range == marked {
            markedTextReads.append(range)
        } else {
            textRequests.append(range)
            log.record(.textRead(range))
        }
        var actual: String?
        let units = old?.units ?? self.units
        var range = range
        if let knownAround {
            let selection = old?.selection ?? self.selection
            let known = NSRange(location: max(0, selection.location - knownAround),
                                length: min(units.count, NSMaxRange(selection) + knownAround)
                                    - max(0, selection.location - knownAround))
            range = NSIntersectionRange(range, known)
            if range.length == 0 { return nil }
        }
        if textReadable, range.location != NSNotFound, range.location >= 0, range.length >= 0,
           range.location + range.length <= units.count {
            actual = String(decoding: units[range.location..<(range.location + range.length)],
                            as: UTF16.self)
        }
        if let textAnswer { return textAnswer(range, actual) }
        return actual
    }

    func lineRect(forCharacterIndex index: Int) -> CGRect? {
        let answer = lineRectNow(forCharacterIndex: index)
        asked(.lineRect)
        return answer
    }

    private func lineRectNow(forCharacterIndex index: Int) -> CGRect? {
        lineRectRequests.append(index)
        log.record(.lineRect(index))
        // InputMethodKit counts from the start of the marked text (measured in Notes and TextEdit)
        // and, with none, from the start of the selection the application reports
        // (IMKInputSession.h: index 0 is "the current selection"); the provider is keyed by the
        // document index.
        let reported = pinnedSelection ?? (reportsSelection ? selection : nil)
        guard let origin = marked?.location ?? reported?.location, origin != NSNotFound else {
            return nil
        }
        return lineRectProvider(origin + index)
    }

    var documentLength: Int? { reportsLength ? (pinnedLength ?? units.count) : nil }

    func retype(_ text: String, endingAt location: Int) -> Bool {
        let range = NSRange(location: location - text.utf16.count, length: text.utf16.count)
        return self.text(in: range) == text && moveCaret(to: location)
    }

    func moveCaret(to location: Int) -> Bool {
        caretMoves.append(location)
        log.record(.moveCaret(location))
        if caretMovable, marked == nil, location >= 0, location <= units.count {
            selection = NSRange(location: location, length: 0)
        }
        let now = selectedRange()
        return now.location == location && now.length == 0
    }

    func insertText(_ text: String, replacementRange: NSRange) {
        insertedTexts.append(text)
        insertReplacementRanges.append(replacementRange)
        log.record(.insert(text, replacementRange))
        let new = Array(text.utf16)
        let target: NSRange
        if replacementRange.location == NSNotFound || ignoresRanges {
            target = marked ?? selection
        } else {
            target = replacementRange
            if isLate, old == nil { old = (units, selection) }
        }
        guard target.location >= 0, target.location + target.length <= units.count else { return }
        units.replaceSubrange(target.location..<(target.location + target.length), with: new)
        selection = NSRange(location: target.location + new.count, length: 0)
        marked = nil
        onInsertText?(text)
    }

    func setMarkedText(_ text: MarkedText, replacementRange: NSRange) {
        markedHistory.append(text)
        markReplacementRanges.append(replacementRange)
        log.record(.setMarked(text, replacementRange))
        let new = Array(text.text.utf16)
        let target: NSRange
        if replacementRange.location == NSNotFound {
            target = marked ?? selection
        } else {
            target = replacementRange
        }
        guard target.location >= 0, target.location + target.length <= units.count else { return }
        units.replaceSubrange(target.location..<(target.location + target.length), with: new)
        marked = NSRange(location: target.location, length: new.count)
        switch caretReport {
        case .insideMarked:
            selection = NSRange(location: target.location + min(max(text.cursor, 0), new.count),
                                length: 0)
        case .endOfMarked:
            selection = NSRange(location: target.location + new.count, length: 0)
        }
        onSetMarkedText?(text)
    }

    func clearMarkedText() {
        clearCount += 1
        log.record(.clearMarked)
        guard let marked = marked else { return }
        units.removeSubrange(marked.location..<(marked.location + marked.length))
        selection = NSRange(location: marked.location, length: 0)
        self.marked = nil
    }
}
