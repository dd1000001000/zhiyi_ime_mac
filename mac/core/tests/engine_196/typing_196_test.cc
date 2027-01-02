// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Typing with what Windows 1.9.6 brought to the engine:
//
//   - whole sentences in Wubi: groups of four, one of them changed, what is learned, a reload in between;
//   - the keys as typed, a candidate of their own;
//   - the alternatives of a word, templates and relative dates on the page;
//   - Shift+U and Shift+V in Wubi, a word begun with Shift when the settings are read again;
//   - over the dictionaries (ZHIYI_TEST_DATA_DIR; skipped, and said so, without them): the aux letters of shuangpin as one
//     more spelling of a syllable, codes of both lengths, capitals, and an order the user made for full pinyin.

#include <unistd.h>

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <ctime>
#include <fstream>
#include <functional>
#include <memory>
#include <string>
#include <tuple>
#include <vector>

#include <zhiyi/vk_codes.h>

#include <cxxime/aux_code.h>
#include <cxxime/aux_table_import.h>
#include <cxxime/config.h>
#include <cxxime/custom_phrases.h>
#include <cxxime/data_path.h>
#include <cxxime/engine.h>
#include <cxxime/phrase_template.h>
#include <cxxime/spellings_index.h>
#include <cxxime/word_followers.h>

#include "test_support.h"

namespace {

using cxxime::Config;
using cxxime::WordFollowerTable;
using Texts = std::vector<std::string>;

std::string g_temp;
int g_files = 0;

std::string joined(const Texts& texts) {
    std::string all;
    for (const std::string& text : texts) all += (all.empty() ? "" : " | ") + text;
    return all;
}

#define CHECK_TEXT(actual, expected)                                                                    \
    do {                                                                                                \
        const std::string actual_text = (actual);                                                       \
        if (actual_text != (expected)) std::printf("  got [%s]\n", actual_text.c_str());                \
        CHECK(actual_text == (expected));                                                               \
    } while (0)

Config small_config() {
    Config config;
    config.page_size = 5;
    config.laya.rank = config.laya.compose = config.laya.next_words = false;
    config.emoji_candidates = false;
    config.english.mixed_in_chinese = false;
    config.candidate_learning = false;
    return config;
}

struct Desk {
    std::shared_ptr<cxxime::Dict> pinyin, wubi;
    std::shared_ptr<const cxxime::PinyinResourceSet> resources;
    Config config;
    cxxime::Engine engine;

    Desk(const Config& settings, std::shared_ptr<cxxime::Dict> pinyin_dict, std::shared_ptr<cxxime::Dict> wubi_dict,
         const std::string& spellings)
        : pinyin(std::move(pinyin_dict)), wubi(std::move(wubi_dict)), config(settings) {
        const auto& scheme = cxxime::resolve_pinyin_scheme(config.pinyin_scheme);
        resources = cxxime::PinyinResourceSet::create(scheme.id, scheme.kind, spellings);
        CHECK(resources != nullptr);
        CHECK(engine.initialize(state()));
        engine.set_query_deadline_ms(0);
        engine.set_trace_enabled(false);
        engine.set_partial_selection_enabled(true);
        engine.set_expand_supported(true);
        if (wubi) engine.switch_mode(cxxime::InputMode::WUBI);
    }
    ~Desk() { engine.finalize(); }
    std::shared_ptr<const cxxime::EngineRuntimeState> state() const {
        return cxxime::EngineRuntimeState::create(config, pinyin, wubi, resources, nullptr);
    }
    cxxime::ProcessResult press(std::uint32_t vk, bool shift = false) {
        cxxime::KeyEvent event;
        event.keycode = vk;
        if (shift) event.set_shift();
        return engine.process_key(event);
    }
    void type(const std::string& keys) {
        for (const char ch : keys) {
            if (ch >= 'a' && ch <= 'z') press(static_cast<std::uint32_t>(ch - 'a' + 'A'));
            else if (ch >= 'A' && ch <= 'Z') press(static_cast<std::uint32_t>(ch), true);
            else if (ch == '+') press(VK_OEM_PLUS, true);
            else press(ch == '`' ? VK_OEM_3 : ch == '/' ? VK_OEM_2 : ch == ';' ? VK_OEM_1 : static_cast<std::uint32_t>(ch));
        }
    }
    Texts page() const {
        Texts texts;
        for (const auto& entry : engine.context().translation().entries) texts.push_back(entry.candidate.text);
        return texts;
    }
    std::string first() const {
        const Texts texts = page();
        return texts.empty() ? std::string() : texts.front();
    }
    std::string hint(std::size_t index) const {
        const Texts hints = engine.shown_hints(engine.context().translation().entries);
        return index < hints.size() ? hints[index] : std::string();
    }
    Texts page_of(const std::string& keys) {
        type(keys);
        const Texts texts = page();
        engine.clear();
        return texts;
    }
    std::string take() { return engine.take_commit_text_with_source().first; }
    std::string commit_of(const std::string& keys, std::uint32_t key) {
        type(keys);
        press(key);
        const std::string text = take();
        CHECK(!engine.context().is_composing());
        engine.clear();
        return text;
    }
    // What a session is told: there is a page after these items.
    bool more_than(int count) const {
        return cxxime::candidate_extent_may_continue(engine.presentation_page().extent, count);
    }
    bool composing() const { return engine.context().is_composing(); }
};

std::size_t place_of(const Texts& page, const std::string& text) {
    return static_cast<std::size_t>(std::find(page.begin(), page.end(), text) - page.begin());
}
bool has(const Texts& page, const std::string& text) { return place_of(page, text) < page.size(); }

using Rows = std::vector<std::tuple<std::string, std::string, int>>;

std::shared_ptr<cxxime::Dict> small_pinyin() {
    const std::string path = g_temp + "/pinyin-" + std::to_string(++g_files);
    auto dict = std::make_shared<cxxime::Dict>(cxxime::UserDictKind::PINYIN);
    CHECK(cxxime::Dict::create_test_dict(path, Rows{{"he", "和", 900}, {"he", "河", 800}, {"he", "喝", 700}, {"he", "合", 600},
                                                    {"he", "盒", 500}, {"he", "核", 400}, {"cha", "茶", 900}, {"cha", "查", 500},
                                                    {"he:cha", "喝茶", 900}, {"jin", "今", 900}, {"tian", "天", 900},
                                                    {"jin:tian", "今天", 900}, {"ming", "明", 900}, {"ming:tian", "明天", 900}}));
    CHECK(dict->open_dict(path));
    return dict;
}

std::string small_spellings() {
    const std::string path = g_temp + "/spellings-" + std::to_string(++g_files);
    std::vector<std::tuple<std::string, std::string, int, float>> entries;
    for (const char* syllable : {"he", "cha", "jin", "tian", "ming"}) entries.emplace_back(syllable, syllable, cxxime::kNormalSpelling, 0.0f);
    CHECK(cxxime::SpellingsIndex::create_test_trie(path, entries));
    return path;
}

// ---- Wubi ----

// Codes of this test's own: two groups have a choice, one has not.
std::shared_ptr<cxxime::Dict> small_wubi() {
    const std::string path = g_temp + "/wubi-" + std::to_string(++g_files);
    auto dict = std::make_shared<cxxime::Dict>(cxxime::UserDictKind::WUBI);
    CHECK(cxxime::Dict::create_test_dict(path, Rows{{"aabb", "早上", 900}, {"aabb", "早起", 500}, {"ccdd", "一起", 900},
                                                    {"eeff", "喝茶", 900}, {"eeff", "吃饭", 500}, {"eeff", "看书", 300},
                                                    {"gg", "吧", 900}, {"gghh", "好的", 900}, {"uuvv", "站立", 900}}));
    CHECK(dict->open(path));
    return dict;
}

Config wubi_config(bool sentences) {
    Config config = small_config();
    config.page_size = 7;
    config.table.sentence_input = sentences;
    config.table.auto_commit_unique = true;
    return config;
}

void test_wubi_sentences() {
    const auto pinyin = small_pinyin(), wubi = small_wubi();
    const std::string spellings = small_spellings();
    Desk desk(wubi_config(true), pinyin, wubi, spellings);
    desk.type("ccdd");  // the only word of a full code: not committed while sentences are on
    CHECK(desk.take().empty() && desk.first() == "一起");
    desk.engine.clear();

    desk.type("aabbccddeeff");
    CHECK(desk.take().empty());
    CHECK_TEXT(desk.first(), "早上一起喝茶");
    CHECK(has(desk.page(), "早上") && has(desk.page(), "早起"));
    CHECK_TEXT(desk.commit_of("", VK_SPACE), "早上一起喝茶");
    // The last group may be begun; one that is no code ends the sentence before it.
    desk.type("aabbgg");
    CHECK_TEXT(desk.first(), "早上吧");
    desk.engine.clear();
    desk.type("aabbccddeef");
    CHECK_TEXT(desk.first(), "早上一起");
    // Chosen, the front goes and the rest is typed on.
    desk.type("f");
    desk.press(static_cast<std::uint32_t>('1' + place_of(desk.page(), "早起")));
    CHECK(desk.composing() && desk.take().empty());
    CHECK_TEXT(desk.first(), "一起喝茶");
    desk.press(VK_SPACE);
    CHECK_TEXT(desk.take(), "早起一起喝茶");
    CHECK(!desk.composing());

    // 64 keys, and the next is swallowed.
    for (int i = 0; i < 16; ++i) desk.type("ccdd");
    CHECK(desk.engine.context().active_input().size() == 64);
    CHECK(desk.press('A') == cxxime::ProcessResult::ACCEPTED);
    CHECK(desk.engine.context().active_input().size() == 64 && desk.take().empty());
    desk.engine.clear();

    // Off, which is the default: a full code with one word commits it.
    Desk off(wubi_config(false), pinyin, wubi, spellings);
    off.type("ccdd");
    CHECK_TEXT(off.take(), "一起");
}

void test_wubi_word_of_a_sentence() {
    Config config = wubi_config(true);
    config.candidate_learning = true;
    Desk desk(config, small_pinyin(), small_wubi(), small_spellings());
    desk.type("aabbccddeeff");
    desk.press(VK_UP);    // the last group
    desk.press(VK_DOWN);  // its words
    CHECK_TEXT(joined(desk.page()), "喝茶 | 吃饭 | 看书");
    desk.press('2');
    CHECK(desk.composing() && desk.take().empty());
    CHECK_TEXT(desk.first(), "早上一起吃饭");
    // The first group too; then Escape takes this round back.
    desk.press(VK_HOME);
    desk.press(VK_DOWN);
    CHECK(desk.page().size() >= 2 && desk.page()[1] == "早起");
    desk.press(VK_ESCAPE);
    CHECK_TEXT(desk.first(), "早上一起吃饭");
    // Return commits the sentence here, not the keys.
    desk.press(VK_RETURN);
    CHECK_TEXT(desk.take(), "早上一起吃饭");
    // Learned at the commit: 吃饭 leads its code now, and the groups not touched are as before.
    CHECK_TEXT(joined(desk.page_of("eeff")).substr(0, 6), "吃饭");
    CHECK_TEXT(joined(desk.page_of("aabb")).substr(0, 6), "早上");

    // Given up, nothing is learned.
    Desk other(config, small_pinyin(), small_wubi(), small_spellings());
    other.type("aabbeeff");
    other.press(VK_UP);
    other.press(VK_DOWN);
    other.press('3');
    CHECK_TEXT(other.first(), "早上看书");
    other.press(VK_ESCAPE);
    CHECK_TEXT(other.first(), "早上喝茶");
    other.engine.clear();
    CHECK_TEXT(joined(other.page_of("eeff")).substr(0, 6), "喝茶");
}

// The settings or the dictionary read again while a sentence is typed. The macOS session keeps the composition.
void test_wubi_choice_over_a_reload() {
    for (const bool open : {true, false}) {
        Desk desk(wubi_config(true), small_pinyin(), small_wubi(), small_spellings());
        desk.type("aabbeeff");
        desk.press(VK_UP);
        desk.press(VK_DOWN);
        desk.press('2');
        CHECK_TEXT(desk.first(), "早上吃饭");
        if (!open) desk.type("ccdd");  // typing on closes the change and keeps it
        CHECK(desk.engine.apply_runtime_state(desk.state(), true));
        CHECK_TEXT(desk.first(), open ? "早上吃饭" : "早上吃饭一起");
        desk.press(VK_SPACE);
        CHECK_TEXT(desk.take(), open ? "早上吃饭" : "早上吃饭一起");

        // Another dictionary, or sentences turned off: the choice was of what is gone.
        desk.type("aabbeeff");
        desk.press(VK_UP);
        desk.press(VK_DOWN);
        desk.press('2');
        desk.wubi = small_wubi();
        CHECK(desk.engine.apply_runtime_state(desk.state(), true));
        CHECK_TEXT(desk.first(), "早上喝茶");
        desk.engine.clear();
    }
}

void test_wubi_u_and_v() {
    Config config = wubi_config(false);
    config.wubi_pinyin_lookup = config.table.pinyin_lookup = true;
    Desk desk(config, small_pinyin(), small_wubi(), small_spellings());
    for (const char* keys : {"Uuu", "Vvv"}) {  // English, as Shift+H
        desk.type(keys);
        CHECK(desk.engine.context().composition_scheme() == cxxime::CompositionScheme::kInlineAscii);
        desk.engine.clear();
    }
    desk.type("`v1+2");
    CHECK(has(desk.page(), "3"));
    desk.engine.clear();
    desk.type("uuvv");  // a code still
    CHECK_TEXT(desk.take(), "站立");
}

// ---- the keys as typed ----

void test_keys_as_a_candidate() {
    Config config = small_config();
    config.candidate_learning = true;
    Desk desk(config, small_pinyin(), nullptr, small_spellings());
    // A short page: last. Picked, they are committed and nothing is learned.
    desk.type("cha");
    const Texts page = desk.page();
    CHECK(page.size() >= 2 && page.size() <= 5 && page.back() == "cha" && page.front() == "茶");
    CHECK(desk.engine.context().translation().entries.back().raw_input);
    desk.press(static_cast<std::uint32_t>('0' + page.size()));
    CHECK_TEXT(desk.take(), "cha");
    CHECK(joined(desk.page_of("cha")) == joined(page));

    // A full page: first on the next one, and once in all.
    desk.type("he");
    CHECK(desk.page().size() == 5 && !has(desk.page(), "he"));
    CHECK(desk.more_than(5));
    desk.press(VK_NEXT);
    CHECK_TEXT(desk.first(), "he");
    CHECK(has(desk.page(), "核"));
    desk.press(VK_PRIOR);
    CHECK(desk.page().size() == 5 && desk.first() == "和");
    desk.engine.clear();

    // After a reload too.
    desk.type("cha");
    CHECK(desk.engine.apply_runtime_state(desk.state(), true));
    CHECK(joined(desk.page()) == joined(page));
    desk.engine.clear();

    // One word for a page that is just full: the keys make the second page there would not be.
    config.page_size = 1;
    Desk narrow(config, small_pinyin(), nullptr, small_spellings());
    narrow.type("jin");
    CHECK(narrow.more_than(1));
    narrow.press(VK_NEXT);
    CHECK_TEXT(narrow.first(), "jin");
}

// A word begun with Shift, and the settings read again: it stays, "letters only" or not.
void test_word_with_shift_over_a_reload() {
    Desk desk(small_config(), small_pinyin(), nullptr, small_spellings());
    desk.type("Hello");
    CHECK(desk.engine.context().composition_scheme() == cxxime::CompositionScheme::kInlineAscii);
    CHECK_TEXT(desk.engine.context().active_input(), "Hello");
    CHECK(desk.engine.apply_runtime_state(desk.state(), true));
    CHECK_TEXT(desk.engine.context().active_input(), "Hello");
    CHECK(desk.engine.context().composition_scheme() == cxxime::CompositionScheme::kInlineAscii);
    desk.press(VK_RETURN);
    CHECK_TEXT(desk.take(), "Hello");
}

// ---- alternatives, templates, dates ----

struct Followers {
    explicit Followers(const std::function<void(WordFollowerTable&)>& fill) {
        auto table = std::make_shared<WordFollowerTable>();
        fill(*table);
        WordFollowerTable::set_shared(table);
    }
    ~Followers() { WordFollowerTable::set_shared(nullptr); }
};

void test_alternatives() {
    Config config = small_config();
    config.candidate_learning = true;
    const auto pinyin = small_pinyin();
    const std::string spellings = small_spellings();
    Desk desk(config, pinyin, nullptr, spellings);
    const Texts plain = desk.page_of("hecha");
    {
        const Followers table([](WordFollowerTable& t) {
            CHECK(t.set_values("喝茶", {"喝茶：龙井", "喝茶 普洱"}));
            CHECK(t.set_values("茶", {"绿茶"}));
        });
        desk.type("hecha");
        const Texts page = desk.page();
        CHECK(page.size() == 5 || page.back() == "hecha");
        CHECK(joined(page).rfind("喝茶 | 喝茶：龙井 | 喝茶 普洱", 0) == 0);
        CHECK(desk.engine.context().translation().entries[1].candidate.word_follower);
        CHECK(!has(page, "绿茶"));  // 茶 took only a part of the keys
        desk.press('2');
        CHECK_TEXT(desk.take(), "喝茶：龙井");
        // Not learned: the same page, and without the table none of it.
        CHECK(joined(desk.page_of("hecha")) == joined(page));
    }
    CHECK(joined(desk.page_of("hecha")) == joined(plain));
    {
        // A group begins at the place it was given, and one past the page at its last.
        const Followers table([](WordFollowerTable& t) {
            CHECK(t.set_values("和", {"和🙂"}) && t.set_position("和", 3));
        });
        const Texts page = desk.page_of("he");
        CHECK(page.size() == 5 && page[2] == "和" && page[3] == "和🙂" && page[0] == "河");
    }
    {
        // More than a page: every one of them can be reached, once.
        Texts many;
        for (int i = 0; i < 150; ++i) many.push_back("茶" + std::to_string(i));
        const Followers table([&](WordFollowerTable& t) { CHECK(t.set_values("茶", many)); });
        desk.type("cha");
        Texts all;
        for (int i = 0; i < 60; ++i) {
            for (const std::string& text : desk.page()) all.push_back(text);
            const int at = desk.engine.context().page_offset();
            desk.press(VK_NEXT);
            if (desk.engine.context().page_offset() == at) break;
        }
        for (const std::string& text : many) CHECK(std::count(all.begin(), all.end(), text) == 1);
        CHECK(std::count(all.begin(), all.end(), std::string("cha")) == 1 && has(all, "查"));
        desk.engine.clear();
    }
    {
        // Wubi: a word with an alternative is not the only one of its code. One with only a place is.
        Desk wubi(wubi_config(false), pinyin, small_wubi(), spellings);
        Followers table([](WordFollowerTable& t) {
            CHECK(t.set_values("一起", {"一起🙂"}) && t.set_position("好的", 2));
        });
        wubi.type("ccdd");
        CHECK(wubi.take().empty() && has(wubi.page(), "一起🙂"));
        wubi.engine.clear();
        wubi.type("gghh");
        CHECK_TEXT(wubi.take(), "好的");
    }
}

std::tm today() {
    const std::time_t now = std::time(nullptr);
    std::tm local = {};
    localtime_r(&now, &local);
    return local;
}

void test_dates_and_templates() {
    Desk desk(small_config(), small_pinyin(), nullptr, small_spellings());
    for (int attempt = 0;; ++attempt) {  // again when midnight falls in between
        const std::tm before = today();
        const Texts page = desk.page_of("mingtian");
        const std::string wanted = cxxime::relative_date_phrase("mingtian", before);
        if (before.tm_yday != today().tm_yday && attempt == 0) continue;
        CHECK(!wanted.empty() && page.size() >= 2 && page[0] == "明天" && page[1] == wanted);
        break;
    }
    // The user's own at the same code come instead of it.
    cxxime::CustomPhrase phrase;
    phrase.code = "mingtian";
    phrase.position = 2;
    phrase.outputs = {"共${1 + 2}天", "${1 / 0}", "明日"};
    cxxime::CustomPhrase plain;
    plain.code = "jintian";
    plain.position = 1;
    plain.text = "${1 + 2}";
    const std::string file = cxxime::serialize_custom_phrases({phrase, plain});
    cxxime::CustomPhraseTable::set_shared(std::make_shared<cxxime::CustomPhraseTable>(cxxime::parse_custom_phrases(file)));
    const Texts page = desk.page_of("mingtian");
    CHECK(joined(page).rfind("明天 | 共3天 | 明日", 0) == 0);
    CHECK(!has(page, cxxime::relative_date_phrase("mingtian", today())));
    CHECK_TEXT(desk.page_of("jintian").front(), "${1 + 2}");
    cxxime::CustomPhraseTable::set_shared(nullptr);
}

// ---- shuangpin with aux letters, over the dictionaries ----

// Codes of the kind of 小鹤形, for these characters only.
struct AuxTable {
    std::string root = g_temp + "/aux";
    AuxTable() {
        const cxxime::AuxTableImport pack =
            cxxime::convert_aux_table("事=al\n实=bd\n针=ju\n线=sj\n阵=eb\n镇=jz\n们=rm\n我=pd\n是=rv\n时=oc\n十=aa\n世=vk\n", "xhx.txt");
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
    ~AuxTable() { cxxime::AuxCodeTable::set_shared(nullptr); }
};

struct Shipped {
    std::string data;
    std::shared_ptr<cxxime::Dict> dict = std::make_shared<cxxime::Dict>(cxxime::UserDictKind::PINYIN);
    explicit Shipped(const std::string& folder) : data(folder) { CHECK(dict->open_dict(data + "/pinyin.dict.bin")); }
    std::string spellings() const {
        return data + "/" + cxxime::resolve_shuangpin_scheme("xiaohe_shuangpin").spelling_filename;
    }
};

Config shuangpin_config(bool aux, bool first) {
    Config config = small_config();
    config.page_size = 9;
    config.pinyin_scheme = "xiaohe_shuangpin";
    config.advanced.aux_code = config.advanced.aux_direct = aux;
    config.advanced.aux_code_scheme = "custom:xhx";
    config.advanced.aux_code_key = "`";
    config.advanced.aux_gather_key = "/";
    config.advanced.aux_direct_first = first;
    return config;
}

void show(const char* keys, const Desk& desk) {
    std::printf("%s:", keys);
    for (std::size_t i = 0; i < desk.page().size(); ++i) std::printf(" %s(%s)", desk.page()[i].c_str(), desk.hint(i).c_str());
    std::printf("\n");
}

// The letter goes to its own syllable: the first item for `keys` is one of `wanted`, with the letters shown beside it.
void check_letters(Desk& desk, const char* keys, const Texts& wanted, const char* letters) {
    desk.type(keys);
    show(keys, desk);
    CHECK(has(wanted, desk.first()) && desk.hint(0) == letters);
    desk.press(VK_SPACE);
    CHECK(has(wanted, desk.take()) && !desk.composing());
    desk.engine.clear();
}

void test_letters_are_a_spelling(const Shipped& shipped) {
    const AuxTable table;
    Desk first(shuangpin_config(true, true), shipped.dict, nullptr, shipped.spellings());
    check_letters(first, "uia", {"事"}, "a");
    check_letters(first, "vfxms", {"针线", "阵线"}, "s");
    check_letters(first, "uiauib", {"事实"}, "ab");
    // Codes of both lengths in one word, with the gather key after the long one.
    for (const char* keys : {"uiauibd/", "uial/uib"}) {
        first.type(keys);
        show(keys, first);
        CHECK_TEXT(first.first(), "事实");
        CHECK(!first.engine.context().aux_error());
        first.press(VK_RETURN);
        CHECK_TEXT(first.take(), keys);
        first.engine.clear();
    }
    // Without the switch the usual first word stays, and nothing of a word is lost.
    Desk behind(shuangpin_config(true, false), shipped.dict, nullptr, shipped.spellings());
    CHECK(has(behind.page_of("uia"), "事"));
}

void test_whole_syllables_read_no_initials(const Shipped& shipped) {
    Desk desk(shuangpin_config(false, false), shipped.dict, nullptr, shipped.spellings());
    CHECK_TEXT(desk.page_of("womf").front(), "我们");
    CHECK(has(desk.page_of("vg"), "中国"));
    const Texts page = desk.page_of("womfjsji");
    std::printf("womfjsji: %s\n", joined(page).c_str());
    CHECK(!page.empty() && !has(page, "我们计算机"));
    CHECK(has(desk.page_of("vsgor"), "中国人"));  // an odd key at the end is an initial
}

void test_order_made_for_full_pinyin(const Shipped& shipped) {
    const auto dict = std::make_shared<cxxime::Dict>(cxxime::UserDictKind::PINYIN);
    CHECK(dict->open_dict(shipped.data + "/pinyin.dict.bin"));
    CHECK(dict->load_manual_candidate_order(g_temp + "/order.tsv"));
    Desk desk(shuangpin_config(false, false), dict, nullptr, shipped.spellings());
    CHECK(desk.page_of("vfwo").front() != "枕我");
    CHECK(dict->replace_manual_candidate_order_and_save("zhenwo", {{"枕我", "zhenwo", "zhen:wo"}}));
    CHECK_TEXT(desk.page_of("vfwo").front(), "枕我");
}

// "Any character" of aux_code_match is for the codes behind the lead key; a direct letter is its own syllable's.
void test_any_character_is_for_lead_codes(const Shipped& shipped) {
    const AuxTable table;
    Config config = shuangpin_config(true, true);
    config.advanced.aux_code_match = "any";
    Desk desk(config, shipped.dict, nullptr, shipped.spellings());
    desk.type("uiui`a");  // 事 in either place
    CHECK(!desk.engine.context().aux_error());
    const Texts lead = desk.page();
    CHECK(has(lead, "事实"));
    desk.engine.clear();
    const Texts direct = desk.page_of("uiuia");  // the last character's
    std::printf("uiuia: %s\n", joined(direct).c_str());
    CHECK(!direct.empty() && !has(direct, "事实"));
}

// The keys keep the case they were typed in, in the item of their own and with Return.
void test_capitals_are_kept(const Shipped& shipped) {
    const AuxTable table;
    Desk desk(shuangpin_config(true, false), shipped.dict, nullptr, shipped.spellings());
    desk.type("vf`Ju");
    CHECK_TEXT(desk.first(), "针");
    desk.press(VK_RETURN);
    CHECK_TEXT(desk.take(), "vf`Ju");
}

void test_dates_in_shuangpin(const Shipped& shipped) {
    Desk desk(shuangpin_config(false, false), shipped.dict, nullptr, shipped.spellings());
    const Texts page = desk.page_of("xwvzer");  // 下周二, a pair of keys a syllable in xiaohe: xx vz er
    const Texts real = desk.page_of("xxvzer");
    std::printf("xxvzer: %s\n", joined(real).c_str());
    const std::string wanted = cxxime::relative_date_phrase("xiazhouer", today());
    CHECK(real.size() >= 2 && real[1] == wanted);
    CHECK(!has(page, wanted));
}

}  // namespace

int main() {
    g_temp = test_support::make_temp_dir("zhiyi-typing-196");
    setenv("ZHIYI_HOME", g_temp.c_str(), 1);
    for (const char* name : {"ZHIYI_USER_DATA_DIR", "ZHIYI_LOCAL_DATA_DIR", "ZHIYI_LOG_DIR", "ZHIYI_RESOURCE_DIR", "ZHIYI_TEMP_DIR"}) {
        unsetenv(name);
    }
    cxxime::set_user_data_dir(g_temp);
    struct Case {
        const char* name;
        std::function<void()> run;
    };
    std::vector<Case> cases = {
        {"Wubi: whole sentences", test_wubi_sentences},
        {"Wubi: one word of a sentence", test_wubi_word_of_a_sentence},
        {"Wubi: a choice over a reload", test_wubi_choice_over_a_reload},
        {"Wubi: Shift+U, Shift+V", test_wubi_u_and_v},
        {"the keys as a candidate", test_keys_as_a_candidate},
        {"a word with Shift over a reload", test_word_with_shift_over_a_reload},
        {"alternatives", test_alternatives},
        {"dates and templates", test_dates_and_templates},
    };
    std::unique_ptr<Shipped> shipped;
    if (const char* data = std::getenv("ZHIYI_TEST_DATA_DIR"); data && *data) {
        cxxime::set_data_dir(data);
        shipped = std::make_unique<Shipped>(data);
        cases.push_back({"shuangpin: letters are a spelling", [&] { test_letters_are_a_spelling(*shipped); }});
        cases.push_back({"shuangpin: no initials among syllables", [&] { test_whole_syllables_read_no_initials(*shipped); }});
        cases.push_back({"shuangpin: an order of full pinyin", [&] { test_order_made_for_full_pinyin(*shipped); }});
        cases.push_back({"shuangpin: any character, lead codes", [&] { test_any_character_is_for_lead_codes(*shipped); }});
        cases.push_back({"shuangpin: capitals", [&] { test_capitals_are_kept(*shipped); }});
        cases.push_back({"shuangpin: dates", [&] { test_dates_in_shuangpin(*shipped); }});
    } else {
        std::printf("the cases over the dictionaries: skipped (ZHIYI_TEST_DATA_DIR is not set)\n");
    }
    for (const Case& c : cases) {
        const int before = test_support::failures().load();
        c.run();
        std::printf("%-44s %s\n", c.name, test_support::failures().load() == before ? "ok" : "FAILED");
    }
    test_support::remove_tree(g_temp);
    const int failures = test_support::failures().load();
    if (failures) std::printf("%d checks failed\n", failures);
    else std::printf("all checks passed\n");
    return failures ? 1 : 0;
}
