// Copyright (c) 2026 CxxIME Contributors. Apache License 2.0.
//
// Issue #64: a candidate may read the keys with one of them changed (a slip put right). The candidate search finds
// such readings (lattice/spelling_rules.h); here is how the rest of the engine knows one:
//   TextSelectionAction::corrected_keys  the keys a candidate reads as other letters; those of the highlighted one are
//                                        shown faded in the preedit (CompositionPresentation::corrected_*)
//   Dict::typo_suppressions              inputs committed as typed while a correction was shown: not corrected again
//                                        (learning_typo.txt)

#ifndef CXXIME_PINYIN_TYPO_H_
#define CXXIME_PINYIN_TYPO_H_

#include <variant>

#include <cxxime/translation_result.h>

namespace cxxime {

inline bool reads_corrected(const CandidateEntry& entry) {
    const auto* action = std::get_if<TextSelectionAction>(&entry.selection);
    return action && !action->corrected_keys.empty();
}

}  // namespace cxxime

#endif  // CXXIME_PINYIN_TYPO_H_
