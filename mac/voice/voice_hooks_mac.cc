// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#include "zy_voice_hooks.h"

#include <utility>

#include <cxxime/ipc_protocol.h>

#include "zy_voice_overlay.h"
#include "zy_voice_remote.h"

namespace zhiyi {
namespace mac {

VoiceService::Sessions voice_sessions(SessionManager& sessions) {
    SessionManager* manager = &sessions;
    VoiceService::Sessions out;
    out.set_capture = [manager](uint32_t id, bool capturing) { return manager->set_voice_capture(id, capturing); };
    out.capabilities = [manager](uint32_t id) { return manager->client_capabilities(id); };
    out.external_allowed = [manager](uint32_t id) { return manager->voice_plugin_allowed(id); };
    out.ordinary_box = [manager](uint32_t id) { return manager->ordinary_box(id); };
    out.punctuation = [manager](uint32_t id) {
        const auto [status, ime_status] = manager->get_ime_status(id);
        VoiceService::Sessions::Punctuation punctuation;
        if (status == cxxime::IPCStatus::OK) {
            punctuation.chinese = ime_status.chinese_punct();
            punctuation.full_shape = ime_status.full_shape();
        }
        punctuation.english = manager->typing_english(id);  // English's own table (issue #62)
        punctuation.table = manager->punctuation_table(id);
        return punctuation;
    };
    return out;
}

VoiceHooksMac::VoiceHooksMac(std::shared_ptr<VoiceEnvironment> environment, std::chrono::milliseconds poll)
    : environment_(std::move(environment)), poll_(poll), link_(std::make_shared<Link>()) {}

VoiceHooksMac::~VoiceHooksMac() { stop(); }

void VoiceHooksMac::start(VoiceService::Sessions sessions,
                          const std::shared_ptr<const cxxime::Config>& config) {
    if (running_) return;
    cxxime::voice::remote::resume();  // a stop() before, of these hooks or of earlier ones
    sessions_ = std::move(sessions);
    link_->hooks = this;

    VoiceService::Sessions given;
    given.set_capture = [this, link = link_, environment = environment_](uint32_t id, bool capturing) {
        if (environment->on_main_thread()) return set_capture(id, capturing);
        // The worker only ever frees a session's keys, and by the time the main thread gets to it
        // the session may be recording again.
        environment->run_on_main([link, id, capturing] {
            VoiceHooksMac* hooks = link->hooks;
            if (!hooks) return;
            if (!capturing && hooks->service_.state(id) != cxxime::kVoiceIdle) return;
            hooks->set_capture(id, capturing);
        });
        return true;
    };
    // The text goes to the client as a string of any length, in this process: every client takes the long
    // one (kClientCapabilityLongVoiceText), which is all the worker asks for. The rest is asked by toggle()
    // and take_status(), on the main thread.
    given.capabilities = [this, environment = environment_](uint32_t id) {
        const uint64_t client =
            environment->on_main_thread() && sessions_.capabilities ? sessions_.capabilities(id) : 0;
        return client | cxxime::kClientCapabilityLongVoiceText;
    };
    // Called by toggle() only, on the main thread.
    given.external_allowed = sessions_.external_allowed;
    given.ordinary_box = sessions_.ordinary_box;
    given.punctuation = [this](uint32_t id) {
        std::lock_guard<std::mutex> lock(punctuation_mutex_);
        const auto found = punctuation_.find(id);
        return found != punctuation_.end() ? found->second : VoiceService::Sessions::Punctuation{};
    };
    given.admit = [this](uint32_t id) { return admit(id); };

    service_.start(std::move(given), config);
    running_ = true;
    poll_quit_ = false;
    poll_wanted_ = false;
    poller_ = std::thread(&VoiceHooksMac::poll_loop, this);
}

void VoiceHooksMac::stop() {
    if (!running_) return;
    {
        std::lock_guard<std::mutex> lock(poll_mutex_);
        poll_quit_ = true;
    }
    poll_wake_.notify_all();
    poller_.join();
    const uint32_t active = service_.active_session();
    if (active) service_.cancel(active);
    // Before the service's thread is joined: it may be waiting for a recognizer process.
    cxxime::voice::remote::shutdown();
    service_.stop();
    running_ = false;
    link_->hooks = nullptr;
    // A freeing the worker queued and that has not run yet.
    const std::set<uint32_t> held = captured_;
    for (const uint32_t id : held) set_capture(id, false);
}

void VoiceHooksMac::update_config(const std::shared_ptr<const cxxime::Config>& config) {
    service_.update_config(config);
}

void VoiceHooksMac::toggle(uint32_t session_id) {
    if (!running_) return;
    remember_punctuation(session_id);
    if (service_.state(session_id) == cxxime::kVoiceListening && environment_->secure_input()) {
        discard(session_id);
        return;
    }
    service_.toggle(session_id);
    // Every recording starts here (the stop button, a pause and the longest length only end one).
    if (!service_.active_session()) return;
    {
        std::lock_guard<std::mutex> lock(poll_mutex_);
        poll_wanted_ = true;
    }
    poll_wake_.notify_all();
}

void VoiceHooksMac::finish(uint32_t session_id) {
    if (!running_) return;
    if (service_.state(session_id) == cxxime::kVoiceListening && environment_->secure_input()) {
        discard(session_id);
        return;
    }
    service_.finish(session_id);
}

void VoiceHooksMac::cancel(uint32_t session_id) {
    if (running_) service_.cancel(session_id);
}

uint32_t VoiceHooksMac::state(uint32_t session_id) {
    if (!running_) return cxxime::kVoiceIdle;
    // Asked after every key: the switch keys work while recording.
    if (session_id && service_.active_session() == session_id) remember_punctuation(session_id);
    return service_.state(session_id);
}

void VoiceHooksMac::focus_in(uint32_t session_id) {
    if (running_) service_.focus_in(session_id);
}

void VoiceHooksMac::focus_out(uint32_t session_id) {
    if (running_) service_.focus_out(session_id);
}

void VoiceHooksMac::session_ended(uint32_t session_id) {
    if (!running_) return;
    service_.session_ended(session_id);
    captured_.erase(session_id);
    std::lock_guard<std::mutex> lock(punctuation_mutex_);
    punctuation_.erase(session_id);
}

uint32_t VoiceHooksMac::take_status(uint32_t session_id, std::string* text,
                                    VoiceService::Recognizer* recognizer, bool text_in_box) {
    text->clear();
    if (!running_) return cxxime::kVoiceIdle;
    check_secure_input();  // never hand text to a field that has become a password field
    return service_.take_status(session_id, text, recognizer, text_in_box);
}

void VoiceHooksMac::set_anchor(double x, double y, double width, double height, int32_t window_level) {
    service_.set_anchor(x, y, width, height, window_level);
}

uint32_t VoiceHooksMac::active_session() { return running_ ? service_.active_session() : 0; }

int32_t VoiceHooksMac::admit(uint32_t) {
    if (environment_->secure_input()) return ZY_VOICE_MESSAGE_SECURE_INPUT;
    switch (environment_->microphone()) {
    case VoiceEnvironment::Microphone::kGranted:
        return -1;
    case VoiceEnvironment::Microphone::kNotDetermined:
        // Nothing is recorded now: the user answers the prompt and presses the key again.
        environment_->request_microphone();
        return ZY_VOICE_MESSAGE_MICROPHONE_ASK;
    default:
        return ZY_VOICE_MESSAGE_MICROPHONE_DENIED;
    }
}

bool VoiceHooksMac::set_capture(uint32_t session_id, bool capturing) {
    const bool done = sessions_.set_capture && sessions_.set_capture(session_id, capturing);
    if (capturing && done) {
        captured_.insert(session_id);
    } else if (!capturing) {
        captured_.erase(session_id);
    }
    return done;
}

void VoiceHooksMac::remember_punctuation(uint32_t session_id) {
    if (!sessions_.punctuation) return;
    VoiceService::Sessions::Punctuation punctuation = sessions_.punctuation(session_id);
    std::lock_guard<std::mutex> lock(punctuation_mutex_);
    punctuation_[session_id] = std::move(punctuation);
}

void VoiceHooksMac::check_secure_input() {
    const uint32_t active = running_ ? service_.active_session() : 0;
    if (active && environment_->secure_input()) discard(active);
}

void VoiceHooksMac::discard(uint32_t session_id) {
    service_.cancel(session_id);
    service_.show_notice(ZY_VOICE_MESSAGE_SECURE_INPUT);
}

void VoiceHooksMac::poll_loop() {
    std::unique_lock<std::mutex> lock(poll_mutex_);
    for (;;) {
        poll_wake_.wait(lock, [this] { return poll_quit_ || poll_wanted_; });
        if (poll_wake_.wait_for(lock, poll_, [this] { return poll_quit_; })) return;
        ++poll_wakeups_;
        // Under the lock that toggle() takes after a start, so that no start is missed.
        if (!service_.active_session()) {
            poll_wanted_ = false;
            continue;
        }
        if (check_queued_.exchange(true)) continue;
        environment_->run_on_main([link = link_] {
            VoiceHooksMac* hooks = link->hooks;
            if (!hooks) return;
            hooks->check_queued_ = false;
            hooks->check_secure_input();
        });
    }
}

}  // namespace mac
}  // namespace zhiyi
