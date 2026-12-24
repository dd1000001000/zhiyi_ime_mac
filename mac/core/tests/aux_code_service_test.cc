// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The aux-code tables of several schemes at once (server/src/aux_code_service.*, its macOS branch):
// which schemes the settings use, a table for each, one let go alone, and the thread that sleeps
// while there is nothing to read. No dictionaries: the tables are made of a few lines.
//
// Waits have a limit; the only times that must pass are the lower bounds of the service's own options.

#include <sys/stat.h>

#include <algorithm>
#include <chrono>
#include <fstream>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include <cxxime/aux_code.h>
#include <cxxime/config.h>

#include "aux_code_service.h"
#include "test_support.h"

namespace {

using namespace std::chrono_literals;
using Clock = std::chrono::steady_clock;
using cxxime::AuxCodeTable;
using cxxime::Language;
using Names = std::vector<std::string>;

bool wait_for(const std::function<bool()>& condition) {
    const auto deadline = Clock::now() + 20s;
    while (Clock::now() < deadline) {
        if (condition()) return true;
        std::this_thread::sleep_for(2ms);
    }
    return condition();
}

void write_file(const std::string& path, const std::string& text) {
    std::ofstream(path, std::ios::binary | std::ios::trunc) << text;
}

// What the service loaded and handed out, by scheme.
class Recorder {
public:
    AuxCodeService::Options options(const std::string& folder) {
        AuxCodeService::Options o;
        o.directory = folder + "/auxcode";
        o.fallback_directory = folder + "/none";
        o.pack_roots.builtin = o.directory;
        o.pack_roots.custom = folder + "/custom";
        o.min_reload_interval_ms = 20;
        o.poll_interval_ms = 20;
        o.loader = [this, roots = o.pack_roots](const std::string& scheme) {
            {
                std::lock_guard<std::mutex> lock(mutex_);
                ++loads_[scheme];
            }
            return AuxCodeTable::load_scheme(scheme, roots);
        };
        o.publish = [this](std::vector<std::shared_ptr<const AuxCodeTable>> tables) {
            std::lock_guard<std::mutex> lock(mutex_);
            tables_ = std::move(tables);
            ++publishes_;
        };
        return o;
    }
    Names shared() {
        std::lock_guard<std::mutex> lock(mutex_);
        Names names;
        for (const auto& table : tables_) names.push_back(table->scheme_ref());
        std::sort(names.begin(), names.end());
        return names;
    }
    std::uint64_t version(const std::string& scheme) {
        std::lock_guard<std::mutex> lock(mutex_);
        for (const auto& table : tables_) {
            if (table->scheme_ref() == scheme) return table->version();
        }
        return 0;
    }
    int loads(const std::string& scheme) {
        std::lock_guard<std::mutex> lock(mutex_);
        return loads_[scheme];
    }
    int publishes() {
        std::lock_guard<std::mutex> lock(mutex_);
        return publishes_;
    }

private:
    std::mutex mutex_;
    std::vector<std::shared_ptr<const AuxCodeTable>> tables_;
    std::map<std::string, int> loads_;
    int publishes_ = 0;
};

// One character with a code of its own in each built-in scheme.
std::string make_folder() {
    const std::string folder = test_support::make_temp_dir("zhiyi-aux-service");
    ::mkdir((folder + "/auxcode").c_str(), 0700);
    write_file(folder + "/auxcode/aux_chars.v1.tsv", "\xe4\xbd\xa0\tre\twqiy\tpsps\n");  // U+4F60
    return folder;
}

void test_schemes_of_the_ticked_methods() {
    cxxime::Config config;
    auto& m = config.input_methods;
    m.language_cycle = {Language::kHans, Language::kEnglish};
    m.hans.methods = {"full", "wubi", "shuangpin"};
    m.hant.methods = {"full"};
    for (auto* methods : {&m.hans_pinyin, &m.hant_pinyin}) {
        for (const char* name : {"full", "shuangpin"}) {
            (*methods)[name].aux_code = false;
            (*methods)[name].aux_code_show = false;
        }
    }
    CHECK(aux_schemes_in_use(config).empty());
    m.hans_pinyin["full"].aux_code_show = true;  // the hint alone needs the codes switched on
    CHECK(aux_schemes_in_use(config).empty());

    m.hans_pinyin["full"].aux_code = true;
    m.hans_pinyin["full"].aux_code_scheme = "components";
    m.hans_pinyin["shuangpin"].aux_code = true;
    m.hans_pinyin["shuangpin"].aux_code_scheme = "wubi";
    CHECK(aux_schemes_in_use(config) == (Names{"components", "wubi"}));
    m.hans_pinyin["shuangpin"].aux_code_scheme = "components";
    CHECK(aux_schemes_in_use(config) == Names{"components"});
    m.hans_pinyin["shuangpin"].aux_code_scheme = "wubi";

    // Traditional counts once it is ticked, a method only while it is.
    m.hant_pinyin["full"].aux_code = true;
    m.hant_pinyin["full"].aux_code_scheme = "strokes";
    CHECK(aux_schemes_in_use(config) == (Names{"components", "wubi"}));
    m.language_cycle.push_back(Language::kHant);
    CHECK(aux_schemes_in_use(config) == (Names{"components", "wubi", "strokes"}));
    m.hans.methods = {"full"};
    CHECK(aux_schemes_in_use(config) == (Names{"components", "strokes"}));
}

void test_each_scheme_has_its_table() {
    const std::string folder = make_folder();
    Recorder seen;
    AuxCodeService service(seen.options(folder));
    service.start({"components", "wubi"});
    CHECK(wait_for([&] { return seen.shared() == Names{"components", "wubi"}; }));
    CHECK(seen.publishes() == 2);  // each at once
    const std::uint64_t wubi = seen.version("wubi");

    // One is let go; the other is neither dropped nor read again.
    service.update_config({"wubi"});
    CHECK(wait_for([&] { return seen.shared() == Names{"wubi"}; }));
    CHECK(seen.version("wubi") == wubi && seen.loads("wubi") == 1);

    // An imported scheme that is not there fails alone.
    service.update_config({"wubi", "custom:gone", "strokes"});
    CHECK(wait_for([&] { return seen.shared() == Names{"custom:gone", "strokes", "wubi"}; }));
    CHECK(seen.version("wubi") == wubi);

    // Its own folder changes: only it is read again.
    ::mkdir((folder + "/custom").c_str(), 0700);
    ::mkdir((folder + "/custom/gone").c_str(), 0700);
    write_file(folder + "/custom/gone/chars.tsv", "x\n");
    CHECK(wait_for([&] { return seen.loads("custom:gone") >= 2; }));
    CHECK(seen.loads("wubi") == 1 && seen.loads("strokes") == 1);

    // A file all of them are read from changes: all are.
    write_file(folder + "/auxcode/aux_user.wubi.tsv", "\xe4\xbd\xa0\tzz\n");
    CHECK(wait_for([&] { return seen.loads("wubi") >= 2 && seen.loads("strokes") >= 2; }));
    CHECK(wait_for([&] { return seen.version("wubi") != wubi; }));

    service.update_config({});
    CHECK(wait_for([&] { return seen.shared().empty(); }));
    service.stop();
    test_support::remove_tree(folder);
}

void test_nothing_in_use_reads_nothing() {
    const std::string folder = make_folder();
    Recorder seen;
    AuxCodeService service(seen.options(folder));
    service.start({});
    std::this_thread::sleep_for(100ms);  // several polls, were there any
    CHECK(seen.publishes() == 0 && seen.loads("components") == 0);
    // It sleeps with no timeout then: a change of the settings wakes it, and so does stop.
    service.update_config({"components"});
    CHECK(wait_for([&] { return seen.shared() == Names{"components"}; }));
    service.update_config({});
    CHECK(wait_for([&] { return seen.shared().empty(); }));
    const int loads = seen.loads("components");
    write_file(folder + "/auxcode/aux_user.components.tsv", "\xe4\xbd\xa0\tzz\n");
    std::this_thread::sleep_for(100ms);
    CHECK(seen.loads("components") == loads);
    service.stop();
    CHECK(!service.running());
    // Started again it reads what is in use then.
    service.start({"strokes"});
    CHECK(wait_for([&] { return seen.shared() == Names{"strokes"}; }));
    service.stop();
    test_support::remove_tree(folder);
}

void test_loads_keep_their_distance() {
    const std::string folder = make_folder();
    Recorder seen;
    AuxCodeService::Options options = seen.options(folder);
    options.min_reload_interval_ms = 300;
    options.poll_interval_ms = 5000;  // the wait for the interval is shorter than the poll
    AuxCodeService service(options);
    const auto began = Clock::now();
    service.start({"components"});
    CHECK(wait_for([&] { return seen.shared() == Names{"components"}; }));
    service.update_config({"wubi"});
    CHECK(wait_for([&] { return seen.shared() == Names{"wubi"}; }));
    const auto took = Clock::now() - began;
    CHECK(took >= 300ms);
    CHECK(took < 4s);  // it did not wait for the poll
    service.stop();
    test_support::remove_tree(folder);
}

// With the service's own loader and publisher: what the engine asks for.
void test_the_engine_finds_each_table() {
    const std::string folder = make_folder();
    Recorder seen;
    AuxCodeService::Options options = seen.options(folder);
    options.loader = nullptr;
    options.publish = nullptr;
    AuxCodeService service(options);
    service.start({"components", "wubi"});
    const auto ready = [](const char* scheme) {
        const auto table = AuxCodeTable::shared(scheme);
        return table && table->ready_for(scheme);
    };
    CHECK(wait_for([&] { return ready("components") && ready("wubi"); }));
    const auto components = AuxCodeTable::shared("components");
    const auto wubi = AuxCodeTable::shared("wubi");
    if (components && wubi) {
        CHECK(components->has_code_starting_with("re", cxxime::AuxScheme::kComponents));
        CHECK(wubi->has_code_starting_with("wq", cxxime::AuxScheme::kWubi));
    }
    CHECK(!AuxCodeTable::shared("strokes"));
    service.update_config({"components"});
    CHECK(wait_for([&] { return !AuxCodeTable::shared("wubi"); }));
    CHECK(AuxCodeTable::shared("components") == components);
    service.stop();
    AuxCodeTable::set_shared(nullptr);
    test_support::remove_tree(folder);
}

}  // namespace

int main() {
    test_schemes_of_the_ticked_methods();
    test_each_scheme_has_its_table();
    test_nothing_in_use_reads_nothing();
    test_loads_keep_their_distance();
    test_the_engine_finds_each_table();
    if (test_support::failures().load() != 0) return 1;
    std::printf("aux_code_service_test: ok\n");
    return 0;
}
