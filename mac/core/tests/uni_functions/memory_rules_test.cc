// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What 自动记忆 may do with the model's answer (memory_rules.h).

#include <cmath>
#include <string>
#include <vector>

#include <cxxime/memory_rules.h>

#include "support.h"

namespace {

using cxxime::accepted_edits;
using cxxime::MemoryEdit;
using Kind = MemoryEdit::Kind;
using Texts = std::vector<std::string>;
using uni_functions::written;

const Texts kNotes = {"我喜欢喝咖啡", "我住在杭州"};

void test_adding() {
    const std::string typed = "我刚搬家，现在住在南京，养了一只猫😀。";
    const auto edits = accepted_edits(written("加 我养了一只猫"), kNotes, kNotes, typed, {});
    CHECK(edits.size() == 1);
    if (edits.size() == 1) CHECK(edits[0].kind == Kind::kAdd && edits[0].text == "我养了一只猫");
    // Not what was typed; not sure; not ended; there already.
    CHECK(accepted_edits(written("加 我喜欢滑雪和潜水"), kNotes, kNotes, typed, {}).empty());
    CHECK(accepted_edits(written("加 我养了一只猫", cxxime::uni::Status::kOk, true, 0.2f), kNotes, kNotes, typed, {}).empty());
    CHECK(accepted_edits(written("加 我养了一只猫", cxxime::uni::Status::kTimeout, false), kNotes, kNotes, typed, {}).empty());
    CHECK(accepted_edits(written("加 我喜欢喝咖啡"), kNotes, kNotes, "我喜欢喝咖啡", {}).empty());
}

void test_changing_and_deleting() {
    const std::string typed = "我搬到滨江区了，不住西湖区，还是杭州的老房子。别记我喜欢喝咖啡了。";
    const Texts notes = {"我喜欢喝咖啡", "我住在杭州西湖区的老房子里"};
    const auto edits = accepted_edits(written("改2 我住在杭州滨江区的老房子里\n删1"), notes, notes, typed, {});
    CHECK(edits.size() == 2);
    if (edits.size() == 2) {
        CHECK(edits[0].kind == Kind::kChange && edits[0].note == 1 && edits[0].text == "我住在杭州滨江区的老房子里");
        CHECK(edits[1].kind == Kind::kDelete && edits[1].note == 0);
    }
    for (const char* answer : {"无", "", "删3", "删0", "删99999999999999999999", "改2", "改9 我住在杭州滨江区的老房子里"}) {
        CHECK(accepted_edits(written(answer), notes, notes, typed, {}).empty());
    }
    CHECK(accepted_edits(written("删1"), kNotes, kNotes, "今天天气不错", {}).empty());  // nobody asked for it
}

void test_doubles_and_length() {
    // Nearly a note that is there.
    const Texts notes = {"我用 MacBook 写代码。"};
    CHECK(accepted_edits(written("加 我用 macbook 写代码"), notes, notes, "我用 macbook 写代码", {}).empty());
    // A limit in characters: an emoji is one.
    cxxime::MemoryRules rules;
    rules.note_chars = 7;
    const std::string typed = "我养了一只猫😀";
    CHECK(accepted_edits(written("加 " + typed), {}, {}, typed, rules).size() == 1);
    rules.note_chars = 6;
    CHECK(accepted_edits(written("加 " + typed), {}, {}, typed, rules).empty());
}

void test_worth_asking_and_likeness() {
    CHECK(cxxime::worth_asking("我住在杭州"));
    CHECK(cxxime::worth_asking("I live in Hangzhou"));
    CHECK(!cxxime::worth_asking("今天天气不错"));
    CHECK(!cxxime::worth_asking("It is raining"));
    CHECK(!cxxime::worth_asking(""));
    CHECK(cxxime::text_likeness("我住在杭州", "我住在杭州") == 1.0);
    CHECK(cxxime::text_likeness("", "我") == 0.0);
    // Two of three characters on both sides: 2 * 2 / 6. Counted in UTF-16 units it would be 6 / 8.
    CHECK(std::abs(cxxime::text_likeness("我😀好", "我😀坏") - 2.0 * 2 / 6) < 1e-9);
}

void test_notes_to_show() {
    const Texts notes = {"我养了一只猫", "我住在杭州西湖边", "我喜欢喝咖啡"};
    const auto shown = cxxime::notes_to_show(notes, "杭州西湖今天人很多", 2);
    CHECK(shown.size() == 2 && shown[0] == 1);
    CHECK(cxxime::notes_to_show(notes, "", 5).size() == 3);
    CHECK(cxxime::notes_to_show({}, "杭州", 5).empty());
}

}  // namespace

int main(int argc, char** argv) {
    const uni_functions::Case cases[] = {
        {"adding", test_adding},
        {"changing_and_deleting", test_changing_and_deleting},
        {"doubles_and_length", test_doubles_and_length},
        {"worth_asking_and_likeness", test_worth_asking_and_likeness},
        {"notes_to_show", test_notes_to_show},
    };
    return uni_functions::run_cases(cases, argc, argv);
}
