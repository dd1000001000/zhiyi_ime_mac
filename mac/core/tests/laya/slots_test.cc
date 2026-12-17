// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// engine/src/laya/slots: which unit each typed syllable is (slot_units), the units of English
// letters, the syllables of a reading, and the vocabulary file (UnifiedVocab). Every expected
// value follows from slots.h and slots.cpp; the vocabulary is a small made-up one.

#include <laya/slots.h>

#include <cstdint>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>

#include "laya_test_util.h"

namespace {

using laya::Unit;
using laya::UnifiedVocab;

// "f:wan p:b" for a list of units, so that a case is one line and a failure can be printed.
std::string describe_units(const std::vector<Unit>& units) {
    std::string out;
    for (const Unit& unit : units) {
        if (!out.empty()) out += ' ';
        out += unit.kind;
        out += ':';
        out += unit.text;
    }
    return out;
}

struct Reading {
    std::vector<std::string> syllables;
    const char* code;
    const char* units;  // "" when the code does not spell the syllables
    std::uint32_t erhua;
};

void check_reading(const Reading& reading) {
    std::uint32_t erhua = 0xFFFFFFFFu;  // must be overwritten, whatever the outcome
    const std::string units = describe_units(laya::slot_units(reading.syllables, reading.code, &erhua));
    if (units != reading.units || erhua != reading.erhua) {
        std::printf("code \"%s\": got [%s] erhua %u, want [%s] erhua %u\n", reading.code,
                    units.c_str(), erhua, reading.units, reading.erhua);
    }
    CHECK(units == reading.units);
    CHECK(erhua == reading.erhua);
    // The mask is optional: the units do not depend on asking for it.
    CHECK(describe_units(laya::slot_units(reading.syllables, reading.code)) == reading.units);
}

void full_syllables_and_prefixes() {
    const std::vector<Reading> readings = {
        {{"mao", "bing"}, "maobing", "f:mao f:bing", 0},
        // Before the last syllable only the initial may stand for it.
        {{"mao", "bing"}, "mbing", "p:m f:bing", 0},
        {{"mao", "bing"}, "mabing", "", 0},
        {{"gan", "tan"}, "gatan", "", 0},
        // The last one may be any prefix.
        {{"mao", "bing"}, "maob", "f:mao p:b", 0},
        {{"mao", "bing"}, "maobin", "f:mao p:bin", 0},
        {{"mao", "bing"}, "mb", "p:m p:b", 0},
        // zh, ch and sh are initials of two letters; their first letter is one too.
        {{"zhu", "chuang"}, "zhchuang", "p:zh f:chuang", 0},
        {{"zhu", "chuang"}, "zchuang", "p:z f:chuang", 0},
        {{"zhu", "chuang"}, "zhuch", "f:zhu p:ch", 0},
        {{"sha", "mo"}, "shm", "p:sh p:m", 0},
        {{"zhong", "wen"}, "zhow", "", 0},
        // "sh" is tried before "s", and given up when the rest does not follow from it.
        {{"shi", "hao"}, "shao", "p:s f:hao", 0},
        // The full syllable is tried first and given up the same way.
        {{"na", "a"}, "na", "p:n f:a", 0},
        {{"fan", "an"}, "fan", "p:f f:an", 0},
    };
    for (const Reading& reading : readings) check_reading(reading);
}

void codes_that_do_not_spell_the_syllables() {
    const std::vector<Reading> readings = {
        {{"shan"}, "san", "", 0},          // a fuzzy reading
        {{"shuang"}, "ud", "", 0},         // shuangpin keys
        {{"ma"}, "maa", "", 0},            // a letter left over
        {{"ma", "ti"}, "ma", "", 0},       // a syllable left over
        {{"ma"}, "", "", 0},
        {{}, "", "", 0},
        {{}, "ma", "", 0},
        {{"ma", ""}, "ma", "", 0},         // an empty syllable is no syllable
        {{"", "ma"}, "ma", "", 0},
    };
    for (const Reading& reading : readings) check_reading(reading);
}

void erhua() {
    const std::vector<Reading> readings = {
        // After a syllable typed in full.
        {{"wan", "er"}, "wanr", "f:wan f:er", 1u << 1},
        {{"wan", "er", "ba"}, "wanrba", "f:wan f:er f:ba", 1u << 1},
        {{"hua", "er", "niao", "er"}, "huarniaor", "f:hua f:er f:niao f:er",
         (1u << 1) | (1u << 3)},
        // As the last letter, also after an initial.
        {{"hao", "wan", "er"}, "hwr", "p:h p:w f:er", 1u << 2},
        // After an initial and not last: no.
        {{"wan", "er", "ba"}, "wrba", "", 0},
        // er typed in full is not erhua, and wins over it.
        {{"dian", "er"}, "dianer", "f:dian f:er", 0},
        {{"dian", "er"}, "diane", "f:dian p:e", 0},
        // Nothing before it: r does not type er.
        {{"er"}, "r", "", 0},
        {{"er", "duo"}, "rduo", "", 0},
        {{"er"}, "er", "f:er", 0},
        // Only er is typed so.
        {{"wan", "ri"}, "wanr", "f:wan p:r", 0},
        {{"wan", "en"}, "wanr", "", 0},
        // An erhua reading found on a path that fails leaves no bit.
        {{"wan", "er", "ba"}, "wanrpa", "", 0},
    };
    for (const Reading& reading : readings) check_reading(reading);
}

// The mask has 32 bits: slot 31 has one, slot 32 and beyond are read but not marked.
void erhua_mask_width() {
    for (const size_t before : {size_t{30}, size_t{31}, size_t{32}, size_t{40}}) {
        std::vector<std::string> syllables(before, "a");
        syllables.push_back("er");
        const std::string code = std::string(before, 'a') + "r";
        std::uint32_t mask = 7;
        const std::vector<Unit> units = laya::slot_units(syllables, code, &mask);
        CHECK(units.size() == before + 1);
        CHECK(!units.empty() && units.back() == (Unit{'f', "er", {}}));
        CHECK(mask == (before < 32 ? 1u << before : 0u));
    }
}

void letters_and_reading_splits() {
    CHECK(describe_units(laya::letter_units("OkAy", 10)) == "l:o l:k l:a l:y");
    CHECK(describe_units(laya::letter_units("OkAy", 2)) == "l:o l:k");
    CHECK(laya::letter_units("OkAy", 0).empty());
    CHECK(laya::letter_units("", 5).empty());
    // Only A-Z are folded; any other byte is a unit as it is.
    CHECK(describe_units(laya::letter_units("Z9-", 5)) == "l:z l:9 l:-");

    using Parts = std::vector<std::string>;
    CHECK(laya::split_syllables("lan:tian") == (Parts{"lan", "tian"}));
    CHECK(laya::split_syllables("pi'ao") == (Parts{"pi", "ao"}));
    CHECK(laya::split_syllables("::yu::san:'") == (Parts{"yu", "san"}));
    CHECK(laya::split_syllables("deng") == (Parts{"deng"}));
    CHECK(laya::split_syllables("").empty());
    CHECK(laya::split_syllables(":'").empty());

    CHECK((Unit{'f', "ma", {}}) == (Unit{'f', "ma", {}}));
    CHECK(!((Unit{'f', "ma", {}}) == (Unit{'p', "ma", {}})));
    CHECK(!((Unit{'f', "ma", {}}) == (Unit{'f', "mo", {}})));
}

// Rows 0..6 are the syllable units; the letters follow from row 7. 她 has no reading, 乐 has two.
// 呢 is there so that row 0, "none", would find something if it were read as a prefix.
const char* const kVocabulary = R"json({
  "units": ["none", "f:ma", "p:m", "f:man", "f:le", "p:y", "p:sh"],
  "letters": "xqe",
  "chars": ["马", "满", "门", "乐", "书", "她", "妈", "呢"],
  "readings": {"马": ["ma"], "满": ["man"], "门": ["men"], "乐": ["le", "yue"],
               "书": ["shu"], "妈": ["ma"], "呢": ["ne"]}
})json";

using Mask = std::vector<std::uint8_t>;

// The characters each row can spell, in the order of "chars" above.
const std::vector<Mask>& expected_masks() {
    static const std::vector<Mask> masks = {
        {0, 0, 0, 0, 0, 0, 0, 0},  // none
        {1, 0, 0, 0, 0, 0, 1, 0},  // f:ma: the reading ma, not man
        {1, 1, 1, 0, 0, 0, 1, 0},  // p:m: any reading that starts with m
        {0, 1, 0, 0, 0, 0, 0, 0},  // f:man
        {0, 0, 0, 1, 0, 0, 0, 0},  // f:le
        {0, 0, 0, 1, 0, 0, 0, 0},  // p:y: 乐 by its second reading
        {0, 0, 0, 0, 1, 0, 0, 0},  // p:sh
    };
    return masks;
}

void vocabulary_units_and_characters(const laya_test::TempDir& temp) {
    const std::string path = temp.file("unified_vocab.json");
    CHECK(laya_test::write_file(path, kVocabulary));
    const UnifiedVocab vocab(path);

    CHECK(vocab.unit_id({'f', "ma", {}}) == 1);
    CHECK(vocab.unit_id({'p', "m", {}}) == 2);
    CHECK(vocab.unit_id({'p', "sh", {}}) == 6);
    CHECK(vocab.unit_id({'f', "m", {}}) == 0);    // there, but only as a prefix
    CHECK(vocab.unit_id({'p', "man", {}}) == 0);  // there, but only in full
    CHECK(vocab.unit_id({'f', "zou", {}}) == 0);
    CHECK(vocab.unit_id({'l', "x", {}}) == 7);
    CHECK(vocab.unit_id({'l', "q", {}}) == 8);
    CHECK(vocab.unit_id({'l', "e", {}}) == 9);
    CHECK(vocab.unit_id({'l', "m", {}}) == 0);
    CHECK(vocab.unit_id({'l', "xq", {}}) == 0);
    CHECK(vocab.unit_id({'l', "", {}}) == 0);

    CHECK(vocab.char_count() == 8);
    CHECK(vocab.chars().size() == 8 && vocab.chars()[3] == "乐");
    CHECK(vocab.char_index("马") == 0);
    CHECK(vocab.char_index("妈") == 6);
    CHECK(vocab.char_index("牛") == -1);
    CHECK(vocab.char_index("马马") == -1);
    CHECK(vocab.char_index("") == -1);

    for (size_t row = 0; row < expected_masks().size(); ++row) {
        const Mask& first = vocab.allowed(static_cast<std::int64_t>(row));
        CHECK(first == expected_masks()[row]);
        CHECK(&vocab.allowed(static_cast<std::int64_t>(row)) == &first);  // computed once
    }
    // Letter rows and ids outside the table spell no character.
    const Mask nothing(8, 0);
    for (const std::int64_t id : {std::int64_t{-3}, std::int64_t{7}, std::int64_t{9},
                                  std::int64_t{100000}}) {
        CHECK(vocab.allowed(id) == nothing);
    }
}

void masks_from_several_threads(const laya_test::TempDir& temp) {
    const std::string path = temp.file("shared_vocab.json");
    CHECK(laya_test::write_file(path, kVocabulary));
    for (int round = 0; round < 20; ++round) {
        const UnifiedVocab vocab(path);  // fresh: the threads race to fill the cache
        std::vector<std::thread> threads;
        for (int t = 0; t < 6; ++t) {
            threads.emplace_back([&vocab, t] {
                const size_t rows = expected_masks().size();
                for (size_t n = 0; n < rows * 3; ++n) {
                    const size_t row = (n + static_cast<size_t>(t)) % rows;
                    CHECK(vocab.allowed(static_cast<std::int64_t>(row)) == expected_masks()[row]);
                }
            });
        }
        for (std::thread& thread : threads) thread.join();
    }
}

void vocabulary_settings(const laya_test::TempDir& temp) {
    const std::string bare = temp.file("bare.json");
    CHECK(laya_test::write_file(bare, R"({"units":["none"],"chars":[],"readings":{}})"));
    const UnifiedVocab defaults(bare);
    CHECK(defaults.char_count() == 0);
    CHECK(defaults.unit_id({'l', "a", {}}) == 0);  // no "letters": none known
    CHECK(defaults.max_slots() == 24);
    CHECK(defaults.max_context_tokens() == 160);
    CHECK(defaults.context_prefix() == "已输入的上文: ");
    CHECK(!defaults.context_first());
    CHECK(defaults.choice_context_tokens() == 128);
    CHECK(defaults.choice_candidate_tokens() == 16);
    CHECK(!defaults.choice_compact());
    CHECK(defaults.decoder_file().empty());
    CHECK(defaults.decoder_memory_file().empty());
    CHECK(defaults.decoder_step_file().empty());

    const std::string set = temp.file("set.json");
    CHECK(laya_test::write_file(set, R"({"units":["none"],"chars":["雨"],"readings":{},
        "max_slots":5,"max_context_tokens":77,"context_prefix":"before: ",
        "choice_format":"ctx-first","choice_context_tokens":33,"choice_candidate_tokens":9,
        "choice_compact":true,"decoder":"d.onnx","decoder_memory":"m.onnx",
        "decoder_step":"s.onnx"})"));
    const UnifiedVocab given(set);
    CHECK(given.max_slots() == 5);
    CHECK(given.max_context_tokens() == 77);
    CHECK(given.context_prefix() == "before: ");
    CHECK(given.context_first());
    CHECK(given.choice_context_tokens() == 33);
    CHECK(given.choice_candidate_tokens() == 9);
    CHECK(given.choice_compact());
    CHECK(given.decoder_file() == "d.onnx");
    CHECK(given.decoder_memory_file() == "m.onnx");
    CHECK(given.decoder_step_file() == "s.onnx");

    const std::string other = temp.file("other.json");
    CHECK(laya_test::write_file(
        other, R"({"units":["none"],"chars":[],"readings":{},"choice_format":"other"})"));
    CHECK(!UnifiedVocab(other).context_first());
}

template <class Error>
bool refused(const std::string& path) {
    try {
        const UnifiedVocab vocab(path);
    } catch (const Error&) {
        return true;
    } catch (...) {
        return false;
    }
    return false;
}

void files_that_are_refused(const laya_test::TempDir& temp) {
    CHECK(refused<std::runtime_error>(temp.file("not there.json")));

    const std::string huge = temp.file("huge.json");
    CHECK(laya_test::make_sparse_file(huge, (std::uint64_t{64} << 20) + 1));
    CHECK(refused<std::runtime_error>(huge));

    const char* const broken[] = {
        "",
        "not json",
        "{\"units\":[\"none\"],\"chars\":[]",
        "{\"chars\":[],\"readings\":{}}",
        "{\"units\":[],\"readings\":{}}",
        "{\"units\":[],\"chars\":[]}",
        "{\"units\":\"none\",\"chars\":[],\"readings\":{}}",
        "{\"units\":[],\"chars\":[1],\"readings\":{}}",
    };
    int number = 0;
    for (const char* contents : broken) {
        const std::string path = temp.file("broken" + std::to_string(number++) + ".json");
        CHECK(laya_test::write_file(path, contents));
        CHECK(refused<std::exception>(path));
    }
}

}  // namespace

int main() {
    const laya_test::TempDir temp("laya-slots");
    laya_test::guarded("full_syllables_and_prefixes", full_syllables_and_prefixes);
    laya_test::guarded("codes_that_do_not_spell", codes_that_do_not_spell_the_syllables);
    laya_test::guarded("erhua", erhua);
    laya_test::guarded("erhua_mask_width", erhua_mask_width);
    laya_test::guarded("letters_and_reading_splits", letters_and_reading_splits);
    laya_test::guarded("vocabulary", [&] { vocabulary_units_and_characters(temp); });
    laya_test::guarded("threads", [&] { masks_from_several_threads(temp); });
    laya_test::guarded("settings", [&] { vocabulary_settings(temp); });
    laya_test::guarded("refused", [&] { files_that_are_refused(temp); });
    return laya_test::finish("laya_slots_test");
}
