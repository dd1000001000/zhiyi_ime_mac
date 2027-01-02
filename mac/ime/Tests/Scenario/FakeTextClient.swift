// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A text field behind the TextClient protocol. It keeps real text (UTF-16 units), a selection and
// a marked range, and applies insertText / setMarkedText / clearMarkedText the way IMKTextInput
// does, so that a test can look at the result in the field and not only at the calls. The
// applications differ in what they report; the knobs below model the variants the README names.

import CoreGraphics
import Foundation

@MainActor
final class FakeTextClient: TextClient {
    /// Where the application puts the selection after setMarkedText (README "Composition model" 5).
    enum CaretReport {
        /// At `markedLocation + cursor` of the marked text: inside it.
        case insideMarked
        /// At the end of the marked text.
        case atEndOfMarked
    }

    let name: String
    let trace: EventTrace

    // The field.
    private(set) var units: [UInt16] = []
    private(set) var selection = NSRange(location: 0, length: 0)
    private(set) var marked: NSRange?

    // The application's variant.
    var caretReport = CaretReport.insideMarked
    /// false: markedRange() answers (NSNotFound, NSNotFound), "the application does not tell".
    var tellsMarkedRange = true
    /// false: selectedRange() answers (NSNotFound, NSNotFound).
    var tellsSelection = true
    /// Not nil: what selectedRange() answers, a client that tells its selection late.
    var selectionAnswer: NSRange?
    /// false: text(in:) answers nil.
    var textReadable = true
    /// Not nil: text(in:) answers what this returns for the range (and the text really there, or
    /// nil), whatever the field holds: a client that gives back something else than what is
    /// marked (normalised, delayed, wrong).
    var textAnswer: ((NSRange, String?) -> String?)?
    var secure = false
    var bundleIdentifierValue: String? = "com.example.Editor"
    var clientIdentifierValue: String?
    var windowLevelValue = 25
    /// false: documentLength answers nil.
    var tellsLength = true
    /// false: moveCaret leaves the selection where it is.
    var caretMovable = true
    /// The rectangle for a character index; nil, .zero and non-finite rectangles are "none".
    var lineRectProvider: (Int) -> CGRect? = { FakeTextClient.defaultRect($0) }

    // What the adapter asked.
    private(set) var askedLineRects: [Int] = []
    private(set) var readRanges: [NSRange] = []
    /// Reads of the marked range (the adapter checks that the application kept the marked text).
    private(set) var markedTextReads: [NSRange] = []
    /// Every call of text(in:), the marked range's included: what a terminal and secure input
    /// must keep at zero.
    var totalTextReads: Int { readRanges.count + markedTextReads.count }
    private(set) var insertCount = 0
    private(set) var markCount = 0
    private(set) var unmarkCount = 0

    init(name: String = "A", trace: EventTrace, text: String = "", caret: Int? = nil) {
        self.name = name
        self.trace = trace
        self.units = Array(text.utf16)
        self.selection = NSRange(location: caret ?? units.count, length: 0)
        self.clientIdentifierValue = "client-\(name)"
    }

    /// The default line rectangle of character `index`: 1 point wide, 20 high, 10 points per
    /// character, so that two indexes never share a rectangle.
    nonisolated static func defaultRect(_ index: Int) -> CGRect {
        CGRect(x: 100 + CGFloat(index) * 10, y: 500, width: 1, height: 20)
    }

    // MARK: Inspecting

    var text: String { String(decoding: units, as: UTF16.self) }
    var markedString: String? {
        guard let marked else { return nil }
        return String(decoding: units[marked.location..<(marked.location + marked.length)], as: UTF16.self)
    }

    // MARK: What the application and the user do

    /// The application drops the marking without telling the input method (the text stays).
    func appDropsMarkedText() { marked = nil }

    /// The application changes the marked range on its own (it merged or cut the marked text).
    func appChangesMarkedRange(to range: NSRange) { marked = range }

    /// The application replaces the text of the marked range by `text` and keeps it marked (an
    /// autofill, an undo, a script). The selection stays where it was.
    func appReplacesMarkedContent(with text: String) {
        guard let marked else { return }
        let new = Array(text.utf16)
        units.replaceSubrange(marked.location..<(marked.location + marked.length), with: new)
        self.marked = NSRange(location: marked.location, length: new.count)
    }

    /// The user moves the caret (a click, an arrow key the input method did not see).
    func moveSelection(to location: Int, length: Int = 0) {
        selection = NSRange(location: location, length: length)
    }

    /// Text typed into the field directly (no input method): replaces the selection.
    func typeDirectly(_ string: String) {
        replace(selection, with: Array(string.utf16))
        marked = nil
    }

    // MARK: TextClient

    var bundleIdentifier: String? { bundleIdentifierValue }
    var clientIdentifier: String? { clientIdentifierValue }
    var windowLevel: Int { windowLevelValue }
    var isSecureInputActive: Bool { secure }

    func selectedRange() -> NSRange {
        tellsSelection ? selectionAnswer ?? selection : NSRange(location: NSNotFound, length: NSNotFound)
    }

    func markedRange() -> NSRange {
        guard tellsMarkedRange else { return NSRange(location: NSNotFound, length: NSNotFound) }
        return marked ?? NSRange(location: NSNotFound, length: 0)
    }

    func text(in range: NSRange) -> String? {
        // The adapter reads back its own marked text to see whether the application changed it.
        // That is not a read of the context: it is counted apart.
        if range == marked { markedTextReads.append(range) } else { readRanges.append(range) }
        var actual: String?
        if textReadable, range.location != NSNotFound, range.length != NSNotFound,
           range.location >= 0, range.location + range.length <= units.count {
            actual = String(decoding: units[range.location..<(range.location + range.length)],
                            as: UTF16.self)
        }
        if let textAnswer { return textAnswer(range, actual) }
        return actual
    }

    func lineRect(forCharacterIndex index: Int) -> CGRect? {
        askedLineRects.append(index)
        // InputMethodKit counts from the start of the marked text (measured in Notes and TextEdit)
        // and, with none, from the start of the selection (IMKInputSession.h: index 0 is "the
        // current selection"); the provider is keyed by the document index.
        guard let origin = marked?.location ?? (tellsSelection ? selection.location : nil) else {
            return nil
        }
        return lineRectProvider(origin + index)
    }

    var documentLength: Int? { tellsLength ? units.count : nil }

    func retype(_ text: String, endingAt location: Int) -> Bool {
        let range = NSRange(location: location - text.utf16.count, length: text.utf16.count)
        return self.text(in: range) == text && moveCaret(to: location)
    }

    func moveCaret(to location: Int) -> Bool {
        trace.add(.moveCaret(client: name, to: location))
        if caretMovable, marked == nil, location >= 0, location <= units.count {
            selection = NSRange(location: location, length: 0)
        }
        let now = selectedRange()
        return now.location == location && now.length == 0
    }

    func insertText(_ text: String, replacementRange: NSRange) {
        trace.add(.insert(client: name, text: text, range: replacementRange))
        insertCount += 1
        let new = Array(text.utf16)
        let target: NSRange
        if replacementRange.location != NSNotFound {
            target = replacementRange
        } else if let marked {
            target = marked
        } else {
            target = selection
        }
        replace(target, with: new)
        marked = nil
    }

    func setMarkedText(_ text: MarkedText, replacementRange: NSRange) {
        trace.add(.mark(client: name, text: text, replacement: replacementRange))
        markCount += 1
        let new = Array(text.text.utf16)
        let target: NSRange
        if replacementRange.location != NSNotFound {
            target = replacementRange
        } else if let marked {
            target = marked
        } else {
            target = selection
        }
        replace(target, with: new)
        marked = NSRange(location: target.location, length: new.count)
        switch caretReport {
        case .insideMarked:
            selection = NSRange(location: target.location + text.cursor, length: 0)
        case .atEndOfMarked:
            selection = NSRange(location: target.location + new.count, length: 0)
        }
    }

    func clearMarkedText() {
        trace.add(.unmark(client: name))
        unmarkCount += 1
        if let marked {
            replace(marked, with: [])
            self.marked = nil
        }
    }

    // MARK: Private

    /// Replaces `range` by `new`, puts the caret after the new text.
    private func replace(_ range: NSRange, with new: [UInt16]) {
        let start = min(max(range.location, 0), units.count)
        let end = min(start + max(range.length, 0), units.count)
        units.replaceSubrange(start..<end, with: new)
        selection = NSRange(location: start + new.count, length: 0)
    }
}
