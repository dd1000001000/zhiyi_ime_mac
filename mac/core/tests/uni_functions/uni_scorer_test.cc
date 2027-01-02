// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// 高级选词 and 高级联想 (server/src/uni_scorer.h, next_words_scored.h) with a model that writes down what it is asked and
// answers on a thread of its own, and in the engine whose pick a page shows when a rank plugin is chosen too.

#include <atomic>
#include <chrono>
#include <cmath>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <tuple>
#include <vector>

#include <cxxime/config.h>
#include <cxxime/dict.h>
#include <cxxime/engine.h>
#include <cxxime/plugin_rank.h>
#include <cxxime/spellings_index.h>
#include <cxxime/steady_text.h>
#include <zhiyi/plugin.h>
#include <zhiyi/vk_codes.h>

#include "next_words_scored.h"
#include "support.h"
#include "uni_scorer.h"
#include "world_support.h"

// In place of platform/macos/plugin.cc: a rank plugin counts as chosen in this program, which is not signed as the
// input method is. None is started.
namespace zhiyi {
namespace platform {
bool is_plugin_process(int) { return false; }
std::string plugin_guard_path() { return {}; }
PluginBarrier plugin_barrier() { return PluginBarrier::kNone; }
const char* plugin_barrier_name(PluginBarrier) { return ""; }
}  // namespace platform
}  // namespace zhiyi

namespace {

using cxxime::PluginRankAnswer;
using cxxime::PluginRankQuery;
using std::chrono::milliseconds;
namespace uni = cxxime::uni;
using Clock = UniScorer::Clock;
using Words = std::vector<std::string>;

PluginRankQuery question(const std::string& scheme, const std::string& context, const std::string& input, const Words& words) {
    PluginRankQuery query;
    query.scheme = scheme;
    query.context = context;
    query.input = input;
    for (const std::string& word : words) query.candidates.push_back({word, false});
    return query;
}
Clock::time_point in(int ms) { return Clock::now() + milliseconds(ms); }

// The later a word stands, the better it likes it.
struct FakeModel {
    struct Question {
        uni::Lora lora;
        uni::Prompt prompt;
        Words candidates;
    };
    std::atomic<bool> ready{true};
    std::atomic<int> delay_ms{0};
    std::atomic<uni::Status> status{uni::Status::kOk};
    std::mutex mutex;
    std::vector<Question> questions;
    std::vector<std::thread> threads;

    ~FakeModel() {
        for (std::thread& thread : threads) thread.join();
    }
    ScoreModel model() {
        ScoreModel out;
        out.ready = [this] { return ready.load(); };
        out.score = [this](const cxxime::Config&, uni::Lora lora, uni::Prompt prompt, Words candidates, int,
                           std::function<void(uni::Scores)> done) {
            uni::Scores scores;
            scores.status = status;
            if (scores.status == uni::Status::kOk) {
                for (std::size_t i = 0; i < candidates.size(); ++i) scores.ln_p.push_back(20.0 * static_cast<double>(i));
            }
            std::lock_guard<std::mutex> lock(mutex);
            questions.push_back({lora, std::move(prompt), std::move(candidates)});
            threads.emplace_back([delay = delay_ms.load(), scores = std::move(scores), done = std::move(done)] {
                std::this_thread::sleep_for(milliseconds(delay));
                done(scores);
            });
            return true;
        };
        return out;
    }
    std::vector<Question> asked() {
        std::lock_guard<std::mutex> lock(mutex);
        return questions;
    }
};

struct Desk {
    UniScorer scorer;
    FakeModel fake;  // after the scorer: its answers may come while it ends
    std::shared_ptr<cxxime::Config> config = std::make_shared<cxxime::Config>();

    explicit Desk(uni::Lora lora) : scorer(lora) {
        config->uni.enable = config->uni.choice.enable = config->uni.predict.enable = true;
        config->uni.device = "cpu";
        scorer.set_model(fake.model());
        scorer.follow(config);
    }
};

void test_prompts() {
    CHECK(uni::build_prompt(choice_prompt(question("pinyin", "", "gong yuan", {}), {"我们去😀", {}})) ==
          "<|file_sep|>简体拼音<|fim_suffix|>我们去😀<|fim_prefix|>gong yuan<|fim_middle|>");
    // Traditional in the forms the model learned; needs data/opencc.
    PluginRankQuery next = question("zhuyin", "", "", {});
    next.after = "爲什麼";
    CHECK(uni::build_prompt(next_prompt(next, {"家裏", {}})) ==
          "<|file_sep|>繁體注音<|fim_suffix|>家裡<|quad_start|>為什麼<|fim_prefix|><|fim_middle|>");
    // Whole characters, an emoji one of them.
    CHECK(cxxime::last_characters("一二😀三", 2) == "😀三");
    CHECK(cxxime::last_characters("一", 5) == "一");
    CHECK(cxxime::last_characters("一", 0).empty());
    std::string start;
    CHECK(cxxime::steady_text("😀一二三", 3, &start) == "一二三");
}

void test_asks_once_and_keeps_the_answer() {
    Desk desk(uni::Lora::kChoice);
    const PluginRankQuery query = question("pinyin", "前文", "shi", {"是", "事", "市"});
    CHECK(desk.scorer.active() && !desk.scorer.cached(query));
    const auto answer = desk.scorer.ask(query, in(5000));
    CHECK(answer && answer->scores.size() == 3 && answer->scores[2] && *answer->scores[2] > *answer->scores[0]);
    CHECK(desk.scorer.cached(query).has_value());
    desk.scorer.ask(query, in(5000));
    CHECK(desk.fake.asked().size() == 1);
    CHECK(desk.fake.asked()[0].lora == uni::Lora::kChoice && desk.fake.asked()[0].prompt.before == "前文");
    // Another text, and other settings: asked anew.
    CHECK(!desk.scorer.cached(question("pinyin", "别的", "shi", {"是", "事", "市"})));
    auto other = std::make_shared<cxxime::Config>(*desk.config);
    other->uni.device = "metal";
    desk.scorer.follow(other);
    CHECK(!desk.scorer.cached(query));
    other = std::make_shared<cxxime::Config>(*other);
    other->uni.choice.enable = false;
    desk.scorer.follow(other);
    CHECK(!desk.scorer.active());
}

void test_late_and_failed() {
    Desk desk(uni::Lora::kChoice);
    desk.fake.delay_ms = 200;
    const PluginRankQuery query = question("pinyin", "", "shi", {"是", "事"});
    CHECK(!desk.scorer.ask(query, in(10)));
    CHECK(world_support::wait_for([&] { return desk.scorer.cached(query).has_value(); }, 5000));  // kept for the next time
    desk.fake.delay_ms = 0;
    desk.fake.status = uni::Status::kUnavailable;
    CHECK(!desk.scorer.ask(question("pinyin", "", "ta", {"他", "她"}), in(5000)));
    CHECK(!desk.scorer.active());  // left alone for a while
}

// Proposes a, b, c with 0.5, 0.3, 0.2.
struct Source : cxxime::NextWordsProvider {
    cxxime::ModelProviderInfo info(const cxxime::Config&) const override { return {}; }
    bool available(bool, const cxxime::Config&) const override { return true; }
    std::optional<Words> words(const cxxime::NextWordsAsk& ask) override {
        if (ask.pool) {
            for (const auto& [text, p] : {std::pair<const char*, double>{"a", 0.5}, {"b", 0.3}, {"c", 0.2}}) {
                ask.pool->push_back({text, cxxime::Score(std::log(p)), false});
            }
        }
        return Words{"a", "b", "c"};
    }
};

Words page(Desk& desk, int wait_ms, bool with_second = true) {
    Source source;
    const PluginRankQuery second = question("pinyin", "前文", "", {});
    cxxime::NextWordsAsk ask;
    ask.lang = "zh";
    ask.count = 7;
    ask.config = desk.config.get();
    long long source_ms = -1;
    const Words words = scored_next_words({&source}, ask, desk.scorer, with_second ? &second : nullptr, in(wait_ms), &source_ms);
    CHECK(source_ms >= 0);
    return words;
}

void test_next_words() {
    {
        Desk desk(uni::Lora::kPredict);
        CHECK((page(desk, 5000) == Words{"c", "a", "b"}));
        CHECK(desk.fake.asked().size() == 1 && desk.fake.asked()[0].candidates == (Words{"a", "b", "c"}));
        CHECK(page(desk, 5000, false).front() == "a");  // 高级联想 is not used here
    }
    {
        Desk desk(uni::Lora::kPredict);  // too late: the page of the source
        desk.fake.delay_ms = 300;
        CHECK((page(desk, 20) == Words{"a", "b", "c"}));
    }
    {
        Desk desk(uni::Lora::kPredict);  // not loaded: not waited for, but it is asked, which loads it
        desk.fake.ready = false;
        desk.fake.delay_ms = 1000;
        const auto from = Clock::now();
        CHECK((page(desk, 5000) == Words{"a", "b", "c"}));
        CHECK(Clock::now() - from < milliseconds(900));
        CHECK(desk.fake.asked().size() == 1);
    }
}

// ---- whose pick it is ----

struct Ranker : cxxime::PluginRanker {
    std::function<std::optional<double>(const std::string&)> score;  // empty: no answer yet
    bool active() const override { return true; }
    std::optional<PluginRankAnswer> cached(const PluginRankQuery& query) override {
        if (!score) return std::nullopt;
        PluginRankAnswer answer;
        for (const auto& candidate : query.candidates) answer.scores.push_back(score(candidate.text));
        return answer;
    }
};

struct Typing {
    const std::string folder = world_support::root() + "/engine-" + std::to_string(++world_support::world_count());
    std::shared_ptr<cxxime::Dict> dict = std::make_shared<cxxime::Dict>(cxxime::UserDictKind::PINYIN);
    cxxime::Engine engine;
    Ranker plugin, choice;

    Typing() {
        CHECK(cxxime::Dict::create_test_dict(folder + ".dict", {{"kao", "考", 900}, {"kao", "靠", 800}, {"kao", "烤", 700}}));
        CHECK(dict->open_dict(folder + ".dict"));
        CHECK(cxxime::SpellingsIndex::create_test_trie(folder + ".spellings", {{"kao", "kao", cxxime::kNormalSpelling, 0.0f}}));
        cxxime::Config config;
        config.plugins.enable = true;
        config.plugins.rank = "ranker";
        config.uni.enable = config.uni.choice.enable = true;
        config.uni.device = "cpu";
        config.emoji_candidates = false;
        config.english.mixed_in_chinese = false;
        CHECK(engine.initialize(cxxime::EngineRuntimeState::create(
            config, dict, nullptr,
            cxxime::PinyinResourceSet::create("full_pinyin", cxxime::PinyinSchemeKind::kFullPinyin, folder + ".spellings"))));
        engine.set_query_deadline_ms(0);
        engine.set_plugin_ranker(&plugin);
        engine.set_choice_scorer(&choice);
        engine.set_text_before_caret("我们去");  // 1.9.5: 高级选词 is asked nothing without a text before
    }
    ~Typing() { engine.finalize(); }
    const cxxime::Candidate& first() {
        engine.clear();
        for (const char letter : {'K', 'A', 'O'}) {
            cxxime::KeyEvent event;
            event.keycode = static_cast<std::uint32_t>(letter);
            engine.process_key(event);
        }
        CHECK(!engine.context().translation().entries.empty());
        return engine.context().translation().entries.front().candidate;
    }
};

void test_the_plugin_gets_only_its_own_picks() {
    const auto likes = [](const std::string& word) {
        return [word](const std::string& text) { return std::optional<double>(text == word ? 5.0 : 0.0); };
    };
    const auto none = [](const std::string&) { return std::optional<double>(); };
    {
        Typing typing;  // the plugin has not answered
        typing.choice.score = likes("烤");
        CHECK(typing.first().text == "烤" && typing.first().recommended_by == cxxime::RecommendedBy::kRule);
        CHECK(typing.first().recommended_by == cxxime::RecommendedBy::kRule);  // the same page again
    }
    {
        Typing typing;  // it answered, without an opinion on any
        typing.plugin.score = none;
        typing.choice.score = likes("烤");
        CHECK(typing.first().text == "烤" && typing.first().recommended_by == cxxime::RecommendedBy::kRule);
    }
    {
        Typing typing;  // both
        typing.plugin.score = likes("靠");
        typing.choice.score = [](const std::string&) { return std::optional<double>(0.0); };
        CHECK(typing.first().text == "靠" && typing.first().recommended_by == cxxime::RecommendedBy::kPluginRank);
    }
    {
        Typing typing;  // the plugin alone
        typing.plugin.score = likes("靠");
        typing.choice.score = nullptr;
        CHECK(typing.first().text == "靠" && typing.first().recommended_by == cxxime::RecommendedBy::kPluginRank);
    }
}

}  // namespace

int main(int argc, char** argv) {
    if (const int skipped = world_support::init_world_tests("zhiyi-uni-scorer-test")) return skipped;
    test_support::start_watchdog(120, "uni_scorer_test");
    const uni_functions::Case cases[] = {
        {"prompts", test_prompts},
        {"asks_once_and_keeps_the_answer", test_asks_once_and_keeps_the_answer},
        {"late_and_failed", test_late_and_failed},
        {"next_words", test_next_words},
        {"the_plugin_gets_only_its_own_picks", test_the_plugin_gets_only_its_own_picks},
    };
    const int result = uni_functions::run_cases(cases, argc, argv);
    test_support::remove_tree(world_support::root());
    return result;
}
