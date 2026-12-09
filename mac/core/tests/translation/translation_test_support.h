// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// An installed translator under a temporary folder whose path has spaces and Chinese in it, with
// the fake llama-server as its program, and what that program wrote down.
#ifndef ZHIYI_MAC_TRANSLATION_TEST_SUPPORT_H_
#define ZHIYI_MAC_TRANSLATION_TEST_SUPPORT_H_

#include <signal.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#include <cerrno>
#include <chrono>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <functional>
#include <string>
#include <thread>
#include <vector>

#include <json.hpp>

#include "test_support.h"

namespace translation_test {

namespace fs = std::filesystem;
using Clock = std::chrono::steady_clock;
using nlohmann::json;

inline long long elapsed_ms(Clock::time_point since) {
    return std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now() - since).count();
}

inline bool wait_until(const std::function<bool()>& condition, int milliseconds) {
    const auto deadline = Clock::now() + std::chrono::milliseconds(milliseconds);
    while (Clock::now() < deadline) {
        if (condition()) return true;
        std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
    return condition();
}

inline void write(const std::string& path, const std::string& bytes) {
    std::ofstream file(path, std::ios::binary | std::ios::trunc);
    file << bytes;
}

// Gone: neither running nor waiting to be reaped.
inline bool process_gone(int pid) { return pid > 0 && kill(pid, 0) != 0 && errno == ESRCH; }

// No child of this process is left, running or not reaped. (A moment is allowed: after a
// posix_spawn that failed, macOS removes its short-lived child by itself a little later.)
inline bool no_children() {
    int status = 0;
    pid_t result = 0;
    for (int i = 0; i < 100; ++i) {
        result = waitpid(-1, &status, WNOHANG);
        if (result == -1 && errno == ECHILD) return true;
        if (result != 0) break;  // one was waiting to be reaped
        usleep(5000);
    }
    std::printf("a child is left: waitpid gave %d, status 0x%x\n", static_cast<int>(result), status);
    return false;
}

struct Installation {
    std::string dir;    // <root>/translator/ (ends in '/')
    std::string model;  // <dir>v<N>/<name>
    std::string version_dir;

    // `root` ends in '/'.
    explicit Installation(const std::string& root, int version = 8, const std::string& prompt = "zhiyi-mt-1") {
        dir = root + "translator/";
        install(version, prompt);
    }
    void install(int version, const std::string& prompt = "zhiyi-mt-1") {
        const std::string name = "v" + std::to_string(version);
        version_dir = dir + name + "/";
        fs::create_directories(version_dir);
        model = version_dir + "知意 model " + std::to_string(version) + ".gguf";
        write(model, "x");
        json state = {{"version", version}, {"dir", name}, {"model", "知意 model " + std::to_string(version) + ".gguf"}};
        if (!prompt.empty()) state["prompt"] = prompt;
        write(dir + "translator.json", state.dump());
    }
    void behave(const std::string& lines) const { write(model + ".behaviour", lines); }
    std::vector<json> events(const std::string& kind) const {
        std::vector<json> out;
        std::ifstream file(model + ".log", std::ios::binary);
        std::string line;
        while (std::getline(file, line)) {
            const json event = json::parse(line, nullptr, false);
            if (event.is_object() && event.value("event", "") == kind) out.push_back(event);
        }
        return out;
    }
    std::size_t starts() const { return events("start").size(); }
    int last_pid() const {
        const std::vector<json> started = events("start");
        return started.empty() ? 0 : started.back()["pid"].get<int>();
    }
    // The prompts of the /completion requests, in order of arrival.
    std::vector<json> requests() const {
        std::vector<json> out;
        for (const json& event : events("request")) {
            json body = json::parse(event["body"].get<std::string>(), nullptr, false);
            body["_path"] = event["path"];
            out.push_back(std::move(body));
        }
        return out;
    }
    void forget_log() const { fs::remove(model + ".log"); }
};

}  // namespace translation_test

#endif  // ZHIYI_MAC_TRANSLATION_TEST_SUPPORT_H_
