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

// The text before the caret that the engine uses: at most 1024 UTF-16 units (ZhiyiBridge.h).
constexpr NSUInteger kMaxContextUnits = cxxime::kMaxContextChars;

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
}

@synthesize sessionID = _sessionID;
@synthesize candidatesDidChange = _candidatesDidChange;

- (instancetype)initWithCore:(std::shared_ptr<zyb::Core>)core sessionID:(uint32_t)sessionID {
    self = [super init];
    if (self) {
        _core = std::move(core);
        _sessionID = sessionID;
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

// ---- The shared way of answering ----

- (ZYBKeyResult*)keyResultFrom:(const KeyCall&)call {
    if ([self isEnded]) return zyb::failed_key_result(ZYBStatusInvalidSession);
    CallScope scope(&_callDepth);
    try {
        return zyb::key_result_from(call(_core->sessions()));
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
        return zyb::status_result_from(call(_core->sessions()));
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
         expandedPanelSupported:NO];
}

- (ZYBKeyResult*)processKeyCode:(uint32_t)keyCode
                      modifiers:(ZYBKeyModifiers)modifiers
                        isKeyUp:(BOOL)isKeyUp
         candidateWindowVisible:(BOOL)candidateWindowVisible
          visibleCandidateCount:(uint32_t)visibleCandidateCount
                   wasComposing:(BOOL)wasComposing
                      caretText:(ZYBCaretText)caretText
         expandedPanelSupported:(BOOL)expandedPanelSupported {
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
    return [self keyResultFrom:[id, command](SessionManager& sessions) {
      return zhiyi::mac::dispatch_set_language(sessions, id, command);
    }];
}

- (ZYBLanguageTick)tickLanguage:(ZYBLanguage)language write:(BOOL)write {
    if ([self isEnded]) return ZYBLanguageTickFailed;
    cxxime::Language which;
    switch (language) {
    case ZYBLanguageSimplified: which = cxxime::Language::kHans; break;
    case ZYBLanguageTraditional: which = cxxime::Language::kHant; break;
    default: return ZYBLanguageTickFailed;  // only the two Chinese input sources tick a language
    }
    CallScope scope(&_callDepth);
    try {
        switch (_core->sessions().tick_language(which, write)) {
        case SessionManager::LanguageTick::kTicked: return ZYBLanguageTickTicked;
        case SessionManager::LanguageTick::kQueued: return ZYBLanguageTickQueued;
        case SessionManager::LanguageTick::kNotTicked: return ZYBLanguageTickNotTicked;
        case SessionManager::LanguageTick::kNoData: return ZYBLanguageTickNoData;
        case SessionManager::LanguageTick::kNotSaved: break;
        }
    } catch (...) {
        zyb::log_error("tickLanguage failed: exception");
    }
    return ZYBLanguageTickFailed;
}

- (ZYBStatusResult*)status {
    const uint32_t id = _sessionID;
    return [self statusResultFrom:[id](SessionManager& sessions) {
      return zhiyi::mac::dispatch_get_status(sessions, id);
    }];
}

- (ZYBStatusResult*)toggleChinese {
    const uint32_t id = _sessionID;
    return [self statusResultFrom:[id](SessionManager& sessions) {
      return zhiyi::mac::dispatch_toggle_chinese(sessions, id);
    }];
}

- (ZYBStatusResult*)toggleFullShape {
    const uint32_t id = _sessionID;
    return [self statusResultFrom:[id](SessionManager& sessions) {
      return zhiyi::mac::dispatch_toggle_shape(sessions, id);
    }];
}

- (ZYBStatusResult*)togglePunctuation {
    const uint32_t id = _sessionID;
    return [self statusResultFrom:[id](SessionManager& sessions) {
      return zhiyi::mac::dispatch_toggle_punct(sessions, id);
    }];
}

- (ZYBStatusResult*)switchInputMode:(ZYBInputMode)mode {
    const uint32_t id = _sessionID;
    const cxxime::InputMode engine_mode = mode == ZYBInputModeWubi    ? cxxime::InputMode::WUBI
                                          : mode == ZYBInputModeMixed ? cxxime::InputMode::MIXED
                                                                      : cxxime::InputMode::PINYIN;
    return [self statusResultFrom:[id, engine_mode](SessionManager& sessions) {
      return zhiyi::mac::dispatch_switch_input_mode(sessions, id, engine_mode);
    }];
}

- (ZYBStatusResult*)setPinyinStyle:(ZYBPinyinStyle)style {
    // SET_INPUT_STYLE bits: none full pinyin, bit 2 shuangpin. The initials style is gone (#79):
    // it is full pinyin.
    const uint32_t bits = style == ZYBPinyinStyleShuangpin ? 4u : 0u;
    const uint32_t id = _sessionID;
    return [self statusResultFrom:[id, bits](SessionManager& sessions) {
      return zhiyi::mac::dispatch_set_input_style(sessions, id, bits);
    }];
}

- (ZYBStatusResult*)setEnglishWords:(BOOL)wordCompletion {
    // SET_INPUT_STYLE bits: bit 0 English style, bit 1 word completion.
    const uint32_t bits = 1u | (wordCompletion ? 2u : 0u);
    const uint32_t id = _sessionID;
    return [self statusResultFrom:[id, bits](SessionManager& sessions) {
      return zhiyi::mac::dispatch_set_input_style(sessions, id, bits);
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
    return [self statusResultFrom:[id, bits](SessionManager& sessions) {
      return zhiyi::mac::dispatch_set_input_style(sessions, id, bits);
    }];
}

- (ZYBStatusResult*)setTraditionalTable:(NSUInteger)table {
    // SET_INPUT_STYLE bit 5 with the table number from bit 8 (mac/core answers one out of range
    // with ERR_UNKNOWN_COMMAND); a number too large for the bits is out of range too.
    const uint32_t bits =
        32u | (static_cast<uint32_t>(std::min<NSUInteger>(table, 0xFFFFu)) << 8);
    const uint32_t id = _sessionID;
    return [self statusResultFrom:[id, bits](SessionManager& sessions) {
      return zhiyi::mac::dispatch_set_input_style(sessions, id, bits);
    }];
}

- (ZYBStatusResult*)syncCapsLock:(BOOL)on {
    const uint32_t id = _sessionID;
    return [self statusResultFrom:[id, on](SessionManager& sessions) {
      return zhiyi::mac::dispatch_sync_caps_lock(sessions, id, on);
    }];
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
        return zhiyi::mac::dispatch_set_context(_core->sessions(), _sessionID, text, flags) ==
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
    try {
        // As the Windows text service reports a password box: read, empty, private.
        const uint32_t flags = isPrivate ? cxxime::kContextTextRead | cxxime::kContextPrivate
                                         : cxxime::kContextNewInputBox;
        return zhiyi::mac::dispatch_set_context(_core->sessions(), _sessionID, std::string(), flags) ==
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

// ---- Voice input ----

- (ZYBVoiceStatus*)takeVoiceStatus {
    uint32_t state = cxxime::kVoiceIdle;
    std::string text;
    if (zyb::VoiceFeature* voice = [self voiceInput]) {
        CallScope scope(&_callDepth);
        try {
            zyb::VoiceRecognizer recognizer;
            state = voice->take_status(_sessionID, &text, &recognizer);
            if ((state == cxxime::kVoiceDone || state == cxxime::kVoiceDoneCommit) && !text.empty()) {
                // Issue #78 (server_app.cc VOICE_STATUS): counted for the Profile page, with the
                // built-in model's recognition time.
                _core->sessions().count_voice_commit(
                    _sessionID, text,
                    recognizer.id.empty() ? std::string()
                                          : cxxime::ProfileStats::provider_key(recognizer.plugin, recognizer.id),
                    recognizer.name, recognizer.model_ms);
            }
        } catch (...) {
            zyb::log_error("takeVoiceStatus failed: exception");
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
    if (!_core) return;
    try {
        _core->end_session(_sessionID);
    } catch (...) {
        zyb::log_error("end session failed: exception");
    }
}

@end
