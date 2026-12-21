// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Issue #95 on macOS: the three independent context switches and where the pick goes. No session
// and no dictionary:
// - laya.enable (before 1.9.1) is read as laya.rank and laya.compose; the new keys win; laya.next_words
//   keeps its own key; the old key is no longer written.
// - laya.promote_position: 1 by default (also with data/default.json), 2 kept, anything else 1.
// - Each switch alone decides what the built-in model has to do (laya_needs) and what the text before
//   the caret is read for (context_budget.h): the model is wanted only when one of them needs it, and a
//   plugin chosen for a scenario replaces the model there, under the same switch.
// - place_word_pick and put_plugin_pick_first: position 1 puts the pick first; position 2 keeps the
//   engine's first word first and puts a differing pick second; an agreeing pick, a sentence, or a
//   pick that spells the input exactly where the first word does not, go first.

#include <cstddef>
#include <functional>
#include <string>
#include <vector>

#include <json.hpp>

#include <cxxime/candidate.h>
#include <cxxime/config.h>
#include <cxxime/context_budget.h>
#include <cxxime/laya_rerank.h>
#include <cxxime/model_provider.h>
#include <cxxime/plugin_rank.h>
#include <cxxime/translation_result.h>

#include "test_support.h"

namespace {

using cxxime::Config;
using cxxime::ContextRole;

Config loaded(const char* json, Config start = {}) {
    CHECK(start.load_user_json(json));
    return start;
}

void test_shipped_defaults() {
    Config plain;
    CHECK(plain.laya.rank && plain.laya.compose && plain.laya.next_words);
    CHECK(plain.laya.promote_position == 1);
    Config shipped;
    CHECK(shipped.load(ZHIYI_DEFAULT_JSON));
    CHECK(shipped.laya.rank && shipped.laya.compose && shipped.laya.next_words);
    CHECK(shipped.laya.promote_position == 1);
}

void test_enable_migrates_to_rank_and_compose() {
    const Config off = loaded(R"({"laya": {"enable": false}})");
    CHECK(!off.laya.rank && !off.laya.compose);
    CHECK(off.laya.next_words);  // its own key, untouched
    const Config off_next = loaded(R"({"laya": {"enable": false, "next_words": false}})");
    CHECK(!off_next.laya.rank && !off_next.laya.compose && !off_next.laya.next_words);
    Config start;
    start.laya.rank = start.laya.compose = false;
    const Config on = loaded(R"({"laya": {"enable": true}})", start);
    CHECK(on.laya.rank && on.laya.compose);
    // The new keys win over the old one, whatever the order in the file.
    const Config mixed = loaded(R"({"laya": {"enable": false, "rank": true}})");
    CHECK(mixed.laya.rank && !mixed.laya.compose);
    const Config both = loaded(R"({"laya": {"compose": true, "enable": false, "rank": false}})");
    CHECK(!both.laya.rank && both.laya.compose);
    // A layer below with the old key, a layer above with a new one (the package overlay, then the user's).
    Config layered;
    CHECK(layered.load_user_json(R"({"laya": {"enable": false}})"));
    CHECK(layered.load_user_json(R"({"laya": {"compose": true}})"));
    CHECK(!layered.laya.rank && layered.laya.compose);
}

void test_saved_keys() {
    Config config;
    config.laya.rank = false;
    config.laya.next_words = false;
    config.laya.promote_position = 2;
    const nlohmann::json saved = nlohmann::json::parse(config.to_user_json());
    CHECK(!saved["laya"].contains("enable"));
    const Config back = loaded(config.to_user_json().c_str());
    CHECK(!back.laya.rank && back.laya.compose && !back.laya.next_words);
    CHECK(back.laya.promote_position == 2);
    const nlohmann::json runtime = nlohmann::json::parse(config.to_runtime_json());
    CHECK(!runtime["laya"].contains("enable"));
    CHECK(runtime["laya"]["rank"] == false && runtime["laya"]["compose"] == true &&
          runtime["laya"]["next_words"] == false && runtime["laya"]["promote_position"] == 2);
}

void test_promote_position_values() {
    CHECK(loaded(R"({"laya": {"promote_position": 2}})").laya.promote_position == 2);
    for (const char* text : {R"({"laya": {"promote_position": 3}})", R"({"laya": {"promote_position": 0}})",
                             R"({"laya": {"promote_position": -2}})"}) {
        Config start;
        start.laya.promote_position = 2;
        CHECK(loaded(text, start).laya.promote_position == 1);
    }
}

Config switches(bool rank, bool compose, bool next_words) {
    Config config;
    config.laya.rank = rank;
    config.laya.compose = compose;
    config.laya.next_words = next_words;
    config.mt_enable = false;
    config.plugins.enable = false;
    return config;
}

void test_each_switch_alone() {
    for (int mask = 0; mask < 8; ++mask) {
        const bool rank = mask & 1, compose = mask & 2, next = mask & 4;
        const Config config = switches(rank, compose, next);
        const cxxime::LayaNeeds needs = cxxime::laya_needs(config);
        CHECK(needs.words == rank);
        CHECK(needs.sentences == compose);
        CHECK(needs.next == next);  // next words do not depend on the other two
        CHECK(needs.any() == (rank || compose || next));  // the model is wanted only then
        CHECK(cxxime::context_wanted(config) == needs.any());
        CHECK((cxxime::role_read_units(config, ContextRole::kRank) > 0) == rank);
        CHECK((cxxime::role_read_units(config, ContextRole::kNext) > 0) == next);
        if (!compose) CHECK(cxxime::role_read_units(config, ContextRole::kCompose) == 0);
        CHECK((cxxime::context_read_units(config) > 0) == (rank || next || (compose && config.laya.continuation)));
    }
}

// A plugin chosen for a scenario replaces the model there; its switch holds the plugin too.
void test_plugins_under_the_switches() {
    if (!cxxime::kPluginHostAvailable) {
        std::printf("plugins cannot run in this build: the plugin cases are skipped\n");
        return;
    }
    Config config = switches(true, true, true);
    config.plugins.enable = true;
    config.plugins.rank = "my.rank";
    config.plugins.compose = "my.compose";
    config.plugins.next = "my.next";
    CHECK(!cxxime::laya_needs(config).any());  // every scenario served by a plugin: no model
    CHECK(cxxime::role_read_units(config, ContextRole::kRank) > 0);
    config.laya.rank = false;
    CHECK(cxxime::role_read_units(config, ContextRole::kRank) == 0);  // the rank plugin is off too
    config.laya.compose = false;
    CHECK(cxxime::role_read_units(config, ContextRole::kCompose) == 0);
    config.laya.next_words = false;
    CHECK(cxxime::role_read_units(config, ContextRole::kNext) == 0);
    // Only next words by the model: rank and compose off with their plugins chosen.
    Config only_next = switches(false, false, true);
    only_next.plugins.enable = true;
    only_next.plugins.rank = "my.rank";
    only_next.plugins.compose = "my.compose";
    const cxxime::LayaNeeds needs = cxxime::laya_needs(only_next);
    CHECK(!needs.words && !needs.sentences && needs.next);
}

cxxime::CandidateEntry entry(const char* text,
                             cxxime::CandidateOrigin origin = cxxime::CandidateOrigin::kSystem) {
    cxxime::Candidate c;
    c.text = text;
    c.origin = origin;
    return cxxime::make_text_candidate_entry(c, 4);
}

std::vector<std::string> texts(const std::vector<cxxime::CandidateEntry>& entries) {
    std::vector<std::string> out;
    for (const auto& e : entries) out.push_back(e.candidate.text);
    return out;
}

using Words = std::vector<std::string>;

void test_place_word_pick() {
    Config first;
    Config second;
    second.laya.promote_position = 2;
    const auto list = [] { return std::vector<cxxime::CandidateEntry>{entry("a"), entry("b"), entry("c"), entry("d")}; };
    {
        auto e = list();
        CHECK(cxxime::place_word_pick(first, e, 0, 2, nullptr) == 0);
        CHECK(texts(e) == (Words{"c", "a", "b", "d"}));
    }
    {
        auto e = list();
        CHECK(cxxime::place_word_pick(second, e, 0, 2, nullptr) == 1);
        CHECK(texts(e) == (Words{"a", "c", "b", "d"}));  // the first stays, the rest keep their order
    }
    {
        auto e = list();  // already second: stays there
        CHECK(cxxime::place_word_pick(second, e, 0, 1, nullptr) == 1);
        CHECK(texts(e) == (Words{"a", "b", "c", "d"}));
    }
    {
        auto e = list();  // at the slot already: first under either position
        CHECK(cxxime::place_word_pick(second, e, 0, 0, nullptr) == 0);
        CHECK(texts(e) == (Words{"a", "b", "c", "d"}));
    }
    {
        auto e = list();  // a slot after the user's pinned order
        CHECK(cxxime::place_word_pick(second, e, 1, 3, nullptr) == 2);
        CHECK(texts(e) == (Words{"a", "b", "d", "c"}));
    }
    {
        // A pick with the first word's text (another entry of it) agrees: first.
        std::vector<cxxime::CandidateEntry> e{entry("a"), entry("b"), entry("a")};
        CHECK(cxxime::place_word_pick(second, e, 0, 2, nullptr) == 0);
    }
    {
        // A sentence always goes first.
        std::vector<cxxime::CandidateEntry> e{entry("a"), entry("b"), entry("s", cxxime::CandidateOrigin::kComposed)};
        CHECK(cxxime::place_word_pick(second, e, 0, 2, nullptr) == 0);
        CHECK(texts(e) == (Words{"s", "a", "b"}));
    }
    {
        // The first word does not spell the input exactly and the pick does: first.
        const std::function<bool(const cxxime::Candidate&)> exact = [](const cxxime::Candidate& c) {
            return c.text != "a";
        };
        auto e = list();
        CHECK(cxxime::place_word_pick(second, e, 0, 2, exact) == 0);
        CHECK(texts(e) == (Words{"c", "a", "b", "d"}));
        // Both spell it exactly: second.
        const std::function<bool(const cxxime::Candidate&)> all = [](const cxxime::Candidate&) { return true; };
        auto f = list();
        CHECK(cxxime::place_word_pick(second, f, 0, 2, all) == 1);
    }
}

// The rank plugin's pick follows the same rule, starred where it lands.
void test_plugin_pick_position() {
    Config second;
    second.laya.promote_position = 2;
    cxxime::TranslationResult result;
    result.entries = {entry("a"), entry("b"), entry("c")};
    cxxime::put_plugin_pick_first(second, result, {0, 1, 2}, 2, cxxime::RecommendedBy::kPluginRank, nullptr);
    CHECK(texts(result.entries) == (Words{"a", "c", "b"}));
    CHECK(!result.entries[0].candidate.recommended);
    CHECK(result.entries[1].candidate.recommended);
    CHECK(result.entries[1].candidate.recommended_by == cxxime::RecommendedBy::kPluginRank);
    Config first;
    cxxime::TranslationResult top;
    top.entries = {entry("a"), entry("b"), entry("c")};
    cxxime::put_plugin_pick_first(first, top, {0, 1, 2}, 2, cxxime::RecommendedBy::kPluginRank, nullptr);
    CHECK(texts(top.entries) == (Words{"c", "a", "b"}));
    CHECK(top.entries[0].candidate.recommended);
}

}  // namespace

int main() {
    test_shipped_defaults();
    test_enable_migrates_to_rank_and_compose();
    test_saved_keys();
    test_promote_position_values();
    test_each_switch_alone();
    test_plugins_under_the_switches();
    test_place_word_pick();
    test_plugin_pick_position();
    const int failed = test_support::failures().load();
    std::printf(failed ? "laya_switches_test: %d failures\n" : "laya_switches_test: ok\n", failed);
    return failed ? 1 : 0;
}
