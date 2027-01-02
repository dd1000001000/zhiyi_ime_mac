// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// text_correction.h on macOS, where a wchar_t is a whole character: offsets count characters, and a character outside
// the BMP (an emoji, a rare Chinese character) is one, not two.

#include <string>
#include <vector>

#include <cxxime/correction_wire.h>
#include <cxxime/text_correction.h>
#include <zhiyi/unicode.h>

#include "process_key_dispatch.h"
#include "support.h"

namespace {

using cxxime::apply_changes;
using cxxime::checked_changes;
using cxxime::CorrectionChange;
using cxxime::CorrectionPiece;
using cxxime::CorrectionRules;

CorrectionRules rules() {
    CorrectionRules out;
    out.known_english = [](const std::string& word) {
        for (const char* known : {"i", "the", "meeting", "believe", "is", "at", "restaurant", "cafe"}) {
            if (word == known) return true;
        }
        return false;
    };
    out.user_word = [](const std::string& word) { return word == "知意"; };
    return out;
}

std::wstring corrected(std::wstring_view piece, std::wstring_view answer, bool tidy = false) {
    return apply_changes(piece, checked_changes(piece, answer, tidy, rules()));
}

void test_offsets_are_characters() {
    // One emoji, one flag of two characters, a family of three joined by two joiners, a character of Extension B.
    for (const std::wstring front : {L"😀", L"🇨🇳", L"👨‍👩‍👧", L"𠮷野家，"}) {
        const std::vector<CorrectionChange> changes = checked_changes(front + L"我门到了。", front + L"我们到了。", false, rules());
        CHECK(changes.size() == 1);
        if (changes.size() != 1) continue;
        CHECK(changes[0].start == front.size() + 1 && changes[0].length == 1 && changes[0].text == L"们");
    }
    CHECK(std::wstring(L"😀").size() == 1);
    // Between two of them, and with one that the model left out: that is not taken.
    CHECK(corrected(L"😀我门😀到了。", L"😀我们😀到了。") == L"😀我们😀到了。");
    CHECK(corrected(L"我门到了😀。", L"我们到了。") == L"我们到了😀。");
}

void test_what_may_change() {
    CHECK(corrected(L"我以经到了。", L"我已经到了。") == L"我已经到了。");
    CHECK(corrected(L"I beleive it is at 3.", L"I believe it is at 3.") == L"I believe it is at 3.");
    CHECK(corrected(L"会议3点开始。", L"会议5点开始。") == L"会议3点开始。");              // a number
    CHECK(corrected(L"用知意打字。", L"用致意打字。") == L"用知意打字。");                    // the user's word
    CHECK(corrected(L"我不不去了。", L"我不去了。") == L"我不去了。");
    // From 1.9.5 the rules leave it to the model whether a 不 or 没 may go.
    CHECK(corrected(L"我不去了。", L"我去了。") == L"我去了。");
    CHECK(corrected(L"ＡＢＣ我门", L"ABC我们") == L"ＡＢＣ我们");                            // width alone stays
    CHECK(corrected(L"The CAFÉ is at 3.", L"The CAFÉ is at 3.") == L"The CAFÉ is at 3.");
    // 整理 may shorten; the emoji after it stays where it was.
    const std::wstring spoken = L"那个，资料我发给他了👍";
    const auto tidied = checked_changes(spoken, L"资料我发给他了👍", true, rules());
    CHECK(apply_changes(spoken, tidied) == L"资料我发给他了👍");
    CHECK(cxxime::tidy_wins(spoken, tidied, rules()));
}

void test_pieces() {
    const std::wstring text = L"😀第一行到了。\r\n第二行也到了👍。\n\n　　\n第三行";
    const std::vector<CorrectionPiece> pieces = cxxime::correction_pieces(text, 200);
    std::vector<std::wstring> cut;
    for (const CorrectionPiece& piece : pieces) cut.push_back(text.substr(piece.start, piece.length));
    CHECK((cut == std::vector<std::wstring>{L"😀第一行到了。", L"第二行也到了👍。", L"第三行"}));
    // `most` counts characters: ten emoji and ten Chinese characters are twenty.
    const std::wstring line = L"我😀今👍天🎉早🍵上🥣去👟学📚校🏫上✏课📖";
    CHECK(cxxime::correction_pieces(line, 20).size() == 1);
    CHECK(cxxime::correction_pieces(line + L"的书本", 20).size() == 2);
}

void test_around() {
    CHECK(cxxime::last_sentence(L"到了。😀我来了。") == 3);
    CHECK(cxxime::last_sentence(L"到了。\n") == 4);
    CHECK(cxxime::last_sentence(L"") == 0);
    CHECK(cxxime::text_that_follows(L"  😀😀😀", 2) == L"😀😀" || cxxime::text_that_follows(L"  😀😀😀", 4) == L"😀😀");
    CHECK(cxxime::text_that_precedes(L"一二三四五😀", 3) == L"四五😀");
    CHECK(cxxime::ends_sentence(L"到了。😀") == false);
    CHECK(cxxime::ends_sentence(L"到了。”"));
    CHECK(cxxime::ends_sentence(L"I am here.") && !cxxime::ends_sentence(L"3.", L"5"));
    CHECK(cxxime::reads_english(L"I am here.") && !cxxime::reads_english(L"我 am here."));
}

// The changes as the application gets them: UTF-16.
void test_edits_for_the_application() {
    const std::string text = "😀我门👍以经到了";
    const std::string encoded = cxxime::encode_text_edits({{2, 1, "们"}, {4, 1, "已"}, {8, 0, "🎉"}});
    const auto changes = zhiyi::mac::decode_correction_edits(encoded, text);
    CHECK(changes && changes->size() == 3);
    if (!changes || changes->size() != 3) return;
    CHECK((*changes)[0].start == 3 && (*changes)[0].length == 1 && (*changes)[0].text == u"们");
    CHECK((*changes)[1].start == 6 && (*changes)[1].length == 1 && (*changes)[1].text == u"已");
    CHECK((*changes)[2].start == 10 && (*changes)[2].length == 0 && (*changes)[2].text == u"🎉");
    std::u16string units = zhiyi::platform::utf8_to_utf16(text);
    for (auto change = changes->rbegin(); change != changes->rend(); ++change) {
        units.replace(change->start, change->length, change->text);
    }
    CHECK(units == u"😀我们👍已经到了🎉");
    // An emoji itself is two units; a change behind the end is refused.
    const auto emoji = zhiyi::mac::decode_correction_edits(cxxime::encode_text_edits({{0, 1, ""}}), text);
    CHECK(emoji && emoji->size() == 1 && (*emoji)[0].length == 2);
    CHECK(!zhiyi::mac::decode_correction_edits(cxxime::encode_text_edits({{8, 1, ""}}), text));
    CHECK(!zhiyi::mac::decode_correction_edits("x", text));
    const auto none = zhiyi::mac::decode_correction_edits(cxxime::encode_text_edits({}), text);
    CHECK(none && none->empty());
}

}  // namespace

int main(int argc, char** argv) {
    const uni_functions::Case cases[] = {
        {"offsets_are_characters", test_offsets_are_characters},
        {"what_may_change", test_what_may_change},
        {"pieces", test_pieces},
        {"around", test_around},
        {"edits_for_the_application", test_edits_for_the_application},
    };
    return uni_functions::run_cases(cases, argc, argv);
}
