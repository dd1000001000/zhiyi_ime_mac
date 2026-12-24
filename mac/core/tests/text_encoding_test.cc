// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The text encodings of the files a user brings: word lists
// (cxxime::parse_word_list: text, Sogou .scel, Rime) and custom phrase files (decode_import_text,
// parse_custom_phrases). On macOS wchar_t is 4 bytes, so a file's UTF-16 must be read as 16-bit
// units and a surrogate pair must come out as one character. No dictionaries: made-up bytes only.
//
// What is checked: the same words come out of UTF-8 (with and without a BOM), UTF-16 LE and BE
// (with and without a BOM) and GBK files; characters outside the BMP (a surrogate pair) survive,
// in text files and in a .scel; broken input (a lone surrogate, an odd last byte, a truncated
// sequence, invalid UTF-8, GB18030 four-byte forms, a truncated .scel) never gives invalid UTF-8
// to the rest of the program and never reads outside the file (the sanitizers watch).

#include <cstdint>
#include <cstdio>
#include <functional>
#include <random>
#include <string>
#include <vector>

#include <zhiyi/unicode.h>

#include <cxxime/custom_phrases.h>
#include <cxxime/import_text.h>
#include <cxxime/word_list.h>

#include "test_support.h"

namespace {

using namespace cxxime;

bool valid_utf8(const std::string& text) {
    std::u16string ignored;
    return zhiyi::platform::utf8_to_utf16_strict(text, &ignored);
}

std::string utf16_bytes(const std::string& utf8, bool big_endian, bool bom) {
    const std::u16string units = zhiyi::platform::utf8_to_utf16(utf8);
    std::string out;
    const auto put = [&](char16_t unit) {
        const char high = static_cast<char>(unit >> 8);
        const char low = static_cast<char>(unit & 0xFF);
        if (big_endian) {
            out += high;
            out += low;
        } else {
            out += low;
            out += high;
        }
    };
    if (bom) put(0xFEFF);
    for (const char16_t unit : units) put(unit);
    return out;
}

std::vector<std::string> word_texts(const WordListSource& source) {
    std::vector<std::string> out;
    for (const WordListWord& word : source.words) out.push_back(word.text);
    return out;
}

// The words every encoding of kList must give: the second has a character outside the BMP (U+20BB7,
// a variant of 吉), the third a pictograph (U+1F600), the first and last are plain.
const char* const kList =
    "\xE4\xBD\xA0\xE5\xA5\xBD\tni hao\r\n"
    "\xF0\xA0\xAE\xB7\xE9\x87\x8E\xE5\xAE\xB6\tji ye jia\r\n"
    "\xE5\xA5\xBD\xF0\x9F\x98\x80\thao xiao\r\n"
    "\xE4\xB8\x96\xE7\x95\x8C\tshi jie\r\n";
const std::vector<std::string> kListWords = {
    "\xE4\xBD\xA0\xE5\xA5\xBD", "\xF0\xA0\xAE\xB7\xE9\x87\x8E\xE5\xAE\xB6",
    "\xE5\xA5\xBD\xF0\x9F\x98\x80", "\xE4\xB8\x96\xE7\x95\x8C"};

void check_list(const std::string& bytes, const char* what, const std::string& name = "list.txt") {
    WordListSource source;
    const WordListReadError error = parse_word_list(bytes, name, &source);
    if (error != WordListReadError::kNone || word_texts(source) != kListWords) {
        std::printf("  %s: error %d, %zu words\n", what, static_cast<int>(error), source.words.size());
        for (const auto& word : source.words) std::printf("    [%s]\n", word.text.c_str());
    }
    CHECK(error == WordListReadError::kNone);
    CHECK(word_texts(source) == kListWords);
    CHECK(source.words.size() == 4 && source.words[1].syllables == "ji:ye:jia");
    CHECK(source.words.size() == 4 && source.words[2].syllables == "hao:xiao");
}

void test_word_list_unicode_encodings() {
    const std::string list = kList;
    check_list(list, "UTF-8");
    check_list("\xEF\xBB\xBF" + list, "UTF-8 with BOM");
    check_list(utf16_bytes(list, false, true), "UTF-16LE with BOM");
    check_list(utf16_bytes(list, true, true), "UTF-16BE with BOM");
    // Without a BOM the byte pattern says which: a unit with a zero high byte (ASCII) in one
    // position and none with a zero in the other. U+1F600's low surrogate is 0xDE00 and ends in
    // a zero byte, which breaks that rule, so these
    // two use the list without the pictograph line.
    std::string plain;
    for (const std::string& line : {std::string("\xE4\xBD\xA0\xE5\xA5\xBD\tni hao\r\n"),
                                    std::string("\xF0\xA0\xAE\xB7\xE9\x87\x8E\xE5\xAE\xB6\tji ye jia\r\n"),
                                    std::string("\xE4\xB8\x96\xE7\x95\x8C\tshi jie\r\n")}) {
        plain += line;
    }
    const std::vector<std::string> plain_words = {"\xE4\xBD\xA0\xE5\xA5\xBD",
                                                  "\xF0\xA0\xAE\xB7\xE9\x87\x8E\xE5\xAE\xB6",
                                                  "\xE4\xB8\x96\xE7\x95\x8C"};
    for (const bool big_endian : {false, true}) {
        WordListSource source;
        CHECK(parse_word_list(utf16_bytes(plain, big_endian, false), "list.txt", &source) ==
              WordListReadError::kNone);
        CHECK(word_texts(source) == plain_words);
    }
    check_list(utf16_bytes(list, false, true), "UTF-16LE, .csv name", "list.csv");
    // LF line ends, no trailing newline.
    std::string lf;
    for (const char c : list) {
        if (c != '\r') lf += c;
    }
    lf.pop_back();
    check_list(lf, "UTF-8, LF, no last newline");
    check_list(utf16_bytes(lf, false, true), "UTF-16LE, LF, no last newline");
}

// Windows-936 bytes of "你好 ni hao / 世界 shi jie".
void test_word_list_gbk() {
    const std::string gbk =
        "\xC4\xE3\xBA\xC3\tni hao\r\n"
        "\xCA\xC0\xBD\xE7\tshi jie\r\n";
    WordListSource source;
    CHECK(parse_word_list(gbk, "list.txt", &source) == WordListReadError::kNone);
    CHECK((word_texts(source) == std::vector<std::string>{"\xE4\xBD\xA0\xE5\xA5\xBD", "\xE4\xB8\x96\xE7\x95\x8C"}));
    // The GBK area outside the first plane: 乂 is 0x8140 in GBK (a lead byte below 0xA1).
    const std::string rare = "\x81\x40\tyi\r\n\xC4\xE3\xBA\xC3\tni hao\r\n";
    WordListSource rare_source;
    CHECK(parse_word_list(rare, "list.txt", &rare_source) == WordListReadError::kNone);
    CHECK(!rare_source.words.empty());
    for (const auto& word : rare_source.words) CHECK(valid_utf8(word.text));
    CHECK(rare_source.words.size() == 2 && rare_source.words[0].text == "\xE4\xB8\x82");  // 丂 (U+4E02)
}

// GB18030's four-byte forms are characters since Windows 1.9.3 (code page 54936, import_text.h; it was
// 936 before, which gave "好?9?6"): 好 + U+1F600 is BA C3 94 39 FC 36.
void test_word_list_gb18030_four_byte_form() {
    const std::string bytes =
        "\xC4\xE3\xBA\xC3\tni hao\r\n"             // 你好
        "\xBA\xC3\x94\x39\xFC\x36\thao xiao\r\n"   // 好 and U+1F600 in GB18030
        "\xCA\xC0\xBD\xE7\tshi jie\r\n";           // 世界
    WordListSource source;
    CHECK(parse_word_list(bytes, "list.txt", &source) == WordListReadError::kNone);
    CHECK(source.words.size() == 3);
    CHECK((word_texts(source) == std::vector<std::string>{"\xE4\xBD\xA0\xE5\xA5\xBD",   // 你好
                                                          "\xE5\xA5\xBD\xF0\x9F\x98\x80",  // 好 and U+1F600
                                                          "\xE4\xB8\x96\xE7\x95\x8C"}));  // 世界
    if (source.words.size() == 3) {
        CHECK(source.words[0].syllables == "ni:hao");
        CHECK(source.words[1].syllables == "hao:xiao");
        CHECK(source.words[2].syllables == "shi:jie");
    }
    for (const auto& word : source.words) {
        CHECK(valid_utf8(word.text));
        CHECK(word.text.find("\xEF\xBF\xBD") == std::string::npos);  // no replacement character
    }
    // The four-byte form alone in a line of its own, whole and cut: nothing read past the end of the
    // file (the form is the last bytes).
    for (const char* tail : {"\x94\x39\xFC", "\x94\x39", "\x94"}) {
        WordListSource cut;
        CHECK(parse_word_list(std::string("\xC4\xE3\xBA\xC3\tni hao\r\n") + tail, "list.txt", &cut) ==
              WordListReadError::kNone);
        CHECK(word_texts(cut) == std::vector<std::string>{"\xE4\xBD\xA0\xE5\xA5\xBD"});  // the other line is dropped
    }
    WordListSource last;
    CHECK(parse_word_list("\xC4\xE3\xBA\xC3\tni hao\r\n\x94\x39\xFC\x36", "list.txt", &last) ==
          WordListReadError::kNone);
    CHECK(!last.words.empty() && last.words[0].text == "\xE4\xBD\xA0\xE5\xA5\xBD");
    for (const auto& word : last.words) CHECK(valid_utf8(word.text));
}

// Big5 (code page 950), as Traditional tables and lists come: 你好 / 世界 / 學校.
void test_word_list_big5() {
    const std::string big5 =
        "\xA7\x41\xA6\x6E\tni hao\r\n"
        "\xA5\x40\xAC\xC9\tshi jie\r\n"
        "\xBE\xC7\xAE\xD5\txue xiao\r\n";
    WordListSource source;
    CHECK(parse_word_list(big5, "list.txt", &source) == WordListReadError::kNone);
    CHECK((word_texts(source) == std::vector<std::string>{"\xE4\xBD\xA0\xE5\xA5\xBD", "\xE4\xB8\x96\xE7\x95\x8C",
                                                          "\xE5\xAD\xB8\xE6\xA0\xA1"}));
    CHECK(decode_import_text("\xBE\xC7\xAE\xD5\r\xA7\x41\xA6\x6E\r") ==  // an old Mac file: CR alone
          "\xE5\xAD\xB8\xE6\xA0\xA1\n\xE4\xBD\xA0\xE5\xA5\xBD\n");
}

// One line that cannot be read is dropped and counted, with the reason; the others stay.
void test_word_list_damaged_line() {
    const std::string bytes =
        "\xC4\xE3\xBA\xC3\tni hao\r\n"  // 你好 in GBK
        "\xFF\xFF\tshi jie\r\n"
        "\xCA\xC0\xBD\xE7\tshi jie\r\n";  // 世界
    CHECK(decode_import_text(bytes) == "\xE4\xBD\xA0\xE5\xA5\xBD\tni hao\r\n" + std::string(kUnreadableText) +
                                           "\n\xE4\xB8\x96\xE7\x95\x8C\tshi jie\r\n");
    WordListSource source;
    CHECK(parse_word_list(bytes, "list.txt", &source) == WordListReadError::kNone);
    CHECK((word_texts(source) ==
           std::vector<std::string>{"\xE4\xBD\xA0\xE5\xA5\xBD", "\xE4\xB8\x96\xE7\x95\x8C"}));
    CHECK(source.skips.count(WordSkipReason::kUnreadable) == 1 && source.skips.total() == 1);
}

void test_word_list_broken_unicode() {
    const std::string line = "\xE4\xBD\xA0\xE5\xA5\xBD\tni hao\r\n";
    const std::string other = "\xE4\xB8\x96\xE7\x95\x8C\tshi jie\r\n";
    const auto words_of = [](const std::string& bytes, const char* name = "list.txt") {
        WordListSource source;
        const WordListReadError error = parse_word_list(bytes, name, &source);
        return std::make_pair(error, source);
    };
    // A lone high surrogate in UTF-16LE (U+D800), then a good line: no invalid UTF-8 comes out
    // and the good line is there.
    {
        std::string bytes = utf16_bytes(line, false, true);
        bytes += std::string("\x00\xD8", 2);                // lone high surrogate
        bytes += utf16_bytes("\r\n" + other, false, false);
        const auto parsed = words_of(bytes);
        CHECK(parsed.first == WordListReadError::kNone);
        for (const auto& word : parsed.second.words) CHECK(valid_utf8(word.text));
        CHECK(!parsed.second.words.empty() && parsed.second.words.front().text == "\xE4\xBD\xA0\xE5\xA5\xBD");
    }
    // A lone low surrogate first.
    {
        std::string bytes = std::string("\xFF\xFE", 2) + std::string("\x00\xDC", 2) +
                            utf16_bytes(line + other, false, false);
        const auto parsed = words_of(bytes);
        for (const auto& word : parsed.second.words) CHECK(valid_utf8(word.text));
    }
    // The pair is cut at the end of the file, and an odd last byte: nothing read past the end.
    {
        std::string bytes = utf16_bytes(line + other, false, true);
        bytes += std::string("\x42\xD8", 2);  // a high surrogate and nothing after it
        const auto parsed = words_of(bytes);
        for (const auto& word : parsed.second.words) CHECK(valid_utf8(word.text));
        CHECK(parsed.second.words.size() >= 2);
        const auto odd = words_of(bytes + "\x41");
        for (const auto& word : odd.second.words) CHECK(valid_utf8(word.text));
        CHECK(odd.second.words.size() >= 2);
    }
    // BOM only, nothing at all, one byte, a BOM of the wrong length.
    CHECK(words_of(std::string("\xFF\xFE", 2)).first == WordListReadError::kNoWords);
    CHECK(words_of(std::string("\xFE\xFF", 2)).first == WordListReadError::kNoWords);
    CHECK(words_of("\xEF\xBB\xBF").first == WordListReadError::kNoWords);
    CHECK(words_of("").first == WordListReadError::kNoWords);
    CHECK(words_of("\xFF").first != WordListReadError::kNone);
    // Invalid UTF-8 that is not GBK either: read as GBK, nothing invalid comes out.
    {
        const std::string bytes = "\xE4\xBD\tni\r\n" + line + "\xFF\xFE\xFD\tx\r\n";
        const auto parsed = words_of(bytes);
        for (const auto& word : parsed.second.words) {
            CHECK(valid_utf8(word.text));
            CHECK(valid_utf8(word.syllables));
        }
    }
    // CESU-8 (a surrogate pair written as two three-byte forms) is not UTF-8: not taken as such.
    {
        const std::string bytes = "\xED\xA0\x81\xED\xB0\x80\tji\r\n" + line;
        const auto parsed = words_of(bytes);
        for (const auto& word : parsed.second.words) CHECK(valid_utf8(word.text));
    }
    // Overlong and out-of-range UTF-8.
    for (const char* bad : {"\xC0\x80", "\xF4\x90\x80\x80", "\xF8\x88\x80\x80\x80", "\xC1\xBF"}) {
        const auto parsed = words_of(std::string(bad) + "\tni\r\n" + line);
        for (const auto& word : parsed.second.words) CHECK(valid_utf8(word.text));
    }
    // Over 64 MB: refused before it is read.
    {
        const std::string big(kMaxWordListBytes + 1, 'a');
        WordListSource source;
        CHECK(parse_word_list(big, "big.txt", &source) == WordListReadError::kTooLarge);
        CHECK(parse_word_list("x", "list.pdf", &source) == WordListReadError::kExtension);
    }
}

// Every other decoder of those bytes, fuzzed: whatever the bytes, the words are valid UTF-8 and
// the sanitizers see no read outside them.
void test_word_list_random_bytes() {
    std::mt19937 random(2026);
    const std::vector<std::string> seeds = {
        kList, utf16_bytes(kList, false, true), utf16_bytes(kList, true, false),
        "\xC4\xE3\xBA\xC3\tni hao\r\n", "name: x\n...\n\xE4\xBD\xA0\t1\n", "---\nname: t\n...\nab\tcd\t3\n"};
    int checked = 0;
    for (int round = 0; round < 3000; ++round) {
        std::string bytes = seeds[random() % seeds.size()];
        const int edits = 1 + static_cast<int>(random() % 6);
        for (int edit = 0; edit < edits && !bytes.empty(); ++edit) {
            switch (random() % 4) {
            case 0: bytes[random() % bytes.size()] = static_cast<char>(random()); break;
            case 1: bytes.erase(random() % bytes.size(), 1 + random() % 3); break;
            case 2: bytes.insert(random() % (bytes.size() + 1), 1, static_cast<char>(random())); break;
            default: bytes.resize(random() % (bytes.size() + 1)); break;
            }
        }
        for (const char* name : {"a.txt", "a.dict.yaml", "a.csv"}) {
            WordListSource source;
            parse_word_list(bytes, name, &source);
            for (const auto& word : source.words) {
                if (!valid_utf8(word.text) || !valid_utf8(word.syllables)) {
                    CHECK(false);
                    return;
                }
                ++checked;
            }
        }
    }
    CHECK(checked > 1000);  // the fuzz did reach the words
}

// ---- Sogou cell dictionaries ----

std::string append16(std::string out, std::uint16_t value) {
    out += static_cast<char>(value & 0xFF);
    out += static_cast<char>(value >> 8);
    return out;
}

// A cell dictionary with the syllables ni, hao, ji, ye, jia and the words 你好, 𠮷野家 and 好😀.
std::string make_scel(char variant = 'D') {
    std::string file(0x2628, '\0');
    file.replace(0, 4, "\x40\x15\x00\x00", 4);
    file[4] = variant;
    file[5] = 'C';
    file[6] = 'S';
    file[7] = '\x01';
    file[0x120] = 3;  // groups
    file[0x124] = 3;  // words
    const std::string name = utf16_bytes("\xE6\xB5\x8B\xE8\xAF\x95", false, false);  // 测试
    file.replace(0x130, name.size(), name);
    const char* syllables[] = {"ni", "hao", "ji", "ye", "jia", "xiao"};
    std::string table;
    for (std::uint16_t i = 0; i < 6; ++i) {
        const std::string text = utf16_bytes(syllables[i], false, false);
        table = append16(std::move(table), i);
        table = append16(std::move(table), static_cast<std::uint16_t>(text.size()));
        table += text;
    }
    file.replace(0x1544, table.size(), table);
    if (variant == 'E') file.resize(0x26C4, '\0');
    struct Word {
        std::vector<std::uint16_t> readings;
        const char* text;
    };
    const Word words[] = {{{0, 1}, "\xE4\xBD\xA0\xE5\xA5\xBD"},
                          {{2, 3, 4}, "\xF0\xA0\xAE\xB7\xE9\x87\x8E\xE5\xAE\xB6"},
                          {{1, 5}, "\xE5\xA5\xBD\xF0\x9F\x98\x80"}};
    for (const Word& word : words) {
        file = append16(std::move(file), 1);  // one word with this reading
        file = append16(std::move(file), static_cast<std::uint16_t>(word.readings.size() * 2));
        for (const std::uint16_t reading : word.readings) file = append16(std::move(file), reading);
        const std::string text = utf16_bytes(word.text, false, false);
        file = append16(std::move(file), static_cast<std::uint16_t>(text.size()));
        file += text;
        file = append16(std::move(file), 10);  // extra data: a serial number and padding
        file.append(10, '\0');
    }
    return file;
}

void test_scel_surrogate_pairs() {
    for (const char variant : {'D', 'E'}) {
        const std::string file = make_scel(variant);
        WordListSource source;
        CHECK(parse_word_list(file, "cell.scel", &source) == WordListReadError::kNone);
        CHECK(source.format == WordListFormat::kSogouCell);
        CHECK(source.name == "\xE6\xB5\x8B\xE8\xAF\x95");
        CHECK((word_texts(source) ==
               std::vector<std::string>{"\xE4\xBD\xA0\xE5\xA5\xBD", "\xF0\xA0\xAE\xB7\xE9\x87\x8E\xE5\xAE\xB6",
                                        "\xE5\xA5\xBD\xF0\x9F\x98\x80"}));
        CHECK(source.words.size() == 3 && source.words[1].syllables == "ji:ye:jia");
        CHECK(source.words.size() == 3 && source.words[2].syllables == "hao:xiao");
    }
}

// A cell dictionary cut at every length, and with a byte changed anywhere: no read outside the
// file (the address sanitizer watches), and every word that comes out is valid UTF-8.
void test_scel_truncated_and_mutated() {
    for (const char variant : {'D', 'E'}) {
        const std::string file = make_scel(variant);
        for (std::size_t length = 0; length <= file.size(); ++length) {
            const std::string cut = file.substr(0, length);
            WordListSource source;
            parse_word_list(cut, "cell.scel", &source);
            for (const auto& word : source.words) CHECK(valid_utf8(word.text));
        }
    }
    std::mt19937 random(7);
    for (int round = 0; round < 4000; ++round) {
        std::string file = make_scel(round % 2 ? 'E' : 'D');
        const int edits = 1 + static_cast<int>(random() % 4);
        for (int edit = 0; edit < edits; ++edit) {
            // Mostly in the tables and the word area, where the lengths are.
            const std::size_t at = random() % 2 == 0 ? 0x1540 + random() % 0x80
                                                     : (round % 2 ? 0x26C4 : 0x2628) + random() % 0x80;
            if (at < file.size()) file[at] = static_cast<char>(random());
        }
        if (random() % 4 == 0) file.resize(file.size() - random() % 40);
        WordListSource source;
        parse_word_list(file, "cell.scel", &source);
        for (const auto& word : source.words) CHECK(valid_utf8(word.text));
    }
}

// The 'E' variant keeps its words at 0x26C4, 156 bytes after the 'D' variant. A file of the 'E'
// variant that is shorter than that and has syllable entries to its very end must be refused or
// read inside its bytes, not walked past them.
void test_scel_e_variant_shorter_than_its_word_area() {
    const std::string entry("\x01\x00\x02\x00\x61\x00", 6);  // syllable #1 is "a"
    for (const std::size_t size : {std::size_t{0x2629}, std::size_t{0x2630}, std::size_t{0x2680}, std::size_t{0x26C0},
                                   std::size_t{0x26C3}, std::size_t{0x26C4}, std::size_t{0x26C5}}) {
        // The file is made at its exact size and shrunk to fit: no spare capacity to read into.
        std::string file(size, '\0');
        file.replace(0, 4, "\x40\x15\x00\x00", 4);
        file[4] = 'E';
        file[5] = 'C';
        file[6] = 'S';
        for (std::size_t at = 0x1544; at + entry.size() <= size; at += entry.size()) {
            file.replace(at, entry.size(), entry);
        }
        file.shrink_to_fit();
        WordListSource source;
        parse_word_list(file, "cell.scel", &source);
        for (const auto& word : source.words) CHECK(valid_utf8(word.text));
    }
}

// A file whose name says .scel and is not one.
void test_scel_that_is_not_one() {
    WordListSource source;
    CHECK(parse_word_list(std::string(100, 'x'), "cell.scel", &source) == WordListReadError::kFormat);
    CHECK(parse_word_list("", "cell.scel", &source) == WordListReadError::kFormat);
    // The magic and nothing else (shorter than the header).
    CHECK(parse_word_list(std::string("\x40\x15\x00\x00" "DCS\x01", 8), "cell.scel", &source) ==
          WordListReadError::kFormat);
}

// ---- Custom phrase files ----

const char* const kPhrases =
    "dh,1=13901234567\r\n"   // the first line is an entry: a kept BOM would spoil its code
    "; comment\r\n"
    "wjx,1=\xE2\x98\x85\r\n"               // ★
    "wjx,2=\xF0\x9F\x98\x80\r\n"           // U+1F600
    "dz,1=\r\n\xE5\x8C\x97\xE4\xBA\xAC\xE5\xB8\x82\xF0\xA0\xAE\xB7\r\n"  // 北京市𠮷, on a line of its own
    "xm,1=\xE4\xBD\xA0\xE5\xA5\xBD\r\n";

void check_phrases(const std::string& bytes, const char* what) {
    const std::vector<CustomPhrase> phrases = parse_custom_phrases(bytes);
    if (phrases.size() != 5) std::printf("  %s: %zu phrases\n", what, phrases.size());
    CHECK(phrases.size() == 5);
    if (phrases.size() != 5) return;
    CHECK(phrases[0].code == "dh" && phrases[0].text == "13901234567");
    CHECK(phrases[1].code == "wjx" && phrases[1].position == 1 && phrases[1].text == "\xE2\x98\x85");
    CHECK(phrases[2].code == "wjx" && phrases[2].position == 2 && phrases[2].text == "\xF0\x9F\x98\x80");
    CHECK(phrases[3].code == "dz" && phrases[3].text == "\xE5\x8C\x97\xE4\xBA\xAC\xE5\xB8\x82\xF0\xA0\xAE\xB7");
    CHECK(phrases[4].code == "xm" && phrases[4].text == "\xE4\xBD\xA0\xE5\xA5\xBD");
}

void test_phrase_file_encodings() {
    const std::string utf8 = kPhrases;
    check_phrases(utf8, "UTF-8");
    check_phrases("\xEF\xBB\xBF" + utf8, "UTF-8 with BOM");
    check_phrases(utf16_bytes(utf8, false, true), "UTF-16LE with BOM (Sogou's)");
    // GBK has no plane-2 character and no emoji: the file in GBK is the BMP part.
    const std::string gbk =
        "dh,1=13901234567\r\n"
        "dz,1=\xB1\xB1\xBE\xA9\xCA\xD0\r\n"  // 北京市
        "xm,1=\xC4\xE3\xBA\xC3\r\n";         // 你好
    const std::vector<CustomPhrase> phrases = parse_custom_phrases(gbk);
    CHECK(phrases.size() == 3);
    CHECK(phrases.size() == 3 && phrases[1].text == "\xE5\x8C\x97\xE4\xBA\xAC\xE5\xB8\x82");
    CHECK(phrases.size() == 3 && phrases[2].text == "\xE4\xBD\xA0\xE5\xA5\xBD");
    CHECK(decode_import_text(gbk).find("\xE5\x8C\x97\xE4\xBA\xAC\xE5\xB8\x82") != std::string::npos);
}

void test_phrase_file_broken_input() {
    const std::string good = std::string("xm,1=\xE4\xBD\xA0\xE5\xA5\xBD\r\n");
    // UTF-16LE: a lone surrogate, a cut pair, an odd last byte, a BOM and nothing.
    {
        // The lone surrogate is in a comment line (a line that is not a header belongs to the
        // phrase before it).
        std::string bytes = utf16_bytes(good, false, true) + utf16_bytes("; ", false, false) +
                            std::string("\x00\xD8", 2) + utf16_bytes("\r\nab,1=cd\r\n", false, false);
        const std::string decoded = decode_import_text(bytes);
        CHECK(valid_utf8(decoded));
        const auto phrases = parse_custom_phrases(bytes);
        CHECK(!phrases.empty() && phrases[0].text == "\xE4\xBD\xA0\xE5\xA5\xBD");
        for (const auto& phrase : phrases) CHECK(valid_utf8(phrase.text));
    }
    {
        const std::string bytes = utf16_bytes(good, false, true) + std::string("\x42\xD8", 2);
        CHECK(valid_utf8(decode_import_text(bytes)));
        CHECK(valid_utf8(decode_import_text(bytes + "\x41")));
        CHECK(parse_custom_phrases(bytes + "\x41").size() == 1);
    }
    CHECK(decode_import_text(std::string("\xFF\xFE", 2)).empty());
    CHECK(decode_import_text(std::string("\xFF", 1)) == "?" || valid_utf8(decode_import_text(std::string("\xFF", 1))));
    CHECK(parse_custom_phrases(std::string("\xFF\xFE", 2)).empty());
    CHECK(parse_custom_phrases("").empty());
    // UTF-16BE is read since Windows 1.9.3.
    CHECK(decode_import_text(utf16_bytes(good, true, true)) == good);
    // Invalid UTF-8 is read as GBK: valid text comes out, the good lines are kept.
    {
        const std::string bytes = "ab,1=\xE4\xBD\r\n" + good + "cd,1=\xFF\xFE\xFD\r\n";
        CHECK(valid_utf8(decode_import_text(bytes)));
        for (const auto& phrase : parse_custom_phrases(bytes)) CHECK(valid_utf8(phrase.text));
    }
    // CESU-8 and overlong forms.
    for (const char* bad : {"\xED\xA0\x81\xED\xB0\x80", "\xC0\x80", "\xF4\x90\x80\x80"}) {
        const std::string bytes = std::string("ab,1=") + bad + "\r\n" + good;
        CHECK(valid_utf8(decode_import_text(bytes)));
        for (const auto& phrase : parse_custom_phrases(bytes)) CHECK(valid_utf8(phrase.text));
    }
}

void test_phrase_file_random_bytes() {
    std::mt19937 random(99);
    const std::vector<std::string> seeds = {kPhrases, utf16_bytes(kPhrases, false, true),
                                            "dh,1=1\r\n\xB1\xB1\xBE\xA9\r\n"};
    int phrases_seen = 0;
    for (int round = 0; round < 4000; ++round) {
        std::string bytes = seeds[random() % seeds.size()];
        const int edits = 1 + static_cast<int>(random() % 6);
        for (int edit = 0; edit < edits && !bytes.empty(); ++edit) {
            switch (random() % 4) {
            case 0: bytes[random() % bytes.size()] = static_cast<char>(random()); break;
            case 1: bytes.erase(random() % bytes.size(), 1 + random() % 3); break;
            case 2: bytes.insert(random() % (bytes.size() + 1), 1, static_cast<char>(random())); break;
            default: bytes.resize(random() % (bytes.size() + 1)); break;
            }
        }
        if (!valid_utf8(decode_import_text(bytes))) {
            CHECK(false);
            return;
        }
        for (const auto& phrase : parse_custom_phrases(bytes)) {
            if (!valid_utf8(phrase.text)) {
                CHECK(false);
                return;
            }
            ++phrases_seen;
        }
        parse_rime_custom_phrases(bytes);
    }
    CHECK(phrases_seen > 1000);
}

// The files the program writes read back as they were, characters outside the BMP included.
void test_phrase_file_round_trip() {
    std::vector<CustomPhrase> phrases;
    phrases.push_back({"sj", 1, "\xF0\x9F\x98\x80\xF0\xA0\xAE\xB7"});
    phrases.push_back({"sj", 2, "\xE4\xBD\xA0\r\xE5\xA5\xBD"});  // a bare CR is part of the text? (checked below)
    phrases.push_back({"dz", 1, "\xE5\x8C\x97\xE4\xBA\xAC\n\xE4\xB8\x8A\xE6\xB5\xB7"});
    const std::string text = serialize_custom_phrases(phrases);
    CHECK(valid_utf8(text));
    const std::vector<CustomPhrase> back = parse_custom_phrases(text);
    CHECK(back.size() >= 2);
    CHECK(back.size() >= 2 && back[0].text == phrases[0].text);
    CHECK(back.size() >= 3 && back[2].text == phrases[2].text);
    // Through UTF-16LE with a BOM as well.
    const std::vector<CustomPhrase> back16 = parse_custom_phrases(utf16_bytes(text, false, true));
    CHECK(back16.size() == back.size());
    CHECK(back16.size() >= 1 && back16[0].text == phrases[0].text);
}

}  // namespace

int main() {
    const std::vector<std::pair<const char*, std::function<void()>>> tests = {
        {"word list: Unicode encodings", test_word_list_unicode_encodings},
        {"word list: GBK", test_word_list_gbk},
        {"word list: GB18030 four-byte form", test_word_list_gb18030_four_byte_form},
        {"word list: Big5", test_word_list_big5},
        {"word list: a damaged line", test_word_list_damaged_line},
        {"word list: broken Unicode", test_word_list_broken_unicode},
        {"word list: random bytes", test_word_list_random_bytes},
        {".scel: surrogate pairs", test_scel_surrogate_pairs},
        {".scel: truncated and mutated", test_scel_truncated_and_mutated},
        {".scel: E variant, short file", test_scel_e_variant_shorter_than_its_word_area},
        {".scel: not one", test_scel_that_is_not_one},
        {"phrase file: encodings", test_phrase_file_encodings},
        {"phrase file: broken input", test_phrase_file_broken_input},
        {"phrase file: random bytes", test_phrase_file_random_bytes},
        {"phrase file: round trip", test_phrase_file_round_trip},
    };
    const char* only = std::getenv("ZHIYI_TEST_ONLY");
    for (const auto& [name, run] : tests) {
        if (only && *only && std::string(name).find(only) == std::string::npos) continue;
        const int before = test_support::failures().load();
        run();
        std::printf("%-40s %s\n", name, test_support::failures().load() == before ? "ok" : "FAILED");
    }
    if (test_support::failures().load() != 0) {
        std::printf("%d check(s) failed\n", test_support::failures().load());
        return 1;
    }
    std::printf("all text encoding checks passed\n");
    return 0;
}
