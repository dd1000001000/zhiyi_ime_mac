// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Four fixes of Windows 1.9.3 on the Mac:
//
//   - zhuyin: a tone ends its syllable, so a learned word of a longer one (今 for ㄐㄧˋ) is no candidate;
//   - the temporary pinyin of a Traditional shape table lists Traditional characters with their codes in
//     that table, a Simplified table's stays Simplified, choosing one learns nothing, and no thread that
//     types opens a dictionary for it;
//   - default.json changed by hand while the input method runs: kept by every way of saving, in force with
//     the next save; what happens to a file that is missing, broken, too large or only laid out anew;
//   - 爱心 and 心形 offer the red heart, 愛心 in Traditional too.
//
// The bundle of ctest has no built-in Traditional table (their sources are downloaded), so a small made-up
// table stands for them. ZHIYI_TEST_HANT_TABLES_DIR names the data folder of an app built with them
// (Contents/Resources/data): Wubi, Cangjie 5 and 3, Quick and Array 30 are then typed as well.

#include <mach/mach.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <functional>
#include <map>
#include <memory>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include <json.hpp>

#include <cxxime/control_protocol.h>
#include <cxxime/data_path.h>
#include <cxxime/symbol_table.h>
#include <cxxime/translation_result.h>
#include <cxxime/user_backup_control.h>
#include <cxxime/zhuyin_input.h>

#include "user_backup_service.h"
#include "watchdog.h"
#include "world_support.h"

namespace {

using namespace world_support;
using nlohmann::json;
using Item = cxxime::CandidatePresentationItem;

const std::string kHeart = "\xE2\x9D\xA4\xEF\xB8\x8F";  // U+2764 U+FE0F

// The folder of the next World, with files in it before it starts.
std::string next_user_dir() {
    const std::string dir = root() + "/user-" + std::to_string(world_count() + 1);
    ::mkdir(dir.c_str(), 0700);
    return dir;
}

std::vector<Item> items_of(Typist& typist, int pages) {
    std::vector<Item> all;
    for (int page = 0; page < pages; ++page) {
        const auto& shown = typist.last().presentation.candidates;
        if (page > 0 && shown.page_index != page) break;  // the last page stays
        all.insert(all.end(), shown.items.begin(), shown.items.end());
        typist.key(VK_NEXT);
    }
    return all;
}

int place_of(const std::vector<Item>& items, const std::string& text) {
    for (std::size_t i = 0; i < items.size(); ++i) {
        if (items[i].text == text) return static_cast<int>(i);
    }
    return -1;
}

bool has(const std::vector<Item>& items, const std::string& text) { return place_of(items, text) >= 0; }

void show(const char* what, const std::vector<Item>& items) {
    std::printf("  %s:", what);
    for (std::size_t i = 0; i < items.size() && i < 12; ++i) {
        std::printf(" %s%s%s", items[i].text.c_str(), items[i].hint.empty() ? "" : "/", items[i].hint.c_str());
    }
    std::printf("\n");
}

// ---- 1. zhuyin ----

cxxime::CandidateEntry entry_of(const std::string& text, const std::string& syllables, std::size_t bytes) {
    cxxime::Candidate candidate;
    candidate.text = text;
    candidate.syllables = syllables;
    return cxxime::make_text_candidate_entry(std::move(candidate), bytes);
}

std::vector<std::string> left_by_tones(const std::vector<cxxime::CandidateEntry>& entries, const std::string& input,
                                       const std::vector<std::uint8_t>& tones, bool relax) {
    const auto table = cxxime::ZhuyinTones::load(cxxime::data_path("zhuyin-tones.bin"));
    CHECK(table != nullptr);
    if (!table) return {};
    cxxime::TranslationResult result;
    result.entries = entries;
    cxxime::filter_zhuyin_tones(result, input, tones, *table, relax, 0);
    std::vector<std::string> left;
    for (const auto& entry : result.entries) left.push_back(entry.candidate.text);
    return left;
}

void test_a_tone_ends_its_syllable() {
    using Texts = std::vector<std::string>;
    // 記 ji4, 幾 ji3 (ji1), 今 jin1, 進 jin4: the longer ones go whatever their tone and the setting.
    const std::vector<cxxime::CandidateEntry> one = {entry_of("今", "jin", 2), entry_of("進", "jin", 2),
                                                     entry_of("記", "ji", 2), entry_of("幾", "ji", 2)};
    CHECK((left_by_tones(one, "ji", {4}, true) == Texts{"記"}));
    CHECK((left_by_tones(one, "ji", {4}, false) == Texts{"記"}));
    // No character takes the fifth tone: with tone_relax the tone is ignored, the length is not.
    CHECK((left_by_tones(one, "ji", {5}, true) == Texts{"記", "幾"}));
    CHECK(left_by_tones(one, "ji", {5}, false).empty());
    // No tone typed: nothing goes.
    CHECK((left_by_tones(one, "ji", {0}, true) == Texts{"今", "進", "記", "幾"}));
    CHECK(left_by_tones(one, "ji", {}, true).size() == one.size());
    // The syllable typed whole keeps its words.
    CHECK((left_by_tones({entry_of("今", "jin", 3), entry_of("進", "jin", 3)}, "jin", {4}, true) == Texts{"進"}));

    // Several syllables, each by its own tone.
    const std::vector<cxxime::CandidateEntry> two = {entry_of("今天", "jin:tian", 5), entry_of("幾天", "ji:tian", 5),
                                                     entry_of("記憶", "ji:yi", 5)};
    const std::string typed = "ji'ti";
    // 今 is longer than ㄐㄧ, 記 has another tone; 天 is longer than ㄊㄧ, which has no tone typed.
    CHECK((left_by_tones(two, typed, {3, 0}, true) == Texts{"幾天"}));
    const Texts second = left_by_tones(two, typed, {0, 1}, true);  // the second syllable ends: tian is longer
    CHECK(std::find(second.begin(), second.end(), "今天") == second.end());
    CHECK(std::find(second.begin(), second.end(), "幾天") == second.end());
    // A candidate of the first syllable alone, and one without syllables (a phrase), are judged by what they have.
    CHECK((left_by_tones({entry_of("今", "jin", 2), entry_of("記", "ji", 2), entry_of("hello", "", 5)}, typed, {4, 0},
                         true) == Texts{"記", "hello"}));
}

json zhuyin_settings(bool relax) {
    return {{"languages",
             {{"cycle", {"zh_hant", "en"}},
              {"zh_hant", {{"methods", {"zhuyin"}}, {"input_style", "zhuyin"}, {"variant", "tw"}}}}},
            {"methods", {{"zh_hant", {{"zhuyin", {{"mode", "char"}, {"layout", "dachen"}}}}}}},
            {"zhuyin", {{"tone_relax", relax}}}};
}

void test_a_learned_character_gives_way_to_the_tone() {
    for (const bool relax : {true, false}) {
        WorldOptions options;
        options.store = true;
        write_file(next_user_dir() + "/default.json", zhuyin_settings(relax).dump());
        World world(options);
        world.mgr().wait_for_resource_warm_up();
        Typist typist(world.mgr());
        zhiyi::mac::dispatch_set_language(world.mgr(), typist.id(), cxxime::LanguageCommand::kTraditional);
        typist.refresh();
        CHECK(typist.last().ime_status.zhuyin() && typist.last().ime_status.chinese_mode());

        const auto typed = [&](const std::string& keys) {
            typist.text(keys);
            std::vector<Item> items = items_of(typist, 3);
            for (int i = 0; i < 4 && typist.last().composing; ++i) typist.key(VK_ESCAPE);
            CHECK(!typist.last().composing);
            return items;
        };
        for (int time = 0; time < 3; ++time) {  // 今, three times
            typist.text("rup ");
            const auto& items = typist.last().presentation.candidates.items;
            const int at = place_of(items, "今");
            CHECK(at >= 0);
            if (at < 0) return;
            const auto out = zhiyi::mac::dispatch_select_candidate(world.mgr(), typist.id(), at,
                                                                   typist.last().candidate_revision);
            CHECK(out.commit_text == "今");
            typist.refresh();
        }
        const std::vector<Item> fourth = typed("ru4");
        const std::vector<Item> third = typed("ru3");
        const std::vector<Item> first = typed("ru ");
        const std::vector<Item> whole = typed("rup ");
        show("ru4", fourth);
        show("ru3", third);
        show("ru_", first);
        show("rup_", whole);
        CHECK(!fourth.empty() && !has(fourth, "今") && has(fourth, "記"));
        CHECK(!third.empty() && !has(third, "今") && has(third, "幾"));
        CHECK(!first.empty() && !has(first, "今"));
        CHECK(!whole.empty() && whole.front().text == "今" && whole.front().learned);
        // Other letters: ㄕㄣˊ learned (神), ㄕㄜˊ typed.
        typist.text("gp6");
        const int god = place_of(typist.last().presentation.candidates.items, "神");
        CHECK(god >= 0);
        if (god >= 0) {
            zhiyi::mac::dispatch_select_candidate(world.mgr(), typist.id(), god, typist.last().candidate_revision);
            typist.refresh();
            const std::vector<Item> snake = typed("gk6");
            show("gk6", snake);
            CHECK(has(snake, "蛇") && !has(snake, "神"));
        }
        typist.end();
    }
}

// ---- 2. a table's temporary pinyin ----

// Traditional: 國 過 說 門 (and 国 说 to show that the table alone does not choose the script).
const char* const kHantTable = "gu\t國\nguo\t過\nsh\t說\nme\t門\nab\t明\nabc\t國\nxx\t国\nxy\t说\n";
const char* const kHansTable = "gu\t国\nguo\t过\nsh\t说\nme\t门\nab\t明\nxx\t國\n";

json tables_settings(const std::vector<std::string>& hant, const std::string& hant_now,
                     const std::vector<std::string>& hans, const std::string& hans_now) {
    json settings = {
        {"languages",
         {{"cycle", {"zh_hans", "en", "zh_hant"}},
          {"zh_hans", {{"methods", hans}}},
          {"zh_hant", {{"methods", hant}, {"input_style", hant_now}}}}},
        {"engine", {{"input_style", hans_now}}},
        {"methods", {{"zh_hans", json::object()}, {"zh_hant", json::object()}}}};
    for (const std::string& method : hant) settings["methods"]["zh_hant"][method] = {{"pinyin_lookup", true}};
    for (const std::string& method : hans) settings["methods"]["zh_hans"][method] = {{"pinyin_lookup", true}};
    return settings;
}

void add_table(json& settings, const std::string& dir, const std::string& id, const char* language, const char* rows) {
    ::mkdir((dir + "/tables").c_str(), 0700);
    ::mkdir((dir + "/tables/" + id).c_str(), 0700);
    CHECK(write_file(dir + "/tables/" + id + "/" + id + ".txt", rows));
    settings["shape_tables"].push_back(
        {{"id", id}, {"name", id}, {"lang", language}, {"file", "tables/" + id + "/" + id + ".txt"}});
}

// The learning and user files of a data folder: name to contents.
std::map<std::string, std::string> learned_files(World& world) {
    CHECK(world.mgr().save_candidate_preferences(true));
    std::map<std::string, std::string> files;
    for (const char* name : {"learning_pinyin.tsv", "learning_pinyin_hant.tsv", "user_pinyin.tsv",
                             "user_pinyin_hant.tsv", "learning_wubi.tsv", "learning_wubi_hant.tsv"}) {
        files[name] = read_file(world.user_dir() + "/" + name);
    }
    return files;
}

std::vector<Item> temporary_pinyin(Typist& typist, const std::string& pinyin) {
    typist.key(VK_OEM_3);
    CHECK(typist.last().composing);
    typist.text(pinyin);
    return items_of(typist, 4);
}

void leave(Typist& typist) {
    for (int i = 0; i < 4 && typist.last().composing; ++i) typist.key(VK_ESCAPE);
    CHECK(!typist.last().composing);
}

void test_temporary_pinyin_of_a_made_up_table() {
    const std::string dir = next_user_dir();
    json settings = tables_settings({"table:small", "full"}, "table:small", {"table:plain", "full"}, "table:plain");
    add_table(settings, dir, "small", "zh_hant", kHantTable);
    add_table(settings, dir, "plain", "zh_hans", kHansTable);
    write_file(dir + "/default.json", settings.dump());
    WorldOptions options;
    options.store = true;
    World world(options);
    world.mgr().wait_for_resource_warm_up();
    Typist typist(world.mgr());
    const auto to = [&](cxxime::LanguageCommand language) {
        zhiyi::mac::dispatch_set_language(world.mgr(), typist.id(), language);
        typist.refresh();
    };

    to(cxxime::LanguageCommand::kTraditional);
    CHECK(typist.last().ime_status.traditional() &&
          typist.last().ime_status.input_mode == cxxime::InputMode::WUBI);
    std::vector<Item> found = temporary_pinyin(typist, "guo");
    show("Traditional `guo", found);
    CHECK(has(found, "國") && has(found, "過") && !has(found, "国") && !has(found, "过"));
    if (has(found, "國")) CHECK(found[place_of(found, "國")].hint == "gu");  // its shortest code
    if (has(found, "過")) CHECK(found[place_of(found, "過")].hint == "guo");
    if (has(found, "果")) CHECK(found[place_of(found, "果")].hint == "—");  // not in the table
    leave(typist);
    found = temporary_pinyin(typist, "shuo");
    CHECK(has(found, "說") && !has(found, "说"));
    leave(typist);

    // Choosing one learns nothing in either pinyin dictionary, and it is what goes in.
    const auto before = learned_files(world);
    for (int time = 0; time < 3; ++time) {
        typist.key(VK_OEM_3);
        typist.text("guo");
        const int at = place_of(typist.last().presentation.candidates.items, "過");
        CHECK(at >= 0);
        if (at < 0) break;
        const auto out = zhiyi::mac::dispatch_select_candidate(world.mgr(), typist.id(), at,
                                                               typist.last().candidate_revision);
        CHECK(out.commit_text == "過");
        typist.refresh();
    }
    CHECK(learned_files(world) == before);
    // Nor does typing with the table's own codes reach a pinyin dictionary.
    typist.text("gu");
    CHECK(typist.first_candidate() == "國");
    typist.key(VK_SPACE);
    CHECK(learned_files(world) == before);

    // The Simplified table beside it: Simplified.
    to(cxxime::LanguageCommand::kSimplified);
    CHECK(!typist.last().ime_status.traditional());
    if (typist.last().ime_status.input_mode == cxxime::InputMode::WUBI) {
        found = temporary_pinyin(typist, "guo");
        show("Simplified `guo", found);
        CHECK(has(found, "国") && has(found, "过") && !has(found, "國") && !has(found, "過"));
        if (has(found, "国")) CHECK(found[place_of(found, "国")].hint == "gu");
        leave(typist);
    } else {
        CHECK(!"the Simplified table is not in use");
    }
    // And back: the runtimes of the two languages do not mix.
    to(cxxime::LanguageCommand::kTraditional);
    found = temporary_pinyin(typist, "guo");
    CHECK(has(found, "國") && !has(found, "国"));
    leave(typist);
    typist.end();
}

std::uint64_t footprint() {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    return task_info(mach_task_self(), TASK_VM_INFO, reinterpret_cast<task_info_t>(&info), &count) == KERN_SUCCESS
               ? info.phys_footprint
               : 0;
}

// Traditional ticked opens the Traditional dictionary with any method (switch_languages asks for it), on
// the warm-up's or the writer's thread: a table's temporary pinyin adds none, and typing opens nothing.
void test_nothing_is_opened_where_the_keys_are_typed() {
    const std::string dir = next_user_dir();
    json settings = tables_settings({"table:small"}, "table:small", {"full"}, "pinyin");
    add_table(settings, dir, "small", "zh_hant", kHantTable);
    json without = settings;
    without["languages"]["cycle"] = {"zh_hans", "en"};
    write_file(dir + "/default.json", without.dump());
    WorldOptions options;
    options.store = true;
    World world(options);
    world.mgr().wait_for_resource_warm_up();
    Typist typist(world.mgr());
    typist.text("ni");
    leave(typist);
    const std::uint64_t loads = SessionManager::resource_loads_on_this_thread();
    const std::uint64_t memory = footprint();

    // Ticked while typing goes on: the writer's thread opens them.
    unsigned long error = 0;
    std::string applied;
    const auto start = Clock::now();
    CHECK(world.writer().submit(cxxime::UserConfigMutationKind::kMergePatch,
                                json{{"languages", {{"cycle", {"zh_hans", "en", "zh_hant"}}}}}.dump(), &applied,
                                &error));
    const double opened = std::chrono::duration<double, std::milli>(Clock::now() - start).count();
    world.mgr().wait_for_resource_warm_up();
    const std::uint64_t ticked = footprint();
    const auto timed = [&](const std::function<void()>& run) {
        const auto from = Clock::now();
        run();
        return std::chrono::duration<double, std::milli>(Clock::now() - from).count();
    };
    const double switched = timed([&] {
        zhiyi::mac::dispatch_set_language(world.mgr(), typist.id(), cxxime::LanguageCommand::kTraditional);
        typist.refresh();
    });
    std::vector<Item> found;
    const double looked_up = timed([&] { found = temporary_pinyin(typist, "guo"); });
    CHECK(has(found, "國"));
    leave(typist);
    std::printf("  Traditional ticked: %.0f ms on the writer's thread, %+.1f MB; switch %.1f ms, `guo %.1f ms, "
                "%+.1f MB\n",
                opened, (double(ticked) - double(memory)) / 1048576, switched, looked_up,
                (double(footprint()) - double(ticked)) / 1048576);
    std::printf("  dictionaries opened on this thread: %llu\n",
                static_cast<unsigned long long>(SessionManager::resource_loads_on_this_thread() - loads));
    // The table itself is opened by the first switch to its language, as before; the dictionary is not.
    CHECK(SessionManager::resource_loads_on_this_thread() - loads <= 1);
    const std::uint64_t after = SessionManager::resource_loads_on_this_thread();
    for (int time = 0; time < 3; ++time) {
        zhiyi::mac::dispatch_set_language(world.mgr(), typist.id(), cxxime::LanguageCommand::kSimplified);
        zhiyi::mac::dispatch_set_language(world.mgr(), typist.id(), cxxime::LanguageCommand::kTraditional);
        typist.refresh();
        temporary_pinyin(typist, "shuo");
        leave(typist);
    }
    CHECK(SessionManager::resource_loads_on_this_thread() == after);
    typist.end();

    // The next start, Traditional in use: the warm-up has opened the table and the dictionary, this thread none.
    world.shut_down();
    const std::string next = next_user_dir();
    add_table(settings, next, "small", "zh_hant", kHantTable);
    settings["shape_tables"].erase(1);  // the same entry again
    CHECK(write_file(next + "/default.json", settings.dump()));
    CHECK(write_file(next + "/input_state.json", read_file(dir + "/input_state.json")));
    World again(options);
    again.mgr().wait_for_resource_warm_up();
    const std::uint64_t started = SessionManager::resource_loads_on_this_thread();
    Typist first(again.mgr());
    CHECK(first.last().ime_status.traditional());
    CHECK(has(temporary_pinyin(first, "guo"), "國"));
    leave(first);
    CHECK(SessionManager::resource_loads_on_this_thread() == started);
    first.end();
}

void test_temporary_pinyin_of_the_built_in_tables() {
    const char* tables = std::getenv("ZHIYI_TEST_HANT_TABLES_DIR");
    if (!tables || !*tables) {
        std::printf("  (ZHIYI_TEST_HANT_TABLES_DIR is not set: the built-in tables are not typed)\n");
        return;
    }
    const std::string bundle = std::getenv("ZHIYI_TEST_DATA_DIR");
    cxxime::set_data_dir(tables);
    const std::vector<std::string> methods = {"wubi", "table:cangjie5", "table:cangjie3", "table:quick3",
                                              "table:array30"};
    for (std::uint32_t number = 0; number < methods.size(); ++number) {
        const std::string& method = methods[number];
        const std::string dir = next_user_dir();
        write_file(dir + "/default.json", tables_settings({method, "full"}, method, {"wubi", "full"}, "wubi").dump());
        WorldOptions options;
        options.store = true;
        World world(options);
        world.mgr().wait_for_resource_warm_up();
        Typist typist(world.mgr());
        // Simplified's Wubi first.
        std::vector<Item> found = temporary_pinyin(typist, "guo");
        CHECK(has(found, "国") && has(found, "过") && !has(found, "國") && !has(found, "過"));
        leave(typist);
        zhiyi::mac::dispatch_set_language(world.mgr(), typist.id(), cxxime::LanguageCommand::kTraditional);
        typist.refresh();
        CHECK(typist.last().ime_status.traditional() && typist.last().ime_status.table() == number &&
              typist.last().ime_status.input_mode == cxxime::InputMode::WUBI);
        for (const auto& [pinyin, right, wrong] :
             std::vector<std::tuple<std::string, std::string, std::string>>{
                 {"guo", "國", "国"}, {"guo", "過", "过"}, {"shuo", "說", "说"}, {"men", "門", "门"}}) {
            found = temporary_pinyin(typist, pinyin);
            if (right == "國") show(method.c_str(), found);
            CHECK(has(found, right) && !has(found, wrong));
            const int at = place_of(found, right);
            CHECK(at >= 0 && !found[at].hint.empty() && found[at].hint != "—");
            leave(typist);
        }
        const auto before = learned_files(world);
        typist.key(VK_OEM_3);
        typist.text("guo");
        typist.key(VK_SPACE);
        CHECK(!typist.committed().empty());
        CHECK(learned_files(world) == before);
        typist.end();
    }
    {
        // Zhuyin (台灣's 字形) and a table (the system's) in turn: the 字形 of the one dictionary follows, on
        // the thread that switches.
        json settings = tables_settings({"zhuyin", "table:array30"}, "zhuyin", {"full"}, "full");
        write_file(next_user_dir() + "/default.json", settings.dump());
        WorldOptions options;
        options.store = true;
        World world(options);
        world.mgr().wait_for_resource_warm_up();
        Typist typist(world.mgr());
        zhiyi::mac::dispatch_set_language(world.mgr(), typist.id(), cxxime::LanguageCommand::kTraditional);
        const std::uint64_t loads = SessionManager::resource_loads_on_this_thread();
        double longest[2] = {0, 0};
        for (int time = 0; time < 6; ++time) {
            const auto from = Clock::now();
            const auto status = zhiyi::mac::dispatch_set_input_style(world.mgr(), typist.id(),
                                                                     time % 2 ? 8u : 32u | (4u << 8));
            const double took = std::chrono::duration<double, std::milli>(Clock::now() - from).count();
            CHECK(status.ime_status.zhuyin() == (time % 2 == 1));
            longest[time % 2] = std::max(longest[time % 2], took);
            typist.refresh();
            if (time % 2 == 0) {
                CHECK(has(temporary_pinyin(typist, "guo"), "國"));
                leave(typist);
            }
        }
        CHECK(SessionManager::resource_loads_on_this_thread() - loads <= 1);  // the table, once
        std::printf("  zhuyin to Array 30: %.1f ms at most, back: %.1f ms\n", longest[0], longest[1]);
        typist.end();
    }
    cxxime::set_data_dir(bundle);
}

// ---- 3. default.json changed by hand ----

struct Saved {
    bool ok = false;
    unsigned long error = 0;
    json applied;
};

struct HandWorld {
    HandWorld() : world(options()), path(world.user_dir() + "/default.json") {}
    static WorldOptions options() {
        WorldOptions options;
        options.store = true;
        return options;
    }
    Saved save(const json& patch, cxxime::UserConfigMutationKind kind = cxxime::UserConfigMutationKind::kMergePatch) {
        Saved saved;
        std::string applied;
        saved.ok = world.writer().submit(kind, patch.dump(), &applied, &saved.error);
        saved.applied = json::parse(applied, nullptr, false);
        return saved;
    }
    json file() const { return json::parse(read_file(path), nullptr, false); }
    void edit(const std::function<void(json&)>& change) {
        json now = file_exists(path) ? file() : json::object();
        change(now);
        CHECK(write_file(path, now.dump(2)));  // in place, as an editor may
    }
    std::string problems() const { return read_file(world.user_dir() + "/logs/problems.log"); }

    World world;
    std::string path;
};

int page_size(const json& settings) {
    return settings.is_object() && settings.contains("engine") ? settings["engine"].value("page_size", -1) : -1;
}

void test_a_hand_edit_is_kept_by_every_way_of_saving() {
    HandWorld w;
    // The first start writes that a new user has no keys for punctuation and full/half width (1.9.5), nothing else.
    CHECK(file_exists(w.path) && w.file() == json({{"shortcuts", {{"punct_toggle", "disabled"}, {"shape_toggle", "disabled"}}}}));
    CHECK(w.save({{"style", {{"font_point", 15}}}}).ok);
    CHECK(file_exists(w.path));

    // The settings program: a merge patch of what the user changed there.
    w.edit([](json& j) { j["engine"]["page_size"] = 4; });
    Saved saved = w.save({{"style", {{"font_point", 17}}}});
    CHECK(saved.ok && page_size(saved.applied) == 4);  // in force, and what the program is answered
    CHECK(page_size(w.file()) == 4 && w.file()["style"]["font_point"] == 17);

    // The menu, a switch key, the skin: a patch queued without waiting; then a snapshot after it.
    w.edit([](json& j) { j["engine"]["page_size"] = 5; });
    CHECK(w.world.writer().enqueue_patch(R"({"theme":"dark"})"));
    std::string snapshot;
    unsigned long error = 0;
    CHECK(w.world.writer().snapshot_user_config(&snapshot, &error));
    CHECK(page_size(json::parse(snapshot)) == 5 && page_size(w.file()) == 5 && w.file()["theme"] == "dark");

    // An AI app (McpService): it is given the file as it is, and its patch goes on top.
    w.edit([](json& j) { j["engine"]["page_size"] = 6; });
    int given = 0;
    CHECK(w.world.writer().update(
        [&](const std::string& user) {
            given = page_size(json::parse(user));
            return std::string(R"({"style":{"font_point":18}})");
        },
        &error));
    CHECK(given == 6 && page_size(w.file()) == 6 && w.file()["style"]["font_point"] == 18);

    // The empty patch (a new appearance, files read again) puts it in force and leaves the file alone.
    w.edit([](json& j) { j["engine"]["page_size"] = 7; });
    const std::string as_edited = read_file(w.path);
    saved = w.save(json::object());
    CHECK(saved.ok && page_size(saved.applied) == 7);
    CHECK(read_file(w.path) == as_edited);

    // The same key changed in both places: the later one, the save, wins. A key removed by hand stays away.
    w.edit([](json& j) {
        j["engine"]["page_size"] = 8;
        j.erase("theme");
    });
    saved = w.save({{"engine", {{"page_size", 3}}}});
    CHECK(saved.ok && page_size(w.file()) == 3 && !w.file().contains("theme"));

    // A whole document (no program of the Mac sends one) still replaces everything, as on Windows.
    w.edit([](json& j) { j["engine"]["page_size"] = 9; });
    saved = w.save({{"theme", "light"}}, cxxime::UserConfigMutationKind::kReplace);
    CHECK(saved.ok && w.file() == json({{"theme", "light"}}));

    // The sessions type with it.
    w.edit([](json& j) { j["engine"]["page_size"] = 4; });
    CHECK(w.save({{"style", {{"font_point", 16}}}}).ok);
    Typist typist(w.world.mgr());
    typist.text("shi");
    CHECK(typist.last().presentation.candidates.items.size() == 4);
    leave(typist);
    typist.end();
    CHECK(w.problems().find("by hand") == std::string::npos);

    // The next start (a data folder move starts again on the copied file) reads what is there.
    w.edit([](json& j) { j["engine"]["page_size"] = 5; });
    ConfigStore again;
    std::shared_ptr<const cxxime::Config> config;
    CHECK(again.initialize(cxxime::data_path("default.json"), w.path, cxxime::data_path("themes.json"), &config,
                           &error));
    CHECK(config && config->page_size == 5);
}

void test_a_backup_has_the_hand_edit_and_an_import_keeps_it() {
    HandWorld w;
    UserBackupService service(&w.world.mgr(), &w.world.writer());
    const auto run = [&](cxxime::UserBackupOperation operation, const std::string& path, std::uint32_t parts) {
        cxxime::UserBackupControlRequest request;
        request.operation = operation;
        request.path = path;
        request.components = parts;
        std::string payload, response;
        cxxime::UserBackupControlResult result;
        CHECK(cxxime::encode_user_backup_request(request, &payload));
        CHECK(service.handle_request(payload, &response));
        CHECK(cxxime::decode_user_backup_result(response, &result));
        return result.succeeded;
    };
    const std::uint32_t settings = cxxime::user_backup_component_flag(cxxime::UserBackupComponent::kSettings);
    const std::uint32_t device = cxxime::user_backup_component_flag(cxxime::UserBackupComponent::kDeviceSettings);
    const std::string path = root() + "/hand-edit.zip";
    CHECK(w.save({{"style", {{"font_point", 15}}}}).ok);
    w.edit([](json& j) {
        j["engine"]["page_size"] = 4;
        j["privacy"]["collect"] = false;
    });
    CHECK(run(cxxime::UserBackupOperation::kExport, path, settings | device));  // no save in between
    CHECK(w.save({{"engine", {{"page_size", 8}}}}).ok);
    CHECK(run(cxxime::UserBackupOperation::kImport, path, settings));
    CHECK(page_size(w.file()) == 4);  // the backup has it

    CHECK(w.file()["privacy"]["collect"] == false);  // of this computer, not in the backup
    // The settings of this computer are in no backup since 1.9.5: asked for, nothing comes in.
    w.edit([](json& j) { j["engine"]["page_size"] = 6; });
    CHECK(!run(cxxime::UserBackupOperation::kImport, path, device));
    CHECK(page_size(w.file()) == 6);
}

void test_files_that_are_not_taken_over() {
    HandWorld w;
    CHECK(w.save({{"engine", {{"page_size", 5}}}}).ok);

    // Laid out in another way: nothing to take over, and a save that changes nothing leaves it so.
    const std::string compact = w.file().dump();
    CHECK(write_file(w.path, compact));
    CHECK(w.save({{"engine", {{"page_size", 5}}}}).ok);
    CHECK(read_file(w.path) == compact);
    CHECK(w.problems().find("by hand") == std::string::npos);

    // Broken, not an object, cut short, empty: the save goes through with the settings in memory, which the
    // file then has again, and the problem is written down.
    for (const std::string& broken : {std::string(R"({"engine":{"page_size":4} "theme":"dark"})"),
                                      std::string("[1, 2]"), compact.substr(0, compact.size() / 2), std::string()}) {
        const std::size_t logged = w.problems().size();
        CHECK(write_file(w.path, broken));
        const Saved saved = w.save({{"style", {{"font_point", 13}}}});
        CHECK(saved.ok && page_size(saved.applied) == 5);
        CHECK(page_size(w.file()) == 5);
        CHECK(wait_for([&] { return w.problems().size() > logged; }, 5000));
        CHECK(w.problems().find("by hand", logged) != std::string::npos);
        // Nothing of what the user wrote is in the log.
        CHECK(w.problems().find("page_size", logged) == std::string::npos);
        CHECK(w.save({{"style", {{"font_point", 30}}}}).ok);
    }

    // Deleted: a save writes the settings in memory again.
    CHECK(::unlink(w.path.c_str()) == 0);
    CHECK(w.save({{"style", {{"font_point", 14}}}}).ok);
    CHECK(page_size(w.file()) == 5 && w.file()["style"]["font_point"] == 14);

    // Larger than the input method reads: as one that cannot be read, no memory is taken for it.
    json large = w.file();
    large["engine"]["page_size"] = 4;
    large["note"] = std::string(cxxime::CONTROL_MAX_PAYLOAD, 'x');
    CHECK(write_file(w.path, large.dump()));
    Saved saved = w.save({{"style", {{"font_point", 15}}}});
    CHECK(saved.ok && page_size(saved.applied) == 5 && page_size(w.file()) == 5 && !w.file().contains("note"));

    // Not readable (no permission): the same, and the new file can be read again.
    if (::geteuid() != 0) {
        w.edit([](json& j) { j["engine"]["page_size"] = 4; });
        CHECK(::chmod(w.path.c_str(), 0200) == 0);
        saved = w.save({{"style", {{"font_point", 16}}}});
        CHECK(saved.ok && page_size(saved.applied) == 5);
        CHECK(::chmod(w.path.c_str(), 0600) == 0);
        CHECK(page_size(w.file()) == 5);
    }

    // Saved by an editor that writes a new file and renames it over the old one.
    json renamed = w.file();
    renamed["engine"]["page_size"] = 6;
    CHECK(write_file(w.path + ".new", "\xEF\xBB\xBF" + renamed.dump(4)));  // with a byte order mark
    CHECK(std::rename((w.path + ".new").c_str(), w.path.c_str()) == 0);
    saved = w.save({{"style", {{"font_point", 17}}}});
    CHECK(saved.ok && page_size(saved.applied) == 6 && page_size(w.file()) == 6);
}

// Hand edits while patches keep coming: no edit is lost for good, and the file is never half written.
void test_hand_edits_among_many_saves() {
    HandWorld w;
    CHECK(w.save({{"style", {{"font_point", 12}}}}).ok);
    for (int i = 0; i < 20; ++i) {
        const int wanted = 3 + i % 6;
        json now = w.file();
        CHECK(now.is_object());
        now["engine"]["page_size"] = wanted;
        CHECK(write_file(w.path + ".new", now.dump(4)));
        CHECK(std::rename((w.path + ".new").c_str(), w.path.c_str()) == 0);
        std::vector<std::thread> savers;
        for (int k = 0; k < 3; ++k) {
            savers.emplace_back([&w, i, k] { CHECK(w.save({{"style", {{"font_point", 12 + (i + k) % 9}}}}).ok); });
        }
        CHECK(w.world.writer().enqueue_patch(i % 2 ? R"({"theme":"dark"})" : R"({"theme":"light"})"));
        for (auto& saver : savers) saver.join();
        CHECK(w.save(json::object()).ok);
        CHECK(page_size(w.file()) == wanted);
        CHECK(w.file()["theme"] == (i % 2 ? "dark" : "light"));
    }
}

// ---- 4. the red heart ----

void test_the_red_heart() {
    cxxime::SymbolTable symbols;
    CHECK(symbols.load(cxxime::data_path("symbols.json")));
    for (const char* word : {"爱心", "心形", "红心", "心"}) {
        const std::vector<std::string>* texts = symbols.emoji_for(word);
        CHECK(texts && std::find(texts->begin(), texts->end(), kHeart) != texts->end());
    }

    World world([] {
        WorldOptions options;
        options.tweak = [](cxxime::Config& config) {
            config.emoji_candidates = true;
            config.input_methods.language_cycle = {cxxime::Language::kHans, cxxime::Language::kEnglish,
                                                   cxxime::Language::kHant};
            config.input_methods.hant.methods = {"full"};
            cxxime::normalize_languages(config.input_methods);
        };
        return options;
    }());
    world.mgr().wait_for_resource_warm_up();
    Typist typist(world.mgr());
    const auto place = [&](const std::string& keys, const std::string& word) {
        typist.text(keys);
        const std::vector<Item> items = items_of(typist, 2);
        show(keys.c_str(), items);
        leave(typist);
        const int at = place_of(items, word);
        const int heart = place_of(items, kHeart);
        CHECK(at >= 0 && heart == at + 1);  // right after its word
        return heart;
    };
    const int love = place("aixin", "爱心");
    place("xinxing", "心形");
    zhiyi::mac::dispatch_set_language(world.mgr(), typist.id(), cxxime::LanguageCommand::kTraditional);
    typist.refresh();
    CHECK(typist.last().ime_status.traditional());
    // The table has Simplified words only: Traditional ones are looked up as Simplified.
    CHECK(symbols.emoji_for("愛心") == nullptr);
    CHECK(place("aixin", "愛心") == love);
    place("xinxing", "心形");
    typist.end();
}

}  // namespace

int main() {
    if (const int skipped = init_world_tests("zhiyi-fixes-193-test")) return skipped;
    test_support::start_watchdog(800, "mac_core_fixes_193_test");
    const std::vector<std::pair<const char*, std::function<void()>>> tests = {
        {"a tone ends its syllable", test_a_tone_ends_its_syllable},
        {"a learned character gives way to the tone", test_a_learned_character_gives_way_to_the_tone},
        {"temporary pinyin of a made-up table", test_temporary_pinyin_of_a_made_up_table},
        {"nothing opened where the keys are typed", test_nothing_is_opened_where_the_keys_are_typed},
        {"temporary pinyin of the built-in tables", test_temporary_pinyin_of_the_built_in_tables},
        {"a hand edit is kept by every way of saving", test_a_hand_edit_is_kept_by_every_way_of_saving},
        {"a backup and a hand edit", test_a_backup_has_the_hand_edit_and_an_import_keeps_it},
        {"files that are not taken over", test_files_that_are_not_taken_over},
        {"hand edits among many saves", test_hand_edits_among_many_saves},
        {"the red heart", test_the_red_heart},
    };
    for (const auto& [name, run] : tests) {
        const int before = test_support::failures().load();
        run();
        std::printf("%-46s %s\n", name, test_support::failures().load() == before ? "ok" : "FAILED");
        std::fflush(stdout);
    }
    const int failed = test_support::failures().load();
    if (failed != 0) {
        std::printf("%d check(s) failed; files kept in %s\n", failed, root().c_str());
        return 1;
    }
    test_support::remove_tree(root());
    return 0;
}
