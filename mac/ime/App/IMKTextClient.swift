// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// TextClient over IMKTextInput: the application's text input as InputMethodKit hands it to the
// controller (the `sender` of every IMK callback). One wrapper per client object; the controller
// keeps it while the same client object comes back.
//
// Any query can fail in some application. What the application does not tell is passed on as the
// adapter's contract says: an NSRange with NSNotFound, a nil text, a nil rectangle.

import AppKit
import Carbon
import Foundation
import InputMethodKit

@MainActor
final class IMKTextClient: TextClient {
    /// The IMK client. Strong: the controller holds the wrapper only as long as it holds the
    /// client; IMK itself keeps the object alive while the input session exists.
    let input: any IMKTextInput

    /// The input source whose key positions are the ANSI ones (README, "Key model").
    static let keyboardLayout = "com.apple.keylayout.ABC"

    private var logged: (index: Int, rect: NSRect)?

    init(_ input: any IMKTextInput) {
        self.input = input
    }

    /// The wrapper for an IMK sender, nil when the sender is not a text input.
    convenience init?(sender: Any?) {
        guard let input = sender as? any IMKTextInput else { return nil }
        self.init(input)
    }

    /// Whether `sender` is the very object this wrapper holds. The client can be a proxy (not an
    /// NSObject), so the comparison is by reference on AnyObject; a client that comes back as
    /// another proxy object gets a new wrapper, which costs only the allocation.
    func isWrapping(_ sender: Any?) -> Bool {
        guard let sender else { return false }
        return (sender as AnyObject) === (input as AnyObject)
    }

    // MARK: Identity

    var bundleIdentifier: String? {
        let value = input.bundleIdentifier()
        return (value?.isEmpty ?? true) ? nil : value
    }

    var clientIdentifier: String? {
        let value = input.uniqueClientIdentifierString()
        return (value?.isEmpty ?? true) ? nil : value
    }

    var windowLevel: Int { Int(input.windowLevel()) }

    /// A password field somewhere has the keyboard (IsSecureEventInputEnabled is system wide).
    var isSecureInputActive: Bool { IsSecureEventInputEnabled() }

    // MARK: Queries

    func selectedRange() -> NSRange { input.selectedRange() }

    func markedRange() -> NSRange { input.markedRange() }

    func text(in range: NSRange) -> String? {
        guard range.location != NSNotFound, range.length != NSNotFound, range.length > 0 else {
            return range.length == 0 ? "" : nil
        }
        return input.attributedSubstring(from: range)?.string
    }

    /// NSNotFound (a selection the application does not report) is not a character index, and
    /// nothing is passed to the application that cannot be one.
    nonisolated static func isCharacterIndex(_ index: Int) -> Bool {
        index >= 0 && index != NSNotFound
    }

    func lineRect(forCharacterIndex index: Int) -> CGRect? {
        guard Self.isCharacterIndex(index) else { return nil }
        var rect = NSRect.zero
        // The dictionary (font, orientation) is not needed; the rectangle is filled in even when
        // the dictionary is nil in some applications.
        _ = input.attributes(forCharacterIndex: index, lineHeightRectangle: &rect)
        // The adapter asks ten times a second while a window is on screen: logged (with two more
        // questions to the application) only when the answer changed.
        // Not in secure input (Log.geometry).
        if isSecureInputActive { return rect }
        if let logged, logged.index == index, logged.rect == rect { return rect }
        logged = (index, rect)
        let marked = input.markedRange()
        let selected = input.selectedRange()
        Log.geometry("caret index=\(index) rect=\(rect.origin.x),\(rect.origin.y),\(rect.size.width),\(rect.size.height) marked=\(marked.location),\(marked.length) selected=\(selected.location),\(selected.length)")
        return rect
    }

    /// The first line of the range and the line of its last character: all of a text of two lines,
    /// the left end and both edges of a longer one. Nothing in a Chromium application (`checkedTextRect`).
    func textRect(of range: NSRange) -> CGRect? {
        guard Self.isCharacterIndex(range.location), range.length > 0 else { return nil }
        func rect(_ part: NSRange) -> CGRect? {
            var actual = textRangeNotFound
            let rect = input.firstRect(forCharacterRange: part, actualRange: &actual)
            return checkedTextRect(rect, of: part, actual: actual)
        }
        guard let first = rect(range) else { return nil }
        guard let last = rect(NSRange(location: NSMaxRange(range) - 1, length: 1)) else { return first }
        return first.union(last)
    }

    /// IMKTextInput's length(): NSNotFound or a negative value is "does not tell".
    var documentLength: Int? {
        let length = input.length()
        return length >= 0 && length != NSNotFound ? length : nil
    }

    // MARK: Changes

    func insertText(_ text: String, replacementRange: NSRange) {
        input.insertText(text, replacementRange: replacementRange)
    }

    func setMarkedText(_ text: MarkedText, replacementRange: NSRange) {
        input.setMarkedText(Self.attributedString(for: text),
                            selectionRange: NSRange(location: text.cursor, length: 0),
                            replacementRange: replacementRange)
    }

    /// There is no call that only removes the marked text: an empty marked text does it.
    func clearMarkedText() {
        input.setMarkedText("", selectionRange: NSRange(location: 0, length: 0),
                            replacementRange: textRangeNotFound)
    }

    /// No IMKTextInput call only sets the selection. An empty insertion that replaces the empty
    /// range at `location` does, in a client that follows NSTextInputClient (the caret goes after
    /// what was inserted, which is nothing). Whether this client did is asked right away; a client
    /// that ignores the range or answers late reports another selection, and the adapter then
    /// stops pairing symbols in it.
    func moveCaret(to location: Int) -> Bool {
        guard Self.isCharacterIndex(location) else { return false }
        input.insertText("", replacementRange: NSRange(location: location, length: 0))
        let now = input.selectedRange()
        return now.location == location && now.length == 0
    }

    // MARK: Attributed marked text

    /// The underline of each part: thin for the plain and the converted part, thick for the focused
    /// one and the corrected keys (Chromium keeps only the thickness and the colour of an
    /// underline). Every run carries its clause number so that applications that draw the clauses
    /// themselves can tell them apart. The part in error has a dotted red one; what an application
    /// makes of the pattern and the colour is its own affair. The corrected keys are greyed.
    static func attributedString(for marked: MarkedText) -> NSAttributedString {
        let result = NSMutableAttributedString(string: marked.text)
        let length = (marked.text as NSString).length
        for (clause, segment) in marked.segments.enumerated() {
            let range = segment.range
            guard range.location >= 0, range.length > 0, NSMaxRange(range) <= length else { continue }
            let thick = segment.style == .focused || segment.style == .corrected
            var underline: NSUnderlineStyle = thick ? .thick : .single
            if segment.style == .error { underline.insert(.patternDot) }
            result.addAttributes([
                .underlineStyle: underline.rawValue,
                .markedClauseSegment: clause,
            ], range: range)
            if segment.style == .error {
                result.addAttribute(.underlineColor, value: NSColor.systemRed, range: range)
            }
            // Issue #64: keys read as other letters, in the grey of disabled text (Windows
            // COLOR_GRAYTEXT).
            if segment.style == .corrected {
                result.addAttribute(.foregroundColor, value: NSColor.disabledControlTextColor, range: range)
            }
        }
        return result
    }
}
