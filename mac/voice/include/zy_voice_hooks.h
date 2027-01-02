// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Voice input as the input method uses it: the hooks of mac/core/process_key_dispatch.h over the
// shared VoiceService (server/src/voice_service.h), with what macOS adds -- the microphone
// permission, secure input, and the rule that sessions are touched on the main thread only.
// README.md, "Voice service", says what the shell must call.
//
// Threads. Everything here is for the main thread (the input method's), except update_config.
// Nothing waits for the main thread from another thread.
#ifndef ZHIYI_VOICE_HOOKS_H_
#define ZHIYI_VOICE_HOOKS_H_

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <set>
#include <string>
#include <thread>

#include "process_key_dispatch.h"
#include "voice_service.h"

namespace zhiyi {
namespace mac {

// What the hooks ask of the system. make_system_voice_environment() (zy_voice_system.h) is the
// real one; the tests give their own.
class VoiceEnvironment {
public:
    enum class Microphone {
        kNotDetermined,  // the system has not asked the user yet
        kGranted,
        kDenied,  // or restricted
    };
    virtual ~VoiceEnvironment() = default;
    // Main thread.
    virtual Microphone microphone() = 0;
    virtual void request_microphone() = 0;  // shows the system's prompt; does not wait
    virtual bool secure_input() = 0;
    // Any thread.
    virtual bool on_main_thread() = 0;
    virtual void run_on_main(std::function<void()> task) = 0;  // later, in order; never waits
};

class VoiceHooksMac final : public VoiceHooks {
public:
    // poll: how often secure input is looked for while there is a recording or its text (only then).
    explicit VoiceHooksMac(std::shared_ptr<VoiceEnvironment> environment,
                           std::chrono::milliseconds poll = std::chrono::milliseconds(100));
    ~VoiceHooksMac() override;  // stop()

    // The host a plugin chosen for voice is asked through (VoiceService::set_plugin_host); before
    // start(), and it must outlive stop(). Without it such a plugin is "not ready".
    void set_plugin_host(cxxime::plugin::Host* host) { service_.set_plugin_host(host); }

    // `sessions`: voice_sessions() below; its functions are only ever called on the main thread
    // (`admit` is not used). An object is started once; after its stop() (which ends the
    // recognizer processes) a new object may be started, and the proxy serves again: the engine
    // of a data folder move. One at a time in a process. The audio source must be set before
    // (cxxime::voice::set_audio_source_factory).
    void start(VoiceService::Sessions sessions, const std::shared_ptr<const cxxime::Config>& config);
    // Drops what is going on, frees the sessions' keys, ends the recognizer processes and joins
    // the service's thread. Call it before the SessionManager goes.
    void stop();
    // The settings changed. From any thread (the settings writer's).
    void update_config(const std::shared_ptr<const cxxime::Config>& config);

    void toggle(uint32_t session_id) override;
    void finish(uint32_t session_id) override;
    void cancel(uint32_t session_id) override;
    uint32_t state(uint32_t session_id) override;
    void focus_in(uint32_t session_id) override;
    void focus_out(uint32_t session_id) override;
    void session_ended(uint32_t session_id) override;

    // The pipe's VOICE_STATUS: kVoice*, and when done the text (UTF-8), once, and who recognized
    // it when `recognizer` is given (issue #78). text_in_box (kVoiceStatusTextInBox, issue #117): the
    // client shows the text while speaking itself: it is given while listening and recognizing too.
    uint32_t take_status(uint32_t session_id, std::string* text,
                         VoiceService::Recognizer* recognizer = nullptr, bool text_in_box = false);
    // Where the caret is (screen coordinates, y upward) and the level of the client's window,
    // before a voice key is handled.
    void set_anchor(double x, double y, double width, double height, int32_t window_level);
    // The session whose recording or text there is now; 0 none.
    uint32_t active_session();
    // Tests: how often the poll has woken. It sleeps while there is no recording and no text.
    uint64_t poll_wakeups() const { return poll_wakeups_; }

private:
    // What a task queued on the main thread finds, or not once stop() ran (main thread only).
    struct Link {
        VoiceHooksMac* hooks = nullptr;
    };

    int32_t admit(uint32_t session_id);
    bool set_capture(uint32_t session_id, bool capturing);
    void remember_punctuation(uint32_t session_id);
    void check_secure_input();
    void discard(uint32_t session_id);  // for secure input
    void poll_loop();

    const std::shared_ptr<VoiceEnvironment> environment_;
    const std::chrono::milliseconds poll_;
    std::shared_ptr<Link> link_;
    VoiceService::Sessions sessions_;  // the caller's
    VoiceService service_;
    bool running_ = false;
    std::set<uint32_t> captured_;  // sessions whose keys are held back

    // Punctuation settings as the main thread last saw them: tidy() runs on the worker.
    std::mutex punctuation_mutex_;
    std::map<uint32_t, VoiceService::Sessions::Punctuation> punctuation_;

    std::thread poller_;
    std::mutex poll_mutex_;
    std::condition_variable poll_wake_;
    bool poll_quit_ = false;
    bool poll_wanted_ = false;  // a recording was started that the poll has not seen end
    std::atomic<uint64_t> poll_wakeups_{0};
    std::atomic<bool> check_queued_{false};
};

// What the server gives VoiceService (server_app.cc), from the input method's SessionManager.
VoiceService::Sessions voice_sessions(SessionManager& sessions);

}  // namespace mac
}  // namespace zhiyi

#endif  // ZHIYI_VOICE_HOOKS_H_
