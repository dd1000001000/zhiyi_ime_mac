// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// engine/src/laya/continuation_cache.h: the two-generation cache bounded in bytes. An entry costs
// its key's length plus cache_bytes of its value. The cache is not thread safe (the caller locks),
// so nothing here uses threads.

#include <laya/continuation_cache.h>

#include <memory>
#include <string>
#include <vector>

#include "laya_test_util.h"

namespace {

// A value that states its own size, and counts how many of it are alive.
struct Parcel {
    Parcel(std::size_t weight_in, int* alive_in) : weight(weight_in), alive(alive_in) {
        if (alive) ++*alive;
    }
    ~Parcel() {
        if (alive) --*alive;
    }
    Parcel(const Parcel&) = delete;
    Parcel& operator=(const Parcel&) = delete;

    std::size_t weight;
    int* alive;
};

std::size_t cache_bytes(const Parcel& parcel) { return parcel.weight; }

using Parcels = laya::GenerationCache<Parcel>;

// With one-letter keys a parcel of `weight` costs weight + 1 bytes.
Parcels::Value parcel(std::size_t weight, int* alive = nullptr) {
    return std::make_shared<const Parcel>(weight, alive);
}

void size_of_scores() {
    using Scores = std::vector<std::vector<float>>;
    CHECK(laya::cache_bytes(Scores{}) == 0);
    CHECK(laya::cache_bytes(Scores{{}, {}}) == 0);
    CHECK(laya::cache_bytes(Scores{{1.f, 2.f, 3.f}, {}, {4.f, 5.f}}) == 5 * sizeof(float));
}

void find_and_insert() {
    Parcels cache(100);
    CHECK(cache.bytes() == 0);
    CHECK(cache.find("a") == nullptr);

    const Parcels::Value first = parcel(10);
    cache.insert("a", first);
    CHECK(cache.bytes() == 11);
    CHECK(cache.find("a") == first);
    CHECK(cache.bytes() == 11);  // finding in the newer generation changes nothing
    CHECK(cache.find("b") == nullptr);

    cache.insert("long key", parcel(4));
    CHECK(cache.bytes() == 11 + 8 + 4);

    // The same key again: replaced, and counted once.
    const Parcels::Value second = parcel(30);
    cache.insert("a", second);
    CHECK(cache.find("a") == second);
    CHECK(cache.bytes() == 31 + 12);

    cache.insert("n", nullptr);  // no value: the key alone is counted
    CHECK(cache.bytes() == 31 + 12 + 1);
}

// Limit 30: three entries of 10 bytes fill a generation exactly; the next one starts a new one.
void generations() {
    int alive = 0;
    Parcels cache(30);
    cache.insert("a", parcel(9, &alive));
    cache.insert("b", parcel(9, &alive));
    cache.insert("c", parcel(9, &alive));
    CHECK(cache.bytes() == 30);
    CHECK(alive == 3);

    cache.insert("d", parcel(9, &alive));  // a, b, c become the older generation
    CHECK(cache.bytes() == 40);
    CHECK(alive == 4);

    cache.insert("e", parcel(9, &alive));
    cache.insert("f", parcel(9, &alive));
    CHECK(cache.bytes() == 60);  // two full generations: the most it holds of small entries
    CHECK(alive == 6);

    cache.insert("g", parcel(9, &alive));  // d, e, f become older; a, b, c are gone
    CHECK(cache.bytes() == 40);
    CHECK(alive == 4);
    CHECK(cache.find("a") == nullptr);
    CHECK(cache.find("b") == nullptr);
    CHECK(cache.find("c") == nullptr);
}

void a_found_value_moves_to_the_newer_generation() {
    int alive = 0;
    Parcels cache(30);
    const Parcels::Value a = parcel(9);
    cache.insert("a", a);
    cache.insert("b", parcel(9, &alive));
    cache.insert("c", parcel(9, &alive));
    cache.insert("d", parcel(9, &alive));  // older: a b c; newer: d

    CHECK(cache.find("a") == a);  // older: b c; newer: d a
    CHECK(cache.bytes() == 40);   // moved, not copied

    cache.insert("e", parcel(9, &alive));  // newer: d a e, which is exactly full
    CHECK(cache.bytes() == 50);
    cache.insert("f", parcel(9, &alive));  // older: d a e; newer: f; b and c are gone
    CHECK(cache.bytes() == 40);
    CHECK(alive == 3);  // d e f
    CHECK(cache.find("b") == nullptr);
    CHECK(cache.find("c") == nullptr);
    CHECK(cache.find("a") == a);  // used, so it outlived the entries inserted with it
}

// Moving a value up can itself fill the newer generation.
void a_move_can_start_a_new_generation() {
    Parcels cache(20);
    cache.insert("a", parcel(9));
    cache.insert("b", parcel(9));
    cache.insert("c", parcel(9));
    cache.insert("d", parcel(9));  // older: a b; newer: c d (full)

    CHECK(cache.find("a") != nullptr);  // older: c d; newer: a; b is gone with its generation
    CHECK(cache.bytes() == 30);
    CHECK(cache.find("b") == nullptr);
    CHECK(cache.find("a") != nullptr);
    CHECK(cache.find("c") != nullptr);
}

void an_entry_over_the_limit() {
    Parcels cache(10);
    const Parcels::Value big = parcel(500);
    cache.insert("a", big);  // alone in an empty generation: taken
    CHECK(cache.find("a") == big);
    CHECK(cache.bytes() == 501);

    cache.insert("b", parcel(1));  // the big one steps back
    CHECK(cache.bytes() == 503);
    cache.insert("c", parcel(700));  // and goes, as the next big one takes a generation
    CHECK(cache.bytes() == 2 + 701);
    CHECK(cache.find("a") == nullptr);

    // Replacing the only newer entry with a big one leaves the older generation where it is.
    Parcels replaced(20);
    replaced.insert("a", parcel(9));
    replaced.insert("b", parcel(9));
    replaced.insert("c", parcel(9));  // older: a b; newer: c
    replaced.insert("c", parcel(100));
    CHECK(replaced.bytes() == 20 + 101);
    CHECK(replaced.find("a") != nullptr);

    Parcels nothing(0);
    nothing.insert("x", parcel(0));
    CHECK(nothing.find("x") != nullptr);
}

// A key inserted again while its old value is in the older generation: the new value is the one
// found, now and after the generations change.
void the_newest_value_wins() {
    Parcels cache(20);
    cache.insert("k", parcel(9));
    cache.insert("x", parcel(9));
    cache.insert("y", parcel(9));  // older: k x; newer: y
    const Parcels::Value fresh = parcel(5);
    cache.insert("k", fresh);      // newer: y k
    CHECK(cache.find("k") == fresh);
    cache.insert("z", parcel(9));  // older: y k; newer: z
    CHECK(cache.find("k") == fresh);
}

void what_the_caller_holds_stays() {
    int alive = 0;
    Parcels cache(10);
    cache.insert("a", parcel(9, &alive));
    const Parcels::Value held = cache.find("a");
    cache.insert("b", parcel(9, &alive));
    cache.insert("c", parcel(9, &alive));  // a is out of the cache
    CHECK(cache.find("a") == nullptr);
    CHECK(alive == 3);
    CHECK(held && held->weight == 9);

    cache.clear();
    CHECK(cache.bytes() == 0);
    CHECK(alive == 1);  // only the one held here
    CHECK(cache.find("b") == nullptr);
    CHECK(cache.find("c") == nullptr);

    cache.insert("d", parcel(9));  // usable again, counting from nothing
    CHECK(cache.bytes() == 10);
}

// The type the model's scores use: rows of floats, one row a syllable.
void the_score_cache() {
    using Scores = std::vector<std::vector<float>>;
    const auto rows = [](std::size_t count) {
        return std::make_shared<const Scores>(count, std::vector<float>(25, 0.5f));
    };
    laya::ContinuationCache cache(250);  // a row is 100 bytes
    cache.insert("ni", rows(1));
    cache.insert("hk", rows(1));
    CHECK(cache.bytes() == 2 * 102);
    cache.insert("yu", rows(2));  // 204 + 202 would pass 250
    CHECK(cache.bytes() == 2 * 102 + 202);
    const auto found = cache.find("ni");
    CHECK(found && found->size() == 1 && (*found)[0].size() == 25 && (*found)[0][24] == 0.5f);
}

// The bound holds over a long run: no more than two generations' worth is ever held.
void bytes_stay_bounded() {
    const std::size_t limit = 400;
    int alive = 0;
    {
        Parcels cache(limit);
        for (int i = 0; i < 5000; ++i) {
            const std::string key = "k" + std::to_string(i * 7 % 61);
            const auto weight = static_cast<std::size_t>(i % 37);
            if (!cache.find(key)) cache.insert(key, parcel(weight, &alive));
            CHECK(cache.find(key) != nullptr);  // what was just asked for is there
            CHECK(cache.bytes() <= 2 * limit);
        }
    }
    CHECK(alive == 0);
}

}  // namespace

int main() {
    laya_test::guarded("size_of_scores", size_of_scores);
    laya_test::guarded("find_and_insert", find_and_insert);
    laya_test::guarded("generations", generations);
    laya_test::guarded("moves_up", a_found_value_moves_to_the_newer_generation);
    laya_test::guarded("move_rolls_over", a_move_can_start_a_new_generation);
    laya_test::guarded("over_the_limit", an_entry_over_the_limit);
    laya_test::guarded("newest_wins", the_newest_value_wins);
    laya_test::guarded("held_values", what_the_caller_holds_stays);
    laya_test::guarded("score_cache", the_score_cache);
    laya_test::guarded("bounded", bytes_stay_bounded);
    return laya_test::finish("laya_continuation_cache_test");
}
