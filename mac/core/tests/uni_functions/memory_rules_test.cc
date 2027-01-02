// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What 自动记忆 may do with the model's answer (memory_rules.h).

#include <string>
#include <utility>
#include <vector>

#include <cxxime/memory_rules.h>

#include "support.h"

namespace {

using cxxime::checked_edits;
using cxxime::MemoryEdit;
using Kind = MemoryEdit::Kind;
using Texts = std::vector<std::string>;
using uni_functions::written;

// The built-in model's answer through both steps.
std::vector<MemoryEdit> accepted_edits(const uni_functions::uni::Written& answer, const Texts& shown, const Texts& all,
                                       const std::string& typed, const cxxime::MemoryRules& rules) {
    return checked_edits(cxxime::sure_edits(answer, shown.size(), rules), shown, all, typed, rules);
}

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

// The user's own model does not say how sure it is: the second step alone, the same checks.
void test_edits_without_a_probability() {
    const std::string typed = "我刚搬家，现在住在南京，养了一只猫😀。";
    const auto edits = checked_edits({{Kind::kAdd, 0, "我养了一只猫"}, {Kind::kAdd, 0, "我喜欢滑雪和潜水"}, {Kind::kDelete, 0, ""}},
                                     kNotes, kNotes, typed, {});
    CHECK(edits.size() == 1 && edits[0].kind == Kind::kAdd && edits[0].text == "我养了一只猫");
}

// What a sentence says is to stay is not deleted by a wrong answer, whatever the words for it.
void test_what_stays() {
    const Texts notes = {"我喜欢吃辣", "我喜欢爬山"};
    const auto deletes = [&](std::size_t note, const std::string& typed) {
        return checked_edits({{Kind::kDelete, note, ""}}, notes, notes, typed, {}).size() == 1;
    };
    for (const char* rest : {"其他的留着", "爬山那条留着", "爬山那条不要动", "爬山那條不要動", "爬山那条别动", "爬山那條別動"}) {
        const std::string typed = std::string("删掉我喜欢吃辣那条，") + rest;
        CHECK(deletes(0, typed));
        CHECK(!deletes(1, typed));
    }
    CHECK(!deletes(1, "爬山那条不要动，吃辣那条删掉"));
    CHECK(deletes(1, "删掉我喜欢爬山那条"));
    // 特别动听, 个别动作 and 性别动态 are read as 别动 (as on Windows, from 1.9.5 特别动听 too): such a note stays, the
    // safe side.
    for (const char* note : {"我喜欢特别动听的歌", "我喜歡特別動聽的歌", "我喜欢特别动人的故事", "我不会做个别动作", "我研究性别动态"}) {
        const Texts one = {note};
        CHECK(checked_edits({{Kind::kDelete, 0, ""}}, one, one, std::string("忘掉") + note + "那条", {}).empty());
        CHECK(checked_edits({{Kind::kDelete, 0, ""}}, one, one, std::string("删掉吃辣那条，") + note + "那条别动", {}).empty());
    }
}

// Which of two notes a text lets a wrong answer delete: "1", "2", "12" or "".
std::string deletable(const Texts& notes, const std::string& typed) {
    std::string out;
    for (std::size_t i = 0; i < notes.size(); ++i) {
        if (checked_edits({{Kind::kDelete, i, ""}}, notes, notes, typed, {}).size() == 1) out += std::to_string(i + 1);
    }
    return out;
}

// Each clause is judged by itself, in Chinese of both scripts and English.
void test_clauses() {
    const Texts hans = {"我每周三练琴", "我对海鲜过敏"};
    const Texts hant = {"我每週三練琴", "我對海鮮過敏"};
    const Texts english = {"I play the violin on Wednesdays", "I am allergic to seafood"};
    const struct {
        const Texts& notes;
        const char* typed;
        const char* goes;
    } rows[] = {
        {hans, "练琴那条删掉，海鲜过敏的留着", "1"},
        {hans, "海鲜过敏的留着，练琴那条删掉", "1"},
        {hans, "练琴那条删掉。海鲜过敏还要。", "1"},
        {hans, "除了练琴，海鲜过敏那条删掉", "2"},
        {hans, "如果练琴那条错了，就删掉", ""},  // only talks about it
        {hans, "别把练琴删了，海鲜过敏那条删掉", "2"},
        {hans, "每周三练琴和对海鲜过敏那两条都删掉", "12"},
        {hans, "练琴那条不用留着了，忘掉吧", "1"},
        {hans, "我每周三练琴。把这条删掉。", "1"},  // points at the sentence before
        {hans, "我每周三练琴，对海鲜过敏", ""},       // asks for nothing
        {hans, "不要忘掉海鲜过敏", ""},
        {hans, "只留练琴，海鲜过敏那条删掉", "2"},
        {hans, "删掉“练琴”那条", "1"},
        {hant, "練琴那條刪掉，海鮮過敏的留著", "1"},
        {hant, "別把練琴刪了，海鮮過敏那條刪掉", "2"},
        {english, "Forget that I play the violin on Wednesdays, but keep the seafood allergy", "1"},
        {english, "Don't delete the violin on Wednesdays. Forget that I am allergic to seafood.", "2"},
        {english, "I play the violin on Wednesdays", ""},
    };
    for (const auto& row : rows) {
        const std::string goes = deletable(row.notes, row.typed);
        if (goes != row.goes) std::printf("  %s: [%s], not [%s]\n", row.typed, goes.c_str(), row.goes);
        CHECK(goes == row.goes);
    }
}

// Whether it is a joke, or about somebody else, is the model's to tell from 1.9.5 on; the rules look at what was typed.
void test_what_was_typed() {
    const auto adds = [](const std::string& note, const std::string& typed) {
        return checked_edits({{Kind::kAdd, 0, note}}, {}, {}, typed, {}).size() == 1;
    };
    CHECK(adds("我会开直升机", "我会开直升机"));
    CHECK(adds("我会开直升机", "我会开直升机，开玩笑的"));
    CHECK(adds("我会开直升机", "我会开直升机，不是开玩笑"));
    CHECK(adds("我会开直升机", "他会开直升机"));
    CHECK(!adds("我会开直升机", "小周说：我会唱歌"));
    CHECK(adds("我会开直升机", "记住：我会开直升机"));
    CHECK(!adds("我的门禁是 204815", "我的门禁是 204815"));  // a code
    CHECK(!adds("我确诊了糖尿病", "我确诊了糖尿病"));
    // A number, or a clause, that was not typed.
    CHECK(!adds("我家在12楼", "我家在15楼"));
    CHECK(!adds("我会开直升机，也会潜水打猎", "我会开直升机"));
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

void test_worth_asking_and_doubles() {
    CHECK(cxxime::worth_asking("我住在杭州"));
    CHECK(cxxime::worth_asking("I live in Hangzhou"));
    CHECK(!cxxime::worth_asking("今天天气不错"));
    CHECK(!cxxime::worth_asking("It is raining"));
    CHECK(!cxxime::worth_asking(""));
    // A note that is there already, with or without the emoji, is not added again; another animal is.
    const Texts notes = {"我养了一只猫😀"};
    for (const char* again : {"我养了一只猫😀", "我养了一只猫"}) {
        CHECK(accepted_edits(written(std::string("加 ") + again), notes, notes, again, {}).empty());
    }
    CHECK(accepted_edits(written("加 我养了一只狗😀"), notes, notes, "我养了一只狗😀", {}).size() == 1);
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
        {"edits_without_a_probability", test_edits_without_a_probability},
        {"what_stays", test_what_stays},
        {"clauses", test_clauses},
        {"what_was_typed", test_what_was_typed},
        {"doubles_and_length", test_doubles_and_length},
        {"worth_asking_and_doubles", test_worth_asking_and_doubles},
        {"notes_to_show", test_notes_to_show},
    };
    return uni_functions::run_cases(cases, argc, argv);
}
