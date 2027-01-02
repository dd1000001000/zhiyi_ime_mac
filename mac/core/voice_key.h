// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The voice key as one input box reads it, around cxxime::KeyGestureTracker: the macOS side of
// TextService::_configure_key_gestures and _handle_key_gestures (tsf/src/text_service_gesture.cpp).
// What comes out are the key codes the engine takes (kVoiceKeyPress, kVoiceKeyRelease,
// kVoiceKeyCancel), given to the caller's `send`.
//
// The bindings are the Windows ones: the combination shortcuts.voice_input, and every
// Shift / Control / Option that ascii_composer.switch_key binds to "toggle_voice", both only with
// voice.enable. voice.key_mode "tap": a press of the combination, or a tap of the modifier, starts
// or stops recording. "hold": the modifier records while held (from shortcuts.hold_ms on).
// A modifier that picks the second or third candidate (shortcuts.select_second_third) is no voice key
// while there are candidates to pick (issue #98): the shell says when, set_candidates_to_pick.
//
// What differs, because InputMethodKit delivers no key up for a key that is not a modifier:
//  * the combination is never held: it starts and stops by presses in both modes (service_config
//    below gives the voice service "tap" when no modifier can be held, so that a pause still ends
//    a recording);
//  * the shell says when a modifier's release is no tap (`spoiled`: its own rule for every tapped
//    modifier, a press that lasted too long or with the selection moved meanwhile);
//  * "tap" runs no timer, where Windows ticks while any shortcut is down: a tick here could see a
//    release before its event and make a tap of a press the shell was about to call none. A
//    release that never came is forgotten at the modifier's next down instead.
//
// Not thread safe: the main thread's.
#ifndef ZHIYI_MAC_VOICE_KEY_H_
#define ZHIYI_MAC_VOICE_KEY_H_

#include <cstdint>
#include <functional>
#include <memory>
#include <string>
#include <vector>

#include <cxxime/config.h>
#include <cxxime/key_gesture.h>

namespace zhiyi {
namespace mac {

class VoiceKeyReader {
public:
    // Hands a voice key code to the engine; the answer's voice state (kVoice*).
    using Send = std::function<std::uint32_t(std::uint32_t key_code)>;

    // The bindings of `config`; presses in progress are forgotten when the voice key's settings
    // differ from those in force (any other setting changes nothing here).
    void configure(const cxxime::Config& config);

    // Chinese is composed (not in 混输), there are candidates and nothing is recorded: before each call
    // below, as it is then.
    void set_candidates_to_pick(bool to_pick) { candidates_to_pick_ = to_pick; }

    // A key that is no modifier went down. true: it is the voice combination (its auto-repeats
    // included), which is neither the engine's nor the application's.
    bool key_down(std::uint32_t virtual_key, std::uint32_t modifiers, bool repeat,
                  std::uint64_t now_ms, const Send& send);
    // Shift / Control / Option (the left or right virtual key) went down or up.
    void modifier(std::uint32_t virtual_key, bool down, std::uint32_t modifiers, bool spoiled,
                  std::uint64_t now_ms, const Send& send);
    // Any other key: Command, Caps Lock, a key with Command, a key without a virtual key. It makes
    // a combination of a modifier that is held.
    void other_key(std::uint64_t now_ms, const Send& send);
    // While needs_ticks(), every 30 ms or so: long presses begin, and a modifier whose release
    // never came ends when `held` says that it is up (in "tap": modifier()'s next down).
    void tick(std::uint64_t now_ms, const std::function<bool(std::uint32_t)>& held,
              const Send& send);
    // The input box lost the focus: every press ends and nothing is sent for it.
    void focus_lost(const Send& send);

    // A modifier that records while held is down.
    bool needs_ticks() const;
    // The voice key is bound to something.
    bool bound() const { return bound_; }

    // Some modifier of `config` can be held to speak.
    static bool has_modifier_binding(const cxxime::Config& config);
    // The settings the voice service gets: `config`, with voice.key_mode "tap" when it says "hold"
    // and nothing can be held.
    static std::shared_ptr<const cxxime::Config> service_config(
        const std::shared_ptr<const cxxime::Config>& config);

private:
    void handle(const std::vector<cxxime::Gesture>& gestures, const Send& send);
    // `key` picks the second or the third candidate (_select_key_position of the text service).
    bool picks_candidate(std::uint32_t key) const;

    cxxime::KeyGestureTracker tracker_;
    std::vector<cxxime::GestureBinding> bindings_;  // as the tracker has them
    std::uint32_t hold_ms_ = 0;
    std::string select_keys_;  // shortcuts.select_second_third
    bool candidates_to_pick_ = false;
    bool hold_ = false;
    bool bound_ = false;
    bool armed_ = false;  // a long press started a recording that its end must end
    std::uint32_t combination_down_ = 0;  // the combination's key last pressed, for its repeats
};

}  // namespace mac
}  // namespace zhiyi

#endif  // ZHIYI_MAC_VOICE_KEY_H_
