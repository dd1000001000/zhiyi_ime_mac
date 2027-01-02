// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// `--headless-typing`: the real engine and the real InputAdapter, with a fake text field, a
// recording candidate window and a recording indicator instead of AppKit and InputMethodKit. For the
// integration step: it runs the adapter over the bundled dictionaries without a window server
// session, an application or an installed input method.
//
// Input, standard input or `--cases FILE`: one case per line, empty lines and lines starting with
// `#` skipped. Printable ASCII is typed as on a US keyboard (capitals and shifted symbols hold
// Shift); everything else is in braces:
//   {space} {enter} {bs} {esc} {tab} {del} {left} {right} {up} {down} {home} {end} {pgup} {pgdn}
//   {shift} {rshift} {ctrl} {rctrl} {alt}   a modifier pressed and released alone (flagsChanged)
//   {caps}                                   Caps Lock changed
//   {kp0}..{kp9} {kpenter} {kp.} {kp+} {kp-} {kp*} {kp/} {kp=} {kpclear}   keypad keys (numericPad flag)
//   {f1}..{f12} {help} {eisu} {kana}         function keys and keys with no virtual key
//   {NAME*N}                                 one press of a key, then N-1 autorepeat events ({pgdn*3}).
//                                            Every {NAME} is a new press, the key released before it:
//                                            {up*3} is Up held, {up}{up}{up} pressed three times
//   {ctrl+;} {ctrl+space} {shift+space} {ctrl+.} {alt+a} {shift+u}   a key with modifiers held
//   {option+left} {roption+right}            Option by its Mac name: option is alt, roption is ralt
//   {select:N}                               a click on the Nth candidate (from 1) of the window
//   {menu:NAME}                              a choice of the input method's menu: pinyin, wubi,
//                                            shuangpin, chinese, english, englishwords,
//                                            cpunct, epunct, full, half, and those of issue #62:
//                                            traditional, englishletters, zhuyin, jyutping,
//                                            cangjie5, cangjie3, quick3, array30, mixed (Traditional's
//                                            items do something only where the settings tick
//                                            Traditional and its data is there)
//   {wait:gloss}                             waits (at most 60 s, running the main run loop, as
//                                            the input method does between keys) until every row of
//                                            the window that holds a letter (Chinese characters
//                                            count; emoji and symbols get no translation, nor
//                                            do the letters as typed, issue #145) has one:
//                                            those of the offline translation model arrive late
//                                            (candidatesDidChange). A case whose rows do not get
//                                            theirs in time fails.
//   {idle:MS}                                runs the main run loop for MS milliseconds (at most
//                                            120000): the pause between two keys
//   {{                                       the key {
//   {hold:K} {release:K}   a modifier (shift, rctrl ...) down, and later up (flagsChanged)
//   {lose:K}               the modifier is released but no event says so (voice key checks)
//   {secure:on} {secure:off}   secure input (a password field somewhere)
//   {blur} {focus}         deactivateServer: and activateServer: of the controller
//   {commit}               commitComposition: (a click elsewhere, another input source)
//   {nomarked}             from here on the field keeps no marked text
//   {text:TEXT}            the field holds TEXT (any characters but a brace), the caret behind it
//   {caret:N}              the user clicks in the field: the caret is before unit N (UTF-16), what is
//                          marked stays marked
//   {mouse}                a mouse button is pressed somewhere (with {hold:shift}: Shift and a click)
//   {selectleft:N}         the N units (UTF-16) before the caret are selected; 0: none
//   {field:NAME}           from here on the field is: terminal, unreadable (gives no text) or
//                          readonly (does not take a replacement), nocaret (does not say where the
//                          caret is; the pointer is somewhere on the screen)
//                          (the session learns of a terminal at the next focus: {blur}{focus})
//   {app:ID}               the user goes to the application with this bundle identifier (issue #134): the
//                          field is left, and entered again as one of that application
//   {wait:mixed}           runs the main run loop until the line of 混输 is the same for 0.3 s
//                          and the model is there (at most 20 s; a slow answer: {idle:MS} before it)
//   {wait:correct}         runs the main run loop until 改错 shows its answer, or how the writing went (at most 60 s)
//   {click:replace} {click:close} {change:N}   clicks in the window of 改错, N from 1
// and, only in a run with voice input (mac/ime/Tests/voice, never the input method's own binary):
//   {voice:NAME}           told to the made-up microphone and system (Tests/voice/voice_world.h)
//   {wait:voice}           runs the main run loop until voice input is neither recording nor
//                          recognizing for the field (at most 20 s; else the case fails)
//   {wait:live}            runs the main run loop until the text is shown in the field while the
//                          user speaks (at most 5 s; else the case fails)
// Output: one JSON line per case with the state after its last key.
//   line, text (what the field holds, marked text included), marked (the marked text), composing,
//   caret, candidates, highlighted, window (visible), preedit_window, indicator (texts shown),
//   passed (the keys the adapter did not take: the application would get them), error,
//   comments (one per candidate: the hint the window shows in brackets after it, such as a Wubi
//   code or a pinyin hint; "" none; [] while the window is hidden), and of the
//   window (all four empty, page_buttons "none", while it is hidden):
//     labels        the label of every row ("1. 2. 3.", "a. b. c." in V mode)
//     page          "current/total" as the adapter gave them to the window
//     extent        what the engine knows after this page: exhausted, has_more, indeterminate
//     page_buttons  "none" when the window draws none, else "prev:on|off next:on|off"
//   labels and page_buttons are those of the window's own layout (mac/candidate/Sources/Layout)
//   with the default style, vertical, and a made-up text measurement.
//   Learning mode (docs/learning-mode.md), one entry per row, [] while the window is hidden:
//     glosses       the translation the engine gave with the candidate ("" none; U+001F between
//                   a part of speech label and the text, U+001E between senses)
//     drawn_glosses what that window layout draws after the candidate, with the style the case's
//                   settings give (style.layout, the font), the expanded panel included
//   panel           only while the window draws the expanded panel open (issue #69: horizontal
//                   layout, style.expand_on_down): "open: highlighted G TEXT, row R of K[+], bar N",
//                   G the global index of the highlight, R its row (0 the bar), K the rows known so
//                   far ("+": there are more), N the candidates on the bar
//   mixed           only while a line of 混输 is open or a sentence's words are edited (issue #103):
//                   keys, text (its words), groups, hint, notice, of the groups as text unsure, fixed
//                   and changed, and when there is one: focus (the marked word) and trouble (why the
//                   user's own model does not work)
//   corrected       only where the marked text has typed keys read as other letters (issue #64), each
//                   stretch of them: they are drawn faded
//   sentence        true, only while the words of a sentence are edited: the marked text shows them
//   correction      only while the window of 改错 is open: text, notice, changes ("1: 旧 → 新", with
//                   " (off)"), current (from 1; 0: none), row (its keys and words)
//   selection       the selected text of the field, when there is any
//   language        only of a case with {app:ID}: 中, 英, 繁 or 混, the language there at the end
//   and for a case with {wait:gloss}, of its last one:
//     before_wait   candidates, highlighted, page and glosses as they were when it started
//     wait_ms       how long it waited (not the same from run to run)
// Every case starts with a new adapter, an empty field and Chinese, half width, Chinese punctuation,
// full pinyin. A run with voice input adds voice_shown (the recognized text still marked),
// voice_active and what the made-up system reports; voice_live only while the text is shown in the
// field as the user speaks (voice.text_in_box).
// Nothing is read from or written to the user's data: the caller sets ZHIYI_HOME (as it must, see
// mac/ime/README.md).

import Foundation
import ZhiyiBridge

/// Voice input of a headless run: a made-up microphone, permission, recognizer and voice bar
/// (mac/ime/Tests/voice). `--headless-typing` of the input method's binary has none, and nothing
/// here can reach a real device.
@MainActor
protocol HeadlessVoice: AnyObject {
    var devices: ZYBVoiceDevices { get }
    /// Before the engine starts: the made-up 高级模型.
    func prepare(_ configuration: ZYBServiceConfiguration)
    /// The engine runs: its folders are known.
    func engineStarted()
    /// A {voice:NAME} or {secure:...} step; false: not understood, or it did not happen in time.
    func command(_ name: String) -> Bool
    func report() -> [String: Any]
    /// Before the engine stops: the made-up models have no answer on its way to it.
    func engineWillStop()
}

// MARK: - Fakes

@MainActor
private final class FieldClient: TextClient {
    var document: [UInt16] = []
    var marked: NSRange?
    /// The parts of the marked text drawn faded: keys read as other letters (issue #64).
    var corrected: [String] = []
    var caret = 0
    var secure = false
    var keepsMarked = true
    /// Selected before the caret.
    var selected = 0
    var isTerminal = false
    var isReadable = true
    var takesReplacements = true
    var tellsCaret = true
    var application = "headless.field"

    var bundleIdentifier: String? { isTerminal ? "com.apple.Terminal" : application }
    var clientIdentifier: String? { "headless-field-1" }
    var windowLevel: Int { 0 }
    var isSecureInputActive: Bool { secure }

    func selectedRange() -> NSRange { NSRange(location: caret - selected, length: selected) }
    func markedRange() -> NSRange { marked ?? NSRange(location: NSNotFound, length: 0) }

    func text(in range: NSRange) -> String? {
        guard isReadable, range.location >= 0, NSMaxRange(range) <= document.count else { return nil }
        return String(decoding: document[range.location..<NSMaxRange(range)], as: UTF16.self)
    }

    func lineRect(forCharacterIndex index: Int) -> CGRect? {
        !tellsCaret ? nil : CGRect(x: 100 + Double(index) * 14, y: 400, width: 1, height: 18)
    }

    func textRect(of range: NSRange) -> CGRect? {
        CGRect(x: 100 + Double(range.location) * 14, y: 400, width: Double(range.length) * 14, height: 18)
    }

    /// What is typed replaces the selection.
    private func dropSelection() {
        document.removeSubrange((caret - selected)..<caret)
        caret -= selected
        selected = 0
    }

    func insertText(_ text: String, replacementRange: NSRange) {
        let units = Array(text.utf16)
        if replacementRange.location != NSNotFound, replacementRange.location >= 0,
           NSMaxRange(replacementRange) <= document.count {
            // A given range (the adapter deletes a pair of symbols so; 改错 writes so).
            guard takesReplacements else { return }
            selected = 0
            document.replaceSubrange(replacementRange.location..<NSMaxRange(replacementRange), with: units)
            caret = replacementRange.location + units.count
        } else if let marked {
            document.replaceSubrange(marked.location..<NSMaxRange(marked), with: units)
            caret = marked.location + units.count
        } else {
            dropSelection()
            document.insert(contentsOf: units, at: caret)
            caret += units.count
        }
        marked = nil
    }

    func setMarkedText(_ text: MarkedText, replacementRange: NSRange) {
        guard keepsMarked else { return }
        let units = Array(text.text.utf16)
        let start: Int
        if let marked {
            document.replaceSubrange(marked.location..<NSMaxRange(marked), with: units)
            start = marked.location
        } else {
            dropSelection()
            document.insert(contentsOf: units, at: caret)
            start = caret
        }
        marked = NSRange(location: start, length: units.count)
        corrected = text.segments.filter { $0.style == .corrected }
            .map { String(decoding: units[$0.range.location..<NSMaxRange($0.range)], as: UTF16.self) }
        caret = start + min(max(text.cursor, 0), units.count)
    }

    func clearMarkedText() {
        if let marked {
            document.removeSubrange(marked.location..<NSMaxRange(marked))
            caret = marked.location
        }
        marked = nil
    }

    var documentLength: Int? { document.count }

    func retype(_ text: String, endingAt location: Int) -> Bool { moveCaret(to: location) }

    /// Moved as asked, which an application may refuse (TextClient.moveCaret).
    func moveCaret(to location: Int) -> Bool {
        guard marked == nil, location >= 0, location <= document.count else { return false }
        caret = location
        selected = 0
        return true
    }

    var documentText: String { String(decoding: document, as: UTF16.self) }
    var markedText: String {
        guard let marked else { return "" }
        return String(decoding: document[marked.location..<NSMaxRange(marked)], as: UTF16.self)
    }
}

@MainActor
private final class RecordingWindow: CandidateWindow {
    private(set) var visible = false
    private(set) var content: CandidateWindowContent?
    private var selectHandler: (@MainActor (Int) -> Void)?
    private var pageHandler: (@MainActor (CandidatePageDirection) -> Void)?
    private var globalHandler: (@MainActor (Int) -> Void)?
    private var panelHandler: (@MainActor (ExpandedPanelAction) -> Void)?
    private weak var owner: AnyObject?

    var isVisible: Bool { visible }
    /// As the real window: with the expanded panel open, the page's own row.
    var displayedCandidateCount: Int {
        guard let content else { return 0 }
        if let panel = content.expanded, panel.open { return panel.row0Count }
        return content.page.items.count
    }
    /// The panel is drawn by the real window (issue #69); its state is reported (`panel`).
    var supportsExpandedPanel: Bool { true }

    func update(_ content: CandidateWindowContent) { self.content = content }
    func show(caretRect: CGRect, clientWindowLevel: Int) { visible = true }
    func move(toCaretRect caretRect: CGRect) {}
    func hide() { visible = false }
    func resetPlacement() {}

    func setHandlers(owner: AnyObject, onCandidateSelected: @escaping @MainActor (Int) -> Void,
                     onPageRequested: @escaping @MainActor (CandidatePageDirection) -> Void,
                     onGlobalCandidateSelected: @escaping @MainActor (Int) -> Void,
                     onExpandedPanelAction: @escaping @MainActor (ExpandedPanelAction) -> Void) {
        self.owner = owner
        selectHandler = onCandidateSelected
        pageHandler = onPageRequested
        globalHandler = onGlobalCandidateSelected
        panelHandler = onExpandedPanelAction
    }

    func clearHandlers(owner: AnyObject) {
        guard self.owner === owner else { return }
        selectHandler = nil
        pageHandler = nil
        globalHandler = nil
        panelHandler = nil
    }

    func click(candidate index: Int) { selectHandler?(index) }
    /// A click on a cell of the open panel: its global index (the page's row goes as `click`).
    func click(globalCandidate index: Int) { globalHandler?(index) }
    func panel(_ action: ExpandedPanelAction) { panelHandler?(action) }
}

@MainActor
private final class RecordingIndicator: StatusIndicator {
    private(set) var shown: [String] = []
    func show(_ text: String, caretRect: CGRect, clientWindowLevel: Int) { shown.append(text) }
    func showLanguage(_ language: Language, caretRect: CGRect, clientWindowLevel: Int, duration: TimeInterval) {
        shown.append(LanguageNoticeLook.text(language))
    }
    func hide() {}
}

@MainActor
private final class RecordingCorrectionWindow: CorrectionWindow {
    private(set) var isVisible = false
    private(set) var content = CorrectionContent()
    var onToggle: ((Int) -> Void)?
    var onApply: (() -> Void)?
    var onClose: (() -> Void)?

    func open(at textRect: CGRect, windowLevel: Int) { content = CorrectionContent() }
    func show(_ content: CorrectionContent) {
        self.content = content
        isVisible = true
    }
    func hide() { isVisible = false }

    /// See the top of the file.
    var report: [String: Any] {
        [
            "text": content.shownText, "notice": content.notice, "current": content.current + 1,
            "changes": content.changesOn.enumerated().map { content.spoken(change: $0) + ($1 ? "" : " (off)") },
            "row": CorrectionRowPart.row(of: content).filter { !$0.key.isEmpty }
                .map { "\($0.key) \($0.label)".trimmingCharacters(in: .whitespaces) },
        ]
    }
}

/// The line of 混输 (see the top of the file).
private func mixedReport(_ line: CandidateMixedView) -> [String: Any] {
    let units = Array(line.text.utf16)
    func words(_ spans: [CandidateMixedView.Span]) -> [String] {
        spans.map { String(decoding: units[min($0.begin, units.count)..<min(max($0.begin, $0.end), units.count)], as: UTF16.self) }
    }
    var report: [String: Any] = ["keys": line.keys, "text": line.text, "groups": line.groups, "hint": "\(line.hint)",
            "notice": "\(line.notice)", "unsure": words(line.unsure), "fixed": words(line.fixed),
            "changed": words(line.changed)]
    if !line.focus.isEmpty { report["focus"] = words([line.focus])[0] }
    if !line.trouble.isEmpty { report["trouble"] = line.trouble }
    return report
}

// MARK: - What the window draws

/// Every character a square of the font's size: labels and page buttons do not depend on it.
private struct FixedMeasurer: TextMeasuring {
    func width(of text: String, font: FontSpec) -> CGFloat { CGFloat(text.count) * font.size }
    func lineHeight(of font: FontSpec) -> CGFloat { font.size }
}

/// The report of the window's labels and page buttons (see the top of the file). `content` is nil
/// when the window is hidden.
private func windowReport(_ content: CandidateWindowContent?) -> [String: String] {
    guard let content else { return ["labels": "", "page": "", "extent": "", "page_buttons": "none"] }
    let layout = calculateCandidateWindowLayout(
        CandidateWindowInput(page: content.page, pageCurrent: content.pageCurrent,
                             pageTotal: content.pageTotal, preedit: content.preedit,
                             letterLabels: content.letterLabels),
        style: CandidateStyle(), theme: Theme(), measurer: FixedMeasurer())
    let extent: String
    switch content.page.extent.state {
    case .exhausted: extent = "exhausted"
    case .hasMore: extent = "has_more"
    case .indeterminate: extent = "indeterminate"
    }
    func state(_ direction: CandidatePageDirection) -> String { layout.canPage(direction) ? "on" : "off" }
    return [
        "labels": layout.rows.map(\.label).joined(separator: " "),
        "page": "\(content.pageCurrent)/\(content.pageTotal)",
        "extent": extent,
        "page_buttons": layout.showsPageButtons ? "prev:\(state(.previous)) next:\(state(.next))" : "none",
    ]
}

/// The translations of the window's rows (see the top of the file).
private func glossReport(_ content: CandidateWindowContent?, style: CandidateStyle) -> [String: [String]] {
    guard let content else { return ["glosses": [], "drawn_glosses": []] }
    let layout = calculateCandidateWindowLayout(
        CandidateWindowInput(page: content.page, pageCurrent: content.pageCurrent,
                             pageTotal: content.pageTotal, preedit: content.preedit,
                             letterLabels: content.letterLabels, expanded: content.expanded),
        style: style, theme: Theme(), measurer: FixedMeasurer())
    return ["glosses": content.page.items.map(\.gloss), "drawn_glosses": layout.rows.map(\.gloss)]
}

/// The expanded panel (issue #69) when the window draws it open with the case's style (see the
/// top of the file); nil when it is closed or there is none.
private func panelReport(_ content: CandidateWindowContent?, style: CandidateStyle) -> String? {
    guard let content, let view = content.expanded else { return nil }
    let input = CandidateWindowInput(page: content.page, pageCurrent: content.pageCurrent,
                                     pageTotal: content.pageTotal, preedit: content.preedit,
                                     letterLabels: content.letterLabels, expanded: view)
    guard input.expandedPanelOpens(style) else { return nil }
    let at = view.highlighted - view.firstIndex
    let text = at >= 0 && at < view.cells.count ? view.cells[at].text : ""
    return "open: highlighted \(view.highlighted) \(text), row \(view.highlightRow) of \(view.knownRows)"
        + (view.hasMore ? "+" : "") + ", bar \(view.row0Count)"
}

// MARK: - Key scripts

private enum ScriptStep {
    case key(keyCode: UInt16, modifiers: [UInt16], label: String, repeats: Int)
    case modifierTap(UInt16)
    case capsLock
    case click(Int)
    case menu(MenuCommand)
    case waitForGlosses
    case idle(milliseconds: Int)
    case modifier(UInt16, down: Bool)
    case loseModifier(UInt16)
    case secure(Bool)
    case blur
    case focus
    case commit
    case noMarked
    case voice(String)
    case waitForVoice
    case waitForLiveText
    case text(String)
    case selectLeft(Int)
    case caret(Int)
    case mouse
    case field(String)
    case application(String)
    case waitForMixed
    case waitForCorrection
    case correctionReplace
    case correctionClose
    case correctionChange(Int)
}

private let menuCommands: [String: MenuCommand] = [
    "pinyin": .pinyin, "wubi": .wubi, "shuangpin": .shuangpin,
    "chinese": .chinese, "english": .english, "englishwords": .englishWords,
    "cpunct": .chinesePunct, "epunct": .englishPunct, "full": .fullShape, "half": .halfShape,
    "traditional": .traditional, "englishletters": .englishLetters, "zhuyin": .zhuyin,
    "jyutping": .jyutping, "cangjie5": .cangjie5, "cangjie3": .cangjie3, "quick3": .quick3,
    "array30": .array30, "mixed": .mixedTyping,
]

/// kVK codes by position on a US keyboard.
private let unshifted: [Character: UInt16] = [
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
    "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21,
    "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31,
    "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42,
    ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
]
private let shiftedSymbols: [Character: Character] = [
    "~": "`", "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8",
    "(": "9", ")": "0", "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'",
    "<": ",", ">": ".", "?": "/",
]
private let namedKeys: [String: UInt16] = [
    "space": 49, "enter": 36, "bs": 51, "esc": 53, "tab": 48, "del": 117, "left": 123, "right": 124,
    "down": 125, "up": 126, "home": 115, "end": 119, "pgup": 116, "pgdn": 121,
    // The numeric keypad (these keys carry the numericPad flag), function keys and keys with no VK.
    "kp0": 82, "kp1": 83, "kp2": 84, "kp3": 85, "kp4": 86, "kp5": 87, "kp6": 88, "kp7": 89, "kp8": 91,
    "kp9": 92, "kpenter": 76, "kp.": 65, "kp+": 69, "kp-": 78, "kp*": 67, "kp/": 75, "kp=": 81,
    "kpclear": 71,
    "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101,
    "f10": 109, "f11": 103, "f12": 111,
    "help": 114, "eisu": 102, "kana": 104,
]
private let keypadCodes: Set<UInt16> = [82, 83, 84, 85, 86, 87, 88, 89, 91, 92, 76, 65, 69, 78, 67, 75, 81, 71]
private let modifierKeyCodes: [String: UInt16] = [
    "shift": 56, "rshift": 60, "ctrl": 59, "rctrl": 62, "alt": 58, "ralt": 61, "cmd": 55, "rcmd": 54,
    "option": 58, "roption": 61,
]

/// The flags of a modifier key held (family bit and the device-dependent bit of the physical key).
private func heldFlags(forModifier keyCode: UInt16) -> ModifierFlags {
    switch keyCode {
    case 56: return [.shift, .leftShift]
    case 60: return [.shift, .rightShift]
    case 59: return [.control, .leftControl]
    case 62: return [.control, .rightControl]
    case 58: return [.option, .leftOption]
    case 61: return [.option, .rightOption]
    case 55: return [.command, .leftCommand]
    case 54: return [.command, .rightCommand]
    default: return []
    }
}

private func parseScript(_ line: String) -> [ScriptStep]? {
    var steps: [ScriptStep] = []
    let characters = Array(line)
    var index = 0
    while index < characters.count {
        let character = characters[index]
        if character == "{" {
            if index + 1 < characters.count, characters[index + 1] == "{" {
                steps.append(.key(keyCode: 33, modifiers: [56], label: "{", repeats: 0))
                index += 2
                continue
            }
            guard let close = characters[index...].firstIndex(of: "}") else { return nil }
            let written = String(characters[(index + 1)..<close])
            var name = written.lowercased()
            index = close + 1
            if name.hasPrefix("text:") {  // as it is written
                steps.append(.text(String(written.dropFirst(5))))
                continue
            }
            // `{name*N}`: one press, then N-1 autorepeat events of the same key (isRepeat).
            var repeats = 0
            if let star = name.lastIndex(of: "*"), star != name.startIndex,
               let count = Int(name[name.index(after: star)...]), count >= 1 {
                repeats = count - 1
                name = String(name[..<star])
            }
            if name == "caps" {
                steps.append(.capsLock)
            } else if name == "wait:gloss" {
                steps.append(.waitForGlosses)
            } else if name == "wait:mixed" {
                steps.append(.waitForMixed)
            } else if name == "wait:correct" {
                steps.append(.waitForCorrection)
            } else if name == "click:replace" {
                steps.append(.correctionReplace)
            } else if name == "click:close" {
                steps.append(.correctionClose)
            } else if name.hasPrefix("change:"), let number = Int(name.dropFirst(7)), number >= 1 {
                steps.append(.correctionChange(number - 1))
            } else if name.hasPrefix("selectleft:"), let number = Int(name.dropFirst(11)), number >= 0 {
                steps.append(.selectLeft(number))
            } else if name.hasPrefix("caret:"), let number = Int(name.dropFirst(6)), number >= 0 {
                steps.append(.caret(number))
            } else if name == "mouse" {
                steps.append(.mouse)
            } else if ["field:terminal", "field:unreadable", "field:readonly", "field:nocaret"].contains(name) {
                steps.append(.field(String(name.dropFirst(6))))
            } else if name.hasPrefix("app:"), name.count > 4 {  // as it is written
                steps.append(.application(String(written.dropFirst(4))))
            } else if name == "wait:voice" {
                steps.append(.waitForVoice)
            } else if name == "wait:live" {
                steps.append(.waitForLiveText)
            } else if name.hasPrefix("voice:hears:") {  // as it is written
                steps.append(.voice(String(written.dropFirst(6))))
            } else if name.hasPrefix("voice:") {
                steps.append(.voice(String(name.dropFirst(6))))
            } else if name == "secure:on" || name == "secure:off" {
                steps.append(.secure(name == "secure:on"))
            } else if name == "blur" {
                steps.append(.blur)
            } else if name == "focus" {
                steps.append(.focus)
            } else if name == "commit" {
                steps.append(.commit)
            } else if name == "nomarked" {
                steps.append(.noMarked)
            } else if name.hasPrefix("hold:"), let code = modifierKeyCodes[String(name.dropFirst(5))] {
                steps.append(.modifier(code, down: true))
            } else if name.hasPrefix("release:"), let code = modifierKeyCodes[String(name.dropFirst(8))] {
                steps.append(.modifier(code, down: false))
            } else if name.hasPrefix("lose:"), let code = modifierKeyCodes[String(name.dropFirst(5))] {
                steps.append(.loseModifier(code))
            } else if name.hasPrefix("idle:"), let time = Int(name.dropFirst(5)), (1...120_000).contains(time) {
                steps.append(.idle(milliseconds: time))
            } else if name.hasPrefix("select:"), let number = Int(name.dropFirst(7)), number >= 1 {
                steps.append(.click(number - 1))
            } else if name.hasPrefix("menu:"), let command = menuCommands[String(name.dropFirst(5))] {
                steps.append(.menu(command))
            } else if let modifier = modifierKeyCodes[name] {
                steps.append(.modifierTap(modifier))
            } else if let code = namedKeys[name] {
                steps.append(.key(keyCode: code, modifiers: [], label: name, repeats: repeats))
            } else if name.contains("+") {
                var parts = name.components(separatedBy: "+")
                let last = parts.removeLast()
                var modifiers: [UInt16] = []
                for part in parts {
                    guard let code = modifierKeyCodes[part] else { return nil }
                    modifiers.append(code)
                }
                let key: UInt16
                if let code = namedKeys[last] {
                    key = code
                } else if last.count == 1, let code = unshifted[Character(last)] {
                    key = code
                } else {
                    return nil
                }
                steps.append(.key(keyCode: key, modifiers: modifiers, label: name, repeats: repeats))
            } else {
                return nil
            }
            continue
        }
        index += 1
        if let code = unshifted[character] {
            steps.append(.key(keyCode: code, modifiers: [], label: String(character), repeats: 0))
        } else if character == " " {
            steps.append(.key(keyCode: 49, modifiers: [], label: "space", repeats: 0))
        } else if let base = shiftedSymbols[character], let code = unshifted[base] {
            steps.append(.key(keyCode: code, modifiers: [56], label: String(character), repeats: 0))
        } else if character.isLetter, character.isUppercase,
                  let code = unshifted[Character(character.lowercased())] {
            steps.append(.key(keyCode: code, modifiers: [56], label: String(character), repeats: 0))
        } else {
            return nil
        }
    }
    return steps
}

// MARK: - Runner

/// The modifier keys that are down now, whatever events said.
@MainActor
private final class Keyboard {
    var down: ModifierFlags = []
    var clicks: UInt32 = 0
}

@MainActor
enum HeadlessTyping {
    /// How many times the settings were applied (the notices of ServiceHost.onSettingsChange).
    private static var settingsApplied = 0

    /// Runs the main run loop until the settings were applied after `before`, at most `limit`
    /// seconds (nothing is applied when the menu choice changes nothing).
    private static func waitForSettings(after before: Int, limit: TimeInterval = 0.4) {
        let deadline = Date(timeIntervalSinceNow: limit)
        while settingsApplied == before, Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
        }
        if settingsApplied != before {  // a short extra turn: the engine applies after the notice
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
        }
    }

    /// {wait:gloss}: runs the main run loop, where the session's candidatesDidChange arrives, until
    /// every row of the visible window that holds a letter has a translation, at most `limit`
    /// seconds. Not the row of the letters as typed (`marked` without the marks between syllables).
    private static func waitForGlosses(_ window: RecordingWindow, marked: String, limit: TimeInterval = 60) -> Bool {
        let typed = marked.filter { $0 != "'" }
        func complete() -> Bool {
            guard window.visible, let items = window.content?.page.items, !items.isEmpty else { return false }
            return items.allSatisfy { !$0.gloss.isEmpty || $0.text == typed || !$0.text.contains(where: \.isLetter) }
        }
        let deadline = Date(timeIntervalSinceNow: limit)
        while !complete(), Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
        }
        return complete()
    }

    /// Runs the main run loop until `done`, at most `limit` seconds. False: not in time.
    private static func wait(_ limit: TimeInterval, until done: () -> Bool) -> Bool {
        let deadline = Date(timeIntervalSinceNow: limit)
        while !done(), Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
        }
        return done()
    }

    static func run(identity: Result<ProductIdentity, IdentityError>, dataDirectory: URL?,
                    voice: HeadlessVoice? = nil) -> Int32 {
        guard case .success(let identity) = identity else {
            if case .failure(let error) = identity {
                FileHandle.standardError.write(Data("headless-typing: \(error)\n".utf8))
            }
            return 1
        }
        guard ProcessInfo.processInfo.environment["ZHIYI_HOME"] != nil else {
            FileHandle.standardError.write(Data("headless-typing: set ZHIYI_HOME to a scratch folder\n".utf8))
            return 1
        }

        let arguments = CommandLine.arguments
        var input = ""
        if let index = arguments.firstIndex(of: "--cases"), index + 1 < arguments.count {
            guard let text = try? String(contentsOfFile: arguments[index + 1], encoding: .utf8) else {
                FileHandle.standardError.write(Data("headless-typing: cannot read the cases file\n".utf8))
                return 1
            }
            input = text
        } else {
            while let line = readLine(strippingNewline: false) { input += line }
        }

        let host = ServiceHost(identity: identity, dataDirectory: dataDirectory)
        host.voiceDevices = voice?.devices
        host.configureForTesting = { voice?.prepare($0) }
        let correction = RecordingCorrectionWindow()
        host.setCorrectionWindow(correction)
        guard host.start(backgroundWorkers: true) else {
            FileHandle.standardError.write(Data("headless-typing: the engine did not start\n".utf8))
            return 1
        }
        // A menu choice or the reset of a case is saved as a settings patch that the writer thread
        // applies some milliseconds later, and applying one rebuilds the engine's pipelines (an
        // open composition is kept when its letters still mean the same, dropped when they do not:
        // a mode switch; platform/README.md). The run waits for that notice, like a person who
        // clicks the menu and only then types.
        host.onSettingsChange = { _ in settingsApplied += 1 }
        voice?.engineStarted()
        var exitCode: Int32 = 0
        for rawLine in input.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(rawLine).trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if line.isEmpty || line.hasPrefix("#") { continue }
            let settings = host.appSettings(runtimeJSON: host.runtimeConfigJSON)
            let result = runCase(line, host: host, settings: settings.adapter, style: settings.style,
                                 voice: voice, correction: correction)
            if result["error"] != nil { exitCode = 2 }
            if let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]),
               let text = String(data: data, encoding: .utf8) {
                print(text)
            }
        }
        // Next to the engine's log on stderr: what it says after this line happened after the last
        // case. The process waits for a model load before it ends (ProcessExit), so "model loaded"
        // somewhere in the log does not say that the model was there while a case was typed.
        if ProcessInfo.processInfo.environment["ZHIYI_LOG_STDERR"] != nil {
            FileHandle.standardError.write(Data("headless-typing: the last case is answered\n".utf8))
        }
        voice?.engineWillStop()
        host.stop()
        return exitCode
    }

    /// The switch states (Chinese, width, punctuation) are shared by every session of the process, so
    /// a case that toggles one would change the next: every case starts from Chinese, half width,
    /// Chinese punctuation. A case left in Traditional (issue #62) or in 混输 goes back to Simplified first:
    /// Simplified's input mode and pinyin style are the ones put back.
    private static func resetSwitchStates(_ host: ServiceHost) {
        guard let session = host.makeSession() else { return }
        defer { session.end() }
        let first = session.status().imeStatus
        if first.traditional || first.mixedTyping { _ = session.setLanguage(.simplified) }
        let status = session.status().imeStatus
        let before = settingsApplied
        defer { if status.inputMode != .pinyin || status.pinyinStyle != .full { waitForSettings(after: before) } }
        if !status.chineseMode { _ = session.toggleChinese() }
        if status.fullShape { _ = session.toggleFullShape() }
        if !status.chinesePunct { _ = session.togglePunctuation() }
        if status.inputMode != .pinyin { _ = session.switchInputMode(.pinyin) }
        if status.pinyinStyle != .full { _ = session.setPinyinStyle(.full) }
    }

    private static func runCase(_ line: String, host: ServiceHost, settings: AdapterSettings,
                                style: CandidateStyle, voice: HeadlessVoice?,
                                correction: RecordingCorrectionWindow) -> [String: Any] {
        var result: [String: Any] = ["line": line]
        guard let steps = parseScript(line) else {
            result["error"] = "cannot parse the key script"
            return result
        }

        resetSwitchStates(host)
        let field = FieldClient()
        let window = RecordingWindow()
        let indicator = RecordingIndicator()
        let registry = ActiveAdapterRegistry()
        let keyboard = Keyboard()
        let adapter = InputAdapter(sessionFactory: { host.makeSession() }, window: window,
                                   indicator: indicator, registry: registry, settings: { settings },
                                   voiceKeys: host.makeVoiceKeys(),
                                   modifierState: { keyboard.down }, mouseClicks: { keyboard.clicks },
                                   pointer: { CGPoint(x: 300, y: 300) })
        adapter.activate(client: field)

        var passed: [String] = []
        var held: ModifierFlags = []
        var capsLock = false
        var visitsApplications = false

        func flagsChanged(_ keyCode: UInt16, down: Bool) {
            let bits = heldFlags(forModifier: keyCode)
            if down { held.formUnion(bits) } else { held.subtract(bits) }
            keyboard.down = held
            _ = adapter.handleFlagsChanged(ModifierEvent(keyCode: keyCode, flags: held), client: field)
        }

        for step in steps {
            switch step {
            case .modifierTap(let code):
                flagsChanged(code, down: true)
                flagsChanged(code, down: false)
            case .capsLock:
                capsLock.toggle()
                if capsLock { held.insert(.capsLock) } else { held.remove(.capsLock) }
                _ = adapter.handleFlagsChanged(ModifierEvent(keyCode: 57, flags: held), client: field)
            case .click(let index):
                window.click(candidate: index)
            case .modifier(let code, let down):
                flagsChanged(code, down: down)
            case .loseModifier(let code):
                held.subtract(heldFlags(forModifier: code))
                keyboard.down = held
            case .secure(let on):
                field.secure = on
                _ = voice?.command(on ? "secure:on" : "secure:off")
            case .blur:
                adapter.deactivate(client: field)
            case .focus:
                adapter.activate(client: field)
            case .commit:
                adapter.commitComposition(client: field)
            case .noMarked:
                field.keepsMarked = false
            case .voice(let name):
                if voice?.command(name) != true { result["error"] = "voice step failed: \(name)" }
            case .waitForVoice:
                let deadline = Date(timeIntervalSinceNow: 20)
                while adapter.isVoiceActive, Date() < deadline {
                    RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
                }
                if voice == nil || adapter.isVoiceActive { result["error"] = "voice input did not end" }
            case .waitForLiveText:
                if !wait(5, until: { adapter.liveVoiceText != nil }) { result["error"] = "no text while speaking" }
            case .text(let text):
                field.document = Array(text.utf16)
                field.caret = field.document.count
                field.selected = 0
            case .selectLeft(let count):
                field.selected = min(count, field.caret)
            case .caret(let location):
                field.caret = min(location, field.document.count)
                field.selected = 0
            case .mouse:
                keyboard.clicks += 1
            case .field(let name):
                switch name {
                case "terminal": field.isTerminal = true
                case "unreadable": field.isReadable = false
                case "nocaret": field.tellsCaret = false
                default: field.takesReplacements = false
                }
            case .application(let identifier):
                adapter.deactivate(client: field)
                field.application = identifier
                adapter.activate(client: field)
                visitsApplications = true
            case .waitForMixed:
                var last = window.content?.mixed
                var since = Date()
                let settled = wait(20) {
                    let now = window.content?.mixed
                    if now != last {
                        last = now
                        since = Date()
                    }
                    return Date().timeIntervalSince(since) >= 0.3 && now?.notice != .loading
                }
                if !settled || !window.visible || window.content?.mixed == nil { result["error"] = "no line of mixed typing" }
            case .waitForCorrection:
                let isSettled = { correction.isVisible && !correction.content.working && !adapter.isCheckingCorrection }
                _ = wait(60, until: isSettled)
                // The window is told from the main queue: what was sent before this block is shown after it.
                var isTold = false
                DispatchQueue.main.async { isTold = true }
                _ = wait(5) { isTold }
                if !wait(60, until: isSettled) {
                    result["error"] = "no answer in the correction window"
                }
            case .correctionReplace, .correctionClose, .correctionChange:
                if case .correctionReplace = step { correction.onApply?() }
                if case .correctionClose = step { correction.onClose?() }
                if case .correctionChange(let change) = step { correction.onToggle?(change) }
                _ = wait(0.1) { false }
            case .waitForGlosses:
                let content = window.visible ? window.content : nil
                result["before_wait"] = [
                    "candidates": content?.page.items.map(\.text) ?? [],
                    "glosses": content?.page.items.map(\.gloss) ?? [],
                    "highlighted": content?.page.highlighted ?? -1,
                    "page": content.map { "\($0.pageCurrent)/\($0.pageTotal)" } ?? "",
                ] as [String: Any]
                let started = Date()
                let complete = waitForGlosses(window, marked: field.markedText)
                result["wait_ms"] = Int(Date().timeIntervalSince(started) * 1000)
                if !complete { result["error"] = "not every row of the window got a translation" }
            case .idle(let milliseconds):
                let deadline = Date(timeIntervalSinceNow: Double(milliseconds) / 1000)
                while Date() < deadline {
                    RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
                }
            case .menu(let command):
                let before = settingsApplied
                adapter.performMenuCommand(command, client: field)
                waitForSettings(after: before, limit: 0.15)
            case .key(let code, let modifiers, let label, let repeats):
                for modifier in modifiers { flagsChanged(modifier, down: true) }
                var flags = held
                if keypadCodes.contains(code) { flags.insert(.numericPad) }
                let taken = adapter.handleKeyDown(KeyInput(keyCode: code, flags: flags), client: field)
                if !taken { passed.append(label) }
                for _ in 0..<repeats {
                    let again = adapter.handleKeyDown(KeyInput(keyCode: code, flags: flags, isRepeat: true), client: field)
                    if !again { passed.append(label + "(rep)") }
                }
                for modifier in modifiers.reversed() { flagsChanged(modifier, down: false) }
            }
        }

        result["text"] = field.documentText
        result["marked"] = field.markedText
        result["composing"] = adapter.isComposing
        result["caret"] = field.caret
        result["window"] = window.visible
        result["passed"] = passed
        result["indicator"] = indicator.shown
        if let content = window.content, window.visible {
            result["candidates"] = content.page.items.map(\.text)
            result["comments"] = content.page.items.map(\.comment)
            result["highlighted"] = content.page.highlighted
            result["preedit_window"] = content.preedit?.text ?? ""
        } else {
            result["candidates"] = [String]()
            result["comments"] = [String]()
        }
        for (key, value) in windowReport(window.visible ? window.content : nil) { result[key] = value }
        for (key, value) in glossReport(window.visible ? window.content : nil, style: style) { result[key] = value }
        if let panel = panelReport(window.visible ? window.content : nil, style: style) { result["panel"] = panel }
        if let line = window.content?.mixed, window.visible { result["mixed"] = mixedReport(line) }
        if adapter.isComposing, !field.corrected.isEmpty { result["corrected"] = field.corrected }
        if adapter.editsSentence { result["sentence"] = true }
        if adapter.isCorrecting {
            _ = wait(1) { correction.isVisible }  // it is shown from the main queue
            result["correction"] = correction.report
        }
        if visitsApplications, let status = adapter.menuStatus() {
            result["language"] = LanguageNoticeLook.text(status.language)
        }
        if field.selected > 0 { result["selection"] = field.text(in: field.selectedRange()) ?? "" }
        if let voice {
            result["voice_shown"] = adapter.shownVoiceText ?? ""
            result["voice_active"] = adapter.isVoiceActive
            if let live = adapter.liveVoiceText { result["voice_live"] = live }
            for (key, value) in voice.report() { result[key] = value }
        }
        adapter.close()
        _ = wait(1) { !correction.isVisible }
        return result
    }
}
