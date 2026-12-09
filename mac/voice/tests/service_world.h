// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the tests of the voice service share: a main thread of their own (a queue the test's
// thread runs), a made-up permission and secure input, made-up installed models, the made-up
// microphone and the settings.
#ifndef ZHIYI_MAC_VOICE_TESTS_SERVICE_WORLD_H_
#define ZHIYI_MAC_VOICE_TESTS_SERVICE_WORLD_H_

#include <sys/stat.h>

#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdlib>
#include <deque>
#include <fstream>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>

#include <cxxime/config.h>
#include <cxxime/ipc_protocol.h>
#include <cxxime/voice_files.h>

#include "fake_detector.h"
#include "fake_microphone.h"
#include "fake_overlay.h"
#include "test_support.h"
#include "zy_voice_hooks.h"

namespace voice_test {

using Clock = std::chrono::steady_clock;
using zhiyi::mac::VoiceEnvironment;
using zhiyi::mac::VoiceHooksMac;

// The test's thread is the input method's main thread.
class Environment final : public VoiceEnvironment {
public:
    Microphone permission = Microphone::kGranted;
    bool secure = false;
    int requests = 0;
    std::atomic<int> queued{0};

    Microphone microphone() override {
        CHECK(on_main_thread());
        return permission;
    }
    void request_microphone() override {
        CHECK(on_main_thread());
        ++requests;
    }
    bool secure_input() override {
        CHECK(on_main_thread());
        return secure;
    }
    bool on_main_thread() override { return std::this_thread::get_id() == main_; }
    void run_on_main(std::function<void()> task) override {
        std::function<void()> hook;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            tasks_.push_back(std::move(task));
            ++queued;
            if (!on_main_thread()) hook = hook_;
        }
        if (hook) hook();
    }
    // Called on another thread right after it queued something: a test can hold that thread there.
    void set_hook(std::function<void()> hook) {
        std::lock_guard<std::mutex> lock(mutex_);
        hook_ = std::move(hook);
    }
    // Queued and not run yet.
    std::size_t pending() {
        std::lock_guard<std::mutex> lock(mutex_);
        return tasks_.size();
    }
    // The main run loop, one turn.
    void pump() {
        for (;;) {
            std::function<void()> task;
            {
                std::lock_guard<std::mutex> lock(mutex_);
                if (tasks_.empty()) return;
                task = std::move(tasks_.front());
                tasks_.pop_front();
            }
            task();
        }
    }

private:
    const std::thread::id main_ = std::this_thread::get_id();
    std::mutex mutex_;
    std::deque<std::function<void()>> tasks_;
    std::function<void()> hook_;
};

// Waits for `condition`, running the main queue when `environment` is given.
inline bool wait_for(const std::function<bool()>& condition, Environment* environment = nullptr,
                     int milliseconds = 5000) {
    const auto deadline = Clock::now() + std::chrono::milliseconds(milliseconds);
    for (;;) {
        if (environment) environment->pump();
        if (condition()) return true;
        if (Clock::now() >= deadline) return false;
        std::this_thread::sleep_for(std::chrono::milliseconds(2));
    }
}

inline double ms_since(Clock::time_point start) {
    return std::chrono::duration<double, std::milli>(Clock::now() - start).count();
}

inline void write_file(const std::string& path, const std::string& bytes) {
    std::ofstream file(path, std::ios::binary | std::ios::trunc);
    file << bytes;
    CHECK(static_cast<bool>(file));
}

// Installed models of made-up files in `local_data` (ZHIYI_LOCAL_DATA_DIR).
inline void install_models(const std::string& local_data) {
    mkdir(local_data.c_str(), 0700);
    for (const bool qwen : {false, true}) {
        const std::string root = local_data + "/" + (qwen ? cxxime::voice::kQwenVoiceDir : cxxime::voice::kVoiceDir);
        mkdir(root.c_str(), 0700);
        mkdir((root + "/v1").c_str(), 0700);
        write_file(root + "/voice.json", "{\"version\": 1, \"dir\": \"v1\"}");
        for (const char* name : {cxxime::voice::kVoiceModelFile, cxxime::voice::kVoiceTokensFile,
                                 cxxime::voice::kVoiceVadFile, cxxime::voice::kQwenEncoderFile,
                                 cxxime::voice::kQwenDecoderFile, cxxime::voice::kQwenTokensFile,
                                 cxxime::voice::kQwenMelFile, cxxime::voice::kQwenConfigFile}) {
            write_file(root + "/v1/" + name, "x");
        }
    }
}

inline std::shared_ptr<cxxime::Config> voice_config() {
    auto config = std::make_shared<cxxime::Config>();
    config->voice_enable = true;
    config->voice_model = "sensevoice";
    config->voice_auto_stop_ms = 0;  // the tests that want a pause to end a recording set it
    config->ui_language = "en-US";
    return config;
}

}  // namespace voice_test

#endif  // ZHIYI_MAC_VOICE_TESTS_SERVICE_WORLD_H_
