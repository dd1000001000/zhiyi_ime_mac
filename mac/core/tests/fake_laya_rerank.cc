// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A test-only LayaRerank (see fake_laya_rerank.h for what it does). It defines every member the
// engine's stub (engine/src/laya_rerank_stub.cc) defines, so that the linker never has a reason
// to take the stub out of cxxime-engine: one LayaRerank::instance in the executable. Only test
// executables list this file; the shell and the other tests link the stub. If the stub ever gets
// a method this file lacks, the link of a test that uses the fake fails with a duplicate symbol,
// not silently: fake_laya_link_check.cmake also counts the symbol with nm.

#include "fake_laya_rerank.h"

#include <algorithm>
#include <cstddef>
#include <memory>
#include <mutex>
#include <set>
#include <utility>

#include <cxxime/config.h>
#include <cxxime/english_lexicon.h>
#include <cxxime/pinyin_composer.h>
#include <cxxime/steady_text.h>
#include <cxxime/translation_result.h>

namespace fake_laya {
namespace {

struct State {
    std::mutex mutex;
    Counters counters;
    bool background = false;
    bool model_ready = true;
    std::set<std::string> cache;
    std::vector<std::string> computed;
    std::function<void(const cxxime::ContinuationWork&)> compute_hook;
    bool has_decoder = false;
    std::vector<std::string> chinese;
    std::vector<std::string> english;
    std::function<void(const std::string&, const std::string&)> next_words_hook;
    std::vector<std::string> contexts;
};

State& state() {
    static State instance;
    return instance;
}

std::string join(const std::vector<std::string>& syllables) {
    std::string out;
    for (const std::string& syllable : syllables) {
        if (!out.empty()) out += ':';
        out += syllable;
    }
    return out;
}

std::size_t utf8_length(const std::string& text) {
    std::size_t count = 0;
    for (const char c : text) count += (static_cast<unsigned char>(c) & 0xC0) != 0x80 ? 1 : 0;
    return count;
}

// The composer's lattice scorer of the fake model.
class FakeScorer : public cxxime::SpanScorer {
public:
    FakeScorer(std::string context, bool background, double weight, std::size_t min_syllables)
        : context_(std::move(context)),
          background_(background),
          weight_(weight),
          min_syllables_(min_syllables) {}

    bool prepare(const cxxime::CompositionPath& path, const std::string&) override {
        current_ = false;
        if (!path.syllables || path.syllables->size() < min_syllables_) return false;
        const std::string key = context_ + '\x1f' + join(*path.syllables);
        State& s = state();
        std::lock_guard<std::mutex> lock(s.mutex);
        if (s.cache.count(key)) {
            ++s.counters.prepare_cached;
        } else if (background_) {
            ++s.counters.prepare_missing;
            if (missing_set_.insert(key).second) missing_.push_back(key);
            return false;
        } else {
            ++s.counters.prepare_inline;
            s.cache.insert(key);
        }
        current_ = true;
        scored_ = true;
        return true;
    }

    bool score(const std::string& text, std::size_t start, std::size_t end,
               double& ln_p) const override {
        if (!current_ || start >= end || utf8_length(text) != end - start) return false;
        ln_p = -1.0 * static_cast<double>(end - start);
        return true;
    }

    double word_weight() const override { return weight_; }
    std::size_t min_syllables() const override { return min_syllables_; }
    bool scored() const override { return scored_; }
    void discard() override { scored_ = false; }

    std::shared_ptr<const cxxime::ContinuationWork> take_work() {
        if (missing_.empty()) return nullptr;
        auto work = std::make_shared<cxxime::ContinuationWork>();
        work->context = context_;
        work->keys = std::move(missing_);
        missing_.clear();
        missing_set_.clear();
        return work;
    }

private:
    std::string context_;
    bool background_;
    double weight_;
    std::size_t min_syllables_;
    bool current_ = false;
    bool scored_ = false;
    std::vector<std::string> missing_;
    std::set<std::string> missing_set_;
};

}  // namespace

bool linked() { return true; }

void reset() {
    State& s = state();
    std::lock_guard<std::mutex> lock(s.mutex);
    s.counters = Counters();
    s.background = false;
    s.model_ready = true;
    s.cache.clear();
    s.computed.clear();
    s.compute_hook = nullptr;
    s.has_decoder = false;
    s.chinese.clear();
    s.english.clear();
    s.next_words_hook = nullptr;
    s.contexts.clear();
}

Counters counters() {
    State& s = state();
    std::lock_guard<std::mutex> lock(s.mutex);
    return s.counters;
}

bool background() {
    State& s = state();
    std::lock_guard<std::mutex> lock(s.mutex);
    return s.background;
}

void set_model_ready(bool ready) {
    State& s = state();
    std::lock_guard<std::mutex> lock(s.mutex);
    s.model_ready = ready;
}

void set_compute_hook(std::function<void(const cxxime::ContinuationWork&)> hook) {
    State& s = state();
    std::lock_guard<std::mutex> lock(s.mutex);
    s.compute_hook = std::move(hook);
}

std::vector<std::string> computed_keys() {
    State& s = state();
    std::lock_guard<std::mutex> lock(s.mutex);
    return s.computed;
}

bool cached(const std::string& key) {
    State& s = state();
    std::lock_guard<std::mutex> lock(s.mutex);
    return s.cache.count(key) != 0;
}

void set_next_words(bool has_decoder, std::vector<std::string> chinese,
                    std::vector<std::string> english) {
    State& s = state();
    std::lock_guard<std::mutex> lock(s.mutex);
    s.has_decoder = has_decoder;
    s.chinese = std::move(chinese);
    s.english = std::move(english);
}

void set_next_words_hook(std::function<void(const std::string&, const std::string&)> hook) {
    State& s = state();
    std::lock_guard<std::mutex> lock(s.mutex);
    s.next_words_hook = std::move(hook);
}

std::vector<std::string> next_words_contexts() {
    State& s = state();
    std::lock_guard<std::mutex> lock(s.mutex);
    return s.contexts;
}

}  // namespace fake_laya

namespace cxxime {

LayaRerank& LayaRerank::instance() {
    static LayaRerank rerank;
    return rerank;
}

bool LayaRerank::apply(const Config&, const std::string& context, const std::string&,
                       TranslationResult& result, const std::string&,
                       const LayaApplyOptions& options) {
    auto& s = fake_laya::state();
    {
        std::lock_guard<std::mutex> lock(s.mutex);
        ++s.counters.applies;
        if (options.lattice_scored) ++s.counters.applies_lattice;
    }
    if (options.context_read) *options.context_read = last_characters(context, fake_laya::kReadCharacters);
    if (!options.lattice_scored || result.entries.size() < 2) return false;
    std::swap(result.entries[0], result.entries[1]);
    result.entries[0].candidate.recommended = true;
    return true;
}

bool LayaRerank::promote_model_sentence(const Config&, const std::string&, TranslationResult&,
                                        SpanScorer&, const std::function<bool(const Candidate&)>&) {
    return false;
}

std::unique_ptr<SpanScorer> LayaRerank::span_scorer(const Config& config,
                                                    const std::string& context, char,
                                                    const LayaTyped&) {
    if (!config.laya.continuation || !laya_needs(config).sentences) return nullptr;  // as the real one
    auto& s = fake_laya::state();
    bool background = false;
    {
        std::lock_guard<std::mutex> lock(s.mutex);
        ++s.counters.span_scorers;
        background = s.background;
    }
    return std::make_unique<fake_laya::FakeScorer>(
        context, background, config.laya.continuation_weight,
        static_cast<std::size_t>((std::max)(1, config.laya.continuation_min_syllables)));
}

bool LayaRerank::prepare_sentences(const Config&, const std::string&, const std::string&,
                                   const TranslationResult&, SpanScorer&, const FuzzyPinyin*) {
    return false;
}

bool LayaRerank::apply_english(const Config& config, const std::string& context, const std::string&,
                               std::vector<EnglishWord>& words, bool, const SecondScores& second_scores,
                               std::string* context_read) {
    if (context_read && laya_needs(config).words) *context_read = last_characters(context, fake_laya::kReadCharacters);
    if (second_scores && words.size() >= 2) {
        std::vector<std::string> texts;
        for (const EnglishWord& word : words) texts.push_back(word.text);
        second_scores(texts);
    }
    return false;
}

void LayaRerank::preload(const Config&) {}

void LayaRerank::configure(const Config&) {}

LayaRerankStats LayaRerank::stats() const {
    LayaRerankStats stats;
    stats.model_ready = true;
    return stats;
}

void LayaRerank::set_continuation_in_background(bool on) {
    auto& s = fake_laya::state();
    std::lock_guard<std::mutex> lock(s.mutex);
    s.background = on;
    ++(on ? s.counters.background_on : s.counters.background_off);
}

std::shared_ptr<const ContinuationWork> LayaRerank::take_continuation_work(SpanScorer& scorer) {
    auto* fake = dynamic_cast<fake_laya::FakeScorer*>(&scorer);
    if (!fake) return nullptr;
    auto work = fake->take_work();
    if (work) {
        auto& s = fake_laya::state();
        std::lock_guard<std::mutex> lock(s.mutex);
        ++s.counters.works_taken;
    }
    return work;
}

bool LayaRerank::compute_continuation(const Config&, const ContinuationWork& work,
                                      const std::function<bool()>& stale, bool) {
    auto& s = fake_laya::state();
    std::function<void(const ContinuationWork&)> hook;
    {
        std::lock_guard<std::mutex> lock(s.mutex);
        ++s.counters.computes_started;
        hook = s.compute_hook;
    }
    if (hook) hook(work);
    const bool dropped = stale && stale();  // outside the mutex: it takes the worker's
    std::lock_guard<std::mutex> lock(s.mutex);
    ++s.counters.computes_finished;
    if (!s.model_ready || dropped) return false;
    for (const std::string& key : work.keys) {
        s.cache.insert(key);
        s.computed.push_back(key);
    }
    return true;
}

void LayaRerank::set_capture(CaptureFn) {}

// The candidate search gets no scores from the made-up model, only what it read: it goes on as without one.
std::vector<double> LayaRerank::word_scores(const Config&, const std::string& context, const std::string&,
                                            const std::string&, const std::vector<std::string>&, bool,
                                            std::string* context_read) {
    auto& s = fake_laya::state();
    std::lock_guard<std::mutex> lock(s.mutex);
    ++s.counters.applies;
    if (context_read) *context_read = last_characters(context, fake_laya::kReadCharacters);
    return {};
}

std::vector<std::vector<LayaRerank::PathSentence>> LayaRerank::sentence_scores(
    const Config&, const std::string&, const std::vector<SentencePath>& paths, std::shared_ptr<const ContinuationWork>*) {
    return std::vector<std::vector<PathSentence>>(paths.size());
}

std::string LayaRerank::ngram_file(const Config&) { return {}; }

std::vector<std::string> LayaRerank::next_words(const Config&, const std::string& context,
                                                const std::string& lang, size_t k, bool,
                                                std::vector<ProposedWord>* pool, int) {
    auto& s = fake_laya::state();
    std::function<void(const std::string&, const std::string&)> hook;
    {
        std::lock_guard<std::mutex> lock(s.mutex);
        ++s.counters.next_words_started;
        s.contexts.push_back(context);
        hook = s.next_words_hook;
    }
    if (hook) hook(context, lang);
    std::lock_guard<std::mutex> lock(s.mutex);
    ++s.counters.next_words_finished;
    std::vector<std::string> words = lang == "en" ? s.english : s.chinese;
    if (pool) pool->clear();  // no opinion of its own: 高级联想 is tested without this fake
    if (words.size() > k) words.resize(k);
    return words;
}

bool LayaRerank::has_next_words() const {
    auto& s = fake_laya::state();
    std::lock_guard<std::mutex> lock(s.mutex);
    return s.has_decoder;
}

}  // namespace cxxime
