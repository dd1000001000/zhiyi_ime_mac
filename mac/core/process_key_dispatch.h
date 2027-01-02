// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the macOS input method calls instead of the server's pipe handler: the requests of
// server/src/server_app.cc (ServerApp::handle_request) that a client sends, answered from
// SessionManager in the same process, and the decoding of the answer that tsf/src does
// (engine_response.cpp, and the eaten decision of text_service_response.cpp / text_service_key.cpp).
// Portable C++17: no Cocoa, no Windows code; the Swift side only moves values in and out.
//
// Threads. Every function here is for the input method's main thread (the IMK thread), one call at
// a time, as the SessionManager functions it calls (see the thread list in session_manager.h):
// none of them waits for a dictionary reload, a settings write or a disk write. Never call
// SessionManager::process_key (or select_candidate and the others) around these from another
// thread: the answer would not go through the same decoding.
//
// Text. Everything handed to the shell is UTF-8 (std::string), except the preedit that goes to
// setMarkedText, which comes as UTF-16 code units (std::u16string) with every offset in UTF-16
// code units, never in wchar_t (4 bytes here). Key codes are the Windows virtual-key values
// (zhiyi/vk_codes.h); the bridge translates macOS key codes before it calls.
#ifndef ZHIYI_MAC_CORE_PROCESS_KEY_DISPATCH_H_
#define ZHIYI_MAC_CORE_PROCESS_KEY_DISPATCH_H_

#include <cstddef>
#include <cstdint>
#include <optional>
#include <string>
#include <vector>

#include <cxxime/candidate.h>
#include <cxxime/candidate_presentation.h>
#include <cxxime/engine.h>
#include <cxxime/ipc_protocol.h>
#include <cxxime/key_event.h>
#include <cxxime/mixed_view.h>

#include "session_manager.h"

namespace zhiyi {
namespace mac {

// Voice input (a build with ZHIYI_VOICE: mac/voice's VoiceHooksMac). With no hooks the voice
// requests of the engine are dropped; the bridge then also gives a session neither the VoiceInput
// nor the VoiceKey capability. The interface follows what ServerApp does with its VoiceService.
class VoiceHooks {
public:
    virtual ~VoiceHooks() = default;
    virtual void toggle(uint32_t session_id) = 0;  // the voice key
    virtual void finish(uint32_t session_id) = 0;  // stop and recognize
    virtual void cancel(uint32_t session_id) = 0;  // Esc while recording
    virtual uint32_t state(uint32_t session_id) = 0;  // cxxime::kVoice*
    virtual void focus_in(uint32_t session_id) = 0;
    virtual void focus_out(uint32_t session_id) = 0;
    virtual void session_ended(uint32_t session_id) = 0;
};

// The composition as setMarkedText wants it. All offsets are UTF-16 code units into `text`.
struct PreeditText {
    std::u16string text;
    std::size_t cursor = 0;
    std::size_t converted_prefix = 0;
    std::size_t focused_start = 0;
    std::size_t focused_end = 0;
    // Aux codes (docs/aux-code.md): units at the end of `text` that are the lead key and letters.
    std::size_t aux_suffix = 0;
    // Issue #64: the keys the highlighted candidate reads as other letters, drawn faded, in order.
    // Inside the active text (after the converted prefix, before the aux suffix).
    cxxime::KeyRanges corrected;
};

// The composition and candidates of one answer, decoded as engine_response.cpp does.
struct DecodedPresentation {
    // The preedit as the engine gave it, with the syllable boundaries it marks (an apostrophe
    // between pinyin syllables; a space between the groups of a Wubi sentence, issue #152): what the
    // candidate window shows ("popup" preedit).
    PreeditText display_preedit;
    // The same without those boundaries after the converted prefix: what stays in the text
    // field if the application ends the composition by itself.
    PreeditText logical_preedit;
    // The focused part of the display preedit in UTF-8 bytes, for the candidate window.
    std::size_t display_focused_start_bytes = 0;
    std::size_t display_focused_end_bytes = 0;
    // The corrected keys (PreeditText::corrected) of the display preedit in UTF-8 bytes.
    cxxime::KeyRanges corrected_bytes;
    bool has_syllable_boundaries = false;
    bool letter_labels = false;  // V mode: candidates labelled a, b, c ...
    // PR #88 (PreeditPresentationFlag::CompositionOnly): nothing to offer but the text typed
    // (English begun by Shift+letter, Zhuyin while its window is shut). Sent only to a session
    // made with kClientCapabilityCompositionOnly; the shell then shows no candidate window while
    // the marked text shows the typing.
    bool composition_only = false;
    // Issue #103 (PreeditPresentationFlag::Sentence): the words of a sentence are being edited. Sent only
    // to a session made with kClientCapabilityWordEditing; the marked text is then the preedit,
    // whatever style.preedit_type says.
    bool sentence = false;
    // The aux codes (PreeditText::aux_suffix) match no candidate: nothing is highlighted and
    // Enter commits the typed text.
    bool aux_error = false;
    // The page as the Windows candidate window gets it (items, offset, extent, highlighted);
    // page_size is the number of items shown, 9 when there are none.
    cxxime::CandidatePresentationPage candidates;
    // Page n of N for the window, as the server's response counted them (N grows by one while
    // the engine may know more candidates).
    uint32_t page_current = 1;
    uint32_t page_total = 1;
};

// What one request answered, the decoded ProcessKeyResult.
struct KeyDispatchOutput {
    // OK; ERR_INVALID_SESSION (no such session: create one and send the key again);
    // ERR_STALE_CANDIDATE (a click on a page that is not the one shown any more: the page in
    // `presentation` is the current one); ERR_ENGINE_PROCESS_FAILED (the engine could not use
    // the key or click, or what it answered was not valid text; then `presentation` is empty).
    cxxime::IPCStatus status = cxxime::IPCStatus::ERR_INVALID_SESSION;
    cxxime::ProcessResult result = cxxime::ProcessResult::REJECTED;
    // The key was used up although it committed nothing (a mode switch, Esc closing next words).
    bool key_handled = false;
    // Text to insert, UTF-8, new lines as "\n" (a multi-line quick phrase comes as "\r\n" from
    // the engine, as on Windows). Applied before the preedit, in the same step.
    std::string commit_text;
    // A composition is open (preedit and candidates are in `presentation`), or, with `predicting`
    // and no composition, the page of words that may follow the last commit (next words).
    bool composing = false;
    bool predicting = false;
    // The preedit and its offsets as the engine gave them (UTF-8 bytes); `presentation` has them
    // in UTF-16.
    std::string preedit;
    std::size_t preedit_cursor_bytes = 0;
    std::size_t converted_prefix_bytes = 0;
    DecodedPresentation presentation;
    // The page the answer shows; a click on it is sent back with this value
    // (SessionManager::select_candidate), so that a click on an older page is refused.
    uint64_t candidate_revision = 0;
    cxxime::ImeStatus ime_status;
    cxxime::Engine::VoiceRequest voice_request = cxxime::Engine::VoiceRequest::kNone;
    uint32_t voice_state = cxxime::kVoiceIdle;  // cxxime::kVoice*, from the hooks

    // The application does not get this key (key down), by the rule of the Windows text service
    // (see dispatch_process_key). Meaningful for key requests only.
    bool eaten = false;
    // Key up: whether the text service reports it handled (status OK and key_handled or eaten).
    bool key_up_handled = false;

    // Issue #63: how far the caret moves after `commit_text` is inserted, in UTF-16 units: -1 puts
    // it between a pair of symbols just committed, 1 steps over a closing symbol right after the
    // caret (with no commit text: the key typed it again). As the text service checks it
    // (caret_shift_after_commit): 0 while composing, and only 1 or -len16(commit_text) <= shift < 0;
    // anything else is 0.
    int32_t caret_shift = 0;
    // Issue #69: the session's expanded candidate panel after the request, as the server gives
    // its window with every answer (server_app.cc, set_expanded_view). Present when the panel is
    // open or allowed for this session (the closed bar then keeps the button's room); absent with
    // the panel off, with no session, or when the view fails its checks (decode_expanded_view).
    std::optional<cxxime::ExpandedCandidateView> expanded;
    // 混输: the line the candidate window draws above the words of a group, while one is open (offsets in UTF-8
    // bytes, on character boundaries). Its `candidate_revision` is this answer's unless another thread's answer came
    // in between; the RefreshNotifier has run then.
    std::optional<cxxime::MixedView> mixed;
};

// ---- Decoding (pure functions: no session, no lock) ----

// The answer of any ProcessKeyResult-returning request, as ServerApp's fill_process_response and
// the text service's decode_engine_presentation turn it into what is shown. Checks what they
// check: the text is valid UTF-8 without NUL, the offsets are on character boundaries, the
// converted prefix is not after the cursor, the focused range is inside the preedit and not
// before the converted prefix, no unknown presentation flag, an aux-code suffix whose flag and
// length agree (the error flag only with it) and that starts on a character after the converted
// prefix. When one of these fails the status
// is ERR_ENGINE_PROCESS_FAILED, the commit text or the presentation is left out and `composing`
// stays as it was, exactly as the Windows server answers. The same goes for a commit text or a
// preedit of 256 bytes or more (1024 for a session made with kClientCapabilityLongText; both may
// be long in one answer here) and a candidate of 256 bytes or more: the Windows answer has no room for it (the engine
// does not commit such a candidate either, but a long custom phrase can be one, and then every
// key fails while it is on the page, on Windows and here). Candidate comments are not cut to fit
// (nothing is copied into a fixed field here). At most cxxime::kCandidateCapacity items are
// returned.
// `key_handled` and `was_composing` (whether the shell shows a composition) are the inputs of
// `eaten`; for requests that are not keys pass false (the answer's eaten is then meaningless).
KeyDispatchOutput decode_process_key_result(const ProcessKeyResult& result, bool key_handled,
                                            bool was_composing);
inline KeyDispatchOutput decode_process_key_result(const ProcessKeyResult& result) {
    return decode_process_key_result(result, false, false);
}

// UTF-8 text to UTF-16 as the text service converts it (strict). `bytes` is a byte offset into
// `text`; false when it is not on a character boundary or the text is not valid UTF-8.
bool utf8_prefix_to_utf16_units(const std::string& text, std::size_t bytes, std::size_t* units);

// "\r\n" to "\n". Other carriage returns stay.
std::string normalize_commit_newlines(const std::string& text);

// Issue #69: an expanded panel view as the window may draw it; nullopt when the panel is neither
// open nor allowed (the window keeps no view then), or when the view is not sound: cells and
// places differ in number or exceed cxxime::kExpandedCandidateCapacity, or a cell's text is
// empty, not valid UTF-8 or too long for a candidate. A comment or a gloss that is not valid text
// is cleared (the cell stays), as for the page.
std::optional<cxxime::ExpandedCandidateView> decode_expanded_view(
    const cxxime::ExpandedCandidateView& view);

// 混输's line as the window may draw it; nullopt when none is open, or a text or an offset is not
// sound.
std::optional<cxxime::MixedView> decode_mixed_view(const cxxime::MixedView& view);

// 改错: one change to the text in the program, in UTF-16 units.
struct TextChange {
    std::size_t start = 0;
    std::size_t length = 0;
    std::u16string text;
};
// The changes of CorrectionService::edits (which count characters) for `text`, the text that was
// sent with CorrectionStart, in order. To be written last first, so that the offsets stay right.
// nullopt when they are not sound; an empty list changes nothing.
std::optional<std::vector<TextChange>> decode_correction_edits(const std::string& encoded,
                                                               const std::string& text);

// ---- PROCESS_KEY ----

struct KeyDispatchInput {
    uint32_t session_id = 0;
    // keycode in Windows virtual-key values, modifiers as cxxime::kKeyModifier* (Caps Lock
    // included: the engine takes the physical state from the first key it sees).
    cxxime::KeyEvent event;
    // The shell's candidate window is on screen and shows `shell_visible_count` candidates.
    // (The Windows server also knows a presenter of its own, SERVER, which does not exist here.)
    // With the window hidden the engine is told no candidate is visible. A count of 0 with the
    // window shown means one.
    bool candidate_panel_visible = false;
    uint32_t shell_visible_count = 0;
    // The shell has marked text (a composition) open for this client now: the text service's
    // `_composing`.
    bool was_composing = false;
    // Issue #63: the characters around the caret, read with the key (punctuation.auto_pair pairs
    // symbols only when `caret.readable`; engine.auto_space needs `caret.before` only, with
    // `caret.before_only`). The default reads nothing: no pairing, no space.
    cxxime::CaretText caret;
    // Issue #69: the shell's window draws the expanded panel for this session, so Down may open
    // it (the server's "presenter is SERVER"). Only for a session made with
    // kClientCapabilityExpandedPanel; the shell sends it with every key, not a measured count.
    bool expand_supported = false;
    // The shell asked whether the input box is private, and it is not: the diagnostic log may say
    // what was typed (the request's kKeyTypedMayBeLogged). The session's own private state still
    // decides against it.
    bool typed_may_be_logged = false;
    // The system repeats a key that is held (NSEvent.isARepeat): the key of 混输 switches once for a
    // press. Key downs only.
    bool is_repeat = false;
    // The input box is known to be private (a password box): a switch of the language is not
    // remembered for the application (kAppLanguagePrivate).
    bool private_box = false;
};

// One key down or key up. In order, as the server and the text service do:
//  0. the key of 混输 (cxxime::active_mixed_shortcut, issue #150) goes to
//     SessionManager::try_legacy_mixed_key, with the repeat: 混输 begins, or the language typed before
//     it comes back. The answer is a whole one, and the engine does not see the key. When 混输 cannot
//     be used now (its model has just gone) the application gets the key;
//  1. the visible candidate count (shared/key_gesture: cxxime::candidate_ui_visible_count, the
//     function the server uses; presenter LOCAL with the window shown, NONE otherwise);
//  2. SessionManager::process_key, with the caret text, expand_supported, typed_may_be_logged, and
//     whether that count is only assumed (the window is shown and has not said how many it draws:
//     next words then keep the last measured page for a quick Tab or arrow key);
//  3. key_handled: the engine said so, or the result is SWITCH_INPUT_MODE,
//     INPUT_MODE_SHORTCUT_HANDLED, TOGGLE_ENGLISH_STYLE or CYCLE_INPUT_STYLE (not TOGGLE_SHAPE
//     and TOGGLE_PUNCT: the Windows server does not set it for them);
//  4. voice requests go to `voice` (dropped when it is null);
//  5. an OK answer to a rejected key while composing is answered ERR_ENGINE_PROCESS_FAILED, as the
//     server does (the text service still shows the composition and eats the key down; for a key
//     up it is not "handled");
//  6. the answer is decoded (decode_process_key_result) and the eaten decision made.
//
// The eaten decision is that of TextService::_apply_engine_response: eaten when the answer has
// commit text, when a composition is open, or when next words are shown and the key was handled;
// else (status OK or ERR_STALE_CANDIDATE, nothing committed) when the shell had a composition
// open (`was_composing`) or the key was handled; otherwise not eaten and the key goes to the
// application. A key that fails to decode or has no session is not eaten (a commit in the same
// answer is). The Windows text service has two more reasons to let a first key through (its
// edit session failing before the host was touched): the adapter knows those, not this function.
//
// Caps Lock (VK_CAPITAL) is the text service's own rule and is applied here: the key down goes to
// the engine and is always eaten; the key up is not sent to the engine and is always eaten (the
// answer then holds the switch states only, `key_up_handled` true). The adapter sets the Caps
// Lock bit of the modifiers of a VK_CAPITAL event to the state of the lock after the key (the
// text service reads it from the system), and for any other key to the state of the lock now:
// the engine then follows a lock that was switched while another program had the focus (it
// compares that bit with its own on every key, as the text service's SYNC_CAPS_LOCK does before
// the key; dispatch_sync_caps_lock is for a change reported without a key).
//
// Known consequence: a TOGGLE_SHAPE or TOGGLE_PUNCT key that is pressed
// while nothing is composing is not eaten by this rule (key_handled is false for them), and an
// engine ACCEPTED with no composition is not eaten either. On Windows Shift+Space and Ctrl+. are
// taken by the text service before PROCESS_KEY (preserved keys and its gesture code, which call
// the TOGGLE_SHAPE / TOGGLE_PUNCT requests: dispatch_toggle_shape / dispatch_toggle_punct here);
// PROCESS_KEY only sees them as a fallback. The macOS adapter passes the key down and eats a key
// down whose result is TOGGLE_SHAPE or TOGGLE_PUNCT, whatever `eaten` says; it must not also call
// those two functions, which would switch back.
KeyDispatchOutput dispatch_process_key(SessionManager& sessions, const KeyDispatchInput& input,
                                       VoiceHooks* voice = nullptr);

// ---- The other requests of a client (server_app.cc handle_request) ----

struct SessionStart {
    uint32_t session_id = 0;  // 0: no session could be made (status says why)
    cxxime::IPCStatus status = cxxime::IPCStatus::ERR_ENGINE_NOT_INITIALIZED;
    // The revision of the page of a new session: 1 with kClientCapabilitySegmentedSelection, else
    // 0 (START_SESSION's answer).
    uint64_t candidate_revision = 0;
};
// `app_key`: the application's key for its own input state (application_key; empty: not known, or
// input_methods.memory_scope is not "app"). MixedShortcut is set here: dispatch_process_key takes the
// key of 混输 itself.
// The capabilities the macOS shell asks for: SegmentedSelection | SegmentedPreeditPresentation |
// CandidateRefresh | NextWords (the last two need a RefreshNotifier) | NextWordKeys | AuxCode |
// LongContext | LongText (a line of 混输 longer than 255 bytes) | Correction (改错) | WordEditing |
// MethodCommit (StatusOutput::committed), VoiceInput and VoiceKey with voice input, and ExpandedPanel when its candidate window draws the
// expanded panel and sends its clicks and wheel steps (dispatch_select_global_candidate,
// dispatch_expanded_panel).
SessionStart start_session(SessionManager& sessions, uint64_t client_capabilities,
                           const std::string& app_key = {});
// The key of an application's own input state (issue #134, app_languages.json): SHA-256 of "bundle:" and
// its bundle identifier in lower case, 64 hexadecimal digits. The name itself is not kept. "" for an
// empty identifier, which must never stand for an application.
std::string application_key(const std::string& bundle_identifier);
// Before a request of a session whose application is known (server_app.cc does it for every request):
// nothing while the setting is off.
void bind_application(SessionManager& sessions, uint32_t session_id, const std::string& app_key);
void end_session(SessionManager& sessions, uint32_t session_id, VoiceHooks* voice = nullptr);

// Every request below that answers a KeyDispatchOutput for a session fills `expanded` from the
// session's panel after the request, as the server does after every request.

// A click on candidate `index` (from 0) of the page with `candidate_revision`.
KeyDispatchOutput dispatch_select_candidate(SessionManager& sessions, uint32_t session_id,
                                            int index, uint64_t candidate_revision);
// Issue #69 SELECT_GLOBAL_CANDIDATE: a click on a cell of the expanded panel; `global_index` is
// the cell's global index (ExpandedCandidateView::first_index + its place), `candidate_revision`
// the revision of the page the panel was drawn with.
KeyDispatchOutput dispatch_select_global_candidate(SessionManager& sessions, uint32_t session_id,
                                                   int global_index, uint64_t candidate_revision);
// Issue #69 EXPANDED_PANEL: the panel's button (kOpen, kClose) or a wheel step on it (kStepNext,
// kStepPrevious). `candidate_panel_visible` and `shell_visible_count` are the window's, as for a
// key; with the window hidden the engine keeps the count it opened the panel with.
// ERR_ENGINE_PROCESS_FAILED when nothing is typed or the action is unknown (nothing changes).
KeyDispatchOutput dispatch_expanded_panel(SessionManager& sessions, uint32_t session_id,
                                          cxxime::ExpandedPanelAction action,
                                          bool candidate_panel_visible,
                                          uint32_t shell_visible_count, bool expand_supported);
// The input box lost the composition (the application asked, or the window changed): the engine
// commits what is typed, or drops it.
KeyDispatchOutput dispatch_commit_composition(SessionManager& sessions, uint32_t session_id);
KeyDispatchOutput dispatch_clear_composition(SessionManager& sessions, uint32_t session_id);
KeyDispatchOutput dispatch_focus_in(SessionManager& sessions, uint32_t session_id,
                                    VoiceHooks* voice = nullptr);
KeyDispatchOutput dispatch_focus_out(SessionManager& sessions, uint32_t session_id,
                                     VoiceHooks* voice = nullptr);
// The session's composition and candidates now, no key (after the RefreshNotifier ran). In 混输 the
// answer may have commit text (a Space or Enter waited for the model's sentence): it is put in
// first, as for a key, with what goes on composing after it, or the next words.
KeyDispatchOutput dispatch_refresh_candidates(SessionManager& sessions, uint32_t session_id);
KeyDispatchOutput dispatch_set_chinese_mode(SessionManager& sessions, uint32_t session_id,
                                            bool chinese_mode);
// `private_box` of the switches below: KeyDispatchInput::private_box.
// Issue #62 SET_LANGUAGE: Simplified, English, Traditional, 混输 (kMixedTyping), or the next ticked language (kNext,
// as a tapped Shift), or into 混输 and back to what was typed with before (kToggleMixed; `key_handled` says
// whether it switched). Answered like SET_CHINESE_MODE: the letters being typed are committed as
// they are. A language that is not ticked (or Traditional without its data, 混输 without its model) changes nothing; an
// unknown value is left to the session manager, which changes nothing either.
KeyDispatchOutput dispatch_set_language(SessionManager& sessions, uint32_t session_id,
                                        cxxime::LanguageCommand language,
                                        bool private_box = false);

// Requests that answer with the switch states only.
struct StatusOutput {
    cxxime::IPCStatus status = cxxime::IPCStatus::ERR_INVALID_SESSION;
    cxxime::ImeStatus ime_status;
    bool ascii_mode = false;  // !ime_status.chinese_mode()
    // Issue #115: what was being typed goes in, because dispatch_switch_input_mode or dispatch_set_input_style
    // chose another method: a whole answer, applied as a key's. Its commit_text is not empty. Only for a
    // session made with kClientCapabilityMethodCommit.
    std::optional<KeyDispatchOutput> committed;
};
StatusOutput dispatch_get_status(SessionManager& sessions, uint32_t session_id);
StatusOutput dispatch_toggle_chinese(SessionManager& sessions, uint32_t session_id, bool private_box = false);
StatusOutput dispatch_toggle_shape(SessionManager& sessions, uint32_t session_id, bool private_box = false);
StatusOutput dispatch_toggle_punct(SessionManager& sessions, uint32_t session_id, bool private_box = false);
StatusOutput dispatch_switch_input_mode(SessionManager& sessions, uint32_t session_id,
                                        cxxime::InputMode mode, bool private_box = false);
// SET_INPUT_STYLE (server_app.cc 1.9.0): bit 0 English style (bit 1: word completion); bit 5
// Traditional's table method cxxime::kStatusTableMethods[bits >> 8] (issue #76 S11; a number
// of kStatusTableCount or more is ERR_UNKNOWN_COMMAND and changes nothing); bit 3 Traditional's
// zhuyin, bit 4 its 粵拼 (issue #62); else the pinyin style, bit 2 shuangpin, none full pinyin.
// Bit 1 without bit 0 was the initials style, which Windows 1.8.3 removed (#79): it reads as
// full pinyin. In that order: the first bit set decides.
StatusOutput dispatch_set_input_style(SessionManager& sessions, uint32_t session_id,
                                      uint32_t bits, bool private_box = false);
// The Caps Lock state the system reports (SYNC_CAPS_LOCK), as modifier bits (0x08).
StatusOutput dispatch_sync_caps_lock(SessionManager& sessions, uint32_t session_id,
                                     bool caps_lock);

// A shortcut the shell ran itself (issue #98): the Shift or Ctrl held with it is no tapped one. Nothing for a
// session that is not there.
void dispatch_note_shortcut(SessionManager& sessions, uint32_t session_id);

cxxime::IPCStatus dispatch_set_input_target(SessionManager& sessions, uint32_t session_id,
                                            const std::string& app,
                                            const std::string& window_title);
// The text before the caret; flags: cxxime::kContextTextRead | cxxime::kContextNewInputBox |
// cxxime::kContextPrivate (a password field: kept until a box that is not is reported).
cxxime::IPCStatus dispatch_set_context(SessionManager& sessions, uint32_t session_id,
                                       const std::string& text, uint32_t flags);
// The text after the caret (SET_TEXT_AFTER_CARET), after dispatch_set_context, which forgets it.
// Kept only where the 0.5B model may be used.
cxxime::IPCStatus dispatch_set_text_after_caret(SessionManager& sessions, uint32_t session_id,
                                                const std::string& text);

} // namespace mac
} // namespace zhiyi

#endif // ZHIYI_MAC_CORE_PROCESS_KEY_DISPATCH_H_
