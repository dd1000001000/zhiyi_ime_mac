// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

// Issue #96: aux letters typed inside shuangpin input without a marker (advanced.aux_direct_sentence,
// docs/aux-code.md). A letter after a two-key syllable may be the first letter of the aux code of that
// syllable's character: xiaohe vfjxm = vf + j, xm (针线). Whether the keys can be read so at all: the gather
// key (advanced.aux_gather_key) then belongs to the letters before it.

#ifndef CXXIME_DIRECT_AUX_H_
#define CXXIME_DIRECT_AUX_H_

#include <cstdint>
#include <string>
#include <unordered_map>
#include <vector>

#include <cxxime/dict.h>
#include <cxxime/pinyin_resource.h>
#include <cxxime/translation_result.h>

namespace cxxime {

class DirectAuxReader {
public:
    DirectAuxReader() = default;
    // Neither is owned. `resources`: a shuangpin scheme's.
    DirectAuxReader(const Dict* dict, const PinyinResourceSet* resources, const PinyinQueryPolicy& policy)
        : dict_(dict), resources_(resources), policy_(policy) {}

    // Whether `keys` are two-key syllables, any of them with such a letter behind it.
    bool reads_with_letters(const std::string& keys, const SlotAuxConstraint& table);

private:
    // The syllables a pair of keys spells; none when it is no syllable.
    const std::vector<std::uint32_t>& syllables_of(const std::string& pair);
    // The first letters of the codes of its characters, bit 0 = a.
    std::uint32_t code_letters_of(const std::string& pair, const SlotAuxConstraint& table);
    void forget_letters_of_another(const SlotAuxConstraint& table);

    const Dict* dict_ = nullptr;
    const PinyinResourceSet* resources_ = nullptr;
    PinyinQueryPolicy policy_;
    // Kept across keys, by pair; the letters are of one table.
    std::unordered_map<std::string, std::vector<std::uint32_t>> syllables_;
    std::unordered_map<std::string, std::uint32_t> code_letters_;
    std::uint64_t table_version_ = 0;
};

}  // namespace cxxime

#endif  // CXXIME_DIRECT_AUX_H_
