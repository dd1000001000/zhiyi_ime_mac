// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The user's notes (server/src/memory_store.h) on macOS: the file, what happens when it is damaged or cannot be read or
// written, the requests of the settings program, backups, and finding a note by what is typed.

#include <sys/stat.h>
#include <unistd.h>

#include <atomic>
#include <filesystem>
#include <fstream>
#include <memory>
#include <string>
#include <thread>
#include <vector>

#include <json.hpp>

#include <cxxime/control_protocol.h>
#include <cxxime/dict.h>
#include <cxxime/memory_control.h>

#include "memory_store.h"
#include "support.h"
#include "world_support.h"

namespace {

namespace fs = std::filesystem;
using nlohmann::json;
using Kind = cxxime::MemoryEdit::Kind;
using Texts = std::vector<std::string>;

struct Notes {
    const fs::path folder;
    const fs::path file = folder / "notes.json";
    cxxime::Config config;
    std::unique_ptr<MemoryStore> store;

    Notes() : folder(world_support::root() + "/记忆 " + std::to_string(++world_support::world_count())) {
        fs::create_directories(folder);
        config.uni.enable = config.uni.memory.enable = true;
        config.uni.device = "cpu";
        config.uni.memory.model_access = "edit";
        restart();
    }
    void restart() {
        store = std::make_unique<MemoryStore>();
        store->configure(config);
        store->load(file.string());
    }
    json ask(const json& request) {
        std::string answer;
        CHECK(store->handle_request(request.dump(), &answer));
        CHECK(answer.size() <= cxxime::CONTROL_MAX_PAYLOAD);
        return json::parse(answer, nullptr, false);
    }
    std::string error(const json& request) {
        const json answer = ask(request);
        return answer.value("ok", false) ? "" : answer.value("error", "?");
    }
    std::string add(const std::string& text, bool global = false) {
        return error({{"operation", "add"}, {"text", text}, {"global", global}});
    }
    Texts texts() const {
        Texts out;
        for (const MemoryNote& note : store->notes()) out.push_back((note.global ? "*" : "") + note.text);
        return out;
    }
    void write(const std::string& text) const { std::ofstream(file, std::ios::binary | std::ios::trunc) << text; }
    std::string broken() { return ask({{"operation", "list"}, {"from", 0}}).value("broken", "?"); }
};

void test_kept() {
    Notes notes;
    CHECK(!fs::exists(notes.file) && notes.store->notes().empty());  // nothing is written before there is a note
    CHECK(notes.add("我住在杭州😀").empty() && notes.add("我叫小林", true).empty());
    CHECK((notes.texts() == Texts{"*我叫小林", "我住在杭州😀"}));
    const std::uint32_t id = notes.store->notes()[1].id;
    CHECK(notes.error({{"operation", "edit"}, {"id", id}, {"old", "我住在杭州😀"}, {"text", "我住在南京"}}).empty());
    // The page showed an older text; a note that is gone.
    CHECK(notes.error({{"operation", "edit"}, {"id", id}, {"old", "我住在杭州😀"}, {"text", "x"}}) == "changed");
    CHECK(notes.error({{"operation", "delete"}, {"id", 999}, {"old", "x"}}) == "changed");
    struct stat info = {};
    CHECK(::stat(notes.file.c_str(), &info) == 0 && (info.st_mode & 0077) == 0);  // for the user alone
    notes.restart();
    CHECK((notes.texts() == Texts{"*我叫小林", "我住在南京"}));
    CHECK(notes.error({{"operation", "clear"}}).empty() && notes.store->notes().empty());
    // A number is never used again.
    CHECK(notes.add("新的").empty() && notes.store->notes()[0].id > id);
    std::string answer;
    notes.store->handle_request("not json", &answer);
    CHECK(!json::parse(answer, nullptr, false).value("ok", true));
}

void test_limits() {
    Notes notes;
    notes.config.uni.memory.max_notes = 2;
    notes.config.uni.memory.note_chars = 4;
    notes.store->configure(notes.config);
    CHECK(notes.add("一二三😀").empty());  // characters, not UTF-16 units
    CHECK(notes.add("一二三四五") == "too_long");
    CHECK(notes.add("二").empty());
    CHECK(notes.add("三") == "full");
}

void test_edited_by_hand() {
    Notes notes;
    notes.write(R"({"notes":[{"id":4,"text":"一","changed":9},{"id":4,"text":"二","changed":8},{"text":"三","changed":7},)"
                R"({"id":5},{"id":6,"text":7},"x",{"id":9,"text":""}],)"
                R"("changes":[{"id":30,"time":1,"kind":"add","old":"","new":"一"},{"time":1}]})");
    notes.restart();
    CHECK((notes.texts() == Texts{"一", "二", "三"}));
    const auto list = notes.store->notes();
    if (list.size() == 3) {
        CHECK(list[0].id == 4 && list[1].id > 30 && list[2].id > 30 && list[1].id != list[2].id);
    }
    CHECK(notes.broken().empty());
    CHECK(notes.add("四").empty());
    notes.restart();
    CHECK(notes.store->notes().size() == 4);
}

void test_damaged() {
    Notes notes;
    for (const char* name : {"notes.broken.json", "notes.broken.2.json", "notes.broken.2.json"}) {
        const std::string damage = std::string("{\"notes\": [ ") + name;
        notes.write(damage);
        notes.restart();
        const fs::path kept = notes.folder / name;
        CHECK(!fs::exists(notes.file) && world_support::read_file(kept.string()) == damage);
        CHECK(notes.broken() == kept.string());  // the settings page says where it is
        CHECK(notes.add("新的一条").empty() && notes.broken().empty());
        fs::remove(notes.file);
    }
}

void test_not_readable() {
    if (::geteuid() == 0) return;  // root reads everything
    Notes notes;
    notes.add("我住在杭州");
    const std::string before = world_support::read_file(notes.file.string());
    ::chmod(notes.file.c_str(), 0);
    notes.restart();
    CHECK(notes.add("我喜欢茶") == "unreadable" && notes.error({{"operation", "clear"}}) == "unreadable");
    std::string backup = "x";
    CHECK(!notes.store->backup(&backup) && backup.empty());
    bool changed = true;
    CHECK(notes.store->merge(R"({"notes":[{"text":"我喜欢茶"}]})", &changed) != nullptr && !changed);
    ::chmod(notes.file.c_str(), 0600);
    CHECK(world_support::read_file(notes.file.string()) == before);  // not written over
    CHECK(notes.add("我喜欢茶").empty() && notes.store->notes().size() == 2);
}

void test_not_written() {
    if (::geteuid() == 0) return;
    Notes notes;
    notes.add("我住在杭州");
    const std::uint64_t revision = notes.store->revision();
    ::chmod(notes.folder.c_str(), 0500);
    CHECK(notes.add("我喜欢茶") == "not_written");
    ::chmod(notes.folder.c_str(), 0700);
    CHECK((notes.texts() == Texts{"我住在杭州"}) && notes.store->revision() == revision);
}

void test_automatic() {
    Notes notes;
    notes.add("我叫小林", true);
    notes.add("我住在杭州");
    const std::vector<MemoryNote> shown = notes.store->notes();
    notes.store->apply({{Kind::kAdd, 0, "我养了一只猫"}, {Kind::kChange, 1, "我住在南京"}, {Kind::kDelete, 0, ""}}, shown);
    CHECK(notes.store->notes().size() == 3);  // the global one is the user's
    CHECK(notes.ask({{"operation", "changes"}, {"from", 0}})["changes"].size() == 2);
    // The user changed it meanwhile: his text stays.
    notes.store->apply({{Kind::kChange, 1, "我住在北京"}}, shown);
    CHECK(notes.ask({{"operation", "changes"}, {"from", 0}})["changes"].size() == 2);
    notes.config.uni.memory.model_access = "read";
    notes.store->configure(notes.config);
    notes.store->apply({{Kind::kAdd, 0, "我喜欢茶"}}, {});
    CHECK(notes.store->notes().size() == 3);
}

void test_backup() {
    Notes notes;
    std::string backup = "x";
    CHECK(notes.store->backup(&backup) && backup.empty());
    notes.add("我叫小林", true);
    notes.add("我住在杭州");
    CHECK(notes.store->backup(&backup) && !json::parse(backup).contains("changes"));
    bool changed = true;
    CHECK(notes.store->merge(backup, &changed) == nullptr && !changed);
    Notes other;
    other.add("我住在杭州");
    CHECK(other.store->merge(backup, &changed) == nullptr && changed);
    CHECK(other.store->notes().size() == 2);
    CHECK(other.store->merge("[]", &changed) != nullptr && !changed);
}

// Another user folder in the same process: nothing of the first one is left.
void test_another_folder() {
    Notes notes;
    notes.add("我住在杭州");
    notes.store->stop();
    notes.store->begin_new_run();
    CHECK(notes.store->notes().empty());
    const fs::path other = notes.folder / "other.json";
    notes.store->load(other.string());
    CHECK(notes.add("我喜欢茶").empty() && fs::exists(other));
    CHECK(json::parse(world_support::read_file(notes.file.string()))["notes"][0]["text"] == "我住在杭州");
}

void test_finding() {
    const auto dict = std::make_shared<cxxime::Dict>(cxxime::UserDictKind::PINYIN);
    CHECK(dict->open_dict(cxxime::data_path("pinyin.dict.bin")));
    Notes notes;
    notes.add("我叫小林", true);
    notes.add("项目组的测试同事叫周梓萱。");
    notes.add("我养了一只橘猫😀");
    cxxime::MemoryQuery query;
    query.dict = dict.get();
    query.units = cxxime::typed_units("zhou zi xuan");
    query.wait = false;
    CHECK(notes.store->find(query).recalled.empty());  // the thread of a key does not read the notes
    notes.store->prepare(dict, query.scheme);
    notes.store->wait_prepared_for_testing();
    const cxxime::FoundMemories found = notes.store->find(query);
    CHECK((found.pinned == Texts{"我叫小林"}) && (found.recalled == Texts{"项目组的测试同事叫周梓萱。"}));
    query.wait = true;
    std::atomic<bool> done{false};
    std::thread finder([&] {
        while (!done) CHECK(notes.store->find(query).recalled.size() == 1);
    });
    for (int i = 0; i < 20; ++i) CHECK(notes.add("第" + std::to_string(i) + "条").empty());
    done = true;
    finder.join();
    notes.config.uni.memory.enable = false;
    notes.store->configure(notes.config);
    CHECK(notes.store->find(query).pinned.empty());
    notes.store->stop();
}

}  // namespace

int main(int argc, char** argv) {
    if (const int skipped = world_support::init_world_tests("zhiyi-memory-store-test")) return skipped;
    test_support::start_watchdog(200, "memory_store_test");
    const uni_functions::Case cases[] = {
        {"kept", test_kept},
        {"limits", test_limits},
        {"edited_by_hand", test_edited_by_hand},
        {"damaged", test_damaged},
        {"not_readable", test_not_readable},
        {"not_written", test_not_written},
        {"automatic", test_automatic},
        {"backup", test_backup},
        {"another_folder", test_another_folder},
        {"finding", test_finding},
    };
    const int result = uni_functions::run_cases(cases, argc, argv);
    test_support::remove_tree(world_support::root());
    return result;
}
