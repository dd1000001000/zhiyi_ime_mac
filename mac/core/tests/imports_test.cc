// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What a user brings from elsewhere and what a second start does with the settings (Windows 1.9.3):
//
//   - a Rime dictionary's import_tables: the files beside it and in folders below, one missing, one that
//     comes round again, one outside the folder;
//   - a word list in GB18030, Big5 and UTF-16 through the word list service, then typed;
//   - a table with more than 31 code keys: read, compiled (index version 3) and typed; more than 63 refused;
//   - fuzzy pinyin stays off for a new user whose settings were saved once, at the second start.

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <functional>
#include <memory>
#include <string>
#include <sys/stat.h>
#include <utility>
#include <vector>

#include <json.hpp>

#include <zhiyi/unicode.h>

#include <cxxime/config.h>
#include <cxxime/dict.h>
#include <cxxime/table_files.h>
#include <cxxime/table_source.h>
#include <cxxime/word_list.h>
#include <cxxime/word_list_control.h>

#include "config_store.h"
#include "word_list_service.h"
#include "world_support.h"

namespace {

using namespace world_support;
using cxxime::WordSkipReason;
using nlohmann::json;

std::string folder(const std::string& name) {
    const std::string path = root() + "/" + name;
    CHECK(::mkdir(path.c_str(), 0700) == 0);
    return path;
}

void put(const std::string& path, const std::string& bytes) {
    std::ofstream file(path, std::ios::binary);
    file << bytes;
    CHECK(file.good());
}

std::vector<std::string> words_of(const cxxime::WordListSource& source) {
    std::vector<std::string> words;
    for (const auto& word : source.words) words.push_back(word.text);
    std::sort(words.begin(), words.end());
    return words;
}

void test_rime_import_tables() {
    const std::string dir = folder("rime");
    CHECK(::mkdir((dir + "/dicts").c_str(), 0700) == 0);
    const std::string body = "---\nname: %\nversion: \"1\"\nsort: by_weight\n";
    const auto head = [&](const std::string& name) { return std::string(body).replace(body.find('%'), 1, name); };
    put(dir + "/main.dict.yaml", head("main") +
                                     "import_tables:\n  - dicts/base\n  - side  # a note\n  - not_here\n  - ../outside\n"
                                     "...\n\n知意输入\tzhi yi shu ru\t9\n");
    put(dir + "/dicts/base.dict.yaml", head("base") + "...\n\n青石巷口\tqing shi xiang kou\t5\n");
    put(dir + "/side.dict.yaml", head("side") + "import_tables: [main]\n...\n\n云边小镇\tyun bian xiao zhen\t5\n");
    put(root() + "/outside.dict.yaml", head("outside") + "...\n\n不该读到\tbu gai du dao\t5\n");

    cxxime::WordListSource source;
    CHECK(cxxime::read_word_list(zhiyi::platform::utf8_to_wide(dir + "/main.dict.yaml"), &source) ==
          cxxime::WordListReadError::kNone);
    CHECK(source.format == cxxime::WordListFormat::kRime);
    std::vector<std::string> expected = {"知意输入", "青石巷口", "云边小镇"};
    std::sort(expected.begin(), expected.end());
    CHECK(words_of(source) == expected);
    CHECK(source.table_files.size() == 2);
    for (const std::string& file : source.table_files) CHECK(file_exists(file));
    CHECK(std::find(source.missing_tables.begin(), source.missing_tables.end(), "not_here") !=
          source.missing_tables.end());
    // Bytes alone have no folder: every table is missing, the file's own words are read.
    cxxime::WordListSource alone;
    CHECK(cxxime::parse_word_list(read_file(dir + "/main.dict.yaml"), "main.dict.yaml", &alone) ==
          cxxime::WordListReadError::kNone);
    CHECK(words_of(alone) == std::vector<std::string>{"知意输入"});
    CHECK(alone.missing_tables.size() == 4 && alone.table_files.empty());
}

cxxime::WordListControlResult import_list(World& world, const std::string& path) {
    WordListService service(&world.mgr());
    cxxime::WordListControlRequest request;
    request.operation = cxxime::WordListOperation::kImport;
    request.path = path;
    std::string payload, response;
    cxxime::WordListControlResult result;
    CHECK(cxxime::encode_word_list_request(request, &payload));
    CHECK(service.handle_request(payload, &response));
    CHECK(cxxime::decode_word_list_result(response, &result));
    return result;
}

// The same made-up word in each encoding: imported, then the first candidate for its pinyin.
void test_word_lists_in_other_encodings() {
    const std::string dir = folder("lists");
    // 岭南雨巷 (four characters no dictionary word has), "word<tab>pinyin".
    const std::string pinyin = "\tling nan yu xiang\n";
    const std::string gb = std::string("\xC1\xEB\xC4\xCF\xD3\xEA\xCF\xEF") + pinyin;
    // 臨海書屋 in Big5.
    const std::string big5 = std::string("\xC1\x7B\xAE\xFC\xAE\xD1\xAB\xCE") + "\tlin hai shu wu\n" +
                             std::string("\xAA\xA9\xA5\xBB\xB8\xB9\xBD\x58") + "\tban ben hao ma\n";
    std::string utf16;
    for (const char16_t unit : zhiyi::platform::utf8_to_utf16("岭南雨巷" + pinyin)) {
        utf16 += static_cast<char>(unit & 0xFF);
        utf16 += static_cast<char>(unit >> 8);
    }
    struct Case {
        const char* file;
        std::string bytes;
        const char* keys;
        const char* word;
    };
    for (const Case& c : std::vector<Case>{{"gb.txt", gb, "lingnanyuxiang", "岭南雨巷"},
                                           {"utf16.txt", "\xFF\xFE" + utf16, "lingnanyuxiang", "岭南雨巷"},
                                           {"big5.txt", big5, "linhaishuwu", "臨海書屋"}}) {
        put(dir + "/" + c.file, c.bytes);
        World world;
        {
            Typist before(world.mgr());
            before.text(c.keys);
            CHECK(before.first_candidate() != c.word);
            before.end();
        }
        const cxxime::WordListControlResult answer = import_list(world, dir + "/" + c.file);
        if (!answer.succeeded) std::printf("  %s: error %u\n", c.file, static_cast<unsigned>(answer.error_code));
        CHECK(answer.succeeded);
        world.mgr().wait_for_word_lists();  // since 1.9.5 they are applied by a thread of their own
        Typist typist(world.mgr());
        typist.text(c.keys);
        if (typist.first_candidate() != c.word) std::printf("  %s: %s\n", c.file, typist.first_candidate().c_str());
        CHECK(typist.first_candidate() == c.word);
        typist.end();
    }
}

// 40 code keys: letters, digits and marks, as 行列 and 大易 have them.
void test_a_table_with_many_keys() {
    const std::string keys = "abcdefghijklmnopqrstuvwxyz0123456789,./;";
    std::string table;
    const auto text = [](std::size_t i) {
        return zhiyi::platform::utf16_to_utf8(std::u16string(1, static_cast<char16_t>(0x4E00 + i)));
    };
    std::size_t at = 0;
    std::vector<std::pair<std::string, std::string>> rows;
    for (const char a : keys) {
        for (const char b : std::string("az09,;")) rows.push_back({std::string{'a', a, b}, text(at++)});
    }
    rows.push_back({"ab;/9", text(at++)});  // the longest a wide code can be
    for (const auto& [code, word] : rows) table += code + "\t" + word + "\n";
    const std::string dir = folder("wide");
    put(dir + "/wide.txt", table);

    cxxime::TableSource source;
    const cxxime::TableSourceResult read = cxxime::read_table_source(dir + "/wide.txt", "", {}, &source);
    if (!read.ok()) {
        std::printf("  %s %s\n", cxxime::table_source_error_name(read.error), read.detail.c_str());
    }
    CHECK(read.ok());
    CHECK(source.alphabet.size() == keys.size() && source.entries.size() == rows.size());
    CHECK(source.max_code_length == 5);

    // As the engine opens it: compiled into the cache, then looked up.
    World world;
    CHECK(::mkdir((world.user_dir() + "/tables").c_str(), 0700) == 0);
    CHECK(::mkdir((world.user_dir() + "/tables/wide").c_str(), 0700) == 0);
    put(world.user_dir() + "/tables/wide/wide.txt", table);
    cxxime::Config config = *world.config();
    cxxime::ShapeTable entry;
    entry.id = "wide";
    entry.name = "Wide";
    entry.file = "tables/wide/wide.txt";
    config.input_methods.shape_tables = {entry};
    json meta;
    std::string error;
    CHECK(cxxime::compile_imported_table(entry, config, true, &meta, &error));
    if (!error.empty()) std::printf("  %s\n", error.c_str());
    CHECK(cxxime::imported_table_cache_current(entry, true, nullptr));
    cxxime::LoadedTable loaded;
    CHECK(cxxime::load_table(config, {}, cxxime::Language::kHans, "table:wide", &loaded, &error));
    CHECK(loaded.dict != nullptr);
    if (loaded.dict) {
        CHECK(loaded.traits.max_code_length == 5);
        std::size_t wrong = 0;
        for (const auto& [code, word] : rows) {
            const auto found = loaded.dict->lookup(code, 20);
            wrong += std::none_of(found.begin(), found.end(), [&, w = word](const auto& c) { return c.text == w; });
        }
        CHECK(wrong == 0);
        CHECK(loaded.dict->lookup("zz", 20).empty());
    }

    // More keys than an index has room for (63), and over 31 keys with a code of six.
    std::string many;
    for (char c = '!'; c <= '~'; ++c) {
        if (c >= 'A' && c <= 'Z') continue;
        many += std::string("a") + c + "a\t" + text(at++) + "\n";
    }
    put(dir + "/many.txt", many);
    CHECK(cxxime::read_table_source(dir + "/many.txt", "", {}, &source).error ==
          cxxime::TableSourceError::kTooManyKeys);
}

// A new user: the first start, typing and one change saved (not a fuzzy one), the second start. No pair is
// on (engine.fuzzy_groups; the switch engine.fuzzy_pinyin alone reads nothing fuzzily).
void test_fuzzy_pinyin_stays_off_at_the_second_start() {
    const std::string dir = folder("starts");
    const std::string package = std::getenv("ZHIYI_TEST_DATA_DIR");
    const auto start = [&](ConfigStore& store, const std::string& file) {
        std::shared_ptr<const cxxime::Config> config;
        unsigned long error = 0;
        CHECK(store.initialize(package + "/default.json", file, package + "/themes.json", &config, &error));
        return config;
    };
    const std::string file = dir + "/default.json";
    {
        ConfigStore store;
        const auto config = start(store, file);
        CHECK(config && config->fuzzy_groups == 0);
        PreparedConfigUpdate update;
        unsigned long error = 0;
        CHECK(store.prepare_update({{cxxime::UserConfigMutationKind::kMergePatch, R"({"candidates":{"page_size":6}})"}},
                                   &update, &error));
        CHECK(store.commit_update(update, &error));
    }
    CHECK(file_exists(file));
    put(dir + "/input_state.json", "{}");
    put(dir + "/learning_pinyin.tsv", "");
    for (int again = 0; again < 2; ++again) {
        ConfigStore store;
        const auto config = start(store, file);
        CHECK(config && config->fuzzy_groups == 0);
    }
    // Pairs the user chose stay.
    put(file, R"({"engine":{"fuzzy_pinyin":true,"fuzzy_groups":["z_zh"]}})");
    ConfigStore store;
    const auto config = start(store, file);
    CHECK(config && config->fuzzy_pinyin && config->fuzzy_groups != 0);
}

}  // namespace

int main() {
    if (const int skipped = init_world_tests("zhiyi-imports-test")) return skipped;
    const std::vector<std::pair<const char*, std::function<void()>>> tests = {
        {"Rime import_tables", test_rime_import_tables},
        {"word lists in other encodings", test_word_lists_in_other_encodings},
        {"a table with many keys", test_a_table_with_many_keys},
        {"fuzzy pinyin at the second start", test_fuzzy_pinyin_stays_off_at_the_second_start},
    };
    for (const auto& [name, run] : tests) {
        const int before = test_support::failures().load();
        run();
        std::printf("%-40s %s\n", name, test_support::failures().load() == before ? "ok" : "FAILED");
    }
    const int failed = test_support::failures().load();
    if (failed != 0) {
        std::printf("%d check(s) failed; files kept in %s\n", failed, root().c_str());
        return 1;
    }
    test_support::remove_tree(root());
    return 0;
}
