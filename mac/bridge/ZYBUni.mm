// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// 高级模型 in the input method: the model server's side of ServerApp (queue_model) and what the
// settings program asks about it (kUniRequest, mac/bridge/README.md): the state, the speed test and
// ending the server that runs. The test runs here because this process has the model's program and
// its prompts; the work is on a thread of its own, and "status" tells how it went.
#import "ZYBInternal.h"

#include <algorithm>
#include <chrono>
#include <utility>

#include <json.hpp>

#include "uni_queue.h"

namespace zyb {

namespace uni = cxxime::uni;

ScoreModel queue_model() {
    ScoreModel model;
    model.ready = [] { return UniQueue::instance().ready(); };
    model.can = [](uni::Lora lora) {
        uni::InstalledModel installed;
        return uni::find_installed(&installed) ? installed.can(lora) : std::vector<std::string>();
    };
    model.score = [](const cxxime::Config& config, uni::Lora lora, uni::Prompt prompt,
                     std::vector<std::string> candidates, int timeout_ms,
                     std::function<void(uni::Scores)> done) {
        UniQueue::Options options;
        return uni_options(config, &options) &&
               UniQueue::instance().score(options, UniQueue::Priority::kTyping, lora, std::move(prompt),
                                          std::move(candidates), timeout_ms, std::move(done)) != 0;
    };
    model.read_ahead = [](const cxxime::Config& config, uni::Lora lora, const uni::Prompt& prompt,
                          int timeout_ms) {
        UniQueue::Options options;
        if (uni_options(config, &options)) {
            UniQueue::instance().read_ahead(options, lora, prompt, timeout_ms);
        }
    };
    return model;
}

namespace {

constexpr const char* kCpu = "cpu";
constexpr const char* kMetal = "metal";

int measure_model(const uni::InstalledModel& installed, const std::string& device, int threads,
                  const std::atomic<bool>& cancel) {
    uni::Model model;
    uni::Model::Options options;
    options.device = device;
    options.threads = threads;
    options.cancel = &cancel;
    std::string error;
    return model.start(installed, options, &error) && !cancel ? model.time_conversion(&cancel) : 0;
}

std::string refused(const char* error) {
    return nlohmann::json{{"ok", false}, {"error", error}}.dump();
}

}  // namespace

UniTrial::UniTrial(Measure measure) : measure_(measure ? std::move(measure) : Measure(measure_model)) {}

UniTrial::~UniTrial() { stop(); }

std::string UniTrial::handle(const std::string& request) {
    const nlohmann::json asked = nlohmann::json::parse(request, nullptr, false);
    if (!asked.is_object() || !asked.contains("op") || !asked["op"].is_string()) return refused("invalid");
    const std::string op = asked["op"].get<std::string>();
    if (op == "status") return status();
    if (op == "unload") {
        UniQueue::instance().unload();
        return status();
    }
    if (op == "cancel") {
        cancel_ = true;
        return status();
    }
    if (op != "test") return refused("invalid");

    const auto device = asked.find("device");
    const auto threads = asked.find("threads");
    if (device == asked.end() || !device->is_string() || (*device != kCpu && *device != kMetal) ||
        (threads != asked.end() && !threads->is_number_integer())) {
        return refused("invalid");
    }
    uni::InstalledModel installed;
    if (!uni::find_installed(&installed)) return refused("not_installed");
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (stopped_) return refused("stopped");
        if (state_ == State::kRunning) return refused("busy");
        if (thread_.joinable()) thread_.join();  // it has ended
        state_ = State::kRunning;
        device_ = device->get<std::string>();
        device_ms_ = cpu_ms_ = 0;
        cancel_ = false;
        const int count = threads == asked.end() ? 4 : std::clamp(threads->get<int>(), 1, 64);
        thread_ = std::thread([this, installed, where = device_, count] { run(installed, where, count); });
    }
    return status();
}

void UniTrial::run(const uni::InstalledModel& installed, const std::string& device, int threads) {
    // The one that runs for typing would share the processor and the memory with the test.
    UniQueue::instance().unload();
    // One that is being loaded ends when it has started and answered.
    for (int i = 0; i < 500 && UniQueue::instance().in_memory() && !cancel_; ++i) {
        std::this_thread::sleep_for(std::chrono::milliseconds(20));
    }
    int device_ms = 0, cpu_ms = 0;
    if (device != kCpu) device_ms = measure_(installed, device, threads, cancel_);
    // As on Windows: a card that does not work is said at once, the processor is not timed.
    if (!cancel_ && (device == kCpu || device_ms > 0)) cpu_ms = measure_(installed, kCpu, threads, cancel_);
    std::lock_guard<std::mutex> lock(mutex_);
    device_ms_ = device_ms;
    cpu_ms_ = cpu_ms;
    const bool works = device == kCpu ? cpu_ms > 0 : device_ms > 0;
    state_ = cancel_ ? State::kCancelled : works ? State::kDone : State::kFailed;
}

std::string UniTrial::status() {
    uni::InstalledModel installed;
    const bool present = uni::find_installed(&installed);
    static constexpr const char* kStates[] = {"none", "running", "done", "failed", "cancelled"};
    std::lock_guard<std::mutex> lock(mutex_);
    return nlohmann::json{{"ok", true},
                          {"installed", present},
                          {"version", present ? installed.version : 0},
                          {"loaded", UniQueue::instance().in_memory()},
                          {"test", kStates[static_cast<int>(state_)]},
                          {"device", device_},
                          {"device_ms", device_ms_},
                          {"cpu_ms", cpu_ms_}}
        .dump();
}

void UniTrial::stop() {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        stopped_ = true;
        cancel_ = true;
    }
    if (thread_.joinable()) thread_.join();
}

}  // namespace zyb
