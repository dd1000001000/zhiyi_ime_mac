// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Typing with codes and locked parts, as Windows 1.9.3 has it (docs/aux-code.md, docs/custom-phrases.md),
// through the macOS dispatch over the real dictionaries, without a model:
//
//   - aux codes inside the input ("zhen`jsxian", "vf`jsxm"), several of them, and the error state, whose
//     range the shell gets as the aux suffix of the preedit;
//   - shuangpin's codes inside a sentence without a marker (methods.*.aux_direct_sentence);
//   - the lead key with the cursor in the pinyin corrects the character there; Ctrl+Left / Ctrl+Right go
//     by characters (the shell sends Option+arrow as them);
//   - tab_key "lock"; what the locked text becomes; the settings changed under it;
//   - Space without candidates keeps what was typed;
//   - phrases whose code ends in "/", and the comma as the gather key.
//
// The aux table is a small made-up one (小鹤形-like), imported as a user imports a plain table.

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <functional>
#include <memory>
#include <string>
#include <utility>
#include <vector>

#include <zhiyi/unicode.h>

#include <cxxime/aux_code.h>
#include <cxxime/aux_table_import.h>
#include <cxxime/custom_phrases.h>
#include <cxxime/input_methods.h>

#include "world_support.h"

namespace {

using namespace world_support;
using zhiyi::mac::KeyDispatchOutput;

// 针 js, 镇 jz; 他 ry, 她 nb (two letters, so that the code is full at them).
constexpr char kShapeTable[] =
    "真=zm\n镇=jz\n针=js\n震=yc\n阵=ec\n我=wg\n们=rm\n门=mm\n先=pr\n线=sg\n现=wj\n县=qs\n子=zz\n字=bz\n自=pz\n"
    "他=ry\n她=ny\n它=bb\n不=yd\n免=pr\n在=yt\n想=mx\n你=rx\n好=nz\n世=vk\n界=tj\n";

struct AuxTable {
    std::string root = world_support::root() + "/typing-codes";
    AuxTable() {
        const cxxime::AuxTableImport pack = cxxime::convert_aux_table(kShapeTable, "xhx.txt");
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

struct Setup {
    bool shuangpin = false;
    bool aux = true;
    bool direct = false;
    bool sentence = false;
    std::string gather = "/";
    std::string tab = "cycle";
    bool word_editing = false;  // the shell can show it
};

// The pinyin method in use gets the settings, in its own block and in the plain values.
void set_method(cxxime::Config& c, const Setup& s) {
    for (const char* method : {"full", "shuangpin"}) {
        cxxime::PinyinMethodSettings& m = c.input_methods.hans_pinyin[method];
        m.shuangpin_scheme = "xiaohe_shuangpin";
        m.aux_code = s.aux;
        m.aux_code_scheme = "custom:xhx";
        m.aux_code_key = "`";
        m.aux_direct = s.direct;
        m.aux_gather_key = s.gather;
        m.aux_direct_sentence = s.sentence;
        m.tab_key = s.tab;
        m.mixed_in_chinese = false;
    }
    c.advanced.aux_code = s.aux;
    c.advanced.aux_code_scheme = "custom:xhx";
    c.advanced.aux_code_key = "`";
    c.advanced.aux_direct = s.direct;
    c.advanced.aux_gather_key = s.gather;
    c.advanced.aux_direct_sentence = s.sentence;
    c.tab_key = s.tab;
    c.english.mixed_in_chinese = false;
    c.emoji_candidates = false;
    if (s.shuangpin) {
        c.pinyin_style = cxxime::PinyinStyle::kShuangpin;
        c.shuangpin_scheme = "xiaohe_shuangpin";
    }
}

struct Desk {
    World world;
    std::shared_ptr<cxxime::Config> current;
    std::unique_ptr<Typist> typist;

    explicit Desk(const Setup& setup) {
        current = std::make_shared<cxxime::Config>(*world.config());
        set_method(*current, setup);
        CHECK(world.mgr().apply_config(current));
        typist = std::make_unique<Typist>(world.mgr(), kMacCapabilities | cxxime::kClientCapabilityAuxCode |
                                                                (setup.word_editing ? cxxime::kClientCapabilityWordEditing : 0));
        if (setup.shuangpin) {
            CHECK(zhiyi::mac::dispatch_set_input_style(world.mgr(), typist->id(), 4).status == cxxime::IPCStatus::OK);
        }
    }
    ~Desk() { typist->end(); }

    void change(const std::function<void(cxxime::Config&)>& edit) {
        current = std::make_shared<cxxime::Config>(*current);
        edit(*current);
        CHECK(world.mgr().apply_config(current));
        typist->refresh();
    }

    KeyDispatchOutput press(std::uint32_t vk, std::uint32_t modifiers = 0) { return typist->key(vk, modifiers); }
    // ` / , ' are the keys with those characters; > is Tab.
    void type(const std::string& keys) {
        for (const char ch : keys) {
            press(ch == '`'    ? VK_OEM_3
                  : ch == '/'  ? VK_OEM_2
                  : ch == ','  ? VK_OEM_COMMA
                  : ch == '\'' ? VK_OEM_7
                  : ch == '>'  ? VK_TAB
                               : vk_for(ch));
        }
    }
    const KeyDispatchOutput& now() const { return typist->last(); }
    std::vector<std::string> shown() const {
        std::vector<std::string> list;
        for (const auto& item : now().presentation.candidates.items) list.push_back(item.text);
        return list;
    }
    std::string first() const { return typist->first_candidate(); }
    bool lists(const std::string& text) const {
        const auto list = shown();
        return std::find(list.begin(), list.end(), text) != list.end();
    }
    // The marked text an application keeps, without the syllable marks.
    std::string typed() const { return zhiyi::platform::utf16_to_utf8(now().presentation.logical_preedit.text); }
    std::string committed() {
        const std::string all = typist->committed();
        const std::string fresh = all.substr(seen_);
        seen_ = all.size();
        return fresh;
    }
    void escape() {
        while (now().composing) {
            const std::string before = now().preedit;
            press(VK_ESCAPE);
            if (now().composing && now().preedit == before) {
                CHECK(false);
                return;
            }
        }
        committed();
    }
    // What the keys put first; then everything is cleared.
    std::string first_of(const std::string& keys) {
        type(keys);
        const std::string text = first();
        escape();
        return text;
    }

private:
    std::size_t seen_ = 0;
};

#define CHECK_TEXT(actual, expected)                                                              \
    do {                                                                                          \
        const std::string actual_text = (actual);                                                 \
        if (actual_text != (expected)) std::printf("  got [%s]\n", actual_text.c_str());          \
        CHECK(actual_text == (expected));                                                         \
    } while (0)

void test_codes_inside_full_pinyin() {
    Desk d(Setup{});
    CHECK_TEXT(d.first_of("zhen`jsxian"), "针线");
    CHECK_TEXT(d.first_of("zhen`jzzi"), "镇子");
    CHECK_TEXT(d.first_of("wo`wgmen`rm"), "我们");
    CHECK_TEXT(d.first_of("wo`w`men"), "我们");  // the lead key again ends a code that is not full

    // Every candidate for the whole input keeps to the code, on the later pages too; picking the first
    // part keeps the code after it.
    d.type("zhen`jsxian");
    CHECK_TEXT(d.typed(), "zhen`jsxian");
    CHECK(d.now().presentation.display_preedit.aux_suffix == 0);  // no error: drawn as pinyin
    for (int page = 0; page < 3; ++page) {
        for (const std::string& text : d.shown()) {
            if (text.size() >= 3 && text != "zhen`jsxian") CHECK(text.substr(0, 3) == "针");  // the keys themselves: 1.9.6
        }
        d.press(VK_NEXT);
    }
    d.escape();

    d.type("wozhen`js");
    d.type("xian");
    CHECK_TEXT(d.first().substr(0, 6), "我针");
    d.escape();

    // Backspace takes the letters after it, then the code's, then the lead key.
    d.type("zhen`jsx");
    d.press(VK_BACK);
    CHECK_TEXT(d.typed(), "zhen`js");
    d.press(VK_BACK);
    CHECK_TEXT(d.typed(), "zhen`j");
    d.press(VK_BACK);
    d.press(VK_BACK);
    CHECK_TEXT(d.typed(), "zhen");
    d.escape();

    // Enter commits what was typed, the codes with it.
    d.type("zhen`jsxian");
    d.press(VK_RETURN);
    CHECK_TEXT(d.committed(), "zhen`jsxian");

    // Left moves into the pinyin and keeps the code.
    d.type("zhen`jsxian");
    d.press(VK_LEFT);
    d.press(VK_LEFT);
    CHECK_TEXT(d.typed(), "zhen`jsxian");
    CHECK(d.now().presentation.logical_preedit.cursor == 9);
    d.escape();
}

// Up changes one word of the sentence (issue #103): its letters are shown without the codes, which are there
// again when nothing was changed. Not where a code matches nothing.
void test_changing_one_word_of_a_sentence_with_a_code() {
    Setup setup;
    setup.word_editing = true;
    Desk d(setup);
    d.type("zhen`jsxian");
    d.press(VK_UP);
    CHECK(d.now().presentation.sentence && d.now().mixed);
    if (d.now().mixed) {
        CHECK_TEXT(d.now().mixed->text, "针线");
        CHECK_TEXT(d.now().mixed->keys, "zhenxian");
    }
    d.press(VK_RIGHT);
    CHECK(!d.now().presentation.sentence);
    CHECK_TEXT(d.typed(), "zhen`jsxian");
    CHECK_TEXT(d.first(), "针线");
    d.escape();
    d.type("wo`rmmen");
    d.press(VK_UP);
    CHECK(d.now().composing && !d.now().presentation.sentence && !d.now().mixed);
    CHECK_TEXT(d.typed(), "wo`rmmen");
    d.escape();
}

// No character has the code: nothing is highlighted, Space and digits commit nothing, and the shell's
// error range is from that code to the end of the text, which then has no syllable marks.
void test_a_code_no_character_has() {
    Desk d(Setup{});
    d.type("wo`rmmen");
    CHECK(d.now().composing && d.now().presentation.aux_error);
    CHECK_TEXT(d.typed(), "wo`rmmen");
    CHECK_TEXT(d.now().preedit, "wo`rmmen");
    CHECK(d.now().presentation.logical_preedit.aux_suffix == 6);
    CHECK(d.now().presentation.display_preedit.aux_suffix == 6);
    CHECK(d.now().presentation.candidates.highlighted == -1);
    d.press(VK_SPACE);
    d.press('1');
    CHECK(d.committed().empty() && d.now().composing);
    CHECK_TEXT(d.typed(), "wo`rmmen");
    // Repaired: the error goes.
    for (int i = 0; i < 5; ++i) d.press(VK_BACK);
    CHECK_TEXT(d.typed(), "wo`");
    d.type("wgmen");
    CHECK(!d.now().presentation.aux_error);
    CHECK_TEXT(d.first(), "我们");
    d.escape();
}

void test_codes_inside_shuangpin() {
    Desk d(Setup{true, true, true});
    CHECK_TEXT(d.first_of("vf`jsxm"), "针线");
    CHECK_TEXT(d.first_of("vfjs/xm"), "针线");  // gathered
    CHECK_TEXT(d.first_of("vfjz/zi"), "镇子");
    // Off by default: letters without a marker inside a sentence are pinyin.
    d.type("vfjxm");
    CHECK(!d.lists("针线"));
    d.escape();

    d.change([](cxxime::Config& c) { set_method(c, Setup{true, true, true, true}); });
    d.type("vfjxm");
    const std::vector<std::string> page = d.shown();
    CHECK(page.size() >= 2 && page[0] != "针线");  // the usual first candidate stays
    CHECK(d.lists("针线"));
    // It takes every key.
    const auto at = std::find(page.begin(), page.end(), std::string("针线"));
    if (at != page.end()) d.press(static_cast<std::uint32_t>('1' + (at - page.begin())));
    CHECK_TEXT(d.committed(), "针线");
    CHECK(!d.now().composing);
}

// lo (咯) is for full pinyin: the keys l o are luo alone, so a sentence with 络 comes out whole.
void test_shuangpin_lo_is_luo() {
    Desk d(Setup{true, false});
    CHECK_TEXT(d.first_of("whlo"), "网络");
    CHECK_TEXT(d.first_of("whlojiuuzixy"), "网络技术咨询");
    d.type("lo");
    CHECK(!d.now().presentation.candidates.items.empty() && !d.lists("咯"));
    d.escape();
    Desk full(Setup{false, false});
    full.type("lo");
    CHECK(full.lists("咯"));
}

// tabumianzaixiang: 他不免在想 -> the cursor after "ta", ` and the code of 她.
void test_one_character_is_corrected() {
    Desk d(Setup{});
    d.type("tabumianzaixiang");
    const std::string before = d.first();
    CHECK_TEXT(before, "他不免在想");
    d.press(VK_HOME);
    d.press(VK_RIGHT);
    d.press(VK_RIGHT);
    CHECK(d.now().presentation.logical_preedit.cursor == 2);
    const KeyDispatchOutput lead = d.press(VK_OEM_3);
    CHECK(lead.eaten);
    CHECK_TEXT(d.typed(), "ta`bumianzaixiang");
    CHECK(d.now().presentation.logical_preedit.cursor == 3);  // letters go in here
    d.type("ny");
    CHECK_TEXT(d.typed(), "ta`nybumianzaixiang");
    CHECK_TEXT(d.first(), "她不免在想");
    // The code is full: typing goes on at the end, and the character stays.
    CHECK(d.now().presentation.logical_preedit.cursor == d.now().presentation.logical_preedit.text.size());
    // The others are chosen again with what follows.
    d.type("ni");
    CHECK_TEXT(d.first().substr(0, 3), "她");
    CHECK_TEXT(d.typed(), "ta`nybumianzaixiangni");
    d.escape();

    // Backspace through the code brings the sentence back.
    d.type("tabumianzaixiang");
    d.press(VK_HOME);
    d.press(VK_OEM_3);  // in front: the first character
    d.type("ny");
    CHECK_TEXT(d.first(), "她不免在想");
    d.press(VK_BACK);
    d.press(VK_BACK);
    d.press(VK_BACK);
    CHECK_TEXT(d.typed(), "tabumianzaixiang");
    CHECK_TEXT(d.first(), before);
    d.press(VK_HOME);
    d.press(VK_OEM_3);
    d.type("ny ");
    CHECK_TEXT(d.committed(), "她不免在想");
    CHECK(!d.now().composing);
}

void test_the_cursor_moves_by_characters() {
    Desk d(Setup{});
    const auto cursor = [&] { return d.now().presentation.logical_preedit.cursor; };
    d.type("nihaoshijie");
    const KeyDispatchOutput left = d.press(VK_LEFT, cxxime::kKeyModifierControl);
    CHECK(left.eaten && cursor() == 8);
    d.press(VK_LEFT, cxxime::kKeyModifierControl);
    CHECK(cursor() == 5);
    d.press(VK_LEFT, cxxime::kKeyModifierControl);
    CHECK(cursor() == 2);
    d.press(VK_RIGHT, cxxime::kKeyModifierControl);
    CHECK(cursor() == 5);
    // With Shift too it is no key of the engine's; with nothing typed it is the application's.
    d.press(VK_LEFT, cxxime::kKeyModifierControl | cxxime::kKeyModifierShift);
    CHECK(cursor() == 5);
    d.escape();
    CHECK(!d.press(VK_LEFT, cxxime::kKeyModifierControl).eaten);
}

void test_tab_locks() {
    Setup lock;
    lock.tab = "lock";
    Desk d(lock);
    d.type("nihao>");
    CHECK(d.now().composing && d.committed().empty());
    CHECK_TEXT(d.typed(), "你好");
    CHECK(d.shown().empty());  // nothing left to choose: the shell keeps the marked text, no window
    CHECK(d.now().converted_prefix_bytes == std::string("你好").size());
    // Keys that move in a list are kept from the application.
    for (const std::uint32_t vk : {VK_UP, VK_DOWN, VK_PRIOR, VK_NEXT}) {
        CHECK(d.press(vk).eaten);
        CHECK_TEXT(d.typed(), "你好");
    }
    d.type("shijie");
    CHECK_TEXT(d.typed(), "你好shijie");
    CHECK_TEXT(d.first(), "世界");
    d.type(">");
    CHECK_TEXT(d.typed(), "你好世界");
    // Tab again lets one character go.
    d.type(">");
    CHECK_TEXT(d.typed(), "你好世jie");
    d.type(">");
    CHECK_TEXT(d.typed(), "你好shijie");
    d.press(VK_SPACE);
    d.press(VK_SPACE);
    CHECK_TEXT(d.committed(), "你好世界");
    CHECK(!d.now().composing);

    // Space, a digit, Enter, Escape, the focus lost.
    d.type("nihao> ");
    CHECK_TEXT(d.committed(), "你好");
    d.type("nihao>");
    const KeyDispatchOutput digit = d.press('5');
    CHECK_TEXT(d.committed() + (digit.eaten ? "" : "5"), "你好5");
    d.type("nihao>shi");
    d.press(VK_RETURN);
    CHECK_TEXT(d.committed(), "你好shi");
    d.type("nihao>");
    d.press(VK_ESCAPE);
    CHECK(!d.now().composing && d.committed().empty());
    // Backspace opens the whole part again.
    d.type("nihao>");
    d.press(VK_BACK);
    CHECK_TEXT(d.typed(), "nihao");
    d.escape();

    // Changed settings and new dictionaries keep a composition that is locked text only.
    d.type("nihao>");
    d.change([](cxxime::Config& c) { c.page_size = 5; });
    CHECK(d.now().status == cxxime::IPCStatus::OK && d.now().composing);
    CHECK_TEXT(d.typed(), "你好");
    CHECK(d.world.mgr().reload_dictionaries() == cxxime::IPCStatus::OK);
    d.typist->refresh();
    CHECK(d.now().composing);
    CHECK_TEXT(d.typed(), "你好");
    d.type("shijie ");
    CHECK_TEXT(d.committed(), "你好世界");

    // "cycle", the default: Tab goes to the next candidate.
    d.change([](cxxime::Config& c) { set_method(c, Setup{}); });
    d.type("nihao>");
    CHECK_TEXT(d.typed(), "nihao");
    CHECK(d.now().presentation.candidates.highlighted == 1);
    d.escape();
}

// Converted text without letters after it stays when the settings or the dictionaries change, whatever Tab does:
// a picked part whose rest was deleted, and a locked part after Tab was set back to "cycle".
void test_converted_text_alone_outlives_changes() {
    const auto check_kept = [](Desk& d) {
        d.change([](cxxime::Config& c) { c.page_size = c.page_size == 5 ? 6 : 5; });
        CHECK(d.now().status == cxxime::IPCStatus::OK && d.now().composing);
        CHECK_TEXT(d.typed(), "你好");
        CHECK(d.world.mgr().reload_dictionaries() == cxxime::IPCStatus::OK);
        d.typist->refresh();
        CHECK(d.now().composing);
        CHECK_TEXT(d.typed(), "你好");
        CHECK(d.committed().empty());
        d.type("shijie ");
        CHECK_TEXT(d.committed(), "你好世界");
        CHECK(!d.now().composing);
    };
    {
        Desk d(Setup{});
        d.type("nihaoshijie");
        const std::vector<std::string> page = d.shown();
        const auto at = std::find(page.begin(), page.end(), std::string("你好"));
        CHECK(at != page.end());
        if (at == page.end()) return;
        d.press(static_cast<std::uint32_t>('1' + (at - page.begin())));
        CHECK_TEXT(d.typed(), "你好shijie");
        for (int i = 0; i < 6; ++i) d.press(VK_BACK);
        CHECK_TEXT(d.typed(), "你好");
        check_kept(d);
    }
    {
        Setup lock;
        lock.tab = "lock";
        Desk d(lock);
        d.type("nihao>");
        d.change([](cxxime::Config& c) { set_method(c, Setup{}); });
        CHECK(d.now().composing);
        CHECK_TEXT(d.typed(), "你好");
        check_kept(d);
    }
}

// The settings changed while a code is inside the input: another setting keeps it, aux codes off drops
// it and keeps the pinyin.
void test_settings_changed_under_a_code() {
    Desk d(Setup{});
    d.type("zhen`jsxian");
    d.change([](cxxime::Config& c) { c.page_size = 5; });
    CHECK_TEXT(d.typed(), "zhen`jsxian");
    CHECK_TEXT(d.first(), "针线");
    d.change([](cxxime::Config& c) {
        Setup off;
        off.aux = false;
        set_method(c, off);
    });
    CHECK(d.now().composing);
    CHECK_TEXT(d.typed(), "zhenxian");
    d.escape();
}

void test_space_without_candidates_keeps_the_letters() {
    Desk d(Setup{});
    d.type("i");
    CHECK(d.now().composing && d.shown().empty());
    const std::string typed = d.typed();
    const KeyDispatchOutput space = d.press(VK_SPACE);
    CHECK(space.eaten && space.commit_text.empty() && d.now().composing);
    CHECK_TEXT(d.typed(), typed);
    d.press(VK_RETURN);
    CHECK_TEXT(d.committed(), typed);
    // With a part picked, that part stays too.
    Setup lock;
    lock.tab = "lock";
    d.change([&](cxxime::Config& c) { set_method(c, lock); });
    d.type("nihao>i ");
    CHECK(d.now().composing && d.committed().empty());
    CHECK_TEXT(d.typed(), "你好i");
    d.escape();
}

void test_phrases_that_end_in_the_gather_key() {
    cxxime::PhraseSkips skips;
    const std::vector<cxxime::CustomPhrase> phrases = cxxime::parse_custom_phrases(
        "jmzz/,1=踺\r\njmzz/,2=second\r\nzhfy,1=plain\r\nab/c,1=never\r\n", &skips, true);
    CHECK(phrases.size() == 3 && skips.bad_code == 1);
    CHECK(phrases.size() == 3 && phrases[0].code == "jmzz/");
    // The file format keeps it.
    CHECK(cxxime::parse_custom_phrases(cxxime::serialize_custom_phrases(phrases)).size() == 3);
    CHECK(cxxime::is_valid_custom_phrase_code("jmzz/") && !cxxime::is_valid_custom_phrase_code("/") &&
          !cxxime::is_valid_custom_phrase_code("jm//"));
    cxxime::CustomPhraseTable::set_shared(std::make_shared<cxxime::CustomPhraseTable>(phrases));
    const auto check = [](Desk& d, const std::string& key) {
        d.type("jmzz");
        CHECK(!d.lists("踺"));
        d.type(key);
        CHECK_TEXT(d.first(), "踺");
        CHECK(d.lists("second"));
        d.press(VK_BACK);
        CHECK_TEXT(d.typed(), "jmzz");
        d.type(key + " ");
        CHECK_TEXT(d.committed(), "踺");
    };
    {
        Desk d(Setup{true, true, true});
        check(d, "/");
        d.change([](cxxime::Config& c) {
            Setup comma{true, true, true};
            comma.gather = ",";
            set_method(c, comma);
        });
        check(d, ",");
    }
    {
        Desk full(Setup{});  // full pinyin: the "/" key, whatever shuangpin's is
        check(full, "/");
    }
    cxxime::CustomPhraseTable::set_shared(nullptr);
}

// The comma gathers only where the gather key acts; elsewhere it commits and is punctuation.
void test_the_comma_gathers() {
    cxxime::Config config;
    CHECK(config.load_json(R"({"methods": {"zh_hans": {"shuangpin": {"aux_code": true, "aux_direct": true,
        "aux_gather_key": ","}}}})"));
    CHECK(config.input_methods.hans_pinyin["shuangpin"].aux_gather_key == ",");

    Setup comma{true, true, true};
    comma.gather = ",";
    Desk d(comma);
    d.type("vfjz,");
    CHECK(d.now().composing && d.committed().empty());
    CHECK(d.now().presentation.logical_preedit.aux_suffix == 3);
    CHECK_TEXT(d.typed(), "vfjz,");
    CHECK_TEXT(d.first(), "镇");
    d.type("xm");
    CHECK_TEXT(d.typed(), "vfjz,xm");
    d.escape();
    // Two keys: nothing to gather.
    d.type("wo,");
    CHECK(!d.now().composing);
    CHECK_TEXT(d.committed(), "我，");
    // Gathered already: the comma commits.
    d.type("vfjz,,");
    CHECK_TEXT(d.committed(), "镇，");
}

}  // namespace

int main() {
    if (const int skipped = init_world_tests("zhiyi-typing-codes-test")) return skipped;
    {
        AuxTable table;
        const std::vector<std::pair<const char*, std::function<void()>>> tests = {
            {"codes inside full pinyin", test_codes_inside_full_pinyin},
            {"one word of a sentence with a code", test_changing_one_word_of_a_sentence_with_a_code},
            {"a code no character has", test_a_code_no_character_has},
            {"codes inside shuangpin", test_codes_inside_shuangpin},
            {"shuangpin lo is luo", test_shuangpin_lo_is_luo},
            {"one character is corrected", test_one_character_is_corrected},
            {"the cursor moves by characters", test_the_cursor_moves_by_characters},
            {"Tab locks", test_tab_locks},
            {"converted text alone outlives changes", test_converted_text_alone_outlives_changes},
            {"settings changed under a code", test_settings_changed_under_a_code},
            {"Space without candidates", test_space_without_candidates_keeps_the_letters},
            {"phrases that end in the gather key", test_phrases_that_end_in_the_gather_key},
            {"the comma gathers", test_the_comma_gathers},
        };
        for (const auto& [name, run] : tests) {
            const int before = test_support::failures().load();
            run();
            std::printf("%-40s %s\n", name, test_support::failures().load() == before ? "ok" : "FAILED");
        }
    }
    const int failed = test_support::failures().load();
    if (failed != 0) {
        std::printf("%d check(s) failed; files kept in %s\n", failed, root().c_str());
        return 1;
    }
    test_support::remove_tree(root());
    return 0;
}
