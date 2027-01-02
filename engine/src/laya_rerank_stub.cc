// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// LayaRerank for the x86 build, which only produces the in-process modules for 32-bit
// applications. The model runs in the 64-bit server, so candidates keep their order here.

#include <cxxime/laya_rerank.h>
#include <cxxime/pinyin_composer.h>

namespace cxxime {

LayaRerank& LayaRerank::instance() {
    static LayaRerank rerank;
    return rerank;
}

bool LayaRerank::apply(const Config&, const std::string&, const std::string&, TranslationResult&,
                       const std::string&, const LayaApplyOptions&) {
    return false;
}

bool LayaRerank::promote_model_sentence(const Config&, const std::string&, TranslationResult&, SpanScorer&,
                                        const std::function<bool(const Candidate&)>&) {
    return false;
}

std::unique_ptr<SpanScorer> LayaRerank::span_scorer(const Config&, const std::string&, char, const LayaTyped&) {
    return nullptr;
}

bool LayaRerank::prepare_sentences(const Config&, const std::string&, const std::string&, const TranslationResult&,
                                   SpanScorer&, const FuzzyPinyin*) {
    return false;
}

std::shared_ptr<const ContinuationWork> LayaRerank::take_continuation_work(SpanScorer&) {
    return nullptr;
}

bool LayaRerank::apply_english(const Config&, const std::string&, const std::string&,
                               std::vector<EnglishWord>&, bool, const SecondScores&, std::string*) {
    return false;
}

void LayaRerank::preload(const Config&) {}

void LayaRerank::configure(const Config&) {}

LayaRerankStats LayaRerank::stats() const {
    return {};
}

#ifndef _WIN32
// Without the model there is no continuation head, next-word decoder or comparison to capture.
void LayaRerank::set_continuation_in_background(bool) {}

bool LayaRerank::compute_continuation(const Config&, const ContinuationWork&, const std::function<bool()>&,
                                      bool) {
    return false;
}

void LayaRerank::set_capture(CaptureFn) {}

// The candidate search is in this build too (engine/CMakeLists.txt), by the words' frequencies alone.
std::string LayaRerank::ngram_file(const Config&) {
    return {};
}

std::vector<double> LayaRerank::word_scores(const Config&, const std::string&, const std::string&, const std::string&,
                                            const std::vector<std::string>&, bool, std::string*) {
    return {};
}

std::vector<std::vector<LayaRerank::PathSentence>> LayaRerank::sentence_scores(
    const Config&, const std::string&, const std::vector<SentencePath>& paths, std::shared_ptr<const ContinuationWork>*) {
    return std::vector<std::vector<PathSentence>>(paths.size());
}

std::vector<std::string> LayaRerank::next_words(const Config&, const std::string&, const std::string&,
                                                size_t, bool, std::vector<ProposedWord>*, int) {
    return {};
}

bool LayaRerank::has_next_words() const {
    return false;
}
#endif

}  // namespace cxxime
