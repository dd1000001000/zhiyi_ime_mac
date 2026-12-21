// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// LayaRerank with the real model as the app ships it: laya.model_dir and laya.ngram at their
// defaults ("laya", "ngram/zh.ngram"), relative paths, found under the app's resources
// (ZHIYI_RESOURCE_DIR here; <bundle>.app/Contents/Resources in the app). A relative folder the
// resources do not have fails cleanly. Then the entry points from several threads at once (keys,
// next words, English words, and the model switched off and on by the configuration), the answers
// the same as from one thread. Skipped (77) without the model; the n-gram part without
// ZHIYI_NGRAM_PATH.

#include <sys/stat.h>
#include <unistd.h>

#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <thread>
#include <vector>

#include <cxxime/config.h>
#include <cxxime/english_lexicon.h>
#include <cxxime/laya_rerank.h>
#include <cxxime/pinyin_composer.h>
#include <cxxime/translation_result.h>

#include "laya_model_util.h"

using namespace laya_model_test;

namespace {

cxxime::TranslationResult candidates(const char* syllables, const std::vector<const char*>& list,
                                     const std::string& input) {
    cxxime::TranslationResult result;
    for (const char* text : list) {
        cxxime::Candidate c;
        c.text = text;
        c.syllables = syllables;
        result.entries.push_back(cxxime::make_text_candidate_entry(c, input.size()));
    }
    return result;
}

// The configuration as shipped (relative paths), the model on.
cxxime::Config shipped(bool with_ngram) {
    cxxime::Config config;
    config.laya.rank = true;
    config.laya.compose = true;
    CHECK(config.laya.model_dir == "laya");
    CHECK(config.laya.ngram == "ngram/zh.ngram");
    if (!with_ngram) config.laya.ngram = "";
    config.laya.threads = 2;
    return config;
}

// One key's word choice: 天气 after 今天的.
std::string key_pick(const cxxime::Config& config, bool* ran = nullptr) {
    cxxime::TranslationResult result = candidates("tian:qi", {"天启", "天气", "添置"}, "tianqi");
    const bool applied = cxxime::LayaRerank::instance().apply(config, "今天的", "tianqi", result);
    if (ran) *ran = applied;
    return result.entries.front().candidate.text;
}

std::string english_pick(const cxxime::Config& config) {
    std::vector<cxxime::EnglishWord> words(3);
    words[0].text = "goal";
    words[1].text = "go";
    words[2].text = "gone";
    cxxime::LayaRerank::instance().apply_english(config, "I would like to ", "go", words);
    return words[0].text;
}

void symlink_or_fail(const std::string& target, const std::string& link) {
    if (::symlink(target.c_str(), link.c_str()) != 0) {
        std::perror(link.c_str());
        std::exit(1);
    }
}

void test_relative(const std::string& resources) {
    auto& laya = cxxime::LayaRerank::instance();
    // A relative folder the resources do not have: failed, and nothing changes.
    {
        cxxime::Config config = shipped(false);
        config.laya.model_dir = "not here";
        laya.preload(config);
        CHECK(wait_until([&] { return laya.stats().model_failed; }, load_ms()));
        CHECK(!laya.stats().model_ready);
        bool ran = true;
        CHECK(key_pick(config, &ran) == "天启");
        CHECK(!ran);
    }
    // The shipped paths: the model and the n-gram from the resources.
    const bool with_ngram = !ngram_path().empty();
    const cxxime::Config config = shipped(with_ngram);
    const size_t mark = LogWatch::instance().mark();  // after the "not here" folder's line
    const bool loaded = wait_for_model([&] {
        laya.preload(config);
        return laya.stats().model_ready;
    }, mark);
    CHECK(loaded);
    if (!loaded) return;
    CHECK(!laya.stats().model_failed);
    CHECK(laya.stats().ngram_ready == with_ngram);
    CHECK(laya.has_next_words());
    bool ran = false;
    CHECK(key_pick(config, &ran) == "天气");
    CHECK(ran);
    const std::vector<std::string> next = laya.next_words(config, "今天天气", "zh", 5);
    CHECK(!next.empty());
    std::printf("  next words after 今天天气:");
    for (const auto& w : next) std::printf(" %s", w.c_str());
    std::printf("\n  English after \"I would like to\": %s\n", english_pick(config).c_str());
    CHECK(english_pick(config) == "go");
    // Issue #95, laya.promote_position 2: the engine's first word stays first, the model's pick
    // (天气) goes second, still starred.
    {
        cxxime::Config second = config;
        second.laya.promote_position = 2;
        cxxime::TranslationResult result = candidates("tian:qi", {"天启", "天气", "添置"}, "tianqi");
        CHECK(laya.apply(second, "今天的", "tianqi", result));
        CHECK(result.entries.size() == 3);
        if (result.entries.size() == 3) {
            CHECK(result.entries[0].candidate.text == "天启" && !result.entries[0].candidate.recommended);
            CHECK(result.entries[1].candidate.text == "天气" && result.entries[1].candidate.recommended);
            CHECK(result.entries[2].candidate.text == "添置");
        }
        // laya.rank off: the order is left as it is.
        cxxime::Config no_rank = config;
        no_rank.laya.rank = false;
        bool ran = true;
        CHECK(key_pick(no_rank, &ran) == "天启");
        CHECK(!ran);
    }
    (void)resources;
}

// Several threads on the loaded model at once: keys, next words, English words, and a thread whose
// configuration has the model off (apply leaves the order). Every answer as from one thread.
void test_threads() {
    const bool with_ngram = !ngram_path().empty();
    const cxxime::Config on = shipped(with_ngram);
    cxxime::Config off = on;
    off.laya.rank = false;
    off.laya.compose = false;
    off.laya.next_words = false;
    auto& laya = cxxime::LayaRerank::instance();
    const std::string key_ref = key_pick(on);
    const std::vector<std::string> next_ref = laya.next_words(on, "今天天气", "zh", 5);
    const std::string english_ref = english_pick(on);
    const int rounds = std::atoi(env("LAYA_MODEL_TEST_ROUNDS").empty() ? "20" : env("LAYA_MODEL_TEST_ROUNDS").c_str());
    std::atomic<int> wrong{0};
    std::vector<std::thread> threads;
    threads.emplace_back([&] {
        for (int i = 0; i < rounds * 5; ++i)
            if (key_pick(on) != key_ref) ++wrong;
    });
    threads.emplace_back([&] {
        for (int i = 0; i < rounds; ++i)
            if (laya.next_words(on, "今天天气", "zh", 5) != next_ref) ++wrong;
    });
    threads.emplace_back([&] {
        for (int i = 0; i < rounds * 5; ++i)
            if (english_pick(on) != english_ref) ++wrong;
    });
    threads.emplace_back([&] {
        for (int i = 0; i < rounds * 5; ++i) {
            bool ran = true;
            if (key_pick(off, &ran) != "天启" || ran) ++wrong;
            (void)laya.stats();
        }
    });
    for (auto& t : threads) t.join();
    CHECK(wrong.load() == 0);
    // Still loaded and the same after all that.
    CHECK(laya.stats().model_ready);
    CHECK(key_pick(on) == key_ref);
}

}  // namespace

int main() {
    LogWatch::instance().start();
    const std::string dir = model_dir();
    if (dir.empty()) return kSkipped;
    const std::string home = isolate_home("laya-rerank-home");
    // The app's resources: the model folder and the n-gram where the app has them.
    const std::string resources = make_temp_dir("laya-rerank-resources");
    symlink_or_fail(dir, resources + "/laya");
    const std::string ngram = ngram_path();
    if (!ngram.empty()) {
        ::mkdir((resources + "/ngram").c_str(), 0700);
        symlink_or_fail(ngram, resources + "/ngram/zh.ngram");
    }
    setenv("ZHIYI_RESOURCE_DIR", resources.c_str(), 1);
    part("relative paths from the resources", [&] { test_relative(resources); });
    if (cxxime::LayaRerank::instance().stats().model_ready) part("threads", test_threads);
    return finish("laya_model_rerank_test");
}
