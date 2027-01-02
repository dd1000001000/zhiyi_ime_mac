// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The two sides of the candidate search's being the only order of full pinyin, shuangpin, zhuyin sentences and
// jyutping on the Mac (docs/macos/differences.md):
//
//   - a settings file of an older version that has engine.candidate_order "classic", or other settings nothing reads
//     any more, loads, types as one without them, and keeps the rest of what it says;
//   - what the search does not read keeps the translators' list: jyutping without its n-gram (the bundle of ctest has
//     none), with its later pages, capitals and learned words.
//
// And the word search, which reads full pinyin through the translators under every input method.
//
// Zhuyin by character and a table's temporary pinyin are in fixes_193_test.cc, zhuyin in a mixed line in
// uni_functions/mixed_session_test.cc.

#include <sys/stat.h>

#include <algorithm>
#include <cstdio>
#include <functional>
#include <set>
#include <string>
#include <utility>
#include <vector>

#include <json.hpp>

#include "watchdog.h"
#include "world_support.h"

namespace {

using namespace world_support;
using nlohmann::json;
using Texts = std::vector<std::string>;

WorldOptions stored() {
    WorldOptions options;
    options.store = true;
    return options;
}

// The folder of the next World, with a settings file in it before it starts.
void settings_of_the_next_world(const json& settings) {
    const std::string dir = root() + "/user-" + std::to_string(world_count() + 1);
    ::mkdir(dir.c_str(), 0700);
    CHECK(write_file(dir + "/default.json", settings.dump(2)));
}

Texts page_of(const Typist& typist) {
    Texts texts;
    for (const auto& item : typist.last().presentation.candidates.items) texts.push_back(item.text);
    return texts;
}

// The pages of `keys`, and nothing left of them.
std::vector<Texts> pages_of(Typist& typist, const std::string& keys, int most) {
    typist.text(keys);
    std::vector<Texts> pages;
    for (int page = 0; page < most; ++page) {
        if (page > 0 && typist.last().presentation.candidates.page_index != page) break;  // the last page stays
        pages.push_back(page_of(typist));
        typist.key(VK_NEXT);
    }
    for (int i = 0; i < 4 && typist.last().composing; ++i) typist.key(VK_ESCAPE);
    CHECK(!typist.last().composing);
    return pages;
}

const json kRetired = {
    {"engine", {{"candidate_order", "classic"}, {"typo_composer_weight", 40}, {"unfinished_sentence_gap", 20}}},
    {"advanced",
     {{"aux_direct_budget_ms", 1}, {"aux_direct_max_keys", 3}, {"aux_sentence_max_keys", 3}, {"aux_sentence_two_max_keys", 0}}},
    {"zhuyin", {{"pick_char_limit", 1}}},
    {"laya", {{"unfinished_penalty", 50}}}};

void test_an_old_settings_file() {
    const json kept = {{"engine", {{"page_size", 6}}}, {"zhuyin", {{"pick_max_syllables", 3}}}};
    // Without the old settings; with all of them; with values of no use.
    json old = kept;
    old.merge_patch(kRetired);
    json broken = old;
    broken["engine"]["candidate_order"] = 7;
    broken["engine"]["typo_composer_weight"] = "much";
    std::vector<std::vector<Texts>> first;
    for (const json& settings : {kept, old, broken}) {
        settings_of_the_next_world(settings);
        World world(stored());
        CHECK(world.config()->page_size == 6 && world.config()->zhuyin_pick_max_syllables == 3);
        std::vector<std::vector<Texts>> typed;
        for (const int style : {0, 1}) {
            Typist typist(world.mgr());
            if (style == 1) zhiyi::mac::dispatch_set_input_style(world.mgr(), typist.id(), 4);
            CHECK(typist.refresh().ime_status.pinyin_style() ==
                  (style == 1 ? cxxime::PinyinStyle::kShuangpin : cxxime::PinyinStyle::kFull));
            // A slip, an unfinished syllable and a long input: where the settings no longer read made a difference.
            for (const char* keys : style == 1 ? std::initializer_list<const char*>{"vsgo", "nihc", "womfquiifj"}
                                               : std::initializer_list<const char*>{"weisehnme", "xian", "womenquchifanb"}) {
                typed.push_back(pages_of(typist, keys, 3));
                CHECK(!typed.back().front().empty() && typed.back().front().size() <= 6);
            }
            typist.end();
        }
        // 为什么 in first place from a slip: only the candidate search does so.
        CHECK(!typed.front().front().empty() && typed.front().front().front() == "为什么");
        if (first.empty()) first = typed;
        CHECK(typed == first);

        // Saved: what the file says besides is kept, and nothing writes a setting that is not read.
        std::string applied;
        unsigned long error = 0;
        CHECK(world.writer().submit(cxxime::UserConfigMutationKind::kMergePatch, R"({"style":{"font_point":17}})", &applied, &error));
        const json now = json::parse(applied, nullptr, false);
        CHECK(now.is_object() && now["style"]["font_point"] == 17 && now["engine"]["page_size"] == 6);
        for (const auto& [section, keys] : kRetired.items()) {
            for (const auto& [key, value] : keys.items()) CHECK(!now.contains(section) || !now[section].contains(key));
        }
        const json file = json::parse(read_file(world.user_dir() + "/default.json"), nullptr, false);
        CHECK(file.is_object() && file["engine"]["page_size"] == 6 && file["zhuyin"]["pick_max_syllables"] == 3);
    }
}

void test_jyutping_without_its_n_gram() {
    settings_of_the_next_world({{"languages", {{"cycle", {"zh_hant", "en"}},
                                               {"zh_hant", {{"methods", {"jyutping"}}, {"input_style", "jyutping"}}}}}});
    World world(stored());
    world.mgr().wait_for_resource_warm_up();
    Typist typist(world.mgr());
    zhiyi::mac::dispatch_set_language(world.mgr(), typist.id(), cxxime::LanguageCommand::kTraditional);
    CHECK(typist.refresh().ime_status.jyutping());

    const std::vector<Texts> pages = pages_of(typist, "neihou", 6);
    CHECK(pages.size() == 6);
    CHECK(!pages.empty() && !pages.front().empty() && pages.front().front() == "你好");
    std::set<std::string> seen;
    for (const Texts& page : pages) {
        CHECK(!page.empty());
        for (const std::string& text : page) CHECK(seen.insert(text).second);  // once in all pages
    }
    CHECK(seen.count("你") == 1);

    // A sentence no dictionary has, and the first page again after the others.
    typist.text("neihousaigaai");
    CHECK(typist.first_candidate() == "你好世界");
    const Texts front = page_of(typist);
    typist.key(VK_NEXT);
    CHECK(page_of(typist) != front);
    typist.key(VK_PRIOR);
    CHECK(page_of(typist) == front);
    typist.key(VK_SPACE);
    CHECK(typist.committed() == "你好世界");

    // Capitals between the letters.
    typist.text("neihou");
    typist.key('A', cxxime::kKeyModifierShift);
    typist.text("saigaai");
    CHECK(typist.first_candidate() == "你好 A 世界");
    for (int i = 0; i < 4 && typist.last().composing; ++i) typist.key(VK_ESCAPE);

    // A word picked twice leads.
    const std::vector<Texts> before = pages_of(typist, "sai", 1);
    CHECK(!before.empty() && before.front().size() > 2);
    if (before.empty() || before.front().size() <= 2) return;
    const std::string third = before.front()[2];
    for (int time = 0; time < 2; ++time) {
        typist.text("sai");
        const Texts page = page_of(typist);
        const auto at = std::find(page.begin(), page.end(), third);
        CHECK(at != page.end());
        if (at == page.end()) return;
        typist.key(static_cast<std::uint32_t>('1' + (at - page.begin())));
        CHECK(!typist.last().composing);
    }
    const std::vector<Texts> after = pages_of(typist, "sai", 1);
    CHECK(!after.empty() && !after.front().empty() && after.front().front() == third);
}

// The word search (SessionManager::search_candidates, record_search_result) takes full pinyin under every input method:
// with shuangpin in use too, a word found can be recorded, and comes first after that.
void test_word_search_under_shuangpin() {
    settings_of_the_next_world({{"engine", {{"input_style", "shuangpin"}}}});
    World world(stored());
    {
        Typist typist(world.mgr());
        CHECK(typist.refresh().ime_status.pinyin_style() == cxxime::PinyinStyle::kShuangpin);
        typist.end();
    }
    const auto found = [&world](const char* keys) {
        Texts texts;
        for (const auto& candidate : world.mgr().search_candidates(keys).candidates) texts.push_back(candidate.text);
        return texts;
    };
    const Texts before = found("shijian");
    CHECK(before.size() > 2);
    if (before.size() <= 2) return;
    const std::string third = before[2];
    for (int time = 0; time < 2; ++time) CHECK(world.mgr().record_search_result("shijian", third));
    const Texts after = found("shijian");
    CHECK(!after.empty() && after.front() == third);
    CHECK(!world.mgr().record_search_result("shijian", "没有这个词"));
}

}  // namespace

int main() {
    if (const int skipped = init_world_tests("zhiyi-translators-test")) return skipped;
    test_support::start_watchdog(800, "mac_core_translators_test");
    const std::vector<std::pair<const char*, std::function<void()>>> tests = {
        {"an old settings file", test_an_old_settings_file},
        {"jyutping without its n-gram", test_jyutping_without_its_n_gram},
        {"the word search under shuangpin", test_word_search_under_shuangpin},
    };
    for (const auto& [name, run] : tests) {
        const int before = test_support::failures().load();
        run();
        std::printf("%-32s %s\n", name, test_support::failures().load() == before ? "ok" : "FAILED");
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
