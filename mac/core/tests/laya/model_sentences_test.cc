// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// engine/src/laya/model_sentences.h: the best rows of independent slots, and the ln P of a row.
// Worked examples on a made-up head (its own data, the sums worked out by hand), and the rows
// compared with a brute-force search over every row on random scores.

#include <algorithm>
#include <cctype>
#include <cmath>
#include <functional>
#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

#include <laya/model_sentences.h>

#include "laya_test_util.h"

namespace {

using Slots = std::vector<std::vector<float>>;

// A made-up head of three slots, shan shui hua, over seven characters: each slot may write only the
// characters of its own syllable (two, two and three of them). The scores are sums of powers of two,
// exact in a float, and no two rows have the same sum.
//                                        山      衫     水     睡     花      画      话
const std::vector<std::string> kChars = {"\xE5\xB1\xB1", "\xE8\xA1\xAB", "\xE6\xB0\xB4", "\xE7\x9D\xA1",
                                         "\xE8\x8A\xB1", "\xE7\x94\xBB", "\xE8\xAF\x9D"};
const std::string kShan = kChars[0], kShan1 = kChars[1], kShui = kChars[2], kShui4 = kChars[3],
                  kHua = kChars[4], kHua4 = kChars[5], kHua4b = kChars[6];
constexpr float kNo = -1e4f;  // the unit of the slot cannot spell the character

Slots shan_shui_hua() {
    return {{-0.25f, -2.0f, kNo, kNo, kNo, kNo, kNo},
            {kNo, kNo, -0.5f, -1.5f, kNo, kNo, kNo},
            {kNo, kNo, kNo, kNo, -1.25f, -0.375f, -3.5f}};
}

bool near(double a, double b) { return std::abs(a - b) < 1e-9; }

struct Want {
    std::string text;
    double ln_p;
};

bool rows_are(const std::vector<laya::ScoredSentence>& got, const std::vector<Want>& want) {
    bool same = got.size() == want.size();
    for (size_t i = 0; same && i < got.size(); ++i) same = got[i].text == want[i].text && near(got[i].ln_p, want[i].ln_p);
    if (!same) {
        std::printf("  got:");
        for (const auto& r : got) std::printf(" %s %.6g,", r.text.c_str(), r.ln_p);
        std::printf("\n");
    }
    return same;
}

void worked_examples() {
    // All 2 x 2 x 3 = 12 rows, by their sums (worked out by hand).
    const std::vector<Want> all = {
        {kShan + kShui + kHua4, -1.125},   {kShan + kShui + kHua, -2.0},      {kShan + kShui4 + kHua4, -2.125},
        {kShan1 + kShui + kHua4, -2.875},  {kShan + kShui4 + kHua, -3.0},     {kShan1 + kShui + kHua, -3.75},
        {kShan1 + kShui4 + kHua4, -3.875}, {kShan + kShui + kHua4b, -4.25},   {kShan1 + kShui4 + kHua, -4.75},
        {kShan + kShui4 + kHua4b, -5.25},  {kShan1 + kShui + kHua4b, -6.0},   {kShan1 + kShui4 + kHua4b, -7.0}};
    CHECK(rows_are(laya::best_sentences(shan_shui_hua(), kChars, 3, 12), all));
    CHECK(rows_are(laya::best_sentences(shan_shui_hua(), kChars, 3, 50), all));  // more asked for than there are
    // Two characters a slot: 话 (the third of the last slot) is never written.
    CHECK(rows_are(laya::best_sentences(shan_shui_hua(), kChars, 2, 50),
                   {{kShan + kShui + kHua4, -1.125}, {kShan + kShui + kHua, -2.0}, {kShan + kShui4 + kHua4, -2.125},
                    {kShan1 + kShui + kHua4, -2.875}, {kShan + kShui4 + kHua, -3.0}, {kShan1 + kShui + kHua, -3.75},
                    {kShan1 + kShui4 + kHua4, -3.875}, {kShan1 + kShui4 + kHua, -4.75}}));
    // The count keeps the best rows (also between the slots: the best 4 rows of the first two
    // slots are all the best 4 rows need).
    CHECK(rows_are(laya::best_sentences(shan_shui_hua(), kChars, 3, 4),
                   {all[0], all[1], all[2], all[3]}));
    CHECK(rows_are(laya::best_sentences(shan_shui_hua(), kChars, 3, 1), {all[0]}));
    // One character a slot: each slot's own best.
    CHECK(rows_are(laya::best_sentences(shan_shui_hua(), kChars, 1, 9), {all[0]}));
    // The first slot alone.
    CHECK(rows_are(laya::best_sentences({shan_shui_hua()[0]}, kChars, 5, 5), {{kShan, -0.25}, {kShan1, -2.0}}));
    // Equal scores at the edge of per_slot: the character met first keeps its place (r, not s).
    CHECK(rows_are(laya::best_sentences({{-0.5f, -2.25f, -2.25f}}, {"q", "r", "s"}, 2, 2), {{"q", -0.5}, {"r", -2.25}}));
    CHECK(rows_are(laya::best_sentences({{-2.25f, -0.5f, -2.25f, -3.0f}}, {"q", "r", "s", "t"}, 2, 4), {{"r", -0.5}, {"q", -2.25}}));
    // Equal scores already in the list: the list is ordered by (score, index), largest first, so of
    // two equal characters the later one ranks higher and the earlier one is the first evicted.
    // (The code's rule, the same on Windows: per_slot 2 over q -1, r -1, then s -0.5 keeps s and r.)
    CHECK(rows_are(laya::best_sentences({{-1.0f, -1.0f, -0.5f}}, {"q", "r", "s"}, 2, 2), {{"s", -0.5}, {"r", -1.0}}));
    CHECK(rows_are(laya::best_sentences({{-1.0f, -1.0f, -1.0f, -0.5f}}, {"q", "r", "s", "t"}, 3, 1), {{"t", -0.5}}));
    const auto three = laya::best_sentences({{-1.0f, -1.0f, -1.0f, -0.5f}}, {"q", "r", "s", "t"}, 3, 3);
    CHECK(three.size() == 3 && three[0].text == "t");
    std::vector<std::string> kept;
    for (size_t i = 1; i < three.size(); ++i) kept.push_back(three[i].text);
    std::sort(kept.begin(), kept.end());
    CHECK((kept == std::vector<std::string>{"r", "s"}));  // q evicted (the order of the two -1 rows is not promised)
    // The same rule after a replacement: q -1, r -3 kept; s -1 takes r's place and, the later of
    // the two -1, ranks above q; t -0.5 then evicts q, not s.
    CHECK(rows_are(laya::best_sentences({{-1.0f, -3.0f, -1.0f, -0.5f}}, {"q", "r", "s", "t"}, 2, 2), {{"t", -0.5}, {"s", -1.0}}));
    // A row is one character per slot, whatever the length of the character in bytes.
    const auto wave = laya::best_sentences({{-0.5f, -0.75f}}, {"\xF0\x9F\x8C\x8A", "x"}, 2, 2);  // U+1F30A
    CHECK(rows_are(wave, {{"\xF0\x9F\x8C\x8A", -0.5}, {"x", -0.75}}));
}

void nothing_to_write() {
    Slots slots = shan_shui_hua();
    slots[2] = std::vector<float>(kChars.size(), kNo);
    CHECK(laya::best_sentences(slots, kChars, 3, 8).empty());  // a slot with no character: no row at all
    slots = shan_shui_hua();
    slots[0][0] = slots[0][1] = -1000.0f;
    CHECK(laya::best_sentences(slots, kChars, 3, 8).empty());
    CHECK(laya::best_sentences({}, kChars, 3, 8).empty());
    CHECK(laya::best_sentences(shan_shui_hua(), kChars, 0, 8).empty());
    CHECK(laya::best_sentences(shan_shui_hua(), kChars, 3, 0).empty());
    CHECK(laya::best_sentences(shan_shui_hua(), {}, 3, 8).empty());  // no characters
    // The edge of "can write": -1e3 and below cannot, anything above can.
    CHECK(laya::best_sentences({{-1000.0f}}, {"q"}, 1, 1).empty());
    CHECK(laya::best_sentences({{-1000.5f, -4000.0f}}, {"q", "r"}, 2, 2).empty());
    CHECK(rows_are(laya::best_sentences({{-999.75f}}, {"q"}, 1, 1), {{"q", -999.75}}));
    CHECK(rows_are(laya::best_sentences({{-3.0e5f, -6.5f, -1000.0f}}, {"q", "r", "s"}, 3, 3), {{"r", -6.5}}));
    // A slot longer than the character list: its extra scores belong to no character.
    CHECK(rows_are(laya::best_sentences({{-7.0f, -2.5f, -0.125f, -0.0625f}}, {"q", "r"}, 4, 4), {{"r", -2.5}, {"q", -7.0}}));
    // A slot shorter than the character list.
    CHECK(rows_are(laya::best_sentences({{-8.0f, -0.5f}, {-1.0f}}, {"q", "r", "s"}, 3, 3), {{"rq", -1.5}, {"qq", -9.0}}));
}

// Brute force: every row of the `per_slot` best characters of each slot, sorted.
std::vector<double> brute_force(const Slots& slots, size_t per_slot, size_t count) {
    std::vector<std::vector<float>> tops;
    for (const auto& slot : slots) {
        std::vector<float> writable;
        for (float p : slot)
            if (p > -1e3f) writable.push_back(p);
        std::sort(writable.begin(), writable.end(), std::greater<float>());
        if (writable.size() > per_slot) writable.resize(per_slot);
        if (writable.empty()) return {};
        tops.push_back(writable);
    }
    std::vector<double> sums = {0.0};
    for (const auto& top : tops) {
        std::vector<double> next;
        for (double s : sums)
            for (float p : top) next.push_back(s + static_cast<double>(p));
        sums = next;
    }
    std::sort(sums.begin(), sums.end(), std::greater<double>());
    if (sums.size() > count) sums.resize(count);
    return sums;
}

void against_brute_force() {
    uint64_t state = 0xD1B54A32D192ED03ull;
    auto next = [&] {
        state = state * 6364136223846793005ull + 1442695040888963407ull;
        return static_cast<double>(state >> 11) / static_cast<double>(1ull << 53);
    };
    int compared = 0;
    for (int round = 0; round < 300; ++round) {
        const size_t slot_count = 1 + static_cast<size_t>(next() * 5);
        const size_t char_count = 2 + static_cast<size_t>(next() * 7);
        std::vector<std::string> chars;
        for (size_t c = 0; c < char_count; ++c) chars.push_back("c" + std::to_string(c));
        Slots slots(slot_count);
        for (auto& slot : slots)
            for (size_t c = 0; c < char_count; ++c)
                slot.push_back(next() < 0.25 ? kNo : static_cast<float>(-12.0 * next()));
        const size_t per_slot = 1 + static_cast<size_t>(next() * 4);
        const size_t count = 1 + static_cast<size_t>(next() * 12);
        const auto rows = laya::best_sentences(slots, chars, per_slot, count);
        const auto want = brute_force(slots, per_slot, count);
        CHECK(rows.size() == want.size());
        for (size_t i = 0; i < rows.size() && i < want.size(); ++i) CHECK(near(rows[i].ln_p, want[i]));
        // Every row's own ln P is what sentence_ln_p gives for the characters it spells ("c3c0": 3, 0).
        for (const auto& row : rows) {
            std::vector<int> ids;
            for (size_t pos = 0; pos < row.text.size();) {
                size_t end = pos + 1;
                while (end < row.text.size() && std::isdigit(static_cast<unsigned char>(row.text[end]))) ++end;
                ids.push_back(std::stoi(row.text.substr(pos + 1, end - pos - 1)));
                pos = end;
            }
            double ln_p = 0.0;
            CHECK(ids.size() == slot_count);
            CHECK(laya::sentence_ln_p(slots, ids, ln_p) && near(ln_p, row.ln_p));
        }
        compared += static_cast<int>(rows.size());
    }
    CHECK(compared > 300);
}

void row_ln_p() {
    double ln_p = 99.0;
    CHECK(laya::sentence_ln_p(shan_shui_hua(), {0, 2, 5}, ln_p));  // 山水画
    CHECK(near(ln_p, -1.125));
    CHECK(laya::sentence_ln_p(shan_shui_hua(), {1, 3, 6}, ln_p));  // 衫睡话
    CHECK(near(ln_p, -7.0));
    // A character the head does not write (-1), or one the unit cannot spell: kUnwrittenLnP each.
    CHECK(laya::sentence_ln_p(shan_shui_hua(), {-1, 3, 2}, ln_p));  // -, 睡, 水 in the hua slot
    CHECK(near(ln_p, laya::kUnwrittenLnP - 1.5 + laya::kUnwrittenLnP));
    CHECK(laya::sentence_ln_p(shan_shui_hua(), {7, 2, 4}, ln_p));  // past the slot's scores, 水, 花
    CHECK(near(ln_p, laya::kUnwrittenLnP - 0.5 - 1.25));
    CHECK(laya::sentence_ln_p(shan_shui_hua(), {1000, -3, -1}, ln_p));
    CHECK(near(ln_p, 3 * laya::kUnwrittenLnP));
    // A Latin letter of a letter word (U盘): the slot's best character, or 0 in a slot that writes
    // none.
    CHECK(laya::kLatinLetterId == -2);
    CHECK(near(laya::slot_ln_p({-3.0f, -0.5f, -2.0f}, laya::kLatinLetterId), -0.5));
    CHECK(near(laya::latin_letter_ln_p({}), 0.0));
    // -1e3 exactly cannot be written, anything above it can.
    CHECK(laya::sentence_ln_p({{-1000.0f}}, {0}, ln_p) && near(ln_p, laya::kUnwrittenLnP));
    CHECK(laya::sentence_ln_p({{-999.75f, -4.0f}}, {0}, ln_p) && near(ln_p, -999.75));
    // One id per slot, or false.
    CHECK(!laya::sentence_ln_p(shan_shui_hua(), {0, 2}, ln_p));
    CHECK(!laya::sentence_ln_p(shan_shui_hua(), {0, 2, 5, 5}, ln_p));
    CHECK(!laya::sentence_ln_p(shan_shui_hua(), {}, ln_p));
    CHECK(laya::sentence_ln_p({}, {}, ln_p) && ln_p == 0.0);
    CHECK(laya::kUnwrittenLnP == -20.0);
}

}  // namespace

int main() {
    laya_test::guarded("worked_examples", worked_examples);
    laya_test::guarded("nothing_to_write", nothing_to_write);
    laya_test::guarded("against_brute_force", against_brute_force);
    laya_test::guarded("row_ln_p", row_ln_p);
    return laya_test::finish("laya_model_sentences_test");
}
