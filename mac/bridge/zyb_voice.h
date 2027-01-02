// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Voice input as the bridge sees it. zhiyi-bridge knows only these two interfaces: it links none of
// mac/voice. A build with ZHIYI_VOICE has zhiyi-bridge-voice (voice/voice_feature.h), which
// implements them over the voice service with whatever environment and microphone it is given; the
// system's come from zhiyi-bridge-voice-system (voice/system_devices.mm) alone, which only the
// input method's own entry point refers to. A service started without a VoiceFactory has no voice
// input at all.
#ifndef ZHIYI_BRIDGE_VOICE_H_
#define ZHIYI_BRIDGE_VOICE_H_

#include <cstdint>
#include <functional>
#include <memory>
#include <optional>
#include <string>

#include <cxxime/config.h>

#include "process_key_dispatch.h"
#include "session_manager.h"

namespace cxxime::plugin {
class Host;
}

namespace zyb {

// The voice key as one input controller reads it (mac/core/voice_key.h, where each call is told).
class VoiceKeys {
public:
    using Send = std::function<std::uint32_t(std::uint32_t key_code)>;
    virtual ~VoiceKeys() = default;
    virtual void configure(const cxxime::Config& config) = 0;
    virtual void set_candidates_to_pick(bool to_pick) = 0;
    virtual bool key_down(std::uint32_t virtual_key, std::uint32_t modifiers, bool repeat,
                          std::uint64_t now_ms, const Send& send) = 0;
    virtual void modifier(std::uint32_t virtual_key, bool down, std::uint32_t modifiers,
                          bool spoiled, std::uint64_t now_ms, const Send& send) = 0;
    virtual void other_key(std::uint64_t now_ms, const Send& send) = 0;
    virtual void tick(std::uint64_t now_ms, const std::function<bool(std::uint32_t)>& held,
                      const Send& send) = 0;
    virtual void focus_lost(const Send& send) = 0;
    virtual bool needs_ticks() const = 0;
};

// Who recognized a voice text (issue #78; VoiceService::Recognizer): a plugin (its id and name) or
// the built-in model (its id, and the time it took).
struct VoiceRecognizer {
    bool plugin = false;
    std::string id;
    std::string name;
    std::optional<std::uint32_t> model_ms;
};

// Voice input of one engine run: the hooks every dispatch call is given, and what the shell asks
// beside the keys. Everything is for the main thread but update_config. One start and one stop.
class VoiceFeature : public zhiyi::mac::VoiceHooks {
public:
    // `plugins`: the host a plugin chosen for voice is asked through; outlives stop().
    virtual void start(SessionManager& sessions, const std::shared_ptr<const cxxime::Config>& config,
                       cxxime::plugin::Host* plugins) = 0;
    // Drops what is going on and ends every thread and process; `sessions` is not used afterwards.
    virtual void stop() = 0;
    virtual void update_config(const std::shared_ptr<const cxxime::Config>& config) = 0;  // any thread
    // kVoice*, and when done the text (UTF-8), once, and who recognized it. `text_in_box`: the shell shows the
    // text while speaking, which is then given too (VoiceService::take_status).
    virtual std::uint32_t take_status(std::uint32_t session_id, std::string* text,
                                      VoiceRecognizer* recognizer, bool text_in_box) = 0;
    virtual void set_anchor(double x, double y, double width, double height, std::int32_t window_level) = 0;
    virtual std::unique_ptr<VoiceKeys> make_keys() = 0;
    // kOwnVoiceRequest (the voice sample, zy_voice_sample.h): the answer. Not on the main thread, which it
    // asks and waits for. After end_requests() (main thread) every answer comes at once: "unavailable".
    virtual std::string own_voice(const std::string& request) = 0;
    virtual void end_requests() = 0;
};

// Makes the voice input of a run (again after a data folder move). Main thread.
using VoiceFactory = std::function<std::unique_ptr<VoiceFeature>()>;

}  // namespace zyb

#endif  // ZHIYI_BRIDGE_VOICE_H_
