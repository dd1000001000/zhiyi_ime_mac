// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// engine/src/laya/ngram: the mapped word trigram model. The models are made here, written in the
// file format of ngram.h; every log10 probability is a multiple of 1/2048, so the file holds it
// exactly and the expected sums are exact. Hand-worked cases, then random small models against a
// plain enumeration of every split.

#include <laya/ngram.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <fstream>
#include <limits>
#include <map>
#include <random>
#include <string>
#include <thread>
#include <tuple>
#include <utility>
#include <vector>

#include "laya_test_util.h"

namespace {

using laya::Ngram;
using Words = std::vector<std::pair<std::string, double>>;

const double kLn10 = std::log(10.0);
const double kNothing = -std::numeric_limits<double>::infinity();

bool near(double got, double want) { return std::fabs(got - want) < 1e-9; }

// A model as text: unigrams and bigrams carry a backoff weight, trigrams do not. The maps sort
// bytewise, which is the order of the file's ids, so writing is a walk over each of them.
struct Lm {
    struct Entry {
        double p = 0.0;
        double backoff = 0.0;
    };
    std::map<std::string, Entry> words;
    std::map<std::pair<std::string, std::string>, Entry> bigrams;
    std::map<std::tuple<std::string, std::string, std::string>, double> trigrams;

    void word(const std::string& w, double p, double backoff = 0.0) { words[w] = {p, backoff}; }
    void bigram(const std::string& v, const std::string& w, double p, double backoff = 0.0) {
        bigrams[{v, w}] = {p, backoff};
    }
    // Needs the bigram (u, v).
    void trigram(const std::string& u, const std::string& v, const std::string& w, double p) {
        trigrams[{u, v, w}] = p;
    }
};

struct Image {
    std::string bytes;
    std::size_t word_bytes_at = 0;  // word_off[n1]
    std::size_t bigram_end_at = 0;  // bi_start[n1]
    std::size_t trigram_end_at = 0; // tri_start[n2]
};

std::int16_t quantised(double log10) {
    return static_cast<std::int16_t>(std::lround(log10 * 2048.0));
}

template <class T>
void append_array(std::string& out, const std::vector<T>& values) {
    while (out.size() % 8 != 0) out.push_back('\0');
    if (!values.empty()) {
        out.append(reinterpret_cast<const char*>(values.data()), values.size() * sizeof(T));
    }
}

Image build(const Lm& lm) {
    std::map<std::string, std::uint32_t> id;
    std::vector<std::uint32_t> word_off{0};
    std::vector<char> text;
    std::vector<std::int16_t> p1, b1;
    for (const auto& [w, entry] : lm.words) {
        id.emplace(w, static_cast<std::uint32_t>(id.size()));
        text.insert(text.end(), w.begin(), w.end());
        word_off.push_back(static_cast<std::uint32_t>(text.size()));
        p1.push_back(quantised(entry.p));
        b1.push_back(quantised(entry.backoff));
    }
    std::vector<std::uint32_t> bi_start(lm.words.size() + 1, 0), bi_w;
    std::vector<std::int16_t> bi_p, bi_b;
    for (const auto& [key, entry] : lm.bigrams) {
        ++bi_start[id.at(key.first) + 1];
        bi_w.push_back(id.at(key.second));
        bi_p.push_back(quantised(entry.p));
        bi_b.push_back(quantised(entry.backoff));
    }
    for (std::size_t i = 1; i < bi_start.size(); ++i) bi_start[i] += bi_start[i - 1];

    std::vector<std::uint32_t> tri_start{0}, tri_w;
    std::vector<std::int16_t> tri_p;
    for (const auto& bigram : lm.bigrams) {
        for (const auto& [key, p] : lm.trigrams) {
            if (std::get<0>(key) == bigram.first.first && std::get<1>(key) == bigram.first.second) {
                tri_w.push_back(id.at(std::get<2>(key)));
                tri_p.push_back(quantised(p));
            }
        }
        tri_start.push_back(static_cast<std::uint32_t>(tri_w.size()));
    }

    Image image;
    std::string& out = image.bytes;
    out = "ZYNGRAM1";
    const std::uint32_t counts[4] = {static_cast<std::uint32_t>(lm.words.size()),
                                     static_cast<std::uint32_t>(bi_w.size()),
                                     static_cast<std::uint32_t>(tri_w.size()), 0};
    out.append(reinterpret_cast<const char*>(counts), sizeof(counts));
    append_array(out, word_off);
    image.word_bytes_at = out.size() - 4;
    append_array(out, text);
    append_array(out, p1);
    append_array(out, b1);
    append_array(out, bi_start);
    image.bigram_end_at = out.size() - 4;
    append_array(out, bi_w);
    append_array(out, bi_p);
    append_array(out, bi_b);
    append_array(out, tri_start);
    image.trigram_end_at = out.size() - 4;
    append_array(out, tri_w);
    append_array(out, tri_p);
    return image;
}

// A plain write: many files are made here and none needs to survive a power cut.
void put(const std::string& path, const std::string& bytes) {
    std::ofstream file(path, std::ios::binary | std::ios::trunc);
    file.write(bytes.data(), static_cast<std::streamsize>(bytes.size()));
    file.close();
    CHECK(!file.fail());
}

// Writes the model to its own file and opens it.
void load(Ngram& ngram, const laya_test::TempDir& temp, const std::string& name, const Lm& lm) {
    const std::string path = temp.file(name + ".ngram");
    put(path, build(lm).bytes);
    CHECK(ngram.open(path));
}

double one(const Ngram& ngram, const std::string& context, const std::string& text) {
    const std::vector<double> scores = ngram.score(context, {text});
    CHECK(scores.size() == 1);
    return scores.empty() ? 0.0 : scores[0];
}

// score() is a natural logarithm; the expectations are written in log10 as the model is.
bool scores(const Ngram& ngram, const std::string& context, const std::string& text,
            double log10) {
    const double got = one(ngram, context, text);
    if (!near(got, log10 * kLn10)) {
        std::printf("score(\"%s\", \"%s\"): log10 %.12f, want %.12f\n", context.c_str(),
                    text.c_str(), got / kLn10, log10);
        return false;
    }
    return true;
}

const std::pair<std::string, double>* find(const Words& words, const std::string& word) {
    for (const auto& entry : words) {
        if (entry.first == word) return &entry;
    }
    return nullptr;
}

bool has_value(const Words& words, const std::string& word, double probability) {
    const auto* entry = find(words, word);
    if (!entry || !near(entry->second, std::log(probability))) {
        std::printf("next word %s: %s %.12f, want %.12f\n", word.c_str(),
                    entry ? "ln p" : "absent", entry ? entry->second : 0.0, std::log(probability));
        return false;
    }
    return true;
}

std::vector<std::string> names(const Words& words) {
    std::vector<std::string> out;
    for (const auto& entry : words) out.push_back(entry.first);
    return out;
}

// Clouds and a sea.
Lm sea_of_clouds() {
    Lm lm;
    lm.word("<unk>", -4.0, -1.0);  // a backoff, so that a stray unknown word in a history shows
    lm.word("云", -1.0, -0.5);
    lm.word("海", -1.5);
    lm.word("云海", -3.0);
    lm.word("很", -2.0);
    lm.word("美", -2.5, -0.25);
    lm.bigram("云", "海", -0.25, -0.125);
    lm.bigram("很", "美", -0.5, -0.5);
    lm.trigram("云", "海", "很", -0.75);
    return lm;
}

void lookups_and_backoff(const laya_test::TempDir& temp) {
    const Lm lm = sea_of_clouds();
    const std::string path = temp.file("backoff.ngram");
    put(path, build(lm).bytes);
    Ngram ngram;
    CHECK(ngram.open(path));
    CHECK(ngram.is_open());
    CHECK(ngram.bytes() == build(lm).bytes.size());

    std::int64_t expected_id = 0;
    for (const auto& entry : lm.words) CHECK(ngram.word(entry.first) == expected_id++);
    CHECK(ngram.word("山") == -1);
    CHECK(ngram.word("云海很") == -1);
    CHECK(ngram.word("<un") == -1);
    CHECK(ngram.word("") == -1);

    const std::int64_t cloud = ngram.word("云"), sea = ngram.word("海"), very = ngram.word("很"),
                       fine = ngram.word("美");
    CHECK(ngram.log10_p(-1, sea) == -1.5);
    CHECK(ngram.log10_p(cloud, sea) == -0.25);
    CHECK(ngram.log10_p(cloud, fine) == -0.5 + -2.5);  // backoff of 云, unigram of 美
    CHECK(ngram.log10_p(-1, -1, very) == -2.0);
    CHECK(ngram.log10_p(cloud, -1, very) == -2.0);
    CHECK(ngram.log10_p(-1, cloud, sea) == -0.25);
    CHECK(ngram.log10_p(cloud, sea, very) == -0.75);          // the trigram
    CHECK(ngram.log10_p(cloud, sea, fine) == -0.125 + -2.5);  // backoff of (云, 海), then of 海
    CHECK(ngram.log10_p(very, fine, very) == -0.5 + (-0.25 + -2.0));
    CHECK(ngram.log10_p(sea, very, fine) == -0.5);  // no bigram (海, 很): nothing to back off by
}

void hand_worked_scores(const laya_test::TempDir& temp) {
    Ngram ngram;
    load(ngram, temp, "sea", sea_of_clouds());

    CHECK(scores(ngram, "", "云海", -1.25));  // 云 + 海 beats the word 云海 (-3)
    CHECK(scores(ngram, "", "海云", -2.5));
    CHECK(scores(ngram, "", "云美", -4.0));
    CHECK(scores(ngram, "", "雾", -4.0));     // a character of no word is <unk>
    CHECK(scores(ngram, "", "云雾", -5.5));
    CHECK(scores(ngram, "云", "", 0.0));
    CHECK(scores(ngram, "", "", 0.0));
    CHECK(scores(ngram, "云", "海", -0.25));
    // After 云海 the better split of the context (云, 海) carries the trigram.
    CHECK(scores(ngram, "云海", "很", -0.75));
    CHECK(scores(ngram, "云海", "美", -2.625));
    CHECK(scores(ngram, "海很", "美", -0.5));
    CHECK(scores(ngram, "很美", "很", -2.75));

    // Only the last line of the context is read; either line end closes a line.
    CHECK(scores(ngram, "很", "美", -0.5));
    CHECK(scores(ngram, "云海\n很", "美", -0.5));
    CHECK(scores(ngram, "云海\r很", "美", -0.5));
    CHECK(scores(ngram, "云海\r\n很", "美", -0.5));
    CHECK(scores(ngram, "很\n", "美", -2.5));
    CHECK(scores(ngram, "很\r", "美", -2.5));

    const std::vector<std::string> texts = {"很", "美", "", "雾云", "很"};
    const std::vector<double> together = ngram.score("云海", texts);
    CHECK(together.size() == texts.size());
    for (std::size_t i = 0; i < together.size() && i < texts.size(); ++i) {
        CHECK(together[i] == one(ngram, "云海", texts[i]));
    }
    CHECK(ngram.score("云海", {}).empty());
}

void words_do_not_cross_into_the_text(const laya_test::TempDir& temp) {
    Lm lm;
    lm.word("<unk>", -5.0);
    lm.word("星", -3.0);
    lm.word("河", -3.0);
    lm.word("星河", -0.5);
    Ngram ngram;
    load(ngram, temp, "river", lm);
    CHECK(scores(ngram, "", "星河", -0.5));
    CHECK(scores(ngram, "星", "河", -3.0));
    CHECK(scores(ngram, "星河", "星", -3.0));
}

void long_words_and_no_unk(const laya_test::TempDir& temp) {
    Lm lm;
    lm.word("<unk>", -2.0);
    lm.word("一二三四五六七八", -0.125);
    lm.word("一二三四五六七八九", -0.125);  // nine characters: never looked up
    Ngram ngram;
    load(ngram, temp, "long", lm);
    CHECK(scores(ngram, "", "一二三四五六七八", -0.125));
    CHECK(scores(ngram, "", "一二三四五六七八九", -2.125));

    // Without <unk>, the first word (bytewise: 乙 sorts before 甲) stands for an unknown one.
    Lm bare;
    bare.word("甲", -1.0);
    bare.word("乙", -3.0);
    Ngram without;
    load(without, temp, "bare", bare);
    CHECK(without.word("乙") == 0);
    CHECK(scores(without, "", "丙", -3.0));
    CHECK(scores(without, "", "甲丙", -4.0));
}

// Only the last 12 characters of the context are read. A word of 8 and one of 5 are 13.
void context_window(const laya_test::TempDir& temp) {
    const std::string eight = "甲乙丙丁戊己庚辛";
    const std::string seven = "乙丙丁戊己庚辛";  // the last seven of them
    const std::string five = "子丑寅卯辰";
    Lm lm;
    lm.word("<unk>", -4.0);
    lm.word(eight, -1.0);
    lm.word(seven, -1.0);
    lm.word(five, -1.0);
    lm.word("午后", -3.0);
    lm.bigram(eight, five, -1.0);
    lm.bigram(seven, five, -1.0);
    lm.trigram(eight, five, "午后", -0.125);
    lm.trigram(seven, five, "午后", -0.25);
    Ngram ngram;
    load(ngram, temp, "window", lm);

    CHECK(scores(ngram, seven + five, "午后", -0.25));  // 12: all of it is read
    CHECK(scores(ngram, eight + five, "午后", -0.25));  // 13: the first character is not
    CHECK(scores(ngram, "云云云云云" + seven + five, "午后", -0.25));

    for (const std::string& context : {seven + five, eight + five}) {
        const Words next = ngram.next_words(context, 10);
        CHECK(has_value(next, "午后", std::pow(10.0, -0.25)));
    }
}

// Eleven states end after five characters; eight are kept. The one that matters, (丁, 戊), is the
// only one with a good way on to 己. Its score is -3.5, and eight or seven others are better.
void beam_of_eight(const laya_test::TempDir& temp) {
    const std::vector<std::string> chars = {"甲", "乙", "丙", "丁", "戊"};
    Lm lm;
    lm.word("<unk>", -9.0);
    for (std::size_t from = 0; from < chars.size(); ++from) {
        std::string word;
        for (std::size_t to = from; to < chars.size(); ++to) {
            word += chars[to];
            lm.word(word, -1.0);
        }
    }
    lm.word("己", -6.0);
    lm.bigram("丁", "戊", -1.5);
    lm.bigram("丙", "丁戊", -4.0);  // two states pushed below (丁, 戊)
    lm.bigram("丙丁", "戊", -4.0);
    lm.trigram("丁", "戊", "己", 0.0);

    Ngram ninth;
    load(ninth, temp, "beam-ninth", lm);
    CHECK(scores(ninth, "", "甲乙丙丁戊己", -7.0));  // (丁, 戊) dropped: one word, then 己

    lm.bigram("乙丙丁", "戊", -4.0);  // a third one: (丁, 戊) is now eighth
    Ngram eighth;
    load(eighth, temp, "beam-eighth", lm);
    CHECK(scores(eighth, "", "甲乙丙丁戊己", -3.5));
}

// Of states with equal scores at the beam's edge, the ones reached first stay. Every substring of
// eight characters is a word of -1, so after the eighth there are 29 states: one of -1, seven of -2
// (the first word starts the text) and twenty-one of -3. Four of the -2 are pushed down, which
// leaves four places for the equal ones. These are reached by where the last word starts, then by
// where the word before it starts: [1,2) [1,3) [2,3) [1,4) stay, [2,4) is the first one out.
void beam_ties_stay_in_the_order_reached(const laya_test::TempDir& temp) {
    const std::vector<std::string> chars = {"甲", "乙", "丙", "丁", "戊", "己", "庚", "辛"};
    const auto span = [&](std::size_t from, std::size_t to) {
        std::string word;
        for (std::size_t i = from; i < to; ++i) word += chars[i];
        return word;
    };
    Lm base;
    base.word("<unk>", -9.0);
    for (std::size_t from = 0; from < chars.size(); ++from) {
        for (std::size_t to = from + 1; to <= chars.size(); ++to) base.word(span(from, to), -1.0);
    }
    base.word("壬", -6.0);
    for (std::size_t middle = 4; middle < 8; ++middle) {
        base.bigram(span(0, middle), span(middle, 8), -5.0);
    }

    struct Case {
        std::size_t from, middle;  // the state: the words [from, middle) and [middle, 8)
        double want;               // with a way on to 壬 from it alone
    };
    for (const Case& c : {Case{1, 2, -3.0}, Case{1, 4, -3.0}, Case{2, 4, -7.0},
                          Case{6, 7, -7.0}}) {
        Lm lm = base;
        lm.bigram(span(c.from, c.middle), span(c.middle, 8), -1.0);  // changes no score
        lm.trigram(span(c.from, c.middle), span(c.middle, 8), "壬", 0.0);
        Ngram ngram;
        load(ngram, temp, "ties", lm);
        CHECK(scores(ngram, "", span(0, 8) + "壬", c.want));
    }
}

// Next words are words of two to six characters of U+4E00..U+9FFF.
void next_words_filter_and_order(const laya_test::TempDir& temp) {
    Lm lm;
    lm.word("<unk>", -0.125);
    lm.word("云", -0.25);                  // one character
    lm.word("云云云云云云云", -0.25);      // seven
    lm.word("云a", -0.25);
    lm.word("ab", -0.25);
    lm.word("かな", -0.25);
    lm.word("㐀㐀", -0.25);        // extension A, before the range
    lm.word("䷿䷿", -0.25);        // the last code point before it
    lm.word("ꀀꀀ", -0.25);        // the first after it
    lm.word("\U00020000\U00020000", -0.25);
    lm.word("一一", -0.5);         // the first of the range
    lm.word("鿿鿿", -1.0);         // the last
    lm.word("云云云云云云", -1.5);         // six
    lm.word("天气", -2.0);                 // three equal ones: in the order of their ids
    lm.word("地方", -2.0);
    lm.word("风景", -2.0);
    lm.word("道路", -2.5);
    Ngram ngram;
    load(ngram, temp, "filter", lm);

    std::vector<std::string> equal = {"天气", "地方", "风景"};
    std::sort(equal.begin(), equal.end());
    const std::vector<std::string> want = {"一一", "鿿鿿", "云云云云云云",
                                           equal[0], equal[1], equal[2], "道路"};
    const Words all = ngram.next_words("", 100);
    CHECK(names(all) == want);
    CHECK(has_value(all, "一一", std::pow(10.0, -0.5)));
    CHECK(has_value(all, "道路", std::pow(10.0, -2.5)));

    for (std::size_t k = 1; k <= want.size(); ++k) {
        const auto end = want.begin() + static_cast<std::ptrdiff_t>(k);
        CHECK(names(ngram.next_words("", k)) == std::vector<std::string>(want.begin(), end));
    }
    CHECK(ngram.next_words("", 0).empty());

    // Without <unk> the word standing for it is not offered, whatever it looks like.
    Lm bare;
    bare.word("一一", -0.5);
    bare.word("二二", -1.0);
    bare.bigram("二二", "一一", -0.125);  // nor when a bigram leads to it
    Ngram without;
    load(without, temp, "bare-next", bare);
    CHECK(without.word("一一") == 0);
    CHECK(names(without.next_words("", 5)) == std::vector<std::string>{"二二"});
    CHECK(names(without.next_words("二二", 5)) == std::vector<std::string>{"二二"});
}

// A word's probability is summed over the context's states, each weighted against the best.
void next_words_sum_over_states(const laya_test::TempDir& temp) {
    Lm lm;
    lm.word("<unk>", -9.0, -1.0);
    lm.word("甲", -0.5);
    lm.word("乙", -1.0, -0.5);
    lm.word("甲乙", -1.0);
    lm.word("星河", -2.0);
    lm.word("河水", -2.5);
    lm.word("水面", -3.0);
    lm.bigram("甲乙", "星河", -0.25);
    lm.bigram("乙", "河水", -0.25);
    Ngram ngram;
    load(ngram, temp, "sum", lm);

    // States: 甲乙 as one word (-1, the best) and 甲 + 乙 (-1.5, weight 10^-0.5).
    const auto ten = [](double x) { return std::pow(10.0, x); };
    const Words next = ngram.next_words("甲乙", 10);
    CHECK(names(next) == (std::vector<std::string>{"星河", "河水", "甲乙", "水面"}));
    CHECK(has_value(next, "星河", ten(-0.25) + ten(-0.5) * ten(-0.5 - 2.0)));
    CHECK(has_value(next, "河水", ten(-2.5) + ten(-0.5) * ten(-0.25)));
    CHECK(has_value(next, "甲乙", ten(-1.0) + ten(-0.5) * ten(-0.5 - 1.0)));
    CHECK(has_value(next, "水面", ten(-3.0) + ten(-0.5) * ten(-0.5 - 3.0)));

    CHECK(ngram.next_words("别的一行\n甲乙", 10) == next);
    CHECK(ngram.next_words("别的一行\r甲乙", 10) == next);
    CHECK(ngram.next_words("甲乙\n", 10) == ngram.next_words("", 10));
    CHECK(ngram.next_words("甲乙\r", 10) == ngram.next_words("", 10));
}

// Seven states end the context 甲乙丙丁: one of -1, three of -2, three of -3. Four are read.
void next_words_from_four_states(const laya_test::TempDir& temp) {
    const std::vector<std::string> chars = {"甲", "乙", "丙", "丁"};
    Lm lm;
    lm.word("<unk>", -9.0);
    for (std::size_t from = 0; from < chars.size(); ++from) {
        std::string word;
        for (std::size_t to = from; to < chars.size(); ++to) {
            word += chars[to];
            lm.word(word, -1.0);
        }
    }
    lm.word("远方", -9.0);
    lm.word("近处", -9.0);
    lm.bigram("甲乙丙", "丁", -1.0);  // the same score as without it: only for the trigrams
    lm.bigram("丙", "丁", -1.0);
    lm.trigram("甲乙丙", "丁", "近处", 0.0);  // on a state of -2: read
    lm.trigram("丙", "丁", "远方", 0.0);      // on a state of -3: not read
    Ngram ngram;
    load(ngram, temp, "states", lm);

    const Words next = ngram.next_words("甲乙丙丁", 100);
    const double rare = 1e-9;
    CHECK(has_value(next, "近处", rare * 1.2 + 0.1));
    CHECK(has_value(next, "远方", rare * 1.3));
}

// The word number i of a long list: two characters, all different.
std::string numbered(int i) {
    const auto utf8 = [](int code) {
        std::string out;
        out += static_cast<char>(0xE0 | (code >> 12));
        out += static_cast<char>(0x80 | ((code >> 6) & 0x3F));
        out += static_cast<char>(0x80 | (code & 0x3F));
        return out;
    };
    return utf8(0x5000 + i / 100) + utf8(0x6000 + i % 100);
}

// 3002 words, each a little less likely than the one before. The last two are past the 3000
// most likely; a bigram and a trigram bring them back after their context.
Lm many_words() {
    Lm lm;
    lm.word("<unk>", -9.0);
    lm.word("甲", -1.0);
    lm.word("乙", -1.0);
    for (int i = 0; i < 3002; ++i) lm.word(numbered(i), -1.0 - i / 2048.0);
    lm.bigram("甲", numbered(3000), -0.5);
    lm.bigram("乙", "甲", -1.0);
    lm.trigram("乙", "甲", numbered(3001), -0.25);
    return lm;
}

void next_words_beyond_the_common_ones(const laya_test::TempDir& temp) {
    Ngram ngram;
    load(ngram, temp, "many", many_words());

    const Words plain = ngram.next_words("", 5000);
    CHECK(plain.size() == 3000);
    CHECK(!plain.empty() && plain.front().first == numbered(0));
    CHECK(!plain.empty() && plain.back().first == numbered(2999));
    CHECK(!find(plain, numbered(3000)) && !find(plain, numbered(3001)));

    const Words after_one = ngram.next_words("甲", 5000);
    CHECK(after_one.size() == 3001);
    CHECK(!after_one.empty() && after_one.front().first == numbered(3000));
    CHECK(has_value(after_one, numbered(3000), std::pow(10.0, -0.5)));
    CHECK(!find(after_one, numbered(3001)));

    const Words after_two = ngram.next_words("乙甲", 5000);
    CHECK(after_two.size() == 3002);
    CHECK(has_value(after_two, numbered(3001), std::pow(10.0, -0.25)));
    CHECK(after_two.size() > 1 && after_two[0].first == numbered(3001) &&
          after_two[1].first == numbered(3000));
}

void first_use_from_several_threads(const laya_test::TempDir& temp) {
    const std::string path = temp.file("threads.ngram");
    put(path, build(many_words()).bytes);
    Ngram reference;
    CHECK(reference.open(path));
    const Words want_next = reference.next_words("甲", 12);
    const std::vector<double> want_scores = reference.score("乙甲", {numbered(3001), numbered(5)});
    CHECK(want_next.size() == 12);

    for (int round = 0; round < 10; ++round) {
        Ngram fresh;  // its list of common words is made by whichever thread comes first
        CHECK(fresh.open(path));
        std::vector<std::thread> threads;
        for (int t = 0; t < 8; ++t) {
            threads.emplace_back([&] {
                CHECK(fresh.next_words("甲", 12) == want_next);
                CHECK(fresh.score("乙甲", {numbered(3001), numbered(5)}) == want_scores);
            });
        }
        for (std::thread& thread : threads) thread.join();
    }
}

void closed(const Ngram& ngram) {
    CHECK(!ngram.is_open());
    CHECK(ngram.word("云") == -1);
    CHECK(ngram.score("云", {"海", ""}) == (std::vector<double>{kNothing, kNothing}));
    CHECK(ngram.next_words("云", 5).empty());
}

std::string with_u32(std::string bytes, std::size_t at, std::uint32_t value) {
    std::memcpy(&bytes[at], &value, sizeof(value));
    return bytes;
}

void files_that_are_not_models(const laya_test::TempDir& temp) {
    Ngram ngram;
    closed(ngram);
    CHECK(!ngram.open(temp.file("missing.ngram")));
    closed(ngram);

    const Image good = build(sea_of_clouds());
    const std::string path = temp.file("bad.ngram");
    const auto refused = [&](const std::string& bytes) {
        put(path, bytes);
        Ngram candidate;
        const bool opened = candidate.open(path);
        return !opened && !candidate.is_open();
    };
    // Cut anywhere, the last array no longer fits.
    for (std::size_t length = 0; length < good.bytes.size(); ++length) {
        const bool ok = refused(good.bytes.substr(0, length));
        if (!ok) std::printf("accepted when cut to %zu bytes\n", length);
        CHECK(ok);
    }
    std::string foreign = good.bytes;
    foreign[7] = '2';
    CHECK(refused(foreign));
    for (const std::size_t count_at : {std::size_t{8}, std::size_t{12}, std::size_t{16}}) {
        CHECK(refused(with_u32(good.bytes, count_at, 0xFFFFFFFFu)));
        CHECK(refused(with_u32(good.bytes, count_at, 100000u)));
    }
    CHECK(refused(with_u32(good.bytes, good.word_bytes_at, 0x7FFFFFFFu)));
    CHECK(refused(with_u32(good.bytes, good.bigram_end_at, 1)));   // there are 2 bigrams
    CHECK(refused(with_u32(good.bytes, good.trigram_end_at, 0)));  // and 1 trigram
    CHECK(refused(build(Lm{}).bytes));                             // well formed, but of no word

    // A failed open leaves the object closed, and it can be opened again afterwards.
    const std::string valid = temp.file("valid.ngram");
    put(valid, good.bytes);
    CHECK(ngram.open(valid));
    CHECK(ngram.is_open());
    CHECK(!ngram.open(temp.file("missing.ngram")));
    closed(ngram);
    CHECK(ngram.open(valid));
    CHECK(scores(ngram, "云", "海", -0.25));
}

// The expectation for a random model: every split of the context and of the text (words of the
// model, and the unknown word for a character that is no word by itself), summed by the backoff
// rules. At most five characters, so the model's beam never has to drop anything.
class Enumeration {
public:
    explicit Enumeration(const Lm& lm) : lm_(lm) {}

    double log10(const std::vector<std::string>& context,
                 const std::vector<std::string>& text) const {
        double alone = kNothing, both = kNothing;
        walk(context, 0, "", "", 0.0,
             [&](const std::string& u, const std::string& v, double before) {
                 alone = std::max(alone, before);
                 walk(text, 0, u, v, before,
                      [&](const std::string&, const std::string&, double total) {
                          both = std::max(both, total);
                      });
             });
        return both - alone;
    }

private:
    double bigram(const std::string& v, const std::string& w) const {
        const auto found = lm_.bigrams.find({v, w});
        if (found != lm_.bigrams.end()) return found->second.p;
        return lm_.words.at(v).backoff + lm_.words.at(w).p;
    }
    double probability(const std::string& u, const std::string& v, const std::string& w) const {
        if (v.empty()) return lm_.words.at(w).p;
        if (u.empty()) return bigram(v, w);
        const auto context = lm_.bigrams.find({u, v});
        if (context == lm_.bigrams.end()) return bigram(v, w);
        const auto found = lm_.trigrams.find({u, v, w});
        if (found != lm_.trigrams.end()) return found->second;
        return context->second.backoff + bigram(v, w);
    }
    template <class Done>
    void walk(const std::vector<std::string>& chars, std::size_t at, const std::string& u,
              const std::string& v, double sum, const Done& done) const {
        if (at == chars.size()) {
            done(u, v, sum);
            return;
        }
        std::string word;
        bool single = false;
        for (std::size_t end = at + 1; end <= chars.size(); ++end) {
            word += chars[end - 1];
            if (!lm_.words.count(word)) continue;
            single = single || end == at + 1;
            walk(chars, end, v, word, sum + probability(u, v, word), done);
        }
        if (!single) {
            const std::string unknown =
                lm_.words.count("<unk>") ? std::string("<unk>") : lm_.words.begin()->first;
            walk(chars, at + 1, v, unknown, sum + probability(u, v, unknown), done);
        }
    }

    const Lm& lm_;
};

void random_models(const laya_test::TempDir& temp) {
    const std::vector<std::string> alphabet = {"云", "山", "水", "石"};  // 石 is in no word
    std::vector<std::string> possible;
    for (int a = 0; a < 3; ++a) {
        possible.push_back(alphabet[a]);
        for (int b = 0; b < 3; ++b) {
            possible.push_back(alphabet[a] + alphabet[b]);
            for (int c = 0; c < 3; ++c) {
                possible.push_back(alphabet[a] + alphabet[b] + alphabet[c]);
            }
        }
    }

    std::mt19937 random(20261);
    const auto below = [&](std::uint32_t n) { return static_cast<std::uint32_t>(random() % n); };
    const auto log10 = [&] { return -static_cast<double>(below(65)) / 16.0; };  // -4 .. 0
    int compared = 0, wrong = 0;
    for (int round = 0; round < 60; ++round) {
        Lm lm;
        if (round % 3 != 0) lm.word("<unk>", log10(), log10());
        for (const std::string& word : possible) {
            if (below(100) < 45) lm.word(word, log10(), log10());
        }
        if (lm.words.empty()) lm.word("云", log10(), log10());
        std::vector<std::string> known;
        for (const auto& entry : lm.words) known.push_back(entry.first);
        const auto any = [&] { return known[below(static_cast<std::uint32_t>(known.size()))]; };
        for (int i = 0; i < 80; ++i) lm.bigram(any(), any(), log10(), log10());
        std::vector<std::pair<std::string, std::string>> pairs;
        for (const auto& entry : lm.bigrams) pairs.push_back(entry.first);
        for (int i = 0; i < 80; ++i) {
            const auto& pair = pairs[below(static_cast<std::uint32_t>(pairs.size()))];
            lm.trigram(pair.first, pair.second, any(), log10());
        }

        Ngram ngram;
        load(ngram, temp, "random", lm);
        const Enumeration expected(lm);
        for (int query = 0; query < 40; ++query) {
            std::vector<std::string> context(below(3)), text(1 + below(3));
            std::string context_text, text_text;
            for (std::string& c : context) context_text += c = alphabet[below(4)];
            for (std::string& c : text) text_text += c = alphabet[below(4)];
            const double want = expected.log10(context, text) * kLn10;
            const double got = one(ngram, context_text, text_text);
            ++compared;
            if (!near(got, want) && ++wrong <= 5) {
                std::printf("round %d (\"%s\", \"%s\"): %.12f, want %.12f\n", round,
                            context_text.c_str(), text_text.c_str(), got, want);
            }
        }
    }
    CHECK(compared == 2400);
    CHECK(wrong == 0);
}

}  // namespace

int main() {
    const laya_test::TempDir temp("laya-ngram");
    laya_test::guarded("lookups_and_backoff", [&] { lookups_and_backoff(temp); });
    laya_test::guarded("hand_worked_scores", [&] { hand_worked_scores(temp); });
    laya_test::guarded("text_boundary", [&] { words_do_not_cross_into_the_text(temp); });
    laya_test::guarded("long_words_and_no_unk", [&] { long_words_and_no_unk(temp); });
    laya_test::guarded("context_window", [&] { context_window(temp); });
    laya_test::guarded("beam_of_eight", [&] { beam_of_eight(temp); });
    laya_test::guarded("beam_ties", [&] { beam_ties_stay_in_the_order_reached(temp); });
    laya_test::guarded("next_filter", [&] { next_words_filter_and_order(temp); });
    laya_test::guarded("next_sum", [&] { next_words_sum_over_states(temp); });
    laya_test::guarded("next_states", [&] { next_words_from_four_states(temp); });
    laya_test::guarded("next_many", [&] { next_words_beyond_the_common_ones(temp); });
    laya_test::guarded("threads", [&] { first_use_from_several_threads(temp); });
    laya_test::guarded("not_models", [&] { files_that_are_not_models(temp); });
    laya_test::guarded("random_models", [&] { random_models(temp); });
    return laya_test::finish("laya_ngram_test");
}
