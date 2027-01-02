// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The text before the caret, for the model and the offline translator: read before a key that may
// start text input, never in secure input and never in a terminal, and only as much as the engine
// uses (`AdapterSettings.contextReadUnits`, InputAdapter.readContextIfStarting).
// What the application cannot give is not guessed here: the engine keeps its own history of what
// this input method committed and falls back to it when `textRead` is false.

import Foundation

enum ContextReader {
    /// The UTF-16 units `read` takes when the caller does not say how many (what the shipped
    /// settings ask for).
    static let maximumUnits = 256

    /// Programs whose "text before the caret" is a command line or a screen, not prose.
    static let terminalBundleIdentifiers: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "net.kovidgoyal.kitty",
        "com.github.wez.wezterm",
        "org.alacritty",
        "io.alacritty",
        "com.mitchellh.ghostty",
        "dev.warp.Warp-Stable",
        "co.zeit.hyper",
        "org.tabby",
        "com.raphaelamorim.rio",
        "dev.commandline.waveterm",
        "dev.warp.Warp-Preview",
        "com.termius-dmg.mac",
    ]

    enum Result: Equatable {
        /// Do not read (secure input, a terminal).
        case skipped
        /// The application did not give the text.
        case unavailable
        /// The text before the caret (may be empty at the start of the field).
        case text(String)
    }

    /// `maximum` 0: nothing uses the characters; the box is reported all the same, as empty (the
    /// Windows read with no units), and the application is not asked for text.
    @MainActor
    static func read(from client: TextClient, maximum: Int = maximumUnits) -> Result {
        if client.isSecureInputActive { return .skipped }
        if let bundle = client.bundleIdentifier, terminalBundleIdentifiers.contains(bundle) {
            return .skipped
        }
        if maximum <= 0 { return .text("") }
        let selection = client.selectedRange()
        guard selection.location != NSNotFound, selection.location >= 0 else { return .unavailable }
        if selection.location == 0 { return .text("") }
        let start = max(0, selection.location - maximum)
        guard var text = client.text(in: NSRange(location: start, length: selection.location - start))
        else { return .unavailable }
        // The first unit may have been the second half of a surrogate pair: the application's
        // string then starts with a replacement character. Cut on a character boundary.
        if start > 0, text.unicodeScalars.first == "\u{FFFD}" {
            text = String(text.unicodeScalars.dropFirst())
        }
        // An application that gave more than was asked for: keep the end.
        if text.utf16.count > maximum {
            let excess = text.utf16.count - maximum
            let cut = Utf16Offsets.boundary(excess, in: text)
            let index = text.utf16.index(text.utf16.startIndex, offsetBy: cut)
            text = String(text[index...])
        }
        return .text(text)
    }

    /// The length of the whole text; nil: not known. Web pages tell 0 whatever they hold (WKWebView,
    /// macOS 27.3): 0, or a length that ends before `end`, is no length.
    @MainActor
    static func toldLength(of client: TextClient, holding end: Int) -> Int? {
        client.documentLength.flatMap { $0 > 0 && $0 >= end ? $0 : nil }
    }

    /// At most `maximum` units after the caret, or after the selection. "" when there is none, the
    /// application does not give it, and where the text before the caret is not read either.
    @MainActor
    static func readAfter(from client: TextClient, maximum: Int) -> String {
        guard maximum > 0, !client.isSecureInputActive else { return "" }
        if let bundle = client.bundleIdentifier, terminalBundleIdentifiers.contains(bundle) {
            return ""
        }
        let selection = client.selectedRange()
        guard selection.location != NSNotFound, selection.length != NSNotFound,
              selection.location >= 0, selection.length >= 0 else { return "" }
        let start = selection.location + selection.length
        var count = maximum
        if let length = toldLength(of: client, holding: start) { count = min(count, length - start) }
        guard count > 0,
              let text = client.text(in: NSRange(location: start, length: count)) else { return "" }
        // No half of a pair at either end, no object and no NUL.
        let units = text.utf16.prefix(maximum)
        return String(String.UnicodeScalarView(String(decoding: units, as: UTF16.self).unicodeScalars
            .filter { $0 != "\u{FFFD}" && $0 != "\u{FFFC}" && $0 != "\u{0}" }))
    }
}

/// Where the caret is, for the candidate window and the indicator.
///
/// What InputMethodKit does with the index of `attributes(forCharacterIndex:lineHeightRectangle:)`
/// was measured (in Notes and TextEdit): while there is marked text the index
/// counts from the START OF THE MARKED TEXT, not from the start of the document, and only index 0
/// answered reliably (the others gave a zero rectangle, or the rectangle of an earlier character
/// only; with the marked text at the start of the document the two ways of counting agree, which
/// hides the difference). So the window is put at the start of the marked text, as other
/// input methods do; when that gives nothing, the characters before the cursor are tried, counted
/// the same way; the last resort is the selection. With no marked text the index counts from the
/// selection (IMKInputSession.h: "if there is no inline session the value of index should be 0,
/// which indicates that the information should be taken from the current selection"), so the
/// selection is index 0: its document index asked for characters past the caret, past the end of
/// the text in TextEdit, which answered zero rectangles (next words were dropped for want of one).
enum CaretLocator {
    @MainActor
    static func rect(client: TextClient, markedRange: NSRange?, cursorInMarked: Int) -> CGRect? {
        locate(client: client, markedRange: markedRange, cursorInMarked: cursorInMarked).rect
    }

    /// `rect`, and `markedStart` when it is that of the first character of the marked text: what
    /// the adapter's watch compares with later to follow a scroll.
    @MainActor
    static func locate(client: TextClient, markedRange: NSRange?, cursorInMarked: Int)
        -> (rect: CGRect?, markedStart: CGRect?) {
        if let marked = markedRange, marked.location != NSNotFound, marked.length != NSNotFound,
           marked.length > 0 {
            let relative = max(0, min(cursorInMarked, marked.length))
            if let start = markedStartRect(client: client, markedRange: marked) {
                return (start, start)
            }
            if relative > 0,
               let near = resolveCaretRect(cursorIndex: relative, maximumLookBack: min(8, relative),
                                           rectForIndex: { client.lineRect(forCharacterIndex: $0) }) {
                return (near, nil)
            }
        }
        return (rectAtSelection(client: client), nil)
    }

    /// Index 0 of the marked text, the one index that answers reliably; nil without marked text.
    @MainActor
    static func markedStartRect(client: TextClient, markedRange: NSRange?) -> CGRect? {
        guard let marked = markedRange, marked.location != NSNotFound, marked.length != NSNotFound,
              marked.length > 0 else { return nil }
        return resolveCaretRect(cursorIndex: 0, maximumLookBack: 0,
                                rectForIndex: { client.lineRect(forCharacterIndex: $0) })
    }

    @MainActor
    static func rectAtSelection(client: TextClient) -> CGRect? {
        let selection = client.selectedRange()
        guard selection.location != NSNotFound, selection.location >= 0 else { return nil }
        return resolveCaretRect(cursorIndex: 0, maximumLookBack: 0,
                                rectForIndex: { client.lineRect(forCharacterIndex: $0) })
    }
}
