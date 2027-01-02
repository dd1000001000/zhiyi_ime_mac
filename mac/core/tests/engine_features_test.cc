// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The engine features of Windows 1.9.1 on macOS, with the engine called directly (no SessionManager):
//
//   - issue #91: plain aux-code tables made into scheme packs (aux_table_import.h): every format the
//     public tables use, the encodings (UTF-8 with and without BOM, UTF-16, GBK, Big5; the bytes made
//     with iconv here, as the Windows test makes them with its code pages), a CSV's column, the
//     refusals; chars.tsv / aux_user.tsv lines written "字=码" or "字 码" (scheme_chars.h);
//   - issue #92: custom phrases "#[+N]" / "#[-N]" (days later / earlier);
//   - issue #89 and #93's settings: engine.shown_sentences,
//     long_input_syllables, unfinished_prefix_sentence; advanced.aux_direct and its keys, per method;
//   - issue #93: shuangpin's direct aux codes (an odd key count, the gather key), over a small made-up
//     dictionary and a 小鹤形-like table imported as a plain table;
//   - issue #89: the sentences of the first page when the last syllable is only begun or the input is
//     long, over the real dictionaries of the test bundle (ZHIYI_TEST_DATA_DIR; skipped without it).
//
// The cases follow the Windows tests of the same features; the dictionaries and tables are small
// made-up ones written here.

#include <iconv.h>
#include <unistd.h>

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <ctime>
#include <fstream>
#include <functional>
#include <memory>
#include <set>
#include <string>
#include <tuple>
#include <utility>
#include <variant>
#include <vector>

#include <zhiyi/vk_codes.h>

#include <cxxime/aux_code.h>
#include <cxxime/aux_table_import.h>
#include <cxxime/config.h>
#include <cxxime/context.h>
#include <cxxime/custom_phrases.h>
#include <cxxime/dict.h>
#include <cxxime/engine.h>
#include <cxxime/engine_runtime.h>
#include <cxxime/input_methods.h>
#include <cxxime/key_event.h>
#include <cxxime/pinyin_resource.h>
#include <cxxime/pinyin_scheme.h>
#include <cxxime/scheme_chars.h>
#include <cxxime/scheme_package.h>
#include <cxxime/spellings_index.h>

#include "config_store.h"
#include "pinyin_translator_internal.h"
#include "test_support.h"

namespace {

using cxxime::AuxTableImport;
using cxxime::convert_aux_table;

std::string g_temp;  // this run's folder

std::string joined(const std::vector<std::string>& texts) {
    std::string out;
    for (const std::string& text : texts) out += text + " | ";
    return out;
}

// `utf8` in `charset` ("GBK", "BIG5", "UTF-16LE"), as iconv writes it.
std::string encode(const std::string& utf8, const char* charset) {
    iconv_t cd = iconv_open(charset, "UTF-8");
    CHECK(cd != reinterpret_cast<iconv_t>(-1));
    if (cd == reinterpret_cast<iconv_t>(-1)) return {};
    std::string out(utf8.size() * 4 + 16, '\0');
    char* in = const_cast<char*>(utf8.data());
    std::size_t in_left = utf8.size();
    char* to = out.data();
    std::size_t to_left = out.size();
    CHECK(iconv(cd, &in, &in_left, &to, &to_left) != static_cast<std::size_t>(-1));
    iconv_close(cd);
    out.resize(out.size() - to_left);
    return out;
}

// ---------------------------------------------------------------------------------------------
// Issue #91: plain aux-code tables

// The pack a conversion made, read back the way an import checks it.
struct Pack {
    cxxime::SchemeManifest manifest;
    cxxime::AuxCharsTable table;
    bool ok = false;
};

Pack read_pack(const AuxTableImport& got) {
    Pack pack;
    cxxime::SchemeReport report;
    pack.ok = cxxime::parse_scheme_manifest(got.scheme_json, {}, &pack.manifest, &report) &&
              cxxime::read_aux_chars(got.chars_tsv, pack.manifest.aux_code, cxxime::AuxCharsKind::kData,
                                     &pack.table, &report);
    if (!pack.ok) std::printf("%s\n%s\n", report.summary().c_str(), got.scheme_json.c_str());
    return pack;
}

std::string codes_of(const Pack& pack, char32_t c) {
    const cxxime::AuxCharsEntry* entry = pack.table.find(c);
    std::string out;
    if (!entry) return out;
    for (const std::string& code : entry->codes) out += (out.empty() ? "" : ",") + code;
    return out;
}

std::string hint_of(const Pack& pack, char32_t c) {
    const cxxime::AuxCharsEntry* entry = pack.table.find(c);
    return entry ? entry->hint : std::string();
}

void test_char_equals_code() {
    // rime-lua-aux-code: a character on several lines, a word, a radical and a bad code skipped.
    const AuxTableImport got =
        convert_aux_table("张=gc\n张=zh\n的=bq\n是=ri\n中国=zg\n⺁=px\n好=1x\n\n", "ZRM-moran.txt", -1, 0.5);
    CHECK(got.ok);
    CHECK(got.format == "char=code");
    CHECK(got.encoding == "utf-8");
    CHECK(got.id == "zrm-moran");
    CHECK(got.name == "ZRM-moran");
    CHECK(got.lines == 7u);
    CHECK(got.chars == 3u);
    CHECK(got.skipped == 3u);
    CHECK(got.skipped_examples.size() == 3u);
    CHECK(!got.skipped_examples.empty() && got.skipped_examples[0] == "5: 中国=zg");
    const Pack pack = read_pack(got);
    CHECK(pack.ok);
    CHECK(codes_of(pack, U'张') == "gc,zh");
    CHECK(codes_of(pack, U'是') == "ri");
    CHECK(pack.manifest.kind == cxxime::SchemeKind::kAuxCode);
    CHECK(pack.manifest.aux_code.max_code_len == 2);
    CHECK(pack.manifest.aux_code.alphabet == "bcghiqrz");
    CHECK(pack.manifest.has_converted_from);
    CHECK(pack.manifest.converted_from.file == "ZRM-moran.txt");
    CHECK(pack.manifest.converted_from.format == "char=code");
}

void test_tab_with_split_column_and_comments() {
    // moqima-tables / rime-moran: a comment header, a third column (the split), a fourth one.
    const AuxTableImport got = convert_aux_table(
        "# moran_chai.txt\n# CC BY-NC-SA 4.0\n\n张\tgc\t弓长\t\n张\tgz\t弓长\n的\tbq\t白勺\n", "moran_chai.txt");
    CHECK(got.ok);
    CHECK(got.format == "char<Tab>code");
    CHECK(got.skipped == 0u);
    const Pack pack = read_pack(got);
    CHECK(pack.ok);
    CHECK(pack.manifest.aux_code.hint_column);
    CHECK(codes_of(pack, U'张') == "gc,gz");
    CHECK(hint_of(pack, U'张') == "弓长");
}

void test_own_chars_tsv_and_numbers_are_not_hints() {
    // Our own format (codes split by ','), and a Rime-like weight column that is not a hint.
    const AuxTableImport own = convert_aux_table("张\tgc,zh\n的\tbq\n", "mine.tsv");
    CHECK(own.ok);
    CHECK(codes_of(read_pack(own), U'张') == "gc,zh");
    const AuxTableImport weighted = convert_aux_table("张\tgc\t100\n的\tbq\t99\n", "w.tsv");
    CHECK(weighted.ok);
    CHECK(!read_pack(weighted).manifest.aux_code.hint_column);
}

void test_space_separated_and_code_first() {
    const AuxTableImport space = convert_aux_table("张 gc\n的 bq\n", "space.txt");
    CHECK(space.ok && space.format == "char code");
    CHECK(codes_of(read_pack(space), U'的') == "bq");
    const AuxTableImport tab = convert_aux_table("gc\t张\nbq\t的\nri\t是\n", "code-first.txt");
    CHECK(tab.ok && tab.format == "code<Tab>char");
    CHECK(codes_of(read_pack(tab), U'张') == "gc");
    const AuxTableImport eq = convert_aux_table("gc=张\nzh=张\nbq=的\n", "code-eq.txt");
    CHECK(eq.ok && eq.format == "code=char");
    CHECK(codes_of(read_pack(eq), U'张') == "gc,zh");
}

void test_rime_dict_header_skipped() {
    const AuxTableImport got = convert_aux_table(
        "# Rime dictionary\n# encoding: utf-8\n\n---\nname: test\nversion: \"1\"\nsort: original\n...\n张\tgc\n的\tbq\n",
        "moqi_aux.dict.yaml");
    CHECK(got.ok);
    CHECK(got.format == "rime char<Tab>code");
    CHECK(got.lines == 2u && got.skipped == 0u);
    CHECK(got.id == "moqi_aux" && got.name == "moqi_aux");
}

void test_csv_asks_for_a_column_then_reads_it() {
    // rime-wanxiang aux_code.csv: "拆分 码", no space, ｜ between codes, a quoted cell, an empty one.
    const std::string csv =
        "#,万象,墨奇,自然码\n"
        "张,弓长 gc,弓长 gc,弓长gc｜弓长gz\n"
        "的,白勺 bs,白勺 bs,\"白勺 bq,bs\"\n"
        "是,日走 rz,,日是rs\n";
    const AuxTableImport ask = convert_aux_table(csv, "aux_code.csv");
    CHECK(!ask.ok && ask.needs_column);
    CHECK(ask.columns == std::vector<std::string>({"万象", "墨奇", "自然码"}));
    const AuxTableImport got = convert_aux_table(csv, "aux_code.csv", 2);
    CHECK(got.ok);
    CHECK(got.format == "csv 自然码");
    CHECK(got.id == "aux_code-3");
    CHECK(got.name == "自然码 (aux_code)");
    const Pack pack = read_pack(got);
    CHECK(pack.ok);
    CHECK(codes_of(pack, U'张') == "gc,gz");
    CHECK(codes_of(pack, U'的') == "bq,bs");
    CHECK(hint_of(pack, U'张') == "弓长");
    // An empty cell: the character is not in that scheme (not a skipped line).
    const AuxTableImport moqi = convert_aux_table(csv, "aux_code.csv", 1);
    CHECK(moqi.ok && moqi.chars == 2u && moqi.lines == 2u && moqi.skipped == 0u);
    // A column that is not there: no codes.
    const AuxTableImport none = convert_aux_table(csv, "aux_code.csv", 3);
    CHECK(!none.ok && none.error_key == "aux_import.err_no_codes");
    // A column given for a plain table (zhiyi-scheme import t.txt --column 1): it has no columns, so
    // the column is ignored, not read past the end of an empty list.
    const AuxTableImport plain = convert_aux_table("张=gc\n的=bq\n", "plain.txt", 1);
    CHECK(plain.ok && plain.columns.empty());
    CHECK(plain.id == "plain" && plain.name == "plain" && plain.format == "char=code");
    CHECK(plain.scheme_json.find("\"column\"") == std::string::npos);
}

void test_encodings_and_bom() {
    const std::string text = "张=gc\n的=bq\n是=ri\n";
    const AuxTableImport gbk = convert_aux_table(encode(text, "GBK"), "copperay.txt");
    CHECK(gbk.ok && gbk.encoding == "gbk");
    CHECK(codes_of(read_pack(gbk), U'张') == "gc");
    const AuxTableImport utf16 = convert_aux_table("\xFF\xFE" + encode(text, "UTF-16LE"), "u16.txt");
    CHECK(utf16.ok && utf16.encoding == "utf-16le" && utf16.chars == 3u);
    const AuxTableImport utf16be = convert_aux_table("\xFE\xFF" + encode(text, "UTF-16BE"), "u16be.txt");
    CHECK(utf16be.ok && utf16be.chars == 3u);
    CHECK(codes_of(read_pack(utf16be), U'是') == "ri");
    const AuxTableImport bom = convert_aux_table("\xEF\xBB\xBF" + text, "bom.txt");
    CHECK(bom.ok && bom.chars == 3u && bom.encoding == "utf-8-bom");
    // Big5 (a Traditional table): characters GBK has not at those bytes.
    const std::string hant = "張=gc\n個=bq\n們=rm\n說=yd\n對=dc\n這=zy\n";
    const AuxTableImport big5 = convert_aux_table(encode(hant, "BIG5"), "cangjie-aux.txt");
    CHECK(big5.ok && big5.encoding == "big5");
    const Pack pack = read_pack(big5);
    CHECK(codes_of(pack, U'張') == "gc" && codes_of(pack, U'們') == "rm" && codes_of(pack, U'這') == "zy");
    // GB18030 four-byte forms are not in a table of characters GBK has; a GBK table of many lines.
    std::string many;
    for (const char* line : {"张=gc", "的=bq", "是=ri", "在=zt", "有=yy", "我=wo", "他=tr", "这=zw"}) {
        many += std::string(line) + "\r\n";
    }
    const AuxTableImport crlf = convert_aux_table(encode(many, "GBK"), "crlf.txt");
    CHECK(crlf.ok && crlf.encoding == "gbk" && crlf.chars == 8u && crlf.skipped == 0u);
}

void test_prefix_codes_dropped_and_sixteen_at_most() {
    // copperay 4.3: "阿=e" beside "阿=ek".
    std::string text = "阿=e\n阿=ek\n阿=ae\n";
    for (char c = 'a'; c <= 'z'; ++c) text += std::string("的=b") + c + "\n";
    const AuxTableImport got = convert_aux_table(text, "prefix.txt");
    CHECK(got.ok);
    const Pack pack = read_pack(got);
    CHECK(codes_of(pack, U'阿') == "ek,ae");
    CHECK(pack.table.find(U'的') && pack.table.find(U'的')->codes.size() == 16u);
}

void test_codes_lowercased_and_chinese_names_get_a_hash_id() {
    const AuxTableImport got = convert_aux_table("张=GC\n", "首尾码8105.txt");
    CHECK(got.ok && got.id.substr(0, 4) == "8105");
    CHECK(codes_of(read_pack(got), U'张') == "gc");
    const AuxTableImport chinese = convert_aux_table("张=gc\n", "汉心码.txt");
    CHECK(chinese.ok && chinese.id.substr(0, 4) == "aux-" && chinese.id.size() == 12u);
    CHECK(chinese.name == "汉心码");
}

void test_refuses_phrase_tables_and_files_without_codes() {
    // A Sogou phrase hook: "code,position=text", its codes carry the pinyin.
    const AuxTableImport sogou = convert_aux_table("z,2=这\nweiehh,1=隈\njiuryy,1=僦\n", "汉心挂接.txt");
    CHECK(!sogou.ok && sogou.error_key == "aux_import.err_phrase_table");
    CHECK(!sogou.error_args.empty() && sogou.error_args[0] == "z,2=这");
    // A chaizi dictionary: no codes of letters.
    const AuxTableImport chaizi = convert_aux_table("# chaizi\n丁\tyi!gz!\n七\tqi!hz!\n", "chaizi.dict.yaml");
    CHECK(!chaizi.ok && chaizi.error_key == "aux_import.err_no_codes");
    CHECK(!chaizi.error_args.empty() && chaizi.error_args[0] == "2");
    // A word list.
    CHECK(convert_aux_table("你好\n世界\n", "words.txt").error_key == "aux_import.err_no_codes");
    // Mostly not a table: refused, unless the ratio allows it.
    const std::string mostly_words = "张=gc\n你好\n世界\n";
    const AuxTableImport bad = convert_aux_table(mostly_words, "bad.txt");
    CHECK(bad.error_key == "aux_import.err_bad_lines");
    CHECK(bad.error_args == std::vector<std::string>({"2", "3", "2: 你好"}));
    CHECK(bad.skipped == 2u && bad.lines == 3u);  // (the counts stay with the answer)
    CHECK(convert_aux_table(mostly_words, "bad.txt", -1, 1.0).ok);
    // A note with commas is not a CSV table: no column question.
    const AuxTableImport note = convert_aux_table("安装方法,推荐,短语\n先打开设置\n", "readme.txt");
    CHECK(!note.needs_column && note.error_key == "aux_import.err_no_codes");
    CHECK(convert_aux_table("# nothing\n\n", "empty.txt").error_key == "aux_import.err_empty");
    CHECK(convert_aux_table("", "zero.txt").error_key == "aux_import.err_empty");
}

void test_chars_tsv_takes_equals_and_space_lines() {
    // aux_user.tsv dropped in as a rime-lua-aux-code table.
    cxxime::AuxCodeSpec spec;
    spec.alphabet = "abcdefghijklmnopqrstuvwxyz";
    spec.max_code_len = 6;
    cxxime::AuxCharsTable table;
    cxxime::SchemeReport report;
    CHECK(cxxime::read_aux_chars("张=gc\n的 bq\n是\tri\n中国=zg\n", spec, cxxime::AuxCharsKind::kData, &table,
                                 &report));
    CHECK(table.stats().chars == 3u && table.stats().skipped == 1u);
    CHECK(table.find(U'张') && table.find(U'张')->codes[0] == "gc");
    CHECK(table.find(U'的') && table.find(U'的')->codes[0] == "bq");
}

// ---------------------------------------------------------------------------------------------
// Issue #92: custom phrases a number of days away

std::tm day(int year, int month, int mday, int wday) {
    std::tm t{};
    t.tm_year = year - 1900;
    t.tm_mon = month - 1;
    t.tm_mday = mday;
    t.tm_hour = 15;
    t.tm_min = 4;
    t.tm_wday = wday;
    return t;
}

void test_date_offset_moves_all_variables() {
    const std::string phrase = "$year年$month月$day日 星期$weekday_cn $fullhour:$minute";
    const auto expand = [&](const std::string& offset, const std::tm& t) {
        return cxxime::expand_custom_phrase("#" + offset + phrase, t);
    };
    const std::tm new_years_eve = day(2026, 12, 31, 4);  // a Thursday
    CHECK(expand("[+1]", new_years_eve) == "2027年1月1日 星期五 15:04");
    CHECK(expand("[-1]", new_years_eve) == "2026年12月30日 星期三 15:04");
    CHECK(expand("[+0]", new_years_eve) == "2026年12月31日 星期四 15:04");
    CHECK(expand("[-1]", day(2027, 1, 1, 5)) == "2026年12月31日 星期四 15:04");
    CHECK(expand("[+7]", day(2026, 10, 31, 6)) == "2026年11月7日 星期六 15:04");
    CHECK(expand("[-1]", day(2026, 11, 1, 0)) == "2026年10月31日 星期六 15:04");
    // Leap years.
    CHECK(expand("[+1]", day(2028, 2, 28, 1)) == "2028年2月29日 星期二 15:04");
    CHECK(expand("[+1]", day(2028, 2, 29, 2)) == "2028年3月1日 星期三 15:04");
    CHECK(expand("[+1]", day(2027, 2, 28, 0)) == "2027年3月1日 星期一 15:04");
    CHECK(expand("[-1]", day(2028, 3, 1, 3)) == "2028年2月29日 星期二 15:04");
    CHECK(expand("[+366]", day(2028, 1, 1, 6)) == "2029年1月1日 星期一 15:04");
    // The limit: 3650 days either way.
    CHECK(expand("[+3650]", day(2026, 12, 19, 6)) == "2036年12月16日 星期二 15:04");
    CHECK(expand("[-3650]", day(2026, 12, 19, 6)) == "2016年12月21日 星期三 15:04");
    // Other forms stay in the text as typed; the variables are today's.
    const std::tm today = day(2026, 12, 19, 6);
    const std::string as_today = "2026年12月19日 星期六 15:04";
    for (const char* bad : {"[+3651]", "[-99999]", "[+123456]", "[1]", "[+]", "[+1", "[ +1]", "[+1 ]", "[+a]",
                            "(+1)", "[--1]", "[+1.5]"}) {
        if (expand(bad, today) != std::string(bad) + as_today) std::printf("  offset %s\n", bad);
        CHECK(expand(bad, today) == std::string(bad) + as_today);
    }
    CHECK(cxxime::expand_custom_phrase("#[+1]", today).empty());
    CHECK(cxxime::expand_custom_phrase("# [+1]$day", today) == " [+1]19");
    CHECK(cxxime::expand_custom_phrase("#$day[+1]", today) == "19[+1]");
    // Only right after the #; without the # nothing is filled.
    CHECK(cxxime::expand_custom_phrase("[+1]$day", today) == "[+1]$day");
}

void test_rime_export_skips_offset_phrases() {
    std::size_t skipped = 0;
    const std::string out = cxxime::serialize_rime_custom_phrases(
        {{"mt", 1, "#[+1]$month月$day日"}, {"dh", 1, "13901234567"}}, &skipped);
    CHECK(skipped == 1u);
    CHECK(out.find("$month") == std::string::npos);
    CHECK(out.find("13901234567\tdh\t9") != std::string::npos);
    // Sogou's own file keeps them as they are.
    const auto again = cxxime::parse_custom_phrases("mt,1=#[+1]$month月$day日\r\n");
    CHECK(again.size() == 1u && again[0].text == "#[+1]$month月$day日");
}

// ---------------------------------------------------------------------------------------------
// The settings of #89 and #93

void test_sentence_limits_default_round_trip_and_stay_in_range(const std::string& data_dir) {
    cxxime::Config config;
    CHECK(config.shown_sentences == 5);
    CHECK(config.unfinished_prefix_sentence && config.long_input_syllables == 4);
    cxxime::Config shipped;
    CHECK(shipped.load(data_dir + "/default.json"));
    CHECK(shipped.shown_sentences == 5);
    CHECK(shipped.unfinished_prefix_sentence && shipped.long_input_syllables == 4);
    config.shown_sentences = 3;
    config.unfinished_prefix_sentence = false;
    config.long_input_syllables = 6;
    cxxime::Config loaded;
    CHECK(loaded.load_user_json(config.to_user_json()));
    CHECK(loaded.shown_sentences == 3);
    CHECK(!loaded.unfinished_prefix_sentence && loaded.long_input_syllables == 6);
    CHECK(loaded.load_user_json(
        R"({"engine": {"shown_sentences": 0, "long_input_syllables": -3}})"));
    CHECK(loaded.shown_sentences == 1 && loaded.long_input_syllables == 0);
    CHECK(loaded.load_user_json(
        R"({"engine": {"shown_sentences": 99, "long_input_syllables": 99}})"));
    CHECK(loaded.shown_sentences == 12 && loaded.long_input_syllables == 30);
    // Values of another type keep what was there.
    CHECK(loaded.load_user_json(
        R"({"engine": {"shown_sentences": "many", "unfinished_prefix_sentence": 1}})"));
    CHECK(loaded.shown_sentences == 12);
    CHECK(!loaded.unfinished_prefix_sentence);
}

void test_aux_direct_settings(const std::string& data_dir) {
    const cxxime::Config defaults;
    CHECK(!defaults.advanced.aux_direct && defaults.advanced.aux_gather_key == "/");
    CHECK(defaults.advanced.aux_direct_slots == 2);
    cxxime::Config shipped;
    CHECK(shipped.load(data_dir + "/default.json"));
    CHECK(!shipped.advanced.aux_direct && shipped.advanced.aux_gather_key == "/");
    CHECK(shipped.advanced.aux_direct_slots == 2);

    // The gather key is never the lead key: "/" as the lead key makes it "`", and the other way.
    cxxime::Config lead_slash;
    CHECK(lead_slash.load_json(R"({"advanced": {"aux_code_key": "/", "aux_direct": true}})"));
    CHECK(lead_slash.advanced.aux_gather_key == "`");
    cxxime::Config same;
    CHECK(same.load_json(R"({"advanced": {"aux_code_key": "`", "aux_gather_key": "`", "aux_direct_slots": 9}})"));
    CHECK(same.advanced.aux_gather_key == "/");
    CHECK(same.advanced.aux_direct_slots == 3);

    // Per method (methods.<lang>.shuangpin.*), written for shuangpin only.
    cxxime::Config methods;
    CHECK(methods.load_json(R"({"methods": {"zh_hans": {"shuangpin": {"aux_code": true, "aux_code_key": "/",
        "aux_direct": true, "aux_gather_key": "/"}}}})"));
    const cxxime::PinyinMethodSettings& sp = methods.input_methods.hans_pinyin["shuangpin"];
    CHECK(sp.aux_direct && sp.aux_gather_key == "`");
    const cxxime::Config used = cxxime::method_config(methods, cxxime::Language::kHans, "shuangpin");
    CHECK(used.advanced.aux_direct && used.advanced.aux_gather_key == "`");
    methods.input_methods.in_user_file = true;
    const std::string saved = methods.to_user_json();
    CHECK(saved.find("aux_direct") != std::string::npos && saved.find("aux_gather_key") != std::string::npos);
    cxxime::Config again;
    CHECK(again.load_user_json(saved));
    CHECK(again.input_methods.hans_pinyin["shuangpin"].aux_direct);
    // Full pinyin's settings do not carry them.
    const std::string full = methods.to_user_json();
    const std::size_t full_at = full.find("\"full\"");
    if (full_at != std::string::npos) {
        const std::size_t end = full.find('}', full_at);
        CHECK(full.substr(full_at, end - full_at).find("aux_direct") == std::string::npos);
    }
}

// ---------------------------------------------------------------------------------------------
// Issue #93: shuangpin's direct aux codes

// A few characters' codes as a 小鹤形 table has them (two letters: the first and last part).
const char* const kShapeTable = "真=zm\n镇=jz\n针=js\n震=yc\n我=wo\n迹=zy\n记=yj\n应=gy\n影=jz\n";

using Spellings = std::vector<std::tuple<std::string, std::string, int, float>>;

Spellings xiaohe_spellings() {
    const int normal = cxxime::kNormalSpelling;
    const int abbreviation = cxxime::kAbbreviation;
    return {{"vf", "zhen", normal, 0.0f},         {"wo", "wo", normal, 0.0f},
            {"ji", "ji", normal, 0.0f},           {"j", "ji", abbreviation, -0.6931472f},
            {"w", "wo", abbreviation, -0.6931472f}, {"v", "zhen", abbreviation, -0.6931472f}};
}

// Microsoft shuangpin: ying = y; (';' is a final there).
Spellings microsoft_spellings() {
    const int normal = cxxime::kNormalSpelling;
    return {{"vf", "zhen", normal, 0.0f}, {"y;", "ying", normal, 0.0f}, {"wo", "wo", normal, 0.0f},
            {"ji", "ji", normal, 0.0f},   {"j", "ji", cxxime::kAbbreviation, -0.6931472f}};
}

// The table imported as the user would ("Import…" of a plain file): custom:xhx.
struct ImportedTable {
    std::string root = g_temp + "/aux-direct";
    explicit ImportedTable(const char* codes = kShapeTable) {
        const AuxTableImport pack = convert_aux_table(codes, "xhx.txt");
        CHECK(pack.ok && pack.id == "xhx");
        const std::string folder = root + "/custom/xhx";
        CHECK(std::system(("/bin/mkdir -p '" + folder + "' '" + root + "/builtin'").c_str()) == 0);
        std::ofstream(folder + "/scheme.json", std::ios::binary) << pack.scheme_json;
        std::ofstream(folder + "/chars.tsv", std::ios::binary) << pack.chars_tsv;
        cxxime::AuxPackRoots roots;
        roots.builtin = root + "/builtin";
        roots.custom = root + "/custom";
        const auto table = cxxime::AuxCodeTable::load_scheme("custom:xhx", roots);
        CHECK(table && table->ready_for("custom:xhx"));
        cxxime::AuxCodeTable::set_shared(table);
    }
    ~ImportedTable() {
        cxxime::AuxCodeTable::set_shared(nullptr);
        test_support::remove_tree(root);
    }
};

struct Options {
    bool aux = true;
    bool direct = true;
    bool microsoft = false;
    const char* lead = "`";
    const char* gather = "/";
    bool sentence = false;  // advanced.aux_direct_sentence
};

int g_shuangpin_files = 0;

struct Shuangpin {
    std::string dict_path = g_temp + "/sp-" + std::to_string(++g_shuangpin_files) + ".dict";
    std::string spellings_path = g_temp + "/sp-" + std::to_string(g_shuangpin_files) + ".spellings";
    std::shared_ptr<cxxime::Dict> dict = std::make_shared<cxxime::Dict>(cxxime::UserDictKind::PINYIN);
    std::shared_ptr<const cxxime::PinyinResourceSet> resources;
    cxxime::Config config;
    cxxime::Engine engine;
    bool ready = false;

    explicit Shuangpin(const Options& o = {}) {
        CHECK(cxxime::Dict::create_test_dict(dict_path, {{"zhen", "真", 900},
                                                         {"zhen", "镇", 500},
                                                         {"zhen", "震", 400},
                                                         {"zhen", "针", 300},
                                                         {"wo", "我", 900},
                                                         {"ji", "记", 800},
                                                         {"ji", "迹", 300},
                                                         {"zhen:ji", "真迹", 600},
                                                         {"wo:zhen", "我真", 500},
                                                         {"ying", "应", 800},
                                                         {"ying", "影", 700}}));
        CHECK(dict->open_dict(dict_path));
        CHECK(cxxime::SpellingsIndex::create_test_trie(spellings_path,
                                                       o.microsoft ? microsoft_spellings() : xiaohe_spellings()));
        const char* scheme = o.microsoft ? "microsoft_shuangpin" : "xiaohe_shuangpin";
        resources = cxxime::PinyinResourceSet::create(scheme, cxxime::PinyinSchemeKind::kShuangpin, spellings_path);
        CHECK(resources != nullptr);
        config.page_size = 5;
        config.laya.rank = false;
        config.laya.compose = false;
        config.laya.next_words = false;
        config.emoji_candidates = false;
        config.english.mixed_in_chinese = false;
        config.pinyin_scheme = scheme;
        config.advanced.aux_code = o.aux;
        config.advanced.aux_code_scheme = "custom:xhx";
        config.advanced.aux_code_key = o.lead;
        config.advanced.aux_direct = o.direct;
        config.advanced.aux_gather_key = o.gather;
        config.advanced.aux_direct_sentence = o.sentence;
        ready = resources &&
                engine.initialize(cxxime::EngineRuntimeState::create(config, dict, nullptr, resources, nullptr));
        CHECK(ready);
        engine.set_query_deadline_ms(0);
        engine.set_trace_enabled(false);
    }
    ~Shuangpin() {
        engine.finalize();
        dict->close();
        ::unlink(dict_path.c_str());
        ::unlink(spellings_path.c_str());
    }
    bool apply() {
        return engine.apply_runtime_state(cxxime::EngineRuntimeState::create(config, dict, nullptr, resources, nullptr));
    }

    void press(std::uint32_t vk) {
        cxxime::KeyEvent event;
        event.keycode = vk;
        engine.process_key(event);
    }
    void type(const std::string& keys) {
        for (const char ch : keys) {
            press(ch == ';'   ? VK_OEM_1
                  : ch == '`' ? VK_OEM_3
                  : ch == '/' ? VK_OEM_2
                  : (ch >= '0' && ch <= '9') ? static_cast<std::uint32_t>(ch)
                              : static_cast<std::uint32_t>(ch - 'a' + 'A'));
        }
    }
    const cxxime::Context& context() const { return engine.context(); }
    std::vector<std::string> shown() const {
        std::vector<std::string> out;
        for (const auto& entry : context().translation().entries) out.push_back(entry.candidate.text);
        return out;
    }
    std::string hint(std::size_t index) const {
        const std::vector<std::string> hints = engine.shown_hints(context().translation().entries);
        return index < hints.size() ? hints[index] : std::string();
    }
    std::vector<std::string> page(const std::string& keys) {
        type(keys);
        std::vector<std::string> out = shown();
        engine.clear();
        return out;
    }
    std::string take_commit() { return engine.take_commit_text_with_source().first; }
};

void test_aux_direct_off_keeps_every_page() {
    ImportedTable table;
    Shuangpin no_aux(Options{false, false});
    Shuangpin off(Options{true, false});
    Shuangpin on(Options{true, true});
    for (const char* keys : {"vf", "vfj", "vfji", "wovfj", "wo", "wov", "vfjz"}) {
        const std::vector<std::string> base = no_aux.page(keys);
        CHECK(joined(off.page(keys)) == joined(base));
        // Even key counts: the switch on changes nothing either.
        if (std::string(keys).size() % 2 == 0) CHECK(joined(on.page(keys)) == joined(base));
    }
    // The gather key off: "/" does what it did (no aux state).
    off.type("vfjz/");
    CHECK(!off.context().aux_active());
}

void test_aux_direct_no_table_no_direct_reading() {
    Shuangpin off(Options{true, false});
    Shuangpin on(Options{true, true});
    CHECK(joined(on.page("vfj")) == joined(off.page("vfj")));
}

void test_aux_direct_odd_key_count() {
    ImportedTable table;
    Shuangpin off(Options{true, false});
    Shuangpin on(Options{true, true});
    const std::vector<std::string> base = off.page("vfj");
    on.type("vfj");
    const std::vector<std::string> page = on.shown();
    CHECK(page.size() >= 3 && !base.empty());
    if (page.size() < 3 || base.empty()) return std::printf("  vfj: %s\n", joined(page).c_str()), void();
    CHECK(page[0] == base[0]);  // the usual first stays first
    CHECK(page[1] == "镇");     // j: 镇 jz, 针 js
    CHECK(page[2] == "针");
    CHECK(on.hint(1).find('j') != std::string::npos);
    CHECK(std::count(page.begin(), page.end(), std::string("镇")) == 1);
    CHECK(page.size() == std::min<std::size_t>(base.size() + 2, static_cast<std::size_t>(on.config.page_size)));
    // Picking it takes all three keys.
    on.press('2');
    CHECK(on.take_commit() == "镇");
    CHECK(!on.context().is_composing());
}

void test_aux_direct_slots() {
    ImportedTable table;
    Shuangpin one;
    one.config.advanced.aux_direct_slots = 1;
    CHECK(one.apply());
    one.type("vfj");
    const std::vector<std::string> page = one.shown();
    // One slot: 镇 after the first, and 针 (the second of j) not on the page at all ("真迹 | 镇").
    CHECK(page.size() >= 2 && page[1] == "镇");
    CHECK(std::find(page.begin(), page.end(), std::string("针")) == page.end());

    Shuangpin off(Options{true, false});
    Shuangpin on(Options{true, true});
    CHECK(joined(on.page("vfj")) != joined(off.page("vfj")));
    CHECK(joined(on.page("wovfj")) != joined(off.page("wovfj")));
}

void test_aux_direct_gather_key() {
    ImportedTable table;
    Shuangpin on(Options{true, true});
    on.type("vfjz/");
    CHECK(on.context().aux_active() && on.context().aux_gathered());
    CHECK(on.context().active_input() == "vf");
    CHECK(on.context().aux_input() == "jz");
    CHECK(on.context().composition().aux_suffix() == "jz/");
    CHECK(!on.context().aux_error());
    CHECK(!on.shown().empty() && on.shown().front() == "镇");
    CHECK(on.hint(0).find("jz") != std::string::npos);
    // Letters after it start the next syllable and the code stays on its character (Windows 1.9.3, issue
    // #96; eaten before). Backspace takes them off, then puts the code's letters back as keys.
    on.type("zi");
    CHECK(!on.context().aux_active());
    CHECK(on.context().active_input() == "vfzi");
    CHECK(on.context().composition().active().aux_marks.size() == 1 &&
          on.context().composition().active().aux_marks[0].code == "jz");
    on.press(VK_BACK);
    on.press(VK_BACK);
    CHECK(on.context().aux_gathered() && on.context().aux_input() == "jz");
    on.press(VK_BACK);
    CHECK(!on.context().aux_active());
    CHECK(on.context().active_input() == "vfjz");
    // Enter commits what was typed.
    on.type("/");
    CHECK(on.context().aux_gathered());
    on.press(VK_RETURN);
    CHECK(on.take_commit() == "vfjz/");
    on.engine.clear();

    // After a sentence.
    on.type("wovfjz/");
    CHECK(on.context().aux_gathered() && on.context().active_input() == "wovf");
    CHECK(!on.shown().empty() && !on.context().aux_error() && on.shown().front() == "我镇");
    on.engine.clear();

    // A code before the two letters, of whole syllables.
    on.type("jz/");  // three keys: no code before the two letters
    CHECK(!on.context().aux_active());
    on.engine.clear();
    on.type("wovjz/");  // an odd count before the letters: no whole syllables
    CHECK(!on.context().aux_active());
    on.engine.clear();
}

void test_aux_direct_semicolon_is_never_an_aux_letter() {
    ImportedTable table;
    Shuangpin off(Options{true, false, true});
    Shuangpin on(Options{true, true, true});
    CHECK(joined(on.page("vfy;")) == joined(off.page("vfy;")));
    CHECK(joined(on.page("y;")) == joined(off.page("y;")));
    CHECK(joined(on.page("vfy;y;")) == joined(off.page("vfy;y;")));
    // The two letters before the gather key must be letters.
    on.type("vfy;/");
    CHECK(!on.context().aux_active());
    on.engine.clear();
    on.type("y;jz/");
    CHECK(on.context().aux_gathered() && on.context().active_input() == "y;");
    CHECK(!on.shown().empty() && on.shown().front() == "影");
    on.engine.clear();
    // An odd count ending in a letter after ';': the aux reading of y; + j.
    on.type("y;j");
    const std::vector<std::string> page = on.shown();
    CHECK(std::find(page.begin(), page.end(), std::string("影")) != page.end());
}

void test_aux_direct_lead_key_slash_gathers_with_backtick() {
    ImportedTable table;
    cxxime::Config file;
    CHECK(file.load_json(R"({"advanced": {"aux_code": true, "aux_code_key": "/", "aux_direct": true}})"));
    const std::string gather = file.advanced.aux_gather_key;
    Shuangpin on(Options{true, true, false, "/", gather.c_str()});
    on.type("vfjz`");
    CHECK(on.context().aux_gathered() && on.context().composition().aux_suffix() == "jz`");
    on.engine.clear();
    // "/" is the lead key as before: its aux state, nothing gathered.
    on.type("vfjz/");
    CHECK(on.context().aux_active() && !on.context().aux_gathered());
    CHECK(on.context().active_input() == "vfjz" && on.context().aux_input().empty());
}

// Issue #116 (advanced.aux_direct_first): the best aux reading before the usual first candidate, when its
// letter is inside the input. vfjwo is zhen + j + wo.
Options with_sentences() {
    Options options;
    options.sentence = true;
    return options;
}

bool set_first(Shuangpin& ime, bool first) {
    ime.config.advanced.aux_direct_first = first;
    ime.config.lattice.aux_letter_first = 0.0;  // the words of this small dictionary lie too close together for its price
    return ime.apply();
}

void test_aux_first_settings(const std::string& data_dir) {
    cxxime::Config shipped;
    CHECK(shipped.load(data_dir + "/default.json"));
    CHECK(!cxxime::Config().advanced.aux_direct_first && !shipped.advanced.aux_direct_first);
    // Shuangpin's own, in each of the two languages; kept over a save.
    cxxime::Config config;
    CHECK(config.load_json(R"({"methods": {"zh_hant": {"shuangpin": {"aux_direct_first": true}}}})"));
    config.input_methods.in_user_file = true;
    cxxime::Config again;
    CHECK(again.load_user_json(config.to_user_json()));
    using cxxime::Language;
    CHECK(cxxime::method_config(again, Language::kHant, "shuangpin").advanced.aux_direct_first);
    CHECK(!cxxime::method_config(again, Language::kHans, "shuangpin").advanced.aux_direct_first);
    CHECK(!cxxime::method_config(again, Language::kHant, "full").advanced.aux_direct_first);
}

void test_aux_first_moves_the_best_one_up() {
    ImportedTable table;
    Shuangpin behind(with_sentences()), first(with_sentences());
    CHECK(set_first(first, true));
    const std::vector<std::string> usual = behind.page("vfjwo");
    first.type("vfjwo");
    std::vector<std::string> page = first.shown();
    CHECK(usual.size() >= 3 && usual[1] == "镇我");
    if (usual.size() < 3 || page.size() < 3) return;
    CHECK(page[0] == usual[1] && first.hint(0) == "j");
    // 1.9.6: whole syllables with a letter leave no j read as an initial (真迹我); the keys are the last item
    CHECK(joined(page) == joined(std::vector<std::string>{"镇我", "针我", "vfjwo"}));
    CHECK(first.hint(1) == "j" && first.hint(2).empty());
    CHECK(first.context().highlighted() == 0);
    first.press(VK_SPACE);
    CHECK(first.take_commit() == "镇我" && !first.context().is_composing());
    // Corrected, the page is made anew.
    first.type("vfjwo");
    first.press(VK_BACK);
    first.type("o");
    CHECK(first.shown().front() == "镇我");
    first.engine.clear();
    // 1.9.5 (issue #126): it brings the letters inside sentences with it; before, it needed their own setting too.
    Shuangpin end_only;
    CHECK(end_only.page("vfjwo").front() != "镇我");
    CHECK(set_first(end_only, true));
    CHECK(end_only.page("vfjwo").front() == "镇我");
}

void test_aux_first_leaves_other_input_alone() {
    ImportedTable table;
    Shuangpin behind(with_sentences()), first(with_sentences());
    CHECK(set_first(first, true));
    // Two letters after one another, none.
    for (const char* keys : {"vfjwoz", "wovfjzwo", "vfwo", "vfji", "wo"}) {
        const std::string usual = joined(behind.page(keys)), page = joined(first.page(keys));
        if (page != usual) std::printf("  %s: %s / %s\n", keys, usual.c_str(), page.c_str());
        CHECK(page == usual);
    }
    // 1.9.5 (issue #126): the letter at the end counts like one inside; the usual first is second then.
    for (const auto& [keys, wanted] : std::vector<std::pair<const char*, const char*>>{{"vfj", "镇"}, {"wovfj", "我镇"}}) {
        const std::vector<std::string> usual = behind.page(keys), page = first.page(keys);
        CHECK(page.size() >= 2 && usual.front() != wanted);
        CHECK(page.size() >= 2 && page[0] == wanted);
    }
}

// A text stands once on a page, also when both ways to read the keys give it.
void test_aux_first_shows_a_text_once() {
    ImportedTable table;
    for (const bool up : {false, true}) {
        Shuangpin ime(with_sentences());
        CHECK(set_first(ime, up));
        for (const char* keys : {"vfj", "vfjz", "wovfj", "vfjwo", "wovfjz", "vfjwoz", "vfwoj", "vfwowo", "vfwz", "wovj"}) {
            const std::vector<std::string> page = ime.page(keys);
            const std::set<std::string> texts(page.begin(), page.end());
            if (texts.size() != page.size()) std::printf("  %s: %s\n", keys, joined(page).c_str());
            CHECK(texts.size() == page.size());
        }
    }
}

void test_aux_first_pages_and_refreshes() {
    ImportedTable table;
    for (const int size : {2, 5}) {
        Shuangpin ime(with_sentences());
        ime.config.page_size = size;
        CHECK(set_first(ime, true));
        ime.type("vfjwo");
        const std::vector<std::string> page = ime.shown();
        CHECK(static_cast<int>(page.size()) <= size && page.front() == "镇我");
        // A late answer of a model makes the page again: nothing moves.
        CHECK(ime.engine.refresh_continuation(ime.engine.continuation_key()));
        CHECK(joined(ime.shown()) == joined(page));
        // With another table the letters are read anew.
        const auto letters = cxxime::AuxCodeTable::shared("custom:xhx");
        CHECK(letters != nullptr);
        {
            ImportedTable other("针=js\n镇=xz\n我=wo\n");
            CHECK(ime.engine.refresh_continuation(ime.engine.continuation_key()));
            CHECK(ime.shown().front() == "针我");
            Shuangpin now(with_sentences());
            CHECK(set_first(now, true));
            CHECK(now.page("vfjwo").front() == "针我");  // what the letters give now
        }
        cxxime::AuxCodeTable::set_shared(letters);
        CHECK(ime.engine.refresh_continuation(ime.engine.continuation_key()));
        CHECK(joined(ime.shown()) == joined(page));
        // No text comes twice, page after page.
        std::vector<std::string> all = page;
        for (int i = 0; i < 30; ++i) {
            const int at = ime.context().page_offset();
            ime.press(VK_NEXT);
            if (ime.context().page_offset() == at) break;
            for (const std::string& text : ime.shown()) all.push_back(text);
        }
        for (const std::string& text : all) CHECK(std::count(all.begin(), all.end(), text) == 1);
    }
}

// Words the user put in an order for these keys keep it.
void test_aux_first_after_the_users_order() {
    ImportedTable table;
    Shuangpin ime(with_sentences());
    CHECK(set_first(ime, true));
    const std::string order = g_temp + "/aux-first-order.tsv";
    CHECK(ime.dict->load_manual_candidate_order(order));
    CHECK(ime.dict->replace_manual_candidate_order_and_save("zhenwo", {{"针我", "zhenwo", "zhen:wo"}}));
    CHECK(ime.page("vfjwo").front() == "针我");
    ::unlink(order.c_str());
}

// ---------------------------------------------------------------------------------------------
// Settings of Windows 1.9.4: the length of a recording (issue #122), the text while speaking (#117), the keys
// of the second and third candidate (#98)

void test_voice_and_select_settings(const std::string& data_dir) {
    const auto seconds = [](const std::string& json) {
        cxxime::Config config;
        CHECK(config.load_user_json(json));
        return config.voice_max_seconds;
    };
    cxxime::Config shipped;
    CHECK(shipped.load(data_dir + "/default.json"));
    CHECK(shipped.voice_max_seconds == 120 && cxxime::Config().voice_max_seconds == 120);
    // 60 in a file from before 1.5 is the old default nobody chose; any other number was chosen.
    CHECK(seconds(R"({"voice": {"max_seconds": 60}})") == 120);
    CHECK(seconds(R"({"schema": {"version": "1.4"}, "voice": {"max_seconds": 60}})") == 120);
    CHECK(seconds(R"({"schema": {"version": "1.4"}, "voice": {"max_seconds": 45}})") == 45);
    CHECK(seconds(R"({"schema": {"version": "1.5"}, "voice": {"max_seconds": 60}})") == 60);
    CHECK(seconds(R"({"schema": {"version": "1.5"}, "voice": {"max_seconds": 1}})") == 5);
    CHECK(seconds(R"({"schema": {"version": "1.5"}, "voice": {"max_seconds": 9999}})") == 300);
    CHECK(seconds("{}") == 120);
    // The Mac's own file has no version: read as this one's (ConfigStore::engine_user_json), its 60 was chosen.
    const auto mac_seconds = [&](const std::string& json) {
        return seconds(ConfigStore::engine_user_json(shipped, json));
    };
    CHECK(mac_seconds(R"({"voice": {"max_seconds": 60}})") == 60);
    CHECK(mac_seconds(R"({"schema": {"version": "1.4"}, "voice": {"max_seconds": 60}})") == 120);
    CHECK(mac_seconds("{}") == 120);
    // Saved with its schema, so that a 60 chosen now stays.
    cxxime::Config chosen;
    chosen.voice_max_seconds = 60;
    CHECK(chosen.to_user_json().find("\"1.7\"") != std::string::npos);  // 1.9.6's
    CHECK(seconds(chosen.to_user_json()) == 60);

    CHECK(!shipped.voice_text_in_box && shipped.select_second_third.empty());
    for (const char* value : {"", "semicolon_quote", "shift", "ctrl", "alt", "Shift"}) {
        cxxime::Config config;
        CHECK(config.load_user_json(std::string(R"({"voice": {"text_in_box": true}, "shortcuts": {"select_second_third": ")") +
                                    value + "\"}}"));
        const std::string known = value == std::string("alt") || value == std::string("Shift") ? "" : value;
        CHECK(config.voice_text_in_box && config.select_second_third == known);
        cxxime::Config again;
        CHECK(again.load_user_json(config.to_user_json()));
        CHECK(again.voice_text_in_box && again.select_second_third == known);
        // What the shell reads.
        const std::string runtime = config.to_runtime_json();
        CHECK(runtime.find("text_in_box") != std::string::npos && runtime.find("select_second_third") != std::string::npos);
    }
}

// ---------------------------------------------------------------------------------------------
// Issue #89: the first page's sentences, over the real dictionaries

struct FirstPage {
    std::vector<std::string> texts;
    std::size_t leading = 0;    // whole-input sentences before the first part
    std::size_t sentences = 0;  // whole-input sentences on the page and set aside
    std::size_t page_sentences = 0;  // whole-input sentences on the page
    std::size_t parts = 0;      // parts of the input on the page
    std::string first_part;
    std::size_t first_part_bytes = 0;
    std::vector<std::string> next;  // the second page
    std::size_t next_sentences = 0;  // whole-input sentences opening it
};

struct Composer {
    std::string data;
    std::shared_ptr<cxxime::Dict> dict = std::make_shared<cxxime::Dict>(cxxime::UserDictKind::PINYIN);
    bool ready = false;
    explicit Composer(const std::string& data_dir) : data(data_dir) { ready = dict->open_dict(data + "/pinyin.dict.bin"); }
    ~Composer() { dict->close(); }

    FirstPage page(const std::string& code, double gap, bool prefix, int shown, int long_syllables = 4,
                   const char* scheme = nullptr) {
        cxxime::Config config;
        config.page_size = 7;
        config.candidate_learning = false;
        config.emoji_candidates = false;
        config.phrases.enable = false;
        config.laya.rank = false;
        config.laya.compose = false;
        config.laya.next_words = false;
        config.long_input_syllables = long_syllables;
        config.lattice.second_sentence = gap;
        config.unfinished_prefix_sentence = prefix;
        config.shown_sentences = shown;
        std::string spellings = data + "/pinyin.spellings.bin";
        if (scheme) {
            config.pinyin_scheme = scheme;
            spellings = data + "/" + cxxime::resolve_shuangpin_scheme(scheme).spelling_filename;
        }
        const auto& resolved = cxxime::resolve_pinyin_scheme(config.pinyin_scheme);
        cxxime::Engine engine;
        FirstPage result;
        const auto resources = cxxime::PinyinResourceSet::create(resolved.id, resolved.kind, spellings,
                                                                 cxxime::PinyinSpellingRequirement::kRequired);
        if (!engine.initialize(cxxime::EngineRuntimeState::create(config, dict, nullptr, resources, nullptr))) {
            CHECK(false);
            return result;
        }
        engine.set_query_deadline_ms(0);
        engine.set_partial_selection_enabled(true);
        for (const char ch : code) {
            cxxime::KeyEvent event;
            event.keycode = static_cast<std::uint32_t>(ch - 'a' + 'A');
            engine.process_key(event);
        }
        const auto is_sentence = [&](const cxxime::CandidateEntry& entry) {
            const auto* action = std::get_if<cxxime::TextSelectionAction>(&entry.selection);
            return action && action->consumed_input_bytes == code.size() &&
                   entry.candidate.origin == cxxime::CandidateOrigin::kComposed;
        };
        bool in_front = true;
        const auto count = [&](const cxxime::CandidateEntry& entry, bool on_page) {
            const auto* action = std::get_if<cxxime::TextSelectionAction>(&entry.selection);
            if (!action) return;
            if (action->consumed_input_bytes < code.size()) {
                if (on_page) ++result.parts;
                if (on_page && in_front) {
                    result.first_part = entry.candidate.text;
                    result.first_part_bytes = action->consumed_input_bytes;
                }
                if (on_page) in_front = false;
            } else if (is_sentence(entry)) {
                ++result.sentences;
                if (on_page) ++result.page_sentences;
                if (on_page && in_front) ++result.leading;
            }
        };
        const auto& translation = engine.context().translation();
        for (const auto& entry : translation.entries) {
            result.texts.push_back(entry.candidate.text);
            count(entry, true);
        }
        for (const auto& entry : translation.set_aside) count(entry, false);
        cxxime::KeyEvent page_down;
        page_down.keycode = VK_NEXT;
        engine.process_key(page_down);
        bool opening = true;
        for (const auto& entry : engine.context().translation().entries) {
            if (entry.raw_input) continue;  // the keys as typed open the second page (1.9.6)
            result.next.push_back(entry.candidate.text);
            if (opening && is_sentence(entry)) ++result.next_sentences;
            else opening = false;
        }
        engine.finalize();
        return result;
    }
};

// The sentence without the characters of its last `dropped` syllables.
std::string without_last(const std::string& sentence, std::size_t dropped) {
    std::string text = sentence;
    for (std::size_t i = 0; i < dropped && !text.empty(); ++i) {
        std::size_t end = text.size() - 1;
        while (end > 0 && (static_cast<unsigned char>(text[end]) & 0xC0) == 0x80) --end;
        text.resize(end);
    }
    return text;
}

bool has(const FirstPage& page, const char* text) {
    return std::find(page.texts.begin(), page.texts.end(), text) != page.texts.end();
}

void test_full_syllable_count(const std::string& data) {
    const auto resources = cxxime::PinyinResourceSet::create("full_pinyin", cxxime::PinyinSchemeKind::kFullPinyin,
                                                             data + "/pinyin.spellings.bin");
    CHECK(resources != nullptr);
    if (!resources) return;
    const cxxime::PinyinQueryPolicy policy;
    namespace internal = cxxime::pinyin_internal;
    CHECK(internal::full_syllable_count(*resources, "womenquchifan", policy) == 5u);
    CHECK(internal::full_syllable_count(*resources, "xian", policy) == 1u);
    CHECK(internal::full_syllable_count(*resources, "nianzhao", policy) == 2u);
    CHECK(internal::full_syllable_count(*resources, "womenquchifanb", policy) == 0u);
}

void test_unfinished_last_syllable_sentences(Composer& composer) {
    const std::string input = "womenquchifanb";
    // The default gap (1.5): one sentence, then the sentence of the syllables typed in full.
    const FirstPage plain = composer.page(input, 1.5, true, 5);
    CHECK(plain.texts.size() >= 2);
    if (plain.texts.size() < 2) return;
    CHECK(plain.texts.front() == "我们去吃饭吧");
    CHECK(plain.leading == 1u);
    CHECK(plain.first_part == "我们去吃饭" && plain.texts[1] == "我们去吃饭");
    CHECK(plain.first_part_bytes == std::string("womenquchifan").size());
    CHECK(plain.sentences >= 3u);  // the others are not dropped
    CHECK(plain.first_part == without_last(plain.texts.front(), 1));
    CHECK(plain.next_sentences >= 1u);  // the sentences moved back open the second page
    // The finished part comes from the first sentence, also when two syllables are begun.
    for (const char* code : {"hangbandeyuny", "chulaibuyaoh", "woxiangzhidaozhegewent"}) {
        const FirstPage unfinished = composer.page(code, 1.5, true, 5);
        CHECK(!unfinished.texts.empty() && unfinished.first_part == without_last(unfinished.texts.front(), 1));
    }
    const FirstPage two = composer.page("zhegewentiwomenmingtianzaitl", 1.5, true, 5);
    CHECK(!two.texts.empty() && two.first_part == without_last(two.texts.front(), 2));
    CHECK(two.first_part_bytes == std::string("zhegewentiwomenmingtianzai").size());
    // Gap 0: never a second sentence; a large gap: two, then the finished part's sentence.
    CHECK(composer.page(input, 0.0, true, 5).leading == 1u);
    const FirstPage wide = composer.page(input, 20.0, true, 5);
    CHECK(wide.leading == 2u && wide.first_part == "我们去吃饭");
    CHECK(wide.texts.size() > 2 && wide.texts[2] == "我们去吃饭");
    // The finished part's sentence off.
    const FirstPage off = composer.page(input, 1.5, false, 5);
    CHECK(off.leading == 1u && off.first_part != "我们去吃饭");

    // The last syllable typed in full, a long input: one sentence (gap 0), no finished part's sentence.
    const FirstPage full = composer.page("womenquchifan", 0.0, true, 5);
    CHECK(!full.texts.empty() && full.texts.front() == "我们去吃饭");
    CHECK(full.leading == 1u && full.first_part != "我们去吃饭");
    CHECK(full.next_sentences >= 1u);
    // long_input_syllables 0: #80's rules (three per reading, shown_sentences in all).
    const FirstPage full80 = composer.page("womenquchifan", 0.0, true, 5, 0);
    CHECK(!full80.texts.empty() && full80.texts.front() == "我们去吃饭" && full80.leading >= 2u);
    CHECK(composer.page("womenquchifan", 0.0, true, 1, 0).leading == 1u);
    // A reading's fourth sentence on goes back and does not count towards shown_sentences: 去, 取 and 区 are of one
    // reading, the two after them of others.
    CHECK(full80.leading == 5u && has(full80, "我们取吃饭") && has(full80, "我们区吃饭"));
    const FirstPage repeated = composer.page("wohaiburunine", 0.0, true, 5, 0);
    CHECK(repeated.leading == 5u && repeated.texts.front() == "我还不如你呢");
}

void test_long_complete_input_sentences(Composer& composer) {
    const FirstPage plain = composer.page("womenquchifan", 1.5, true, 5);
    CHECK(!plain.texts.empty() && plain.texts.front() == "我们去吃饭");
    CHECK(plain.page_sentences == 1u);
    CHECK(has(plain, "我们去") && has(plain, "我们") && has(plain, "我"));
    CHECK(plain.texts.size() == 7u && plain.next_sentences >= 3u);
    const FirstPage wide = composer.page("womenquchifan", 20.0, true, 5);
    CHECK(wide.page_sentences == 2u && has(wide, "我们去"));
    CHECK(composer.page("womenquchifan", 1.5, true, 5, 0).page_sentences == 5u);
    const FirstPage six = composer.page("nijintiankaixinma", 1.5, true, 5);
    CHECK(!six.texts.empty() && six.texts.front() == "你今天开心吗" && six.page_sentences == 1u && six.next_sentences >= 3u);
    // Shorter inputs keep their sentences and words.
    CHECK(has(composer.page("nianzhao", 1.5, true, 5), "你按照"));
    CHECK(composer.page("xianhenre", 1.5, true, 5).page_sentences >= 2u);
    const FirstPage xianzai = composer.page("xianzai", 1.5, true, 5);
    CHECK(!xianzai.texts.empty() && xianzai.texts.front() == "现在" && has(xianzai, "先在"));
    // Shuangpin (xiaohe womfquiifj): the same rule.
    const FirstPage shuangpin = composer.page("womfquiifj", 1.5, true, 5, 4, "xiaohe_shuangpin");
    CHECK(!shuangpin.texts.empty() && shuangpin.texts.front() == "我们去吃饭");
    CHECK(has(shuangpin, "我们去") && has(shuangpin, "我们") && shuangpin.next_sentences >= 3u);
    CHECK(composer.page("womfquiifj", 1.5, true, 5, 0, "xiaohe_shuangpin").next_sentences == 0u);
}

struct Case {
    const char* name;
    std::function<void()> run;
};

}  // namespace

int main() {
    g_temp = test_support::make_temp_dir("zhiyi-engine-features-test");
    const char* bundle = std::getenv("ZHIYI_TEST_DATA_DIR");
    const std::string data = bundle && *bundle ? bundle : "";
    const std::string source_data = ZHIYI_SOURCE_DATA;

    std::vector<Case> cases = {
        {"aux table: char=code", test_char_equals_code},
        {"aux table: tab, split column, comments", test_tab_with_split_column_and_comments},
        {"aux table: own chars.tsv, weights", test_own_chars_tsv_and_numbers_are_not_hints},
        {"aux table: space, code first", test_space_separated_and_code_first},
        {"aux table: Rime header", test_rime_dict_header_skipped},
        {"aux table: CSV column", test_csv_asks_for_a_column_then_reads_it},
        {"aux table: encodings", test_encodings_and_bom},
        {"aux table: prefix codes, 16 at most", test_prefix_codes_dropped_and_sixteen_at_most},
        {"aux table: lower case, hash ids", test_codes_lowercased_and_chinese_names_get_a_hash_id},
        {"aux table: refusals", test_refuses_phrase_tables_and_files_without_codes},
        {"chars.tsv: = and space lines", test_chars_tsv_takes_equals_and_space_lines},
        {"phrases: day offsets (#92)", test_date_offset_moves_all_variables},
        {"phrases: Rime export skips offsets", test_rime_export_skips_offset_phrases},
        {"config: sentence limits (#89)",
         [&] { test_sentence_limits_default_round_trip_and_stay_in_range(source_data); }},
        {"config: direct aux codes (#93)", [&] { test_aux_direct_settings(source_data); }},
        {"aux direct: off keeps every page", test_aux_direct_off_keeps_every_page},
        {"aux direct: no table, no direct reading", test_aux_direct_no_table_no_direct_reading},
        {"aux direct: odd key count", test_aux_direct_odd_key_count},
        {"aux direct: slots", test_aux_direct_slots},
        {"aux direct: the gather key", test_aux_direct_gather_key},
        {"aux direct: ';' is no aux letter", test_aux_direct_semicolon_is_never_an_aux_letter},
        {"aux direct: lead key '/', gather '`'", test_aux_direct_lead_key_slash_gathers_with_backtick},
        {"config: the aux word first (#116)", [&] { test_aux_first_settings(source_data); }},
        {"aux first: the best one moves up", test_aux_first_moves_the_best_one_up},
        {"aux first: other input as before", test_aux_first_leaves_other_input_alone},
        {"aux first: a text stands once", test_aux_first_shows_a_text_once},
        {"aux first: pages and refreshes", test_aux_first_pages_and_refreshes},
        {"aux first: the user's own order", test_aux_first_after_the_users_order},
        {"config: voice, select keys", [&] { test_voice_and_select_settings(source_data); }},
    };
    std::unique_ptr<Composer> composer;
    if (!data.empty()) {
        composer = std::make_unique<Composer>(data);
        CHECK(composer->ready);
        cases.push_back({"#89: syllables typed in full", [&] { test_full_syllable_count(data); }});
        cases.push_back({"#89: last syllable begun", [&] { test_unfinished_last_syllable_sentences(*composer); }});
        cases.push_back({"#89: long input typed in full", [&] { test_long_complete_input_sentences(*composer); }});
    } else {
        std::printf("ZHIYI_TEST_DATA_DIR is not set: the #89 cases over the dictionaries are skipped\n");
    }
    for (const Case& c : cases) {
        const int before = test_support::failures().load();
        c.run();
        std::printf("%-44s %s\n", c.name, test_support::failures().load() == before ? "ok" : "FAILED");
    }
    composer.reset();
    if (test_support::failures().load() != 0) {
        std::printf("%d check(s) failed; files kept in %s\n", test_support::failures().load(), g_temp.c_str());
        return 1;
    }
    test_support::remove_tree(g_temp);
    return data.empty() ? 77 : 0;
}
