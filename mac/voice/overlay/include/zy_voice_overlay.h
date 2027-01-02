// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Voice input's window on macOS (docs/voice-input.md), the C face of mac/voice/overlay. It has the
// shape of mac/voice/voice_overlay_mac.h (class VoiceOverlay): a bar at the bottom of the screen the
// caret is on that shows the recording (microphone, waveform, stop button, and the text recognized
// so far), "Recognizing", or a short message that goes away by itself. It never takes the focus.
//
// Threads. Every function may be called from any thread, and none of them waits for the main
// thread: a call changes the state under a short lock and, when the window must change, queues the
// change on the main queue (add_level only changes the state: the animation reads it). So a call
// returns before the window shows it, and nothing happens while the main run loop does not run.
// Calls made from one thread take effect in their order; the window shows the latest state.
//
// The stop button's function is called on the main thread (Windows calls it on the window's
// thread), only while the state is "listening". It may call any function here, `stop` included.
//
// Lifetime. The handle is valid from `start` until `stop`; the caller must not use it afterwards,
// and must not call `stop` while another thread is inside a function with the same handle. When
// `stop` is called on the main thread the window is gone and the button's function is not called
// again once it returns. Called on another thread, no new call of the function begins after it
// returns, but one that is already running on the main thread may still be running.
#ifndef ZHIYI_VOICE_OVERLAY_H_
#define ZHIYI_VOICE_OVERLAY_H_

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct zy_voice_overlay zy_voice_overlay;

typedef void (*zy_voice_overlay_stop_fn)(void* context);

// VoiceOverlay::Message (server/src/voice_ui.h), in its order; values past kShortened are
// macOS additions.
enum {
    ZY_VOICE_MESSAGE_NO_SPEECH = 0,       // kNoSpeech
    ZY_VOICE_MESSAGE_NO_TEXT = 1,         // kNoText
    ZY_VOICE_MESSAGE_NO_MICROPHONE = 2,   // kNoMicrophone
    ZY_VOICE_MESSAGE_MICROPHONE_DENIED = 3,  // kMicrophoneDenied (points to System Settings)
    ZY_VOICE_MESSAGE_MICROPHONE_FAILED = 4,  // kMicrophoneFailed
    ZY_VOICE_MESSAGE_NO_MODEL = 5,        // kNoModel
    ZY_VOICE_MESSAGE_DISABLED = 6,        // kDisabled
    ZY_VOICE_MESSAGE_RESTART_PROGRAM = 7,  // kRestartProgram
    ZY_VOICE_MESSAGE_FAILED = 8,          // kFailed
    // A voice plugin.
    ZY_VOICE_MESSAGE_PLUGIN_NOT_READY = 9,          // kPluginNotReady
    ZY_VOICE_MESSAGE_PLUGIN_LOADING = 10,           // kPluginLoading
    ZY_VOICE_MESSAGE_PLUGIN_FAILED = 11,            // kPluginFailed
    ZY_VOICE_MESSAGE_PLUGIN_TIMEOUT = 12,           // kPluginTimeout
    ZY_VOICE_MESSAGE_PLUGIN_PRIVATE = 13,           // kPluginPrivate
    ZY_VOICE_MESSAGE_PLUGIN_SETTINGS_CHANGED = 14,  // kPluginSettingsChanged
    ZY_VOICE_MESSAGE_PLUGIN_LANGUAGE = 15,          // kPluginLanguage
    // "Only my own voice": someone spoke, but not the user of the voice sample.
    ZY_VOICE_MESSAGE_OWN_VOICE_NOT_FOUND = 16,      // kOwnVoiceNotFound
    // The text was too long: only its beginning is typed.
    ZY_VOICE_MESSAGE_SHORTENED = 17,                // kShortened
    // macOS: the system has just been asked for the microphone; nothing was recorded.
    ZY_VOICE_MESSAGE_MICROPHONE_ASK = 18,
    // macOS: a password field or secure keyboard entry; recording is refused or dropped.
    ZY_VOICE_MESSAGE_SECURE_INPUT = 19,
};

// The colours of the candidate window's theme the bar uses, each 0xBBGGRR as in themes.json and
// cxxime::Config::SchemeColors (only the low 24 bits count). From the scheme named by the
// configuration, as build_theme_from_config (ui/src/theme.cc) takes them:
typedef struct zy_voice_overlay_theme {
    uint32_t background;    // back_color
    uint32_t border;        // border_color
    uint32_t text;          // candidate_text_color
    uint32_t comment_text;  // comment_text_color
    uint32_t accent;        // hilited_candidate_back_color
    uint32_t accent_text;   // hilited_candidate_text_color
} zy_voice_overlay_theme;

// Lets the bar have a real window, for the life of the process. Until it was called nothing here
// ever makes one (the other functions work, and show nothing): only the running input method calls
// it, never a test, a self-test or headless typing. Any thread.
void zy_voice_overlay_enable_window(void);

// VoiceOverlay::start. `stop_clicked` may be NULL. Does not fail (never returns NULL). The window
// itself is made on the main thread the first time something is to be shown.
zy_voice_overlay* zy_voice_overlay_start(zy_voice_overlay_stop_fn stop_clicked, void* context);

// VoiceOverlay::stop and the destructor: hides the window and frees the handle. NULL is allowed.
void zy_voice_overlay_stop(zy_voice_overlay* overlay);

// VoiceOverlay::update_config. `ui_language` is the configuration's ui.language ("zh-CN",
// "en-US", "auto"; NULL is "auto": the system's language). `theme` NULL: the light or dark
// colours (moon_light / moon_dark) by the system's appearance. `font_family` NULL, empty or not
// installed: the system font. All three are copied.
void zy_voice_overlay_update_config(zy_voice_overlay* overlay, const char* ui_language,
                                    const zy_voice_overlay_theme* theme, const char* font_family);

void zy_voice_overlay_show_listening(zy_voice_overlay* overlay);

// The level of the last 32 ms (0..1) and whether someone is speaking.
void zy_voice_overlay_add_level(zy_voice_overlay* overlay, float level, bool speaking);

// The text recognized so far while recording, `length` bytes of UTF-8 ("" or NULL: none).
// Ignored unless listening; cleared by show_listening. Its end is shown when it is long.
void zy_voice_overlay_show_partial(zy_voice_overlay* overlay, const char* utf8, size_t length);

// The recording ends by itself in `seconds`: said at the stop button, the waveform being short then.
// Negative: not said. Ignored unless listening; cleared by show_listening.
void zy_voice_overlay_show_time_left(zy_voice_overlay* overlay, int32_t seconds);

void zy_voice_overlay_show_recognizing(zy_voice_overlay* overlay);

// The same while a voice plugin recognizes: after the label the seconds waited and the plugin's
// name (`length` bytes of UTF-8; at most 40 characters are shown). `keep_text`: the text last shown
// while speaking stays, greyed, after the dots (not the "\u2192 name" shown before there was any).
void zy_voice_overlay_show_recognizing_plugin(zy_voice_overlay* overlay, const char* name, size_t length,
                                              int32_t seconds, bool keep_text);

// A ZY_VOICE_MESSAGE_* value (anything else is ignored). Goes away after 2.2 s.
void zy_voice_overlay_show_message(zy_voice_overlay* overlay, int32_t message);

// The same with a text of its own (`length` bytes of UTF-8, "\u26A0 plugin: why") in the place of the
// message's words; "" or NULL: the words. One too long for the bar is cut in its middle.
void zy_voice_overlay_show_trouble(zy_voice_overlay* overlay, int32_t message, const char* utf8, size_t length);

void zy_voice_overlay_hide(zy_voice_overlay* overlay);

// macOS only (Windows asks for the foreground window's screen itself). Where the caret is, in
// screen coordinates with y upward, as IMKTextInput gives it, and the level of the client's
// window: the bar goes to the bottom of that screen, above that window. Call it before the voice
// key is handled, and again when the caret moves to another field. A rectangle of all zeros (or
// not finite) means "unknown": the screen with the keyboard focus is used.
void zy_voice_overlay_set_anchor(zy_voice_overlay* overlay, double x, double y, double width,
                                 double height, int32_t client_window_level);

#ifdef __cplusplus
}  // extern "C"
#endif

#endif  // ZHIYI_VOICE_OVERLAY_H_
