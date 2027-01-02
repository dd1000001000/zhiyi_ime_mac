// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What a candidate loses for not reading the keys as typed, all in one place (ln P): fuzzy pinyin (fuzzy_pinyin.h),
// per penalty unit of the fuzzy spellings a reading takes.
#ifndef CXXIME_READING_PENALTY_H_
#define CXXIME_READING_PENALTY_H_

namespace cxxime {

// Fuzzy pinyin, per penalty unit:
inline constexpr double kFuzzyComposerWeight = 2.3;  // the dictionary's sentences (pinyin_translator.cc)
inline constexpr double kFuzzyChoiceWeight = 2.0;    // the word choice (LayaRerank::apply)
inline constexpr double kFuzzySentenceWeight = 4.0;  // the decoder's sentences (promote_model_sentence)
// A dictionary word read through a fuzzy spelling (xian -> 想 through an=ang), on top of the spelling's
// ln(0.5): it counts about a tenth of its frequency and only passes a far less common exact one.
inline constexpr float kFuzzyExtraCredibility = -1.6094379f;  // ln(0.2)
}  // namespace cxxime

#endif  // CXXIME_READING_PENALTY_H_
