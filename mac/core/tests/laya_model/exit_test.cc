// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The process ends while LayaRerank's loader thread is inside a load (laya_rerank.h,
// finish_model_loads_for_exit). The real model and ONNX Runtime; the load is held where the test
// wants it by a model folder whose rl_agent_config.json is a FIFO: the loader opens it (after ONNX
// Runtime is opened, before the environment and the sessions are made) and stays there until the
// test has opened the other end (so the test knows the load is under way) and closed it again.
// No test here lets exit() run under a load, so none can crash:
// what is checked is that the wait ends only after the load, at the latest when static objects
// are destroyed.
//
//   laya_model_exit_test waits    the wait covers a load that is under way; a static object made
//                                 after the load began (as ONNX Runtime makes its own during a
//                                 load) is destroyed only after it; no new load starts afterwards
//   laya_model_exit_test hang     a load that never ends: the wait gives up after its limit and
//                                 says so; the process ends with _exit
//   laya_model_exit_test change   the model folder changes while the first loads: the wait is for
//                                 the loader that runs now, not for one that already ended
// Skipped (77) without the model.

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

#include <cerrno>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <string>
#include <thread>

#include <cxxime/config.h>
#include <cxxime/laya_rerank.h>

#include "laya_model_util.h"

using namespace laya_model_test;
using Clock = std::chrono::steady_clock;

namespace {

constexpr int kHoldMs = 400;  // how long a load is held while the test waits for it

double ms_since(Clock::time_point begin) {
    return std::chrono::duration<double, std::milli>(Clock::now() - begin).count();
}

// A model folder like `model` (links to its files) whose rl_agent_config.json is a FIFO.
struct GatedModel {
    std::string dir;
    std::string gate;

    explicit GatedModel(const std::string& model) : dir(make_temp_dir("laya-exit-model")) {
        for (const char* file : {"laya.feather.onnx", "tokenizer.json", "unified_vocab.json", "next_rows.json"}) {
            CHECK(::symlink((model + "/" + file).c_str(), (dir + "/" + file).c_str()) == 0);
        }
        gate = dir + "/rl_agent_config.json";
        CHECK(::mkfifo(gate.c_str(), 0600) == 0);
    }

    cxxime::Config config() const {
        cxxime::Config config;
        config.laya.rank = true;
        config.laya.compose = true;
        config.laya.model_dir = dir;
        config.laya.ngram = "";
        return config;
    }

    // The writing end of the gate, once a loader reads it (open() of it fails with ENXIO while
    // nothing does): the loader is then inside the load and stays there until `release`. -1 when
    // no loader came within `milliseconds`.
    int arrive(int milliseconds) const {
        int fd = -1;
        wait_until(
            [&] {
                fd = ::open(gate.c_str(), O_WRONLY | O_NONBLOCK);
                return fd >= 0;
            },
            milliseconds);
        // The loader's open() was woken by this one. A writing end closed before the loader's thread
        // has run on can lose the end of file on macOS: the loader then waits in read() for good
        // (seen under load). So it is held a moment, whatever the caller does with it.
        if (fd >= 0) std::this_thread::sleep_for(std::chrono::milliseconds(300));
        return fd;
    }
};

// Lets the loader at the gate go on.
void release(int fd) {
    CHECK(::write(fd, "{}", 2) == 2);
    ::close(fd);
}

// Releases `fd` after kHoldMs, on a thread of its own.
std::thread release_later(int fd) {
    return std::thread([fd] {
        std::this_thread::sleep_for(std::chrono::milliseconds(kHoldMs));
        release(fd);
    });
}

bool loaded() { return cxxime::LayaRerank::instance().stats().model_ready; }
bool failed() { return cxxime::LayaRerank::instance().stats().model_failed; }

// A static object made while a load is under way: what ONNX Runtime does when it makes a session.
// exit() destroys it before anything registered ahead of the load runs, so the load must have
// ended before exit() was called at all.
struct DuringTheLoad {
    ~DuringTheLoad() {
        if (loaded()) {
            std::printf("static destruction: after the load\n");
            return;
        }
        std::printf("FAIL: static objects are destroyed while the model is still loading\n");
        std::fflush(stdout);
        _exit(1);
    }
};

// The wait while the loader at `fd` is held for kHoldMs: it returns only after the load.
void check_waits_for(int fd) {
    std::thread releaser = release_later(fd);
    const auto begin = Clock::now();
    CHECK(cxxime::finish_model_loads_for_exit(std::chrono::milliseconds(load_ms())));
    const double waited = ms_since(begin);
    const bool ready = loaded();
    releaser.join();
    CHECK(ready);
    CHECK(waited >= kHoldMs - 50);
    std::printf("waited %.0f ms\n", waited);
}

void test_waits(const std::string& model) {
    cxxime::LayaRerank& laya = cxxime::LayaRerank::instance();
    const GatedModel first(model);
    laya.preload(first.config());
    const int fd = first.arrive(load_ms());
    CHECK(fd >= 0 && !loaded() && !failed());
    if (fd < 0) return;
    static DuringTheLoad during;
    (void)during;
    check_waits_for(fd);

    // The process is ending: another model folder starts no loader (nothing reads its gate).
    const GatedModel second(model);
    laya.preload(second.config());
    const int late = second.arrive(700);
    CHECK(late < 0);
    if (late >= 0) ::close(late);  // let it end (the empty file fails the load)
    CHECK(cxxime::finish_model_loads_for_exit(std::chrono::milliseconds(load_ms())));
}

void test_hang(const std::string& model) {
    cxxime::LayaRerank& laya = cxxime::LayaRerank::instance();
    const GatedModel stuck(model);
    laya.preload(stuck.config());
    const int fd = stuck.arrive(load_ms());  // held open and never written: the load never ends
    CHECK(fd >= 0);
    auto begin = Clock::now();
    CHECK(!cxxime::finish_model_loads_for_exit(std::chrono::milliseconds(kHoldMs)));
    const double waited = ms_since(begin);
    std::printf("gave up after %.0f ms\n", waited);
    CHECK(waited >= kHoldMs - 50 && waited < kHoldMs + 20000);
    // Asked again: still not.
    begin = Clock::now();
    CHECK(!cxxime::finish_model_loads_for_exit(std::chrono::milliseconds(0)));
    CHECK(ms_since(begin) < 20000);
    CHECK(!loaded() && !failed());
}

void test_change(const std::string& model) {
    cxxime::LayaRerank& laya = cxxime::LayaRerank::instance();
    const GatedModel first(model);
    const GatedModel second(model);
    laya.preload(first.config());
    const int first_fd = first.arrive(load_ms());
    CHECK(first_fd >= 0);
    if (first_fd < 0) return;
    laya.preload(second.config());  // the first still loads: no second loader yet
    release(first_fd);
    // The first loader ends without its model (not wanted any more); a call after that starts the
    // second one, which is then at its gate while the wait runs. The first is done by then.
    int second_fd = -1;
    wait_until(
        [&] {
            laya.preload(second.config());
            second_fd = second.arrive(0);
            return second_fd >= 0;
        },
        load_ms());
    CHECK(second_fd >= 0);
    if (second_fd < 0) return;
    CHECK(!loaded());
    check_waits_for(second_fd);
}

}  // namespace

int main(int argc, char** argv) {
    const std::string name = argc == 2 ? argv[1] : "";
    const std::string model = model_dir();
    if (model.empty()) return kSkipped;
    isolate_home("laya-exit-home");  // the model's cache (laya.cache) goes under it
    if (name == "waits") {
        part("the wait covers the load", [&] { test_waits(model); });
        return finish("laya_model_exit_waits");
    }
    if (name == "change") {
        part("the folder changes while loading", [&] { test_change(model); });
        return finish("laya_model_exit_change");
    }
    if (name == "hang") {
        part("a load that never ends", [&] { test_hang(model); });
        // finish() would wait for the load: this ends as the product does then.
        const int failed_checks = failures().load();
        std::printf("laya_model_exit_hang: %s (%d failed checks)\n", failed_checks == 0 ? "PASS" : "FAIL",
                    failed_checks);
        std::fflush(stdout);
        remove_temp_dirs();
        _exit(failed_checks == 0 ? 0 : 1);
    }
    std::printf("usage: laya_model_exit_test waits|hang|change\n");
    return 2;
}
