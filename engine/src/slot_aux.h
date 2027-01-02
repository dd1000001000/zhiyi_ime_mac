// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

// Issue #96: the aux codes typed inside a sentence (SlotAuxConstraint, translation_result.h) against the
// syllables and the characters of the readings. A code is of the character of the one syllable that ends
// where it was typed; a candidate without a character there that has the code is not listed.

#ifndef CXXIME_ENGINE_SLOT_AUX_H_
#define CXXIME_ENGINE_SLOT_AUX_H_

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

#include <cxxime/candidate.h>
#include <cxxime/dict.h>
#include <cxxime/syllabifier.h>
#include <cxxime/translation_result.h>

namespace cxxime {

// The limits that look up every character of one syllable (a code may be of a rare one).
SpanLookupLimits every_character_limits();

std::vector<std::string> utf8_characters(const std::string& text);

// Where the letters before the byte `at` of the input end: a syllable's end without the separators after it.
std::size_t letters_end(const std::string& input, std::size_t at);

// Whether `character` has every one of `codes` (each a code's first letters, or the character: SlotAux::is_character).
bool has_codes(const SlotAuxConstraint& slots, const std::string& character, const std::vector<std::string>& codes);

// Whether the characters of a candidate for the first `consumed` bytes have the codes in them, by its
// typed_ends; a code after those bytes is not its own.
bool candidate_has_codes(const SlotAuxConstraint& slots, const Candidate& candidate, std::size_t consumed);

// Finds where each character's syllable ends (Candidate::typed_ends) on the syllable graph of `input`, with the codes
// in the characters.
class SlotAuxFilter {
public:
    // `slots` may have codes past the end of `input`: they are not its own.
    SlotAuxFilter(const SlotAuxConstraint& slots, const std::string& input, SyllableGraph graph);

    // Sets the candidate's typed_ends; false (unset) when no reading of it has every code.
    bool align(Candidate& candidate) const;

private:
    // Whether a syllable may take the bytes [begin, end): it holds no code inside.
    bool uncut(std::size_t begin, std::size_t end) const;

    SlotAuxConstraint slots_;
    std::string input_;
    SyllableGraph graph_;
    std::vector<std::uint8_t> reached_;  // by byte: a reading's syllable can end or start there
    std::size_t read_end_ = 0;           // how far the letters read (input's size, unless they read as nothing)
};

}  // namespace cxxime

#endif  // CXXIME_ENGINE_SLOT_AUX_H_
