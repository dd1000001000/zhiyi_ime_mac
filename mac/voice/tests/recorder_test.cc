// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The macOS VoiceRecorder (voice_recorder_mac.cc) over a made-up microphone and speech detector:
// the windows of 512, the level meter, the longest length, errors, halt(), when it is first heard
// from and what happens when it goes quiet. No device.

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <mutex>
#include <thread>
#include <vector>

#include "fake_detector.h"
#include "fake_microphone.h"
#include "test_support.h"
#include "voice_recorder.h"
#include "watchdog.h"

namespace {

using Status = cxxime::voice::AudioSource::Status;
using Clock = std::chrono::steady_clock;

fake::Microphone g_mic;
cxxime::voice::SpeechDetector g_detector;

bool wait_for(const std::function<bool()>& condition) {
    const auto deadline = Clock::now() + std::chrono::seconds(5);
    while (!condition()) {
        if (Clock::now() > deadline) return false;
        std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
    return true;
}

struct Heard {
    std::mutex mutex;
    std::vector<float> levels;
    int speaking = 0;
    std::atomic<int> errors{0};
    std::atomic<int> limits{0};
    std::atomic<int> error{static_cast<int>(VoiceRecorder::Error::kNone)};

    VoiceRecorder::Listener listener() {
        VoiceRecorder::Listener out;
        out.level = [this](float level, bool talk) {
            std::lock_guard<std::mutex> lock(mutex);
            levels.push_back(level);
            if (talk) ++speaking;
        };
        out.error = [this](VoiceRecorder::Error e) {
            error = static_cast<int>(e);
            ++errors;
        };
        out.limit = [this] {
            CHECK(!g_mic.is_open());
            ++limits;
        };
        return out;
    }
    std::size_t windows() {
        std::lock_guard<std::mutex> lock(mutex);
        return levels.size();
    }
};

void start(VoiceRecorder& recorder, Heard& heard, int max_seconds = 60) {
    const int opened = g_mic.opened;
    recorder.start(&g_detector, max_seconds, heard.listener());
    CHECK(recorder.recording());
    CHECK(wait_for([&] { return g_mic.opened > opened; }));
}

void windows_and_levels() {
    VoiceRecorder recorder;
    Heard heard;
    start(recorder, heard);
    // 511 samples are not a window; the 512th makes one; chunks need not match windows.
    CHECK(g_mic.push(std::vector<float>(511, 0.1f)));
    CHECK(heard.windows() == 0 && fake::detector().windows == 0);
    CHECK(g_mic.push(std::vector<float>(1, 0.1f)));
    CHECK(heard.windows() == 1 && fake::detector().windows == 1);
    CHECK(g_mic.push(std::vector<float>(1024, 0.01f), 700));
    CHECK(heard.windows() == 3);
    CHECK(g_mic.push(std::vector<float>(512, 0.0f)));
    CHECK(g_mic.push(std::vector<float>(512, 1.0f)));
    CHECK(g_mic.push(std::vector<float>(100, 0.5f)));
    {
        std::lock_guard<std::mutex> lock(heard.mutex);
        CHECK(heard.levels.size() == 5);
        // -20 dB, -40 dB, silence and full scale on the -50..-10 dB scale.
        const float want[] = {0.75f, 0.25f, 0.25f, 0.0f, 1.0f};
        for (std::size_t i = 0; i < 5 && i < heard.levels.size(); ++i) {
            CHECK(std::fabs(heard.levels[i] - want[i]) < 0.001f);
        }
        CHECK(heard.speaking == 1);  // only full scale is over the made-up detector's line
    }
    CHECK(recorder.snapshot().size() == 512 + 1024 + 512 + 512 + 100);
    bool speech = true;
    const std::vector<float> all = recorder.stop(&speech);
    CHECK(!speech);  // one window is not speech
    CHECK(all.size() == 2660);
    CHECK(all.front() == 0.1f && all[600] == 0.01f && all.back() == 0.5f);
    CHECK(!g_mic.is_open() && !recorder.recording());
    CHECK(recorder.snapshot().empty());
    CHECK(heard.errors == 0 && heard.limits == 0);
}

void speech_is_this_recordings() {
    VoiceRecorder recorder;
    Heard heard;
    start(recorder, heard);
    CHECK(g_mic.push(fake::sound(1.0)));
    bool speech = false;
    CHECK(recorder.stop(&speech).size() == 16000);
    CHECK(speech);
    // Stopped again without a recording in between: nothing, and no speech left over.
    CHECK(recorder.stop(&speech).empty());
    CHECK(!speech);
    start(recorder, heard);
    CHECK(g_mic.push(fake::sound(1.0, 0.0f)));
    recorder.stop(&speech);
    CHECK(!speech);
}

void longest_length() {
    for (const int seconds : {1, 3}) {
        VoiceRecorder recorder;
        Heard heard;
        start(recorder, heard, seconds);
        g_mic.push(fake::sound(seconds + 2.0), 1234);
        CHECK(wait_for([&] { return heard.limits == 1; }));
        CHECK(!g_mic.is_open());
        CHECK(!g_mic.push(fake::sound(0.1)));
        bool speech = false;
        CHECK(recorder.stop(&speech).size() == static_cast<std::size_t>(seconds) * 16000);
        CHECK(speech && heard.limits == 1 && heard.errors == 0);
    }
    // The default of voice.max_seconds, and 0 meaning at least a second.
    VoiceRecorder recorder;
    Heard heard;
    start(recorder, heard, 120);
    g_mic.push(fake::sound(121.0));
    CHECK(wait_for([&] { return heard.limits == 1; }));
    CHECK(heard.windows() == 3750);  // the level of every 32 ms, up to the last
    bool speech = false;
    CHECK(recorder.stop(&speech).size() == 1920000);
    start(recorder, heard, 0);
    g_mic.push(fake::sound(2.0));
    CHECK(wait_for([&] { return heard.limits == 2; }));
    CHECK(recorder.stop(&speech).size() == 16000);
}

void errors() {
    const std::pair<Status, VoiceRecorder::Error> cases[] = {
        {Status::kNoDevice, VoiceRecorder::Error::kNoDevice},
        {Status::kDenied, VoiceRecorder::Error::kDenied},
        {Status::kFailed, VoiceRecorder::Error::kFailed},
    };
    for (const auto& [status, error] : cases) {
        // At start.
        VoiceRecorder recorder;
        Heard heard;
        g_mic.start_status = status;
        recorder.start(&g_detector, 60, heard.listener());
        CHECK(wait_for([&] { return heard.errors == 1; }));
        CHECK(heard.error == static_cast<int>(error));
        CHECK(!g_mic.is_open());
        bool speech = true;
        CHECK(recorder.stop(&speech).empty() && !speech);
        g_mic.start_status = Status::kOk;
        // While recording.
        Heard later;
        start(recorder, later);
        CHECK(g_mic.push(fake::sound(0.5)));
        CHECK(g_mic.fail(status));
        CHECK(wait_for([&] { return later.errors == 1; }));
        CHECK(later.error == static_cast<int>(error) && later.limits == 0);
        CHECK(wait_for([&] { return !g_mic.is_open(); }));  // closed right after
        CHECK(recorder.stop(&speech).size() == 8000);
    }
    // No source set: no microphone is opened.
    cxxime::voice::set_audio_source_factory({});
    VoiceRecorder recorder;
    Heard heard;
    recorder.start(&g_detector, 60, heard.listener());
    CHECK(wait_for([&] { return heard.errors == 1; }));
    CHECK(heard.error == static_cast<int>(VoiceRecorder::Error::kFailed));
    cxxime::voice::set_audio_source_factory(g_mic.factory());
}

void halt_closes_at_once() {
    VoiceRecorder recorder;
    Heard heard;
    start(recorder, heard);
    CHECK(g_mic.push(fake::sound(0.5)));
    const std::size_t windows = heard.windows();
    recorder.halt();
    CHECK(!g_mic.is_open());  // closed when halt() returns
    CHECK(!g_mic.push(fake::sound(0.5)));
    CHECK(heard.windows() == windows);
    CHECK(recorder.snapshot().size() == 8000);  // what was recorded stays
    CHECK(recorder.recording());
    recorder.halt();
    bool speech = false;
    CHECK(recorder.stop(&speech).size() == 8000);
    CHECK(speech && heard.errors == 0 && heard.limits == 0);
    recorder.halt();  // nothing to halt
}

void halt_from_the_listener() {
    VoiceRecorder recorder;
    std::atomic<int> levels{0};
    VoiceRecorder::Listener listener;
    listener.level = [&](float, bool) {
        if (++levels == 2) recorder.halt();  // as a pause that ends the recording
    };
    const int opened = g_mic.opened;
    recorder.start(&g_detector, 60, std::move(listener));
    CHECK(wait_for([&] { return g_mic.opened > opened; }));
    CHECK(g_mic.push(std::vector<float>(1536, 0.5f)));  // does not deadlock
    CHECK(wait_for([&] { return !g_mic.is_open(); }));
    bool speech = false;
    CHECK(recorder.stop(&speech).size() == 1536);
}

void halt_while_the_device_opens() {
    VoiceRecorder recorder;
    Heard heard;
    g_mic.hold_start = true;
    const int opened = g_mic.opened;
    const int closed = g_mic.closed;
    recorder.start(&g_detector, 60, heard.listener());  // does not wait for the device
    CHECK(wait_for([&] { return g_mic.starting == 1; }));
    const auto before = Clock::now();
    recorder.halt();
    CHECK(Clock::now() - before < std::chrono::milliseconds(500));  // nor does halt()
    g_mic.hold_start = false;
    // Whatever the device did, it is closed right after, without stop().
    CHECK(wait_for([&] { return g_mic.opened == opened + 1 && g_mic.closed == closed + 1; }) ||
          (g_mic.opened == opened && !g_mic.is_open()));
    CHECK(!g_mic.is_open());
    CHECK(heard.errors == 0);
}

void not_wanted_is_never_opened() {
    VoiceRecorder recorder;
    Heard heard;
    const int made = g_mic.made;
    VoiceRecorder::Listener listener = heard.listener();
    listener.wanted = [] { return false; };
    recorder.start(&g_detector, 60, std::move(listener));
    std::this_thread::sleep_for(std::chrono::milliseconds(50));
    CHECK(g_mic.made == made && !g_mic.is_open() && !recorder.recording());
    bool speech = true;
    CHECK(recorder.stop(&speech).empty() && !speech);
}

void capturing_once_before_the_first_level() {
    VoiceRecorder recorder;
    std::vector<int> order;  // 0 capturing, 1 a level; the test's thread is the source's
    for (int recording = 0; recording < 2; ++recording) {
        order.clear();
        VoiceRecorder::Listener listener;
        listener.capturing = [&] { order.push_back(0); };
        listener.level = [&](float, bool) { order.push_back(1); };
        const int opened = g_mic.opened;
        recorder.start(&g_detector, 60, std::move(listener));
        CHECK(wait_for([&] { return g_mic.opened > opened; }));
        CHECK(order.empty());  // open is not yet heard from
        CHECK(g_mic.push(std::vector<float>(100, 0.5f)));
        CHECK((order == std::vector<int>{0}));
        CHECK(g_mic.push(std::vector<float>(1024, 0.5f)));
        CHECK((order == std::vector<int>{0, 1, 1}));
        bool speech = false;
        recorder.stop(&speech);
    }
}

// Nothing here may depend on how fast this thread runs: times are taken before what the recorder
// counts from (so they are never shorter than its own), and a try in which this thread was held
// back for the limit, when the source really was quiet that long, says nothing and is made again.
void a_source_that_goes_quiet() {
    // Far more than the 50 ms between the buffers below, also where timers are delayed.
    constexpr std::chrono::milliseconds kLimit{1000};
    constexpr int kTries = 10;
    for (const bool ever : {true, false}) {
        bool judged = false;
        for (int attempt = 0; attempt < kTries && !judged; ++attempt) {
            VoiceRecorder recorder;
            Heard heard;
            VoiceRecorder::Listener listener = heard.listener();
            listener.silence_limit = kLimit;
            const int opened = g_mic.opened;
            Clock::time_point last = Clock::now();  // before the opening, then before each buffer
            recorder.start(&g_detector, 60, std::move(listener));
            CHECK(wait_for([&] { return g_mic.opened > opened; }));
            if (ever) {
                // Silence that keeps coming is not quiet in this sense, however long.
                Clock::duration longest{0};  // at least the longest the recorder had nothing
                bool taken = true;
                const auto begin = Clock::now();
                while (Clock::now() - begin < 2 * kLimit) {
                    const auto before = Clock::now();
                    taken = g_mic.push(fake::sound(0.05, 0.0f)) && taken;
                    longest = (std::max)(longest, Clock::now() - last);
                    last = before;
                    std::this_thread::sleep_for(std::chrono::milliseconds(50));
                }
                const bool alive = taken && heard.errors == 0 && g_mic.is_open();
                if ((std::max)(longest, Clock::now() - last) >= kLimit) continue;  // held back
                CHECK(alive);
            }
            judged = true;
            CHECK(wait_for([&] { return heard.errors == 1; }));
            CHECK(Clock::now() - last >= kLimit);
            CHECK(heard.error == static_cast<int>(VoiceRecorder::Error::kFailed));
            CHECK(wait_for([&] { return !g_mic.is_open(); }) && heard.limits == 0);
        }
        CHECK(judged);
    }
    // Ended otherwise: nothing is reported later.
    bool judged = false;
    for (int attempt = 0; attempt < kTries && !judged; ++attempt) {
        VoiceRecorder recorder;
        Heard heard;
        VoiceRecorder::Listener listener = heard.listener();
        listener.silence_limit = kLimit;
        const int opened = g_mic.opened;
        const auto before = Clock::now();
        recorder.start(&g_detector, 60, std::move(listener));
        CHECK(wait_for([&] { return g_mic.opened > opened; }));
        recorder.halt();
        if (Clock::now() - before >= kLimit) continue;  // it may have gone quiet before halt()
        judged = true;
        std::this_thread::sleep_for(kLimit + kLimit / 2);
        CHECK(heard.errors == 0);
    }
    CHECK(judged);
    // The default is long enough for a device that wakes up slowly.
    CHECK(VoiceRecorder::Listener().silence_limit == std::chrono::seconds(5));
}

// Whoever ends the recording learns whether the source had stopped giving samples before.
void a_stall_is_noted_by_whoever_ends_it() {
    constexpr std::chrono::milliseconds kStall{500};
    const auto open = [&](VoiceRecorder& recorder, Heard& heard) {
        VoiceRecorder::Listener listener = heard.listener();
        listener.stall_limit = kStall;
        const int opened = g_mic.opened;
        recorder.start(&g_detector, 60, std::move(listener));
        CHECK(wait_for([&] { return g_mic.opened > opened; }));
    };
    for (const bool by_stop : {false, true}) {
        VoiceRecorder recorder;
        Heard heard;
        const auto end = [&] {
            bool spoke = false;
            if (by_stop) return recorder.stop(&spoke).size();
            recorder.halt();
            return recorder.snapshot().size();
        };
        // Ended while the samples come.
        open(recorder, heard);
        CHECK(!recorder.has_samples());
        CHECK(g_mic.push(fake::sound(0.1)));
        CHECK(recorder.has_samples());
        CHECK(end() == 1600);
        CHECK(!recorder.stalled());
        // Silence that keeps coming, for longer than the limit.
        open(recorder, heard);
        const auto begin = Clock::now();
        while (Clock::now() - begin < 2 * kStall) {
            CHECK(g_mic.push(fake::sound(0.05, 0.0f)));
            std::this_thread::sleep_for(std::chrono::milliseconds(50));
        }
        CHECK(g_mic.push(fake::sound(0.05, 0.0f)));
        end();
        CHECK(!recorder.stalled());
        // Nothing ever came: not a stall, there is nothing to take for the whole.
        open(recorder, heard);
        std::this_thread::sleep_for(kStall + kStall / 2);
        CHECK(end() == 0);
        CHECK(!recorder.stalled() && !recorder.has_samples());
        // They stopped.
        open(recorder, heard);
        CHECK(g_mic.push(fake::sound(0.1)));
        std::this_thread::sleep_for(kStall + kStall / 2);
        CHECK(!recorder.stalled());  // not ended yet
        CHECK(end() == 1600);
        CHECK(recorder.stalled());
        bool spoke = false;
        recorder.stop(&spoke);  // ended already: what the first end found stays
        CHECK(recorder.stalled() && !recorder.has_samples());
        CHECK(heard.errors == 0);
    }
    // A recording that ended by itself (the longest length) did not stall, however late it is
    // stopped.
    VoiceRecorder recorder;
    Heard heard;
    VoiceRecorder::Listener listener = heard.listener();
    listener.stall_limit = kStall;
    const int opened = g_mic.opened;
    recorder.start(&g_detector, 1, std::move(listener));
    CHECK(wait_for([&] { return g_mic.opened > opened; }));
    g_mic.push(fake::sound(1.0));
    CHECK(wait_for([&] { return heard.limits == 1; }));
    std::this_thread::sleep_for(kStall + kStall / 2);
    bool spoke = false;
    CHECK(recorder.stop(&spoke).size() == 16000);
    CHECK(!recorder.stalled());
    // Several buffers of the real source (0.1 to 0.4 s each) fit into the default.
    CHECK(VoiceRecorder::Listener().stall_limit == std::chrono::milliseconds(1500));
}

// A device that has stopped working may take long to close: the listener is not kept waiting,
// since whoever shows "listening" has to stop doing so now.
void a_failure_is_told_before_the_device_is_closed() {
    for (const bool quiet : {false, true}) {
        VoiceRecorder recorder;
        Heard heard;
        VoiceRecorder::Listener listener = heard.listener();
        if (quiet) listener.silence_limit = std::chrono::milliseconds(200);
        const int opened = g_mic.opened;
        recorder.start(&g_detector, 60, std::move(listener));
        CHECK(wait_for([&] { return g_mic.opened > opened; }));
        CHECK(g_mic.push(fake::sound(0.5)));
        g_mic.stopping = 0;
        g_mic.hold_stop = true;
        if (!quiet) CHECK(g_mic.fail(Status::kNoDevice));
        CHECK(wait_for([&] { return heard.errors == 1; }));
        CHECK(wait_for([&] { return g_mic.stopping == 1; }));
        CHECK(g_mic.is_open());  // still closing
        g_mic.push(fake::sound(0.5));  // what the device still gives is not taken
        CHECK(recorder.snapshot().size() == 8000);
        g_mic.hold_stop = false;
        bool speech = false;
        CHECK(recorder.stop(&speech).size() == 8000);
        CHECK(!g_mic.is_open() && heard.errors == 1 && heard.limits == 0);
    }
}

// halt() from another thread at every moment of a recording's life: nothing stays open.
void halt_races() {
    VoiceRecorder recorder;
    std::atomic<bool> quit{false};
    std::thread other([&] {
        while (!quit) {
            recorder.halt();
            std::this_thread::yield();
        }
    });
    const std::vector<float> block(4096, 0.5f);
    for (int i = 0; i < 300; ++i) {
        VoiceRecorder::Listener listener;
        listener.wanted = [] { return true; };
        recorder.start(&g_detector, i % 3 ? 60 : 1, std::move(listener));
        if (i % 2) std::this_thread::sleep_for(std::chrono::microseconds(i % 7 * 50));
        g_mic.push(block, 512);
        bool speech = false;
        recorder.stop(&speech);
        CHECK(!g_mic.is_open());
    }
    quit = true;
    other.join();
}

}  // namespace

int main() {
    test_support::start_watchdog(60, "mac_voice_recorder_test");
    std::string error;
    CHECK(g_detector.load(L"unused", &error));
    cxxime::voice::set_audio_source_factory(g_mic.factory());
    windows_and_levels();
    speech_is_this_recordings();
    longest_length();
    errors();
    halt_closes_at_once();
    halt_from_the_listener();
    halt_while_the_device_opens();
    not_wanted_is_never_opened();
    capturing_once_before_the_first_level();
    a_source_that_goes_quiet();
    a_stall_is_noted_by_whoever_ends_it();
    a_failure_is_told_before_the_device_is_closed();
    halt_races();
    CHECK(!g_mic.is_open() && g_mic.opened == g_mic.closed);
    const int failures = test_support::failures();
    std::printf("%s: %d failures\n", failures ? "FAILED" : "ok", failures);
    return failures ? 1 : 0;
}
