// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the tests of this folder share: a folder in the layout of uni_files.h with the fake llama-server (its path has
// spaces and Chinese in it), and what that program wrote down.
#ifndef ZHIYI_MAC_UNI_TEST_SUPPORT_H_
#define ZHIYI_MAC_UNI_TEST_SUPPORT_H_

#include <string>
#include <vector>

#include <cxxime/uni_model.h>

#include "translation/translation_test_support.h"  // CHECK, wait_until, elapsed_ms, process_gone, no_children, write
#include "watchdog.h"

namespace uni_test {

using namespace translation_test;

struct Folder {
    std::string root;     // <temporary>/知意 test N/uni/
    std::string version;  // <root>v1/
    std::string base;     // <version>base-Q8_0.gguf
    std::string server;

    explicit Folder(const std::string& temporary, const std::vector<std::string>& loras = {}) {
        static int count = 0;
        const std::string place = temporary + "/知意 test " + std::to_string(++count) + "/";
        root = place + "uni/";
        version = root + "v1/";
        base = version + "base-Q8_0.gguf";
        server = place + "Helpers/llama-server";
        fs::create_directories(version);
        fs::create_directories(place + "Helpers");
        fs::copy_file(ZHIYI_FAKE_LLAMA_SERVER, server);
        write(base, "x");
        json state = {{"version", 1}, {"dir", "v1"}, {"base", {{"version", "1"}, {"file", "base-Q8_0.gguf"}}}, {"loras", json::array()}};
        for (const std::string& id : loras) {
            state["loras"].push_back(lora(id));
            write(version + "lora-" + id + ".gguf", "x");
        }
        save(state);
    }
    static json lora(const std::string& id) { return {{"id", id}, {"base", "1"}, {"file", "lora-" + id + ".gguf"}}; }
    void save(const json& state) const { write(root + "uni.json", state.dump()); }
    json state() const {
        std::ifstream file(root + "uni.json");
        return json::parse(file, nullptr, false);
    }
    void behave(const std::string& lines) const { write(base + ".behaviour", lines); }
    void go() const { write(base + ".go", ""); }
    void use() const { cxxime::uni::set_places_for_testing(root, server); }

    std::vector<json> events(const std::string& kind) const {
        std::vector<json> out;
        std::ifstream file(base + ".log", std::ios::binary);
        for (std::string line; std::getline(file, line);) {
            const json event = json::parse(line, nullptr, false);
            if (event.is_object() && event.value("event", "") == kind) out.push_back(event);
        }
        return out;
    }
    int last_pid() const {
        const std::vector<json> starts = events("start");
        return starts.empty() ? 0 : starts.back()["pid"].get<int>();
    }
};

inline std::string temporary_root(const char* name) {
    const std::string temporary = fs::canonical(test_support::make_temp_dir(name)).string();
    setenv("ZHIYI_HOME", (temporary + "/home").c_str(), 1);  // nothing reads or writes the real user's folders
    return temporary;
}

struct Case {
    const char* name;
    void (*run)();
};

// All of `cases`, or the one named on the command line; the exit code.
template <std::size_t N>
int run_cases(const Case (&cases)[N], int argc, char** argv, const std::string& temporary) {
    for (const Case& one : cases) {
        if (argc > 1 && std::string(argv[1]) != one.name) continue;
        const int before = test_support::failures();
        const auto since = Clock::now();
        one.run();
        std::printf("%s %s (%lld ms)\n", test_support::failures() == before ? "ok    " : "FAILED", one.name, elapsed_ms(since));
        std::fflush(stdout);
    }
    CHECK(no_children());
    test_support::remove_tree(temporary);
    if (test_support::failures() > 0) {
        std::printf("%d check(s) failed\n", static_cast<int>(test_support::failures()));
        return 1;
    }
    return 0;
}

}  // namespace uni_test

#endif  // ZHIYI_MAC_UNI_TEST_SUPPORT_H_
