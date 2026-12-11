// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the model plugin tests share: checks, temporary folders, plugin packages and the consent a
// user would give. Everything is made below TMPDIR and removed again.
#ifndef ZHIYI_PLUGIN_TEST_SUPPORT_H_
#define ZHIYI_PLUGIN_TEST_SUPPORT_H_

#include <limits.h>
#include <unistd.h>

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <functional>
#include <sstream>
#include <string>
#include <thread>

#include <json.hpp>

#include "plugin_manifest.h"

#define CHECK(condition)                                                                      \
    do {                                                                                      \
        if (!(condition)) {                                                                   \
            std::fprintf(stderr, "%s:%d: CHECK failed: %s\n", __FILE__, __LINE__, #condition); \
            std::fflush(nullptr);                                                             \
            std::_Exit(1);                                                                    \
        }                                                                                     \
    } while (0)

namespace plugin_test {

namespace fs = std::filesystem;
using Json = nlohmann::json;

struct TempDir {
    std::string path;  // resolved, no trailing '/'
    TempDir() {
        const char* base = std::getenv("TMPDIR");
        std::string pattern = std::string(base && *base ? base : "/tmp") + "/zhiyi-plugin-test.XXXXXX";
        CHECK(mkdtemp(pattern.data()) != nullptr);
        char resolved[PATH_MAX];
        CHECK(realpath(pattern.c_str(), resolved) != nullptr);
        path = resolved;
    }
    ~TempDir() {
        std::error_code ignored;
        fs::remove_all(path, ignored);
    }
};

inline void write(const std::string& path, const std::string& bytes) {
    fs::create_directories(fs::path(path).parent_path());
    std::ofstream file(path, std::ios::binary | std::ios::trunc);
    file.write(bytes.data(), static_cast<std::streamsize>(bytes.size()));
    CHECK(file.good());
}

inline std::string read(const std::string& path) {
    std::ifstream file(path, std::ios::binary);
    std::ostringstream out;
    out << file.rdbuf();
    return out.str();
}

inline bool wait_until(const std::function<bool()>& done, int milliseconds = 10000) {
    const auto due = std::chrono::steady_clock::now() + std::chrono::milliseconds(milliseconds);
    while (!done()) {
        if (std::chrono::steady_clock::now() >= due) return false;
        std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
    return true;
}

// A data folder as the host sees it: plugins/, local/ (consent, status, plugin-data/).
struct World {
    TempDir temp;
    std::string plugins = temp.path + "/plugins";
    std::string local = temp.path + "/local";
    std::string consent = local + "/plugin_consent.json";
    std::string status = local + "/plugin_status.json";
    std::string data = local + "/plugin-data";
    World() {
        fs::create_directories(plugins);
        fs::create_directories(local);
    }

    void add(const std::string& id, const Json& manifest) { write(plugins + "/" + id + "/plugin.json", manifest.dump()); }

    // What the user's confirmation does: the program is found, the folder read, the consent saved,
    // and for a voice plugin the second confirmation too.
    void confirm(const std::string& id) {
        namespace plugin = cxxime::plugin;
        plugin::Manifest manifest;
        std::string error, program;
        if (!plugin::load_manifest(plugins, id, &manifest, &error) ||
            !plugin::resolve_command(manifest, "", &program, &error)) {
            std::fprintf(stderr, "confirm %s: %s\n", id.c_str(), error.c_str());
            std::_Exit(1);
        }
        CHECK(plugin::grant_consent(consent, manifest, program));
        if (manifest.voice) {
            CHECK(plugin::grant_voice_ack(consent, id, plugin::read_consents(consent)[id].hash));
        }
    }
};

}  // namespace plugin_test

#endif  // ZHIYI_PLUGIN_TEST_SUPPORT_H_
