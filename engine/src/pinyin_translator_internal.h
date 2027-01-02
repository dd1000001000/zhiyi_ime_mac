// Copyright (c) 2026 CxxIME Contributors. Apache License 2.0.
//
// PinyinTranslator's ranking helpers, and what the engine's first page shares with them. Defined in
// pinyin_translator.cc. Not part of the engine's interface.
#pragma once

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

#include <cxxime/candidate.h>
#include <cxxime/candidate_selection.h>
#include <cxxime/pinyin_resource.h>
#include <cxxime/segmentor.h>
#include <cxxime/translation_result.h>

namespace cxxime::pinyin_internal {

// How a segmentation path reads the input: every syllable in full, by a fuzzy spelling, by
// initials (alone or mixed with full syllables), or with its last syllable completed.
enum class PathMatchTier {
    kNormal,
    kFuzzy,
    kAbbreviation,
    kMixed,
    kCompletion,
};

PathMatchTier classify_path(const SegmentedPath& path);
bool path_uses_initial(const SegmentedPath& path);
bool path_uses_fuzzy(const SegmentedPath& path);

// Bit i set when syllable i is a 儿 typed as r; keep_erhua_characters drops the candidates with
// another character there.
uint32_t erhua_mask(const SegmentedPath& path);
void keep_erhua_characters(std::vector<Candidate>& candidates, uint32_t mask);

// Scores a dictionary word of a path as translate_page does (complete / completion / extension
// tiers, ln frequency plus the path's credibility). False when the word is dropped.
bool rank_fallback_candidate(Candidate& candidate, PathMatchTier tier, std::size_t query_syllable_count,
                             float credibility, bool input_reads_as_syllables, bool path_abbreviated,
                             bool path_fuzzy);

// Whether the input splits into whole syllables (normal or fuzzy spellings).
bool reads_as_syllables(const std::string& input, const std::vector<SegmentedPath>& paths);

void remove_oversized_candidates(std::vector<Candidate>& candidates);
// Adds `candidate` to `items`, or keeps the higher score of the two with its text.
void merge_candidate_by_score(std::vector<Candidate>& items, Candidate candidate);
// By score, then the shorter text, then the text.
void sort_candidates_by_score(std::vector<Candidate>& items);

bool contains_ids(const std::vector<std::vector<uint32_t>>& items, const std::vector<uint32_t>& ids);

// The fewest syllables of a reading of all of `input` in whole syllables (fuzzy ones too; no
// initials, no syllable only begun); 0 when there is none.
std::size_t full_syllable_count(const PinyinResourceSet& resources, const std::string& input,
                                const PinyinQueryPolicy& policy);

inline constexpr int kSentencesPerReading = 3;
bool groupable_sentence(const CandidateEntry& entry, std::size_t input_size);
// The first page's end: more entries when sentences past those the engine shows lead
// (move_extra_sentences_back).
int pinyin_page_end(const TranslationRequest& request, const std::vector<CandidateEntry>& merged);

// The first `leading` whole-input choices (PinyinTranslator::leading_wholes), then the parts, then
// the other wholes; extension words past the first few and rare characters last.
void group_parts_after_leading_wholes(std::size_t input_size, std::vector<CandidateEntry>& merged,
                                      std::size_t leading = kLeadingFullSpanCandidateCount);

}  // namespace cxxime::pinyin_internal
