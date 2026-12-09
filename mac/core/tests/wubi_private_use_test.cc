// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Wubi dictionary has rows whose text is one character of the Private Use Area (legacy GBK/5
// characters, U+E815..U+E864; "gggg" has U+E82B). No font draws them, so the candidate window
// showed an empty cell. On macOS Dict::lookup leaves them out: this test reads the real bundle
// (ZHIYI_TEST_DATA_DIR, as the session test does) and checks both query paths.
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

#include <cxxime/dict.h>

#include "test_support.h"

namespace {

// The code points of valid UTF-8 text; an invalid byte is recorded as 0xFFFFFFFF.
std::vector<std::uint32_t> code_points(const std::string& text) {
    std::vector<std::uint32_t> result;
    for (std::size_t at = 0; at < text.size();) {
        const auto lead = static_cast<unsigned char>(text[at]);
        std::size_t length = lead < 0x80 ? 1 : (lead >> 5) == 0x6 ? 2 : (lead >> 4) == 0xE ? 3
                             : (lead >> 3) == 0x1E ? 4 : 0;
        if (length == 0 || at + length > text.size()) {
            result.push_back(0xFFFFFFFFu);
            ++at;
            continue;
        }
        std::uint32_t value = length == 1 ? lead : lead & (0xFFu >> (length + 1));
        for (std::size_t i = 1; i < length; ++i) {
            value = (value << 6) | (static_cast<unsigned char>(text[at + i]) & 0x3F);
        }
        result.push_back(value);
        at += length;
    }
    return result;
}

bool private_use_only(const std::string& text) {
    const auto points = code_points(text);
    if (points.empty()) return false;
    for (const std::uint32_t point : points) {
        if (point < 0xE000 || point > 0xF8FF) return false;
    }
    return true;
}

std::vector<std::string> texts(cxxime::Dict& dict, const std::string& code, int limit) {
    std::vector<std::string> result;
    for (const cxxime::Candidate& candidate : dict.lookup(code, limit)) {
        result.push_back(candidate.text);
    }
    return result;
}

bool contains(const std::vector<std::string>& list, const std::string& text) {
    for (const std::string& item : list) {
        if (item == text) return true;
    }
    return false;
}

// Nothing empty and nothing of the Private Use Area only.
void check_clean(cxxime::Dict& dict, const std::string& code, int limit) {
    for (const std::string& text : texts(dict, code, limit)) {
        if (text.empty() || private_use_only(text)) {
            std::printf("code '%s': candidate of %zu byte(s) that has no glyph\n", code.c_str(),
                        text.size());
            CHECK(false);
        }
    }
}

void check_dictionary(cxxime::Dict& dict, const char* label) {
    std::printf("  %s\n", label);
    // The known code: without the filter the 4th row is U+E82B.
    const std::vector<std::string> gggg = texts(dict, "gggg", 10);
    CHECK(contains(gggg, "\xE7\x8E\x8B"));              // 王
    CHECK(contains(gggg, "\xE4\xBA\x94\xE4\xB8\x80"));  // 五一
    CHECK(contains(gggg, "\xE7\x90\xB5\xE7\x90\xB6"));  // 琵琶
    CHECK(gggg.size() == 3);
    check_clean(dict, "gggg", 10);

    // Other codes whose rows are of the same kind (a few of the 79), asked for many.
    for (const char* code : {"aghg", "apwl", "bnn", "cny", "dgt", "geqg", "gmhg", "gqjg", "haqt",
                             "hdqg", "kunt"}) {
        check_clean(dict, code, 50);
    }

    // The prefixes: every letter and every two letters, so that the rows are met on the way as
    // the longer codes of a prefix too.
    for (char first = 'a'; first <= 'y'; ++first) {
        const std::string one(1, first);
        check_clean(dict, one, 30);
        for (char second = 'a'; second <= 'y'; ++second) {
            check_clean(dict, one + second, 30);
        }
    }

    // The limit still gives a full list and the same order: a short list is the start of a long
    // one, with the rows left out as well.
    for (const char* code : {"g", "gg", "ggg"}) {
        const std::vector<std::string> small = texts(dict, code, 5);
        const std::vector<std::string> large = texts(dict, code, 30);
        CHECK(small.size() == 5);
        CHECK(large.size() >= small.size());
        for (std::size_t i = 0; i < small.size() && i < large.size(); ++i) {
            CHECK(small[i] == large[i]);
        }
    }
}

} // namespace

int main() {
    const char* data = std::getenv("ZHIYI_TEST_DATA_DIR");
    if (!data || !*data) {
        std::printf("ZHIYI_TEST_DATA_DIR is not set (see platform/README.md); skipped\n");
        return 77;
    }
    const std::string dict_path = std::string(data) + "/wubi86.dict.bin";
    const std::string index_path = std::string(data) + "/wubi86.dict.idx";

    {   // The prefix index, the path of the input method.
        cxxime::Dict dict(cxxime::UserDictKind::WUBI);
        if (!dict.open_wubi_dict(dict_path, index_path) || !dict.has_wubi_prefix_index()) {
            std::printf("cannot open the Wubi dictionary with its prefix index in %s\n", data);
            return 1;
        }
        check_dictionary(dict, "with the prefix index");
    }
    {   // No index: the search of the sorted entries.
        cxxime::Dict dict(cxxime::UserDictKind::WUBI);
        if (!dict.open_dict(dict_path) || dict.has_wubi_prefix_index()) {
            std::printf("cannot open the Wubi dictionary in %s\n", data);
            return 1;
        }
        check_dictionary(dict, "without the prefix index");
    }

    if (test_support::failures().load() != 0) {
        std::printf("%d check(s) failed\n", test_support::failures().load());
        return 1;
    }
    std::printf("all Wubi private use checks passed\n");
    return 0;
}
