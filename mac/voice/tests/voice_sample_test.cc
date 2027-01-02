// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The voice sample of "only my own voice" as the settings program asks for it (zy_voice_sample.h),
// with a made-up microphone, speech detector, permission and secure input. The test's thread is the
// main thread; the requests come from another one, as from the control channel. Nothing here opens
// a device.

#include <unistd.h>

#include <cstdio>
#include <cstdlib>
#include <future>
#include <vector>

#include <json.hpp>

#include <cxxime/own_voice.h>

#include "service_world.h"
#include "watchdog.h"
#include "zy_voice_sample.h"

namespace {

using namespace voice_test;
using nlohmann::json;
using zhiyi::mac::VoiceSampleRecording;
using Microphone = VoiceEnvironment::Microphone;
using Status = cxxime::voice::AudioSource::Status;

std::string g_local_data;

std::size_t kept() {
    std::vector<float> sample;
    return cxxime::voice::read_own_voice_sample(&sample) ? sample.size() : 0;
}

struct Rig {
    std::shared_ptr<Environment> env = std::make_shared<Environment>();
    fake::Microphone mic;
    bool in_use = false;
    std::unique_ptr<VoiceSampleRecording> recording;

    explicit Rig(std::chrono::milliseconds patience = std::chrono::seconds(60),
                 const std::function<void(cxxime::Config&)>& tweak = {}) {
        fake::detector().hold_load = false;
        fake::detector().load_fails = false;
        cxxime::voice::set_audio_source_factory(mic.factory());
        CHECK(cxxime::voice::delete_own_voice_sample());
        recording = std::make_unique<VoiceSampleRecording>(
            env,
            [this] {
                CHECK(env->on_main_thread());
                return in_use;
            },
            patience);
        auto config = voice_config();
        config->voice_own_voice_sample_max_seconds = 10;
        config->voice_own_voice_sample_min_ms = 4000;
        if (tweak) tweak(*config);
        recording->update_config(config);
    }
    ~Rig() {
        recording.reset();
        env->pump();  // what was queued finds it gone
        CHECK(!mic.is_open());
        CHECK(mic.opened == mic.closed);
        cxxime::voice::set_audio_source_factory({});
    }
    json ask_text(const std::string& request) {
        auto answer = std::async(std::launch::async, [&] { return recording->handle(request); });
        CHECK(wait_for([&] { return answer.wait_for(std::chrono::seconds(0)) == std::future_status::ready; }, env.get(),
                       15000));
        return json::parse(answer.get());
    }
    json ask(const char* op) { return ask_text(json{{"op", op}}.dump()); }
    json start() {
        const int opened = mic.opened;
        const json answer = ask("record");
        CHECK(answer["ok"] == true && answer["state"] == "recording" && answer["error"] == "");
        CHECK(wait_for([&] { return mic.opened == opened + 1; }));
        return answer;
    }
};

bool failed(const json& answer, const char* error) {
    return answer["ok"] == true && answer["state"] == "failed" && answer["error"] == error;
}
bool refused(const json& answer, const char* error) { return answer["ok"] == false && answer["error"] == error; }

void recorded_and_deleted() {
    Rig rig;
    json now = rig.ask("status");
    CHECK(now["ok"] == true && now["state"] == "none" && now["sample"] == false && now["detector"] == true);
    CHECK(now["permission"] == "granted" && now["model"] == false && now["model_version"] == 0);
    CHECK(rig.mic.made == 0);  // asking opens nothing

    now = rig.start();
    CHECK(now["seconds"] == 0 && now["left"] == 10);
    CHECK(refused(rig.ask("record"), "busy") && refused(rig.ask("delete"), "busy"));
    CHECK(rig.mic.push(fake::sound(5.2)));
    now = rig.ask("status");
    CHECK(now["state"] == "recording" && now["seconds"] == 5 && now["left"] == 5 && now["level"] > 0.5);
    now = rig.ask("stop");
    CHECK(now["state"] == "saved" && now["sample"] == true && now["level"] == 0.0 && now["left"] == 0);
    CHECK(!rig.mic.is_open());
    CHECK(kept() == static_cast<std::size_t>(5.2 * 16000));
    CHECK(now.dump().find("wav") == std::string::npos && now.dump().find('/') == std::string::npos);
    CHECK(rig.ask("stop")["state"] == "saved");  // nothing is recorded: no error
    CHECK(rig.ask("cancel")["state"] == "saved" && kept() > 0);

    // The old one stays when a new one is dropped or does not do.
    const std::size_t before = kept();
    rig.start();
    CHECK(rig.mic.push(fake::sound(6)));
    CHECK(rig.ask("cancel")["state"] == "cancelled" && kept() == before && !rig.mic.is_open());
    rig.start();
    CHECK(rig.mic.push(fake::sound(3)) && rig.mic.push(fake::sound(4, 0.0f)));  // 3 s of speech
    CHECK(failed(rig.ask("stop"), "too_short") && kept() == before);

    now = rig.ask("delete");
    CHECK(now["ok"] == true && now["state"] == "none" && now["sample"] == false && kept() == 0);
    CHECK(rig.ask("delete")["ok"] == true);  // there is none afterwards
}

void ends_by_itself() {
    Rig rig;
    rig.start();
    rig.mic.push(fake::sound(11));  // the longest length is 10 s
    CHECK(wait_for([&] { return !rig.mic.is_open(); }));
    json now;
    CHECK(wait_for([&] { return (now = rig.ask("status"))["state"] != "recording"; }));
    CHECK(now["state"] == "saved" && kept() == 160000);

    // The microphone goes away, or does not open.
    rig.start();
    CHECK(rig.mic.fail(Status::kNoDevice));
    CHECK(wait_for([&] { return (now = rig.ask("status"))["state"] != "recording"; }));
    CHECK(failed(now, "no_microphone") && kept() == 160000);
    const std::pair<Status, const char*> cases[] = {{Status::kNoDevice, "no_microphone"},
                                                    {Status::kDenied, "microphone_denied"},
                                                    {Status::kFailed, "microphone_failed"}};
    for (const auto& [status, name] : cases) {
        rig.mic.start_status = status;
        CHECK(rig.ask("record")["ok"] == true);
        CHECK(wait_for([&] { return (now = rig.ask("status"))["state"] != "recording"; }));
        CHECK(failed(now, name));
    }
}

void refusals() {
    Rig rig;
    for (const char* text : {"", "[]", "{}", "{\"op\":1}", "{\"op\":\"play\"}"}) CHECK(refused(rig.ask_text(text), "invalid"));
    rig.env->permission = Microphone::kNotDetermined;
    CHECK(rig.ask("status")["permission"] == "not_asked" && rig.env->requests == 0);  // only a recording asks
    CHECK(failed(rig.ask("record"), "microphone_ask") && rig.env->requests == 1);
    rig.env->permission = Microphone::kDenied;
    const json denied = rig.ask("record");
    CHECK(failed(denied, "microphone_denied") && denied["permission"] == "denied" && rig.env->requests == 1);
    rig.env->permission = Microphone::kNotDetermined;
    rig.env->secure = true;
    CHECK(failed(rig.ask("record"), "secure_input") && rig.env->requests == 1);
    rig.env->secure = false;
    rig.in_use = true;
    CHECK(refused(rig.ask("record"), "busy") && rig.env->requests == 1);
    rig.in_use = false;
    rig.env->permission = Microphone::kGranted;
    fake::detector().load_fails = true;
    CHECK(failed(rig.ask("record"), "microphone_failed"));
    fake::detector().load_fails = false;
    CHECK(rig.mic.made == 0);

    // A password field gets the keyboard while recording.
    rig.start();
    CHECK(rig.mic.push(fake::sound(6)));
    rig.env->secure = true;
    CHECK(failed(rig.ask("status"), "secure_input") && !rig.mic.is_open() && kept() == 0);
}

void without_a_voice_model() {
    const std::string away = g_local_data + "-away";
    CHECK(rename(g_local_data.c_str(), away.c_str()) == 0);
    {
        Rig rig;
        CHECK(rig.ask("status")["detector"] == false);
        CHECK(failed(rig.ask("record"), "no_detector") && rig.mic.made == 0);
    }
    test_support::remove_tree(g_local_data);
    CHECK(rename(away.c_str(), g_local_data.c_str()) == 0);
}

// The voice key takes the microphone, whatever a request is doing.
void the_voice_key_comes_first() {
    Rig rig;
    rig.start();
    CHECK(rig.mic.push(fake::sound(6)));
    rig.recording->drop();
    CHECK(!rig.mic.is_open());  // at once
    CHECK(rig.ask("stop")["state"] == "cancelled" && kept() == 0);
    // Pressed while a recording begins: the microphone is not opened.
    fake::detector().hold_load = true;
    const int opened = rig.mic.opened;
    auto answer = std::async(std::launch::async, [&] { return rig.recording->handle("{\"op\":\"record\"}"); });
    CHECK(wait_for([&] { return fake::detector().loading == 1; }, rig.env.get()));
    rig.recording->drop();
    fake::detector().hold_load = false;
    CHECK(json::parse(answer.get())["ok"] == true);
    CHECK(rig.ask("status")["state"] == "cancelled" && rig.mic.opened == opened);
    rig.start();  // and the next one works
}

// The window that asked has gone: the microphone closes, and nothing is saved, not even later.
void nobody_asks() {
    Rig rig(std::chrono::milliseconds(300));
    rig.start();
    CHECK(rig.mic.push(fake::sound(6)));
    std::this_thread::sleep_for(std::chrono::milliseconds(400));
    CHECK(rig.mic.is_open());
    rig.mic.push(fake::sound(0.1));
    CHECK(wait_for([&] { return !rig.mic.is_open(); }));
    CHECK(rig.ask("status")["state"] == "cancelled" && kept() == 0);

    rig.start();
    rig.mic.push(fake::sound(11));  // to the longest length, then nobody asks
    std::this_thread::sleep_for(std::chrono::milliseconds(400));
    CHECK(rig.ask("status")["state"] == "cancelled" && kept() == 0);
}

// The input method ends: the main thread does not run its queue any more, and nothing waits for it.
void the_end() {
    Rig rig;
    rig.start();
    auto answer = std::async(std::launch::async, [&] { return rig.recording->handle("{\"op\":\"status\"}"); });
    CHECK(wait_for([&] { return rig.env->pending() == 1; }));
    const auto start = Clock::now();
    rig.recording->end();
    CHECK(refused(json::parse(answer.get()), "unavailable"));
    CHECK(ms_since(start) < 1000);
    CHECK(!rig.mic.is_open());
    CHECK(refused(json::parse(rig.recording->handle("{\"op\":\"record\"}")), "unavailable"));
    rig.env->pump();
}

// A main thread that is busy for long: no answer, and its late turn asks the user nothing.
void a_busy_main_thread() {
    Rig rig;
    rig.env->permission = Microphone::kNotDetermined;
    CHECK(refused(json::parse(std::async(std::launch::async, [&] {
                                  return rig.recording->handle("{\"op\":\"record\"}");
                              }).get()),
                  "unavailable"));
    rig.env->pump();
    CHECK(rig.env->requests == 0 && rig.mic.made == 0);
}

}  // namespace

int main() {
    test_support::start_watchdog(100, "mac_voice_sample_test");
    const std::string root = test_support::make_temp_dir("zhiyi-voice-sample");
    g_local_data = root + "/local-data";
    setenv("ZHIYI_HOME", root.c_str(), 1);
    setenv("ZHIYI_LOCAL_DATA_DIR", g_local_data.c_str(), 1);
    setenv("ZHIYI_USER_DATA_DIR", (root + "/user").c_str(), 1);
    install_models(g_local_data);

    recorded_and_deleted();
    ends_by_itself();
    refusals();
    without_a_voice_model();
    the_voice_key_comes_first();
    nobody_asks();
    the_end();
    a_busy_main_thread();

    test_support::remove_tree(root);
    const int failures = test_support::failures().load();
    if (failures) std::printf("%d checks failed\n", failures);
    else std::printf("all checks passed\n");
    return failures ? 1 : 0;
}
