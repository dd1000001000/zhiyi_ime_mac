// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// engine/src/laya/text_util.h: the UTF-8 splitting the tokenizer and the n-gram rely on, and the
// UTF-8 <-> wide conversions (the macOS ones are the platform/ ones; wchar_t is UTF-32 there).

#include <string>
#include <vector>

#include <laya/text_util.h>

#include "laya_test_util.h"

namespace {

using Chars = std::vector<std::string>;

void splitting() {
    CHECK(laya::utf8_chars("").empty());
    CHECK((laya::utf8_chars("ab") == Chars{"a", "b"}));
    CHECK((laya::utf8_chars("a\xC3\xA9\xE4\xB8\xAD\xF0\x9F\x98\x80") ==
           Chars{"a", "\xC3\xA9", "\xE4\xB8\xAD", "\xF0\x9F\x98\x80"}));
    // A byte that cannot start a character, and a sequence cut short, are single elements (the
    // tokenizer gives each its <0xXX> token).
    CHECK((laya::utf8_chars("a\x80z") == Chars{"a", "\x80", "z"}));
    CHECK((laya::utf8_chars("a\xE4\xB8") == Chars{"a", "\xE4", "\xB8"}));
    CHECK((laya::utf8_chars("\xE4z\xB8\xAD") == Chars{"\xE4", "z", "\xB8", "\xAD"}));  // a bad continuation
    CHECK((laya::utf8_chars("\xFF\xFE") == Chars{"\xFF", "\xFE"}));
    CHECK((laya::utf8_chars(std::string("a\0b", 3)) == Chars{"a", std::string(1, '\0'), "b"}));
}

void length_and_tail() {
    CHECK(laya::utf8_length("") == 0);
    CHECK(laya::utf8_length("a\xE4\xB8\xAD\xF0\x9F\x98\x80") == 3);
    CHECK(laya::utf8_length("a\xE4\xB8") == 3);  // the same split as utf8_chars
    CHECK(laya::utf8_tail("abc\xE4\xB8\xAD", 2) == "c\xE4\xB8\xAD");
    CHECK(laya::utf8_tail("abc", 3) == "abc");
    CHECK(laya::utf8_tail("abc", 10) == "abc");
    CHECK(laya::utf8_tail("abc", 0).empty());
    CHECK(laya::utf8_tail("", 2).empty());
    // Never in the middle of a character.
    CHECK(laya::utf8_tail("\xE4\xB8\xAD\xE6\x96\x87", 1) == "\xE6\x96\x87");
}

void replacing() {
    CHECK(laya::replace_all("a b c", " ", "\xE2\x96\x81") == "a\xE2\x96\x81" "b\xE2\x96\x81" "c");
    CHECK(laya::replace_all("abc", "", "x") == "abc");               // nothing to find: unchanged
    CHECK(laya::replace_all("aaa", "a", "aa") == "aaaaaa");          // the text put in is not searched again
    CHECK(laya::replace_all("abab", "ab", "") == "");
    CHECK(laya::replace_all("xyz", "q", "r") == "xyz");
    CHECK(laya::replace_all("aaa", "aa", "b") == "ba");              // from the left, no overlap
}

void wide() {
    CHECK(laya::utf8_to_wide("").empty());
    CHECK(laya::wide_to_utf8(L"").empty());
    const std::string text = "a\xC3\xA9\xE4\xB8\xAD\xF0\x9F\x98\x80";
    const std::wstring wide = laya::utf8_to_wide(text);
    CHECK(wide.size() == 4);  // one element a code point (UTF-32), the emoji too
    CHECK(wide[0] == L'a' && wide[1] == 0xE9 && wide[2] == 0x4E2D && wide[3] == 0x1F600);
    CHECK(laya::wide_to_utf8(wide) == text);
    // A bad byte becomes U+FFFD (MultiByteToWideChar without flags does the same).
    const std::wstring bad = laya::utf8_to_wide("a\x80z");
    CHECK(bad.size() == 3 && bad[0] == L'a' && bad[1] == 0xFFFD && bad[2] == L'z');
    // A path with the characters of the tests' folders survives the round trip.
    const std::string path = "/tmp/\xE8\xAF\x8D\xE8\xA1\xA8 \xC3\xBC's/f.json";
    CHECK(laya::wide_to_utf8(laya::utf8_to_wide(path)) == path);
}

}  // namespace

int main() {
    laya_test::guarded("splitting", splitting);
    laya_test::guarded("length_and_tail", length_and_tail);
    laya_test::guarded("replacing", replacing);
    laya_test::guarded("wide", wide);
    return laya_test::finish("laya_text_util_test");
}
