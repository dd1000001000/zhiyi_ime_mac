// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The voice service of the input method (server/src/voice_service.cc with the macOS recorder,
// overlay calls and hooks), with a made-up microphone, speech detector, recognizers, overlay,
// permission, secure input and sessions: every state, refusal and ending of a recording. The
// test's thread is the main thread. Nothing here opens a device or a window.

#include <mach/mach.h>
#include <pthread.h>
#include <unistd.h>

#include <algorithm>
#include <cstdio>
#include <map>
#include <set>
#include <thread>

#include <cxxime/own_voice.h>
#include <cxxime/punctuation.h>

#include "fake_own_voice.h"
#include "fake_recognizers.h"
#include "service_world.h"
#include "voice_plugin_backend.h"
#include "watchdog.h"

namespace {

using namespace voice_test;
using fake::Bar;
using Status = cxxime::voice::AudioSource::Status;
using Microphone = VoiceEnvironment::Microphone;

constexpr std::uint32_t kA = 1, kB = 2;
constexpr char kHello[] = "\xE4\xBD\xA0\xE5\xA5\xBD\xEF\xBC\x8C\xE4\xB8\x96\xE7\x95\x8C\xE3\x80\x82";

std::string g_local_data;

struct Rig {
    std::shared_ptr<Environment> env = std::make_shared<Environment>();
    fake::Microphone mic;
    std::map<std::uint32_t, bool> capture;
    std::set<std::uint32_t> gone;
    std::uint64_t capabilities = cxxime::kClientCapabilityVoiceInput;
    bool chinese_punct = true;
    std::shared_ptr<cxxime::Config> config;
    std::unique_ptr<VoiceHooksMac> hooks;

    explicit Rig(const std::function<void(cxxime::Config&)>& tweak = {}) {
        fake::reset_recognizers();
        fake::reset_overlay();
        fake::detector().hold_load = false;
        fake::detector().load_fails = false;
        cxxime::voice::set_audio_source_factory(mic.factory());
        config = voice_config();
        if (tweak) tweak(*config);
        hooks = std::make_unique<VoiceHooksMac>(env, std::chrono::milliseconds(5));
        ::VoiceService::Sessions sessions;
        // The sessions may be touched on the main thread only.
        sessions.set_capture = [this](std::uint32_t id, bool capturing) {
            CHECK(env->on_main_thread());
            if (gone.count(id)) return false;
            capture[id] = capturing;
            return true;
        };
        sessions.capabilities = [this](std::uint32_t) {
            CHECK(env->on_main_thread());
            return capabilities;
        };
        sessions.punctuation = [this](std::uint32_t) {
            CHECK(env->on_main_thread());
            ::VoiceService::Sessions::Punctuation punctuation;
            punctuation.chinese = chinese_punct;
            return punctuation;
        };
        hooks->start(std::move(sessions), config);
    }

    ~Rig() {
        hooks->stop();
        env->pump();  // what was queued finds the hooks stopped
        CHECK(!mic.is_open());
        CHECK(mic.opened == mic.closed);
        for (const auto& [id, held] : capture) CHECK(!held);
        CHECK(fake::overlay().stopped == 1);
        CHECK(fake::overlay().dead_calls == 0);
        hooks.reset();
        cxxime::voice::set_audio_source_factory({});
    }

    std::uint32_t state(std::uint32_t id = kA) { return hooks->state(id); }
    bool held(std::uint32_t id = kA) { return capture[id]; }
    bool until(const std::function<bool()>& condition, int ms = 5000) { return wait_for(condition, env.get(), ms); }

    // Starts a recording and waits for the microphone.
    void listen(std::uint32_t id = kA) {
        const int opened = mic.opened;
        hooks->toggle(id);
        CHECK(state(id) == cxxime::kVoiceListening);
        CHECK(held(id));
        CHECK(until([&] { return mic.opened == opened + 1; }));
    }
    void speak(double seconds = 1.0, float value = 0.5f) { CHECK(mic.push(fake::sound(seconds, value))); }
    // The text when it is ready.
    std::string take(std::uint32_t id = kA, std::uint32_t want = cxxime::kVoiceDone) {
        CHECK(until([&] { return state(id) != cxxime::kVoiceListening && state(id) != cxxime::kVoiceRecognizing; }));
        std::string text = "unchanged";
        CHECK(hooks->take_status(id, &text) == want);
        return text;
    }
    // A recording that ended without text: idle, a message, the keys free.
    void ends_with(int message, std::uint32_t id = kA) {
        CHECK(until([&] { return state(id) == cxxime::kVoiceIdle && !held(id); }));
        CHECK(fake::overlay().bar == Bar::kMessage);
        CHECK(fake::overlay().message == message);
        CHECK(until([&] { return !mic.is_open(); }));
    }
    void dropped(std::uint32_t id = kA) {
        CHECK(state(id) == cxxime::kVoiceIdle);
        CHECK(!held(id));
        CHECK(!mic.is_open());  // at once: no waiting
        std::string text = "unchanged";
        CHECK(hooks->take_status(id, &text) == cxxime::kVoiceIdle && text.empty());
    }
};

// The bar's colours are those of the look under a skin; following the system it is given none, and
// picks moon_light or moon_dark by the system's appearance itself.
void the_bar_keeps_the_look_under_a_skin_and_follows_the_system() {
    {
        Rig rig([](cxxime::Config& config) {
            cxxime::Config::SchemeColors skin;
            skin.back_color = 0x999999;
            config.preset_color_schemes["mine"] = skin;
            config.theme = "mine";
            config.font_name = "Skin Font";
            cxxime::Config plain = config;
            plain.preset_color_schemes["mine"].back_color = 0x010203;
            plain.font_name = "Menlo";
            config.unskinned_config = std::make_shared<const cxxime::Config>(plain);
            config.skin_applied = true;
        });
        CHECK(fake::overlay().has_theme);
        CHECK(fake::overlay().theme.background == 0x010203);
        CHECK(fake::overlay().font == "Menlo");
    }
    {
        Rig rig([](cxxime::Config& config) {
            config.preset_color_schemes["mine"] = cxxime::Config::SchemeColors();
            config.theme = "mine";
            config.theme_follow_system = true;
        });
        CHECK(!fake::overlay().has_theme);
    }
}

void a_recording_from_start_to_text() {
    Rig rig([](cxxime::Config& config) {
        config.font_name = "Menlo";
        config.theme = "mine";
        cxxime::Config::SchemeColors colors;
        colors.back_color = 0x010203;
        colors.border_color = 0x040506;
        colors.candidate_text_color = 0x070809;
        colors.comment_text_color = 0x0a0b0c;
        colors.hilited_candidate_back_color = 0x0d0e0f;
        colors.hilited_candidate_text_color = 0x101112;
        config.preset_color_schemes["mine"] = colors;
    });
    // The settings given before the window existed are in it.
    CHECK(fake::overlay().started == 1);
    CHECK(fake::overlay().language == "en-US" && fake::overlay().font == "Menlo");
    CHECK(fake::overlay().has_theme);
    const zy_voice_overlay_theme theme = fake::overlay().theme;
    CHECK(theme.background == 0x010203 && theme.border == 0x040506 && theme.text == 0x070809);
    CHECK(theme.comment_text == 0x0a0b0c && theme.accent == 0x0d0e0f && theme.accent_text == 0x101112);
    rig.hooks->set_anchor(12, 34, 1, 18, 7);
    CHECK(fake::overlay().anchor_x == 12 && fake::overlay().anchor_level == 7);

    CHECK(rig.state() == cxxime::kVoiceIdle);
    rig.listen();
    CHECK(rig.hooks->active_session() == kA);
    CHECK(rig.state(kB) == cxxime::kVoiceIdle);
    rig.speak(1.0);
    CHECK(fake::overlay().bar == Bar::kListening);
    CHECK(fake::overlay().levels == 31 && fake::overlay().speaking_levels == 31);
    std::string text = "unchanged";
    CHECK(rig.hooks->take_status(kA, &text) == cxxime::kVoiceListening && text.empty());

    rig.hooks->toggle(kA);
    CHECK(!rig.mic.is_open());  // the microphone closes with the key, not when the worker gets to it
    CHECK(rig.held());          // keys stay held until the text is taken
    CHECK(rig.take() == kHello);
    CHECK(!rig.held());
    CHECK(rig.state() == cxxime::kVoiceIdle && rig.hooks->active_session() == 0);
    CHECK(rig.hooks->take_status(kA, &text) == cxxime::kVoiceIdle && text.empty());  // once
    CHECK(fake::overlay().bar == Bar::kHidden);

    const fake::Recognizers state = fake::recognizers();
    CHECK(state.log.size() == 3);
    if (state.log.size() == 3) {
        CHECK(state.log[0] == "begin_recording");  // before the model is loaded
        CHECK(state.log[1] == "load sense");
        CHECK(state.log[2] == "transcribe 16000");
    }
    // A second recording announces itself too, and reuses the model.
    rig.listen();
    rig.speak(0.5);
    rig.hooks->finish(kA);  // the end of a long press
    CHECK(!rig.mic.is_open());
    CHECK(rig.take() == kHello);
    CHECK(fake::count(fake::recognizers(), "begin_recording") == 2);
    CHECK(fake::count(fake::recognizers(), "load") == 1);
    CHECK(fake::count(fake::recognizers(), "transcribe 8000") == 1);
}

void refusals() {
    struct Case {
        std::function<void(Rig&)> make;
        int message;
        int requests;
    };
    const Case cases[] = {
        {[](Rig& rig) {
             rig.config->voice_enable = false;
             rig.hooks->update_config(rig.config);
         },
         ZY_VOICE_MESSAGE_DISABLED, 0},
        {[](Rig& rig) { rig.capabilities = 0; }, ZY_VOICE_MESSAGE_RESTART_PROGRAM, 0},
        {[](Rig&) { setenv("ZHIYI_LOCAL_DATA_DIR", (g_local_data + "-none").c_str(), 1); }, ZY_VOICE_MESSAGE_NO_MODEL, 0},
        {[](Rig& rig) { rig.env->secure = true; }, ZY_VOICE_MESSAGE_SECURE_INPUT, 0},
        {[](Rig& rig) { rig.env->permission = Microphone::kNotDetermined; }, ZY_VOICE_MESSAGE_MICROPHONE_ASK, 1},
        {[](Rig& rig) { rig.env->permission = Microphone::kDenied; }, ZY_VOICE_MESSAGE_MICROPHONE_DENIED, 0},
        // Disabled comes first: the system is not asked for a feature that is off.
        {[](Rig& rig) {
             rig.env->permission = Microphone::kNotDetermined;
             rig.config->voice_enable = false;
             rig.hooks->update_config(rig.config);
         },
         ZY_VOICE_MESSAGE_DISABLED, 0},
    };
    for (const Case& test : cases) {
        Rig rig;
        test.make(rig);
        rig.hooks->toggle(kA);
        CHECK(rig.state() == cxxime::kVoiceIdle && !rig.held());
        CHECK(fake::overlay().message == test.message);
        CHECK(rig.env->requests == test.requests);
        usleep(20000);
        CHECK(rig.mic.made == 0);
        CHECK(fake::recognizers().log.empty());
        setenv("ZHIYI_LOCAL_DATA_DIR", g_local_data.c_str(), 1);
    }
    // Once allowed, the next press records.
    {
        Rig rig;
        rig.env->permission = Microphone::kNotDetermined;
        rig.hooks->toggle(kA);
        rig.env->permission = Microphone::kGranted;
        rig.listen();
        rig.hooks->cancel(kA);
    }
    // No such session any more.
    {
        Rig rig;
        rig.gone.insert(kA);
        rig.hooks->toggle(kA);
        CHECK(rig.state() == cxxime::kVoiceIdle);
        usleep(20000);
        CHECK(rig.mic.made == 0);
        rig.capture.clear();
    }
}

void endings_without_text() {
    {
        Rig rig;
        rig.listen();
        rig.speak(1.0, 0.0f);
        rig.hooks->toggle(kA);
        rig.ends_with(ZY_VOICE_MESSAGE_NO_SPEECH);
        CHECK(fake::count(fake::recognizers(), "transcribe") == 0);
    }
    {
        Rig rig;
        fake::set_recognizers([](fake::Recognizers& r) { r.text.clear(); });
        rig.listen();
        rig.speak();
        rig.hooks->toggle(kA);
        rig.ends_with(ZY_VOICE_MESSAGE_NO_TEXT);
    }
    for (const bool at_load : {false, true}) {
        Rig rig;
        fake::set_recognizers([&](fake::Recognizers& r) { (at_load ? r.load_fails : r.run_fails) = true; });
        rig.listen();
        rig.speak();
        rig.hooks->toggle(kA);
        rig.ends_with(ZY_VOICE_MESSAGE_FAILED);
    }
    {
        Rig rig;  // the speech detector cannot be loaded: nothing is recorded
        fake::detector().load_fails = true;
        rig.hooks->toggle(kA);
        rig.ends_with(ZY_VOICE_MESSAGE_MICROPHONE_FAILED);
        CHECK(rig.mic.made == 0);
    }
}

void microphone_errors() {
    const std::pair<Status, int> cases[] = {
        {Status::kNoDevice, ZY_VOICE_MESSAGE_NO_MICROPHONE},
        {Status::kDenied, ZY_VOICE_MESSAGE_MICROPHONE_DENIED},
        {Status::kFailed, ZY_VOICE_MESSAGE_MICROPHONE_FAILED},
    };
    for (const auto& [status, message] : cases) {
        {
            Rig rig;
            rig.mic.start_status = status;
            rig.hooks->toggle(kA);
            rig.ends_with(message);
        }
        {
            Rig rig;  // the device goes away while recording
            rig.listen();
            rig.speak();
            CHECK(rig.mic.fail(status));
            CHECK(rig.until([&] { return !rig.mic.is_open(); }));
            rig.ends_with(message);
            CHECK(fake::count(fake::recognizers(), "transcribe") == 0);
        }
    }
}

void longest_length() {
    for (const int seconds : {5, 60, 120}) {
        Rig rig([&](cxxime::Config& config) { config.voice_max_seconds = seconds; });
        rig.listen();
        rig.mic.push(fake::sound(seconds + 1.0));
        CHECK(rig.until([&] { return !rig.mic.is_open(); }));
        CHECK(rig.take() == kHello);  // as the voice key: recognized, nobody pressed anything
        CHECK(fake::count(fake::recognizers(), "transcribe " + std::to_string(seconds * 16000)) == 1);
        CHECK(rig.mic.made == 1);
    }
}

// Issue #122: the bar counts the last ten seconds of sound, each once, and forgets them.
void the_last_seconds_are_counted() {
    const std::vector<int> ten = {10, 9, 8, 7, 6, 5, 4, 3, 2, 1};
    for (const int seconds : {12, 120}) {
        Rig rig([&](cxxime::Config& config) { config.voice_max_seconds = seconds; });
        rig.listen();
        rig.speak(seconds - 10.1);
        CHECK(fake::overlay().times_left.empty());
        rig.speak(0.2);
        CHECK(fake::overlay().times_left == std::vector<int>{10});
        rig.speak(4.0);
        CHECK(fake::overlay().time_left == 6);
        rig.mic.push(fake::sound(10.0));
        CHECK(rig.until([&] { return !rig.mic.is_open(); }));
        CHECK(fake::overlay().times_left == ten);
        CHECK(rig.take() == kHello);
        rig.listen();
        rig.speak(0.5);
        CHECK(fake::overlay().bar == Bar::kListening && fake::overlay().time_left == -1);
        rig.hooks->cancel(kA);
    }
    // A limit under ten seconds is counted from the start, after the bar says "listening".
    Rig rig([](cxxime::Config& config) { config.voice_max_seconds = 5; });
    rig.listen();
    rig.speak(0.1);
    CHECK(fake::overlay().time_left == 5);
    rig.mic.push(fake::sound(5.0));
    CHECK(rig.until([&] { return !rig.mic.is_open(); }));
    CHECK(fake::overlay().times_left == (std::vector<int>{5, 4, 3, 2, 1}));
    CHECK(rig.take() == kHello);
}

// A pause after speech ends the recording.
bool speak_then_pause(Rig& rig) {
    rig.speak(0.5);
    return rig.until(
        [&] {
            rig.mic.push(fake::sound(0.05, 0.0f));
            usleep(10000);
            return !rig.mic.is_open();
        },
        3000);
}

void a_pause_ends_it() {
    for (const bool voice_key : {false, true}) {
        Rig rig([](cxxime::Config& config) { config.voice_auto_stop_ms = 150; });
        if (voice_key) rig.capabilities |= cxxime::kClientCapabilityVoiceKey;
        rig.listen();
        CHECK(speak_then_pause(rig));
        // Ended by a pause the text goes in at once, for a client that knows how.
        CHECK(rig.take(kA, voice_key ? cxxime::kVoiceDoneCommit : cxxime::kVoiceDone) == kHello);
    }
    // Held keys end with their release, not with a pause.
    Rig rig([](cxxime::Config& config) {
        config.voice_auto_stop_ms = 150;
        config.voice_key_mode = "hold";
    });
    rig.listen();
    rig.speak(0.5);
    const auto start = Clock::now();
    while (ms_since(start) < 500) {
        CHECK(rig.mic.push(fake::sound(0.05, 0.0f)));
        usleep(10000);
    }
    CHECK(rig.state() == cxxime::kVoiceListening && rig.mic.is_open());
    rig.hooks->finish(kA);
    CHECK(rig.take() == kHello);
}

void cancel_and_focus() {
    const std::function<void(Rig&)> ways[] = {
        [](Rig& rig) { rig.hooks->cancel(kA); },
        [](Rig& rig) { rig.hooks->focus_out(kA); },
        [](Rig& rig) { rig.hooks->focus_in(kB); },
        [](Rig& rig) { rig.hooks->session_ended(kA); },
    };
    for (const auto& way : ways) {
        Rig rig;
        rig.listen();
        rig.speak();
        way(rig);
        rig.dropped();
        CHECK(fake::overlay().bar == Bar::kHidden);
        usleep(30000);
        rig.env->pump();
        CHECK(fake::count(fake::recognizers(), "transcribe") == 0);
    }
    Rig rig;
    rig.listen();
    rig.hooks->focus_in(kA);  // its own focus
    rig.hooks->focus_out(kB);
    rig.hooks->cancel(kB);
    rig.hooks->session_ended(kB);
    rig.hooks->finish(kB);
    CHECK(rig.state() == cxxime::kVoiceListening && rig.mic.is_open());
    // Another session's voice key drops this one and records for it.
    const int closed = rig.mic.closed;
    const int opened = rig.mic.opened;
    rig.hooks->toggle(kB);
    CHECK(rig.mic.closed == closed + 1);
    CHECK(!rig.held(kA) && rig.held(kB));
    CHECK(rig.state(kA) == cxxime::kVoiceIdle && rig.state(kB) == cxxime::kVoiceListening);
    CHECK(rig.until([&] { return rig.mic.opened == opened + 1; }));
    // Text ready, but the focus goes: dropped.
    rig.speak();
    rig.hooks->finish(kB);
    CHECK(rig.until([&] { return rig.state(kB) == cxxime::kVoiceDone; }));
    rig.hooks->focus_out(kB);
    rig.dropped(kB);
}

// The microphone closes at once even while the worker thread is held by the model.
void closes_while_the_model_loads() {
    struct Way {
        std::function<void(Rig&)> act;
        bool keeps_text;
    };
    const Way ways[] = {
        {[](Rig& rig) { rig.hooks->cancel(kA); }, false},
        {[](Rig& rig) { rig.hooks->focus_out(kA); }, false},
        {[](Rig& rig) { rig.hooks->toggle(kA); }, true},
        {[](Rig& rig) { rig.hooks->finish(kA); }, true},
        {[](Rig&) { fake::click_stop(); }, true},
    };
    for (const Way& way : ways) {
        Rig rig;
        fake::set_recognizers([](fake::Recognizers& r) { r.hold_load = true; });
        rig.listen();
        CHECK(rig.until([&] { return fake::recognizers().loading == 1; }));
        rig.speak();
        way.act(rig);
        CHECK(!rig.mic.is_open());
        CHECK(fake::recognizers().loading == 1);  // the load is still going
        CHECK(!rig.mic.push(fake::sound(1.0)));
        fake::set_recognizers([](fake::Recognizers& r) { r.hold_load = false; });
        if (way.keeps_text) {
            CHECK(rig.take() == kHello);
            CHECK(fake::count(fake::recognizers(), "transcribe 16000") == 1);
        } else {
            usleep(30000);
            rig.dropped();
            CHECK(fake::count(fake::recognizers(), "transcribe") == 0);
        }
    }
    // The pause and the longest length, found on the sound's own thread, close it too.
    for (const bool pause : {true, false}) {
        Rig rig([&](cxxime::Config& config) {
            // One of the two only: the other must not be what closes it.
            if (pause) {
                config.voice_auto_stop_ms = 150;
            } else {
                config.voice_max_seconds = 5;
            }
        });
        fake::set_recognizers([](fake::Recognizers& r) { r.hold_load = true; });
        rig.listen();
        CHECK(rig.until([&] { return fake::recognizers().loading == 1; }));
        if (pause) {
            CHECK(speak_then_pause(rig));
        } else {
            rig.mic.push(fake::sound(6.0));
            CHECK(rig.until([&] { return !rig.mic.is_open(); }));
        }
        CHECK(fake::recognizers().loading == 1);
        CHECK(rig.until([&] { return rig.state() == cxxime::kVoiceRecognizing; }));
        fake::set_recognizers([](fake::Recognizers& r) { r.hold_load = false; });
        CHECK(rig.take() == kHello);
    }
}

void cancel_while_recognizing() {
    Rig rig;
    fake::set_recognizers([](fake::Recognizers& r) { r.hold_run = true; });
    rig.listen();
    rig.speak();
    rig.hooks->toggle(kA);
    CHECK(rig.until([&] { return fake::recognizers().running == 1; }));
    CHECK(rig.state() == cxxime::kVoiceRecognizing);
    rig.hooks->toggle(kA);  // pressed again: nothing
    CHECK(rig.state() == cxxime::kVoiceRecognizing && rig.held());
    rig.hooks->cancel(kA);
    rig.dropped();
    // The old recognition, ended or not, shows nothing afterwards.
    fake::set_recognizers([](fake::Recognizers& r) { r.hold_run = false; });
    usleep(50000);
    rig.dropped();
    CHECK(rig.mic.made == 1);
    CHECK(fake::overlay().bar == Bar::kHidden);
}

// The worker thread is held by the load or the recognition of a recording that was given up: the
// next one must not say "listening" with its microphone closed. The old call is ended instead.
void a_new_recording_does_not_wait_for_a_cancelled_one() {
    for (const bool at_load : {true, false}) {
        Rig rig;
        fake::set_recognizers([&](fake::Recognizers& r) { (at_load ? r.hold_load : r.hold_run) = true; });
        rig.listen();
        rig.speak();
        if (!at_load) rig.hooks->toggle(kA);
        CHECK(rig.until([&] { return (at_load ? fake::recognizers().loading : fake::recognizers().running) == 1; }));
        rig.hooks->cancel(kA);
        const int opened = rig.mic.opened;
        rig.hooks->toggle(kA);
        CHECK(rig.until([&] { return rig.mic.opened == opened + 1; }, 2000));
        CHECK(rig.mic.push(fake::sound(0.5)));  // kept from the start
        CHECK(fake::overlay().bar == Bar::kListening);
        fake::set_recognizers([](fake::Recognizers& r) { r.hold_load = r.hold_run = false; });
        rig.hooks->toggle(kA);
        CHECK(rig.take() == kHello);
        CHECK(fake::count(fake::recognizers(), "transcribe 8000") == 1);
        // The model of the ended call is loaded again, while the user speaks.
        CHECK(fake::count(fake::recognizers(), "load") == 2);
    }
    // Nothing is ended when nothing new starts: the cancelled recognition keeps its model.
    Rig rig;
    fake::set_recognizers([](fake::Recognizers& r) { r.hold_run = true; });
    rig.listen();
    rig.speak();
    rig.hooks->toggle(kA);
    CHECK(rig.until([&] { return fake::recognizers().running == 1; }));
    rig.hooks->cancel(kA);
    usleep(30000);
    CHECK(fake::recognizers().running == 1 && !fake::recognizers().aborted);
    fake::set_recognizers([](fake::Recognizers& r) { r.hold_run = false; });
}

// "Listening" is on the bar only while the microphone is open and its sound arrives.
void the_bar_says_listening_only_when_it_is() {
    {
        Rig rig;  // a slow device (a headset waking up)
        rig.mic.hold_start = true;
        rig.hooks->toggle(kA);
        CHECK(rig.state() == cxxime::kVoiceListening);
        CHECK(rig.until([&] { return rig.mic.starting == 1; }));
        CHECK(fake::overlay().bar != Bar::kListening);
        rig.mic.hold_start = false;
        CHECK(rig.until([&] { return rig.mic.opened == 1; }));
        usleep(20000);
        CHECK(fake::overlay().bar != Bar::kListening);  // open, but nothing has come yet
        rig.speak(0.1);
        CHECK(fake::overlay().bar == Bar::kListening);
        rig.hooks->cancel(kA);
    }
    // The worker held by what cannot be ended (the speech detector's load), with the bar of the
    // recording before still there.
    Rig rig;
    rig.env->permission = Microphone::kDenied;
    rig.hooks->toggle(kA);  // leaves a message
    rig.env->permission = Microphone::kGranted;
    fake::detector().hold_load = true;
    rig.hooks->toggle(kA);
    CHECK(rig.until([&] { return fake::detector().loading == 1; }));
    CHECK(rig.mic.made == 0);
    CHECK(fake::overlay().bar == Bar::kHidden);  // neither "listening" nor the old message
    fake::detector().hold_load = false;
    CHECK(rig.until([&] { return rig.mic.opened == 1; }));
    rig.speak(0.1);
    CHECK(fake::overlay().bar == Bar::kListening);
    rig.hooks->cancel(kA);
}

// Blocked, as the system sees it: waiting for a lock or the like, not merely off the processor.
bool is_waiting(std::thread& thread) {
    thread_basic_info_data_t info;
    mach_msg_type_number_t count = THREAD_BASIC_INFO_COUNT;
    return thread_info(pthread_mach_thread_np(thread.native_handle()), THREAD_BASIC_INFO,
                       reinterpret_cast<thread_info_t>(&info), &count) == KERN_SUCCESS &&
           info.run_state == TH_STATE_WAITING;
}

// The first samples arrive just as the user finishes: their report waits for the service's lock and
// comes in after the recording ended. The bar must not go back to "listening".
void first_samples_as_the_user_finishes() {
    Rig rig;
    fake::set_recognizers([](fake::Recognizers& r) { r.hold_run = true; });
    rig.listen();
    std::thread source;
    std::atomic<bool> pushing{false};
    fake::at_recognizing([&] {
        source = std::thread([&] {
            const std::vector<float> samples = fake::sound(0.5);
            pushing = true;
            rig.mic.push(samples, 8000);  // one buffer
        });
        // Until it waits at the lock this key is handled under, the one thing on its way that is
        // held. Seen several times in a row: not a passing wait for something else.
        int seen = 0;
        CHECK(wait_for([&] {
            seen = pushing && is_waiting(source) ? seen + 1 : 0;
            return seen >= 5;
        }));
    });
    rig.hooks->toggle(kA);
    fake::at_recognizing({});
    CHECK(source.joinable());
    if (source.joinable()) source.join();
    CHECK(rig.until([&] { return fake::recognizers().running == 1; }));
    CHECK(rig.state() == cxxime::kVoiceRecognizing);
    CHECK(fake::overlay().bar == Bar::kRecognizing);
    fake::set_recognizers([](fake::Recognizers& r) { r.hold_run = false; });
    CHECK(rig.take() == kHello);
}

// The start of a recording that was given up before the worker got to it must not take back the
// abort that a still newer recording made: only a recording that is current does.
void a_stale_start_does_not_take_back_an_abort() {
    Rig rig;
    fake::detector().hold_load = true;
    rig.hooks->toggle(kA);
    CHECK(rig.until([&] { return fake::detector().loading == 1; }));  // the worker is in the first
    rig.hooks->cancel(kA);
    rig.hooks->toggle(kA);  // its start stays queued
    rig.hooks->cancel(kA);
    rig.hooks->toggle(kA);
    fake::detector().hold_load = false;
    CHECK(rig.until([&] { return rig.mic.opened == 1; }));
    CHECK(fake::count(fake::recognizers(), "begin_recording") == 2);  // the first and the third
    rig.hooks->cancel(kA);
}

// toggle()'s abort can come before the old recording's request is sent: it is only refused, and
// the recognizer keeps its process and model. Nothing is loaded again.
void a_refused_request_keeps_the_model() {
    Rig rig;
    fake::set_recognizers([](fake::Recognizers& r) { r.hold_send = true; });
    rig.listen();
    rig.speak();
    rig.hooks->toggle(kA);
    CHECK(rig.until([&] { return fake::count(fake::recognizers(), "transcribe") == 1; }));
    rig.hooks->cancel(kA);
    const int opened = rig.mic.opened;
    rig.hooks->toggle(kA);  // aborts: nothing is being waited for yet
    fake::set_recognizers([](fake::Recognizers& r) { r.hold_send = false; });
    CHECK(rig.until([&] { return rig.mic.opened == opened + 1; }));
    CHECK(rig.mic.push(fake::sound(0.5)));
    rig.hooks->toggle(kA);
    CHECK(rig.take() == kHello);
    CHECK(fake::count(fake::recognizers(), "load") == 1);
}

// The device fails just as the user finishes: after the end of the recording was decided, before
// the microphone is closed. What was said is not thrown away.
void a_failure_as_the_user_finishes() {
    for (const bool spoke : {true, false}) {
        Rig rig;
        rig.listen();
        if (spoke) rig.speak();
        bool failed = false;
        fake::at_recognizing([&] {
            failed = rig.mic.fail(Status::kNoDevice);
            usleep(100000);  // the recorder reports it while the key is still being handled
        });
        rig.hooks->toggle(kA);
        fake::at_recognizing({});
        CHECK(failed);
        if (spoke) {
            CHECK(rig.take() == kHello);
            CHECK(fake::overlay().messages.empty());
        } else {
            // With nothing recorded it is the microphone's error, not "no speech".
            rig.ends_with(ZY_VOICE_MESSAGE_NO_MICROPHONE);
            CHECK(fake::overlay().messages.size() == 1);
        }
    }
}

// The microphone is lost while the worker thread is held (a model load, a step of the text while
// speaking): the bar stops saying "listening" then, not when the worker is free again.
void a_lost_microphone_is_said_at_once() {
    enum class Loss { kFails, kGoesQuiet, kDoesNotOpen };
    for (const bool at_step : {false, true}) {
        for (const Loss loss : {Loss::kFails, Loss::kGoesQuiet, Loss::kDoesNotOpen}) {
            if (at_step && loss == Loss::kDoesNotOpen) continue;
            Rig rig([&](cxxime::Config& config) {
                if (at_step) config.voice_model = "qwen3-asr";
            });
            fake::set_recognizers([&](fake::Recognizers& r) { (at_step ? r.hold_run : r.hold_load) = true; });
            auto held_there = [&] {
                return (at_step ? fake::recognizers().running : fake::recognizers().loading) == 1;
            };
            int message = ZY_VOICE_MESSAGE_NO_MICROPHONE;
            if (loss == Loss::kDoesNotOpen) {
                rig.mic.start_status = Status::kNoDevice;
                rig.hooks->toggle(kA);
                CHECK(rig.until(held_there));
            } else {
                rig.listen();
                rig.speak();
                CHECK(rig.until(held_there));
                CHECK(fake::overlay().bar == Bar::kListening);
                if (loss == Loss::kFails) {
                    CHECK(rig.mic.fail(Status::kNoDevice));
                } else {
                    message = ZY_VOICE_MESSAGE_MICROPHONE_FAILED;
                    CHECK(rig.until([&] { return !rig.mic.is_open(); }, 8000));
                }
            }
            CHECK(rig.until([&] { return rig.state() == cxxime::kVoiceIdle && !rig.held(); }, 1000));
            CHECK(held_there());  // the worker is still busy
            CHECK(fake::overlay().bar == Bar::kMessage);
            CHECK(fake::overlay().message == message);
            CHECK(fake::overlay().messages.size() == 1);
            CHECK(rig.until([&] { return !rig.mic.is_open(); }, 1000));
            fake::set_recognizers([](fake::Recognizers& r) { r.hold_load = r.hold_run = false; });
        }
    }
}

// The microphone died before the user finished: the part from before is never put in as if it were
// all that was said, also when closing the dead device takes long.
void a_microphone_lost_before_the_user_finishes() {
    for (const bool slow_close : {false, true}) {
        Rig rig;
        fake::set_recognizers([](fake::Recognizers& r) { r.hold_load = true; });
        rig.listen();
        CHECK(rig.until([&] { return fake::recognizers().loading == 1; }));
        rig.speak();
        rig.mic.hold_stop = slow_close;
        CHECK(rig.mic.fail(Status::kNoDevice));
        CHECK(rig.until([&] { return slow_close ? rig.mic.stopping == 1 : !rig.mic.is_open(); }));
        usleep(100000);  // the user goes on speaking, then lets go of the key
        rig.env->pump();
        rig.hooks->finish(kA);
        rig.mic.hold_stop = false;
        fake::set_recognizers([](fake::Recognizers& r) { r.hold_load = false; });
        CHECK(rig.until([&] { return rig.state() != cxxime::kVoiceRecognizing; }));
        usleep(50000);  // whatever else was queued has run
        rig.env->pump();
        std::string text = "unchanged";
        CHECK(rig.hooks->take_status(kA, &text) == cxxime::kVoiceIdle && text.empty());
        CHECK(fake::count(fake::recognizers(), "transcribe") == 0);
        CHECK(fake::overlay().bar == Bar::kMessage);
        CHECK(fake::overlay().message == ZY_VOICE_MESSAGE_NO_MICROPHONE);
        CHECK(!rig.held() && !rig.mic.is_open());
    }
}

// The key pressed again right after a lost microphone: the new recording is not ended by what is
// still to be done for the old one.
void a_lost_microphone_does_not_stop_the_next_recording() {
    Rig rig;
    rig.listen();
    rig.speak();
    // Until it is run, the poll for secure input queues no second look. Waited for, not slept for:
    // a hook that caught the poll's thread, which queues under the lock toggle() takes, would hang.
    CHECK(wait_for([&] { return rig.env->pending() > 0; }));
    // The service queues the freeing of the session's keys under its own lock (since 1.9.5), so the hook
    // may not wait here: state() and toggle() below take that lock.
    std::atomic<bool> queued{false};
    rig.env->set_hook([&] { queued = true; });
    CHECK(rig.mic.fail(Status::kNoDevice));
    // On the way to free the session's keys. (Without the pump: that it has not run yet is the point.)
    CHECK(wait_for([&] { return queued.load(); }));
    rig.env->set_hook({});
    CHECK(rig.state() == cxxime::kVoiceIdle);
    const int opened = rig.mic.opened;
    rig.hooks->toggle(kA);
    CHECK(rig.until([&] { return rig.mic.opened == opened + 1; }));
    usleep(100000);
    rig.env->pump();
    CHECK(rig.state() == cxxime::kVoiceListening && rig.held());
    CHECK(rig.mic.is_open());
    CHECK(rig.mic.push(fake::sound(0.5)));
    rig.hooks->toggle(kA);
    CHECK(rig.take() == kHello);
    CHECK(fake::count(fake::recognizers(), "transcribe 8000") == 1);  // of the new one only
}

// A source that goes quiet without saying so: the recording and the microphone must not stay.
void a_microphone_that_goes_quiet() {
    for (const double first : {1.0, 0.0}) {
        Rig rig;
        const auto start = Clock::now();  // before the last sound, or the opening
        rig.listen();
        if (first > 0) rig.speak(first);
        CHECK(rig.until([&] { return !rig.mic.is_open(); }, 8000));
        CHECK(ms_since(start) > 4000);  // a device may take a moment
        if (!rig.mic.is_open()) rig.ends_with(ZY_VOICE_MESSAGE_MICROPHONE_FAILED);
        rig.hooks->cancel(kA);
    }
}

// The source stops delivering without saying so and the user finishes before the 5 s watchdog:
// the part from before is not all that was said. Silence is still delivered, so it is told apart.
void a_microphone_that_stopped_before_the_user_finishes() {
    for (const bool by_release : {false, true}) {
        Rig rig;
        rig.listen();
        rig.speak();
        usleep(1800000);  // longer than the recorder's stall limit, shorter than its watchdog
        CHECK(rig.state() == cxxime::kVoiceListening);
        if (by_release) {
            rig.hooks->finish(kA);
        } else {
            rig.hooks->toggle(kA);
        }
        rig.ends_with(ZY_VOICE_MESSAGE_MICROPHONE_FAILED);
        CHECK(fake::count(fake::recognizers(), "transcribe") == 0);
        CHECK(fake::overlay().messages.size() == 1);
    }
    // The user went quiet, the microphone did not.
    Rig rig;
    rig.listen();
    rig.speak();
    const auto begin = std::chrono::steady_clock::now();
    while (std::chrono::steady_clock::now() - begin < std::chrono::milliseconds(1800)) {
        rig.speak(0.1, 0.0f);
        usleep(100000);
    }
    rig.speak(0.1, 0.0f);
    rig.hooks->toggle(kA);
    CHECK(rig.take() == kHello);
    CHECK(fake::overlay().messages.empty());
}

// A recording finished before the worker reached it never starts the recorder: what the recorder
// found about the one before it is not about this one.
void a_stall_is_not_the_next_recordings() {
    Rig rig;
    rig.listen();
    rig.speak();
    usleep(1800000);  // longer than the recorder's stall limit
    rig.hooks->toggle(kA);
    rig.ends_with(ZY_VOICE_MESSAGE_MICROPHONE_FAILED);
    // The worker held where the recorder is never started: the load of the other model's speech
    // detector, for a recording given up, which then fails.
    rig.config->voice_model = "qwen3-asr";
    rig.hooks->update_config(rig.config);
    fake::detector().hold_load = true;
    fake::detector().load_fails = true;
    rig.hooks->toggle(kA);
    CHECK(rig.until([&] { return fake::detector().loading == 1; }));
    rig.hooks->cancel(kA);
    rig.hooks->toggle(kA);
    rig.hooks->toggle(kA);  // finished before its start
    fake::detector().hold_load = false;
    rig.ends_with(ZY_VOICE_MESSAGE_NO_SPEECH);
    CHECK(rig.mic.made == 1);
}

// The worker has an expired text's keys released on the main thread, later: a voice key in between starts a
// recording that this release must not stop.
void an_expired_text_does_not_stop_the_next_recording() {
    Rig rig;
    rig.listen();
    rig.speak();
    rig.hooks->toggle(kA);
    CHECK(rig.until([&] { return rig.state() == cxxime::kVoiceDone; }));
    // Until it is run, the poll for secure input queues no second look. Waited for, not slept for:
    // a hook that caught the poll's thread, which queues under the lock toggle() takes, would hang.
    CHECK(wait_for([&] { return rig.env->pending() > 0; }));
    std::atomic<bool> queued{false};
    rig.env->set_hook([&] { queued = true; });  // called under the service's lock: it may not wait
    // The worker has queued the release.
    CHECK(wait_for([&] { return queued.load(); }, nullptr, 9000));
    rig.env->set_hook({});
    const int opened = rig.mic.opened;
    rig.hooks->toggle(kA);
    CHECK(rig.until([&] { return rig.mic.opened == opened + 1; }));
    usleep(100000);
    rig.env->pump();
    CHECK(rig.state() == cxxime::kVoiceListening && rig.held());
    CHECK(rig.mic.is_open());
    CHECK(rig.mic.push(fake::sound(0.5)));
    rig.hooks->toggle(kA);
    CHECK(rig.take() == kHello);
}

// The poll for secure input sleeps while there is nothing to look after.
void the_poll_sleeps_when_idle() {
    Rig rig;
    // Comes to rest: 200 ms (40 of the rig's 5 ms) without a wakeup. A busy machine may deliver the
    // last one late, so it is not asked of a particular 200 ms.
    auto quiet = [&] {
        return rig.until([&] {
            const std::uint64_t before = rig.hooks->poll_wakeups();
            usleep(200000);
            return rig.hooks->poll_wakeups() == before;
        });
    };
    CHECK(quiet());
    for (int recording = 0; recording < 2; ++recording) {
        rig.listen();
        const std::uint64_t before = rig.hooks->poll_wakeups();
        CHECK(rig.until([&] { return rig.hooks->poll_wakeups() >= before + 5; }, 2000));
        rig.env->secure = true;  // still found
        CHECK(rig.until([&] { return rig.state() == cxxime::kVoiceIdle; }, 2000));
        rig.env->secure = false;
        CHECK(quiet());
    }
}

// Given up between the key and the microphone's opening: it is never opened.
void cancelled_before_the_microphone_opens() {
    for (const bool finished : {false, true}) {
        Rig rig;
        fake::detector().hold_load = true;
        rig.hooks->toggle(kA);
        CHECK(rig.until([&] { return fake::detector().loading == 1; }));
        if (finished) {
            rig.hooks->toggle(kA);
        } else {
            rig.hooks->cancel(kA);
        }
        fake::detector().hold_load = false;
        usleep(50000);
        rig.env->pump();
        CHECK(rig.mic.made == 0);
        if (finished) {
            rig.ends_with(ZY_VOICE_MESSAGE_NO_SPEECH);
        } else {
            rig.dropped();
        }
    }
    // A slow device (a headset waking up): cancel does not wait, and it is closed right after.
    Rig rig;
    rig.mic.hold_start = true;
    rig.hooks->toggle(kA);
    CHECK(rig.until([&] { return rig.mic.starting == 1; }));
    const auto before = Clock::now();
    rig.hooks->cancel(kA);
    CHECK(ms_since(before) < 500);
    rig.mic.hold_start = false;
    CHECK(rig.until([&] { return rig.mic.starting == 0 && !rig.mic.is_open(); }));
    rig.dropped();
}

void text_not_taken() {
    Rig rig;
    rig.listen();
    rig.speak();
    const auto start = Clock::now();  // before the text is there, however late it is seen
    rig.hooks->toggle(kA);
    CHECK(rig.until([&] { return rig.state() == cxxime::kVoiceDone; }));
    CHECK(rig.held());
    CHECK(rig.until([&] { return rig.state() == cxxime::kVoiceIdle && !rig.held(); }, 9000));
    CHECK(ms_since(start) > 4500);  // 5 s for the client
    std::string text;
    CHECK(rig.hooks->take_status(kA, &text) == cxxime::kVoiceIdle && text.empty());
}

// The worker frees a session's keys through the main queue: late, it must not free those of a
// recording that started meanwhile.
void a_late_release_does_not_free_a_new_recording() {
    Rig rig;
    rig.listen();
    rig.speak(1.0, 0.0f);
    const int queued = rig.env->queued;
    rig.hooks->toggle(kA);
    // No speech; the main thread is busy, so the release waits in its queue.
    CHECK(wait_for([&] { return fake::overlay().message == ZY_VOICE_MESSAGE_NO_SPEECH && rig.env->queued > queued; }));
    usleep(20000);
    CHECK(rig.held());
    const int opened = rig.mic.opened;
    rig.hooks->toggle(kA);
    rig.env->pump();
    CHECK(rig.held());
    CHECK(rig.until([&] { return rig.mic.opened == opened + 1; }));
    CHECK(rig.state() == cxxime::kVoiceListening);
    rig.hooks->cancel(kA);
    rig.dropped();
}

void punctuation() {
    const std::string ascii = "\xE4\xBD\xA0\xE5\xA5\xBD, \xE4\xB8\x96\xE7\x95\x8C.";  // 你好, 世界.
    for (const bool chinese : {false, true}) {
        Rig rig;
        rig.chinese_punct = chinese;
        rig.listen();
        rig.speak();
        rig.hooks->toggle(kA);
        CHECK(rig.take() == (chinese ? kHello : ascii));
    }
    // Switched while recording (the switch keys work then): the dispatch asks for the state after
    // every key, and the text follows the mode at the end.
    Rig rig;
    rig.listen();
    rig.speak();
    rig.chinese_punct = false;
    rig.state();
    fake::click_stop();  // no key, no hook call: what was last seen counts
    CHECK(!rig.mic.is_open());
    CHECK(rig.take() == ascii);
}

// Longer than one answer of the Windows protocol: here all of it is typed. Longer than kMaxVoiceTextBytes: the
// beginning is typed, in whole characters, and the bar says so.
void a_text_that_was_too_long() {
    {
        std::string text;
        while (text.size() < 2 * cxxime::kVoiceTextCapacity) text += "\xE4\xBD\xA0";  // 你
        CHECK(text.size() <= cxxime::kMaxVoiceTextBytes);
        Rig rig;
        fake::set_recognizers([&](fake::Recognizers& state) { state.text = text; });
        rig.listen();
        rig.speak();
        rig.hooks->toggle(kA);
        CHECK(rig.take() == text);
        CHECK(fake::overlay().bar == Bar::kHidden && fake::overlay().messages.empty());
    }
    std::string text;
    while (text.size() < 2 * cxxime::kMaxVoiceTextBytes) text += "\xE4\xBD\xA0";  // 你
    Rig rig;
    fake::set_recognizers([&](fake::Recognizers& state) { state.text = text; });
    rig.listen();
    rig.speak();
    rig.hooks->toggle(kA);
    const std::string typed = rig.take();
    CHECK(typed.size() <= cxxime::kMaxVoiceTextBytes && typed.size() + 3 > cxxime::kMaxVoiceTextBytes);
    CHECK(typed.size() % 3 == 0 && text.compare(0, typed.size(), typed) == 0);
    CHECK(fake::overlay().bar == Bar::kMessage && fake::overlay().message == ZY_VOICE_MESSAGE_SHORTENED);
    CHECK(fake::overlay().trouble.empty());

    // One that fits: nothing is said.
    fake::set_recognizers([](fake::Recognizers& state) { state.text = kHello; });
    rig.listen();
    rig.speak();
    rig.hooks->toggle(kA);
    CHECK(rig.take() == kHello);
    CHECK(fake::overlay().bar == Bar::kHidden && fake::overlay().messages.size() == 1);

    // A plugin's text that its host has cut.
    cxxime::plugin::VoiceResult result;
    result.outcome.status = cxxime::plugin::Status::kOk;
    result.text = kHello;
    CHECK(!PluginFinalBackend::outcome_of(result).shortened);
    result.shortened = true;
    CHECK(PluginFinalBackend::outcome_of(result).shortened);
}

void secure_input() {
    {
        Rig rig;  // found by the poll while recording
        rig.listen();
        rig.speak();
        rig.env->secure = true;
        CHECK(rig.until([&] { return rig.state() == cxxime::kVoiceIdle; }, 2000));
        rig.dropped();
        CHECK(fake::overlay().bar == Bar::kMessage && fake::overlay().message == ZY_VOICE_MESSAGE_SECURE_INPUT);
        usleep(30000);
        CHECK(fake::count(fake::recognizers(), "transcribe") == 0);
    }
    // At the moment of a call, before any poll: the text is never given out, and the key that
    // would end the recording drops it.
    const std::function<void(Rig&)> calls[] = {
        [](Rig& rig) { rig.hooks->toggle(kA); },
        [](Rig& rig) { rig.hooks->finish(kA); },
        [](Rig& rig) {
            std::string text = "unchanged";
            CHECK(rig.hooks->take_status(kA, &text) == cxxime::kVoiceIdle && text.empty());
        },
    };
    for (const auto& call : calls) {
        Rig rig;
        rig.listen();
        rig.speak();
        rig.env->secure = true;
        call(rig);
        rig.dropped();
        CHECK(fake::overlay().message == ZY_VOICE_MESSAGE_SECURE_INPUT);
        usleep(30000);
        CHECK(fake::count(fake::recognizers(), "transcribe") == 0);
    }
    Rig rig;
    rig.listen();
    rig.speak();
    rig.hooks->toggle(kA);
    CHECK(rig.until([&] { return rig.state() == cxxime::kVoiceDone; }));
    rig.env->secure = true;
    std::string text = "unchanged";
    CHECK(rig.hooks->take_status(kA, &text) == cxxime::kVoiceIdle && text.empty());
    rig.dropped();
}

void text_while_speaking() {
    Rig rig([](cxxime::Config& config) { config.voice_model = "qwen3-asr"; });
    rig.chinese_punct = false;
    rig.listen();
    CHECK(rig.until([&] { return fake::recognizers().loading == 0 && fake::count(fake::recognizers(), "load qwen") == 1; }));
    rig.speak(0.7);
    CHECK(rig.until([&] { return !fake::overlay().partials.empty(); }));
    // The same punctuation as the final text, UTF-8 all the way to the bar.
    CHECK(fake::overlay().partial == "\xE4\xBD\xA0\xE5\xA5\xBD, \xE4\xB8\x96\xE7\x95\x8C.");
    rig.speak(0.6);
    CHECK(rig.until([&] { return fake::count(fake::recognizers(), "partial") >= 2; }));
    rig.hooks->toggle(kA);
    rig.take();
    const fake::Recognizers state = fake::recognizers();
    CHECK(fake::count(state, "start") == 1);
    CHECK(fake::count(state, "finish 20800") == 1);
    CHECK(fake::count(state, "transcribe") == 0);
}

// The text while speaking in the input box (issue #117).
struct Live : Rig {
    Live() : Rig([](cxxime::Config& config) { config.voice_model = "qwen3-asr"; }) {}

    static void recognizes(const std::string& text) {
        fake::set_recognizers([&](fake::Recognizers& r) { r.text = text; });
    }
    std::string poll(bool text_in_box, std::uint32_t want = cxxime::kVoiceListening) {
        std::string text = "unchanged";
        CHECK(hooks->take_status(kA, &text, nullptr, text_in_box) == want);
        return text;
    }
    // Says something, recognized as `text`, and waits until the client is given it.
    void say(const std::string& text) {
        recognizes(text);
        speak(0.6);
        CHECK(until([&] { return poll(true) == text; }));
    }
    void bar_says(const std::string& text) {
        CHECK(until([&] { return fake::overlay().partial == text; }));
    }
};

void the_client_shows_the_text_or_the_bar_does() {
    {
        Live rig;  // a client that does not: only the state
        rig.listen();
        Live::recognizes("one two");
        rig.speak(0.6);
        rig.bar_says("one two");
        CHECK(rig.poll(false).empty());
        rig.hooks->cancel(kA);
    }
    Live rig;
    rig.listen();
    CHECK(rig.poll(true).empty());
    rig.say("one two three");
    rig.say("one");  // the whole text each time: it may get shorter
    CHECK(fake::overlay().partials.empty());
    std::string other = "unchanged";
    CHECK(rig.hooks->take_status(kB, &other, nullptr, true) == cxxime::kVoiceIdle && other.empty());
    // The input box cannot show it any more: the bar has it at once, and what comes next.
    CHECK(rig.poll(false).empty());
    CHECK(fake::overlay().partials == std::vector<std::string>{"one"});
    Live::recognizes("one four");
    rig.speak(0.6);
    rig.bar_says("one four");
    // And back: the bar's goes.
    CHECK(rig.poll(true) == "one four");
    CHECK(fake::overlay().partial.empty() && fake::overlay().bar == Bar::kListening);
    // It stays in the input box until the final text comes; the bar only says "recognizing".
    CHECK(rig.until([&] { return fake::recognizers().running == 0; }));
    fake::set_recognizers([](fake::Recognizers& r) {
        r.hold_run = true;
        r.text = "one four five";
    });
    const std::size_t shown = fake::overlay().partials.size();
    rig.hooks->toggle(kA);
    CHECK(rig.poll(true, cxxime::kVoiceRecognizing) == "one four");
    CHECK(rig.poll(false, cxxime::kVoiceRecognizing).empty());
    CHECK(fake::overlay().bar == Bar::kRecognizing && fake::overlay().partials.size() == shown);
    fake::set_recognizers([](fake::Recognizers& r) { r.hold_run = false; });
    CHECK(rig.until([&] { return rig.state() == cxxime::kVoiceDone; }));
    CHECK(rig.poll(true, cxxime::kVoiceDone) == "one four five");
    CHECK(rig.poll(true, cxxime::kVoiceIdle).empty());
}

// "Only my own voice" (issue #118): the made-up speaker model takes positive samples for the user's voice.
// Its files and the voice sample are there while this lives.
struct OwnVoiceFiles {
    OwnVoiceFiles() {
        fake::reset_own_voice();
        const std::string dir = g_local_data + "/" + cxxime::voice::kOwnVoiceDir;
        mkdir(dir.c_str(), 0700);
        mkdir((dir + "/v1").c_str(), 0700);
        write_file(dir + "/v1/" + cxxime::voice::kOwnVoiceModelFile, "x");
        write_file(dir + "/v1/" + cxxime::voice::kOwnVoiceWeightsFile, "x");
        write_file(manifest(), "{\"version\": 1, \"dir\": \"v1\"}");
        CHECK(cxxime::voice::write_own_voice_sample(fake::sound(3.0)));
    }
    ~OwnVoiceFiles() {
        remove_model();
        cxxime::voice::delete_own_voice_sample();
        fake::reset_own_voice();
    }
    static std::string manifest() { return g_local_data + "/" + cxxime::voice::kOwnVoiceDir + "/voice.json"; }
    static void remove_model() { ::unlink(manifest().c_str()); }
};

void only_my_own_voice() {
    OwnVoiceFiles files;
    const auto on = [](cxxime::Config& config) { config.voice_own_voice = true; };
    // Others are muted, not cut out: the length stays.
    {
        Rig rig(on);
        for (int recording = 1; recording <= 2; ++recording) {
            rig.listen();
            rig.speak(1.0);
            rig.speak(0.5, -0.5f);
            rig.hooks->toggle(kA);
            CHECK(rig.take() == kHello);
            CHECK(fake::own_voice().runs == recording && fake::own_voice().loads == 1);  // loaded once
            CHECK(fake::count(fake::recognizers(), "transcribe 24000") == recording);
        }
        CHECK(fake::count(fake::recognizers(), "transcribe 24000 with others") == 0);
    }
    // Only others: nothing is recognized, and the bar says so.
    {
        Rig rig(on);
        rig.listen();
        rig.speak(1.0, -0.5f);
        rig.hooks->toggle(kA);
        rig.ends_with(ZY_VOICE_MESSAGE_OWN_VOICE_NOT_FOUND);
        CHECK(fake::count(fake::recognizers(), "transcribe") == 0);
        // Nobody at all is still "no speech", without the speaker model.
        const int runs = fake::own_voice().runs;
        rig.listen();
        rig.speak(1.0, 0.0f);
        rig.hooks->toggle(kA);
        rig.ends_with(ZY_VOICE_MESSAGE_NO_SPEECH);
        CHECK(fake::own_voice().runs == runs);
    }
    // The built-in model's text while speaking has everybody's voice; the text put in is of the user's alone, so
    // it is recognized again as a whole.
    {
        Rig rig([](cxxime::Config& config) {
            config.voice_own_voice = true;
            config.voice_model = "qwen3-asr";
        });
        rig.listen();
        rig.speak(0.7);
        CHECK(rig.until([&] { return !fake::overlay().partials.empty(); }));
        rig.speak(0.5, -0.5f);
        rig.hooks->toggle(kA);
        CHECK(rig.take() == kHello);
        CHECK(fake::count(fake::recognizers(), "finish") == 0);
        CHECK(fake::count(fake::recognizers(), "transcribe 19200") == 1);
        CHECK(fake::count(fake::recognizers(), "transcribe 19200 with others") == 0);
    }
}

// The switch is off, or the speaker model cannot do its work: the whole recording is recognized.
void own_voice_without_its_model() {
    enum class Case { kOff, kNoModel, kNoSample, kLoadFails, kRunFails };
    for (const Case which : {Case::kOff, Case::kNoModel, Case::kNoSample, Case::kLoadFails, Case::kRunFails}) {
        OwnVoiceFiles files;
        if (which == Case::kNoModel) OwnVoiceFiles::remove_model();
        if (which == Case::kNoSample) CHECK(cxxime::voice::delete_own_voice_sample());
        fake::own_voice().load_fails = which == Case::kLoadFails;
        fake::own_voice().run_fails = which == Case::kRunFails;
        Rig rig([&](cxxime::Config& config) { config.voice_own_voice = which != Case::kOff; });
        rig.listen();
        rig.speak(1.0);
        rig.speak(0.5, -0.5f);
        rig.hooks->toggle(kA);
        CHECK(rig.take() == kHello);
        CHECK(fake::count(fake::recognizers(), "transcribe 24000 with others") == 1);
        const bool asked = which == Case::kRunFails || which == Case::kLoadFails;  // answers "failed"
        CHECK(fake::own_voice().runs == (asked ? 1 : 0));
    }
}

// Given up while the speaker model works: it is interrupted, nothing is recognized, and the next recording goes on.
void cancelled_while_the_own_voice_is_looked_for() {
    OwnVoiceFiles files;
    Rig rig([](cxxime::Config& config) { config.voice_own_voice = true; });
    rig.listen();
    rig.speak();
    fake::own_voice().hold_run = true;
    rig.hooks->toggle(kA);
    CHECK(rig.until([&] { return fake::own_voice().running == 1; }));
    CHECK(rig.state() == cxxime::kVoiceRecognizing);
    rig.hooks->cancel(kA);
    rig.dropped();
    CHECK(fake::own_voice().interrupts >= 1);
    CHECK(rig.until([&] { return fake::own_voice().running == 0; }));
    fake::own_voice().hold_run = false;
    CHECK(fake::count(fake::recognizers(), "transcribe") == 0);
    rig.listen();
    rig.speak();
    rig.hooks->toggle(kA);
    CHECK(rig.take() == kHello);
}

// However a recording is dropped, the next one starts without its text, and on the bar.
void a_dropped_recording_leaves_no_live_text() {
    const std::function<void(Rig&)> drops[] = {
        [](Rig& rig) { rig.hooks->cancel(kA); },
        [](Rig& rig) { rig.hooks->focus_in(kB); },
        [](Rig& rig) { rig.hooks->session_ended(kA); },
        [](Rig& rig) { CHECK(rig.mic.fail(Status::kFailed)); },
        [](Rig& rig) {
            rig.env->secure = true;
            CHECK(rig.until([&] { return rig.state() == cxxime::kVoiceIdle; }));
            rig.env->secure = false;
        },
        [](Rig& rig) {  // the recognizer fails at the end
            fake::set_recognizers([](fake::Recognizers& r) { r.run_fails = true; });
            rig.hooks->toggle(kA);
            CHECK(rig.until([&] { return rig.state() == cxxime::kVoiceIdle; }));
            fake::set_recognizers([](fake::Recognizers& r) { r.run_fails = false; });
        },
        [](Rig& rig) {  // its text is taken
            rig.hooks->toggle(kA);
            rig.take();
        },
    };
    for (const auto& drop : drops) {
        Live rig;
        rig.listen();
        CHECK(rig.poll(true).empty());  // before anything is said, or the bar may have it first
        rig.say("one two");
        drop(rig);
        CHECK(rig.until([&] { return rig.state() == cxxime::kVoiceIdle && !rig.held() && !rig.mic.is_open(); }));
        CHECK(rig.poll(true, cxxime::kVoiceIdle).empty());
        rig.listen();
        CHECK(rig.poll(true).empty());
        CHECK(rig.poll(false).empty());
        CHECK(fake::overlay().partials.empty());
        Live::recognizes("three");
        rig.speak(0.6);
        rig.bar_says("three");
        rig.hooks->cancel(kA);
    }
}

// The bar is changed under the service's lock from three threads at once: nobody waits for another.
void polls_while_the_text_changes() {
    Live rig;
    rig.config->voice_max_seconds = 9;  // counted from the start
    rig.hooks->update_config(rig.config);
    for (int round = 0; round < 3; ++round) {
        rig.listen();
        std::atomic<bool> ended{false};
        std::thread microphone([&] {
            for (int i = 0; i < 80 && rig.mic.push(fake::sound(0.1)); ++i) usleep(1000);
            ended = true;
        });
        for (int i = 0; !ended; ++i) {
            Live::recognizes(i % 2 ? "one" : "one two");
            rig.poll(i % 3 == 0);
            rig.hooks->update_config(rig.config);
            rig.env->pump();
        }
        microphone.join();
        CHECK(!fake::overlay().times_left.empty() && !fake::overlay().partials.empty());
        fake::click_stop();
        rig.take();
    }
}

void the_stop_button() {
    Rig rig;
    fake::click_stop();  // nothing to stop
    CHECK(rig.state() == cxxime::kVoiceIdle);
    rig.listen();
    rig.speak();
    fake::click_stop();
    CHECK(fake::overlay().bar == Bar::kRecognizing);
    CHECK(!rig.mic.is_open());
    CHECK(rig.take() == kHello);
}

void stopped_at_any_time() {
    // While recognizing: the service's thread is waiting for a request that never answers.
    {
        Rig rig;
        fake::set_recognizers([](fake::Recognizers& r) { r.hold_run = true; });
        rig.listen();
        rig.speak();
        rig.hooks->toggle(kA);
        CHECK(rig.until([&] { return fake::recognizers().running == 1; }));
        const auto before = Clock::now();
        rig.hooks->stop();
        CHECK(ms_since(before) < 2000);
        CHECK(fake::count(fake::recognizers(), "shutdown") == 1);
        CHECK(!rig.held() && !rig.mic.is_open());
    }
    // While loading and recording.
    {
        Rig rig;
        fake::set_recognizers([](fake::Recognizers& r) { r.hold_load = true; });
        rig.listen();
        CHECK(rig.until([&] { return fake::recognizers().loading == 1; }));
        rig.hooks->stop();
        CHECK(!rig.held() && !rig.mic.is_open());
    }
    // With a release still waiting in the main queue.
    {
        Rig rig;
        rig.listen();
        const int queued = rig.env->queued;
        rig.hooks->toggle(kA);
        CHECK(wait_for([&] { return rig.env->queued > queued; }));
        rig.hooks->stop();
        CHECK(!rig.held());
    }
    // Calls after stop() do nothing (the window's handle is gone).
    Rig rig;
    rig.hooks->stop();
    rig.hooks->toggle(kA);
    rig.hooks->finish(kA);
    rig.hooks->cancel(kA);
    rig.hooks->focus_in(kB);
    rig.hooks->focus_out(kA);
    rig.hooks->set_anchor(1, 2, 3, 4, 5);
    rig.hooks->update_config(rig.config);
    rig.hooks->session_ended(kA);
    std::string text = "unchanged";
    CHECK(rig.hooks->take_status(kA, &text) == cxxime::kVoiceIdle && text.empty());
    CHECK(rig.state() == cxxime::kVoiceIdle);
    CHECK(rig.mic.made == 0);
    CHECK(fake::overlay().dead_calls == 0);
}

}  // namespace

int main() {
    test_support::start_watchdog(150, "mac_voice_service_test");
    const std::string root = test_support::make_temp_dir("zhiyi-voice-service");
    g_local_data = root + "/local";
    setenv("ZHIYI_HOME", root.c_str(), 1);
    setenv("ZHIYI_LOCAL_DATA_DIR", g_local_data.c_str(), 1);
    install_models(g_local_data);

    const std::pair<const char*, void (*)()> tests[] = {
        {"the bar under a skin and following the system", the_bar_keeps_the_look_under_a_skin_and_follows_the_system},
        {"a recording from start to text", a_recording_from_start_to_text},
        {"refusals", refusals},
        {"endings without text", endings_without_text},
        {"microphone errors", microphone_errors},
        {"longest length", longest_length},
        {"the last seconds are counted", the_last_seconds_are_counted},
        {"a pause ends it", a_pause_ends_it},
        {"cancel and focus", cancel_and_focus},
        {"closes while the model loads", closes_while_the_model_loads},
        {"cancel while recognizing", cancel_while_recognizing},
        {"cancelled before the microphone opens", cancelled_before_the_microphone_opens},
        {"text not taken", text_not_taken},
        {"a late release does not free a new recording", a_late_release_does_not_free_a_new_recording},
        {"punctuation", punctuation},
        {"a text that was too long", a_text_that_was_too_long},
        {"secure input", secure_input},
        {"text while speaking", text_while_speaking},
        {"the client shows the text or the bar does", the_client_shows_the_text_or_the_bar_does},
        {"only my own voice", only_my_own_voice},
        {"own voice without its model", own_voice_without_its_model},
        {"cancelled while the own voice is looked for", cancelled_while_the_own_voice_is_looked_for},
        {"a dropped recording leaves no live text", a_dropped_recording_leaves_no_live_text},
        {"polls while the text changes", polls_while_the_text_changes},
        {"the stop button", the_stop_button},
        {"stopped at any time", stopped_at_any_time},
        {"a new recording does not wait for a cancelled one", a_new_recording_does_not_wait_for_a_cancelled_one},
        {"the bar says listening only when it is", the_bar_says_listening_only_when_it_is},
        {"first samples as the user finishes", first_samples_as_the_user_finishes},
        {"a stale start does not take back an abort", a_stale_start_does_not_take_back_an_abort},
        {"a refused request keeps the model", a_refused_request_keeps_the_model},
        {"a failure as the user finishes", a_failure_as_the_user_finishes},
        {"a lost microphone is said at once", a_lost_microphone_is_said_at_once},
        {"a microphone lost before the user finishes", a_microphone_lost_before_the_user_finishes},
        {"a lost microphone does not stop the next recording", a_lost_microphone_does_not_stop_the_next_recording},
        {"a microphone that goes quiet", a_microphone_that_goes_quiet},
        {"a microphone that stopped before the user finishes", a_microphone_that_stopped_before_the_user_finishes},
        {"a stall is not the next recording's", a_stall_is_not_the_next_recordings},
        {"an expired text does not stop the next recording", an_expired_text_does_not_stop_the_next_recording},
        {"the poll sleeps when idle", the_poll_sleeps_when_idle},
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
