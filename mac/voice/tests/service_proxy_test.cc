// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The voice service over the real recognizer proxy (remote_recognizer.cc) and the fake worker:
// the two things the proxy asks of the service (zy_voice_remote.h begin_recording and shutdown),
// and the microphone while a worker hangs. The microphone, detector, overlay and sessions are
// made up.

#include <signal.h>
#include <unistd.h>

#include <cerrno>
#include <cstdio>

#include "fake_commands.h"
#include "service_world.h"
#include "watchdog.h"
#include "zy_voice_remote.h"

namespace {

using namespace voice_test;
namespace remote = cxxime::voice::remote;

constexpr std::uint32_t kA = 1;

std::string g_local_data;

std::string model_folder(bool qwen) {
    return g_local_data + "/" + (qwen ? cxxime::voice::kQwenVoiceDir : cxxime::voice::kVoiceDir) + "/v1/";
}

bool process_gone(int pid) { return kill(pid, 0) != 0 && errno == ESRCH; }

struct Rig {
    std::shared_ptr<Environment> env = std::make_shared<Environment>();
    fake::Microphone mic;
    bool held = false;
    std::unique_ptr<VoiceHooksMac> hooks;

    explicit Rig(const char* model = "sensevoice") {
        remote::reset_for_test();
        remote::Options options;
        options.worker_path = ZHIYI_FAKE_ASR_WORKER;
        remote::set_options(options);
        fake::reset_overlay();
        cxxime::voice::set_audio_source_factory(mic.factory());
        auto config = voice_config();
        config->voice_model = model;
        hooks = std::make_unique<VoiceHooksMac>(env);
        ::VoiceService::Sessions sessions;
        sessions.set_capture = [this](std::uint32_t, bool capturing) {
            CHECK(env->on_main_thread());
            held = capturing;
            return true;
        };
        sessions.capabilities = [](std::uint32_t) { return cxxime::kClientCapabilityVoiceInput; };
        CHECK(hooks->start(std::move(sessions), config));
    }
    ~Rig() {
        hooks->stop();
        hooks.reset();
        cxxime::voice::set_audio_source_factory({});
        CHECK(!mic.is_open() && !held);
    }
    void listen() {
        const int opened = mic.opened;
        hooks->toggle(kA);
        CHECK(wait_for([&] { return mic.opened == opened + 1; }, env.get()));
    }
    bool until_state(std::uint32_t state) {
        return wait_for([&] { return hooks->state(kA) == state; }, env.get(), 10000);
    }
    // stop() with a worker that will never answer; the time limits are 60 and 20 s.
    void stop_quickly() {
        const int pid = remote::last_worker_pid();
        const auto before = Clock::now();
        hooks->stop();
        CHECK(ms_since(before) < 3000);
        CHECK(pid > 0);
        CHECK(wait_for([&] { return process_gone(pid); }));
        CHECK(!held && !mic.is_open());
    }
};

void text_through_the_worker() {
    Rig rig;
    rig.listen();
    CHECK(rig.mic.push(fake::sound(1.0)));
    rig.hooks->toggle(kA);
    CHECK(rig.until_state(cxxime::kVoiceDone));
    std::string text;
    CHECK(rig.hooks->take_status(kA, &text) == cxxime::kVoiceDone);
    // The made-up worker says what it was asked.
    CHECK(text.find("transcribe") == 0);
    CHECK(text.find("n=16000 ") != std::string::npos);
}

void a_load_that_hangs() {
    const std::string mark = model_folder(false) + fake::kFolderLoadHang;
    write_file(mark, "");
    {
        Rig rig;
        const int started = remote::workers_started();
        rig.listen();
        CHECK(wait_for([&] { return remote::workers_started() == started + 1; }));
        CHECK(rig.mic.push(fake::sound(0.5)));
        const auto before = Clock::now();
        rig.hooks->cancel(kA);
        CHECK(ms_since(before) < 2000);
        CHECK(!rig.mic.is_open() && !rig.held);  // the load goes on; the microphone does not wait
        CHECK(rig.hooks->state(kA) == cxxime::kVoiceIdle);
        rig.stop_quickly();
    }
    unlink(mark.c_str());
}

void exit_while_recognizing() {
    Rig rig;
    rig.listen();
    std::vector<float> samples = fake::sound(1.0);
    samples[0] = fake::sample_for(fake::kHang);
    CHECK(rig.mic.push(samples));
    const int started = remote::workers_started();
    rig.hooks->toggle(kA);
    CHECK(wait_for([&] { return remote::workers_started() >= started; }));
    usleep(300000);  // the request is with the worker
    CHECK(rig.hooks->state(kA) == cxxime::kVoiceRecognizing);
    rig.stop_quickly();
}

// The worker thread is waiting for a worker that will not answer, for a recording that was given
// up: the next one opens its microphone at once and gets its text.
void a_new_recording_does_not_wait_for_a_hanging_worker() {
    for (const bool at_load : {true, false}) {
        const std::string mark = model_folder(false) + fake::kFolderLoadHang;
        if (at_load) write_file(mark, "");
        {
            Rig rig;
            const int started = remote::workers_started();
            rig.listen();
            std::vector<float> samples = fake::sound(1.0);
            if (!at_load) samples[0] = fake::sample_for(fake::kHang);
            CHECK(rig.mic.push(samples));
            CHECK(wait_for([&] { return remote::workers_started() == started + 1; }));
            if (!at_load) rig.hooks->toggle(kA);
            usleep(300000);  // the request is with the worker
            const int hanging = remote::last_worker_pid();
            rig.hooks->cancel(kA);
            if (at_load) unlink(mark.c_str());
            const int opened = rig.mic.opened;
            const auto pressed = Clock::now();
            rig.hooks->toggle(kA);
            const bool open = wait_for([&] { return rig.mic.opened == opened + 1; }, rig.env.get(), 3000);
            CHECK(open);
            std::printf("      microphone open %.0f ms after the key\n", ms_since(pressed));
            if (!open) continue;
            CHECK(wait_for([&] { return process_gone(hanging); }));
            CHECK(rig.mic.push(fake::sound(1.0)));
            rig.hooks->toggle(kA);
            CHECK(rig.until_state(cxxime::kVoiceDone));
            std::string text;
            CHECK(rig.hooks->take_status(kA, &text) == cxxime::kVoiceDone);
            CHECK(text.find("transcribe") == 0 && text.find("n=16000 ") != std::string::npos);
            CHECK(remote::workers_started() == started + 2);
        }
        unlink(mark.c_str());
    }
}

// A model that kills every worker: while speaking, Qwen's steps ask for it again and again, but a
// recording starts at most two workers (the first and one replacement).
void one_replacement_per_recording() {
    const std::string mark = model_folder(true) + fake::kFolderLoadCrash;
    write_file(mark, "");
    {
        Rig rig("qwen3-asr");
        for (int recording = 0; recording < 3; ++recording) {
            const int started = remote::workers_started();
            rig.listen();
            for (int i = 0; i < 6; ++i) {
                CHECK(rig.mic.push(fake::sound(0.6)));
                usleep(150000);
            }
            rig.hooks->toggle(kA);
            CHECK(rig.until_state(cxxime::kVoiceIdle));
            CHECK(fake::overlay().message == ZY_VOICE_MESSAGE_FAILED);
            CHECK(remote::workers_started() == started + 2);
        }
    }
    unlink(mark.c_str());
}

}  // namespace

int main() {
    test_support::start_watchdog(150, "mac_voice_service_proxy_test");
    const std::string root = test_support::make_temp_dir("zhiyi-voice-proxy");
    g_local_data = root + "/local";
    setenv("ZHIYI_HOME", root.c_str(), 1);
    setenv("ZHIYI_LOCAL_DATA_DIR", g_local_data.c_str(), 1);
    install_models(g_local_data);

    const std::pair<const char*, void (*)()> tests[] = {
        {"text through the worker", text_through_the_worker},
        {"a load that hangs", a_load_that_hangs},
        {"exit while recognizing", exit_while_recognizing},
        {"one replacement per recording", one_replacement_per_recording},
        {"a new recording does not wait for a hanging worker", a_new_recording_does_not_wait_for_a_hanging_worker},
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
