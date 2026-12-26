// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// 改错 on the shell's side: the values that go between the engine, the adapter and the window, and
// the text in the application, which is read once when the key is pressed and checked again before
// it is replaced. As tsf/src/correction_target.cpp. Pure: no AppKit, no bridge.

import CoreGraphics
import Foundation

// MARK: - Values

/// What was found where the text should be (cxxime::CorrectionRead).
enum CorrectionRead: UInt32, Equatable, Sendable {
    case text = 0
    case privateBox = 1
    case unreadable = 2
    case tooLong = 3
    case nothing = 4
    /// Something is being typed, or a recording runs: the window only says so.
    case busy = 5
}

/// What a key did in the window (cxxime::CorrectionAnswer).
enum CorrectionAnswer: UInt32, Equatable, Sendable {
    /// Not used: the application's key.
    case none = 0
    case eaten = 1
    /// Write `correctionEdits()`, then say how with `correctionWritten(_:)`.
    case take = 2
    /// The window closed and the key is used up.
    case closed = 3
}

/// How the writing went (cxxime::CorrectionWrite).
enum CorrectionWrite: UInt32, Equatable, Sendable {
    case done = 0
    /// The text is another one now; nothing was written.
    case changed = 1
    /// The application did not take it.
    case failed = 2
}

/// One replacement, in UTF-16 units of the text that was read.
struct CorrectionEdit: Equatable, Sendable {
    var range: NSRange
    var text: String
}

/// How much text is read, in UTF-16 units (playground.uni.correct).
struct CorrectionLimits: Equatable, Sendable {
    /// Off: the shortcut is an ordinary key.
    var enabled = false
    /// The longest text.
    var maxChars = 0
    /// Looked through before the caret when nothing is selected.
    var sentenceChars = 0
    var beforeChars = 0
    var afterChars = 0
}

/// A shortcut of the settings: a key with modifiers (cxxime::KeyboardShortcut), written as
/// keyboard_shortcut_string does: "Ctrl+Alt+G", "disabled".
struct KeyShortcut: Equatable, Sendable {
    var virtualKey: UInt32
    var modifiers: EngineModifiers

    init(virtualKey: UInt32, modifiers: EngineModifiers) {
        self.virtualKey = virtualKey
        self.modifiers = modifiers
    }

    /// nil: none ("disabled", or not understood).
    init?(_ text: String) {
        var modifiers: EngineModifiers = []
        var key: UInt32?
        for part in text.uppercased().split(separator: "+", omittingEmptySubsequences: false) {
            let name = part.trimmingCharacters(in: .whitespaces)
            switch name {
            case "CTRL": modifiers.insert(.control)
            case "ALT": modifiers.insert(.alt)
            case "SHIFT": modifiers.insert(.shift)
            default:
                guard key == nil, let code = Self.virtualKey(named: name) else { return nil }
                key = code
            }
        }
        guard let key else { return nil }
        self.init(virtualKey: key, modifiers: modifiers)
    }

    /// The key alone decides, with exactly these modifiers; the Caps Lock does not matter.
    func matches(_ virtualKey: UInt32, _ modifiers: EngineModifiers) -> Bool {
        virtualKey == self.virtualKey && modifiers.subtracting(.capsLock) == self.modifiers
    }

    private static let symbols: [String: UInt32] = [
        ";": VK.oem1, "=": VK.oemPlus, ",": VK.oemComma, "-": VK.oemMinus, ".": VK.oemPeriod,
        "/": VK.oem2, "`": VK.oem3, "[": VK.oem4, "\\": VK.oem5, "]": VK.oem6, "'": VK.oem7,
        "SPACE": VK.space,
    ]

    private static func virtualKey(named name: String) -> UInt32? {
        if let symbol = symbols[name] { return symbol }
        let scalars = Array(name.unicodeScalars)
        if scalars.count == 1, ("A"..."Z").contains(scalars[0]) || ("0"..."9").contains(scalars[0]) {
            return scalars[0].value
        }
        if scalars.first == "F", let number = UInt32(name.dropFirst()), (1...11).contains(number) {
            return VK.f1 + number - 1
        }
        return nil
    }
}

// MARK: - The text in the application

/// The text 改错 works on and where it was.
struct CorrectionTarget: Equatable {
    /// The selection when it was read: the window is for this place only.
    var selection: NSRange
    var range: NSRange
    var text: String

    struct Found {
        var read: CorrectionRead
        /// With `read` .text only.
        var target: CorrectionTarget?
        /// What stands before the text ("" when the application does not give it).
        var before = ""
    }

    /// The selection, at most `maxChars` units; with none the last sentence before the caret, or all
    /// of `voice` (what voice input has just put in; "" for none) when that stands there. The caller
    /// has asked for the box: in a private one, and in a terminal, nothing is read.
    @MainActor
    static func find(in client: TextClient, limits: CorrectionLimits, voice: String,
                     startOfLastSentence: (String) -> Int) -> Found {
        if client.isSecureInputActive { return Found(read: .privateBox) }
        if let bundle = client.bundleIdentifier,
           ContextReader.terminalBundleIdentifiers.contains(bundle) {
            return Found(read: .unreadable)
        }
        let selection = client.selectedRange()
        guard selection.location != NSNotFound, selection.length != NSNotFound,
              selection.location >= 0, selection.length >= 0 else { return Found(read: .unreadable) }
        var range = selection
        if selection.length > 0 {
            if selection.length > limits.maxChars { return Found(read: .tooLong) }
        } else {
            let most = min(limits.maxChars, max(limits.sentenceChars, voice.utf16.count))
            let start = max(0, selection.location - most)
            range = NSRange(location: start, length: selection.location - start)
            if range.length == 0 { return Found(read: .nothing) }
        }
        guard var units = selection.length > 0 ? units(of: range, in: client) : tail(of: range, in: client)
        else { return Found(read: .unreadable) }
        if selection.length == 0 {
            range = NSRange(location: selection.location - units.count, length: units.count)
            let spoken = Array(voice.utf16)
            var begin: Int
            if !spoken.isEmpty, units.count >= spoken.count, Array(units.suffix(spoken.count)) == spoken {
                begin = units.count - spoken.count
            } else {
                begin = 0
                if range.location > 0, isHalf(units[0]) { begin = 1 }
                // A picture in the text is not part of a sentence, and a change must not remove it.
                if let object = units.lastIndex(of: 0xFFFC) { begin = object + 1 }
                let rest = String(decoding: units[begin...], as: UTF16.self)
                begin += max(0, min(startOfLastSentence(rest), units.count - begin))
            }
            units.removeFirst(begin)
            range = NSRange(location: range.location + begin, length: units.count)
            if units.isEmpty { return Found(read: .nothing) }
        }
        let text = String(decoding: units, as: UTF16.self)
        // The application must give the same text again: else a change could go to a wrong place.
        guard !units.contains(0), text.utf16.count == units.count,
              Self.units(of: range, in: client) == units,
              client.selectedRange() == selection else { return Found(read: .unreadable) }
        let blank = CharacterSet.whitespacesAndNewlines
        if text.unicodeScalars.allSatisfy({ blank.contains($0) || $0 == "\u{FFFC}" }) {
            return Found(read: .nothing)
        }
        let target = CorrectionTarget(selection: selection, range: range, text: text)
        return Found(read: .text, target: target, before: before(range, limits: limits, in: client))
    }

    /// One unit more than asked for shows whether a sentence begins there.
    @MainActor
    private static func before(_ range: NSRange, limits: CorrectionLimits, in client: TextClient) -> String {
        guard limits.beforeChars > 0, range.location > 0 else { return "" }
        let start = max(0, range.location - limits.beforeChars - 1)
        guard var units = tail(of: NSRange(location: start, length: range.location - start), in: client)
        else { return "" }
        let isCut = units.count < range.location
        if let last = units.lastIndex(of: 0) { units.removeFirst(last + 1) }
        if isCut, let first = units.first, isHalf(first) { units.removeFirst() }
        return String(decoding: units, as: UTF16.self)
    }

    /// The text of `range`, whole; nil when the application gives something else.
    @MainActor
    fileprivate static func units(of range: NSRange, in client: TextClient) -> [UInt16]? {
        guard let text = client.text(in: range) else { return nil }
        let units = Array(text.utf16)
        return units.count == range.length ? units : nil
    }

    /// The end of `range`, as much as the application gives: Chromium keeps only some 100 characters
    /// on either side of the selection, and answers with those of them that were asked for.
    @MainActor
    fileprivate static func tail(of range: NSRange, in client: TextClient) -> [UInt16]? {
        guard let text = client.text(in: range) else { return nil }
        let units = Array(text.utf16)
        if units.count == range.length { return units }
        guard !units.isEmpty, units.count < range.length else { return nil }
        // Asked for alone, it must come whole: then it is the end and not another part.
        return Self.units(of: NSRange(location: NSMaxRange(range) - units.count, length: units.count), in: client)
    }

    /// The second half of a pair whose first half was not read, or the mark it is given as.
    private static func isHalf(_ unit: UInt16) -> Bool {
        (0xDC00...0xDFFF).contains(unit) || unit == 0xFFFD
    }

    /// The caret or the selection is where it was.
    @MainActor
    func isWhereItWas(in client: TextClient) -> Bool { client.selectedRange() == selection }

    /// The edits as one replacement (in units of `text`): an application shows one change, takes it
    /// back with one undo, and cannot take half of them. All that was selected, or from the first
    /// edit to the caret, which then stands behind the text again. Only from the first edit to the
    /// last where a picture is in the text, and with `keepsRest`, which leaves the links and fonts
    /// around the edits as they are. nil: the edits do not fit the text.
    func replacement(for edits: [CorrectionEdit], keepsRest: Bool = false) -> CorrectionEdit? {
        let units = Array(text.utf16)
        guard let first = edits.first, let last = edits.last else { return nil }
        var position = 0
        for edit in edits {
            guard edit.range.location >= position, edit.range.length >= 0,
                  edit.range.location <= units.count - edit.range.length else { return nil }
            position = NSMaxRange(edit.range)
        }
        let whole = !keepsRest && !units.contains(0xFFFC)
        let start = whole && selection.length > 0 ? 0 : first.range.location
        let end = whole ? units.count : NSMaxRange(last.range)
        var result: [UInt16] = []
        position = start
        for edit in edits {
            result += units[position..<edit.range.location]
            result += edit.text.utf16
            position = NSMaxRange(edit.range)
        }
        result += units[position..<end]
        return CorrectionEdit(range: NSRange(location: start, length: end - start),
                              text: String(decoding: result, as: UTF16.self))
    }

    /// What became of `write`.
    enum Written {
        /// Nothing was written.
        case refused(CorrectionWrite)
        /// A key was handed over while the application was asked: nothing was written.
        case overtaken
        /// The application was given the text; whether it took it is seen by looking.
        case sent(CorrectionCheck)
    }

    /// Writes the edits, all or none. `takesRanges`: whether the application is known to follow a
    /// replacement range that is not its selection (nil: not known). `isOvertaken`: a key came since.
    @MainActor
    func write(_ edits: [CorrectionEdit], in client: TextClient, takesRanges: Bool?,
               isOvertaken: () -> Bool) -> Written {
        guard !client.isSecureInputActive else { return .refused(.failed) }
        let units = Array(text.utf16)
        let isSame = isWhereItWas(in: client) && Self.units(of: range, in: client) == units
        guard let one = replacement(for: edits, keepsRest: takesRanges == true) else { return .refused(.failed) }
        let place = NSRange(location: range.location + one.range.location, length: one.range.length)
        let lengthBefore = client.documentLength
        if isOvertaken() { return .overtaken }
        guard isSame else { return .refused(.changed) }
        if units[one.range.location..<NSMaxRange(one.range)].contains(0xFFFC) { return .refused(.failed) }
        // It would put the text in at the caret and leave the old one.
        if takesRanges == false, place != selection { return .refused(.failed) }
        client.insertText(one.text, replacementRange: place)
        let corrected = Array(units[..<one.range.location]) + Array(one.text.utf16)
            + Array(units[NSMaxRange(one.range)...])
        // A length shorter than the text that was read is no length.
        let length = lengthBefore.flatMap { $0 >= NSMaxRange(range) ? $0 + corrected.count - units.count : nil }
        return .sent(CorrectionCheck(target: self, inserted: Array(one.text.utf16),
                                     caretAfter: place.location + one.text.utf16.count, corrected: corrected,
                                     lengthAfter: length))
    }
}

/// Looks whether the application took the text. It does not say so itself, and one that hands the
/// text to another process (Chromium) shows the old text for a moment.
struct CorrectionCheck {
    fileprivate var target: CorrectionTarget
    fileprivate var inserted: [UInt16]
    /// Behind what was inserted.
    fileprivate var caretAfter: Int
    fileprivate var corrected: [UInt16]
    /// Of the whole text; nil: not known.
    fileprivate var lengthAfter: Int?

    /// Behind the corrected text.
    var end: Int { target.range.location + corrected.count }

    @MainActor
    func isDone(in client: TextClient) -> Bool {
        let now = NSRange(location: target.range.location, length: corrected.count)
        guard let seen = CorrectionTarget.tail(of: now, in: client) else { return false }
        if seen.count == corrected.count {
            guard seen == corrected else { return false }
        } else {
            // Only the end is seen, which may be the same as before: the caret tells.
            let caret = client.selectedRange()
            guard Array(corrected.suffix(seen.count)) == seen, caret != target.selection,
                  caret == NSRange(location: caretAfter, length: 0) else { return false }
        }
        if let lengthAfter, let length = client.documentLength { return length == lengthAfter }
        return true
    }

    /// The text went in at the caret and the old one still stands: the application does not follow
    /// a replacement range.
    @MainActor
    func wentToCaret(in client: TextClient) -> Bool {
        guard target.selection.length == 0, !inserted.isEmpty else { return false }
        let place = NSRange(location: target.selection.location, length: inserted.count)
        return CorrectionTarget.units(of: place, in: client) == inserted
            && CorrectionTarget.units(of: target.range, in: client) == Array(target.text.utf16)
    }
}
