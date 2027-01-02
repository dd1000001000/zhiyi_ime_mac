// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// CONTRACT FILE. What the adapter needs of the application's text input, i.e. of the
// IMKTextInput client of an IMKInputController. `IMKTextClient` (App/) implements it over
// IMKTextInput; tests implement it with a fake text field. No AppKit or InputMethodKit here.
//
// The rules the adapter keeps when it calls this are in mac/ime/README.md, "Composition model";
// they are written as the exact calls, in order, for each situation.

import CoreGraphics
import Foundation

/// An NSRange that means "no range given" (insertText: replace the marked text if there is any,
/// else insert at the selection; setMarkedText: the same).
let textRangeNotFound = NSRange(location: NSNotFound, length: NSNotFound)

/// The marked text (the composition) as the adapter wants it shown. The client turns it into an
/// attributed string for setMarkedText:selectionRange:replacementRange:.
struct MarkedText: Equatable, Sendable {
    /// How a part of the marked text is drawn. Chromium keeps only the thickness and colour of
    /// the underline, so the focused part is the thick one:
    /// `.plain` thin underline, `.converted` thin underline (the words already picked),
    /// `.focused` thick underline, `.error` dotted red underline (aux codes that match nothing),
    /// `.corrected` the thick underline of the focused part with greyed text (issue #64: keys the
    /// highlighted candidate reads as other letters; Windows draws them in COLOR_GRAYTEXT).
    enum Style: Equatable, Sendable {
        case plain
        case converted
        case focused
        case error
        case corrected
    }

    struct Segment: Equatable, Sendable {
        /// UTF-16 range into `text`.
        var range: NSRange
        var style: Style

        init(range: NSRange, style: Style) {
            self.range = range
            self.style = style
        }
    }

    /// Never empty: when the engine's preedit is empty the text is `MarkedText.placeholder`
    /// (a full-width space), because some applications let Backspace and the arrow keys through
    /// when there is no marked text.
    var text: String
    /// Cover `text` completely, in order, without gaps or overlaps (UTF-16 ranges).
    var segments: [Segment]
    /// The caret inside `text`, in UTF-16 units: the selectionRange is (cursor, 0).
    var cursor: Int

    /// U+3000 IDEOGRAPHIC SPACE.
    static let placeholder = "\u{3000}"

    init(text: String, segments: [Segment], cursor: Int) {
        self.text = text
        self.segments = segments
        self.cursor = cursor
    }
}

/// The text input of one application, as IMKTextInput offers it. All methods are for the main
/// thread. Any of the queries can fail in some application: an NSRange with location NSNotFound
/// (or length NSNotFound) means "the application does not tell", a nil text the same.
@MainActor
protocol TextClient: AnyObject {
    /// The application's bundle identifier ("com.apple.TextEdit"), nil when unknown.
    var bundleIdentifier: String? { get }
    /// A string that tells this client from another one, nil when unknown. The same client gives the
    /// same string every time (IMKTextInput's uniqueClientIdentifierString does not: IMKTextClient).
    var clientIdentifier: String? { get }
    /// The level of the application's window (IMKTextInput.windowLevel): the candidate window
    /// goes one above it.
    var windowLevel: Int { get }
    /// Secure event input is on (IsSecureEventInputEnabled(): a password field somewhere). The
    /// adapter then neither reads context nor hands any key to the engine.
    var isSecureInputActive: Bool { get }

    /// The selection (the caret when length is 0), in UTF-16 units of the whole text. While there
    /// is marked text some applications report the caret inside the marked text, some at its end.
    func selectedRange() -> NSRange
    /// The marked text now, in UTF-16 units of the whole text; length 0 or NSNotFound location
    /// when there is none (or the application does not tell).
    func markedRange() -> NSRange
    /// The text of `range`, nil when the application cannot give it.
    func text(in range: NSRange) -> String?
    /// The rectangle of the line at character `index`, in screen coordinates (y up), from
    /// attributes(forCharacterIndex:lineHeightRectangle:). nil when the application gives none;
    /// a zero or non-finite rectangle is also "none" (the adapter asks again for earlier
    /// characters with resolveCaretRect).
    func lineRect(forCharacterIndex index: Int) -> CGRect?
    /// The length of the whole text in UTF-16 units (IMKTextInput's length), nil when the
    /// application does not tell.
    var documentLength: Int? { get }

    /// insertText:replacementRange:. With `textRangeNotFound` it replaces the marked text if
    /// there is any and ends the marking; a given range replaces that range.
    func insertText(_ text: String, replacementRange: NSRange)
    /// setMarkedText:selectionRange:replacementRange: with the attributed string the client
    /// builds from `text`, and selectionRange (text.cursor, 0).
    func setMarkedText(_ text: MarkedText, replacementRange: NSRange)
    /// Removes the marked text without inserting anything.
    func clearMarkedText()
    /// Issue #63: puts the caret (an empty selection) at `location`, with no marked text open, and
    /// asks the selection again: true only when the application then reports the caret there.
    /// IMKTextInput has no call that only sets the selection; see IMKTextClient for how it is done.
    func moveCaret(to location: Int) -> Bool
    /// Puts the caret at `location`, right behind `text`, which stands there and is typed again in
    /// its place, with no marked text open. True only when the application then reports the
    /// caret there; either way the text is as it was. See IMKTextClient for why it takes this.
    func retype(_ text: String, endingAt location: Int) -> Bool
    /// Where the text of `range` is, all its lines, in screen coordinates (y up); nil when the
    /// application does not tell.
    func textRect(of range: NSRange) -> CGRect?
}

extension TextClient {
    func textRect(of range: NSRange) -> CGRect? { nil }
}

/// What `firstRect(forCharacterRange:actualRange:)` of InputMethodKit answered for `asked`; nil when
/// it is no answer. With a Chromium application (Edge, Chrome, Electron) the question never reaches
/// the application: InputMethodKit gives memory it did not set, a rectangle of height -1 near the
/// corner of the screen for an actual range of length 0. `CGRect.height` is never negative, so it is
/// `size.height` that tells.
func checkedTextRect(_ rect: CGRect, of asked: NSRange, actual: NSRange) -> CGRect? {
    let numbers = [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height]
    guard numbers.allSatisfy(\.isFinite), rect.size.height > 0, rect.size.width >= 0,
          actual.location != NSNotFound, NSIntersectionRange(asked, actual).length > 0 else { return nil }
    return rect
}
