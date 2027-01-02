// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The voice bar against the next key: a change of the bar that belongs to one recording is made on
// the worker's or the sound's thread, and a key or cancel on the main thread must not slip in
// between the service's decision and that change. Here class VoiceOverlay itself is made up (no window, no overlay library), so
// that the test can hold such a call just as it is made: before it has any lock of the bar.
//
// A held call goes on when the test releases it, or after kHold: a service that makes the call
// with its lock held keeps the test's key waiting until then, one that does not lets the key
// through and the late call then changes the bar after it.

#include <unistd.h>

#include <condition_variable>
#include <cstdio>

#include "fake_recognizers.h"
#include "service_world.h"
#include "voice_overlay_mac.h"
#include "watchdog.h"

namespace bar {

enum class Shows { kHidden, kListening, kRecognizing, kMessage };
enum class Call { kNone, kHide, kMessage, kPartial, kListening };

constexpr std::chrono::milliseconds kHold{300};

struct State {
    std::mutex mutex;
    std::condition_variable changed;
    Shows shows = Shows::kHidden;
    std::string partial;
    int late_partials = 0;  // text offered to a bar that is not listening any more
    Call hold = Call::kNone;  // the next such call from another thread than the test's
    bool held = false;
    bool released = false;
    bool through = false;  // the held call has made its change
    std::thread::id main;
};

State& state() {
    static State s;
    return s;
}

template <typename Change>
void make(Call call, Change change) {
    State& s = state();
    std::unique_lock<std::mutex> lock(s.mutex);
    const bool holding = s.hold == call && std::this_thread::get_id() != s.main;
    if (holding) {
        s.hold = Call::kNone;
        s.held = true;
        s.changed.notify_all();
        s.changed.wait_for(lock, kHold, [&] { return s.released; });
    }
    change(s);
    if (holding) s.through = true;
    s.changed.notify_all();
}

void arm(Call call) {
    State& s = state();
    std::lock_guard<std::mutex> lock(s.mutex);
    s.hold = call;
    s.held = s.released = s.through = false;
}

bool wait_held() {
    State& s = state();
    std::unique_lock<std::mutex> lock(s.mutex);
    return s.changed.wait_for(lock, std::chrono::seconds(5), [&] { return s.held; });
}

bool release() {
    State& s = state();
    std::unique_lock<std::mutex> lock(s.mutex);
    s.released = true;
    s.changed.notify_all();
    return s.changed.wait_for(lock, std::chrono::seconds(5), [&] { return s.through; });
}

Shows shows() {
    std::lock_guard<std::mutex> lock(state().mutex);
    return state().shows;
}

std::string partial() {
    std::lock_guard<std::mutex> lock(state().mutex);
    return state().partial;
}

int late_partials() {
    std::lock_guard<std::mutex> lock(state().mutex);
    return state().late_partials;
}

}  // namespace bar

// ---- class VoiceOverlay (mac/voice/voice_overlay_mac.h), made up ----

struct VoiceOverlay::Impl {};

VoiceOverlay::VoiceOverlay() = default;
VoiceOverlay::~VoiceOverlay() = default;
void VoiceOverlay::start(Clicked) {}
void VoiceOverlay::stop() {}
void VoiceOverlay::update_config(const std::shared_ptr<const cxxime::Config>&) {}
void VoiceOverlay::set_anchor(double, double, double, double, int32_t) {}
void VoiceOverlay::add_level(float, bool) {}

void VoiceOverlay::show_listening(std::uint32_t, const std::wstring&) {
    bar::make(bar::Call::kListening, [](bar::State& s) {
        s.shows = bar::Shows::kListening;
        s.partial.clear();
    });
}
void VoiceOverlay::show_partial(const std::wstring& text) {
    bar::make(bar::Call::kPartial, [&](bar::State& s) {
        if (s.shows != bar::Shows::kListening) {
            ++s.late_partials;
            return;
        }
        s.partial.assign(text.size(), 'x');  // the length is all the test needs
    });
}
void VoiceOverlay::show_time_left(int) {}
void VoiceOverlay::show_recognizing(const std::wstring&, int) {
    bar::make(bar::Call::kNone, [](bar::State& s) { s.shows = bar::Shows::kRecognizing; });
}
void VoiceOverlay::show_recognizing_keeping_text(const std::wstring&, int) {
    bar::make(bar::Call::kNone, [](bar::State& s) { s.shows = bar::Shows::kRecognizing; });
}
void VoiceOverlay::show_message(std::uint32_t, Message, const std::wstring&) {
    bar::make(bar::Call::kMessage, [](bar::State& s) { s.shows = bar::Shows::kMessage; });
}
void VoiceOverlay::show_notice(int32_t) {
    bar::make(bar::Call::kMessage, [](bar::State& s) { s.shows = bar::Shows::kMessage; });
}
void VoiceOverlay::hide() {
    bar::make(bar::Call::kHide, [](bar::State& s) { s.shows = bar::Shows::kHidden; });
}

namespace {

using namespace voice_test;
using Status = cxxime::voice::AudioSource::Status;

constexpr std::uint32_t kA = 1;

struct Rig {
    std::shared_ptr<Environment> env = std::make_shared<Environment>();
    fake::Microphone mic;
    std::unique_ptr<VoiceHooksMac> hooks;

    explicit Rig(const char* model = "sensevoice") {
        fake::reset_recognizers();
        fake::detector().hold_load = false;
        {
            bar::State& s = bar::state();
            std::lock_guard<std::mutex> lock(s.mutex);
            s.shows = bar::Shows::kHidden;
            s.partial.clear();
            s.late_partials = 0;
            s.hold = bar::Call::kNone;
            s.main = std::this_thread::get_id();
        }
        cxxime::voice::set_audio_source_factory(mic.factory());
        auto config = voice_config();
        config->voice_model = model;
        hooks = std::make_unique<VoiceHooksMac>(env, std::chrono::milliseconds(5));
        ::VoiceService::Sessions sessions;
        sessions.set_capture = [](std::uint32_t, bool) { return true; };
        sessions.capabilities = [](std::uint32_t) { return cxxime::kClientCapabilityVoiceInput; };
        hooks->start(std::move(sessions), config);
    }
    ~Rig() {
        hooks->stop();
        env->pump();
        hooks.reset();
        cxxime::voice::set_audio_source_factory({});
    }
    void listen() {
        const int opened = mic.opened;
        hooks->toggle(kA);
        CHECK(wait_for([&] { return mic.opened == opened + 1; }, env.get()));
    }
    // The next recording, with its first sound.
    void next() {
        listen();
        CHECK(mic.push(fake::sound(0.1)));
        CHECK(wait_for([&] { return bar::shows() == bar::Shows::kListening; }, env.get(), 2000));
    }
};

// The text is ready and the bar is about to be hidden; the text is taken and the key pressed in a
// field that has become a password field.
void a_text_does_not_hide_the_next_notice() {
    Rig rig;
    rig.listen();
    CHECK(rig.mic.push(fake::sound(1.0)));
    bar::arm(bar::Call::kHide);
    rig.hooks->toggle(kA);
    CHECK(bar::wait_held());
    std::string text;
    CHECK(rig.hooks->take_status(kA, &text) == cxxime::kVoiceDone);
    rig.env->secure = true;
    rig.hooks->toggle(kA);
    CHECK(bar::release());
    CHECK(bar::shows() == bar::Shows::kMessage);
}

// "No speech" or the microphone's error is about to be shown when the key starts the next recording.
void a_message_does_not_cover_the_next_recording() {
    for (const bool device_failed : {false, true}) {
        Rig rig;
        rig.listen();
        CHECK(rig.mic.push(fake::sound(1.0, 0.0f)));
        bar::arm(bar::Call::kMessage);
        if (device_failed) {
            CHECK(rig.mic.fail(Status::kFailed));
        } else {
            rig.hooks->toggle(kA);
        }
        CHECK(bar::wait_held());
        const int opened = rig.mic.opened;
        rig.hooks->toggle(kA);
        CHECK(bar::release());
        CHECK(rig.hooks->state(kA) == cxxime::kVoiceListening);
        CHECK(bar::shows() == bar::Shows::kHidden);  // nothing heard from the new one yet
        CHECK(wait_for([&] { return rig.mic.opened == opened + 1; }, rig.env.get()));
        CHECK(rig.mic.push(fake::sound(0.1)));
        CHECK(bar::shows() == bar::Shows::kListening);
    }
}

// The text so far of one recording is about to be shown when it is cancelled and the next starts.
void a_partial_text_stays_with_its_recording() {
    Rig rig("qwen3-asr");
    rig.listen();
    bar::arm(bar::Call::kPartial);
    CHECK(rig.mic.push(fake::sound(0.7)));
    CHECK(bar::wait_held());
    rig.hooks->cancel(kA);
    rig.hooks->toggle(kA);
    CHECK(bar::release());
    CHECK(bar::late_partials() == 0);  // nothing of a recording reaches the bar after its cancel
    CHECK(wait_for([&] { return rig.mic.opened == 2; }, rig.env.get()));
    CHECK(rig.mic.push(fake::sound(0.1)));
    CHECK(bar::shows() == bar::Shows::kListening);
    CHECK(bar::partial().empty());
}

// The first sound arrives (on the sound's thread) just as the recording is cancelled.
void a_cancelled_recording_does_not_come_back() {
    Rig rig;
    rig.listen();
    bar::arm(bar::Call::kListening);
    std::thread sound([&] { rig.mic.push(fake::sound(0.1)); });
    CHECK(bar::wait_held());
    rig.hooks->cancel(kA);
    CHECK(bar::release());
    sound.join();
    CHECK(bar::shows() == bar::Shows::kHidden);
}

}  // namespace

int main() {
    test_support::start_watchdog(60, "mac_voice_service_race_test");
    const std::string root = test_support::make_temp_dir("zhiyi-voice-race");
    const std::string local = root + "/local";
    setenv("ZHIYI_HOME", root.c_str(), 1);
    setenv("ZHIYI_LOCAL_DATA_DIR", local.c_str(), 1);
    install_models(local);

    const std::pair<const char*, void (*)()> tests[] = {
        {"a text does not hide the next notice", a_text_does_not_hide_the_next_notice},
        {"a message does not cover the next recording", a_message_does_not_cover_the_next_recording},
        {"a partial text stays with its recording", a_partial_text_stays_with_its_recording},
        {"a cancelled recording does not come back", a_cancelled_recording_does_not_come_back},
    };
    for (const auto& [name, test] : tests) {
        const int before = test_support::failures();
        test();
        std::printf("%s  %s\n", test_support::failures() == before ? "ok  " : "FAIL", name);
        std::fflush(stdout);
    }
    test_support::remove_tree(root);
    const int failures = test_support::failures();
    std::printf("%s: %d failures\n", failures ? "FAILED" : "ok", failures);
    return failures ? 1 : 0;
}
