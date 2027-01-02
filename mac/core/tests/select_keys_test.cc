// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The keys of the second and the third candidate (issue #98, shortcuts.select_second_third) through the
// dispatch the shell calls, over the real dictionaries. The rule most tests hold: such a key does what 2 or
// 3 does, on every kind of page; where it picks nothing, a tapped Shift or Ctrl does nothing at all, and a
// key that is no tap, or has another use, is what it is without the setting.

#include <chrono>
#include <cstdio>
#include <memory>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include "watchdog.h"
#include "world_support.h"

namespace {

using namespace world_support;
using zhiyi::mac::KeyDispatchOutput;

constexpr std::uint64_t kShell = kMacCapabilities | cxxime::kClientCapabilityCandidateRefresh |
                                 cxxime::kClientCapabilityAuxCode | cxxime::kClientCapabilityExpandedPanel |
                                 cxxime::kClientCapabilityCompositionOnly | cxxime::kClientCapabilityLongText |
                                 cxxime::kClientCapabilityWordEditing;
constexpr std::uint32_t kShift = cxxime::kKeyModifierShift, kCtrl = cxxime::kKeyModifierControl;

struct Modifier {
    const char* setting;
    std::uint32_t second, third, flag;
};
const Modifier kModifiers[] = {{"shift", VK_LSHIFT, VK_RSHIFT, kShift}, {"ctrl", VK_LCONTROL, VK_RCONTROL, kCtrl}};

struct Desk {
    // `more`: further settings, ", ..." of the top level.
    explicit Desk(const std::string& keys, const std::string& more = "", int hold_ms = 2000) {
        WorldOptions options;
        options.tweak = [&](cxxime::Config& config) {
            CHECK(config.load_json(R"({"shortcuts": {"select_second_third": ")" + keys + R"(", "hold_ms": )" +
                                   std::to_string(hold_ms) + "}" + more + "}"));
            config.candidate_learning = false;  // a pick changes no later page
        };
        world = std::make_unique<World>(options);
        mgr().wait_for_resource_warm_up();
        typist = std::make_unique<Typist>(mgr(), kShell);
    }

    SessionManager& mgr() { return world->mgr(); }
    const KeyDispatchOutput& now() const { return typist->last(); }
    bool chinese() { return zhiyi::mac::dispatch_get_status(mgr(), typist->id()).ime_status.chinese_mode(); }
    void language(cxxime::LanguageCommand to) {
        zhiyi::mac::dispatch_set_language(mgr(), typist->id(), to);
        typist->refresh();
    }

    void type(const std::string& keys) {
        for (const char c : keys) {
            const std::uint32_t vk = c == ';' ? VK_OEM_1 : c == '\'' ? VK_OEM_7 : c == '/' ? VK_OEM_2 : vk_for(c);
            typist->key(vk);
        }
    }
    // The answer to the key-up.
    KeyDispatchOutput tap(std::uint32_t vk, std::uint32_t flag) {
        typist->send(vk, flag, false);
        return typist->send(vk, 0, true);
    }
    std::vector<std::string> list() const {
        std::vector<std::string> texts;
        for (const auto& item : now().presentation.candidates.items) texts.push_back(item.text);
        return texts;
    }
    // All the shell shows and has put in.
    std::string state() const {
        std::string all = typist->committed() + " | " + now().preedit + " |";
        if (now().composing) {
            for (const std::string& text : list()) all += " " + text;
        }
        return all;
    }

    std::unique_ptr<World> world;
    std::unique_ptr<Typist> typist;
};

void same(const std::string& what, const std::string& left, const std::string& right) {
    if (left != right) std::printf("  %s\n    %s\n    %s\n", what.c_str(), left.c_str(), right.c_str());
    CHECK(left == right);
}

void clear(Desk& d) {
    zhiyi::mac::dispatch_clear_composition(d.mgr(), d.typist->id());
    d.typist->refresh();
    CHECK(!d.now().composing);
}

// ---- Shift and Ctrl ----

void test_a_tapped_modifier_is_the_number() {
    for (const Modifier& keys : kModifiers) {
        Desk tapped(keys.setting), numbered(keys.setting);
        // A whole word, a part of the sentence, the second page, a page of single characters.
        for (const auto& [letters, pages] : std::vector<std::pair<const char*, int>>{
                 {"nihao", 0}, {"nihaoshijie", 0}, {"shi", 1}, {"women", 0}}) {
            for (const bool third : {false, true}) {
                for (Desk* d : {&tapped, &numbered}) {
                    d->type(letters);
                    for (int i = 0; i < pages; ++i) d->typist->key(VK_NEXT);
                    CHECK(d->list().size() >= 3);
                }
                const std::string wanted = tapped.list().at(third ? 2 : 1);
                const std::size_t before = tapped.typist->committed().size();
                const KeyDispatchOutput up = tapped.tap(third ? keys.third : keys.second, keys.flag);
                CHECK(up.status == cxxime::IPCStatus::OK && up.eaten);
                // The key-up's own answer has the text.
                if (!up.composing) CHECK(up.commit_text == wanted);
                numbered.typist->key(third ? '3' : '2');
                same(std::string(keys.setting) + " " + letters, tapped.state(), numbered.state());
                CHECK(tapped.typist->committed().size() > before || tapped.now().composing);
                CHECK(tapped.chinese());
                clear(tapped);
                clear(numbered);
            }
        }
    }
}

void test_a_candidate_that_is_not_there() {
    for (const Modifier& keys : kModifiers) {
        Desk d(keys.setting);
        d.type("nou");
        // The last page, until it has one or two.
        for (int i = 0; i < 80 && d.list().size() >= 3; ++i) {
            const auto shown = d.list();
            d.typist->key(VK_NEXT);
            if (d.list() == shown) break;
        }
        const std::size_t count = d.list().size();
        CHECK(count > 0);
        if (count >= 3) continue;  // the dictionary's last page happens to be full
        const std::string before = d.state();
        const KeyDispatchOutput up = d.tap(keys.third, keys.flag);
        CHECK(up.eaten && up.composing && up.commit_text.empty());
        same("no third candidate", d.state(), before);
        CHECK(d.chinese());  // Shift does not go on to its own work
    }
}

void test_what_is_no_tap() {
    for (const Modifier& keys : kModifiers) {
        Desk d(keys.setting, "", 100);
        // Held for hold_ms.
        d.type("nihao");
        const std::string before = d.state();
        d.typist->send(keys.second, keys.flag, false);
        std::this_thread::sleep_for(std::chrono::milliseconds(140));
        CHECK(d.typist->send(keys.second, 0, true).commit_text.empty());
        same("held", d.state(), before);
        CHECK(d.chinese());
        // The shell ran a shortcut meanwhile, whose key the engine never saw.
        d.typist->send(keys.second, keys.flag, false);
        zhiyi::mac::dispatch_note_shortcut(d.mgr(), d.typist->id());
        CHECK(d.typist->send(keys.second, 0, true).commit_text.empty());
        same("a shortcut", d.state(), before);
        CHECK(d.chinese());
        // So do the two switches the shell asks for by request.
        for (const auto toggle : {zhiyi::mac::dispatch_toggle_shape, zhiyi::mac::dispatch_toggle_punct}) {
            d.typist->send(keys.second, keys.flag, false);
            CHECK(toggle(d.mgr(), d.typist->id(), false).status == cxxime::IPCStatus::OK);
            CHECK(d.typist->send(keys.second, 0, true).commit_text.empty());
            CHECK(d.now().composing && d.chinese());
            toggle(d.mgr(), d.typist->id(), false);
        }
        // The note is over with the press it was about.
        CHECK(!d.tap(keys.second, keys.flag).commit_text.empty());
        // Another key was typed with it.
        d.type("nihao");
        const std::string second = d.list().at(1);
        d.typist->send(keys.second, keys.flag, false);
        d.typist->key(VK_LEFT, keys.flag);
        CHECK(d.typist->send(keys.second, 0, true).commit_text != second);
        clear(d);
    }
    // Nobody's session.
    Desk d("shift");
    zhiyi::mac::dispatch_note_shortcut(d.mgr(), 424242);
}

// The other modifier, no composition, English and the setting off: as always.
void test_where_the_modifiers_keep_their_work() {
    const std::string shift_switches = R"(, "ascii_composer": {"switch_key": {"Shift_L": "code", "Shift_R": "code"}})";
    for (const char* setting : {"", "ctrl", "semicolon_quote"}) {
        Desk d(setting, shift_switches);
        d.type("nihao");
        CHECK(d.tap(VK_LSHIFT, kShift).commit_text == "nihao");
        CHECK(!d.chinese());
    }
    Desk d("shift", shift_switches);
    CHECK(d.tap(VK_LSHIFT, kShift).commit_text.empty() && !d.chinese());  // nothing typed
    d.typist->refresh();
    d.tap(VK_RSHIFT, kShift);
    CHECK(d.chinese());
    // Inside one composition the pick goes first, and the switch works again after it.
    d.typist->refresh();
    d.type("nihao");
    CHECK(!d.tap(VK_LSHIFT, kShift).commit_text.empty() && d.chinese());
    d.tap(VK_LSHIFT, kShift);
    CHECK(!d.chinese());
}

// ---- ; and ' ----

void test_semicolon_and_quote() {
    Desk d("semicolon_quote"), off("");
    d.type("nihao");
    const std::string second = d.list().at(1);
    CHECK(d.typist->key(VK_OEM_1).commit_text == second);
    CHECK(d.chinese() && !d.now().composing);
    // ' goes between two syllables of full pinyin; a colon is a mark.
    const std::string so_far = d.typist->committed();
    d.type("xi'an");
    CHECK(d.now().composing && d.typist->committed() == so_far && d.list().front() == "西安");
    clear(d);
    for (Desk* one : {&d, &off}) {
        one->type("nihao");
        const std::string first = one->list().front();
        CHECK(one->typist->key(VK_OEM_1, kShift).commit_text == first + "：");
    }
    // Off, ; is a mark after the first candidate; with nothing typed it always is.
    off.type("nihao");
    const std::string first = off.list().front();
    CHECK(off.typist->key(VK_OEM_1).commit_text == first + "；");
    CHECK(d.typist->key(VK_OEM_1).commit_text == "；");
}

std::string shuangpin(const std::string& scheme) {
    return R"(, "languages": {"zh_hans": {"methods": ["shuangpin", "full"]}}, "engine": {"input_style": "shuangpin"},
               "methods": {"zh_hans": {"shuangpin": {"shuangpin_scheme": ")" + scheme + "\"}}}";
}

void test_semicolon_of_a_shuangpin_scheme() {
    {
        // ying is y; in Microsoft's: the key stays a final.
        Desk d("semicolon_quote", shuangpin("microsoft_shuangpin"));
        CHECK(zhiyi::mac::dispatch_set_input_style(d.mgr(), d.typist->id(), 4).status == cxxime::IPCStatus::OK);
        d.typist->refresh();
        d.type("y;");
        CHECK(d.now().composing && d.typist->committed().empty());
        CHECK(d.now().presentation.logical_preedit.text == u"y;");
    }
    Desk d("semicolon_quote", shuangpin("xiaohe_shuangpin"));
    zhiyi::mac::dispatch_set_input_style(d.mgr(), d.typist->id(), 4);
    d.typist->refresh();
    for (const auto& [mark, at] : {std::pair<std::uint32_t, std::size_t>{VK_OEM_1, 1}, {VK_OEM_7, 2}}) {
        d.type("ui");  // shi
        CHECK(d.list().size() >= 3);
        const std::string wanted = d.list().at(at);
        CHECK(d.typist->key(mark).commit_text == wanted);
    }
}

void test_wubi() {
    Desk d("semicolon_quote", R"(, "languages": {"zh_hans": {"methods": ["wubi", "full"]}})");
    CHECK(zhiyi::mac::dispatch_switch_input_mode(d.mgr(), d.typist->id(), cxxime::InputMode::WUBI).ime_status.input_mode ==
          cxxime::InputMode::WUBI);
    d.typist->refresh();
    for (const auto& [mark, at] : {std::pair<std::uint32_t, std::size_t>{VK_OEM_1, 1}, {VK_OEM_7, 2}}) {
        d.type("g");
        CHECK(d.list().size() >= 3);
        const std::string wanted = d.list().at(at);
        CHECK(d.typist->key(mark).commit_text == wanted);
        CHECK(!d.now().composing);
    }
}

// ---- Other windows ----

void test_the_expanded_panel() {
    Desk tapped("shift"), numbered("shift");
    for (Desk* d : {&tapped, &numbered}) {
        d->type("shi");
        const auto step = [&](cxxime::ExpandedPanelAction action) {
            return zhiyi::mac::dispatch_expanded_panel(d->mgr(), d->typist->id(), action, true,
                                                       static_cast<std::uint32_t>(d->list().size()), true);
        };
        CHECK(step(cxxime::ExpandedPanelAction::kOpen).status == cxxime::IPCStatus::OK);
    }
    tapped.tap(VK_LSHIFT, kShift);
    numbered.typist->key('2');
    same("the open panel", tapped.typist->committed(), numbered.typist->committed());
    CHECK(!tapped.typist->committed().empty());
}

void test_the_words_of_word_editing() {
    for (const Modifier& keys : kModifiers) {
        for (const bool third : {false, true}) {
            Desk tapped(keys.setting), numbered(keys.setting);
            for (Desk* d : {&tapped, &numbered}) {
                d->type("nihaoshijie");
                d->typist->key(VK_UP);
                CHECK(d->now().mixed && d->now().mixed->text == "你好世界");
            }
            const std::string sentence = tapped.now().mixed->text;
            tapped.typist->key(VK_DOWN);
            numbered.typist->key(VK_DOWN);
            CHECK(tapped.list().size() >= 3);
            tapped.tap(third ? keys.third : keys.second, keys.flag);
            numbered.typist->key(third ? '3' : '2');
            tapped.typist->refresh();
            numbered.typist->refresh();
            same("the word list", tapped.state(), numbered.state());
            CHECK(tapped.now().preedit != sentence && tapped.chinese());
        }
    }
    // Held, or with a shortcut, the list stays as it is.
    Desk d("shift", "", 100);
    d.type("nihaoshijie");
    d.typist->key(VK_UP);
    d.typist->key(VK_DOWN);
    const std::string before = d.state();
    d.typist->send(VK_LSHIFT, kShift, false);
    zhiyi::mac::dispatch_note_shortcut(d.mgr(), d.typist->id());
    d.typist->send(VK_LSHIFT, 0, true);
    d.typist->refresh();
    same("the list after a shortcut", d.state(), before);
    CHECK(d.chinese());
}

void test_zhuyin() {
    const std::string settings = R"(, "languages": {"order": ["zh_hant", "zh_hans", "en"], "cycle": ["zh_hant", "zh_hans", "en"],
        "zh_hant": {"methods": ["zhuyin"],
        "input_style": "zhuyin", "variant": "tw"}}, "methods": {"zh_hant": {"zhuyin": {"layout": "dachen"}}})";
    Desk tapped("shift", settings), numbered("shift", settings), marks("semicolon_quote", settings);
    for (Desk* d : {&tapped, &numbered}) {
        d->language(cxxime::LanguageCommand::kTraditional);
        CHECK(d->now().ime_status.zhuyin());
        d->type("su3");  // ㄋㄧˇ
        CHECK(d->now().composing);
        d->typist->key(VK_DOWN);
        CHECK(d->list().size() >= 3);
    }
    tapped.tap(VK_LSHIFT, kShift);
    numbered.typist->key('2');
    same("the zhuyin window", tapped.state(), numbered.state());
    // ; is ㄤ, whatever the setting says.
    marks.language(cxxime::LanguageCommand::kTraditional);
    marks.type("w;");
    CHECK(marks.now().composing && marks.typist->committed().empty());
}

void test_english() {
    Desk d("shift", R"(, "ascii_composer": {"switch_key": {"Shift_L": "noop", "Shift_R": "noop"}})");
    zhiyi::mac::dispatch_set_input_style(d.mgr(), d.typist->id(), 3);  // word completion
    d.language(cxxime::LanguageCommand::kEnglish);
    d.type("hel");
    const std::string before = d.typist->committed();
    CHECK(d.tap(VK_LSHIFT, kShift).commit_text.empty());
    CHECK(d.typist->committed() == before);
}

}  // namespace

int main() {
    const int skipped = init_world_tests("zhiyi-select-keys");
    if (skipped != 0) return skipped;
    test_support::start_watchdog(840, "mac_core_select_keys_test");
    const std::vector<std::pair<const char*, void (*)()>> tests = {
        {"a tapped modifier is the number", test_a_tapped_modifier_is_the_number},
        {"a candidate that is not there", test_a_candidate_that_is_not_there},
        {"what is no tap", test_what_is_no_tap},
        {"where the modifiers keep their work", test_where_the_modifiers_keep_their_work},
        {"; and '", test_semicolon_and_quote},
        {"; of a shuangpin scheme", test_semicolon_of_a_shuangpin_scheme},
        {"wubi", test_wubi},
        {"the expanded panel", test_the_expanded_panel},
        {"the words of word editing", test_the_words_of_word_editing},
        {"zhuyin", test_zhuyin},
        {"English", test_english},
    };
    for (const auto& [name, test] : tests) {
        const int before = test_support::failures();
        test();
        std::printf("%s: %s\n", test_support::failures() == before ? "ok" : "FAILED", name);
        std::fflush(stdout);
    }
    test_support::remove_tree(root());
    std::printf("%d failure(s)\n", test_support::failures().load());
    return test_support::failures() == 0 ? 0 : 1;
}
