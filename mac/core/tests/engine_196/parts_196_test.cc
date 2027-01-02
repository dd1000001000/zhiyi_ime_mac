// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The parts of Windows 1.9.6 that need no engine, and what they stand on here:
//
//   - one character's upper and lower case, whatever the user's language (zhiyi/unicode.h);
//   - phrase templates and relative dates, and templates in phrases.ini;
//   - the alternatives of a word: the two file formats and the limits; a mixed list told apart;
//   - the settings: Wubi sentences, the prices of the direct aux letters;
//   - DictionaryMonitor: a reload put off, and a change between prepare and start_prepared;
//   - the Traditional data, which every macOS package holds: nothing is missing and nothing is looked for elsewhere.

#include <clocale>
#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <ctime>
#include <filesystem>
#include <fstream>
#include <functional>
#include <string>
#include <thread>
#include <vector>

#include <zhiyi/unicode.h>

#include <cxxime/config.h>
#include <cxxime/custom_phrases.h>
#include <cxxime/data_path.h>
#include <cxxime/dictionary_manifest.h>
#include <cxxime/dictionary_monitor.h>
#include <cxxime/mixed_word_list.h>
#include <cxxime/phrase_template.h>
#include <cxxime/word_followers.h>

#include "test_support.h"

namespace {

using cxxime::Config;
using cxxime::PhraseTemplateError;
using cxxime::WordFollowerTable;

std::string g_temp;

#define CHECK_TEXT(actual, expected)                                                                    \
    do {                                                                                                \
        const std::string actual_text = (actual);                                                       \
        if (actual_text != (expected)) std::printf("  got [%s]\n", actual_text.c_str());                \
        CHECK(actual_text == (expected));                                                               \
    } while (0)

std::tm civil(int year, int month, int day, int hour = 9, int minute = 5, int second = 7) {
    std::tm time = {};
    time.tm_year = year - 1900;
    time.tm_mon = month - 1;
    time.tm_mday = day;
    time.tm_hour = hour;
    time.tm_min = minute;
    time.tm_sec = second;
    time.tm_isdst = -1;
    std::mktime(&time);  // fills in the day of the week
    return time;
}

const std::tm kThursday = civil(2026, 12, 31);  // the last day of a year and of a quarter

// ---- letters ----

void test_letter_case() {
    using zhiyi::platform::lower_character;
    using zhiyi::platform::upper_character;
    CHECK(upper_character(U'a') == U'A' && upper_character(U'Z') == U'Z' && upper_character(U'i') == U'I');
    CHECK(lower_character(U'I') == U'i' && lower_character(U'z') == U'z');
    CHECK(upper_character(U'\u00E9') == U'\u00C9' && lower_character(U'\u00C9') == U'\u00E9');  // é
    CHECK(upper_character(U'\u0436') == U'\u0416' && upper_character(U'\u03BB') == U'\u039B');  // ж λ
    // One for one, and not a language's own rule: ß, and the i of Turkish with and without its dot.
    CHECK(upper_character(U'\u00DF') == U'\u00DF');
    CHECK(upper_character(U'\u0131') == U'\u0131' && lower_character(U'\u0130') == U'\u0130');
    CHECK(upper_character(U'\u4E2D') == U'\u4E2D' && upper_character(U'\U0001F604') == U'\U0001F604');
    // Nor the one the process has chosen.
    if (std::setlocale(LC_ALL, "tr_TR.UTF-8")) {
        CHECK(upper_character(U'i') == U'I' && lower_character(U'I') == U'i');
        CHECK(upper_character(U'\u00E9') == U'\u00C9');
        std::setlocale(LC_ALL, "C");
    }
}

// ---- templates ----

std::string value(const std::string& expression, const std::tm& now = kThursday) {
    PhraseTemplateError error;
    const auto program = cxxime::compile_phrase_template("", {"${" + expression + "}"}, &error);
    if (!program) return "compile:" + error.key;
    const std::vector<std::string> results = cxxime::evaluate_phrase_template(program, now, &error);
    return results.empty() ? "none" : results.front();
}

std::string refused(const std::string& definitions, const std::string& output, PhraseTemplateError* where = nullptr) {
    PhraseTemplateError error;
    const auto program = cxxime::compile_phrase_template(definitions, {output}, &error);
    CHECK(program == nullptr);
    if (where) *where = error;
    return error.key;
}

void test_templates() {
    CHECK_TEXT(value("format(today(), \"YYYY-MM-DD dddd\")"), "2026-12-31 星期四");
    CHECK_TEXT(value("format(now(), \"YY/M/D ddd HH:mm:ss\")"), "26/12/31 周四 09:05:07");
    CHECK_TEXT(value("format(today(), \"[DD]D\")"), "DD31");
    CHECK_TEXT(value("format(addDays(today(), 1), \"YYYY年M月D日\")"), "2027年1月1日");
    CHECK_TEXT(value("format(addDays(now(), -31), \"MM-DD HH:mm\")"), "11-30 09:05");
    CHECK_TEXT(value("format(weekday(0, 1), \"M.D\")"), "12.28");  // the week begins on Monday
    CHECK_TEXT(value("format(weekday(1, 7), \"M.D\")"), "1.10");
    CHECK_TEXT(value("format(monthEnd(addDays(today(), 60)), \"M.D\")"), "3.31");
    CHECK_TEXT(value("daysBetween(today(), weekday(2, 4))"), "14");
    CHECK_TEXT(value("dayOfWeek(today())"), "4");
    CHECK_TEXT(value("quarter(today())"), "4");
    CHECK_TEXT(value("hour(now())"), "9");
    CHECK_TEXT(value("if(hour(now()) < 12, \"上午\", \"下午\")"), "上午");
    CHECK_TEXT(value("if(hour(now()) < 12, \"上午\", \"下午\")", civil(2026, 12, 31, 15)), "下午");
    CHECK_TEXT(value("1 + 2 * 3 - 8 / 4"), "5");
    CHECK_TEXT(value("1.2 % 0.5"), "0.2");
    CHECK_TEXT(value("if(0.1 + 0.2 == 0.3 && !(1 > 2), \"对\", \"错\")"), "对");
    CHECK_TEXT(value("padLeft(7, 3, \"0\")"), "007");
    CHECK_TEXT(value("padLeft(\"中文\", 4, \"·\")"), "··中文");
    CHECK_TEXT(value("replace(\"一二一\", \"一\", \"1\")"), "1二1");
    CHECK_TEXT(value("upper(\"naïve i ß 好🙂\")"), "NAÏVE I ß 好🙂");
    CHECK_TEXT(value("lower(\"ÀÉ ИЯ I\")"), "àé ия i");

    // Definitions for all, each output's own, and text left as it is.
    PhraseTemplateError error;
    const auto program = cxxime::compile_phrase_template(
        "${let start = weekday(1, 1)}",
        {"下周从${format(start, \"M月D日\")}起", "${let end = addDays(start, 4)}\n至${format(end, \"M/D\")}，$$5"}, &error);
    CHECK(program != nullptr);
    if (program) {
        const auto results = cxxime::evaluate_phrase_template(program, kThursday);
        CHECK(results.size() == 2);
        if (results.size() == 2) {
            CHECK_TEXT(results[0], "下周从1月4日起");
            CHECK(results[1].find("至1/8，$5") != std::string::npos);
        }
    }
}

void test_templates_refused() {
    PhraseTemplateError error;
    CHECK(!refused("", "${unknown}").empty());
    CHECK(!refused("", "${1 + \"a\"}").empty());      // two types
    CHECK(!refused("", "${today()}").empty());        // a date needs format()
    CHECK(!refused("", "${format(today(), \"HH\")}").empty());  // a date has no hour
    CHECK(!refused("", "${format(today(), \"QQ\")}").empty());
    CHECK(!refused("", "${1").empty());
    CHECK(!refused("${let a = 1}\n${let a = 2}", "${a}").empty());
    CHECK(!refused("${let a = b}\n${let b = 2}", "${a}").empty());
    CHECK(!refused("", std::string("\xFF", 1)).empty());
    CHECK(cxxime::compile_phrase_template("", {}, &error) == nullptr);
    CHECK(cxxime::compile_phrase_template("", std::vector<std::string>(cxxime::kMaxPhraseTemplateOutputs + 1, "a"), &error) == nullptr);
    CHECK(!refused("", std::string(cxxime::kMaxPhraseTemplateSourceBytes + 1, 'a')).empty());
    // Where: the output, and the column in characters.
    refused("", "好🙂${nothing}", &error);
    CHECK(error.output == 1 && error.line == 1 && error.column >= 3 && error.column <= 5);
    refused("${nothing}", "好", &error);
    CHECK(error.output == 0);
    // An output that fails leaves the others.
    const auto program = cxxime::compile_phrase_template("", {"${1 / 0}", "好"}, &error);
    CHECK(program != nullptr);
    if (program) {
        const auto results = cxxime::evaluate_phrase_template(program, kThursday, &error);
        CHECK(results.size() == 2 && results[0].empty() && results[1] == "好");
        CHECK(error.output == 1 && !error.key.empty());
    }
}

void test_relative_dates() {
    const auto on = [](const char* keys, const std::tm& now = kThursday) { return cxxime::relative_date_phrase(keys, now); };
    CHECK_TEXT(on("jintian"), "2026年12月31日 星期四");
    CHECK_TEXT(on("zuotian"), "2026年12月30日 星期三");
    CHECK_TEXT(on("qiantian"), "2026年12月29日 星期二");
    CHECK_TEXT(on("mingtian"), "2027年1月1日 星期五");
    CHECK_TEXT(on("houtian"), "2027年1月2日 星期六");
    CHECK_TEXT(on("xiazhouer"), "2027年1月5日 星期二");
    CHECK_TEXT(on("shanggexingqiliu"), "2026年12月26日 星期六");
    CHECK_TEXT(on("benzhouri"), "2027年1月3日 星期日");
    CHECK_TEXT(on("zhexingqitian"), "2027年1月3日 星期日");
    CHECK_TEXT(on("xia'zhou'er"), "2027年1月5日 星期二");
    // On a Sunday next Monday is tomorrow.
    CHECK_TEXT(on("xiazhouyi", civil(2027, 1, 3)), "2027年1月4日 星期一");
    CHECK_TEXT(on("shangzhouyi", civil(2027, 1, 3)), "2026年12月21日 星期一");
    // A leap day.
    CHECK_TEXT(on("mingtian", civil(2028, 2, 28)), "2028年2月29日 星期二");
    for (const char* keys : {"", "jint", "jinti'an", "xiazhou", "zhouer", "xingqier", "xiazhouqi", "xia''zhouer", "'jintian",
                             "jintian'", "xze"}) {
        CHECK_TEXT(on(keys), "");
    }
}

void test_templates_in_the_phrase_file() {
    cxxime::CustomPhrase plain;
    plain.code = "dz";
    plain.text = "${1 + 1} 是原文";
    cxxime::CustomPhrase made;
    made.code = "hy";
    made.position = 3;
    made.text = "${let d = weekday(1, 3)}";
    made.outputs = {"会议：${format(d, \"M月D日\")}\n请准时", "${format(d, \"YYYY-MM-DD\")}"};
    const std::string file = cxxime::serialize_custom_phrases({plain, made});
    CHECK(file.find("; zhiyi-template-v1=") != std::string::npos);
    const std::vector<cxxime::CustomPhrase> read = cxxime::parse_custom_phrases(file);
    CHECK(read.size() == 2);
    if (read.size() == 2) {
        CHECK(!read[0].is_template() && read[0].text == plain.text);  // never read as code
        CHECK(read[1].is_template() && read[1].code == "hy" && read[1].position == 3);
        CHECK(read[1].text == made.text && read[1].outputs == made.outputs);
    }
    // Twice the same is one.
    std::vector<cxxime::CustomPhrase> merged = read;
    CHECK(cxxime::merge_custom_phrases(merged, read) == 0 && merged.size() == 2);
    // Another program's file has comments there.
    const std::size_t line = file.find("; zhiyi-template-v1=");
    if (line != std::string::npos) CHECK(cxxime::parse_custom_phrases(file.substr(line)).empty());
    std::size_t skipped = 0;
    CHECK(cxxime::serialize_rime_custom_phrases({made}, &skipped).find("会议") == std::string::npos && skipped == 1);
}

// ---- alternatives ----

using Values = std::vector<std::string>;

Values of(const WordFollowerTable& table, const char* word) {
    const auto* found = table.lookup(word);
    return found ? *found : Values();
}

void test_follower_files() {
    WordFollowerTable table;
    cxxime::WordFollowerReport report;
    CHECK(cxxime::parse_word_followers("\xEF\xBB\xBF# 注释\r\n公司\t公司 甲公司 乙公司\r\n开会🙂\n公司\t乙公司 丙公司\n坏行\n", &table, &report));
    CHECK((of(table, "公司") == Values{"甲公司", "乙公司", "丙公司"}));
    CHECK(of(table, "开会") == Values{"开会🙂"});
    CHECK(table.size() == 4 && table.word_count() == 2 && table.contains("公司", "丙公司") && !table.contains("公司", "公司"));
    CHECK(report.duplicates == 1 && report.first_duplicate_line == 4);
    CHECK(report.bad_rows == 1 && report.first_bad_line == 5);

    // Refused as a whole, and what there was stays.
    CHECK(!cxxime::parse_word_followers("公司\t\xFF\xFE", &table));
    CHECK(!cxxime::parse_word_followers("# 只有注释\n", &table));
    CHECK(table.size() == 4);

    // Places, and values with spaces, are of the own format only.
    CHECK(table.set_position("公司", 4) && table.position("公司") == 4 && table.position("开会") == 0);
    CHECK(!table.set_position("公司", 11) && !table.set_position("公司", -1));
    CHECK(table.set_values("地址", {"北京 朝阳", "上海 徐汇"}));
    const std::string saved = cxxime::serialize_word_followers(table);
    WordFollowerTable again;
    CHECK(cxxime::parse_saved_word_followers(saved, &again));
    CHECK(again.groups() == table.groups() && again.position("公司") == 4);
    WordFollowerTable imported;
    cxxime::parse_word_followers(saved, &imported);
    CHECK(imported.position("公司") == 0 && of(imported, "地址").empty());
    CHECK(!cxxime::parse_saved_word_followers(saved + "#@zhiyi-group-v1\t12\t坏\t坏的\n", &again));
    CHECK(again.size() == table.size());

    const std::string path = g_temp + "/followers.txt";
    CHECK(cxxime::save_word_followers(path, table));
    WordFollowerTable loaded;
    CHECK(cxxime::load_word_followers(path, &loaded) && loaded.groups() == table.groups());
    std::ofstream(path, std::ios::binary | std::ios::trunc) << "\xFF\xFE";
    bool read_error = false;
    CHECK(!cxxime::load_word_followers(path, &loaded, &read_error) && loaded.size() == table.size());
    std::filesystem::remove(path);
    CHECK(cxxime::load_word_followers(path, &loaded) && loaded.size() == 0);  // no file: cleared
    // The merged file of the preview versions lies in the user's folder, by this system's names.
    CHECK(cxxime::word_followers_path().find('\\') == std::string::npos);
}

void test_follower_limits() {
    std::string text = "词\t";
    for (std::size_t i = 0; i < cxxime::kMaxWordFollowers + 5; ++i) text += "v" + std::to_string(i) + " ";
    text += "\n长\t" + std::string(256, 'a') + " " + std::string(255, 'b') + "\n";
    WordFollowerTable table;
    cxxime::WordFollowerReport report;
    CHECK(cxxime::parse_word_followers(text, &table, &report));
    CHECK(table.size() == cxxime::kMaxWordFollowers && report.over_limit >= 5 && report.first_over_limit_line == 1);
    WordFollowerTable one_more;
    CHECK(one_more.set_values("别的", {"多一项"}));
    CHECK(!table.merge(one_more) && table.size() == cxxime::kMaxWordFollowers);  // nothing changed
    WordFollowerTable lengths;
    CHECK(cxxime::parse_word_followers("长\t" + std::string(256, 'a') + " " + std::string(255, 'b') + "\n", &lengths, &report));
    CHECK(lengths.size() == 1 && report.too_long == 1 && report.first_long_line == 1);
}

void test_mixed_lists() {
    std::vector<cxxime::MixedWordRow> rows;
    CHECK(cxxime::split_mixed_word_list("\xEF\xBB\xBF春江水暖 chun jiang shui nuan\n公司\t甲公司 乙公司\r\n开会🙂\n散会\t散会\n", &rows));
    CHECK(rows.size() == 4);
    if (rows.size() == 4) {
        CHECK(rows[0].kind == "word" && rows[0].line == 1 && rows[0].text == "春江水暖 chun jiang shui nuan");
        CHECK(rows[1].kind == "follower" && rows[1].text == "公司\t甲公司 乙公司");
        CHECK(rows[2].kind == "emoji" && rows[3].kind == "self" && rows[3].line == 4);
    }
    // An ordinary list goes the ordinary way.
    CHECK(!cxxime::split_mixed_word_list("春江水暖 chun jiang shui nuan\n春暖花开 chun nuan hua kai\n", &rows) && rows.empty());
    CHECK(!cxxime::split_mixed_word_list("\xFF\xFE", &rows));
}

// ---- settings ----

void test_settings() {
    Config config;
    CHECK(config.load(ZHIYI_DEFAULT_JSON));
    CHECK(config.lattice.aux_letter == 3.0 && config.lattice.aux_letter_first == 1.0);
    CHECK(!config.wubi_sentence_input() && !cxxime::TableOptions().sentence_input);
    CHECK(config.load_user_json("{\"lattice\":{\"aux_letter\":2.5,\"aux_letter_first\":-4}}"));
    CHECK(config.lattice.aux_letter == 2.5 && config.lattice.aux_letter_first == 0.0);
    CHECK(config.load_user_json("{\"lattice\":{\"aux_letter\":1000}}"));
    CHECK(config.lattice.aux_letter == 100.0);

    // Sentences are Simplified Wubi 86's alone, and what they pause keeps its value.
    Config typed;
    CHECK(typed.load(ZHIYI_DEFAULT_JSON));
    CHECK(typed.load_user_json("{\"methods\":{\"zh_hans\":{\"wubi\":{\"sentence_input\":true,\"auto_commit_unique\":true}},"
                               "\"zh_hant\":{\"wubi\":{\"sentence_input\":true},\"cangjie\":{\"sentence_input\":true}}}}"));
    using cxxime::Language;
    const Config wubi = cxxime::method_config(typed, Language::kHans, "wubi");
    CHECK(wubi.wubi_sentence_input() && wubi.table.auto_commit_unique);
    CHECK(!cxxime::method_config(typed, Language::kHant, "wubi").wubi_sentence_input());
    CHECK(!cxxime::method_config(typed, Language::kHant, "cangjie").wubi_sentence_input());
    typed.input_methods.in_user_file = true;
    Config again;
    CHECK(again.load(ZHIYI_DEFAULT_JSON) && again.load_user_json(typed.to_user_json()));
    CHECK(cxxime::method_config(again, Language::kHans, "wubi").wubi_sentence_input());
    CHECK(typed.to_user_json().find("\"1.7\"") != std::string::npos);
}

// ---- the dictionary monitor ----

bool eventually(const std::function<bool()>& done) {
    for (int i = 0; i < 500 && !done(); ++i) std::this_thread::sleep_for(std::chrono::milliseconds(10));
    return done();
}

void write(const std::string& path, const std::string& text) {
    std::ofstream(path + ".new", std::ios::binary | std::ios::trunc) << text;
    std::filesystem::rename(path + ".new", path);
}

void test_monitor() {
    using Result = cxxime::DictionaryMonitor::ReloadResult;
    cxxime::DictionaryMonitorOptions options;
    options.debounce_ms = 10;
    options.poll_ms = options.retry_ms = 20;
    options.max_retries = 2;
    const std::string path = g_temp + "/manifest.json", marker = g_temp + "/pack/installed";
    write(path, "1");
    {
        // Put off, as by an open composition: asked again until it takes, however often that is.
        std::atomic<int> asked{0};
        cxxime::DictionaryMonitor monitor;
        CHECK(monitor.start({path}, cxxime::DictionaryMonitor::ReloadCallback([&] {
            return ++asked < 8 ? Result::kDeferred : Result::kApplied;
        }), options));
        std::this_thread::sleep_for(std::chrono::milliseconds(100));
        CHECK(asked == 0);
        write(path, "22");
        CHECK(eventually([&] { return asked >= 8; }));
        std::this_thread::sleep_for(std::chrono::milliseconds(200));
        CHECK(asked == 8);
        monitor.stop();
        CHECK(!monitor.running());
    }
    {
        // A failure is tried again a few times and no more; the next change is a new one.
        std::atomic<int> asked{0};
        cxxime::DictionaryMonitor monitor;
        CHECK(monitor.start({path}, cxxime::DictionaryMonitor::ReloadCallback([&] { ++asked; return Result::kFailed; }), options));
        write(path, "333");
        CHECK(eventually([&] { return asked >= 2; }));
        std::this_thread::sleep_for(std::chrono::milliseconds(300));
        const int tried = asked;
        CHECK(tried <= 4);
        write(path, "4444");
        CHECK(eventually([&] { return asked > tried; }));
    }
    {
        // Changed after the first look and before there is anybody to tell: told at the start. A folder made later counts.
        std::atomic<int> asked{0};
        cxxime::DictionaryMonitor monitor;
        monitor.prepare({path, marker});
        write(path, "55555");
        CHECK(monitor.start_prepared([&] { ++asked; return Result::kApplied; }, options));
        CHECK(eventually([&] { return asked == 1; }));
        std::filesystem::create_directory(g_temp + "/pack");
        write(marker, "x");
        CHECK(eventually([&] { return asked >= 2; }));
    }
}

// ---- the Traditional data ----

void test_traditional_data_is_all_here() {
    const std::string manifest = g_temp + "/none/dictionary_manifest.json";
    CHECK(cxxime::check_hant_pack(manifest).empty());
    CHECK(cxxime::DictionaryManifest().hant_pack == cxxime::HantPackStatus::kBundled);
    CHECK(cxxime::hant_resource_path("models/ngram/zh-yue.ngram", "/bundled/zh-yue.ngram") == "/bundled/zh-yue.ngram");
}

}  // namespace

int main() {
    g_temp = test_support::make_temp_dir("zhiyi-parts-196");
    setenv("ZHIYI_HOME", g_temp.c_str(), 1);
    cxxime::set_user_data_dir(g_temp);
    test_letter_case();
    test_templates();
    test_templates_refused();
    test_relative_dates();
    test_templates_in_the_phrase_file();
    test_follower_files();
    test_follower_limits();
    test_mixed_lists();
    test_settings();
    test_monitor();
    test_traditional_data_is_all_here();
    test_support::remove_tree(g_temp);
    const int failures = test_support::failures().load();
    if (failures) std::printf("%d checks failed\n", failures);
    else std::printf("all checks passed\n");
    return failures ? 1 : 0;
}
