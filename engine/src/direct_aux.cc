// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

#include <cxxime/direct_aux.h>

#include <algorithm>
#include <string_view>

#include <cxxime/query_budget.h>
#include <cxxime/word_gap.h>

#include "slot_aux.h"

namespace cxxime {

namespace {

constexpr std::size_t kSyllableKeys = 2;

bool is_letter(char key) { return key >= 'a' && key <= 'z'; }  // ';' is a final in some schemes

}  // namespace

const std::vector<std::uint32_t>& DirectAuxReader::syllables_of(const std::string& pair) {
    const auto known = syllables_.find(pair);
    if (known != syllables_.end()) return known->second;
    std::vector<std::uint32_t> ids;
    for (const SpellingMatch& match : resources_->prefix_search(pair, policy_.enable_fuzzy, policy_.fuzzy_groups)) {
        const std::uint32_t id = dict_->syllable_to_id(match.syllable);
        if (match.input_key_len == kSyllableKeys && match.type <= kFuzzySpelling && id != UINT32_MAX) {
            ids.push_back(id);
        }
    }
    return syllables_.emplace(pair, std::move(ids)).first->second;
}

std::uint32_t DirectAuxReader::code_letters_of(const std::string& pair, const SlotAuxConstraint& table) {
    const auto known = code_letters_.find(pair);
    if (known != code_letters_.end()) return known->second;
    std::uint32_t letters = 0;
    for (const std::uint32_t id : syllables_of(pair)) {
        std::vector<Candidate> characters;
        SpanLookupStats stats;
        dict_->lookup_exact_span({id}, 0, 1, every_character_limits(), QueryDeadline(), characters, stats);
        for (const Candidate& character : characters) {
            std::size_t begin = 0;
            for (const std::string_view code : table.table->codes(utf8_code_point_at(character.text, &begin), table.scheme)) {
                if (is_letter(code.front())) letters |= 1u << (code.front() - 'a');
            }
        }
    }
    code_letters_.emplace(pair, letters);
    return letters;
}

bool DirectAuxReader::reads_with_letters(const std::string& keys, const SlotAuxConstraint& table) {
    if (!dict_ || !resources_ || !table.table) return false;
    forget_letters_of_another(table);
    std::vector<bool> reached(keys.size() + 1);
    reached[0] = true;
    for (std::size_t at = 0; at + kSyllableKeys <= keys.size(); ++at) {
        const std::string pair = keys.substr(at, kSyllableKeys);
        const std::size_t next = at + kSyllableKeys;
        if (!reached[at] || syllables_of(pair).empty()) continue;
        reached[next] = true;
        if (next < keys.size() && is_letter(keys[next]) && (code_letters_of(pair, table) >> (keys[next] - 'a') & 1u) != 0) {
            reached[next + 1] = true;
        }
    }
    return reached.back();
}

void DirectAuxReader::forget_letters_of_another(const SlotAuxConstraint& table) {
    if (table_version_ == table.table->version()) return;
    code_letters_.clear();
    table_version_ = table.table->version();
}

}  // namespace cxxime
