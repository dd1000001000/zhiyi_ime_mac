// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The controls of the test-only LayaRerank (fake_laya_rerank.cc). A test executable that links
// that file instead of the engine's laya_rerank_stub.cc has a "model" that needs no files: the
// long-pinyin continuation path of SessionManager (the background worker, REFRESH_CANDIDATES) and
// the next words path run end to end, and the test decides when the model "finishes".
//
// What the fake does, in the shape of the real one (engine/src/laya_rerank.cc):
//  * span_scorer() hands the composer a scorer. While the continuation runs in the background
//    (set_continuation_in_background(true), as SessionManager does) a syllable path the scorer has
//    not got yet is "missing": prepare() says no and take_continuation_work() returns the missing
//    paths once. compute_continuation() puts them in the cache; the next scorer finds them
//    (prepare() says yes, scored() is true). Not in the background the scorer computes inline.
//  * apply() with options.lattice_scored (every path the composer read was in the cache) moves the
//    second candidate to the front and marks it recommended: the model's sentence "wins", so a
//    page composed with the model differs from one composed without it, deterministically.
//  * next_words() returns what the test set; has_next_words() says whether it may.
//  * apply_english() asks 高级选词 for its scores, as the real one, and changes nothing.
//  * apply() and apply_english() say what they read (context_read): the last kReadCharacters characters of
//    the context they were given, so that it differs from the context itself.
// Everything else (promote_model_sentence, preload, set_capture) does nothing.
//
// All state is process-wide (LayaRerank is a singleton), guarded by one mutex; hooks run outside
// it, on the thread that calls the model (the continuation worker, the next words worker).
#ifndef ZHIYI_MAC_CORE_TESTS_FAKE_LAYA_RERANK_H_
#define ZHIYI_MAC_CORE_TESTS_FAKE_LAYA_RERANK_H_

#include <cstddef>
#include <functional>
#include <string>
#include <vector>

#include <cxxime/laya_rerank.h>

namespace cxxime {
// What compute_continuation is given: the keys of the syllable paths the scorer lacked. (In the
// engine this struct is private to laya_rerank.cc; a test that links the fake sees this one.)
struct ContinuationWork {
    std::string context;
    std::vector<std::string> keys;
};
}  // namespace cxxime

namespace fake_laya {

struct Counters {
    int span_scorers = 0;          // span_scorer() answered with a scorer
    int prepare_cached = 0;        // prepare() found the path in the cache
    int prepare_missing = 0;       // prepare() noted a path for the background
    int prepare_inline = 0;        // prepare() computed a path itself (not in the background)
    int works_taken = 0;           // take_continuation_work() returned work
    int computes_started = 0;      // compute_continuation() entered
    int computes_finished = 0;     // ... and left
    int applies = 0;               // apply() calls
    int applies_lattice = 0;       // ... with options.lattice_scored
    int next_words_started = 0;
    int next_words_finished = 0;
    int background_on = 0;         // set_continuation_in_background(true) calls
    int background_off = 0;        // ... (false)
};

// How much of the context the model reads.
constexpr std::size_t kReadCharacters = 6;

// The fake is what is linked (also true of nothing else: the engine's stub has no such symbol).
bool linked();

// Back to the start: empty cache, no hooks, model ready, no next words, counters zero.
void reset();
Counters counters();
bool background();  // the flag SessionManager sets

// compute_continuation returns this (false: the model is not ready or has no continuation head).
void set_model_ready(bool ready);
// Runs inside compute_continuation, before the keys go to the cache (it may block the worker).
void set_compute_hook(std::function<void(const cxxime::ContinuationWork& work)> hook);
// The keys compute_continuation has put in the cache, in order.
std::vector<std::string> computed_keys();
bool cached(const std::string& key);

// has_next_words() and what next_words() returns for lang "zh" ("en" gets `english`).
void set_next_words(bool has_decoder, std::vector<std::string> chinese,
                    std::vector<std::string> english = {});
// Runs inside next_words (the model call: it may block the worker); gets context and lang.
void set_next_words_hook(std::function<void(const std::string& context, const std::string& lang)> hook);
// The contexts next_words was called with, in order.
std::vector<std::string> next_words_contexts();

}  // namespace fake_laya

#endif  // ZHIYI_MAC_CORE_TESTS_FAKE_LAYA_RERANK_H_
