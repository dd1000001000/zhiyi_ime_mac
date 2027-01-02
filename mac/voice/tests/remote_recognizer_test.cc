// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The recognizer proxy (remote_recognizer.cc) with the real worker loop over a made-up recognizer
// (fake_asr_worker.cc): what is passed through, and what happens when the worker crashes, hangs,
// answers nonsense, is killed, or its parent is. No models, no ONNX Runtime calls.
//
//   remote_recognizer_test [--default-path]   --default-path: only that the proxy finds the worker
//                                             in ../Helpers of its own application
//   remote_recognizer_test --parent FAKE DIR MODE   used by the test itself

#include <cxxime/qwen_asr.h>
#include <cxxime/voice_recognizer.h>

#include <dirent.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#include <atomic>
#include <cerrno>
#include <chrono>
#include <cstring>
#include <functional>
#include <memory>
#include <thread>

#include <zhiyi/paths.h>
#include <zhiyi/unicode.h>

#include "../asr_protocol.h"
#include "fake_commands.h"
#include "test_support.h"
#include "watchdog.h"
#include "zy_voice_remote.h"

extern char** environ;

namespace {

namespace voice = cxxime::voice;
namespace remote = cxxime::voice::remote;
namespace asr = zhiyi::asr;
using Clock = std::chrono::steady_clock;

std::string g_fake = ZHIYI_FAKE_ASR_WORKER;
std::string g_temp;
int g_folders = 0;

std::wstring wide(const std::string& text) { return zhiyi::platform::utf8_to_wide(text); }

long long ms_since(Clock::time_point start) {
    return std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now() - start).count();
}

bool has(const std::string& text, const std::string& part) { return text.find(part) != std::string::npos; }

int pid_in(const std::string& text) {
    const std::size_t at = text.find("pid=");
    return at == std::string::npos ? 0 : std::atoi(text.c_str() + at + 4);
}

// Gone altogether: not running and not a zombie.
bool gone(int pid) { return pid > 0 && kill(pid, 0) != 0 && errno == ESRCH; }

bool wait_gone(int pid, int timeout_ms) {
    const auto start = Clock::now();
    while (!gone(pid)) {
        if (ms_since(start) > timeout_ms) return false;
        usleep(2000);
    }
    return true;
}

// A new folder for the marks of one case.
std::string folder() {
    const std::string path = g_temp + "/case" + std::to_string(++g_folders);
    mkdir(path.c_str(), 0700);
    return path;
}

void fresh(int request_ms = 20000, int load_ms = 20000) {
    remote::reset_for_test();
    remote::Options options;
    options.worker_path = g_fake;
    options.load_timeout_ms = load_ms;
    options.request_timeout_ms = request_ms;
    options.per_audio_second_ms = 0;
    remote::set_options(options);
}

std::vector<float> sound(int command, std::size_t count = 160) {
    std::vector<float> samples(count, 1.0f);
    samples[0] = fake::sample_for(command);
    return samples;
}

struct Sense {
    voice::SpeechRecognizer recognizer;
    std::string error, text;

    bool load(const std::string& model, const std::string& marks) {
        return recognizer.load(wide(model), wide(marks), -1, 3, &error);
    }
    bool run(int command, std::size_t count = 160) {
        const std::vector<float> samples = sound(command, count);
        error.clear();
        return recognizer.transcribe(samples.data(), samples.size(), voice::Language::kEnglish, false, &text,
                                     &error);
    }
};

struct Qwen {
    voice::QwenRecognizer recognizer;
    std::string error, text;

    bool load(const std::string& model, const std::string& marks) {
        return recognizer.load({wide(model), wide(marks), L"t", L"m", L"c"}, 2, &error);
    }
    bool partial(int command) {
        const std::vector<float> samples = sound(command);
        error.clear();
        return recognizer.partial(samples.data(), samples.size(), &text, &error);
    }
    bool finish(int command) {
        const std::vector<float> samples = sound(command);
        error.clear();
        return recognizer.finish(samples.data(), samples.size(), &text, &error);
    }
};

void passes_everything_through() {
    fresh();
    const std::string marks = folder() + "/路径 with space";
    mkdir(marks.c_str(), 0700);
    Sense s;
    CHECK(!s.recognizer.loaded());
    CHECK(!s.run(fake::kNone) && s.error == "model not loaded");
    CHECK(s.load("模型.onnx", marks));
    CHECK(s.recognizer.loaded());
    const std::vector<float> samples = {2.0f, 3.0f, 4.0f};
    CHECK(s.recognizer.transcribe(samples.data(), samples.size(), voice::Language::kCantonese, true, &s.text,
                                  &s.error));
    CHECK(has(s.text, "transcribe ") && has(s.text, " n=3 sum=9 lang=3 itn=1 "));
    CHECK(has(s.text, " kind=0 threads=3 gpu=-1 files=[模型.onnx][" + marks + "]"));
    CHECK(pid_in(s.text) == remote::last_worker_pid());
    CHECK(s.run(fake::kNone) && has(s.text, " lang=2 itn=0 "));
    // Nothing recorded: the worker still answers.
    CHECK(s.recognizer.transcribe(nullptr, 0, voice::Language::kAuto, true, &s.text, &s.error));
    CHECK(has(s.text, " n=0 "));
    // 61 s of sound: far more than a pipe holds.
    CHECK(s.run(fake::kNone, 61 * voice::kSampleRate) && has(s.text, " n=976000 sum=976999 "));
    // The default of voice.max_seconds, and the longest it can be set to.
    CHECK(s.run(fake::kNone, 120 * voice::kSampleRate) && has(s.text, " n=1920000 sum=1920999 "));
    CHECK(s.run(fake::kNone, 300 * voice::kSampleRate) && has(s.text, " n=4800000 sum=4800999 "));
    // More than a request can carry.
    std::vector<float> huge(asr::kMaxRequestBody / sizeof(float), 0.0f);
    CHECK(!s.recognizer.transcribe(huge.data(), huge.size(), voice::Language::kAuto, true, &s.text, &s.error));
    CHECK(s.error == "recording too long" && s.text.empty());
    CHECK(s.run(fake::kStdoutNoise) && has(s.text, " n=160 "));
}

void qwen_passes_everything_through() {
    fresh();
    Qwen q;
    CHECK(q.load("enc", folder()));
    CHECK(has((q.partial(fake::kNone), q.text), " started=-1 starts=0 "));  // no start() was called
    q.recognizer.start(voice::Language::kMandarin);
    CHECK(q.partial(fake::kNone) && has(q.text, "partial ") && has(q.text, " started=1 starts=1 "));
    CHECK(q.partial(fake::kNone) && has(q.text, " starts=1 "));  // told once
    CHECK(q.finish(fake::kNone) && has(q.text, "finish ") && has(q.text, " started=1 starts=1 "));
    CHECK(has(q.text, " kind=1 threads=2 gpu=-1 files=[enc]["));
    CHECK(has(q.text, "][t][m][c]"));
    q.recognizer.start(voice::Language::kEnglish);
    CHECK(q.finish(fake::kNone) && has(q.text, " started=2 starts=2 "));
    const std::vector<float> samples = sound(fake::kNone);
    CHECK(q.recognizer.transcribe(samples.data(), samples.size(), voice::Language::kCantonese, &q.text, &q.error));
    CHECK(has(q.text, "transcribe ") && has(q.text, " lang=3 "));
}

void destroying_ends_the_process() {
    fresh();
    int pid = 0;
    {
        Sense s;
        CHECK(s.load("m", folder()));
        pid = remote::last_worker_pid();
        CHECK(pid > 0 && kill(pid, 0) == 0);
    }
    CHECK(gone(pid));
    {
        Sense s;
        CHECK(s.load("m", folder()));
        pid = remote::last_worker_pid();
        // Loading again replaces the process.
        CHECK(s.load("other", folder()));
        CHECK(remote::last_worker_pid() != pid && gone(pid));
    }
}

// A worker that does not leave when its input closes (stopped here, so it cannot) is killed.
void a_worker_that_does_not_leave_is_killed() {
    fresh();
    auto s = std::make_unique<Sense>();
    CHECK(s->load("m", folder()));
    const int pid = remote::last_worker_pid();
    CHECK(pid > 0 && kill(pid, SIGSTOP) == 0);
    const auto start = Clock::now();
    s.reset();
    CHECK(ms_since(start) >= 400 && ms_since(start) < 4000);  // given 500 ms to go by itself
    const bool ended = gone(pid);
    CHECK(ended);
    if (!ended && pid > 0) {
        kill(pid, SIGKILL);
        waitpid(pid, nullptr, 0);
    }
}

// The pipes to a worker stay with it. Other processes this one starts must not hold them (the
// worker would not see its input close), and the worker must hold nothing else of this process's.
void descriptors_are_not_passed_on() {
    fresh();
    // As any other file or pipe of the input method that is inherited by default.
    int other[2];
    CHECK(pipe(other) == 0);
    std::vector<bool> before(512);
    for (int fd = 0; fd < 512; ++fd) before[fd] = fcntl(fd, F_GETFD) != -1;
    Sense s;
    CHECK(s.load("m", folder()));
    int pipes = 0;
    for (int fd = 0; fd < 512; ++fd) {
        struct stat info {};
        if (before[fd] || fstat(fd, &info) != 0 || !S_ISFIFO(info.st_mode)) continue;
        ++pipes;
        CHECK((fcntl(fd, F_GETFD) & FD_CLOEXEC) != 0);
    }
    CHECK(pipes == 2);
    // With the worker running, closing our end of the other pipe ends it: it holds no copy.
    close(other[1]);
    pollfd entry = {other[0], POLLIN, 0};
    CHECK(poll(&entry, 1, 2000) == 1);
    char c = 0;
    CHECK(fcntl(other[0], F_SETFL, O_NONBLOCK) == 0);
    CHECK(read(other[0], &c, 1) == 0);
    close(other[0]);
}

void a_model_error_keeps_the_worker() {
    fresh();
    Sense s;
    CHECK(s.load("m", folder()));
    const int pid = remote::last_worker_pid(), started = remote::workers_started();
    CHECK(!s.run(fake::kError) && s.error == "made-up model error" && s.text.empty());
    CHECK(s.run(fake::kNone) && pid_in(s.text) == pid);
    CHECK(remote::workers_started() == started);
    Sense bad;
    CHECK(!bad.load(fake::kLoadFail, folder()) && bad.error == "made-up load error");
    CHECK(!bad.recognizer.loaded() && wait_gone(remote::last_worker_pid(), 0));
}

void a_crash_is_retried_once() {
    fresh();
    Sense s;
    CHECK(s.load("m", folder()));
    int pid = remote::last_worker_pid(), started = remote::workers_started();
    CHECK(s.run(fake::kCrash + fake::kOnce));
    CHECK(s.error.empty());  // what the lost worker did is nothing to a caller that got its text
    CHECK(remote::workers_started() == started + 1);
    CHECK(pid_in(s.text) == remote::last_worker_pid() && pid_in(s.text) != pid && gone(pid));
    // Every time: one replacement, then the request fails.
    started = remote::workers_started();
    CHECK(!s.run(fake::kCrash) && s.error == "the recognizer process failed");
    CHECK(remote::workers_started() == started + 1);
    // The next recording gets a worker again.
    CHECK(s.run(fake::kNone));
    CHECK(remote::workers_started() == started + 2);
}

void a_stream_gets_one_replacement_per_recording() {
    fresh();
    Qwen q;
    CHECK(q.load("m", folder()));
    q.recognizer.start(voice::Language::kMandarin);
    CHECK(q.partial(fake::kNone));
    int started = remote::workers_started();
    // The new worker is told start again.
    CHECK(q.partial(fake::kCrash + fake::kOnce) && has(q.text, " started=1 starts=1 "));
    CHECK(q.error.empty());
    CHECK(remote::workers_started() == started + 1);
    started = remote::workers_started();
    CHECK(!q.partial(fake::kCrash) && q.error == "the recognizer process failed");
    CHECK(!q.partial(fake::kNone));
    CHECK(!q.finish(fake::kNone) && q.error == "the recognizer process failed");
    CHECK(remote::workers_started() == started);
    q.recognizer.start(voice::Language::kEnglish);
    CHECK(q.finish(fake::kNone) && has(q.text, " started=2 "));
    CHECK(remote::workers_started() == started + 1);
}

void a_hang_is_ended_and_not_retried_at_once() {
    fresh(700);
    Sense s;
    CHECK(s.load("m", folder()));
    const int pid = remote::last_worker_pid(), started = remote::workers_started();
    const auto start = Clock::now();
    CHECK(!s.run(fake::kHang) && s.error == "the recognizer took too long");
    const long long took = ms_since(start);
    CHECK(took >= 650 && took < 5000);
    CHECK(gone(pid) && remote::workers_started() == started);
    CHECK(s.run(fake::kNone));
    CHECK(remote::workers_started() == started + 1);
}

// The time allowed grows with the sound.
void long_sound_gets_longer() {
    fresh(300);
    remote::Options options;
    options.worker_path = g_fake;
    options.request_timeout_ms = 300;
    options.per_audio_second_ms = 200;
    remote::set_options(options);
    Sense s;
    CHECK(s.load("m", folder()));
    const auto start = Clock::now();
    CHECK(!s.run(fake::kHang, 5 * voice::kSampleRate));
    const long long took = ms_since(start);
    CHECK(took >= 1250 && took < 6000);
}

// A worker that stops reading: the write must not wait for ever.
void a_blocked_write_times_out() {
    fresh(700);
    Sense s;
    CHECK(s.load("m", folder()));
    const int pid = remote::last_worker_pid();
    CHECK(kill(pid, SIGSTOP) == 0);
    const auto start = Clock::now();
    CHECK(!s.run(fake::kNone, 60 * voice::kSampleRate) && s.error == "the recognizer took too long");
    CHECK(ms_since(start) < 5000);
    CHECK(gone(pid));
}

void a_hanging_load_times_out() {
    fresh(20000, 700);
    Sense s;
    const auto start = Clock::now();
    CHECK(!s.load(fake::kLoadHang, folder()) && s.error == "the recognizer took too long");
    CHECK(ms_since(start) < 5000);
    CHECK(!s.recognizer.loaded() && gone(remote::last_worker_pid()));
}

void nonsense_is_not_believed() {
    for (int command : {fake::kGarbage, fake::kHugeLength, fake::kTruncated, fake::kWrongId, fake::kBadBody}) {
        fresh(3000);
        Sense s;
        CHECK(s.load("m", folder()));
        int started = remote::workers_started();
        const auto start = Clock::now();
        CHECK(s.run(command + fake::kOnce));  // the replacement answers
        CHECK(has(s.text, " n=160 "));
        CHECK(remote::workers_started() == started + 1);
        started = remote::workers_started();
        CHECK(!s.run(command));
        CHECK(s.text.empty() && s.error == "the recognizer process failed");
        CHECK(remote::workers_started() == started + 1);
        // Found out from what was sent, not by waiting for the time limit.
        CHECK(ms_since(start) < 2500);
        CHECK(wait_gone(remote::last_worker_pid(), 0));
        if (test_support::failures().load()) {
            std::printf("  (command %d)\n", command);
            return;
        }
    }
}

// Killed while idle (the system short of memory): this process survives the broken pipe.
void a_worker_killed_while_idle_is_replaced() {
    fresh();
    signal(SIGPIPE, SIG_DFL);
    Sense s;
    CHECK(s.load("m", folder()));
    int pid = remote::last_worker_pid();
    CHECK(kill(pid, SIGKILL) == 0);
    usleep(200000);
    CHECK(s.run(fake::kNone, 10 * voice::kSampleRate));
    CHECK(pid_in(s.text) != pid && gone(pid));
}

void a_load_that_crashes() {
    fresh();
    Sense s;
    int started = remote::workers_started();
    CHECK(!s.load(fake::kLoadCrash, folder()) && s.error == "the recognizer process failed");
    CHECK(remote::workers_started() == started + 1);  // a load is not tried twice by itself
    // Without begin_recording() each object counts for itself.
    for (int i = 0; i < 3; ++i) {
        Sense again;
        CHECK(!again.load(fake::kLoadCrash, folder()));
    }
    CHECK(remote::workers_started() == started + 4);

    // With it: the recording's first load, one replacement, and no more.
    remote::begin_recording();
    started = remote::workers_started();
    for (int i = 0; i < 4; ++i) {
        Sense again;
        CHECK(!again.load(fake::kLoadCrash, folder()) && again.error == "the recognizer process failed");
    }
    CHECK(remote::workers_started() == started + 2);
    {
        Sense good;
        CHECK(!good.load("m", folder()));  // the same recording
        remote::begin_recording();
        CHECK(good.load("m", folder()));
        CHECK(good.run(fake::kNone));
    }
    // A crash then a load that works, in one recording: nothing is left over for a second crash,
    // but starting the other model (not a replacement) still works.
    remote::begin_recording();
    const std::string marks = folder();
    Sense first, second;
    CHECK(!first.load(fake::kLoadCrashOnce, marks));
    CHECK(second.load(fake::kLoadCrashOnce, marks));
    Sense other;
    CHECK(other.load("m", folder()));
    started = remote::workers_started();
    CHECK(!second.run(fake::kCrash));
    CHECK(remote::workers_started() == started);
    CHECK(!other.run(fake::kCrash + fake::kOnce));
    // transcribe() is not a boundary once the input method says where recordings start.
    CHECK(!second.run(fake::kNone));
    CHECK(remote::workers_started() == started);
    remote::begin_recording();
    CHECK(second.run(fake::kNone));
}

void a_worker_that_cannot_be_started() {
    fresh();
    remote::Options options;
    options.worker_path = g_temp + "/no-such-worker";
    remote::set_options(options);
    Sense s;
    const int started = remote::workers_started();
    CHECK(!s.load("m", folder()) && has(s.error, "cannot start the recognizer process"));
    CHECK(!s.recognizer.loaded() && remote::workers_started() == started);
    // Removed after the model was loaded (an update of the application).
    options.worker_path = g_fake;
    remote::set_options(options);
    Sense t;
    CHECK(t.load("m", folder()));
    options.worker_path = g_temp + "/no-such-worker";
    remote::set_options(options);
    CHECK(!t.run(fake::kCrash) && has(t.error, "cannot start the recognizer process"));
}

void abort_ends_the_wait() {
    fresh(30000);
    Sense s;
    CHECK(s.load("m", folder()));
    Sense idle;
    CHECK(idle.load("m", folder()));
    const int idle_pid = remote::last_worker_pid();
    const int started = remote::workers_started();
    std::thread other([] {
        usleep(300000);
        remote::abort_requests();
    });
    const auto start = Clock::now();
    CHECK(!s.run(fake::kHang) && s.error == "cancelled");
    CHECK(ms_since(start) < 5000);
    other.join();
    CHECK(remote::workers_started() == started);  // not tried again
    remote::begin_recording();
    CHECK(idle.run(fake::kNone) && pid_in(idle.text) == idle_pid);  // idle workers are kept
    CHECK(s.run(fake::kNone));  // and the aborted one can be used again
    // An abort during a load.
    std::thread again([] {
        usleep(300000);
        remote::abort_requests();
    });
    Sense hanging;
    CHECK(!hanging.load(fake::kLoadHang, folder()) && hanging.error == "cancelled");
    again.join();
}

// An abort holds until the next recording: one that finds no request waiting is not lost.
void an_abort_holds_until_the_next_recording() {
    fresh(30000);
    Sense s;
    CHECK(s.load("m", folder()));
    const int pid = remote::last_worker_pid();
    Qwen q;
    CHECK(q.load("m", folder()));
    q.recognizer.start(voice::Language::kMandarin);
    CHECK(q.partial(fake::kNone));
    const int started = remote::workers_started();
    remote::abort_requests();
    CHECK(!s.run(fake::kNone) && s.error == "cancelled");
    CHECK(!q.partial(fake::kNone) && q.error == "cancelled");
    CHECK(!q.finish(fake::kNone) && q.error == "cancelled");
    Sense late;
    CHECK(!late.load("m", folder()) && late.error == "cancelled");
    CHECK(remote::workers_started() == started);
    remote::begin_recording();
    // The idle workers were left alone, with their models.
    CHECK(s.run(fake::kNone) && pid_in(s.text) == pid);
    CHECK(q.finish(fake::kNone));
    CHECK(late.load("m", folder()));
    CHECK(remote::workers_started() == started + 1);
}

// What the service asks before it throws a recognizer away (it has one at a time).
void a_worker_is_there_until_it_is_ended() {
    fresh(30000);
    CHECK(!remote::has_worker());
    {
        Sense s;
        CHECK(s.load("m", folder()));
        const int pid = remote::last_worker_pid();
        CHECK(remote::has_worker());
        CHECK(!s.run(fake::kError) && remote::has_worker());
        // Only refused: the process and its model stay.
        remote::abort_requests();
        CHECK(!s.run(fake::kNone) && s.error == "cancelled");
        CHECK(remote::has_worker());
        remote::begin_recording();
        CHECK(s.run(fake::kNone) && pid_in(s.text) == pid);
        // Ended while it was waited for: gone as soon as it is aborted, reaped or not.
        std::atomic<bool> left{true};
        std::thread other([&] {
            usleep(300000);
            remote::abort_requests();
            left = remote::has_worker();
        });
        CHECK(!s.run(fake::kHang) && s.error == "cancelled");
        other.join();
        CHECK(!left && !remote::has_worker());
        remote::begin_recording();
        CHECK(s.run(fake::kNone) && remote::has_worker());
        // Lost, and so is its replacement.
        CHECK(!s.run(fake::kCrash));
        CHECK(!remote::has_worker());
        remote::begin_recording();
        CHECK(s.run(fake::kNone) && remote::has_worker());
    }
    CHECK(!remote::has_worker());
}

// Aborts at every moment of a load, also between the process's start and the request: none of them
// may leave the load waiting out its time limit.
void an_abort_during_a_start_is_not_lost() {
    fresh(30000, 1500);
    const std::string marks = folder();
    for (int i = 0; i < 40; ++i) {
        remote::begin_recording();
        std::atomic<bool> go{false};
        std::thread other([&, i] {
            while (!go) std::this_thread::yield();
            usleep(static_cast<useconds_t>(i * 50));
            remote::abort_requests();
        });
        Sense s;
        const auto start = Clock::now();
        go = true;
        const bool loaded = s.load(fake::kLoadHang, marks);
        const long long took = ms_since(start);
        other.join();
        CHECK(!loaded && s.error == "cancelled" && took < 1000);
        if (loaded || s.error != "cancelled") break;  // one is enough
    }
}

void shutdown_ends_everything() {
    fresh(30000);
    Sense s;
    CHECK(s.load("m", folder()));
    Sense idle;
    CHECK(idle.load("m", folder()));
    const int idle_pid = remote::last_worker_pid();
    std::thread other([] {
        usleep(300000);
        remote::shutdown();
    });
    const auto start = Clock::now();
    CHECK(!s.run(fake::kHang) && s.error == "cancelled");
    CHECK(ms_since(start) < 5000);
    other.join();
    const int started = remote::workers_started();
    CHECK(!idle.run(fake::kNone) && idle.error == "cancelled");
    CHECK(wait_gone(idle_pid, 0));
    Sense late;
    CHECK(!late.load("m", folder()) && late.error == "cancelled");
    CHECK(remote::workers_started() == started);
    // The voice service starts again in this process (a data folder move).
    remote::resume();
    Sense again;
    CHECK(again.load("m", folder()));
    CHECK(remote::workers_started() == started + 1);
}

// ---- The worker's own side ----

struct Spawned {
    pid_t pid = 0;
    int to = -1, from = -1;
};

Spawned spawn_with_pipes(const std::string& program, std::vector<std::string> arguments) {
    int in[2], out[2];
    Spawned child;
    if (pipe(in) != 0 || pipe(out) != 0) return child;
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_adddup2(&actions, in[0], 0);
    posix_spawn_file_actions_adddup2(&actions, out[1], 1);
    for (int fd : {in[0], in[1], out[0], out[1]}) posix_spawn_file_actions_addclose(&actions, fd);
    arguments.insert(arguments.begin(), program);
    std::vector<char*> argv;
    for (std::string& a : arguments) argv.push_back(&a[0]);
    argv.push_back(nullptr);
    if (posix_spawn(&child.pid, program.c_str(), &actions, nullptr, argv.data(), environ) != 0) child.pid = 0;
    posix_spawn_file_actions_destroy(&actions);
    close(in[0]);
    close(out[1]);
    child.to = in[1];
    child.from = out[0];
    return child;
}

// The exit status, or -1 when it did not exit by itself in time (it is then killed).
int exit_status(pid_t pid, int timeout_ms) {
    const auto start = Clock::now();
    int status = 0;
    while (waitpid(pid, &status, WNOHANG) == 0) {
        if (ms_since(start) > timeout_ms) {
            kill(pid, SIGKILL);
            waitpid(pid, &status, 0);
            return -1;
        }
        usleep(2000);
    }
    return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
}

void send_frame(int fd, std::uint16_t type, const std::vector<char>& body) {
    const asr::Header header = asr::make_header(type, 1, body.size());
    CHECK(write(fd, &header, sizeof(header)) == static_cast<ssize_t>(sizeof(header)));
    CHECK(write(fd, body.data(), body.size()) == static_cast<ssize_t>(body.size()));
}

std::vector<char> load_body(const std::string& model) {
    asr::Writer body;
    body.u32(asr::kSenseVoice);
    body.i32(1);
    body.i32(-1);
    body.u32(1);
    body.string(model);
    return body.data;
}

void the_worker_ends_with_its_input() {
    signal(SIGPIPE, SIG_IGN);
    // Closed while idle.
    Spawned child = spawn_with_pipes(g_fake, {});
    CHECK(child.pid > 0);
    close(child.to);
    CHECK(exit_status(child.pid, 3000) == 0);
    close(child.from);
    // Closed while a request is being worked on.
    child = spawn_with_pipes(g_fake, {});
    send_frame(child.to, asr::kLoad, load_body(fake::kLoadHang));
    usleep(200000);
    close(child.to);
    CHECK(exit_status(child.pid, 3000) == 0);
    close(child.from);
    // Not a frame.
    child = spawn_with_pipes(g_fake, {});
    const char junk[] = "GET / HTTP/1.1\r\nHost: nowhere\r\n\r\n";
    CHECK(write(child.to, junk, sizeof(junk)) > 0);
    CHECK(exit_status(child.pid, 3000) == 2);
    close(child.to);
    close(child.from);
    // A frame too long, an unknown type, a body that does not parse.
    for (int what = 0; what < 3; ++what) {
        child = spawn_with_pipes(g_fake, {});
        if (what == 0) {
            const asr::Header header = asr::make_header(asr::kLoad, 1, asr::kMaxRequestBody + 1);
            CHECK(write(child.to, &header, sizeof(header)) > 0);
        } else if (what == 1) {
            send_frame(child.to, 42, {});
        } else {
            asr::Writer body;
            body.u32(1000);  // more samples than follow
            send_frame(child.to, asr::kPartial, body.data);
        }
        CHECK(exit_status(child.pid, 3000) == 2);
        close(child.to);
        close(child.from);
    }
    signal(SIGPIPE, SIG_DFL);
}

// The parent's side of the next test: loads, says the worker's pid, then stays busy or idle.
int parent(const std::string& marks, const std::string& mode) {
    fresh(60000);
    voice::SpeechRecognizer recognizer;
    std::string error, text;
    if (!recognizer.load(L"m", wide(marks), -1, 1, &error)) return 1;
    std::printf("%d\n", remote::last_worker_pid());
    std::fflush(stdout);
    if (mode == "busy") {
        const std::vector<float> samples = sound(fake::kHang);
        recognizer.transcribe(samples.data(), samples.size(), voice::Language::kAuto, true, &text, &error);
    }
    for (;;) pause();
}

void no_worker_outlives_its_parent(const std::string& self) {
    for (const char* mode : {"idle", "busy"}) {
        const Spawned child = spawn_with_pipes(self, {"--parent", g_fake, folder(), mode});
        CHECK(child.pid > 0);
        std::string line;
        char c = 0;
        while (read(child.from, &c, 1) == 1 && c != '\n') line.push_back(c);
        const int worker = std::atoi(line.c_str());
        CHECK(worker > 0 && kill(worker, 0) == 0);
        usleep(300000);  // "busy": the request is under way
        CHECK(kill(child.pid, SIGKILL) == 0);
        waitpid(child.pid, nullptr, 0);
        const bool ended = wait_gone(worker, 5000);
        CHECK(ended);
        if (!ended) {
            std::printf("  a %s worker outlived its parent; ending it\n", mode);
            kill(worker, SIGKILL);
        }
        close(child.to);
        close(child.from);
    }
}

int open_descriptors() {
    int count = 0;
    for (int fd = 0; fd < 512; ++fd) count += fcntl(fd, F_GETFD) != -1;
    return count;
}

void nothing_is_left_behind() {
    fresh(500);
    const int before = open_descriptors();
    for (int i = 0; i < 5; ++i) {
        Sense s;
        CHECK(s.load("m", folder()));
        CHECK(s.run(fake::kNone));
        CHECK(!s.run(i % 2 ? fake::kCrash : fake::kGarbage));
        Sense bad;
        CHECK(!bad.load(fake::kLoadCrash, folder()));
    }
    {
        Sense s;
        CHECK(s.load("m", folder()));
        CHECK(!s.run(fake::kHang));
    }
    CHECK(open_descriptors() == before);
    // No child left, running or unreaped.
    CHECK(waitpid(-1, nullptr, WNOHANG) < 0 && errno == ECHILD);
}

}  // namespace

int main(int argc, char** argv) {
    if (argc == 5 && std::string(argv[1]) == "--parent") {
        g_fake = argv[2];
        return parent(argv[3], argv[4]);
    }
    test_support::start_watchdog(150, "remote_recognizer_test");
    g_temp = test_support::make_temp_dir("zhiyi-voice-remote");

    if (argc == 2 && std::string(argv[1]) == "--default-path") {
        // This program is Contents/MacOS/..., the made-up worker Contents/Helpers/zhiyi-asr-worker.
        remote::reset_for_test();
        Sense s;
        CHECK(s.load("m", folder()));
        CHECK(s.run(fake::kNone) && has(s.text, "files=[m]["));
    } else {
        const std::string self = zhiyi::platform::executable_path();
        const std::pair<const char*, std::function<void()>> cases[] = {
            {"nothing_is_left_behind", nothing_is_left_behind},
            {"passes_everything_through", passes_everything_through},
            {"qwen_passes_everything_through", qwen_passes_everything_through},
            {"destroying_ends_the_process", destroying_ends_the_process},
            {"a_worker_that_does_not_leave_is_killed", a_worker_that_does_not_leave_is_killed},
            {"descriptors_are_not_passed_on", descriptors_are_not_passed_on},
            {"a_model_error_keeps_the_worker", a_model_error_keeps_the_worker},
            {"a_crash_is_retried_once", a_crash_is_retried_once},
            {"a_stream_gets_one_replacement_per_recording", a_stream_gets_one_replacement_per_recording},
            {"a_hang_is_ended_and_not_retried_at_once", a_hang_is_ended_and_not_retried_at_once},
            {"long_sound_gets_longer", long_sound_gets_longer},
            {"a_blocked_write_times_out", a_blocked_write_times_out},
            {"a_hanging_load_times_out", a_hanging_load_times_out},
            {"nonsense_is_not_believed", nonsense_is_not_believed},
            {"a_worker_killed_while_idle_is_replaced", a_worker_killed_while_idle_is_replaced},
            {"a_load_that_crashes", a_load_that_crashes},
            {"a_worker_that_cannot_be_started", a_worker_that_cannot_be_started},
            {"abort_ends_the_wait", abort_ends_the_wait},
            {"an_abort_holds_until_the_next_recording", an_abort_holds_until_the_next_recording},
            {"a_worker_is_there_until_it_is_ended", a_worker_is_there_until_it_is_ended},
            {"an_abort_during_a_start_is_not_lost", an_abort_during_a_start_is_not_lost},
            {"shutdown_ends_everything", shutdown_ends_everything},
            {"the_worker_ends_with_its_input", the_worker_ends_with_its_input},
            {"no_worker_outlives_its_parent", [&] { no_worker_outlives_its_parent(self); }},
        };
        for (const auto& [name, run] : cases) {
            const int before = test_support::failures().load();
            run();
            std::printf("%s %s\n", test_support::failures().load() == before ? "ok  " : "FAIL", name);
            std::fflush(stdout);
        }
    }

    test_support::remove_tree(g_temp);
    const int failures = test_support::failures().load();
    std::printf("%d failure(s)\n", failures);
    return failures ? 1 : 0;
}
