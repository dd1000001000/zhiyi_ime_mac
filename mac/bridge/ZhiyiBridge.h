// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Objective-C face of the engine, for the Swift side of the macOS input method (and, later,
// the settings program). Pure Objective-C: no C++ type appears here, so this header is imported
// by Swift through the module map next to it (`import ZhiyiBridge`, compile with `-I mac/bridge`)
// or by a bridging header. The implementation is Objective-C++ (mac/bridge/*.mm) over
// mac/core/process_key_dispatch.h and server/src/session_manager.h, linked into the same process.
//
// What this layer does and does not do
//  * It moves values. All the rules of what a key does, what the application gets and what is
//    shown are in the engine and in mac/core (the decoding of the Windows text service's
//    PROCESS_KEY handling); the rules of what the macOS shell does with an answer are in
//    mac/ime/Adapter. Nothing here decides anything about composition or marked text.
//  * Key codes are Windows virtual-key codes (the engine's own); the shell translates
//    NSEvent.keyCode before it calls (mac/ime/Adapter/KeyMap.swift).
//  * Strings are NSString; the engine's UTF-8 is converted here. Every offset into the
//    composition is in UTF-16 code units (what NSRange and setMarkedText use), never in bytes.
//  * C++ exceptions never leave this layer: every entry point catches them, logs the event (no
//    typed text) and answers with a failed status (a key result with status
//    ZYBStatusProcessFailed and eaten NO; a BOOL NO; a nil object where nullable).
//  * Objects handed out are immutable snapshots or live handles (ZYBService, ZYBSession) that
//    stay valid after the engine stops: after `stop` or `end` every call answers
//    ZYBStatusInvalidSession.
//
// Threads. Every method is for the main thread (the IMK thread; the classes are annotated
// @MainActor for Swift), one call at a time, except those marked "any thread". None of them waits
// for a dictionary reload, a settings write or a disk write: a key costs the engine's translation
// time and a few short locks (see server/src/session_manager.h, "Threads on macOS"). The only
// calls that may take long are `-startWithConfiguration:error:` (loads the dictionaries: some
// hundred ms) and `-stop` (flushes learning to disk, waits for a reload that is running): call
// them from the app's lifecycle code, never from a key handler.
//
// Ownership. Every object returned is autoreleased (+0); every block is copied and retained by
// the receiver. Blocks that the bridge calls are called on the main queue unless stated.
//
// Compile check: mac/bridge/check_header.sh (a trivial .m and a trivial Swift file).
#ifndef ZHIYI_BRIDGE_H_
#define ZHIYI_BRIDGE_H_

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// ---------------------------------------------------------------------------------------------
// Errors
// ---------------------------------------------------------------------------------------------

FOUNDATION_EXPORT NSErrorDomain const ZYBErrorDomain;

typedef NS_ERROR_ENUM(ZYBErrorDomain, ZYBErrorCode) {
    // `-startWithConfiguration:error:` on a service that runs, or a second service while one runs
    // in this process (the engine keeps process-wide paths).
    ZYBErrorAlreadyStarted = 1,
    // dataDirectory or userDataDirectory is empty, or the dictionaries are not in dataDirectory.
    ZYBErrorDataMissing = 2,
    // ConfigStore::initialize failed (default.json, the user's default.json or themes.json
    // cannot be read or is invalid). The NSError's localizedDescription names the file kind, not
    // a path with a user name.
    ZYBErrorConfigInvalid = 3,
    // SessionManager::initialize failed (a dictionary does not load).
    ZYBErrorEngineInitFailed = 4,
    // A worker thread (config writer, save worker) did not start.
    ZYBErrorWorkerStartFailed = 5,
    // An exception was caught; the engine is not running.
    ZYBErrorInternal = 6,
};

// What the Windows server's message box names for a start that failed (server/src/server_app.cc,
// ServerApp::initialize), in the userInfo of the NSError of -startWithConfiguration:error:. The
// error code that box shows with a settings file is the NSUnderlyingErrorKey's code.
typedef NS_ENUM(NSInteger, ZYBStartStep) {
    ZYBStartStepOther = 0,  // no box of its own on Windows: the description says what it is
    ZYBStartStepDefaultConfig = 1,
    ZYBStartStepUserConfig = 2,
    ZYBStartStepThemes = 3,
    ZYBStartStepConfig = 4,  // a settings file, which one is not known
    ZYBStartStepEngine = 5,  // the engine or its dictionaries
    ZYBStartStepConfigWriter = 6,
};
// An NSNumber holding a ZYBStartStep.
FOUNDATION_EXPORT NSErrorUserInfoKey const ZYBStartStepErrorKey;
// Issue #62: after a language or method switch, while the settings program is connected, the input
// method saves input_state.json and posts a distributed notification named its bundle identifier
// followed by this suffix (io.github.<...>.zhiyi.inputStateChanged), with no object and no
// payload: an open settings window reads input_state.json and the settings again.
FOUNDATION_EXPORT NSString *const ZYBInputStateChangedSuffix;
// An NSArray<NSString *> of the paths the box lists, in its order; empty for the other steps.
// A settings file: the package's default.json, the user's default.json, themes.json. The engine:
// the pinyin dictionary, the package's default.json, the data folder, the user data folder.
// They hold the user's name: for the screen, never for a log.
FOUNDATION_EXPORT NSErrorUserInfoKey const ZYBStartPathsErrorKey;

// ---------------------------------------------------------------------------------------------
// Constants (values of cxxime::* in shared/include/cxxime)
// ---------------------------------------------------------------------------------------------

// What the client (the Swift shell) can do, cxxime::kClientCapability*. Leaving a bit out
// silently turns a feature off; set each one only when the shell implements it.
typedef NS_OPTIONS(uint64_t, ZYBClientCapabilities) {
    ZYBClientCapabilitySegmentedSelection = 1ULL << 0,
    ZYBClientCapabilitySegmentedPreeditPresentation = 1ULL << 1,
    // The shell fetches the page again when `candidatesDidChange` fires. Needs the service
    // to run with `backgroundRefresh`; without it the bit is dropped.
    ZYBClientCapabilityCandidateRefresh = 1ULL << 2,
    // Voice input: the shell takes its text (-takeVoiceStatus). Dropped unless the service has
    // voice input (ZYBServiceConfiguration.voiceDevices, a build with ZHIYI_VOICE).
    ZYBClientCapabilityVoiceInput = 1ULL << 3,
    // The shell reads the voice key itself (ZYBVoiceKeys); without it the engine would. Dropped
    // as the bit above.
    ZYBClientCapabilityVoiceKey = 1ULL << 4,
    // After a commit the engine can answer with a page of next words (no composition).
    ZYBClientCapabilityNextWords = 1ULL << 5,
    // Aux codes (docs/aux-code.md): the shell takes ZYBPreedit.auxSuffix and
    // ZYBKeyResult.auxError. Without it the engine refuses a click while the codes match nothing.
    ZYBClientCapabilityAuxCode = 1ULL << 6,
    // Context longer than the pipe's 256 units (only recorded: in this process there is no pipe).
    ZYBClientCapabilityLongContext = 1ULL << 7,
    // Issue #69, the expanded candidate panel of the horizontal layout: set only when the shell's
    // candidate window draws the panel (ZYBKeyResult.expandedPanel) and sends its clicks
    // (-selectGlobalCandidateAtIndex:revision:), its button and its wheel steps
    // (-expandedPanelAction:...). Without it Down stays "next candidate".
    ZYBClientCapabilityExpandedPanel = 1ULL << 8,
    // Issue #87: the arrow keys move a highlight over shown next words and Space types it. The
    // shell then tells with every key whether its window shows them (candidateWindowVisible) and
    // draws a next-word page with ZYBCandidatePage.highlighted -1 without a highlight.
    ZYBClientCapabilityNextWordKeys = 1ULL << 9,
    // PR #88: the shell reads ZYBKeyResult.compositionOnly (nothing to offer but the text typed:
    // English begun by Shift+letter, Zhuyin while its window is shut) and then shows no candidate
    // window while the marked text shows the typing. Without it the flag is never set.
    ZYBClientCapabilityCompositionOnly = 1ULL << 10,
};

// Issue #69: cxxime::ExpandedPanelAction, what the panel's button or the wheel on it asks.
typedef NS_ENUM(uint32_t, ZYBExpandedPanelAction) {
    ZYBExpandedPanelActionOpen = 1,
    ZYBExpandedPanelActionClose = 2,
    ZYBExpandedPanelActionStepNext = 3,      // the highlight one candidate on (wheel down)
    ZYBExpandedPanelActionStepPrevious = 4,  // one back (wheel up)
};

// Issue #63: what the shell read of the text around the caret with a key (cxxime::CaretText).
typedef NS_OPTIONS(uint32_t, ZYBCaretTextFlags) {
    // Both neighbours were read (`before` and `after`): the engine may pair a symbol
    // (punctuation.auto_pair). Only where the shell can then move the caret back between the
    // pair, and never in secure input, a terminal or with text selected.
    ZYBCaretTextRead = 1u << 0,
    // Only `before` is known (engine.auto_space: a space before an English word); never pairs.
    ZYBCaretTextBeforeOnly = 1u << 1,
};
// The characters on either side of the caret (or of the marked text while composing): a UTF-16
// unit, or a whole code point taken from the text before the caret; 0 for the start or the end of
// the text. All zero (flags 0): nothing read.
typedef struct ZYBCaretText {
    ZYBCaretTextFlags flags;
    uint32_t before;
    uint32_t after;
} ZYBCaretText;

// The modifier bits of cxxime::KeyEvent::modifiers. There is no Command bit: the engine does not
// know Command, the shell never sends a key that has it down.
typedef NS_OPTIONS(uint32_t, ZYBKeyModifiers) {
    ZYBKeyModifierShift = 0x01,
    ZYBKeyModifierControl = 0x02,
    ZYBKeyModifierAlt = 0x04,  // Option
    // The state of the lock. Set it on every key (the engine follows a lock that was switched
    // while another program had the focus); on a VK_CAPITAL event it is the state after the key.
    ZYBKeyModifierCapsLock = 0x08,
};

// cxxime::IPCStatus.
typedef NS_ENUM(NSInteger, ZYBStatus) {
    ZYBStatusOK = 0,
    // No such session (it was ended, or the service stopped): create a session and send the
    // key again. The shell's adapter does this once per key.
    ZYBStatusInvalidSession = 2,
    ZYBStatusEngineNotInitialized = 100,
    // The engine could not use the key, or its answer was not valid text. The composition, if
    // any, is shown as the last answer left it; a key that was rejected while composing is also
    // answered with this status and is eaten (so shortcuts do not reach the application).
    ZYBStatusProcessFailed = 101,
    // A click on a page that is not the one shown any more: `page` of the result is the current
    // one.
    ZYBStatusStaleCandidate = 102,
};

// cxxime::ProcessResult (engine/include/cxxime/processor.h): what the engine did with the key.
typedef NS_ENUM(NSInteger, ZYBProcessResult) {
    ZYBProcessResultAccepted = 0,
    ZYBProcessResultRejected = 1,
    ZYBProcessResultCommitted = 2,
    ZYBProcessResultCandidateSelected = 3,
    // The engine already switched the state (the session applied it); the key still has to be
    // eaten by the shell: `eaten` is NO for these two outside a composition (see mac/core).
    ZYBProcessResultToggleShape = 4,
    ZYBProcessResultTogglePunct = 5,
    ZYBProcessResultSwitchInputMode = 6,
    ZYBProcessResultInputModeShortcutHandled = 7,
    ZYBProcessResultToggleEnglishStyle = 8,
    ZYBProcessResultCycleInputStyle = 9,
    ZYBProcessResultCommitTranslation = 10,
};

typedef NS_ENUM(NSInteger, ZYBInputMode) {
    ZYBInputModePinyin = 0,
    ZYBInputModeWubi = 1,
    ZYBInputModeMixed = 2,
};

typedef NS_ENUM(NSInteger, ZYBPinyinStyle) {
    ZYBPinyinStyleFull = 0,
    // Legacy: the initials style was removed in 1.8.3 (#79). The engine never reports it, and
    // -setPinyinStyle: with it sets full pinyin.
    ZYBPinyinStyleInitials = 1,
    ZYBPinyinStyleShuangpin = 2,
};

// cxxime::CandidateExtentState.
typedef NS_ENUM(NSInteger, ZYBCandidateExtentState) {
    ZYBCandidateExtentStateExhausted = 0,
    ZYBCandidateExtentStateHasMore = 1,
    ZYBCandidateExtentStateIndeterminate = 2,
};

// cxxime::ImeMenuCommand (shared/include/cxxime/ime_menu.h), the commands of the input method's
// menu. Raw values are the same as there.
typedef NS_ENUM(NSInteger, ZYBMenuCommand) {
    ZYBMenuCommandPinyin = 1,         // full pinyin
    ZYBMenuCommandWubi = 2,
    ZYBMenuCommandSettings = 6,       // not a state command: the shell opens the settings program
    ZYBMenuCommandAbout = 7,          // not a state command
    ZYBMenuCommandChinese = 8,
    ZYBMenuCommandEnglish = 9,
    ZYBMenuCommandPinyinInitials = 10,  // retired (#79): no longer in the menu
    ZYBMenuCommandEnglishWords = 11,  // English mode: word completion
    ZYBMenuCommandChinesePunct = 12,
    ZYBMenuCommandFullShape = 13,
    ZYBMenuCommandExit = 14,          // not a state command: the shell quits the process
    ZYBMenuCommandShuangpin = 15,
    ZYBMenuCommandEnglishPunct = 16,
    ZYBMenuCommandHalfShape = 17,
    // Issue #62: Traditional Chinese (listed once it is ticked and its data is installed).
    ZYBMenuCommandTraditional = 18,
    // English mode: letter by letter. With ZYBMenuCommandEnglishWords a choice of one.
    ZYBMenuCommandEnglishLetters = 19,
    // Traditional's methods (issue #62 Z7 / J4): -setTraditionalMethod:.
    ZYBMenuCommandZhuyin = 20,
    ZYBMenuCommandJyutping = 21,
    // Traditional's built-in tables (issue #76 S11): -setTraditionalTable: with
    // ZYBMenuCommandTableNumber; ZYBMenuCommandWubi in Traditional is its Wubi 86 (table 0).
    ZYBMenuCommandCangjie5 = 22,
    ZYBMenuCommandCangjie3 = 23,
    ZYBMenuCommandQuick3 = 24,
    ZYBMenuCommandArray30 = 25,
};

// Issue #62: cxxime::LanguageCommand, what -setLanguage: asks for.
typedef NS_ENUM(uint32_t, ZYBLanguage) {
    ZYBLanguageSimplified = 0,
    ZYBLanguageEnglish = 1,
    ZYBLanguageTraditional = 2,
    // The next ticked language, as a tapped Shift.
    ZYBLanguageNext = 0xFF,
};

// What -tickLanguage:write: found or did (SessionManager::LanguageTick).
typedef NS_ENUM(NSInteger, ZYBLanguageTick) {
    // The language is ticked (and Traditional's data usable): -setLanguage: switches.
    ZYBLanguageTickTicked = 0,
    // It was not ticked: the patch that ticks it is queued; -setLanguage: works once it is
    // applied (the settings-changed callback follows).
    ZYBLanguageTickQueued = 1,
    // Not ticked (asked without writing).
    ZYBLanguageTickNotTicked = 2,
    // Traditional's data is not installed (or did not open): nothing is written, nothing can
    // switch. Never for Simplified.
    ZYBLanguageTickNoData = 3,
    // Not saved: the session ended, the service has no settings writer, or the language is not
    // Simplified or Traditional.
    ZYBLanguageTickFailed = 4,
};

// Issue #62: Traditional's methods that are not pinyin (SET_INPUT_STYLE bits 3 and 4).
typedef NS_ENUM(NSInteger, ZYBTraditionalMethod) {
    ZYBTraditionalMethodZhuyin = 1,
    ZYBTraditionalMethodJyutping = 2,
};

// Issue #76 S11: cxxime::kStatusTableMethods, the tables ZYBImeStatus.table numbers: 0 Wubi 86
// (in either language), 1 Cangjie 5, 2 Cangjie 3, 3 Quick, 4 Array 30; 5 an imported table.
FOUNDATION_EXPORT const NSUInteger ZYBTableCount;     // 5: the numbers -setTraditionalTable: takes
FOUNDATION_EXPORT const NSUInteger ZYBTableImported;  // 5
// The table number of a table menu command (ime_menu_table_number): ZYBMenuCommandWubi 0,
// ZYBMenuCommandCangjie5 1 ... ZYBMenuCommandArray30 4; any other command ZYBTableImported.
FOUNDATION_EXPORT NSUInteger ZYBMenuCommandTableNumber(ZYBMenuCommand command)
    NS_SWIFT_NAME(menuTableNumber(_:));

// cxxime::kVoice* (shared/include/cxxime/ipc_protocol.h): voice input of one session.
typedef NS_ENUM(uint32_t, ZYBVoiceState) {
    ZYBVoiceStateIdle = 0,         // nothing (never started, dropped, or nothing heard)
    ZYBVoiceStateListening = 1,    // recording
    ZYBVoiceStateRecognizing = 2,  // turning it into text
    ZYBVoiceStateDone = 3,         // the text is ready: shown as marked text
    ZYBVoiceStateDoneCommit = 4,   // ready, and it goes in at once (a pause ended the recording)
};

// ---------------------------------------------------------------------------------------------
// Values (immutable snapshots; safe to keep and to hand to any thread)
// ---------------------------------------------------------------------------------------------

// What -takeVoiceStatus found.
NS_SWIFT_SENDABLE
@interface ZYBVoiceStatus : NSObject
@property (nonatomic, readonly) ZYBVoiceState state;
// The recognized text, @"" unless the state is one of the two "done" ones. Given once.
@property (nonatomic, copy, readonly) NSString *text;
- (instancetype)init NS_UNAVAILABLE;
@end

// The switch states (cxxime::ImeStatus), shared by every session of the process.
NS_SWIFT_SENDABLE
@interface ZYBImeStatus : NSObject
@property (nonatomic, readonly) BOOL chineseMode;
@property (nonatomic, readonly) BOOL capsLock;
@property (nonatomic, readonly) BOOL fullShape;
@property (nonatomic, readonly) BOOL chinesePunct;
// English mode style: word completion (YES) or letter by letter (NO).
@property (nonatomic, readonly) BOOL englishWords;
@property (nonatomic, readonly) ZYBInputMode inputMode;
@property (nonatomic, readonly) ZYBPinyinStyle pinyinStyle;
// 0 Microsoft, 1 Xiaohe, 2 Ziranma, 3 Sogou, 4 Smart ABC, 5 Shoudao, 7 an imported scheme.
@property (nonatomic, readonly) NSUInteger shuangpinScheme;
// Issue #62: the Chinese typed is Traditional (chineseMode is YES too).
@property (nonatomic, readonly) BOOL traditional;
// Issue #62: Traditional's method is zhuyin or 粵拼 (inputMode then says pinyin).
@property (nonatomic, readonly) BOOL zhuyin;
@property (nonatomic, readonly) BOOL jyutping;
// Issue #76 S11: with inputMode Wubi, the table typed with (ZYBTableCount numbering, or
// ZYBTableImported).
@property (nonatomic, readonly) NSUInteger table;
@property (nonatomic, readonly) uint64_t revision;
@property (nonatomic, readonly) uint32_t rawFlags;  // cxxime::ImeStatus::flags, for logs only
- (instancetype)init NS_UNAVAILABLE;
@end

// One candidate of the page.
NS_SWIFT_SENDABLE
@interface ZYBCandidate : NSObject
@property (nonatomic, copy, readonly) NSString *text;
// The hint shown after the text (the Wubi code, a pinyin hint); empty when none.
@property (nonatomic, copy, readonly) NSString *comment;
// The context model's (or a plugin's) pick, drawn with a star: the first candidate, or the second
// with laya.promote_position 2 when the engine's first word differs (issue #95).
@property (nonatomic, readonly) BOOL recommended;
@property (nonatomic, readonly) BOOL learned;
// Learning mode translation, encoded as in candidate_presentation.h (senses "label\x1Ftext"
// joined by "\x1E"); empty when none.
@property (nonatomic, copy, readonly) NSString *gloss;
- (instancetype)init NS_UNAVAILABLE;
@end

// The page the window shows (cxxime::CandidatePresentationPage as the dispatch code decodes it).
NS_SWIFT_SENDABLE
@interface ZYBCandidatePage : NSObject
@property (nonatomic, copy, readonly) NSArray<ZYBCandidate *> *items;  // at most 9 or so
// Index of the highlighted candidate in `items`, -1 when there is none (no candidates).
@property (nonatomic, readonly) NSInteger highlighted;
// Position of items[0] in the whole candidate list.
@property (nonatomic, readonly) NSInteger pageOffset;
// How much of the list the engine knows: knownCount, whether it may go on, whether it is
// complete (candidate.h CandidateExtent).
@property (nonatomic, readonly) NSInteger extentKnownCount;
@property (nonatomic, readonly) ZYBCandidateExtentState extentState;
@property (nonatomic, readonly) BOOL extentComplete;
// "Page n of N" as the window shows it (1 and 1 when unknown).
@property (nonatomic, readonly) NSUInteger pageCurrent;
@property (nonatomic, readonly) NSUInteger pageTotal;
// V mode: the candidates are labelled a, b, c ... instead of 1, 2, 3 ...
@property (nonatomic, readonly) BOOL letterLabels;
- (instancetype)init NS_UNAVAILABLE;
@end

// A composition as setMarkedText wants it. Offsets are UTF-16 code units into `text`;
// 0 <= convertedPrefix <= cursor <= text.length, convertedPrefix <= focusedStart <=
// focusedEnd <= text.length (checked by the engine's answer decoding; an answer that fails
// the checks is a ZYBStatusProcessFailed result with no preedit).
NS_SWIFT_SENDABLE
@interface ZYBPreedit : NSObject
@property (nonatomic, copy, readonly) NSString *text;
@property (nonatomic, readonly) NSUInteger cursor;
// The part already converted to words (the first segment of a segmented selection).
@property (nonatomic, readonly) NSUInteger convertedPrefix;
// The segment being worked on (the one the candidates are for).
@property (nonatomic, readonly) NSUInteger focusedStart;
@property (nonatomic, readonly) NSUInteger focusedEnd;
// Aux codes: units at the end of `text` that are the lead key and letters; 0 when there are none.
@property (nonatomic, readonly) NSUInteger auxSuffix;
// Issue #64: the keys the highlighted candidate reads as other letters (a typo it corrects),
// drawn faded; equal: none. When set, convertedPrefix <= correctedStart < correctedEnd <=
// text.length - auxSuffix (a range that is not is dropped by the decoding).
@property (nonatomic, readonly) NSUInteger correctedStart;
@property (nonatomic, readonly) NSUInteger correctedEnd;
- (instancetype)init NS_UNAVAILABLE;
@end

// Issue #69: one cell of the expanded panel: a candidate and where it goes (its row, 0 being the
// page's row on top; its first column and the columns it takes).
NS_SWIFT_SENDABLE
@interface ZYBExpandedCell : NSObject
// text, comment (as the bar shows it), recommended and learned; gloss only for the cells of the
// highlighted row in learning mode.
@property (nonatomic, readonly) ZYBCandidate *candidate;
@property (nonatomic, readonly) NSInteger row;
@property (nonatomic, readonly) NSInteger column;
@property (nonatomic, readonly) NSInteger span;
- (instancetype)init NS_UNAVAILABLE;
@end

// Issue #69: the expanded candidate panel of the horizontal layout as the window draws it
// (cxxime::ExpandedCandidateView). Candidates are numbered by their global index: the page shown
// is row0Offset .. gridOffset - 1, the candidates after it follow, rows flow from row0Offset on.
NS_SWIFT_SENDABLE
@interface ZYBExpandedPanel : NSObject
// The engine's panel revision: equal revisions, equal panels.
@property (nonatomic, readonly) uint64_t revision;
// The page the panel was made with (ZYBKeyResult.candidateRevision); send it back with a click.
@property (nonatomic, readonly) uint64_t candidateRevision;
// The panel is on for this session: the closed bar keeps the button's room, so its width does
// not change when `expandable` does (#81).
@property (nonatomic, readonly) BOOL allowed;
// Closed: Down (or the button) would open it; the button is shown.
@property (nonatomic, readonly) BOOL expandable;
@property (nonatomic, readonly) BOOL open;
@property (nonatomic, readonly) NSInteger columns;       // cells per row
@property (nonatomic, readonly) NSInteger row0Offset;    // global index of row 0's first candidate
@property (nonatomic, readonly) NSInteger row0Count;     // the candidates of row 0 (the page)
@property (nonatomic, readonly) NSInteger gridOffset;    // the first candidate after the page
@property (nonatomic, readonly) NSInteger highlighted;   // global index of the highlight, -1: none
@property (nonatomic, readonly) NSInteger firstIndex;    // global index of cells[0]
// The first row the engine wants on screen (0: row 0 on top); the panel shows
// a fixed number of rows (cxxime::kExpandedVisibleRows) from it.
@property (nonatomic, readonly) NSInteger scrollRow;
@property (nonatomic, readonly) NSInteger knownRows;     // rows known so far (the scroll bar)
@property (nonatomic, readonly) BOOL hasMore;            // rows may follow knownRows
// The row of the highlight, -1 when the panel is closed or the highlight is not among the cells.
@property (nonatomic, readonly) NSInteger highlightRow;
// At most 50, from firstIndex on.
@property (nonatomic, copy, readonly) NSArray<ZYBExpandedCell *> *cells;
- (instancetype)init NS_UNAVAILABLE;
@end

// The answer to a key, a click on a candidate, and every other request that can change the
// composition (the decoded cxxime::ProcessKeyResult, mac/core KeyDispatchOutput). Never nil:
// a failure is a status other than OK with everything else empty and `eaten` NO.
NS_SWIFT_SENDABLE
@interface ZYBKeyResult : NSObject
@property (nonatomic, readonly) ZYBStatus status;
@property (nonatomic, readonly) ZYBProcessResult result;
// Key down: the application must not get this key (the rule of the Windows text service, see
// mac/core/process_key_dispatch.h; the shell adds the two toggle results, see ZYBProcessResult).
@property (nonatomic, readonly) BOOL eaten;
// The engine used the key up although it committed nothing (a mode switch, Esc closing the
// next words).
@property (nonatomic, readonly) BOOL keyHandled;
// Key up: whether the text service reports the key up as handled.
@property (nonatomic, readonly) BOOL keyUpHandled;
// Text to insert, new lines as "\n"; empty when there is none. Applied before the preedit, in
// the same step.
@property (nonatomic, copy, readonly) NSString *commitText;
// A composition is open (the preedit and the page are valid).
@property (nonatomic, readonly) BOOL composing;
// No composition, but the page holds the words that may follow the last commit (next words).
@property (nonatomic, readonly) BOOL predicting;
// The preedit with the syllable boundaries the engine marks (an apostrophe between pinyin
// syllables): what the popup shows, and what `setMarkedText` shows in "composition" mode.
// Empty text when not composing and not predicting.
@property (nonatomic, readonly) ZYBPreedit *displayPreedit;
// The same without those apostrophes after the converted prefix: what stays in the text field
// if the application ends the composition by itself.
@property (nonatomic, readonly) ZYBPreedit *logicalPreedit;
@property (nonatomic, readonly) BOOL hasSyllableBoundaries;
// The aux codes match no candidate: nothing is highlighted and Enter commits the typed text.
@property (nonatomic, readonly) BOOL auxError;
// PR #88: nothing to offer but the text typed (only for a session with
// ZYBClientCapabilityCompositionOnly): no candidate window while the marked text shows it.
@property (nonatomic, readonly) BOOL compositionOnly;
// The page; empty items when neither composing nor predicting.
@property (nonatomic, readonly) ZYBCandidatePage *page;
// Send it back with a click on a candidate of this page (selectCandidateAtIndex:revision:).
@property (nonatomic, readonly) uint64_t candidateRevision;
@property (nonatomic, readonly) ZYBImeStatus *imeStatus;
// Voice input of the session after this key (always idle without voice input): while it is not,
// the shell asks with -takeVoiceStatus every 100 ms until it is idle or done.
@property (nonatomic, readonly) ZYBVoiceState voiceState;
// Issue #63: where the caret goes after `commitText` is inserted, in UTF-16 units: -1 between a
// pair of symbols just committed; 1 over a closing symbol right after the caret (with an empty
// `commitText`: the key typed that symbol again). Already checked as the Windows text service
// checks it: 0 while composing, otherwise 1 or -commitText.length <= caretShift < 0, else 0.
@property (nonatomic, readonly) NSInteger caretShift;
// Issue #69: the session's expanded panel after this request; nil when the panel is off for the
// session (style.expand_on_down off, the vertical layout, no ZYBClientCapabilityExpandedPanel)
// or nothing is composed. Every answer carries it, for the window to draw with the page.
@property (nonatomic, readonly, nullable) ZYBExpandedPanel *expandedPanel;
- (instancetype)init NS_UNAVAILABLE;
@end

// The answer of a request that changes only the switch states.
NS_SWIFT_SENDABLE
@interface ZYBStatusResult : NSObject
@property (nonatomic, readonly) ZYBStatus status;
@property (nonatomic, readonly) ZYBImeStatus *imeStatus;  // meaningful when status is OK
- (instancetype)init NS_UNAVAILABLE;
@end

// One line of the input method's menu (ime_menu.h's kImeMenuItems, with the title in the
// interface language and the check mark of the given status).
NS_SWIFT_SENDABLE
@interface ZYBMenuItem : NSObject
@property (nonatomic, readonly) ZYBMenuCommand command;
@property (nonatomic, copy, readonly) NSString *title;
@property (nonatomic, readonly) BOOL checked;
@property (nonatomic, readonly) BOOL startsGroup;  // a separator goes before it
// YES: choosing it changes the engine state (the shell calls the matching ZYBSession method);
// NO: Settings, About, Exit, which the shell does itself.
@property (nonatomic, readonly) BOOL isStateCommand;
- (instancetype)init NS_UNAVAILABLE;
@end

// ---------------------------------------------------------------------------------------------
// A session: one per input controller
// ---------------------------------------------------------------------------------------------

NS_SWIFT_UI_ACTOR
@interface ZYBSession : NSObject

- (instancetype)init NS_UNAVAILABLE;

@property (nonatomic, readonly) uint32_t sessionID;
// YES after `-end` or after the service stopped.
@property (nonatomic, readonly) BOOL isEnded;

// (ZYBClientCapabilityCandidateRefresh, NextWords): the engine has a better page for the
// session now (the long-pinyin sentence, next words). Called on the main queue, never from inside
// a call of this class; the shell answers with `-refreshCandidates`. nil: no client shows the
// session, the page stays as the last key left it. Set and cleared on the main thread.
//
// It also fires once after the dictionaries were reloaded (the files of the data folder changed
// while the service ran): the reload rebuilds the engine of every session, so the shell asks
// again (`-refreshCandidates`) and shows what the engine now has. A composition that is open is
// KEPT: the engine reads the letters typed, the cursor, the words already picked, the page and
// the highlighted candidate again in the new dictionaries, so the answer is OK with the same
// preedit and the page of the new dictionaries (its words may differ; the highlight stays at its
// index). Only a composition that cannot be read again is dropped, and then the answer is
// ZYBStatusProcessFailed (nothing to show), which is the shell's cue to remove its marked text:
// English words and an inline-ASCII run, one whose letters would mean something else now
// (another pinyin or shuangpin scheme, another input mode, the Wubi dictionary gone). A page that
// cannot be reached again within the query deadline leaves the composition on the last page that
// could, with its first candidate highlighted. Keys typed in the milliseconds of the reload
// itself, before this arrives, are answered by the new engine and continue the composition.
// It also fires when offline translations of the learning mode arrived (a build with
// ZHIYI_TRANSLATION): every session with this block is told, whatever its capabilities;
// `-refreshCandidates` then answers the same composition (or next words), page, highlight and
// candidateRevision, with the translations filled in.
@property (nonatomic, copy, nullable) void (^candidatesDidChange)(void);

// ---- Keys (mac/core dispatch_process_key) ----

// One key down or key up. `keyCode` is a Windows virtual-key code (VK_*), `modifiers` the bits
// above. `candidateWindowVisible` / `visibleCandidateCount`: the shell's window is on screen and
// shows that many candidates (a count of 0 with the window shown means one; with the window
// hidden the engine is told no candidate is visible). `wasComposing`: the shell has marked text
// open for this client now.
// `caretText`: what the shell read around the caret with this key (issue #63: pairing symbols with
// ZYBCaretTextRead, a space before an English word with ZYBCaretTextBeforeOnly; ZYBService's
// autoPairWanted and caretBeforeWanted say when to read). `expandedPanelSupported` (issue #69):
// the shell's window draws the expanded panel for this session, so Down may open it; YES on every
// key down of a session made with ZYBClientCapabilityExpandedPanel, NO otherwise (the engine
// also checks the layout and style.expand_on_down).
// Order inside (see mac/core): visible count, SessionManager::process_key, handled decision,
// decoding, eaten decision. Caps Lock (VK_CAPITAL): down is sent to the engine and eaten; up is
// not sent and eaten.
- (ZYBKeyResult *)processKeyCode:(uint32_t)keyCode
                       modifiers:(ZYBKeyModifiers)modifiers
                         isKeyUp:(BOOL)isKeyUp
          candidateWindowVisible:(BOOL)candidateWindowVisible
           visibleCandidateCount:(uint32_t)visibleCandidateCount
                    wasComposing:(BOOL)wasComposing
                       caretText:(ZYBCaretText)caretText
          expandedPanelSupported:(BOOL)expandedPanelSupported
    NS_SWIFT_NAME(processKey(code:modifiers:isKeyUp:candidateWindowVisible:visibleCandidateCount:wasComposing:caretText:expandedPanelSupported:));
// The same with nothing read around the caret and no expanded panel (the call of 1.8.0).
- (ZYBKeyResult *)processKeyCode:(uint32_t)keyCode
                       modifiers:(ZYBKeyModifiers)modifiers
                         isKeyUp:(BOOL)isKeyUp
          candidateWindowVisible:(BOOL)candidateWindowVisible
           visibleCandidateCount:(uint32_t)visibleCandidateCount
                    wasComposing:(BOOL)wasComposing
    NS_SWIFT_NAME(processKey(code:modifiers:isKeyUp:candidateWindowVisible:visibleCandidateCount:wasComposing:));

// A click on candidate `index` (from 0, the position on the page shown) of the page with
// `revision` (ZYBKeyResult.candidateRevision of the answer that showed it).
// ZYBStatusStaleCandidate: the page was not the current one; nothing is picked, `page` is the
// current one.
- (ZYBKeyResult *)selectCandidateAtIndex:(NSInteger)index
                                revision:(uint64_t)revision
    NS_SWIFT_NAME(selectCandidate(index:revision:));

// Issue #69: a click on a cell of the expanded panel. `globalIndex` is the cell's global index
// (ZYBExpandedPanel.firstIndex + its position in `cells`), `revision` the panel's
// candidateRevision. A cell of row 0 (the page) may also be sent with -selectCandidateAtIndex:.
- (ZYBKeyResult *)selectGlobalCandidateAtIndex:(NSInteger)globalIndex
                                      revision:(uint64_t)revision
    NS_SWIFT_NAME(selectGlobalCandidate(index:revision:));
// Issue #69: the panel's button or a wheel step on it. The window's state as for a key; with the
// window hidden the engine keeps the count it opened the panel with. ZYBStatusProcessFailed and
// nothing changes when nothing is composed or the action is unknown.
- (ZYBKeyResult *)expandedPanelAction:(ZYBExpandedPanelAction)action
               candidateWindowVisible:(BOOL)candidateWindowVisible
                visibleCandidateCount:(uint32_t)visibleCandidateCount
               expandedPanelSupported:(BOOL)expandedPanelSupported
    NS_SWIFT_NAME(expandedPanel(_:candidateWindowVisible:visibleCandidateCount:expandedPanelSupported:));

// Page up and down are keys (VK_PRIOR / VK_NEXT sent through processKey while the window is
// visible; the engine takes them as page keys): there is no separate call.

// ---- Composition ----

// The application wants the composition ended now (commitComposition:, the input box lost the
// focus): the engine ends it with what the window highlights (after "nihao" the commit text is the
// first candidate, not the letters), or drops it when
// nothing is highlighted. The text is in `commitText`; the caller must not assume it is the raw
// input.
- (ZYBKeyResult *)commitComposition;
// The same, dropping what was typed (nothing is committed or learned).
- (ZYBKeyResult *)clearComposition;
// The input box got the focus: the session is aligned to the shared switch states.
- (ZYBKeyResult *)focusIn;
// The input box lost the focus: the composition (and next words) end.
- (ZYBKeyResult *)focusOut;
// The session's composition and page now, no key (after `candidatesDidChange`).
- (ZYBKeyResult *)refreshCandidates;

// ---- Switch states (shared by every session; these are what the menu and the indicator use) ----

// An open composition is committed as typed (the result carries it), as a switch key does.
- (ZYBKeyResult *)setChineseMode:(BOOL)chinese NS_SWIFT_NAME(setChineseMode(_:));
// Issue #62 (SET_LANGUAGE): Simplified, English, Traditional or the next ticked language. An open
// composition is committed as typed, as above. A language that is not ticked, or Traditional
// without its data, changes nothing (the status in the answer says so).
- (ZYBKeyResult *)setLanguage:(ZYBLanguage)language NS_SWIFT_NAME(setLanguage(_:));
// An input source was chosen, "知意" (ZYBLanguageSimplified) or "知意（繁體）"
// (ZYBLanguageTraditional), while its language may not be ticked: with `write` YES, the language
// not ticked (and for Traditional its data installed), it is ticked in the settings
// (languages.cycle, as the settings program's Languages & input page does; saved by the writer
// thread). With NO only what is the case now is answered. Other languages: Failed. Waits for
// nothing.
- (ZYBLanguageTick)tickLanguage:(ZYBLanguage)language write:(BOOL)write
    NS_SWIFT_NAME(tickLanguage(_:write:));
- (ZYBStatusResult *)status;
- (ZYBStatusResult *)toggleChinese;
- (ZYBStatusResult *)toggleFullShape;
- (ZYBStatusResult *)togglePunctuation;
- (ZYBStatusResult *)switchInputMode:(ZYBInputMode)mode NS_SWIFT_NAME(switchInputMode(_:));
// The pinyin style (SET_INPUT_STYLE): full pinyin or shuangpin (the legacy initials style sets
// full pinyin, as the Windows server does since 1.8.3). The scheme of the
// shuangpin is chosen in the settings (engine.shuangpin_scheme), not here. Queues a settings
// patch (saved by the writer thread) like the style key.
- (ZYBStatusResult *)setPinyinStyle:(ZYBPinyinStyle)style NS_SWIFT_NAME(setPinyinStyle(_:));
// English mode style: word completion (YES) or letter by letter (NO). Saved like the above.
- (ZYBStatusResult *)setEnglishWords:(BOOL)wordCompletion NS_SWIFT_NAME(setEnglishWords(_:));
// Issue #62: Traditional's zhuyin or 粵拼 (SET_INPUT_STYLE bits 3 / 4). Shared and saved
// (languages.zh_hant.input_style); one that is not ticked or not installed gives way to the first
// ticked one. Another value: ZYBStatusProcessFailed, nothing is sent and nothing changes.
- (ZYBStatusResult *)setTraditionalMethod:(ZYBTraditionalMethod)method
    NS_SWIFT_NAME(setTraditionalMethod(_:));
// Issue #76 S11: Traditional's table method `table` (ZYBTableCount numbering; SET_INPUT_STYLE
// bit 5). ZYBTableCount or more: ZYBStatusProcessFailed (the server's ERR_UNKNOWN_COMMAND), nothing changes.
- (ZYBStatusResult *)setTraditionalTable:(NSUInteger)table NS_SWIFT_NAME(setTraditionalTable(_:));
// The Caps Lock state the system reports, when it changed without a key (SYNC_CAPS_LOCK).
- (ZYBStatusResult *)syncCapsLock:(BOOL)on NS_SWIFT_NAME(syncCapsLock(_:));

// ---- Context and privacy ----

// The text before the caret (UTF-16 in, at most 1024 units are used, cut on a character
// boundary; the engine then trims for each of its uses). `textRead`: the text was read and replaces the context; NO with
// `newInputBox` YES: another input box that could not be read (clears the context); both NO:
// nothing is sent. The session keeps it (SessionManager::set_context) as the context of the
// reranking model and the next words (联想): used by builds with the model (-DZHIYI_LAYA=ON),
// kept but unused by builds without it. Never call it for a secure input field.
- (BOOL)setContext:(NSString *)textBeforeCaret
          textRead:(BOOL)textRead
       newInputBox:(BOOL)newInputBox
    NS_SWIFT_NAME(setContext(_:textRead:newInputBox:));
// The program and window title the input goes to (input collection only, which is off by
// default; the shell sends the bundle identifier and an empty title, and only while
// privacy.collect_input is on).
- (BOOL)setInputTargetApp:(NSString *)app
              windowTitle:(NSString *)windowTitle
    NS_SWIFT_NAME(setInputTarget(app:windowTitle:));
// YES: the input box is private (secure input). The engine forgets the context it holds, keeps
// nothing committed in it as context and does not collect it, until a box that is not private is
// reported. NO: another input box that is not private and cannot be read (setContext does that
// too). The shell keeps the keys of a secure input field away from the engine as before
// (mac/ime/README.md, "Secure input").
- (BOOL)setPrivateInput:(BOOL)isPrivate NS_SWIFT_NAME(setPrivateInput(_:));
// Whether a model plugin may be given anything of this session (word choice, composition, next
// words, translation, voice). NO until the shell says YES; the shell says NO for a terminal. Say it
// before the first context report.
- (BOOL)setPluginsAllowed:(BOOL)allowed NS_SWIFT_NAME(setPluginsAllowed(_:));

// ---- Voice input (docs/voice-input.md, mac/voice/README.md) ----
// All three do nothing (and answer idle) without voice input, or after the session ended.

// Where the session's recording is, and when done its text, once (the pipe's VOICE_STATUS). Call
// it on the main thread every 100 ms from the key that started recording until the answer is idle
// or done; a result not taken within 5 s is dropped.
- (ZYBVoiceStatus *)takeVoiceStatus;
// Drops the session's recording or its untaken text: the shell gave up outside a key (secure input,
// a click, a mode chosen in the menu). -focusOut and -end do it too.
- (void)cancelVoice;
// Where the caret is (screen coordinates, y upward, zeros when unknown) and the level of the
// client's window, for the voice bar. Call it before a key that may start recording.
- (void)setVoiceAnchor:(NSRect)caret
     clientWindowLevel:(NSInteger)level
    NS_SWIFT_NAME(setVoiceAnchor(_:clientWindowLevel:));

// ---- End ----

// Ends the session (SessionManager::destroy_session). Idempotent. After it every call answers
// ZYBStatusInvalidSession (key results) or NO.
- (void)end;

@end

// ---------------------------------------------------------------------------------------------
// Voice input: the devices and the voice key
// ---------------------------------------------------------------------------------------------

// The microphone, its permission, secure input and the voice bar, as one opaque value.
@interface ZYBVoiceDevices : NSObject
- (instancetype)init NS_UNAVAILABLE;
@end

// The system's own: AVAudioEngine, the microphone permission, the real voice bar. nil in a build
// without ZHIYI_VOICE. ONLY the running input method asks for it (mac/ime/App/main.swift): never
// --selftest, headless typing or a test, which must neither open a microphone nor show a window.
// In a build with voice input it is defined by zhiyi-bridge-voice-system alone, so a program that
// does not refer to it links no microphone code.
FOUNDATION_EXPORT ZYBVoiceDevices *_Nullable ZYBSystemVoiceDevices(void);

@class ZYBService;

// A voice key code (cxxime::kVoiceKeyPress, Release, Cancel) for the engine: send it with
// -processKeyCode: on the controller's session, apply the answer, and return its voiceState.
typedef ZYBVoiceState (^ZYBVoiceKeySender)(uint32_t keyCode);

// The voice key as one input controller reads it, from the settings of the running service
// (shortcuts.voice_input, "toggle_voice" in ascii_composer.switch_key, voice.key_mode,
// shortcuts.hold_ms), as the Windows text service reads it (mac/core/voice_key.h). Main thread.
// `time` is a monotonic clock in seconds. Without voice input every call does nothing.
NS_SWIFT_UI_ACTOR
@interface ZYBVoiceKeys : NSObject
- (instancetype)initWithService:(ZYBService *)service NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
// A key that is no modifier went down. YES: it is the voice shortcut: consume it, and do not give
// it to the engine.
- (BOOL)keyDown:(uint32_t)keyCode
      modifiers:(ZYBKeyModifiers)modifiers
       isRepeat:(BOOL)isRepeat
           time:(NSTimeInterval)time
           send:(NS_NOESCAPE ZYBVoiceKeySender)send
    NS_SWIFT_NAME(keyDown(_:modifiers:isRepeat:time:send:));
// Shift, Control or Option went down or up. `spoiled`: this release is no tap (held too long, or
// the selection moved meanwhile). The key still goes to the engine as any modifier does.
- (void)modifierKey:(uint32_t)keyCode
             isDown:(BOOL)isDown
          modifiers:(ZYBKeyModifiers)modifiers
            spoiled:(BOOL)spoiled
               time:(NSTimeInterval)time
               send:(NS_NOESCAPE ZYBVoiceKeySender)send
    NS_SWIFT_NAME(modifierKey(_:isDown:modifiers:spoiled:time:send:));
// Any other key (Command, Caps Lock, a key with Command, one without a virtual key).
- (void)otherKeyAtTime:(NSTimeInterval)time
                  send:(NS_NOESCAPE ZYBVoiceKeySender)send
    NS_SWIFT_NAME(otherKey(time:send:));
// While needsTicks, every 30 ms: a long press begins; a modifier whose release never came ends
// when `held` says it is up.
- (void)tickAtTime:(NSTimeInterval)time
              held:(NS_NOESCAPE BOOL (^)(uint32_t keyCode))held
              send:(NS_NOESCAPE ZYBVoiceKeySender)send
    NS_SWIFT_NAME(tick(time:held:send:));
// The input box lost the focus, or the shell gave the recording up: every press ends.
- (void)focusLost;
@property (nonatomic, readonly) BOOL needsTicks;
@end

// ---------------------------------------------------------------------------------------------
// The service: the engine, the settings and their threads, once per process
// ---------------------------------------------------------------------------------------------

// What the service is started with. Create, fill in, pass to `-startWithConfiguration:error:`.
@interface ZYBServiceConfiguration : NSObject
// What voice input records with and asks the system (below). nil (the default): the service has no
// voice input, and the two voice capabilities are dropped. The service still records nothing until
// the user turned voice input on (settings voice.enable, off by default) and pressed its key.
@property (nonatomic, strong, nullable) ZYBVoiceDevices *voiceDevices;
// The read-only data folder with the generated dictionaries and default.json, punctuation.json,
// themes.json ... (<app>/Contents/Resources/data/). Required, ends with or without "/".
@property (nonatomic, copy) NSString *dataDirectory;
// Where the user's settings, learned words and logs go. Required. The caches go to
// <userDataDirectory>/local/ and the logs to <userDataDirectory>/logs/ (cxxime::set_user_data_dir
// moves all three). Use `+defaultUserDataDirectoryNamed:` for the normal place.
@property (nonatomic, copy) NSString *userDataDirectory;
// YES (default): the service runs its own threads as zhiyi-server does: the save worker (every
// second), the dictionary monitor, the phrase file watcher and the log maintenance. NO: none of
// them (tests); the caller then calls `-saveTick` itself.
@property (nonatomic) BOOL runsBackgroundWorkers;
// NO (default): the continuation and next-words workers are not started. YES: they are, and sessions with ZYBClientCapabilityCandidateRefresh /
// NextWords get `candidatesDidChange`.
@property (nonatomic) BOOL backgroundRefresh;
// The query deadline of the engines in milliseconds (0: none, for tests that must not depend on
// the speed of the machine). Default: the engine's own (500 ms).
@property (nonatomic) NSInteger queryDeadlineMilliseconds;
// The control channel the settings program talks to: "dev" or "release",
// the CHANNEL of mac/package/product.env. With runsBackgroundWorkers the service then listens on
// the socket <user temporary folder>/zhiyi-<channel>.sock (mac/control/README.md) for setting
// changes (applied through the same settings writer as enqueueConfigPatch, so configDidChange
// fires for them too), lexicon, word list and backup requests, and sends every applied setting to
// its subscribers. Empty (default): no control server. A server that cannot start (another
// process of the same channel owns the socket, the folder is not the user's, a name with
// characters other than a-z, 0-9 and '-') is logged and the service runs without it: the start
// does not fail for it.
@property (nonatomic, copy) NSString *controlChannel;
@end

// The one engine service of the process. All methods: main thread, except those marked.
NS_SWIFT_UI_ACTOR
/// What the person at this Mac is asked before a model plugin may run (and, for voice input, a
/// second time). The settings program only asks the input method to confirm a plugin
/// (kPluginRequest); the answer is given here, in a window of the input method's own. The texts a
/// plugin wrote itself are each on one line and cannot turn the reading direction.
@interface ZYBPluginQuestion : NSObject
/// The second confirmation, for voice input.
@property (nonatomic, readonly) BOOL voice;
/// The interface language is Chinese.
@property (nonatomic, readonly) BOOL chinese;
@property (nonatomic, readonly, copy) NSString *pluginID;
@property (nonatomic, readonly, copy) NSString *title;
/// The whole question; it can be long, so it is shown where it can be scrolled.
@property (nonatomic, readonly, copy) NSString *message;
/// The program that will be started; @"" for the voice question.
@property (nonatomic, readonly, copy) NSString *program;
/// What the code signature of that program says, to be shown apart from `message`: "unsigned",
/// "broken", "adhoc", "untrusted" (a certificate Apple did not issue: no name is given), "signed"
/// (by `signer`, of `team`) or "apple".
@property (nonatomic, readonly, copy) NSString *signatureState;
@property (nonatomic, readonly, copy) NSString *signer;
@property (nonatomic, readonly, copy) NSString *team;
/// The program was downloaded (it carries the quarantine mark).
@property (nonatomic, readonly) BOOL quarantined;
- (instancetype)init NS_UNAVAILABLE;
@end

@interface ZYBService : NSObject

- (instancetype)init;

// The user data folder of the channel `name`, with the trailing slash: the folder the data was
// moved to (the channel's pointer, a preference "UserDataFolder.<name>" of the input method's
// bundle identifier) when it is a folder that can be written, else the normal place
// "<home>/Library/Application Support/<name>/", `<home>` being ZHIYI_HOME when that variable is
// set (tests and headless runs), else the real home folder. A pointed folder that cannot be used
// (a disk that is not there) is logged and the normal place is used. Not created. `name` comes
// from the product definition (mac/package/product.env, APP_SUPPORT_DIR).
+ (NSString *)defaultUserDataDirectoryNamed:(NSString *)name NS_SWIFT_NAME(defaultUserDataDirectory(named:));

// Starts the engine, in the order of ServerApp::initialize: the data and user data folders, the
// settings (ConfigStore over default.json, the user's default.json and themes.json), the sessions
// manager with the dictionaries, the settings writer thread, the control server (with
// runsBackgroundWorkers and a controlChannel), the config patch handler, and (with
// runsBackgroundWorkers) the dictionary monitor, the phrase service, the log maintenance and the
// save worker; with backgroundRefresh the continuation workers. A build without the context model
// (-DZHIYI_LAYA=OFF) logs when the settings need the built-in model (laya.rank, laya.compose or
// laya.next_words with no plugin chosen for it); a build with it does not. YES on success;
// NO and *error otherwise, with nothing left running. When userDataDirectory is the folder
// +defaultUserDataDirectoryNamed: gave, the settings program can move it (kDataFolderRequest of
// the control channel; mac/bridge/README.md): the service then stops, copies the data, switches the
// channel's pointer and starts again on the new folder by itself; meanwhile sessions answer
// ZYBStatusInvalidSession and new ones cannot be made (createSession returns nil, isRunning is NO).
- (BOOL)startWithConfiguration:(ZYBServiceConfiguration *)configuration
                         error:(NSError **)error NS_SWIFT_NAME(start(configuration:));
@property (nonatomic, readonly) BOOL isRunning;
// YES after a data folder move after which the engine could be started neither on the new folder
// nor again on the old one: the service has no engine (isRunning NO, no session can be made) and
// does not try again by itself; it may be started again (-startWithConfiguration:error:). NO again
// after a start that worked.
@property (nonatomic, readonly) BOOL engineLost;
// Tests (the app's --selftest) only: the engine ends as after such a move.
- (void)loseEngineForTesting;

// Ends every session, then the exit sequence of ServerApp::finalize / prepare_user_data_shutdown,
// in this order: stop the control server (it waits for a control request that runs), stop the
// model plugins (their processes are ended; what waits for one is answered at once), stop voice
// input when it was started (the microphone is closed and the recognizer process gone), end the
// offline translator (its model server process is gone when this returns), stop the
// continuation workers, the log maintenance, the dictionary monitor and
// the phrase watcher; close the English learning; flush the experience log; freeze and save the
// candidate preferences and stop the save worker; save the input state; clear the config patch
// handler; stop the settings writer (it drains what is queued). Idempotent. Blocks: it waits for
// a reload or an import that is running and writes with fsync (tens of milliseconds to a few
// seconds). Called from applicationShouldTerminate, which is also where a SIGTERM ends up.
- (void)stop;

// Before the process ends through exit() (also the one of -[NSApplication terminate:]) or a return
// from main: the context model loads on a thread of its own, exit() destroys ONNX Runtime's static
// objects, and a load still under way then crashes the process. Waits at most `seconds` for that
// load and lets no new one start for the rest of the process. YES: exit() may run. NO: it is still
// loading; end the process with _exit() instead, after flushing stdio. Call it after -stop, which
// joins every other thread that uses the model (and whose settings writer, draining, can still
// start a load); -stop itself does not wait, because a service can be started again. A build
// without the model: YES at once.
+ (BOOL)finishModelLoadsForExitWithTimeout:(NSTimeInterval)seconds
    NS_SWIFT_NAME(finishModelLoadsForExit(timeout:));

// One pass of the periodic save (input_state.json, the candidate preferences, learned English
// words), what the save worker calls every second. Any thread, but never from the main thread
// (it writes to disk) and never concurrently with itself; with runsBackgroundWorkers YES the
// service calls it itself and the shell does not need to. NO when a save failed.
- (BOOL)saveTick NS_SWIFT_NONISOLATED;

// Creates a session (SessionManager::create_session through mac/core start_session). nil when
// the service is not running or no session could be made. Capabilities the shell cannot have yet
// (see ZYBClientCapabilities) are dropped.
- (nullable ZYBSession *)createSessionWithCapabilities:(ZYBClientCapabilities)capabilities
    NS_SWIFT_NAME(createSession(capabilities:));

// ---- Settings ----

// The effective settings as the runtime JSON (cxxime::Config::to_runtime_json: sections "style",
// "layout", "engine", "ascii_composer", "theme", "learning", "ui" ...): what
// CandidateStyle(config:) reads. A snapshot, any thread; empty before the service started.
// While a user skin is applied ("skin_applied"), "resolved_color_schemes" holds its colours in the
// scheme named by "theme", "layout" its geometry, "style" its font, and "skin_look" the rest
// (pictures, shadow, the colours with their alpha: shared/include/cxxime/skin_look.h).
@property (nonatomic, copy, readonly) NSString *runtimeConfigJSON NS_SWIFT_NONISOLATED;
// What the settings in force ask of the shell about the text before the caret
// (engine context_budget.h, as the Windows text service decides it). `contextWanted`: tell the
// engine about the input box at the start of a composition (setContext), for the built-in model,
// a plugin (word choice, composition, next words, translation or voice) or the offline translator.
// `contextReadUnits`: how many UTF-16 units to read,
// at most 1024; may be 0 while wanted. `voicePluginChosen`: the settings choose a voice plugin this
// build can run (cxxime::voice_plugin_chosen): only then does a voice key press need the box.
// `nextWordsWanted`: a commit may be answered with next words (laya.next_words, the one switch of the
// built-in model and a next-words plugin, issue #95). NO and 0 when the service is not running. Any thread.
// `autoPairWanted` (issue #63, punctuation.auto_pair): read both neighbours of the caret for a key
// that types a symbol (ZYBCaretTextRead). `caretBeforeWanted` (engine.auto_space with "en" among
// learning.space_languages, Config::english_spaced): read the character before the caret for a
// letter that starts a composition (ZYBCaretTextBeforeOnly). As the Windows text service decides.
@property (nonatomic, readonly) BOOL autoPairWanted NS_SWIFT_NONISOLATED;
@property (nonatomic, readonly) BOOL caretBeforeWanted NS_SWIFT_NONISOLATED;
@property (nonatomic, readonly) BOOL contextWanted NS_SWIFT_NONISOLATED;
@property (nonatomic, readonly) NSInteger contextReadUnits NS_SWIFT_NONISOLATED;
@property (nonatomic, readonly) BOOL voicePluginChosen NS_SWIFT_NONISOLATED;
@property (nonatomic, readonly) BOOL nextWordsWanted NS_SWIFT_NONISOLATED;
// Called on the main queue after new settings were applied (the settings writer applied a patch:
// a style key, the menu, later the settings program), with the new runtime JSON; also after a data
// folder move started the engine on another folder, with that folder's settings (they can differ:
// "use the data there").
@property (nonatomic, copy, nullable) void (^configDidChange)(NSString *runtimeConfigJSON);
// Called on the main queue when a model plugin has to be confirmed: show the question and call
// `answer` once with what the person chose (closing the window is NO). Nil: nothing can be
// confirmed. A question left unanswered counts as NO after ten minutes. `pluginQuestionWithdrawn`
// is called, on the main queue, when the question shown is not waiting any more: close it.
@property (nonatomic, copy, nullable) void (^pluginQuestionHandler)(ZYBPluginQuestion *question, void (^answer)(BOOL yes));
@property (nonatomic, copy, nullable) void (^pluginQuestionWithdrawn)(void);
// The system appearance (light / dark) changed. The service observes the system's notification
// itself (AppleInterfaceThemeChangedNotification); a shell that learns of the change first may
// call this too. When the skin in force was chosen by the appearance (skin_light / skin_dark, with
// no skin set) and no longer fits, the settings are built again and `configDidChange` brings the
// other skin. Any thread.
- (void)systemAppearanceDidChange NS_SWIFT_NONISOLATED;
// Merges a JSON merge patch ("{\"style\":{\"font_point\":16}}") into the user's default.json: queues
// it on the writer thread and returns at once (the settings are applied some milliseconds later,
// then `configDidChange` fires). Any thread. NO when the service is not running or the text is
// not a JSON object. This is the entry for menu items that change a setting; the engine's own
// style keys use the same queue from inside the session.
- (BOOL)enqueueConfigPatch:(NSString *)mergePatchJSON NS_SWIFT_NAME(enqueueConfigPatch(_:)) NS_SWIFT_NONISOLATED;
// The interface language is Chinese: settings ui.language "zh-CN", or "auto" with a Chinese
// first preferred language (ime_menu_uses_chinese).
@property (nonatomic, readonly) BOOL uiLanguageIsChinese;

// ---- Menu ----

// The input method's menu for `status`, in the interface language (ime_menu.h ime_menu_items):
// the languages ticked in the settings in their switch order (Traditional only when its data is
// installed and its dictionary opened; 中文 reads 简体中文 next to it), the current language's
// ticked methods (full pinyin, Wubi, shuangpin with the scheme in the title; in Traditional also
// zhuyin, 粵拼 and the built-in tables; in English words / letters only), then Chinese and English
// punctuation, half and full width, Settings, About, Exit. The Settings item is included only
// when `includeSettings` is YES.
- (NSArray<ZYBMenuItem *> *)menuItemsForStatus:(ZYBImeStatus *)status
                               includeSettings:(BOOL)includeSettings
    NS_SWIFT_NAME(menuItems(for:includeSettings:));
// "中文 · 全拼 · 半角 · 中文标点" (ime_status_summary), for a tooltip or the About box.
- (NSString *)summaryForStatus:(ZYBImeStatus *)status NS_SWIFT_NAME(summary(for:));

@end

// ---- User skins ----

// The crash guard of a skin's pictures: the input method decodes them when the skin loads, and the
// candidate window puts these two around its own first decoding and drawing of them (each begin
// with its end, any thread). `imageSignature` is "image_signature" of "skin_look"; @"" does
// nothing. A process that dies in between starts the next time with that skin's pictures off.
@interface ZYBService (Skin)
+ (void)beginSkinImageUse:(NSString *)imageSignature NS_SWIFT_NAME(beginSkinImageUse(_:));
+ (void)endSkinImageUse:(NSString *)imageSignature NS_SWIFT_NAME(endSkinImageUse(_:));
@end

NS_ASSUME_NONNULL_END

#endif  // ZHIYI_BRIDGE_H_
