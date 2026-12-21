// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the tests that need a running SessionManager over the real dictionaries share: a World (a
// user data folder of its own, the settings, the session manager and, on request, the settings
// writer wired as the shell wires it) and a Typist (one client's keys). The same shapes as in
// session_test.cc, kept here so that the new tests do not edit that file.
//
// Needs the dictionary bundle (platform/README.md, "Runtime data"): ctest makes one under the
// build directory; ZHIYI_TEST_DATA_DIR points at another. Everything a test writes goes to a new
// directory under TMPDIR, which ZHIYI_HOME points at before anything runs (init_world_tests).
#ifndef ZHIYI_MAC_CORE_TESTS_WORLD_SUPPORT_H_
#define ZHIYI_MAC_CORE_TESTS_WORLD_SUPPORT_H_

#include <sys/stat.h>

#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <functional>
#include <memory>
#include <sstream>
#include <string>
#include <thread>

#include <zhiyi/vk_codes.h>

#include <cxxime/config.h>
#include <cxxime/data_path.h>
#include <cxxime/engine.h>
#include <cxxime/ipc_protocol.h>

#include "config_store.h"
#include "config_write_coordinator.h"
#include "process_key_dispatch.h"
#include "session_manager.h"
#include "test_support.h"

namespace world_support {

using Clock = std::chrono::steady_clock;

// What the shell of the input method asks for.
constexpr std::uint64_t kMacCapabilities = cxxime::kClientCapabilitySegmentedSelection |
                                           cxxime::kClientCapabilitySegmentedPreeditPresentation;

inline std::string& root() {
    static std::string value;  // ZHIYI_HOME
    return value;
}

inline int& world_count() {
    static int value = 0;
    return value;
}

// Returns 77 (skipped) when there is no bundle. Call first in main().
inline int init_world_tests(const char* temp_name) {
    const char* data = std::getenv("ZHIYI_TEST_DATA_DIR");
    if (!data || !*data) {
        std::printf("ZHIYI_TEST_DATA_DIR is not set (see platform/README.md); skipped\n");
        return 77;
    }
    root() = test_support::make_temp_dir(temp_name);
    setenv("ZHIYI_HOME", root().c_str(), 1);
    for (const char* name : {"ZHIYI_USER_DATA_DIR", "ZHIYI_LOCAL_DATA_DIR", "ZHIYI_LOG_DIR",
                             "ZHIYI_RESOURCE_DIR", "ZHIYI_TEMP_DIR"}) {
        unsetenv(name);
    }
    cxxime::set_data_dir(data);
    return 0;
}

inline bool wait_for(const std::function<bool()>& condition, int milliseconds) {
    const auto deadline = Clock::now() + std::chrono::milliseconds(milliseconds);
    while (Clock::now() < deadline) {
        if (condition()) return true;
        std::this_thread::sleep_for(std::chrono::milliseconds(2));
    }
    return condition();
}

inline bool file_exists(const std::string& path) {
    struct stat info;
    return ::lstat(path.c_str(), &info) == 0;
}

inline std::string read_file(const std::string& path) {
    std::ifstream file(path, std::ios::binary);
    std::stringstream contents;
    contents << file.rdbuf();
    return contents.str();
}

inline bool write_file(const std::string& path, const std::string& bytes) {
    std::ofstream file(path, std::ios::binary | std::ios::trunc);
    file.write(bytes.data(), static_cast<std::streamsize>(bytes.size()));
    return static_cast<bool>(file);
}

struct WorldOptions {
    // The model's switches (issue #95), the fake one in the tests that link it: true turns laya.rank and
    // laya.compose on (laya.next_words as default.json has it); false turns all three off, as the package
    // overlay of a build without the model does.
    bool laya = false;
    bool store = false;      // ConfigStore + ConfigWriteCoordinator, as ServerApp wires them
    std::function<void(cxxime::Config&)> tweak;  // before the first start
};

// A user data directory of its own and a SessionManager over the dictionaries.
class World {
public:
    explicit World(const WorldOptions& options = {})
        : options_(options), user_dir_(root() + "/user-" + std::to_string(++world_count())) {
        ::mkdir(user_dir_.c_str(), 0700);
        cxxime::set_user_data_dir(user_dir_);
        if (options_.store) {
            std::shared_ptr<const cxxime::Config> loaded;
            unsigned long error = 0;
            if (!store_.initialize(cxxime::data_path("default.json"),
                                   cxxime::user_data_path("default.json"),
                                   cxxime::data_path("themes.json"), &loaded, &error)) {
                std::printf("cannot start the settings store (%lu)\n", error);
                std::exit(1);
            }
            config_ = std::make_shared<cxxime::Config>(*loaded);
        } else {
            config_ = std::make_shared<cxxime::Config>();
            if (!config_->load(cxxime::data_path("default.json"))) {
                std::printf("cannot load %s\n", cxxime::data_path("default.json").c_str());
                std::exit(1);
            }
        }
        config_->laya.rank = options_.laya;
        config_->laya.compose = options_.laya;
        if (!options_.laya) config_->laya.next_words = false;
        if (options_.tweak) options_.tweak(*config_);
        start();
    }
    ~World() { shut_down(); }

    void start() {
        cxxime::set_user_data_dir(user_dir_);
        mgr_ = std::make_unique<SessionManager>();
        mgr_->set_query_deadline_ms(0);  // no deadline: the candidates do not depend on the speed
        if (!mgr_->initialize(cxxime::data_path("pinyin.dict.bin"), config_)) {
            std::printf("cannot start the session manager\n");
            std::exit(1);
        }
        if (options_.store) {
            SessionManager* mgr = mgr_.get();
            const bool started = writer_.start(
                &store_,
                [mgr](const std::shared_ptr<const cxxime::Config>& config) {
                    if (!mgr->apply_config(config)) mgr->cancel_prepared_config();
                },
                [mgr](const std::shared_ptr<const cxxime::Config>& config, unsigned long* code) {
                    return mgr->prepare_config(config, code);
                },
                [mgr]() { mgr->cancel_prepared_config(); });
            if (!started) {
                std::printf("cannot start the settings writer\n");
                std::exit(1);
            }
        }
    }

    // The exit of the input method, in the order of session_manager.h.
    void shut_down() {
        if (!mgr_) return;
        if (options_.store) writer_.stop();
        mgr_->stop_background_continuation();
        CHECK(mgr_->freeze_and_save_candidate_preferences());
        CHECK(mgr_->close_english_learning());
        CHECK(mgr_->save_input_state());
        mgr_.reset();
    }

    void restart() {
        shut_down();
        start();
    }

    SessionManager& mgr() { return *mgr_; }
    ConfigWriteCoordinator& writer() { return writer_; }
    const std::string& user_dir() const { return user_dir_; }
    std::shared_ptr<cxxime::Config> config() const { return config_; }

private:
    WorldOptions options_;
    std::string user_dir_;
    std::shared_ptr<cxxime::Config> config_;
    ConfigStore store_;
    ConfigWriteCoordinator writer_;
    std::unique_ptr<SessionManager> mgr_;
};

inline std::uint32_t vk_for(char ch) {
    if (ch >= 'a' && ch <= 'z') return static_cast<std::uint32_t>(ch - 'a' + 'A');
    if (ch >= '0' && ch <= '9') return static_cast<std::uint32_t>(ch);
    if (ch == ' ') return VK_SPACE;
    return 0;
}

// The shell's side of one client: what it remembers between keys.
class Typist {
public:
    Typist(SessionManager& mgr, std::uint64_t capabilities = kMacCapabilities, bool open = true)
        : mgr_(mgr), capabilities_(capabilities) {
        if (open) this->open();
    }

    void open() {
        const zhiyi::mac::SessionStart start = zhiyi::mac::start_session(mgr_, capabilities_);
        id_ = start.session_id;
        last_.status = start.status;
        last_.candidate_revision = start.candidate_revision;
        if (id_ != 0) last_ = zhiyi::mac::dispatch_focus_in(mgr_, id_);
    }

    std::uint32_t id() const { return id_; }
    const zhiyi::mac::KeyDispatchOutput& last() const { return last_; }
    const std::string& committed() const { return committed_; }

    zhiyi::mac::KeyDispatchOutput key(std::uint32_t vk, std::uint32_t modifiers = 0) {
        zhiyi::mac::KeyDispatchOutput down = send(vk, modifiers, false);
        send(vk, modifiers, true);
        return down;
    }

    void text(const std::string& keys) {
        for (const char ch : keys) key(vk_for(ch));
    }

    zhiyi::mac::KeyDispatchOutput send(std::uint32_t vk, std::uint32_t modifiers, bool key_up) {
        zhiyi::mac::KeyDispatchInput input;
        input.session_id = id_;
        input.event.keycode = vk;
        input.event.modifiers = modifiers;
        input.event.is_key_up = key_up;
        input.was_composing = last_.composing;
        const auto& items = last_.presentation.candidates.items;
        input.candidate_panel_visible = (last_.composing || last_.predicting) && !items.empty();
        input.shell_visible_count = static_cast<std::uint32_t>(items.size());
        const zhiyi::mac::KeyDispatchOutput out = zhiyi::mac::dispatch_process_key(mgr_, input);
        committed_ += out.commit_text;
        if (!key_up || !out.commit_text.empty() || out.composing != last_.composing ||
            out.preedit != last_.preedit) {
            last_ = out;
        }
        return out;
    }

    // The page the shell shows after a REFRESH_CANDIDATES.
    zhiyi::mac::KeyDispatchOutput refresh() {
        last_ = zhiyi::mac::dispatch_refresh_candidates(mgr_, id_);
        committed_ += last_.commit_text;
        return last_;
    }

    std::string first_candidate() const {
        const auto& items = last_.presentation.candidates.items;
        return items.empty() ? std::string() : items.front().text;
    }

    void end() {
        if (id_ != 0) zhiyi::mac::end_session(mgr_, id_);
        id_ = 0;
    }

private:
    SessionManager& mgr_;
    std::uint64_t capabilities_;
    std::uint32_t id_ = 0;
    zhiyi::mac::KeyDispatchOutput last_;
    std::string committed_;
};

}  // namespace world_support

#endif  // ZHIYI_MAC_CORE_TESTS_WORLD_SUPPORT_H_
