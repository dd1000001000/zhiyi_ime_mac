// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// ZYBSession: one input controller's session, over mac/core/process_key_dispatch.h. It moves
// values and decides nothing about composition. Every entry point catches C++ exceptions and
// answers with a failed status (a key result with ZYBStatusProcessFailed and eaten NO; NO).
#import "ZYBInternal.h"

#include <algorithm>
#include <exception>
#include <functional>
#include <string>

#include <cxxime/context_budget.h>
#include <cxxime/profile_stats.h>
#include <cxxime/text_correction.h>
#include <zhiyi/unicode.h>
#include <zhiyi/vk_codes.h>

namespace {

// Counts the calls of a session that are running, so that a notification that arrives inside one
// (it cannot on the main queue, but the contract says so) is delivered after it.
struct CallScope {
    explicit CallScope(int* depth) : depth_(depth) { ++*depth_; }
    ~CallScope() { --*depth_; }
    CallScope(const CallScope&) = delete;
    CallScope& operator=(const CallScope&) = delete;
    int* depth_;
};

using KeyCall = std::function<zhiyi::mac::KeyDispatchOutput(SessionManager&)>;
using StatusCall = std::function<zhiyi::mac::StatusOutput(SessionManager&)>;

static_assert(static_cast<std::uint32_t>(ZYBCorrectionReadNothing) ==
                      static_cast<std::uint32_t>(cxxime::CorrectionRead::kNothing) &&
                  static_cast<std::uint32_t>(ZYBCorrectionAnswerClosed) ==
                      static_cast<std::uint32_t>(cxxime::CorrectionAnswer::kClosed) &&
                  static_cast<std::uint32_t>(ZYBCorrectionWriteFailed) ==
                      static_cast<std::uint32_t>(cxxime::CorrectionWrite::kFailed),
              "the enums of 改错 follow correction_wire.h");

// The text before the caret that the engine uses: at most 1024 UTF-16 units (ZhiyiBridge.h).
constexpr NSUInteger kMaxContextUnits = cxxime::kMaxContextChars;

// What one request of the Windows text service holds of the text after the caret, in UTF-8.
constexpr std::size_t kMaxAfterBytes = 510;

NSString* context_tail(NSString* text) {
    if (text.length <= kMaxContextUnits) return text;
    NSUInteger start = text.length - kMaxContextUnits;
    const unichar first = [text characterAtIndex:start];
    if (first >= 0xDC00 && first <= 0xDFFF) ++start;  // not in the middle of a surrogate pair
    return [text substringFromIndex:start];
}

}  // namespace

@implementation ZYBSession {
    std::shared_ptr<zyb::Core> _core;
    uint32_t _sessionID;
    BOOL _ended;
    int _callDepth;
    void (^_candidatesDidChange)(void);
    void (^_correctionApplyRequested)(void);
    std::string _correctionText;  // of the last -beginCorrection...
    std::string _application;     // application_key; "": not known
    BOOL _privateBox;             // the box last reported is private
}

@synthesize sessionID = _sessionID;
@synthesize candidatesDidChange = _candidatesDidChange;
@synthesize correctionApplyRequested = _correctionApplyRequested;

- (instancetype)initWithCore:(std::shared_ptr<zyb::Core>)core
                   sessionID:(uint32_t)sessionID
                 application:(std::string)application {
    self = [super init];
    if (self) {
        _core = std::move(core);
        _sessionID = sessionID;
        _application = std::move(application);
    }
    return self;
}

- (void)dealloc {
    // A session the shell dropped without `end` still ends in the engine.
    [self end];
}

- (std::shared_ptr<zyb::Core>)coreForTesting {
    return _core;
}

- (BOOL)isEnded {
    return _ended || !_core || !_core->session_alive(_sessionID);
}

- (void)setCandidatesDidChange:(void (^)(void))block {
    _candidatesDidChange = [block copy];
    if (_core) _core->set_session_notifies(_sessionID, _candidatesDidChange != nil && !_ended);
}

- (void)deliverCandidatesChanged {
    if ([self isEnded]) return;
    if (_callDepth > 0) {
        // Never from inside a call of this object: later.
        dispatch_async(dispatch_get_main_queue(), ^{
          [self deliverCandidatesChanged];
        });
        return;
    }
    void (^block)(void) = _candidatesDidChange;
    if (block) block();
}

// Voice input for this session's calls; nullptr without it or once the session ended.
- (zyb::VoiceFeature*)voiceInput {
    return [self isEnded] ? nullptr : _core->voice();
}

// Issue #134, before every request as server_app.cc does: the setting may have been switched on since.
- (SessionManager&)boundSessions {
    SessionManager& sessions = _core->sessions();
    zhiyi::mac::bind_application(sessions, _sessionID, _application);
    return sessions;
}

- (void)setApplicationIdentifier:(NSString*)applicationIdentifier {
    try {
        _application = zhiyi::mac::application_key(zyb::utf8_from_ns(applicationIdentifier));
    } catch (...) {
        _application.clear();
        zyb::log_error("setApplicationIdentifier failed: exception");
    }
}

// ---- The shared way of answering ----

- (ZYBKeyResult*)keyResultFrom:(const KeyCall&)call {
    if ([self isEnded]) return zyb::failed_key_result(ZYBStatusInvalidSession);
    CallScope scope(&_callDepth);
    try {
        return zyb::key_result_from(call([self boundSessions]));
    } catch (const std::exception&) {
        zyb::log_error("session call failed: exception");
    } catch (...) {
        zyb::log_error("session call failed: unknown exception");
    }
    return zyb::failed_key_result(ZYBStatusProcessFailed);
}

- (ZYBStatusResult*)statusResultFrom:(const StatusCall&)call {
    if ([self isEnded]) return zyb::failed_status_result(ZYBStatusInvalidSession);
    CallScope scope(&_callDepth);
    try {
        return zyb::status_result_from(call([self boundSessions]));
    } catch (const std::exception&) {
        zyb::log_error("session call failed: exception");
    } catch (...) {
        zyb::log_error("session call failed: unknown exception");
    }
    return zyb::failed_status_result(ZYBStatusProcessFailed);
}

// ---- Keys ----

- (ZYBKeyResult*)processKeyCode:(uint32_t)keyCode
                      modifiers:(ZYBKeyModifiers)modifiers
                        isKeyUp:(BOOL)isKeyUp
         candidateWindowVisible:(BOOL)candidateWindowVisible
          visibleCandidateCount:(uint32_t)visibleCandidateCount
                   wasComposing:(BOOL)wasComposing {
    return [self processKeyCode:keyCode
                      modifiers:modifiers
                        isKeyUp:isKeyUp
         candidateWindowVisible:candidateWindowVisible
          visibleCandidateCount:visibleCandidateCount
                   wasComposing:wasComposing
                      caretText:ZYBCaretText{}
         expandedPanelSupported:NO
               typedMayBeLogged:NO];
}

- (ZYBKeyResult*)processKeyCode:(uint32_t)keyCode
                      modifiers:(ZYBKeyModifiers)modifiers
                        isKeyUp:(BOOL)isKeyUp
         candidateWindowVisible:(BOOL)candidateWindowVisible
          visibleCandidateCount:(uint32_t)visibleCandidateCount
                   wasComposing:(BOOL)wasComposing
                      caretText:(ZYBCaretText)caretText
         expandedPanelSupported:(BOOL)expandedPanelSupported
               typedMayBeLogged:(BOOL)typedMayBeLogged {
    return [self processKeyCode:keyCode
                      modifiers:modifiers
                        isKeyUp:isKeyUp
                       isRepeat:NO
         candidateWindowVisible:candidateWindowVisible
          visibleCandidateCount:visibleCandidateCount
                   wasComposing:wasComposing
                      caretText:caretText
         expandedPanelSupported:expandedPanelSupported
               typedMayBeLogged:typedMayBeLogged];
}

- (ZYBKeyResult*)processKeyCode:(uint32_t)keyCode
                      modifiers:(ZYBKeyModifiers)modifiers
                        isKeyUp:(BOOL)isKeyUp
                       isRepeat:(BOOL)isRepeat
         candidateWindowVisible:(BOOL)candidateWindowVisible
          visibleCandidateCount:(uint32_t)visibleCandidateCount
                   wasComposing:(BOOL)wasComposing
                      caretText:(ZYBCaretText)caretText
         expandedPanelSupported:(BOOL)expandedPanelSupported
               typedMayBeLogged:(BOOL)typedMayBeLogged {
    zhiyi::mac::KeyDispatchInput input;
    input.session_id = _sessionID;
    input.event.keycode = keyCode;
    input.event.modifiers = static_cast<uint32_t>(modifiers) &
                            (cxxime::kKeyModifierShift | cxxime::kKeyModifierControl |
                             cxxime::kKeyModifierAlt | cxxime::kKeyModifierCapsLock);
    input.event.is_key_up = isKeyUp;
    input.candidate_panel_visible = candidateWindowVisible;
    input.shell_visible_count = visibleCandidateCount;
    input.was_composing = wasComposing;
    // cxxime::caret_text's reading of the request's fields: "read" wins over "before only".
    input.caret.readable = (caretText.flags & ZYBCaretTextRead) != 0;
    input.caret.before_only = !input.caret.readable && (caretText.flags & ZYBCaretTextBeforeOnly) != 0;
    input.caret.before = input.caret.before_known() ? caretText.before : 0;
    input.caret.after = input.caret.readable ? caretText.after : 0;
    input.expand_supported = expandedPanelSupported;
    input.typed_may_be_logged = typedMayBeLogged;
    input.is_repeat = isRepeat;
    input.private_box = _privateBox;
    zhiyi::mac::VoiceHooks* voice = [self voiceInput];
    return [self keyResultFrom:[input, voice](SessionManager& sessions) {
      return zhiyi::mac::dispatch_process_key(sessions, input, voice);
    }];
}

- (ZYBKeyResult*)selectCandidateAtIndex:(NSInteger)index revision:(uint64_t)revision {
    const uint32_t id = _sessionID;
    return [self keyResultFrom:[id, index, revision](SessionManager& sessions) {
      return zhiyi::mac::dispatch_select_candidate(sessions, id, static_cast<int>(index), revision);
    }];
}

- (ZYBKeyResult*)selectGlobalCandidateAtIndex:(NSInteger)globalIndex revision:(uint64_t)revision {
    const uint32_t id = _sessionID;
    // An index the engine cannot have is refused there (out of the panel's range).
    const int index = static_cast<int>(std::clamp<NSInteger>(globalIndex, -1, INT32_MAX));
    return [self keyResultFrom:[id, index, revision](SessionManager& sessions) {
      return zhiyi::mac::dispatch_select_global_candidate(sessions, id, index, revision);
    }];
}

- (ZYBKeyResult*)expandedPanelAction:(ZYBExpandedPanelAction)action
              candidateWindowVisible:(BOOL)candidateWindowVisible
               visibleCandidateCount:(uint32_t)visibleCandidateCount
              expandedPanelSupported:(BOOL)expandedPanelSupported {
    const uint32_t id = _sessionID;
    const auto engine_action = static_cast<cxxime::ExpandedPanelAction>(action);
    return [self keyResultFrom:[=](SessionManager& sessions) {
      return zhiyi::mac::dispatch_expanded_panel(sessions, id, engine_action, candidateWindowVisible,
                                                 visibleCandidateCount, expandedPanelSupported);
    }];
}

// ---- Composition ----

- (ZYBKeyResult*)commitComposition {
    const uint32_t id = _sessionID;
    return [self keyResultFrom:[id](SessionManager& sessions) {
      return zhiyi::mac::dispatch_commit_composition(sessions, id);
    }];
}

- (ZYBKeyResult*)clearComposition {
    const uint32_t id = _sessionID;
    return [self keyResultFrom:[id](SessionManager& sessions) {
      return zhiyi::mac::dispatch_clear_composition(sessions, id);
    }];
}

- (ZYBKeyResult*)focusIn {
    const uint32_t id = _sessionID;
    zhiyi::mac::VoiceHooks* voice = [self voiceInput];
    return [self keyResultFrom:[id, voice](SessionManager& sessions) {
      return zhiyi::mac::dispatch_focus_in(sessions, id, voice);
    }];
}

- (ZYBKeyResult*)focusOut {
    [self closeCorrection];
    const uint32_t id = _sessionID;
    zhiyi::mac::VoiceHooks* voice = [self voiceInput];
    return [self keyResultFrom:[id, voice](SessionManager& sessions) {
      return zhiyi::mac::dispatch_focus_out(sessions, id, voice);
    }];
}

- (ZYBKeyResult*)refreshCandidates {
    const uint32_t id = _sessionID;
    return [self keyResultFrom:[id](SessionManager& sessions) {
      return zhiyi::mac::dispatch_refresh_candidates(sessions, id);
    }];
}

// ---- Switch states ----

- (ZYBKeyResult*)setChineseMode:(BOOL)chinese {
    const uint32_t id = _sessionID;
    return [self keyResultFrom:[id, chinese](SessionManager& sessions) {
      return zhiyi::mac::dispatch_set_chinese_mode(sessions, id, chinese);
    }];
}

- (ZYBKeyResult*)setLanguage:(ZYBLanguage)language {
    const uint32_t id = _sessionID;
    const auto command = static_cast<cxxime::LanguageCommand>(language);
    const bool private_box = _privateBox;
    return [self keyResultFrom:[id, command, private_box](SessionManager& sessions) {
      return zhiyi::mac::dispatch_set_language(sessions, id, command, private_box);
    }];
}

- (ZYBStatusResult*)status {
    const uint32_t id = _sessionID;
    return [self statusResultFrom:[id](SessionManager& sessions) {
      return zhiyi::mac::dispatch_get_status(sessions, id);
    }];
}

- (ZYBStatusResult*)toggleChinese {
    const uint32_t id = _sessionID;
    const bool private_box = _privateBox;
    return [self statusResultFrom:[id, private_box](SessionManager& sessions) {
      return zhiyi::mac::dispatch_toggle_chinese(sessions, id, private_box);
    }];
}

- (ZYBStatusResult*)toggleFullShape {
    const uint32_t id = _sessionID;
    const bool private_box = _privateBox;
    return [self statusResultFrom:[id, private_box](SessionManager& sessions) {
      return zhiyi::mac::dispatch_toggle_shape(sessions, id, private_box);
    }];
}

- (ZYBStatusResult*)togglePunctuation {
    const uint32_t id = _sessionID;
    const bool private_box = _privateBox;
    return [self statusResultFrom:[id, private_box](SessionManager& sessions) {
      return zhiyi::mac::dispatch_toggle_punct(sessions, id, private_box);
    }];
}

- (ZYBStatusResult*)switchInputMode:(ZYBInputMode)mode {
    const uint32_t id = _sessionID;
    const cxxime::InputMode engine_mode = mode == ZYBInputModeWubi    ? cxxime::InputMode::WUBI
                                          : mode == ZYBInputModeMixed ? cxxime::InputMode::MIXED
                                                                      : cxxime::InputMode::PINYIN;
    const bool private_box = _privateBox;
    return [self statusResultFrom:[id, engine_mode, private_box](SessionManager& sessions) {
      return zhiyi::mac::dispatch_switch_input_mode(sessions, id, engine_mode, private_box);
    }];
}

- (ZYBStatusResult*)setPinyinStyle:(ZYBPinyinStyle)style {
    // SET_INPUT_STYLE bits: none full pinyin, bit 2 shuangpin. The initials style is gone (#79):
    // it is full pinyin.
    const uint32_t bits = style == ZYBPinyinStyleShuangpin ? 4u : 0u;
    const uint32_t id = _sessionID;
    const bool private_box = _privateBox;
    return [self statusResultFrom:[id, bits, private_box](SessionManager& sessions) {
      return zhiyi::mac::dispatch_set_input_style(sessions, id, bits, private_box);
    }];
}

- (ZYBStatusResult*)setEnglishWords:(BOOL)wordCompletion {
    // SET_INPUT_STYLE bits: bit 0 English style, bit 1 word completion.
    const uint32_t bits = 1u | (wordCompletion ? 2u : 0u);
    const uint32_t id = _sessionID;
    const bool private_box = _privateBox;
    return [self statusResultFrom:[id, bits, private_box](SessionManager& sessions) {
      return zhiyi::mac::dispatch_set_input_style(sessions, id, bits, private_box);
    }];
}

- (ZYBStatusResult*)setTraditionalMethod:(ZYBTraditionalMethod)method {
    // SET_INPUT_STYLE bits: bit 3 zhuyin, bit 4 粵拼. Another value is not a method: nothing is
    // sent (no bit would be full pinyin) and the answer is ZYBStatusProcessFailed, as for a table
    // number out of range.
    if (method != ZYBTraditionalMethodZhuyin && method != ZYBTraditionalMethodJyutping) {
        if ([self isEnded]) return zyb::failed_status_result(ZYBStatusInvalidSession);
        return zyb::failed_status_result(ZYBStatusProcessFailed);
    }
    const uint32_t bits = method == ZYBTraditionalMethodZhuyin ? 8u : 16u;
    const uint32_t id = _sessionID;
    const bool private_box = _privateBox;
    return [self statusResultFrom:[id, bits, private_box](SessionManager& sessions) {
      return zhiyi::mac::dispatch_set_input_style(sessions, id, bits, private_box);
    }];
}

- (ZYBStatusResult*)setTraditionalTable:(NSUInteger)table {
    // SET_INPUT_STYLE bit 5 with the table number from bit 8 (mac/core answers one out of range
    // with ERR_UNKNOWN_COMMAND); a number too large for the bits is out of range too.
    const uint32_t bits =
        32u | (static_cast<uint32_t>(std::min<NSUInteger>(table, 0xFFFFu)) << 8);
    const uint32_t id = _sessionID;
    const bool private_box = _privateBox;
    return [self statusResultFrom:[id, bits, private_box](SessionManager& sessions) {
      return zhiyi::mac::dispatch_set_input_style(sessions, id, bits, private_box);
    }];
}

- (ZYBStatusResult*)syncCapsLock:(BOOL)on {
    const uint32_t id = _sessionID;
    return [self statusResultFrom:[id, on](SessionManager& sessions) {
      return zhiyi::mac::dispatch_sync_caps_lock(sessions, id, on);
    }];
}

- (void)noteShortcut {
    if ([self isEnded]) return;
    CallScope scope(&_callDepth);
    try {
        zhiyi::mac::dispatch_note_shortcut(_core->sessions(), _sessionID);
    } catch (...) {
        zyb::log_error("noteShortcut failed: exception");
    }
}

// ---- Context and privacy ----

- (BOOL)setContext:(NSString*)textBeforeCaret textRead:(BOOL)textRead newInputBox:(BOOL)newInputBox {
    if ([self isEnded]) return NO;
    if (!textRead && !newInputBox) return YES;  // nothing to send
    CallScope scope(&_callDepth);
    try {
        const uint32_t flags = (textRead ? cxxime::kContextTextRead : 0u) |
                               (newInputBox ? cxxime::kContextNewInputBox : 0u);
        const std::string text = textRead ? zyb::utf8_from_ns(context_tail(textBeforeCaret)) : std::string();
        _privateBox = NO;
        return zhiyi::mac::dispatch_set_context([self boundSessions], _sessionID, text, flags) ==
               cxxime::IPCStatus::OK;
    } catch (...) {
        zyb::log_error("setContext failed: exception");
    }
    return NO;
}

- (BOOL)setInputTargetApp:(NSString*)app windowTitle:(NSString*)windowTitle {
    if ([self isEnded]) return NO;
    CallScope scope(&_callDepth);
    try {
        return zhiyi::mac::dispatch_set_input_target(_core->sessions(), _sessionID,
                                                     zyb::utf8_from_ns(app),
                                                     zyb::utf8_from_ns(windowTitle)) ==
               cxxime::IPCStatus::OK;
    } catch (...) {
        zyb::log_error("setInputTarget failed: exception");
    }
    return NO;
}

- (BOOL)setPrivateInput:(BOOL)isPrivate {
    if ([self isEnded]) return NO;
    CallScope scope(&_callDepth);
    _privateBox = isPrivate;
    try {
        // As the Windows text service reports a password box: read, empty, private.
        const uint32_t flags = isPrivate ? cxxime::kContextTextRead | cxxime::kContextPrivate
                                         : cxxime::kContextNewInputBox;
        return zhiyi::mac::dispatch_set_context([self boundSessions], _sessionID, std::string(), flags) ==
               cxxime::IPCStatus::OK;
    } catch (...) {
        zyb::log_error("setPrivateInput failed: exception");
    }
    return NO;
}

- (BOOL)setPluginsAllowed:(BOOL)allowed {
    if ([self isEnded]) return NO;
    CallScope scope(&_callDepth);
    try {
        return _core->sessions().set_plugins_allowed(_sessionID, allowed);
    } catch (...) {
        zyb::log_error("setPluginsAllowed failed: exception");
    }
    return NO;
}

- (BOOL)setTextAfterCaret:(NSString*)text {
    if ([self isEnded]) return NO;
    CallScope scope(&_callDepth);
    try {
        std::string after = zyb::utf8_from_ns(text);
        if (after.size() > kMaxAfterBytes) {
            std::size_t end = kMaxAfterBytes;
            while (end > 0 && (static_cast<unsigned char>(after[end]) & 0xC0) == 0x80) --end;
            after.resize(end);
        }
        return zhiyi::mac::dispatch_set_text_after_caret(_core->sessions(), _sessionID, after) ==
               cxxime::IPCStatus::OK;
    } catch (...) {
        zyb::log_error("setTextAfterCaret failed: exception");
    }
    return NO;
}

// ---- 改错 (ZYBCorrection.mm) ----

- (void)beginCorrectionWithRead:(ZYBCorrectionRead)read
                           text:(NSString*)text
                     textBefore:(NSString*)textBefore
                       textRect:(NSRect)textRect
              clientWindowLevel:(NSInteger)level {
    if ([self isEnded]) return;
    [self noteShortcut];  // server_app.cc CORRECTION, kStart
    CallScope scope(&_callDepth);
    try {
        const cxxime::CorrectionStart start =
            zyb::correction_start(static_cast<cxxime::CorrectionRead>(read), text, textBefore, textRect, level);
        _correctionText = start.text;
        _core->begin_correction(_sessionID, start);
    } catch (...) {
        zyb::log_error("beginCorrection failed: exception");
    }
}

+ (NSInteger)startOfLastSentence:(NSString*)textBeforeCaret {
    try {
        const std::wstring text = zhiyi::platform::utf8_to_wide(zyb::utf8_from_ns(textBeforeCaret));
        return static_cast<NSInteger>(zyb::utf16_offsets(text)[cxxime::last_sentence(text)]);
    } catch (...) {
        zyb::log_error("startOfLastSentence failed: exception");
    }
    return static_cast<NSInteger>(textBeforeCaret.length);
}

- (BOOL)correctionOpen {
    return ![self isEnded] && _core->correction_open(_sessionID);
}

- (ZYBCorrectionAnswer)correctionKey:(uint32_t)keyCode {
    if (![self correctionOpen]) return ZYBCorrectionAnswerNone;
    CallScope scope(&_callDepth);
    try {
        return static_cast<ZYBCorrectionAnswer>(_core->correction()->key(_sessionID, keyCode));
    } catch (...) {
        zyb::log_error("correctionKey failed: exception");
    }
    return ZYBCorrectionAnswerNone;
}

- (NSArray<ZYBTextEdit*>*)correctionEdits {
    if (![self correctionOpen]) return @[];
    try {
        return zyb::text_edits(_core->correction()->edits(_sessionID), _correctionText);
    } catch (...) {
        zyb::log_error("correctionEdits failed: exception");
    }
    return @[];
}

- (void)correctionWritten:(ZYBCorrectionWrite)result {
    if (![self correctionOpen]) return;
    try {
        _core->correction()->written(_sessionID, static_cast<cxxime::CorrectionWrite>(result));
    } catch (...) {
        zyb::log_error("correctionWritten failed: exception");
    }
}

- (BOOL)closeCorrection {
    if (![self correctionOpen]) return NO;
    try {
        return _core->correction()->close(_sessionID);
    } catch (...) {
        zyb::log_error("closeCorrection failed: exception");
    }
    return NO;
}

- (void)deliverCorrectionApply {
    if ([self isEnded]) return;
    if (_callDepth > 0) {
        dispatch_async(dispatch_get_main_queue(), ^{
          [self deliverCorrectionApply];
        });
        return;
    }
    void (^block)(void) = _correctionApplyRequested;
    if (block) block();
}

// ---- Voice input ----

- (ZYBVoiceStatus*)takeVoiceStatusWithTextInBox:(BOOL)textInBox {
    uint32_t state = cxxime::kVoiceIdle;
    std::string text;
    if (zyb::VoiceFeature* voice = [self voiceInput]) {
        CallScope scope(&_callDepth);
        try {
            zyb::VoiceRecognizer recognizer;
            state = voice->take_status(_sessionID, &text, &recognizer, textInBox == YES);
            // As long as the Windows answer can hold; before it is done, `text` is the text so far.
            if (text.size() > cxxime::kMaxVoiceTextBytes) {
                text.clear();
                if (state == cxxime::kVoiceDone || state == cxxime::kVoiceDoneCommit) state = cxxime::kVoiceIdle;
            }
            // A voice plugin's text in a private box is not counted.
            if ((state == cxxime::kVoiceDone || state == cxxime::kVoiceDoneCommit) && !text.empty() &&
                (!recognizer.plugin || _core->sessions().ordinary_box(_sessionID))) {
                // Issue #78 (server_app.cc VOICE_STATUS): counted for the Profile page, with the
                // built-in model's recognition time.
                _core->sessions().count_voice_commit(
                    _sessionID, text,
                    recognizer.id.empty() ? std::string()
                                          : cxxime::ProfileStats::provider_key(recognizer.plugin, recognizer.id),
                    recognizer.name, recognizer.model_ms);
            }
        } catch (...) {
            zyb::log_error("takeVoiceStatusWithTextInBox failed: exception");
        }
    }
    return [[ZYBVoiceStatus alloc] initWithState:state text:zyb::ns_from_utf8(text)];
}

- (void)cancelVoice {
    zyb::VoiceFeature* voice = [self voiceInput];
    if (!voice) return;
    CallScope scope(&_callDepth);
    try {
        voice->cancel(_sessionID);
    } catch (...) {
        zyb::log_error("cancelVoice failed: exception");
    }
}

- (void)setVoiceAnchor:(NSRect)caret clientWindowLevel:(NSInteger)level {
    zyb::VoiceFeature* voice = [self voiceInput];
    if (!voice) return;
    CallScope scope(&_callDepth);
    try {
        voice->set_anchor(caret.origin.x, caret.origin.y, caret.size.width, caret.size.height,
                          static_cast<int32_t>(std::clamp<NSInteger>(level, INT32_MIN, INT32_MAX)));
    } catch (...) {
        zyb::log_error("setVoiceAnchor failed: exception");
    }
}

// ---- End ----

- (void)end {
    if (_ended) return;
    _ended = YES;
    _candidatesDidChange = nil;
    _correctionApplyRequested = nil;
    if (!_core) return;
    try {
        _core->end_session(_sessionID);
    } catch (...) {
        zyb::log_error("end session failed: exception");
    }
}

@end
