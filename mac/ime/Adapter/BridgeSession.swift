// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// CONTRACT FILE. What the adapter needs of the engine, as plain Swift values and one
// protocol, so that tests drive the adapter with a fake and the adapter never imports the C++
// bridge. The real implementation, `BridgeBackedSession` (App/), wraps ZYBSession from
// mac/bridge/ZhiyiBridge.h and converts its answers into the types below one to one.
//
// Everything here is for the main thread. Nothing in this file imports AppKit,
// InputMethodKit or ZhiyiBridge.

import CoreGraphics
import Foundation

// MARK: - Answers

/// cxxime::IPCStatus.
enum EngineStatus: Int, Equatable, Sendable {
    case ok = 0
    /// No such session: create one and send the key again (once).
    case invalidSession = 2
    case engineNotInitialized = 100
    /// The engine could not use the key, or its answer was not valid text. A key rejected while a
    /// composition is open is answered so too, and is eaten.
    case processFailed = 101
    /// A click on a page that is not the one shown any more; `page` is the current one.
    case staleCandidate = 102
}

/// cxxime::ProcessResult.
enum EngineResult: Int, Equatable, Sendable {
    case accepted = 0
    case rejected = 1
    case committed = 2
    case candidateSelected = 3
    /// The engine switched the shape / punctuation already; the key must still be eaten by the
    /// shell when `KeyOutput.eaten` is false (mac/core leaves them uneaten outside a
    /// composition). The adapter eats a key down with these results. It must NOT call
    /// toggleFullShape / togglePunctuation: that would switch back.
    case toggleShape = 4
    case togglePunct = 5
    case switchInputMode = 6
    case inputModeShortcutHandled = 7
    case toggleEnglishStyle = 8
    case cycleInputStyle = 9
    case commitTranslation = 10
}

enum InputMode: Int, Equatable, Sendable {
    case pinyin = 0
    case wubi = 1
    case mixed = 2
}

/// cxxime::PinyinStyle. Raw value 1 (initials only) was retired in Windows 1.8.3 (#79): the
/// engine reads it as full pinyin, and so does the conversion of an answer (BridgeBackedSession).
enum PinyinStyle: Int, Equatable, Sendable {
    case full = 0
    case shuangpin = 2
}

/// The switch states (cxxime::ImeStatus), shared by every session of the process.
struct ImeStatus: Equatable, Sendable {
    var chineseMode = true
    var capsLock = false
    var fullShape = false
    var chinesePunct = true
    /// English mode style: word completion (true) or letter by letter.
    var englishWords = true
    var inputMode = InputMode.pinyin
    var pinyinStyle = PinyinStyle.full
    /// 0 Microsoft, 1 Xiaohe, 2 Ziranma, 3 Sogou, 4 Smart ABC, 5 Shoudao, 7 an imported scheme.
    var shuangpinScheme = 1
    /// Issue #62: the Chinese typed is Traditional (`chineseMode` is true too).
    var traditional = false
    /// Issue #62: Traditional's method is zhuyin or 粵拼 (`inputMode` then says pinyin).
    var zhuyin = false
    var jyutping = false
    /// Issue #76 S11: with `inputMode` .wubi, the table typed with (`TableNumber`).
    var table = 0
    /// 混输 is typed (`chineseMode` is true too); its script is English when `mixedEnglish`,
    /// Traditional when `traditional`, else Simplified.
    var mixedTyping = false
    var mixedEnglish = false
    /// 混输 can be used (it is ticked or has a key, and its model is there): the menu lists it.
    var mixedReady = false
    var revision: UInt64 = 0

    init() {}

    /// The language shown: Simplified, Traditional, English or 混输 (ime_status_language).
    var language: Language {
        if mixedTyping { return .mixedTyping }
        if !chineseMode { return .english }
        return traditional ? .traditional : .simplified
    }
}

/// Issue #62: a language of the input method (cxxime::LanguageCommand; raw values are the same).
enum Language: UInt32, Equatable, Sendable {
    case simplified = 0
    case english = 1
    case traditional = 2
    /// 混输: Chinese and English in one line.
    case mixedTyping = 3
    /// The key of 混输 (`shortcuts.mixed`): into 混输, and from it back to the language before.
    case toggleMixed = 4
    /// The next ticked language, as a tapped Shift.
    case next = 0xFF
}

/// Traditional's methods that are not pinyin (SET_INPUT_STYLE bits 3 and 4).
enum TraditionalMethod: Int, Equatable, Sendable {
    case zhuyin = 1
    case jyutping = 2
}

/// Issue #76 S11: the numbers of cxxime::kStatusTableMethods (ImeStatus.table).
enum TableNumber {
    static let wubi = 0
    static let cangjie5 = 1
    static let cangjie3 = 2
    static let quick3 = 3
    static let array30 = 4
    /// The numbers setTraditionalTable takes are below this.
    static let count = 5
    /// An imported table.
    static let imported = 5
}

/// A composition as setMarkedText wants it. Every offset is in UTF-16 code units into `text`
/// (what NSRange uses). `convertedPrefix <= cursor`, `convertedPrefix <= focusedStart <=
/// focusedEnd <= text.utf16.count`.
struct PreeditUnits: Equatable, Sendable {
    var text = ""
    var cursor = 0
    /// The part already converted to words (the first segments of a segmented selection).
    var convertedPrefix = 0
    /// The segment the candidates are for.
    var focusedStart = 0
    var focusedEnd = 0
    /// Aux codes: units at the end of `text` that are the lead key and letters.
    var auxSuffix = 0
    /// Issue #64: the typed keys the highlighted candidate reads as other letters (the typos it
    /// corrects), drawn faded, in order. One is kept only when `convertedPrefix <= begin < end <=
    /// text.utf16.count - auxSuffix`.
    var correctedKeys: [KeyRange] = []

    init() {}

    init(text: String, cursor: Int, convertedPrefix: Int = 0, focusedStart: Int = 0,
         focusedEnd: Int = 0, auxSuffix: Int = 0, correctedKeys: [KeyRange] = []) {
        self.text = text
        self.cursor = cursor
        self.convertedPrefix = convertedPrefix
        self.focusedStart = focusedStart
        self.focusedEnd = focusedEnd
        self.auxSuffix = auxSuffix
        self.correctedKeys = correctedKeys
    }
}

/// The page the window shows, with the page numbers of the engine's answer.
struct CandidatePage: Equatable, Sendable {
    /// Items, highlighted index (-1: none), page offset and extent: the types of
    /// mac/candidate/Sources/Layout/CandidateModels.swift, which is what the window takes.
    var input = CandidatePageInput()
    var pageCurrent = 1
    var pageTotal = 1
    /// V mode: a., b., c. labels.
    var letterLabels = false

    init() {}
}

/// cxxime::kVoice*: voice input of one session.
enum VoiceState: UInt32, Equatable, Sendable {
    case idle = 0
    case listening = 1
    case recognizing = 2
    /// The text is ready: shown as marked text.
    case done = 3
    /// Ready, and it goes in at once (a pause ended the recording).
    case doneCommit = 4
}

/// What `takeVoiceStatus` found: the text, once, with one of the two "done" states.
struct VoiceStatus: Equatable, Sendable {
    var state = VoiceState.idle
    var text = ""

    init() {}

    init(state: VoiceState, text: String = "") {
        self.state = state
        self.text = text
    }
}

/// The decoded answer to a key, a click, and every other request that can change the composition
/// (ZYBKeyResult). A failed call is `status != .ok`, `eaten == false` and everything else empty.
struct KeyOutput: Equatable, Sendable {
    var status = EngineStatus.invalidSession
    var result = EngineResult.rejected
    /// Key down: the application must not get this key (mac/core's rule; see `EngineResult`
    /// for the two toggles the adapter adds).
    var eaten = false
    /// The engine used the key although it committed nothing (a mode switch, Esc closing the next
    /// words).
    var keyHandled = false
    /// Key up: the key up is handled.
    var keyUpHandled = false
    /// Text to insert, new lines as "\n"; empty when none. Applied before the preedit, in the same
    /// step.
    var commitText = ""
    /// A composition is open.
    var composing = false
    /// No composition, the page holds the words that may follow the last commit.
    var predicting = false
    /// With the syllable boundaries the engine marks (an apostrophe between pinyin syllables).
    var displayPreedit = PreeditUnits()
    /// Without them after the converted prefix: what stays in the field if the application ends
    /// the composition.
    var logicalPreedit = PreeditUnits()
    var hasSyllableBoundaries = false
    /// The aux codes match no candidate: nothing is highlighted, Enter commits the typed text.
    var auxError = false
    /// PR #88: nothing to offer but the text typed (English begun by Shift+letter without a
    /// word that fits, Zhuyin while its window is shut). No candidate window while the marked text shows the typing.
    var compositionOnly = false
    var page = CandidatePage()
    /// To send back with a click on a candidate of this page.
    var candidateRevision: UInt64 = 0
    var imeStatus = ImeStatus()
    /// Voice input of the session after this key; idle without voice input.
    var voiceState = VoiceState.idle
    /// Issue #63: where the caret goes after `commitText` is inserted, in UTF-16 units: -1 back
    /// between a pair of symbols just committed, 1 over a closing symbol right after the caret
    /// (with no commit: the key typed that symbol again). Checked by the bridge as the Windows
    /// text service checks it: 0 while composing, else 1 or `-commitText.utf16.count <=
    /// caretShift < 0`.
    var caretShift = 0
    /// Issue #69: the session's expanded panel after this request (the layout type the window
    /// draws, mac/candidate/Sources/Layout/ExpandedPanel.swift); nil when the panel is off for the
    /// session or nothing is composed.
    var expanded: ExpandedPanelInput?
    /// The line of 混输 being typed, or the sentence whose words are edited (issue #103, in every
    /// method), for the window; nil when none is open.
    var mixed: CandidateMixedView?
    /// Issue #103: the preedit is a sentence whose words are being edited: the marked text shows it as
    /// it is, never the highlighted candidate, its focused part as the marked word. Zhuyin says so
    /// also with no word marked.
    var sentence = false

    init() {}
}

/// The answer of a request that changes only the switch states.
struct StatusOutput: Equatable, Sendable {
    var status = EngineStatus.invalidSession
    var imeStatus = ImeStatus()
    /// Issue #115: what was being typed, put in because another method was chosen
    /// (`switchInputMode`, `setPinyinStyle`, `setTraditionalMethod`, `setTraditionalTable`): to be
    /// applied as a key's answer. nil: nothing goes in.
    var committed: KeyOutput?

    init() {}
}

// MARK: - Requests

/// The modifier bits of cxxime::KeyEvent::modifiers. No Command bit: the engine does not know it.
struct EngineModifiers: OptionSet, Equatable, Sendable {
    let rawValue: UInt32
    static let shift = EngineModifiers(rawValue: 0x01)
    static let control = EngineModifiers(rawValue: 0x02)
    static let alt = EngineModifiers(rawValue: 0x04)  // Option
    /// The state of the lock (after the key, for a VK_CAPITAL event).
    static let capsLock = EngineModifiers(rawValue: 0x08)
}

/// Issue #63: what the shell read of the text around the caret with a key (cxxime::CaretText,
/// ZYBCaretText). The characters on either side of the caret, or of the marked text while
/// composing: a UTF-16 unit, or (`beforeOnly`) a whole code point; 0 for the start or the end of
/// the text. All zero: nothing read.
struct CaretText: Equatable, Sendable {
    /// Both neighbours were read and the caret can be moved in this client: the engine may pair a
    /// symbol (punctuation.auto_pair).
    var readable = false
    /// Only `before` is known (engine.auto_space: a space before an English word); never pairs.
    var beforeOnly = false
    var before: UInt32 = 0
    var after: UInt32 = 0

    init(readable: Bool = false, beforeOnly: Bool = false, before: UInt32 = 0, after: UInt32 = 0) {
        self.readable = readable
        self.beforeOnly = beforeOnly
        self.before = before
        self.after = after
    }
}

/// One key as the engine takes it (the arguments of ZYBSession.processKey).
struct EngineKey: Equatable, Sendable {
    /// A Windows virtual-key code (KeyMap).
    var virtualKey: UInt32
    var modifiers: EngineModifiers = []
    var isKeyUp = false
    /// The key is held and this is its auto-repeat (key downs only): the key of 混输 switches once.
    var isRepeat = false
    /// The candidate window is on screen and shows `visibleCandidateCount` candidates (0 with the
    /// window shown: not measured yet; a page of candidates counts it as one, next words do not).
    var candidateWindowVisible = false
    var visibleCandidateCount = 0
    /// The adapter has marked text open for this client now.
    var wasComposing = false
    /// What was read around the caret for this key (key downs only).
    var caret = CaretText()
    /// Issue #69: the window draws the expanded panel, so Down may open it. Set on every key down
    /// when `CandidateWindow.supportsExpandedPanel`; never on a key up (the engine ignores it
    /// there).
    var expandSupported = false
    /// The input box was asked for this word and is not private: the engine's diagnostic log may
    /// say what was typed.
    var typedMayBeLogged = false

    init(virtualKey: UInt32, modifiers: EngineModifiers = [], isKeyUp: Bool = false) {
        self.virtualKey = virtualKey
        self.modifiers = modifiers
        self.isKeyUp = isKeyUp
    }
}

/// The commands of the input method's menu (cxxime::ImeMenuCommand; raw values are the same).
enum MenuCommand: Int, Equatable, Sendable {
    case pinyin = 1
    case wubi = 2
    case settings = 6
    case about = 7
    case chinese = 8
    case english = 9
    // 10 was initials-only pinyin, retired in Windows 1.8.3 (#79).
    case englishWords = 11
    case chinesePunct = 12
    case fullShape = 13
    case exit = 14
    case shuangpin = 15
    case englishPunct = 16
    case halfShape = 17
    /// Issue #62: Traditional Chinese.
    case traditional = 18
    /// English mode: letter by letter (with `englishWords` a choice of one).
    case englishLetters = 19
    /// Traditional's methods (issue #62 Z7 / J4).
    case zhuyin = 20
    case jyutping = 21
    /// Traditional's built-in tables (issue #76 S11); `wubi` in Traditional is its Wubi 86.
    case cangjie5 = 22
    case cangjie3 = 23
    case quick3 = 24
    case array30 = 25
    case mixedTyping = 26

    /// The table number of a table command (ime_menu_table_number); nil for the others.
    var tableNumber: Int? {
        switch self {
        case .wubi: return TableNumber.wubi
        case .cangjie5: return TableNumber.cangjie5
        case .cangjie3: return TableNumber.cangjie3
        case .quick3: return TableNumber.quick3
        case .array30: return TableNumber.array30
        default: return nil
        }
    }

    /// Whether the item is checked for `status` (ime_menu_command_checked): the language shown,
    /// the method in use, the English style, punctuation and width.
    func isChecked(in status: ImeStatus) -> Bool {
        // Zhuyin and 粵拼 type on full pinyin's style: only their own item is checked.
        let pinyin = status.inputMode == .pinyin && !status.zhuyin && !status.jyutping
        switch self {
        case .chinese: return status.language == .simplified
        case .english: return status.language == .english
        case .traditional: return status.language == .traditional
        case .mixedTyping: return status.language == .mixedTyping
        case .pinyin: return pinyin && status.pinyinStyle == .full
        case .shuangpin: return pinyin && status.pinyinStyle == .shuangpin
        case .zhuyin: return status.zhuyin
        case .jyutping: return status.jyutping
        case .wubi, .cangjie5, .cangjie3, .quick3, .array30:
            return status.inputMode == .wubi && status.table == tableNumber
        case .englishWords: return status.englishWords
        case .englishLetters: return !status.englishWords
        case .chinesePunct: return status.chinesePunct
        case .englishPunct: return !status.chinesePunct
        case .halfShape: return !status.fullShape
        case .fullShape: return status.fullShape
        case .settings, .about, .exit: return false
        }
    }
}

// MARK: - The session

/// What the adapter needs of one engine session (ZYBSession). All calls are for the main thread
/// and none of them waits for long work. After `end()` every call answers
/// `status == .invalidSession`.
@MainActor
protocol BridgeSession: AnyObject {
    var sessionID: UInt32 { get }

    /// The engine has a better page for this session now (never called from inside another
    /// call of the session; the adapter answers with `refreshCandidates()`).
    var candidatesDidChange: (@MainActor () -> Void)? { get set }

    func processKey(_ key: EngineKey) -> KeyOutput
    /// A click on candidate `index` (position on the page) of the page with `revision`.
    func selectCandidate(index: Int, revision: UInt64) -> KeyOutput
    /// Issue #69: a click on a cell of the expanded panel: its global index
    /// (`ExpandedPanelInput.firstIndex` + its position), `revision` the panel's candidate revision.
    func selectGlobalCandidate(index: Int, revision: UInt64) -> KeyOutput
    /// Issue #69: the panel's button or a wheel step on it, with the window's state as for a key.
    /// `.processFailed` and nothing changes when nothing is composed.
    func expandedPanel(_ action: ExpandedPanelAction, candidateWindowVisible: Bool,
                       visibleCandidateCount: Int, expandSupported: Bool) -> KeyOutput
    /// The engine commits what the window highlights (not the raw letters) or drops it; the output
    /// carries the text.
    func commitComposition() -> KeyOutput
    /// Drops what was typed without committing or learning it.
    func clearComposition() -> KeyOutput
    func focusIn() -> KeyOutput
    func focusOut() -> KeyOutput
    func refreshCandidates() -> KeyOutput

    /// An open composition is committed as typed (the output carries it).
    func setChineseMode(_ chinese: Bool) -> KeyOutput
    /// Issue #62 (SET_LANGUAGE): a language, or the next ticked one. An open composition is
    /// committed as typed (the output carries it). One not ticked changes nothing.
    func setLanguage(_ language: Language) -> KeyOutput
    func status() -> StatusOutput
    func toggleChinese() -> StatusOutput
    func toggleFullShape() -> StatusOutput
    func togglePunctuation() -> StatusOutput
    func switchInputMode(_ mode: InputMode) -> StatusOutput
    func setPinyinStyle(_ style: PinyinStyle) -> StatusOutput
    func setEnglishWords(_ wordCompletion: Bool) -> StatusOutput
    /// Issue #62: Traditional's zhuyin or 粵拼.
    func setTraditionalMethod(_ method: TraditionalMethod) -> StatusOutput
    /// Issue #76 S11: Traditional's table method (`TableNumber`).
    func setTraditionalTable(_ table: Int) -> StatusOutput
    func syncCapsLock(_ on: Bool) -> StatusOutput
    /// Issue #98: the shell ran a shortcut or took a click itself while a modifier was held: that
    /// modifier is no tapped one (`shortcuts.select_second_third`, the switch keys).
    func noteShortcut()

    /// Issue #134: the application the input goes to, by its bundle identifier (nil: not known), before
    /// the first key or status of its input box. The engine keeps a hash of it, and only while
    /// `languages.memory_scope` is "app". The states may be others afterwards.
    func setApplicationIdentifier(_ applicationIdentifier: String?)
    /// `textRead`: the text was read (it replaces the context); false with `newInputBox`: another
    /// input box that could not be read.
    @discardableResult
    func setContext(_ textBeforeCaret: String, textRead: Bool, newInputBox: Bool) -> Bool
    /// The text after the caret or the selection, right after `setContext` (which forgets the one
    /// before). Never from a private box.
    @discardableResult
    func setTextAfterCaret(_ text: String) -> Bool
    @discardableResult
    func setInputTarget(app: String, windowTitle: String) -> Bool
    /// True: the input box is private (a password field); false: another box that is not private
    /// (mac/ime/README.md, "Secure input").
    @discardableResult
    func setPrivateInput(_ isPrivate: Bool) -> Bool
    /// Whether a model plugin may be given anything of the session; false until told, and false
    /// for a terminal. Told before the first context report.
    @discardableResult
    func setPluginsAllowed(_ allowed: Bool) -> Bool

    /// Voice input (docs/voice-input.md). Where the session's recording is, and when done its
    /// text, once. `textInBox` (`voice.text_in_box`, issue #117): the text while speaking is shown in
    /// the input box, so the answer has the whole of it and the voice bar does not show it.
    func takeVoiceStatus(textInBox: Bool) -> VoiceStatus
    /// Drops the session's recording or its untaken text.
    func cancelVoice()
    /// Where the caret is (screen coordinates, zeros when unknown) and the level of the client's
    /// window, for the voice bar.
    func setVoiceAnchor(_ caret: CGRect, clientWindowLevel: Int)

    /// 改错 (Correction.swift). Opens its window for `text`, or with why there is none. The box was
    /// reported before: one that was not counts as private. `textRect`: zeros when unknown.
    func beginCorrection(read: CorrectionRead, text: String, textBefore: String, textRect: CGRect,
                         clientWindowLevel: Int)
    /// Where the last sentence of the text before the caret begins (UTF-16 units); its length: there
    /// is none.
    func startOfLastSentence(in textBeforeCaret: String) -> Int
    /// This session's window is open.
    var correctionOpen: Bool { get }
    /// VK_RETURN, VK_ESCAPE, VK_LEFT, VK_RIGHT, VK_SPACE or '1'...'9'.
    func correctionKey(_ virtualKey: UInt32) -> CorrectionAnswer
    /// The changes that are on, in order.
    func correctionEdits() -> [CorrectionEdit]
    func correctionWritten(_ result: CorrectionWrite)
    /// False: none was open.
    @discardableResult
    func closeCorrection() -> Bool
    /// Replace was clicked in the window (never called from inside a call of the session).
    var correctionApplyRequested: (@MainActor () -> Void)? { get set }

    func end()
}

/// A session without voice input.
extension BridgeSession {
    func takeVoiceStatus(textInBox: Bool) -> VoiceStatus { VoiceStatus() }
    func cancelVoice() {}
    func setVoiceAnchor(_ caret: CGRect, clientWindowLevel: Int) {}
}

/// A session that hears of no shortcut of the shell's.
extension BridgeSession {
    func noteShortcut() {}
}

/// A session whose states are the same in every application.
extension BridgeSession {
    func setApplicationIdentifier(_ applicationIdentifier: String?) {}
}

/// A session without 高级模型.
extension BridgeSession {
    @discardableResult
    func setTextAfterCaret(_ text: String) -> Bool { false }
    func beginCorrection(read: CorrectionRead, text: String, textBefore: String, textRect: CGRect,
                         clientWindowLevel: Int) {}
    func startOfLastSentence(in textBeforeCaret: String) -> Int { 0 }
    var correctionOpen: Bool { false }
    func correctionKey(_ virtualKey: UInt32) -> CorrectionAnswer { .none }
    func correctionEdits() -> [CorrectionEdit] { [] }
    func correctionWritten(_ result: CorrectionWrite) {}
    @discardableResult
    func closeCorrection() -> Bool { false }
    var correctionApplyRequested: (@MainActor () -> Void)? {
        get { nil }
        set {}
    }
}

/// Makes a session when the adapter needs one (the first key, or after `.invalidSession`). nil
/// when the engine is not running.
typealias BridgeSessionFactory = @MainActor () -> BridgeSession?
