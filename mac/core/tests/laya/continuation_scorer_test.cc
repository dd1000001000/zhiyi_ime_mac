// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The engine's side of the continuation model: SpanScorer (cxxime/pinyin_composer.h) in the
// composer, in sequential_compose and in the pinyin translator. No model: the scorers here answer
// from tables. The dictionary has a dozen characters and two words for qing tian san bu; one case has
// a small one of its own, for letters that read as three syllables or as four.

#include <cxxime/dict.h>
#include <cxxime/pinyin_composer.h>
#include <cxxime/pinyin_resource.h>
#include <cxxime/query_budget.h>
#include <cxxime/translator.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <map>
#include <memory>
#include <set>
#include <string>
#include <thread>
#include <tuple>
#include <utility>
#include <vector>

#include "laya_test_util.h"

namespace {

using cxxime::Candidate;
using cxxime::composed_word_score;
using cxxime::CompositionLimits;
using cxxime::CompositionPath;
using cxxime::CompositionStats;
using cxxime::QueryDeadline;
using cxxime::SequentialEdge;
using cxxime::SequentialPath;
using Syllables = std::vector<std::string>;
using Texts = std::vector<std::string>;

const std::string kInput = "qingtiansanbu";
const Syllables kSyllables = {"qing", "tian", "san", "bu"};
// What the dictionary alone composes first, and what the made-up models want instead: the rarest
// reading of every syllable.
const std::string kCommon = "晴天散步";
const std::string kWanted = "清甜伞布";

Texts characters(const std::string& text) {
    Texts out;
    for (std::size_t i = 0; i < text.size();) {
        const unsigned char lead = static_cast<unsigned char>(text[i]);
        const std::size_t n = lead >= 0xF0 ? 4 : lead >= 0xE0 ? 3 : lead >= 0xC0 ? 2 : 1;
        out.push_back(text.substr(i, n));
        i += n;
    }
    return out;
}

Texts texts_of(const std::vector<Candidate>& candidates) {
    Texts out;
    for (const Candidate& candidate : candidates) out.push_back(candidate.text);
    return out;
}

bool contains(const Texts& texts, const std::string& text) {
    return std::find(texts.begin(), texts.end(), text) != texts.end();
}

// The dictionary and the spellings, in the test's folder.
struct World {
    explicit World(const laya_test::TempDir& temp) : dict(cxxime::UserDictKind::PINYIN) {
        const std::vector<std::tuple<std::string, std::string, int>> words = {
            {"qing", "请", 9000},        {"qing", "清", 800},  {"qing", "晴", 400},
            {"tian", "天", 7000},        {"tian", "田", 600},  {"tian", "甜", 300},
            {"san", "三", 9000},         {"san", "散", 700},   {"san", "伞", 200},
            {"bu", "不", 9500},          {"bu", "步", 900},    {"bu", "布", 500},
            {"qing:tian", "晴天", 5000}, {"san:bu", "散步", 4000},
        };
        const std::string dict_path = temp.file("scorer.dict.bin");
        CHECK(cxxime::Dict::create_test_dict(dict_path, words));
        CHECK(dict.open_dict(dict_path));

        std::vector<std::tuple<std::string, std::string, int, float>> spellings;
        for (const std::string& syllable : kSyllables) {
            spellings.emplace_back(syllable, syllable, cxxime::kNormalSpelling, 0.0f);
        }
        const std::string spellings_path = temp.file("scorer.spellings.bin");
        CHECK(cxxime::SpellingsIndex::create_test_trie(spellings_path, spellings));
        resources = cxxime::PinyinResourceSet::create(
            "full", cxxime::PinyinSchemeKind::kFullPinyin, spellings_path);
        CHECK(resources != nullptr);
    }

    cxxime::Dict dict;
    std::shared_ptr<const cxxime::PinyinResourceSet> resources;
};

// A word-by-word model: ln P of a character at a syllable, from a table.
class TableScorer : public cxxime::SpanScorer {
public:
    // The characters of `wanted`, one a syllable, are likely (-0.1); any other has `other`.
    explicit TableScorer(const std::string& wanted = kWanted, double other = -10.0)
        : other_(other) {
        const Texts chars = characters(wanted);
        for (std::size_t slot = 0; slot < chars.size(); ++slot) likely[{slot, chars[slot]}] = -0.1;
    }

    bool prepare(const CompositionPath& path, const std::string& input) override {
        ++prepared;
        inputs.insert(input);
        if (prepare_time.count() > 0) std::this_thread::sleep_for(prepare_time);
        syllables_ = *path.syllables;
        return !refuse_first_syllable.count(syllables_.front()) && !refuse_all_paths;
    }
    bool score(const std::string& text, std::size_t start, std::size_t end,
               double& ln_p) const override {
        const Texts chars = characters(text);
        // A span of the path prepared last, one character a syllable.
        CHECK(start < end && end <= syllables_.size() && chars.size() == end - start);
        if (chars.size() != end - start) return false;
        ++asked;
        double sum = 0.0;
        for (std::size_t i = 0; i < chars.size(); ++i) {
            if (refused_characters.count(chars[i])) return false;
            const auto found = likely.find({start + i, chars[i]});
            if (found == likely.end() && only_likely) return false;
            sum += found == likely.end() ? other_ : found->second;
        }
        ln_p = sum;
        answered_ = true;
        return true;
    }
    double word_weight() const override { return weight; }
    std::size_t min_syllables() const override { return shortest; }
    bool scored() const override { return answered_ && discarded == 0; }
    void discard() override { ++discarded; }

    std::map<std::pair<std::size_t, std::string>, double> likely;
    std::set<std::string> refused_characters;
    std::set<std::string> refuse_first_syllable;
    bool refuse_all_paths = false;
    bool only_likely = false;
    double weight = 0.0;
    std::size_t shortest = 1;
    std::chrono::milliseconds prepare_time{0};
    int prepared = 0;
    mutable int asked = 0;
    int discarded = 0;
    std::set<std::string> inputs;

private:
    double other_;
    mutable bool answered_ = false;
    Syllables syllables_;
};

// A character-by-character model: ln P by the characters so far plus the next one.
class StepScorer : public cxxime::SpanScorer {
public:
    bool prepare(const CompositionPath&, const std::string&) override { return true; }
    bool score(const std::string&, std::size_t, std::size_t, double&) const override {
        ++word_calls;
        return false;
    }
    double word_weight() const override { return weight; }
    bool scored() const override { return !steps.empty(); }
    bool sequential() const override { return true; }
    bool step(const Texts& prefixes, std::size_t slot) override {
        if (step_time.count() > 0) std::this_thread::sleep_for(step_time);
        steps.push_back(prefixes);
        for (const std::string& prefix : prefixes) CHECK(characters(prefix).size() == slot);
        current_ = prefixes;
        return slot != fail_at;
    }
    bool char_ln_p(std::size_t prefix, const std::string& utf8_char, double& ln_p) const override {
        CHECK(prefix < current_.size());
        if (prefix >= current_.size() || unwritable.count(utf8_char)) return false;
        const auto found = table.find(current_[prefix] + utf8_char);
        ln_p = found == table.end() ? fallback : found->second;
        return true;
    }
    std::size_t beam_width() const override { return width; }

    std::map<std::string, double> table;
    std::set<std::string> unwritable;
    double fallback = -10.0;
    double weight = 0.0;
    std::size_t width = 16;
    std::size_t fail_at = static_cast<std::size_t>(-1);
    std::chrono::milliseconds step_time{0};
    std::vector<Texts> steps;  // the prefixes of every call
    mutable int word_calls = 0;

private:
    Texts current_;
};

// A syllable path the composer can read; keeps what CompositionPath points to.
struct Path {
    Path(const World& world, Syllables syllables_in, std::uint16_t rank_in = 0)
        : syllables(std::move(syllables_in)), rank(rank_in) {
        for (const std::string& syllable : syllables) {
            ids.push_back(world.dict.syllable_to_id(syllable));
            CHECK(ids.back() != UINT32_MAX);
        }
    }
    CompositionPath view() const {
        CompositionPath path;
        path.ids = &ids;
        path.syllables = &syllables;
        path.rank = rank;
        return path;
    }
    Syllables syllables;
    std::vector<std::uint32_t> ids;
    std::uint16_t rank;
};

CompositionLimits every_homophone() {
    CompositionLimits limits;
    limits.homophone_ratio = 0;
    limits.max_candidates_per_range = 8;
    limits.sentence_cutoff = 1e9;
    return limits;
}

std::vector<Candidate> compose(const World& world, const std::vector<CompositionPath>& paths,
                               cxxime::SpanScorer* scorer, CompositionStats* stats = nullptr,
                               const QueryDeadline& deadline = QueryDeadline{}) {
    CompositionStats local;
    const cxxime::PinyinComposer composer(world.dict);
    return composer.compose(kInput, paths, 5, deadline, every_homophone(),
                            stats ? *stats : local, scorer);
}

void sentence_follows_the_scorer(const World& world) {
    const Path path(world, kSyllables);

    const auto plain = compose(world, {path.view()}, nullptr);
    CHECK(!plain.empty() && plain.front().text == kCommon);

    TableScorer scorer;
    const auto scored = compose(world, {path.view()}, &scorer);
    CHECK(scorer.prepared == 1);
    CHECK(scorer.asked > 0);
    CHECK(scorer.inputs == std::set<std::string>{kInput});
    CHECK(!scored.empty());
    if (scored.empty()) return;
    const Candidate& best = scored.front();
    CHECK(best.text == kWanted);
    CHECK(best.composed_score == 4 * -100);  // four characters of ln -0.1, the words weigh 0
    CHECK(best.frequency == cxxime::sentence_frequency(best.composed_score));
    CHECK(best.origin == cxxime::CandidateOrigin::kComposed);
    CHECK(best.source == cxxime::CandidateSource::kPinyin);
    CHECK(best.code == kInput);
    CHECK(best.syllables == "qing:tian:san:bu");
    for (std::size_t i = 1; i < scored.size(); ++i) {
        CHECK(scored[i].composed_score <= scored[i - 1].composed_score);
    }
}

// A word weighs ln P of its characters plus word_weight times its dictionary score.
void the_words_keep_their_weight(const World& world) {
    const Path path(world, kSyllables);
    for (const double weight : {1.0, 0.5}) {
        TableScorer scorer("", -1.0);  // every character the same: the dictionary decides
        scorer.weight = weight;
        const auto scored = compose(world, {path.view()}, &scorer);
        CHECK(!scored.empty() && scored.front().text == kCommon);
        const auto edge = [&](int frequency) {
            return static_cast<std::int64_t>(std::llround(
                -2000.0 + weight * static_cast<double>(composed_word_score(frequency))));
        };
        CHECK(!scored.empty() && scored.front().composed_score == edge(5000) + edge(4000));
    }
}

void what_cannot_be_scored_is_left_out(const World& world) {
    const Path path(world, kSyllables);

    TableScorer no_sky;
    no_sky.refused_characters = {"天", "甜"};
    const auto without = compose(world, {path.view()}, &no_sky);
    CHECK(!without.empty());
    for (const Candidate& candidate : without) {
        CHECK(candidate.text.find("天") == std::string::npos);
        CHECK(candidate.text.find("甜") == std::string::npos);
        CHECK(candidate.text.find("田") != std::string::npos);  // what is left for tian
    }

    TableScorer nothing;
    nothing.only_likely = true;
    nothing.likely.clear();
    CompositionStats stats;
    CHECK(compose(world, {path.view()}, &nothing, &stats).empty());
    CHECK(nothing.asked > 0);
    CHECK(stats.span_candidate_count == 0);
}

void paths_the_scorer_cannot_prepare(const World& world) {
    const Path first(world, {"qing", "tian"}, 0);
    const Path second(world, {"san", "bu"}, 1);

    TableScorer one_path("", -1.0);
    one_path.refuse_first_syllable = {"qing"};
    CompositionStats stats;
    const auto composed = compose(world, {first.view(), second.view()}, &one_path, &stats);
    CHECK(one_path.prepared == 2);
    CHECK(!composed.empty());
    for (const Candidate& candidate : composed) CHECK(candidate.syllables == "san:bu");

    TableScorer none("", -1.0);
    none.refuse_all_paths = true;
    CHECK(compose(world, {first.view(), second.view()}, &none).empty());
    CHECK(none.prepared == 2);
    CHECK(none.asked == 0);
}

// The time a model takes in prepare() is not taken from the composer's deadline.
void a_slow_model_in_the_composer(const World& world) {
    const Path first(world, kSyllables, 0);
    const Path second(world, {"qing", "tian"}, 1);

    TableScorer slow;
    slow.prepare_time = std::chrono::milliseconds(300);
    const QueryDeadline deadline = QueryDeadline::from_now(200);
    CompositionStats stats;
    const auto composed = compose(world, {first.view(), second.view()}, &slow, &stats, deadline);
    CHECK(slow.prepared == 2);
    CHECK(!stats.deadline_exceeded);
    CHECK(!composed.empty());
    CHECK(deadline.expired());  // the caller's own deadline is left as it was

    TableScorer late;
    QueryDeadline past;
    past.enabled = true;
    past.expires_at = QueryDeadline::Clock::now() - std::chrono::milliseconds(1);
    CompositionStats late_stats;
    CHECK(compose(world, {first.view()}, &late, &late_stats, past).empty());
    CHECK(late.prepared == 0);
    CHECK(late_stats.deadline_exceeded);
}

// Two slots, two characters each; what is likely second depends on what came first.
struct TwoSlots {
    const std::string clear = "清", please = "请", sweet = "甜", sky = "天";
    std::vector<std::vector<SequentialEdge>> edges = {
        {{1, -10, &clear}, {1, -20, &please}},
        {{2, -30, &sweet}, {2, -40, &sky}},
    };
    static void fill(StepScorer& scorer) {
        scorer.table = {{"清", -1.0},   {"请", -0.5},   {"清甜", -0.1},
                        {"清天", -3.0}, {"请甜", -4.0}, {"请天", -2.0}};
    }
};

std::vector<SequentialPath> search(std::size_t slots,
                                   const std::vector<std::vector<SequentialEdge>>& edges,
                                   StepScorer& scorer, std::size_t max_results = 8,
                                   const std::vector<std::uint8_t>* joints = nullptr) {
    QueryDeadline deadline;
    bool hit = true;  // must be cleared
    const auto paths =
        cxxime::sequential_compose(slots, edges, joints, scorer, max_results, deadline, hit);
    CHECK(!hit);
    return paths;
}

std::string spelled(const SequentialPath& path,
                    const std::vector<std::vector<SequentialEdge>>& edges) {
    std::string text;
    for (const auto& [start, index] : path.edges) text += *edges[start][index].text;
    return text;
}

Texts spelled(const std::vector<SequentialPath>& paths,
              const std::vector<std::vector<SequentialEdge>>& edges) {
    Texts out;
    for (const SequentialPath& path : paths) out.push_back(spelled(path, edges));
    return out;
}

void a_character_at_a_time() {
    const TwoSlots two;
    StepScorer scorer;
    TwoSlots::fill(scorer);
    scorer.weight = 2.0;
    const auto paths = search(2, two.edges, scorer);
    CHECK(spelled(paths, two.edges) == (Texts{"清甜", "请天", "清天", "请甜"}));
    // One call a slot, with the paths kept, best first (请: -540, 清: -1020).
    CHECK(scorer.steps.size() == 2);
    CHECK(scorer.steps.size() == 2 && scorer.steps[0] == Texts{""});
    CHECK(scorer.steps.size() == 2 && scorer.steps[1] == (Texts{"请", "清"}));
    CHECK(scorer.word_calls == 0);
    if (!paths.empty()) {
        const SequentialPath& best = paths.front();
        CHECK(std::fabs(best.ln_p - (-1.1)) < 1e-12);
        CHECK(best.word_score == -40);
        CHECK(best.score == -1100 - 80);
        CHECK(best.edges == (std::vector<std::pair<std::uint16_t, std::uint32_t>>{{0, 0}, {1, 0}}));
    }

    // A beam of one commits to the better first character and misses the better sentence.
    StepScorer greedy;
    TwoSlots::fill(greedy);
    greedy.width = 1;
    CHECK(spelled(search(2, two.edges, greedy), two.edges) == Texts{"请天"});

    StepScorer limited;
    TwoSlots::fill(limited);
    CHECK(spelled(search(2, two.edges, limited, 2), two.edges) == (Texts{"清甜", "请天"}));

    StepScorer unable;
    TwoSlots::fill(unable);
    unable.unwritable = {"请"};
    CHECK(spelled(search(2, two.edges, unable), two.edges) == (Texts{"清甜", "清天"}));

    StepScorer failing;
    TwoSlots::fill(failing);
    failing.fail_at = 1;
    CHECK(search(2, two.edges, failing).empty());
    CHECK(failing.steps.size() == 2);

    StepScorer idle;
    CHECK(search(0, two.edges, idle).empty());
    CHECK(search(2, two.edges, idle, 0).empty());
    CHECK(idle.steps.empty());

    StepScorer short_of_words;  // nothing starts at the third slot
    CHECK(search(3, two.edges, short_of_words).empty());
}

void words_in_the_sequential_search() {
    const std::string sunny_day = "晴天", sunny = "晴", sky = "天", good = "好", longer = "晴天好啊";
    std::vector<std::vector<SequentialEdge>> edges = {
        {{2, -100, &sunny_day}, {1, -300, &sunny}},
        {{2, -300, &sky}},
        {{3, -50, &good}},
    };
    StepScorer scorer;
    scorer.fallback = -1.0;
    scorer.weight = 1.0;
    auto paths = search(3, edges, scorer);
    // The same characters at the same word boundary are one path: the better one.
    CHECK(paths.size() == 1);
    if (!paths.empty()) {
        const std::vector<std::pair<std::uint16_t, std::uint32_t>> taken = {{0, 0}, {2, 0}};
        CHECK(paths[0].edges == taken);
        CHECK(paths[0].word_score == -150);
        CHECK(paths[0].score == -3150);
    }
    // Inside a word and after one are different states, with the same characters.
    CHECK(scorer.steps.size() == 3 && scorer.steps[1] == (Texts{"晴", "晴"}));

    // Words that do not fit their span are not started.
    auto bad = edges;
    bad[0].push_back({1, 0, &sunny_day});  // two characters on one slot
    bad[0].push_back({0, 0, &sunny});      // ends where it starts
    bad[0].push_back({4, 0, &longer});     // ends past the last slot
    bad[0].push_back({1, 0, nullptr});
    StepScorer same;
    same.fallback = -1.0;
    same.weight = 1.0;
    const auto still = search(3, bad, same);
    CHECK(still.size() == 1 && still[0].score == -3150);

    // No word may start at an ambiguous joint; one that spans it is still taken.
    edges[0][0].score = -5000;
    StepScorer open;
    open.fallback = -1.0;
    open.weight = 1.0;
    paths = search(3, edges, open);
    CHECK(paths.size() == 1 && paths[0].edges.size() == 3);  // 晴 + 天 + 好
    const std::vector<std::uint8_t> joints = {0, 1, 0, 0};
    StepScorer closed;
    closed.fallback = -1.0;
    closed.weight = 1.0;
    paths = search(3, edges, closed, 8, &joints);
    CHECK(paths.size() == 1 && paths[0].edges.size() == 2);  // 晴天 + 好
}

void a_slow_model_in_the_sequential_search() {
    const TwoSlots two;
    StepScorer slow;
    TwoSlots::fill(slow);
    slow.step_time = std::chrono::milliseconds(300);
    QueryDeadline deadline = QueryDeadline::from_now(200);
    const auto before = deadline.expires_at;
    bool hit = false;
    const auto paths = cxxime::sequential_compose(2, two.edges, nullptr, slow, 8, deadline, hit);
    CHECK(!hit);
    CHECK(paths.size() == 4);
    CHECK(deadline.expires_at - before >= std::chrono::milliseconds(600));

    StepScorer late;
    QueryDeadline past;
    past.enabled = true;
    past.expires_at = QueryDeadline::Clock::now() - std::chrono::milliseconds(1);
    CHECK(cxxime::sequential_compose(2, two.edges, nullptr, late, 8, past, hit).empty());
    CHECK(hit);
    CHECK(late.steps.empty());
}

void a_sequential_model_in_the_composer(const World& world) {
    const Path path(world, kSyllables);
    StepScorer scorer;
    std::string prefix;
    for (const std::string& c : characters(kWanted)) {
        prefix += c;
        scorer.table[prefix] = -0.1;
    }
    const auto composed = compose(world, {path.view()}, &scorer);
    CHECK(scorer.word_calls == 0);  // score() is the other kind's
    CHECK(scorer.steps.size() == 4);
    CHECK(!composed.empty() && composed.front().text == kWanted);
    CHECK(!composed.empty() && composed.front().composed_score == -400);
    CHECK(!composed.empty() &&
          composed.front().origin == cxxime::CandidateOrigin::kComposed);

    // A sentence of one word is the dictionary's own candidate, not a composed one.
    const Path two(world, {"qing", "tian"});
    StepScorer sure;
    sure.table = {{"晴", -0.1}, {"晴天", -0.1}};
    sure.weight = 1.0;
    const auto short_ones = compose(world, {two.view()}, &sure);
    CHECK(!short_ones.empty());
    CHECK(!contains(texts_of(short_ones), "晴天"));

    // A composed score stays below zero, even for a model that is certain of everything.
    StepScorer certain;
    certain.fallback = 0.0;
    const auto zero = compose(world, {two.view()}, &certain);
    CHECK(!zero.empty());
    for (const Candidate& candidate : zero) CHECK(candidate.composed_score == -1);
}

std::unique_ptr<cxxime::PinyinTranslator> translator(World& world) {
    auto made = std::make_unique<cxxime::PinyinTranslator>();
    made->set_dict(&world.dict);
    made->bind_pinyin(world.resources, cxxime::PinyinQueryPolicy{});
    return made;
}

std::vector<Candidate> page(cxxime::PinyinTranslator& translator, cxxime::SpanScorer* scorer,
                            const std::string& input = kInput,
                            const cxxime::QueryBudget* budget = nullptr) {
    cxxime::PinyinTranslator::PageOptions options;
    options.span_scorer = scorer;
    const auto result = translator.translate_page(input, 0, 9, nullptr, budget, nullptr, -1, false, options);
    return result.candidates;
}

void the_translator_takes_the_models_sentences(World& world) {
    const auto plain = page(*translator(world), nullptr);
    CHECK(!plain.empty() && plain.front().text == kCommon);

    TableScorer scorer;
    const auto scored = page(*translator(world), &scorer);
    CHECK(!scored.empty() && scored.front().text == kWanted);
    CHECK(scorer.scored());
    CHECK(scorer.discarded == 0);
    // It composed enough (eight of them), so none of the dictionary's own are added.
    CHECK(scored.size() == 8);
    CHECK(!contains(texts_of(scored), kCommon));
}

void short_input_is_not_the_models(World& world) {
    TableScorer scorer;
    scorer.shortest = 4;
    const auto two_syllables = page(*translator(world), &scorer, "qingtian");
    CHECK(scorer.prepared == 0);
    CHECK(scorer.asked == 0);
    CHECK(!scorer.scored());
    CHECK(scorer.discarded == 0);
    CHECK(texts_of(two_syllables) == texts_of(page(*translator(world), nullptr, "qingtian")));
    CHECK(!two_syllables.empty() && two_syllables.front().text == "晴天");

    page(*translator(world), &scorer);  // four syllables: long enough
    CHECK(scorer.prepared == 1);

    TableScorer longer;
    longer.shortest = 5;
    CHECK(texts_of(page(*translator(world), &longer)) ==
          texts_of(page(*translator(world), nullptr)));
    CHECK(longer.prepared == 0);
}

// "liangchapu" is liang:cha:pu, or less plausibly li:ang:cha:pu. A model that starts at four
// syllables stays out: the first reading decides, not the longest one.
void a_longer_second_reading_is_not_enough(const laya_test::TempDir& temp) {
    const std::vector<std::tuple<std::string, std::string, int>> words = {
        {"liang", "凉", 3000},      {"li", "里", 8000},       {"ang", "昂", 200},
        {"cha", "茶", 4000},        {"cha", "查", 3000},      {"cha", "差", 2000},
        {"pu", "铺", 1500},         {"pu", "普", 1000},       {"liang:cha", "凉茶", 5000},
        {"li:ang", "里昂", 2500},
    };
    cxxime::Dict dict(cxxime::UserDictKind::PINYIN);
    const std::string dict_path = temp.file("readings.dict.bin");
    CHECK(cxxime::Dict::create_test_dict(dict_path, words));
    CHECK(dict.open_dict(dict_path));

    std::vector<std::tuple<std::string, std::string, int, float>> spellings;
    for (const char* syllable : {"liang", "li", "ang", "cha", "pu"}) {
        spellings.emplace_back(syllable, syllable, cxxime::kNormalSpelling, 0.0f);
    }
    const std::string spellings_path = temp.file("readings.spellings.bin");
    CHECK(cxxime::SpellingsIndex::create_test_trie(spellings_path, spellings));

    cxxime::PinyinTranslator translator;
    translator.set_dict(&dict);
    translator.bind_pinyin(cxxime::PinyinResourceSet::create(
                               "full", cxxime::PinyinSchemeKind::kFullPinyin, spellings_path),
                           cxxime::PinyinQueryPolicy{});
    const std::string input = "liangchapu";

    // As the real model, this one reads no path of the shorter reading.
    TableScorer scorer("", -1.0);
    scorer.shortest = 4;
    scorer.refuse_first_syllable = {"liang"};
    const Texts texts = texts_of(page(translator, &scorer, input));
    CHECK(scorer.prepared == 0);
    CHECK(scorer.asked == 0);
    CHECK(scorer.discarded == 0);
    CHECK(contains(texts, "凉茶铺"));

    // From three syllables on it is asked, about both readings. The longer one alone gives it
    // enough sentences for the page, and the shorter reading's are gone.
    scorer.shortest = 3;
    const Texts scored = texts_of(page(translator, &scorer, input));
    CHECK(scorer.prepared == 2);
    CHECK(contains(scored, "里昂茶铺"));
    CHECK(!contains(scored, "凉茶铺"));
}

// A model that gives nothing (not ready, or it scores no word): the composer's own sentences.
void an_empty_model(World& world) {
    const Texts plain = texts_of(page(*translator(world), nullptr));
    CHECK(plain.size() > 1);

    TableScorer not_ready;
    not_ready.refuse_all_paths = true;
    CHECK(texts_of(page(*translator(world), &not_ready)) == plain);
    CHECK(not_ready.prepared == 1);
    CHECK(not_ready.discarded == 1);
    CHECK(!not_ready.scored());

    TableScorer no_words;
    no_words.only_likely = true;
    no_words.likely.clear();
    CHECK(texts_of(page(*translator(world), &no_words)) == plain);
    CHECK(no_words.asked > 0);
    CHECK(no_words.discarded == 1);

    StepScorer broken;
    broken.fail_at = 0;
    CHECK(texts_of(page(*translator(world), &broken)) == plain);
    CHECK(broken.steps.size() == 1);
}

void a_few_sentences_are_filled_up(World& world) {
    const auto plain = page(*translator(world), nullptr);

    TableScorer two;  // 清甜伞布, and 散 as a poorer third character
    two.likely[{2, "散"}] = -0.5;
    two.only_likely = true;
    const auto filled = page(*translator(world), &two);
    CHECK(two.discarded == 0);
    CHECK(two.scored());
    CHECK(filled.size() > 2);
    if (filled.size() <= 2) return;
    CHECK(filled[0].text == kWanted);
    CHECK(filled[1].text == "清甜散布");
    CHECK(filled[2].text == plain.front().text);  // then the dictionary's, in their order
    const Texts texts = texts_of(filled);
    CHECK(std::set<std::string>(texts.begin(), texts.end()).size() == texts.size());
    for (std::size_t i = 1; i < filled.size(); ++i) {
        CHECK(filled[i].frequency < filled[i - 1].frequency);
    }
}

void a_slow_model_in_the_translator(World& world) {
    cxxime::QueryBudget budget = cxxime::make_budget(static_cast<int>(kInput.size()), 9);
    budget.deadline = QueryDeadline::from_now(500);
    TableScorer slow;
    slow.prepare_time = std::chrono::milliseconds(700);
    const auto scored = page(*translator(world), &slow, kInput, &budget);
    CHECK(slow.discarded == 0);
    CHECK(!scored.empty() && scored.front().text == kWanted);
}

// A page made with a scorer depends on its context: not cached, and not served from the cache.
void pages_with_a_scorer_are_not_cached(World& world) {
    const auto keeper = translator(world);
    TableScorer scorer;
    const auto with_first = page(*keeper, &scorer);
    const auto without = page(*keeper, nullptr);
    CHECK(!with_first.empty() && with_first.front().text == kWanted);
    CHECK(!without.empty() && without.front().text == kCommon);

    TableScorer other("请田三不");
    const auto after_plain = page(*keeper, &other);
    CHECK(other.prepared == 1);
    CHECK(!after_plain.empty() && after_plain.front().text == "请田三不");
    CHECK(texts_of(page(*keeper, nullptr)) == texts_of(without));
}

void a_requests_scorer_lasts_for_the_call(World& world) {
    const auto keeper = translator(world);
    TableScorer scorer;
    cxxime::TranslationRequest request;
    request.input = kInput;
    request.page_size = 9;
    request.span_scorer = &scorer;
    const auto result = keeper->translate(request);
    CHECK(!result.entries.empty() && result.entries.front().candidate.text == kWanted);
    CHECK(scorer.prepared == 1);

    const auto next = keeper->translate_page(kInput);
    CHECK(scorer.prepared == 1);
    CHECK(!next.candidates.empty() && next.candidates.front().text == kCommon);
}

}  // namespace

int main() {
    const laya_test::TempDir temp("laya-scorer");
    World world(temp);
    const char* const name = "laya_continuation_scorer_test";
    if (laya_test::failures().load() != 0) return laya_test::finish(name);

    laya_test::guarded("decides", [&] { sentence_follows_the_scorer(world); });
    laya_test::guarded("word_weight", [&] { the_words_keep_their_weight(world); });
    laya_test::guarded("unscorable", [&] { what_cannot_be_scored_is_left_out(world); });
    laya_test::guarded("unprepared", [&] { paths_the_scorer_cannot_prepare(world); });
    laya_test::guarded("slow_composer", [&] { a_slow_model_in_the_composer(world); });
    laya_test::guarded("sequential", a_character_at_a_time);
    laya_test::guarded("sequential_words", words_in_the_sequential_search);
    laya_test::guarded("slow_sequential", a_slow_model_in_the_sequential_search);
    laya_test::guarded("sequential_composer", [&] { a_sequential_model_in_the_composer(world); });
    laya_test::guarded("translator", [&] { the_translator_takes_the_models_sentences(world); });
    laya_test::guarded("short_input", [&] { short_input_is_not_the_models(world); });
    laya_test::guarded("longer_second_reading",
                       [&] { a_longer_second_reading_is_not_enough(temp); });
    laya_test::guarded("empty_model", [&] { an_empty_model(world); });
    laya_test::guarded("filled_up", [&] { a_few_sentences_are_filled_up(world); });
    laya_test::guarded("slow_translator", [&] { a_slow_model_in_the_translator(world); });
    laya_test::guarded("not_cached", [&] { pages_with_a_scorer_are_not_cached(world); });
    laya_test::guarded("request_scorer", [&] { a_requests_scorer_lasts_for_the_call(world); });
    return laya_test::finish(name);
}
