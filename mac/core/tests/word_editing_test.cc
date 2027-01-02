// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Windows 1.9.4 through the dispatch the shell calls, over the real dictionaries:
//
//   - only one word of a sentence is changed (issue #103): when Up begins it, what every key does, how it
//     ends, what the program gets on a switch, what is learned;
//   - zhuyin by word, and every ending of a zhuyin sentence commits what is shown (issue #113);
//   - a switch between the two Chinese languages keeps what was typed;
//   - another method chosen puts in what was typed, for a shell that asks for it (issue #115);
//   - Traditional's shuangpin has a scheme of its own;
//   - macOS only: a reload of the dictionaries and new settings while a sentence is open.
//
// The tests are tables of keys: "nihaoshijie Up Down 2" types the letters and presses the named keys. What
// is on screen is written as one line, see Desk::shown.

#include <algorithm>
#include <cstdio>
#include <functional>
#include <map>
#include <memory>
#include <sstream>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include <zhiyi/unicode.h>

#include "watchdog.h"
#include "world_support.h"

namespace {

using namespace world_support;
using zhiyi::mac::KeyDispatchOutput;

constexpr std::uint64_t kOldShell =
    kMacCapabilities | cxxime::kClientCapabilityCandidateRefresh | cxxime::kClientCapabilityVoiceInput |
    cxxime::kClientCapabilityVoiceKey | cxxime::kClientCapabilityAuxCode | cxxime::kClientCapabilityLongContext |
    cxxime::kClientCapabilityExpandedPanel | cxxime::kClientCapabilityCompositionOnly |
    cxxime::kClientCapabilityLongText;
constexpr std::uint64_t kShell = kOldShell | cxxime::kClientCapabilityWordEditing;
constexpr std::uint64_t kMethodShell = kShell | cxxime::kClientCapabilityMethodCommit;

struct Key {
    std::uint32_t vk = 0;
    std::uint32_t modifiers = 0;
};

const std::map<std::string, Key>& named_keys() {
    constexpr std::uint32_t kShift = cxxime::kKeyModifierShift, kCtrl = cxxime::kKeyModifierControl;
    static const std::map<std::string, Key> keys = {
        {"Up", {VK_UP}}, {"Down", {VK_DOWN}}, {"Left", {VK_LEFT}}, {"Right", {VK_RIGHT}}, {"Home", {VK_HOME}},
        {"End", {VK_END}}, {"Space", {VK_SPACE}}, {"Enter", {VK_RETURN}}, {"Esc", {VK_ESCAPE}}, {"Back", {VK_BACK}},
        {"Delete", {VK_DELETE}}, {"Tab", {VK_TAB}}, {"PageUp", {VK_PRIOR}}, {"PageDown", {VK_NEXT}},
        {"Shift+Tab", {VK_TAB, kShift}}, {"Shift+Enter", {VK_RETURN, kShift}}, {"Shift+Up", {VK_UP, kShift}},
        {"Ctrl+Up", {VK_UP, kCtrl}}, {"Alt+Up", {VK_UP, cxxime::kKeyModifierAlt}}, {"Ctrl+Left", {VK_LEFT, kCtrl}},
        {"Ctrl+c", {'C', kCtrl}}, {"Ctrl+.", {VK_OEM_PERIOD, kCtrl}}, {"Shift+,", {VK_OEM_COMMA, kShift}},
        {"Shift+Space", {VK_SPACE, kShift}},
        {"Caps", {VK_CAPITAL, cxxime::kKeyModifierCapsLock}}, {"Voice", {cxxime::kVoiceKeyPress}}};
    return keys;
}

std::uint32_t vk_of_mark(char c) {
    switch (c) {
        case ',': return VK_OEM_COMMA;
        case '.': return VK_OEM_PERIOD;
        case '/': return VK_OEM_2;
        case ';': return VK_OEM_1;
        case '-': return VK_OEM_MINUS;
        case '=': return VK_OEM_PLUS;
        case '\'': return VK_OEM_7;
        case '_': return VK_SPACE;  // zhuyin's first tone
        default: return vk_for(c);
    }
}

struct Setup {
    std::uint64_t shell = kShell;
    std::string json;       // settings over data/default.json
    bool learning = false;  // off: every table starts from the same order of candidates
    bool private_box = false;
};

class Desk {
public:
    explicit Desk(const Setup& setup = {}) {
        WorldOptions options;
        options.tweak = [&](cxxime::Config& config) {
            config.voice_enable = true;
            if (!setup.json.empty()) CHECK(config.load_json(setup.json));
            config.candidate_learning = setup.learning;
        };
        world = std::make_unique<World>(options);
        world->mgr().set_mixed_model({[](const cxxime::Config&) { return true; }, [] { return true; },
                                      [this](const UniQueue::Options&, UniQueue::Priority, cxxime::uni::Lora,
                                             cxxime::uni::Prompt, int, int,
                                             std::function<void(cxxime::uni::Written)>) -> UniQueue::Ticket {
                                          return ++asked;
                                      },
                                      [](UniQueue::Ticket) {}});
        world->mgr().wait_for_resource_warm_up();
        typist = std::make_unique<Typist>(world->mgr(), setup.shell);
        zhiyi::mac::dispatch_set_context(world->mgr(), id(), "",
                                         cxxime::kContextTextRead | cxxime::kContextNewInputBox |
                                             (setup.private_box ? cxxime::kContextPrivate : 0));
    }

    SessionManager& mgr() { return world->mgr(); }
    std::uint32_t id() const { return typist->id(); }
    const KeyDispatchOutput& now() const { return typist->last(); }

    KeyDispatchOutput press(const Key& key) { return typist->key(key.vk, key.modifiers); }

    // The keys of `script`; one that is not a name is typed letter by letter. "pick:X" presses the digit of X in
    // the list, which it opens and pages. "hold:K" presses K without letting it go, "up:K" lets it go.
    void run(const std::string& script) {
        std::istringstream words(script);
        for (std::string word; words >> word;) {
            const auto named = named_keys().find(word);
            if (named != named_keys().end()) press(named->second);
            else if (word.rfind("pick:", 0) == 0) pick(word.substr(5));
            else if (word.rfind("hold:", 0) == 0) send(word.substr(5), false);
            else if (word.rfind("up:", 0) == 0) send(word.substr(3), true);
            else type(word);
        }
    }

    KeyDispatchOutput send(const std::string& name, bool up) {
        const Key key = named_keys().at(name);
        return typist->send(key.vk, key.modifiers, up);
    }

    void type(const std::string& keys) {
        for (const char c : keys) {
            const bool capital = c >= 'A' && c <= 'Z';
            press({capital ? static_cast<std::uint32_t>(c) : vk_of_mark(c), capital ? cxxime::kKeyModifierShift : 0});
        }
    }

    void pick(const std::string& text) {
        // The words of an unopened list are told too (composition_only), but a digit does not pick from them.
        if (list().empty() || now().presentation.composition_only) press({VK_DOWN});
        for (int page = 0; page < 12; ++page) {
            const std::vector<std::string> words = list();
            const auto at = std::find(words.begin(), words.end(), text);
            if (at != words.end()) {
                press({static_cast<std::uint32_t>('1' + (at - words.begin()))});
                return;
            }
            press({VK_NEXT});
        }
        std::printf("  not in the list: %s\n", text.c_str());
        CHECK(!"the word to pick is in the list");
    }

    std::vector<std::string> list() const {
        std::vector<std::string> texts;
        for (const auto& item : now().presentation.candidates.items) texts.push_back(item.text);
        return texts;
    }

    // While words are edited: the sentence with the marked word in brackets, "+" with a list open, "~letters"
    // with the caret while they are changed. In ordinary typing the text typed, without syllable marks, after ">".
    // "" when nothing is composed.
    std::string shown() const {
        const KeyDispatchOutput& out = now();
        if (!out.composing) return {};
        if (!out.mixed) return ">" + zhiyi::platform::utf16_to_utf8(out.presentation.logical_preedit.text);
        const cxxime::MixedView& view = *out.mixed;
        std::string line = view.text;
        if (view.focus.end > view.focus.begin) {
            line.insert(view.focus.end, "]");
            line.insert(view.focus.begin, "[");
        }
        if (!out.presentation.candidates.items.empty() && !out.presentation.composition_only) line += "+";
        if (view.hint == cxxime::MixedView::Hint::kCorrecting) {
            std::string keys = view.keys;
            if (view.keys_caret <= keys.size()) keys.insert(view.keys_caret, "|");
            line += "~" + keys;
        }
        return line;
    }

    // What went in since the last call.
    std::string committed() {
        const std::string fresh = typist->committed().substr(seen_);
        seen_ = typist->committed().size();
        return fresh;
    }

    void clear() {
        zhiyi::mac::dispatch_clear_composition(mgr(), id());
        typist->refresh();
        CHECK(!now().composing);
        committed();
    }

    KeyDispatchOutput tap_shift() {
        typist->send(VK_LSHIFT, cxxime::kKeyModifierShift, false);
        return typist->send(VK_LSHIFT, 0, true);
    }
    KeyDispatchOutput language(cxxime::LanguageCommand to) {
        KeyDispatchOutput out = zhiyi::mac::dispatch_set_language(mgr(), id(), to);
        typist->refresh();
        return out;
    }

    // The learning files, without the header and the times.
    std::string learned() {
        CHECK(mgr().save_candidate_preferences(true));
        std::string all;
        for (const char* name : {"learning_pinyin.tsv", "learning_pinyin_hant.tsv", "user_pinyin.tsv",
                                 "user_pinyin_hant.tsv"}) {
            std::istringstream rows(read_file(world->user_dir() + "/" + name));
            for (std::string row; std::getline(rows, row);) {
                if (!row.empty() && row[0] != '#') all += std::string(name) + ": " + row + "\n";
            }
        }
        return all;
    }

    int asked = 0;  // questions to 高级模型
    std::unique_ptr<World> world;
    std::unique_ptr<Typist> typist;

private:
    std::size_t seen_ = 0;
};

#define CHECK_TEXT(actual, expected)                                                              \
    do {                                                                                          \
        const std::string actual_text = (actual);                                                 \
        if (actual_text != (expected)) std::printf("  got [%s]\n", actual_text.c_str());          \
        CHECK(actual_text == (expected));                                                         \
    } while (0)

struct Row {
    const char* keys;
    const char* shown;
    const char* committed;
};

void check_rows(Desk& d, const std::vector<Row>& rows) {
    for (const Row& row : rows) {
        d.run(row.keys);
        const std::string shown = d.shown(), committed = d.committed();
        if (shown != row.shown || committed != row.committed) {
            std::printf("  %s: shown [%s], not [%s]; committed [%s], not [%s]\n", row.keys, shown.c_str(), row.shown,
                        committed.c_str(), row.committed);
            CHECK(!"a row of the table");
        }
        d.clear();
    }
}

// ---- 1. When it begins ----

void test_up_on_the_first_candidate() {
    Desk d;
    d.run("nihaoshijie");
    CHECK_TEXT(d.shown(), ">nihaoshijie");
    CHECK(!d.now().presentation.sentence && !d.now().mixed);
    const std::uint64_t revision = d.now().candidate_revision;
    const KeyDispatchOutput up = d.press({VK_UP});
    CHECK(up.status == cxxime::IPCStatus::OK && up.eaten && up.key_handled && up.composing);
    CHECK_TEXT(d.shown(), "你好[世界]");
    // What the shell draws from: the sentence in the marked text, the marked word its focus, no candidates.
    CHECK(up.presentation.sentence);
    CHECK_TEXT(up.preedit, "你好世界");
    for (const auto* text : {&up.presentation.display_preedit, &up.presentation.logical_preedit}) {
        CHECK(text->text.size() == 4 && text->focused_start == 2 && text->focused_end == 4);
    }
    CHECK(up.presentation.candidates.items.empty());
    CHECK(up.candidate_revision > revision);
    CHECK(up.mixed && up.mixed->candidate_revision == up.candidate_revision);
    if (up.mixed) {
        CHECK_TEXT(up.mixed->keys, "nihaoshijie");
        CHECK(up.mixed->groups.size() == 2 && up.mixed->fixed.empty() && up.mixed->trouble.empty());
        CHECK(up.mixed->hint == cxxime::MixedView::Hint::kConverted);
        CHECK(up.mixed->notice == cxxime::MixedView::Notice::kNone);
        CHECK(up.mixed->focused_keys.begin == 5 && up.mixed->focused_keys.end == 11);
    }
    CHECK(!up.ime_status.mixed_typing());
    // A refresh, as after a model's answer, changes nothing.
    const KeyDispatchOutput again = zhiyi::mac::dispatch_refresh_candidates(d.mgr(), d.id());
    CHECK(again.candidate_revision == up.candidate_revision && again.preedit == up.preedit && again.presentation.sentence);
    CHECK(d.asked == 0);
}

void test_where_it_is_not_offered() {
    {
        Desk old({kOldShell, "", false, false});
        old.run("nihaoshijie Up");
        CHECK_TEXT(old.shown(), ">nihaoshijie");
        CHECK(!old.now().presentation.sentence);
    }
    Desk d;
    CHECK(!d.press({VK_UP}).eaten);  // nothing typed: the program's
    for (const char* keys : {"nihao Shift+Up", "nihao Ctrl+Up", "nihao Alt+Up",
                             "nihao Down Up",          // the second candidate: to the first one only
                             "nihao PageDown Up",      // the second page
                             "nihao Down Down hold:Up hold:Up hold:Up hold:Up up:Up"}) {  // held: to the first only
        d.run(keys);
        if (d.now().mixed || d.now().presentation.sentence) std::printf("  %s: %s\n", keys, d.shown().c_str());
        CHECK(d.now().composing && !d.now().mixed && !d.now().presentation.sentence);
        d.clear();
    }
    d.run("nihao Down Down hold:Up hold:Up hold:Up up:Up Up");  // let go and pressed again
    CHECK_TEXT(d.shown(), "[你好]");
    d.clear();
    // The first press begins it; held on it does not open the letters.
    d.run("nihaoshijie hold:Up hold:Up hold:Up");
    CHECK_TEXT(d.shown(), "你好[世界]");
    d.run("up:Up Up");
    CHECK_TEXT(d.shown(), "你好[世界]~nihaoshijie|");
    d.clear();

    // English, a symbol, U and V mode.
    for (const char* keys : {"/fh Up", "uheng Up", "v123 Up"}) {
        d.run(keys);
        CHECK(!d.now().mixed && !d.now().presentation.sentence);
        d.clear();
    }
    d.language(cxxime::LanguageCommand::kEnglish);
    d.run("hel Up");
    CHECK(!d.now().mixed && !d.now().presentation.sentence);
    d.clear();
    d.language(cxxime::LanguageCommand::kSimplified);

    Desk wubi({kShell, R"({"languages": {"zh_hans": {"methods": ["wubi", "full"]}}, "engine": {"input_style": "wubi"}})",
               false, false});
    CHECK(wubi.now().ime_status.input_mode == cxxime::InputMode::WUBI);
    wubi.run("wq Up");
    CHECK(!wubi.now().mixed && !wubi.now().presentation.sentence);
}

// ---- 2. The keys ----

void test_a_marked_word() {
    Desk d;
    check_rows(d, {
        {"nihaoshijie Up Left", "[你好]世界", ""},
        {"nihaoshijie Up Left Left", "[你好]世界", ""},
        {"nihaoshijie Up Left Right", "你好[世界]", ""},
        {"nihaoshijie Up Home", "[你好]世界", ""},
        {"nihaoshijie Up Home End", ">nihaoshijie", ""},
        {"nihaoshijie Up Right", ">nihaoshijie", ""},
        {"nihaoshijie Up Right Space", "", "你好世界"},
        {"nihaoshijie Up Space", "", "你好世界"},
        {"nihaoshijie Up Enter", "", "你好世界"},
        {"nihaoshijie Up Shift+Enter", "", "nihaoshijie"},
        {"nihaoshijie Up 1", "你好[世界]", ""},
        {"nihaoshijie Up 0", "你好[世界]", ""},
        {"nihaoshijie Up ,", "", "你好世界，"},
        {"nihaoshijie Up Esc", ">nihaoshijie", ""},
        {"nihaoshijie Up Back", ">nihaoshijie", ""},
        {"nihaoshijie Up Delete", ">nihaoshijie", ""},
        {"nihaoshijie Up ma", ">nihaoshijiema", ""},
        {"nihaoshijie Up Down", "你好[世界]+", ""},
        {"nihaoshijie Up Up", "你好[世界]~nihaoshijie|", ""},
        {"nihaoshijie Up Ctrl+c", ">nihaoshijie", ""},
    });
    // The caret is where it was when Esc gives the letters back, and at the end after Right.
    d.run("nihaoshijie Left Left");
    const std::size_t inside = d.now().presentation.logical_preedit.cursor;
    CHECK(inside == 9);
    d.run("Up Esc");
    CHECK(d.now().presentation.logical_preedit.cursor == inside);
    d.run("Up Right");
    CHECK(d.now().presentation.logical_preedit.cursor == 11);
    d.clear();
    // Page Down: the ordinary candidates, their second page.
    d.run("nihaoshijie PageDown");
    const std::vector<std::string> second = d.list();
    d.clear();
    d.run("nihaoshijie Up PageDown");
    CHECK(!d.now().mixed && !second.empty() && d.list() == second);
    d.clear();
    // Shift, Control and Option alone change nothing.
    d.run("nihaoshijie Up");
    for (const std::uint32_t vk : {VK_CONTROL, VK_MENU}) d.press({vk});
    CHECK_TEXT(d.shown(), "你好[世界]");
}

void test_the_open_list() {
    Desk d;
    d.run("nihaoshijie Up Down");
    const std::vector<std::string> words = d.list();
    CHECK(words.size() >= 5 && words.front() == "世界");
    if (words.size() < 5) return;
    CHECK(d.now().presentation.candidates.highlighted == 0);
    d.clear();
    const std::string second = words[1], third = words[2];
    // A word of the whole width takes the marked one's place, a shorter one leaves the rest to be picked.
    const auto after = [](const std::string& word) {
        return zhiyi::platform::utf8_to_wide(word).size() == 2 ? "你好" + word : std::string();
    };
    CHECK(!after(second).empty());
    d.run("nihaoshijie Up Down 2");
    CHECK_TEXT(d.shown(), after(second));  // the last word picked: none is marked any more
    CHECK(d.now().presentation.sentence);
    d.run("Left");
    CHECK_TEXT(d.shown(), "你好[" + second + "]");
    d.run("Space");
    CHECK_TEXT(d.committed(), after(second));
    CHECK(!d.now().composing);

    for (const char* keys : {"nihaoshijie Up Down Down Space", "nihaoshijie Up Down Right Enter", "nihaoshijie Up Down Tab Space",
                             "nihaoshijie Up Down End Home Down Space", "nihaoshijie Up Down Tab Tab Shift+Tab Enter"}) {
        d.run(keys);
        const std::string shown = d.shown();
        if (shown != after(second)) std::printf("  %s: %s\n", keys, shown.c_str());
        CHECK(shown == after(second));
        d.clear();
    }
    check_rows(d, {
        {"nihaoshijie Up Down Esc", "你好[世界]", ""},
        {"nihaoshijie Up Down Back", "你好[世界]", ""},
        {"nihaoshijie Up Down Up", "你好[世界]", ""},
        {"nihaoshijie Up Down Down ,", "", "你好世界，"},  // highlighted only: not taken
        {"nihaoshijie Up Down ma", ">nihaoshijiema", ""},
        {"nihaoshijie Up Down Shift+Enter", "", "nihaoshijie"},
        {"nihaoshijie Up Home pick:你", "你[好]世界+", ""},  // its rest is listed
        {"nihaoshijie Up Home pick:你 Esc", "[你好]世界+", ""},  // Esc takes the last step back
        {"nihaoshijie Up Home pick:你 Esc Esc", "[你好]世界", ""},
    });
    // Page Down and the page keys turn its pages.
    d.run("nihaoshijie Up Down");
    d.run("PageDown");
    const std::vector<std::string> later = d.list();
    CHECK(d.now().mixed && !later.empty() && later != words);
    d.run("PageUp");
    CHECK(d.list() == words);
    d.run("=");
    CHECK(d.list() == later);
    d.run("-");
    CHECK(d.list() == words);
    d.clear();

    // A click names the page it was made on.
    d.run("nihaoshijie Up Down");
    const std::uint64_t revision = d.now().candidate_revision;
    KeyDispatchOutput out = zhiyi::mac::dispatch_select_candidate(d.mgr(), d.id(), 1, revision + 1);
    CHECK(out.status == cxxime::IPCStatus::ERR_STALE_CANDIDATE);
    out = zhiyi::mac::dispatch_select_candidate(d.mgr(), d.id(), 1, revision);
    CHECK(out.status == cxxime::IPCStatus::OK && out.commit_text.empty() && out.presentation.sentence);
    CHECK_TEXT(out.preedit, after(second));
    CHECK(d.asked == 0);
}

void test_the_letters_of_a_word() {
    Desk d;
    check_rows(d, {
        {"nihaoshijie Up Up Back Back Back", "你好[世界]~nihaoshi|", ""},
        {"nihaoshijie Up Up Back Back Back Esc", "你好[世界]", ""},
        {"nihaoshijie Up Up Home Delete z", "[你好]世界~z|ihaoshijie", ""},
        {"nihaoshijie Up Up 5 Space , Up", "你好[世界]~nihaoshijie|", ""},
        {"nihaoshijie Up Up Back Back Back Back Back Back women Enter", "你好[我们]", ""},
        {"nihaoshijie Up Up Back Back Back Back Back Back women Tab", "你好[我们]", ""},
        {"nihaoshijie Up Up Back Back Back Back Back Back women Down", "你好[我们]", ""},
        {"nihaoshijie Up Up Back Back Back Back Back Back women Enter Enter", "", "你好我们"},
        {"nihaoshijie Up Up Back Back Back Back Back Back women Enter Esc", ">nihaowomen", ""},
        {"nihaoshijie Up Up Shift+Enter", "", "nihaoshijie"},
    });
    // All of them deleted: it is over. Backspace held on does not reach the program's text.
    d.run("ni Up Up Back");
    CHECK(d.now().composing);
    CHECK(!d.send("Back", false).composing);
    const KeyDispatchOutput held = d.send("Back", false);
    CHECK(held.eaten && !held.composing);
    d.send("Back", true);
    CHECK(!d.press({VK_BACK}).eaten);
    d.committed();
    // Only a separator left: nothing goes in.
    check_rows(d, {{"ni Up Up ' Left Back Back Enter", "", ""}, {"nihao Space", "", "你好"}});
    CHECK(d.asked == 0);
}

// ---- 3. After it ----

void test_a_changed_sentence() {
    Desk d;
    check_rows(d, {
        // Letters go on behind it, as after a part that was picked.
        {"nihaoshijie Up pick:视界 Right", ">你好视界", ""},
        {"nihaoshijie Up pick:视界 Right women", ">你好视界women", ""},
        {"nihaoshijie Up pick:视界 women Space", "", "你好视界我们"},
        {"nihaoshijie Up pick:视界 Space", "", "你好视界"},
        {"nihaoshijie Up pick:视界 End Space", "", "你好视界"},
        {"nihaoshijie Up pick:视界 End Enter", "", "你好视界"},
        {"nihaoshijie Up pick:视界 ,", "", "你好视界，"},
        {"nihaoshijie Up pick:视界 End ,", "", "你好视界，"},
        // Backspace: the last part is letters again.
        {"nihaoshijie Up pick:视界 End Back", ">你好shijie", ""},
        // The keys that move in a list have none.
        {"nihaoshijie Up pick:视界 End Tab", ">你好视界", ""},
        {"nihaoshijie Up pick:视界 End Down", ">你好视界", ""},
        {"nihaoshijie Up pick:视界 End PageDown", ">你好视界", ""},
        // Up: its words again.
        {"nihaoshijie Up pick:视界 End Up", "你好[视界]", ""},
        {"nihaoshijie Up pick:视界 End Up Left pick:拟好 Space", "", "拟好视界"},
        {"nihaoshijie Up pick:视界 Esc", ">nihaoshijie", ""},
        {"nihaoshijie Up pick:视界 Shift+Enter", "", "nihaoshijie"},
    });
    // The word picked is still marked as such (the solid line) when it begins again.
    d.run("nihaoshijie Up pick:视界 End Up");
    CHECK(d.now().mixed && std::any_of(d.now().mixed->fixed.begin(), d.now().mixed->fixed.end(),
                                       [](const cxxime::MixedView::Span& span) { return span.begin == 6 && span.end == 12; }));
    CHECK(d.asked == 0);
}

void test_what_a_switch_commits() {
    using Language = cxxime::LanguageCommand;
    struct Ending {
        const char* name;
        std::function<KeyDispatchOutput(Desk&)> end;
        std::function<void(Desk&)> back;
    };
    const auto simplified = [](Desk& d) { d.language(Language::kSimplified); };
    const std::vector<Ending> endings = {
        {"Shift", [](Desk& d) { return d.tap_shift(); }, simplified},
        {"SET_LANGUAGE", [](Desk& d) { return d.language(Language::kEnglish); }, simplified},
        {"SET_LANGUAGE next", [](Desk& d) { return d.language(Language::kNext); }, simplified},
        {"SET_CHINESE_MODE",
         [](Desk& d) { return zhiyi::mac::dispatch_set_chinese_mode(d.mgr(), d.id(), false); }, simplified},
        {"COMMIT", [](Desk& d) { return zhiyi::mac::dispatch_commit_composition(d.mgr(), d.id()); }, {}},
        {"voice", [](Desk& d) { return d.send("Voice", false); }, {}},
        {"Caps Lock", [](Desk& d) { return d.send("Caps", false); },
         [](Desk& d) { zhiyi::mac::dispatch_sync_caps_lock(d.mgr(), d.id(), false); }},
        {"English style (Ctrl+;)", [](Desk& d) { return d.press({VK_OEM_1, cxxime::kKeyModifierControl}); },
         [](Desk& d) { zhiyi::mac::dispatch_switch_input_mode(d.mgr(), d.id(), cxxime::InputMode::PINYIN); }},
    };
    for (const char* shift : {"code", "clear"}) {
        Desk d({kShell, std::string(R"({"languages": {"zh_hans": {"methods": ["full", "wubi"]}}, "ascii_composer": )") +
                            R"({"switch_key": {"Caps_Lock": "clear", "Shift_L": ")" + shift + "\"}}}", false, false});
        for (const auto& [keys, text] : std::vector<std::pair<const char*, const char*>>{
                 {"nihaoshijie Up", "你好世界"},
                 {"nihaoshijie Up Left Down", "你好世界"},
                 {"nihaoshijie Up pick:视界", "你好视界"},
                 {"nihaoshijie Up pick:视界 Up", "你好视界"}}) {
            for (const Ending& ending : endings) {
                d.run(keys);
                CHECK(d.now().presentation.sentence);
                d.committed();
                const KeyDispatchOutput out = ending.end(d);
                if (out.commit_text != text || out.composing) {
                    std::printf("  %s, Shift %s, %s: [%s]\n", ending.name, shift, keys, out.commit_text.c_str());
                }
                CHECK(out.commit_text == text && !out.composing && !out.mixed);
                d.typist->refresh();
                CHECK(!d.now().composing);
                if (ending.back) ending.back(d);
                d.typist->refresh();
                CHECK(d.now().ime_status.chinese_mode() && d.now().ime_status.input_mode == cxxime::InputMode::PINYIN);
                d.clear();
            }
        }
        // The language it is in already: nothing ends.
        d.run("nihaoshijie Up");
        CHECK(d.language(Language::kSimplified).commit_text.empty());
        CHECK_TEXT(d.shown(), "你好[世界]");
    }
}

void test_what_leaves_it_open_or_drops_it() {
    Desk d({kShell, R"({"shortcuts": {"punct_toggle": "Ctrl+."}})"});  // no default since 1.9.5
    d.run("nihaoshijie Up");
    zhiyi::mac::dispatch_toggle_shape(d.mgr(), d.id());
    zhiyi::mac::dispatch_toggle_shape(d.mgr(), d.id());
    zhiyi::mac::dispatch_toggle_punct(d.mgr(), d.id());
    d.run("Ctrl+.");
    CHECK(d.now().ime_status.chinese_punct());
    d.typist->refresh();
    CHECK_TEXT(d.shown(), "你好[世界]");
    // The menu's switches have no text in their answer: the composition is there again, then as ever.
    zhiyi::mac::dispatch_set_input_style(d.mgr(), d.id(), 0);
    d.typist->refresh();
    CHECK_TEXT(d.shown(), ">nihaoshijie");
    CHECK(d.committed().empty());
    for (const bool focus : {true, false}) {
        d.run("Up");
        CHECK_TEXT(d.shown(), "你好[世界]");
        const KeyDispatchOutput out = focus ? zhiyi::mac::dispatch_focus_out(d.mgr(), d.id())
                                            : zhiyi::mac::dispatch_clear_composition(d.mgr(), d.id());
        CHECK(!out.composing && !out.mixed && out.commit_text.empty());
        d.typist->refresh();
        CHECK(!d.now().composing);
        d.run("nihaoshijie");
        CHECK_TEXT(d.shown(), ">nihaoshijie");
    }
}

// macOS: keys are not held back while the dictionaries are read again or the settings change. An open
// sentence stays, and its end finds the new runtime.
void test_a_reload_under_an_open_sentence() {
    Desk d;
    for (const bool reload : {true, false}) {
        for (const auto& [end, text] : std::vector<std::pair<const char*, const char*>>{
                 {"Space", "你好视界"}, {"End women Space", "你好视界我们"}, {"End Up Left pick:拟好 Space", "拟好视界"}}) {
            d.run("nihaoshijie Up pick:视界");
            const std::uint64_t revision = d.now().candidate_revision;
            std::thread other([&] {
                if (reload) {
                    CHECK(d.mgr().reload_dictionaries() == cxxime::IPCStatus::OK);
                } else {
                    auto next = std::make_shared<cxxime::Config>(*d.world->config());
                    next->page_size = 6;
                    CHECK(d.mgr().apply_config(next));
                }
            });
            other.join();
            d.typist->refresh();
            CHECK_TEXT(d.shown(), "你好视界");
            CHECK(d.now().presentation.sentence && d.now().candidate_revision >= revision);
            d.run(end);
            CHECK_TEXT(d.committed(), text);
            CHECK(!d.now().composing);
        }
        // Begun, reloaded and given back as it was.
        d.run("nihaoshijie Up");
        CHECK(d.mgr().reload_dictionaries() == cxxime::IPCStatus::OK);
        d.run("Right");
        CHECK_TEXT(d.shown(), ">nihaoshijie");
        CHECK(!d.list().empty() && d.list().front() == "你好世界");
        d.clear();
    }
}

// ---- 4. What is learned ----

void test_what_is_learned() {
    const auto after = [](const std::string& keys, bool learning, bool private_box, int rounds = 2) {
        Desk d({kShell, "", learning, private_box});
        for (int i = 0; i < rounds; ++i) d.run(keys);
        CHECK(!d.now().composing);
        return d.learned();
    };
    // The same words picked one after another in ordinary typing,
    // but for the ranking score: a word listed by itself has one, the start of a longer input has not.
    const auto words = [](const std::string& rows) {
        std::string kept;
        std::istringstream lines(rows);
        for (std::string row; std::getline(lines, row);) {
            std::size_t end = 0;
            for (int tab = 0; tab < 7 && end != std::string::npos; ++tab) end = row.find('\t', end + (tab > 0));
            kept += row.substr(0, end) + "\n";
        }
        return kept;
    };
    // What the first round taught would lead a second, which then changes nothing: one round.
    const std::string picked = after("nihaoshijie Up Home pick:拟好 pick:视界 Space", true, false, 1);
    const std::string typed = after("nihaoshijie pick:拟好 pick:视界", true, false, 1);
    CHECK(picked.find("拟好\tnihao") != std::string::npos && picked.find("视界\tshijie") != std::string::npos);
    if (words(picked) != words(typed) || picked.empty()) std::printf("  word editing:\n%s  typing:\n%s", picked.c_str(), typed.c_str());
    CHECK(!picked.empty() && words(picked) == words(typed));
    // Nothing changed: as without Up.
    CHECK(after("nihaoshijie Up Space", true, false) == after("nihaoshijie Space", true, false));
    CHECK(after("nihaoshijie Up Home pick:拟好 pick:视界 Space", true, true).empty());
    CHECK(after("nihaoshijie Up Home pick:拟好 pick:视界 Space", false, false).empty());
}

// ---- 5. English in the sentence, the other methods ----

void test_english_in_the_sentence() {
    Desk d;
    // Capitals typed for a word stay as typed; the letters given back are small again.
    check_rows(d, {
        {"nihaoshijie Up Up Back Back Back Back Back Back APP Enter Space", "", "你好 APP"},
        {"nihaoshijie Up Up Back Back Back Back Back Back APP Enter Esc", ">nihaoapp", ""},
    });
}

const char* const kHant =
    R"({"languages": {"order": ["zh_hans", "zh_hant", "en"], "cycle": ["zh_hans", "zh_hant", "en"], "zh_hans": {"methods": ["full", "shuangpin"]},
        "zh_hant": {"methods": ["full", "shuangpin", "zhuyin", "jyutping"], "input_style": "full", "variant": "tw"}},
        "ascii_composer": {"switch_key": {"Shift_L": "code", "Caps_Lock": "code"}}, "methods": {"zh_hans": {"shuangpin": {"shuangpin_scheme": "xiaohe_shuangpin"}},
                    "zh_hant": {"shuangpin": {"shuangpin_scheme": "microsoft_shuangpin"}}}})";

void test_traditional_and_jyutping() {
    Desk d({kShell, kHant, false, false});
    d.language(cxxime::LanguageCommand::kTraditional);
    CHECK(d.now().ime_status.traditional());
    d.run("zhongguotoufa Up");
    CHECK_TEXT(d.shown(), "中國[頭髮]");
    d.run("Left Down");
    CHECK(!d.list().empty() && d.list().front() == "中國");
    d.run("Esc Space");
    CHECK_TEXT(d.committed(), "中國頭髮");

    CHECK(zhiyi::mac::dispatch_set_input_style(d.mgr(), d.id(), 16).ime_status.jyutping());
    d.run("neihousaigaai Up");
    CHECK_TEXT(d.shown(), "你好[世界]");
    d.run("Enter");
    CHECK_TEXT(d.committed(), "你好世界");
}

// ---- 6. Two Chinese languages ----

void test_a_switch_between_the_chinese_languages_keeps_the_text() {
    using Language = cxxime::LanguageCommand;
    Desk d({kShell, kHant, false, false});
    d.language(Language::kSimplified);
    for (const bool by_key : {true, false}) {
        // Letters not converted go in as they are; a sentence that was edited, as shown.
        for (const auto& [keys, text] : std::vector<std::pair<const char*, const char*>>{
                 {"nihao", "nihao"}, {"nihaoshijie Up", "你好世界"}, {"nihaoshijie Up pick:视界 Right", "你好视界"}}) {
            d.run(keys);
            d.committed();
            const KeyDispatchOutput out = by_key ? d.tap_shift() : d.language(Language::kTraditional);
            if (out.commit_text != text) std::printf("  %s: [%s]\n", keys, out.commit_text.c_str());
            CHECK(out.commit_text == text && !out.composing);
            CHECK(zhiyi::mac::dispatch_get_status(d.mgr(), d.id()).ime_status.traditional());
            // And back, from Traditional.
            d.typist->refresh();
            d.run("toufa");
            CHECK(!d.list().empty() && d.list().front() == "頭髮");
            CHECK_TEXT(d.language(Language::kSimplified).commit_text, "toufa");
            d.typist->refresh();
            d.committed();
        }
    }
}

void test_traditional_shuangpin_has_its_own_scheme() {
    using Language = cxxime::LanguageCommand;
    // 小孩 is xnhd in Xiaohe and xchl in Microsoft's.
    const auto first = [](Desk& d, const char* keys) {
        d.run(keys);
        const std::string text = d.list().empty() ? std::string() : d.list().front();
        d.clear();
        return text;
    };
    Desk d({kShell, kHant, false, false});
    const auto to = [&](Language language) {
        d.language(language);
        zhiyi::mac::dispatch_set_input_style(d.mgr(), d.id(), 4);
        d.typist->refresh();
    };
    for (int round = 0; round < 2; ++round) {
        to(Language::kSimplified);
        const auto simplified = d.now().ime_status.shuangpin_scheme();
        CHECK_TEXT(first(d, "xnhd"), "小孩");
        CHECK(first(d, "xchl") != "小孩");
        to(Language::kTraditional);
        CHECK(d.now().ime_status.shuangpin_scheme() != simplified);
        CHECK_TEXT(first(d, "xchl"), "小孩");
        CHECK(first(d, "xnhd") != "小孩");
        // Its words are edited too.
        d.run("xchlxchl Up");
        CHECK_TEXT(d.shown(), "小孩[小孩]");
        d.clear();
        // The scheme is kept over a reload, which reads it again.
        CHECK(d.mgr().reload_dictionaries() == cxxime::IPCStatus::OK);
        CHECK_TEXT(first(d, "xchl"), "小孩");
    }
    // Once read it is not read by the thread that types.
    to(Language::kSimplified);
    const std::uint64_t loads = SessionManager::resource_loads_on_this_thread();
    to(Language::kTraditional);
    first(d, "xchl");
    CHECK(SessionManager::resource_loads_on_this_thread() == loads);

    // A letter is typed while the settings give Traditional another scheme: it ends, as with Simplified's.
    d.run("xc");
    auto next = std::make_shared<cxxime::Config>(*d.world->config());
    CHECK(next->load_json(R"({"methods": {"zh_hant": {"shuangpin": {"shuangpin_scheme": "xiaohe_shuangpin"}}}})"));
    CHECK(d.mgr().apply_config(next));
    d.typist->refresh();
    CHECK(!d.now().composing);
    CHECK_TEXT(first(d, "xnhd"), "小孩");
}

// ---- 7. Zhuyin ----

std::string zhuyin_settings(const std::string& zhuyin, const std::string& more = "") {
    return R"({"languages": {"order": ["zh_hant", "zh_hans", "en"], "cycle": ["zh_hant", "zh_hans", "en"], "zh_hant": {"methods": ["zhuyin", "full"],
               "input_style": "zhuyin", "variant": "tw"}}, "methods": {"zh_hant": {"zhuyin": {"layout": "dachen")" +
           zhuyin + "}}}" + more + "}";
}

void test_zhuyin_by_word() {
    for (const char* space : {"select", "commit"}) {
        Desk d({kShell, zhuyin_settings(std::string(R"(, "space": ")") + space + "\""), false, false});
        d.language(cxxime::LanguageCommand::kTraditional);
        CHECK(d.now().ime_status.zhuyin());
        // rup_ 今, wu0_ 天, 5j/_ 中, eji6 國.
        check_rows(d, {
            {"rup_wu0_5j/_eji6", ">今天中國", ""},
            {"rup_wu0_5j/_eji6 Up", "今天[中國]", ""},
            {"rup_wu0_5j/_eji6 Up Up Up", "今天[中國]", ""},
            {"rup_wu0_5j/_eji6 Up PageUp", ">今天中國", ""},
            {"rup_wu0_5j/_eji6 Up Left", "[今天]中國", ""},
            {"rup_wu0_5j/_eji6 Up Left Left", "[今天]中國", ""},
            {"rup_wu0_5j/_eji6 Up Home Right", "今天[中國]", ""},
            {"rup_wu0_5j/_eji6 Up Right", ">今天中國", ""},
            {"rup_wu0_5j/_eji6 Up Home End", ">今天中國", ""},
            {"rup_wu0_5j/_eji6 Up Esc", ">今天中國", ""},
            {"rup_wu0_5j/_eji6 Up Esc Esc", "", ""},
            {"rup_wu0_5j/_eji6 Up Enter", "", "今天中國"},
            {"rup_wu0_5j/_eji6 Up Left Back", ">金鐘國", ""},
            {"rup_wu0_5j/_eji6 Up Left Delete", ">今天國", ""},
            {"rup_wu0_5j/_eji6 Up Down", "今天[中國]+", ""},
            {"rup_wu0_5j/_eji6 Up Left PageDown", "[今天]中國+", ""},
            {"rup_wu0_5j/_eji6 Up Left Down Esc", "[今天]中國", ""},
            {"rup_wu0_5j/_eji6 Up Left Down Right", "今天[中國]", ""},  // shut, then the key
            {"rup_wu0_5j/_eji6 Up Left Down 1", "今天[中國]", ""},      // the whole word: on to the next
            {"rup_wu0_5j/_eji6 Up Down 1", ">今天中國", ""},            // the last one
            {"rup_wu0_5j/_eji6 Up Left pick:金", "金[天]中國", ""},     // a part: the rest is marked
            {"rup_wu0_5j/_eji6 Up Left pick:金 Enter", "", "金天中國"},
            {"rup_wu0_5j/_eji6 Up Left Shift+,", "", "今天中國《"},
            {"rup_wu0 Up", "[今天]", ""},  // the syllable being typed ends first
        });
        d.run("rup_wu0_ Up _");
        if (std::string(space) == "select") CHECK_TEXT(d.shown(), "[今天]+");
        else CHECK_TEXT(d.committed(), "今天");
        d.clear();

        // The flag: whenever the sentence is not simply the first candidate, also without Up.
        d.run("rup_wu0_");
        CHECK(!d.now().presentation.sentence);
        d.run("Up");
        CHECK(d.now().presentation.sentence && d.now().presentation.logical_preedit.focused_start == 0 &&
              d.now().presentation.logical_preedit.focused_end == 2);
        CHECK(d.now().mixed && d.now().mixed->keys.empty() && d.now().mixed->hint == cxxime::MixedView::Hint::kNone);
        d.run("Esc");
        CHECK(!d.now().presentation.sentence && !d.now().mixed);
        d.run("Down");
        CHECK(d.now().presentation.sentence && !d.now().mixed);
        d.run("2");
        CHECK(d.now().composing && d.now().presentation.sentence && !d.now().mixed);
        d.clear();
    }
    // A shell without the capability: the same keys, no flag. By character there are no words.
    Desk old({kOldShell, zhuyin_settings(""), false, false});
    old.language(cxxime::LanguageCommand::kTraditional);
    old.run("rup_wu0_ Up");
    CHECK_TEXT(old.shown(), "[今天]");
    CHECK(!old.now().presentation.sentence);
    Desk by_char({kShell, zhuyin_settings(R"(, "mode": "char")"), false, false});
    by_char.language(cxxime::LanguageCommand::kTraditional);
    by_char.run("rup_ Up");
    CHECK(by_char.now().composing && !by_char.now().mixed && !by_char.now().presentation.sentence);
}

void test_every_ending_of_zhuyin_commits_what_is_shown() {
    using Language = cxxime::LanguageCommand;
    struct Ending {
        const char* name;
        std::function<KeyDispatchOutput(Desk&)> end;
        const char* mark;
    };
    const std::vector<Ending> endings = {
        {"comma", [](Desk& d) { return d.press({VK_OEM_COMMA, cxxime::kKeyModifierShift}); }, "《"},
        {"Shift+letter", [](Desk& d) { return d.press({'A', cxxime::kKeyModifierShift}); }, "A"},
        {"Shift to Simplified", [](Desk& d) { return d.tap_shift(); }, ""},
        {"SET_LANGUAGE Simplified", [](Desk& d) { return d.language(Language::kSimplified); }, ""},
        {"SET_LANGUAGE English", [](Desk& d) { return d.language(Language::kEnglish); }, ""},
        {"SET_CHINESE_MODE", [](Desk& d) { return zhiyi::mac::dispatch_set_chinese_mode(d.mgr(), d.id(), false); }, ""},
        {"COMMIT", [](Desk& d) { return zhiyi::mac::dispatch_commit_composition(d.mgr(), d.id()); }, ""},
        {"voice", [](Desk& d) { return d.send("Voice", false); }, ""},
        {"Caps Lock", [](Desk& d) { return d.send("Caps", false); }, ""},
    };
    for (const char* shift : {"code", "inline_ascii", "set_ascii_mode"}) {
        Desk d({kShell, zhuyin_settings("", std::string(R"(, "ascii_composer": {"switch_key": {"Caps_Lock": "code", "Shift_L": ")") +
                                                shift + "\"}}"), false, false});
        for (const auto& [keys, text] : std::vector<std::pair<const char*, const char*>>{
                 {"rup_wu0_", "今天"},
                 {"rup_wu", "今ㄊㄧ"},
                 {"rup_wu0_5j/_eji6 Left", "今天中國"},
                 {"rup_wu0_5j/_eji6 Up Left", "今天中國"},
                 {"rup_wu0_5j/_eji6 Up Left pick:金", "金天中國"},
                 // The highlighted word counts, unlike in pinyin: 景天 is third.
                 {"rup_wu0_5j/_eji6 Up Left Down Down Down", "景天中國"}}) {
            for (const Ending& ending : endings) {
                d.language(Language::kTraditional);
                CHECK(d.now().ime_status.zhuyin());
                d.run(keys);
                d.committed();
                const std::string expected = std::string(text) + ending.mark;
                const KeyDispatchOutput out = ending.end(d);
                if (out.commit_text != expected || out.composing) {
                    std::printf("  %s, Shift %s, %s: [%s], not [%s]\n", ending.name, shift, keys, out.commit_text.c_str(),
                                expected.c_str());
                }
                CHECK(out.commit_text == expected && !out.composing);
                zhiyi::mac::dispatch_sync_caps_lock(d.mgr(), d.id(), false);
                d.typist->refresh();
                CHECK(!d.now().composing);
            }
        }
    }
    // Caps Lock and Shift as "clear" clear it, unlike word editing in pinyin.
    Desk d({kShell, zhuyin_settings("", R"(, "ascii_composer": {"switch_key": {"Caps_Lock": "clear", "Shift_L": "clear"}})"),
            false, false});
    d.language(Language::kTraditional);
    d.run("rup_wu0_ Up");
    CHECK(d.send("Caps", false).commit_text.empty());
    zhiyi::mac::dispatch_sync_caps_lock(d.mgr(), d.id(), false);
    d.typist->refresh();
    CHECK(!d.now().composing);
    d.run("rup_wu0_ Up");
    CHECK(d.tap_shift().commit_text.empty());
}

void test_zhuyin_learns_the_words_picked() {
    const auto after = [](const std::string& keys, bool private_box) {
        Desk d({kShell, zhuyin_settings(""), true, private_box});
        d.language(cxxime::LanguageCommand::kTraditional);
        d.run(keys);
        CHECK(!d.now().composing);
        return d.learned();
    };
    for (const char* end : {"Enter", "Shift+,"}) {
        const std::string learned = after(std::string("rup_wu0_5j/_eji6 Up Left pick:金 ") + end, false);
        if (learned.find("金") == std::string::npos) std::printf("  %s:\n%s", end, learned.c_str());
        CHECK(learned.find("金") != std::string::npos);
        CHECK(learned.find("中國") == std::string::npos && learned.find("金天") == std::string::npos);  // not picked
        CHECK(after(std::string("rup_wu0_5j/_eji6 Up Left pick:金 ") + end, true).empty());
    }
}

// The dictionaries or the settings replaced while zhuyin is typed (macOS keeps the composition; since 1.9.5 the first
// keys after a method is chosen can meet it too): the syllables, the words picked, the marked word and the open list
// stay, and what is typed next goes on from them.
void test_zhuyin_stays_when_the_dictionaries_are_replaced() {
    struct Step {
        const char* before;
        const char* after;
    };
    for (const char* mode : {"", R"(, "mode": "char")"}) {
        for (const Step& step : {Step{"r", "up_"}, Step{"rup_", "wu0_ Enter"}, Step{"rup_wu0_", "5j/_eji6 Enter"},
                                 Step{"rup_wu0_5j/_eji6 Up Left", "Down Down Down Enter"},
                                 Step{"rup_wu0_5j/_eji6 Up Left Down", "Down Down Enter"},
                                 Step{"rup_wu0_5j/_eji6 Up Left Down PageDown Down", "Enter Enter"},
                                 Step{"rup_wu0_5j/_eji6 Up Left pick:金", "Enter"}}) {
            if (*mode && std::string(step.before).find(' ') != std::string::npos) continue;  // by character: no sentence
            std::string seen[2];
            for (const bool replaced : {false, true}) {
                Desk d({kShell, zhuyin_settings(mode), false, false});
                d.language(cxxime::LanguageCommand::kTraditional);
                d.mgr().wait_for_resource_warm_up();
                d.run(step.before);
                if (replaced) CHECK(d.mgr().reload_dictionaries() == cxxime::IPCStatus::OK);
                d.typist->refresh();
                std::string& all = seen[replaced];
                const auto look = [&] {
                    all += d.shown() + " " + std::to_string(d.now().presentation.candidates.highlighted) + ":";
                    for (const std::string& text : d.list()) all += " " + text;
                    all += "\n";
                };
                look();
                d.run(step.after);
                look();
                all += d.committed() + "\n";
            }
            if (seen[0] != seen[1]) {
                std::printf("  %s | %s:\n%s  with the dictionaries replaced:\n%s", step.before, step.after,
                            seen[0].c_str(), seen[1].c_str());
            }
            CHECK(seen[0] == seen[1]);
        }
    }
}

// The same for an English word, typed in English or begun with Shift+letter in Chinese (1.9.5): its page of words stays.
void test_an_english_word_stays_when_the_dictionaries_are_replaced() {
    for (const bool shift : {false, true}) {
        for (const char* turn : {"", "PageDown Down"}) {
            std::vector<std::string> seen[2];
            for (const bool replaced : {false, true}) {
                Desk d({kShell, R"({"english": {"word_mode": true}})", false, false});
                d.mgr().wait_for_resource_warm_up();
                if (!shift) d.language(cxxime::LanguageCommand::kEnglish);
                d.run(shift ? "Hel" : "hel");
                CHECK(d.now().composing);
                d.run(turn);
                if (replaced) CHECK(d.mgr().reload_dictionaries() == cxxime::IPCStatus::OK);
                d.typist->refresh();
                std::vector<std::string>& all = seen[replaced];
                const auto look = [&] {
                    all.push_back(d.shown() + " page " + std::to_string(d.now().presentation.page_current) + " at " +
                                  std::to_string(d.now().presentation.candidates.highlighted));
                    for (const std::string& text : d.list()) all.push_back(text);
                };
                look();
                d.run("l");
                look();
                d.run("PageDown PageUp Space");
                all.push_back(d.committed());
            }
            if (seen[0] != seen[1]) {
                for (const auto& one : seen) {
                    std::printf("  %s %s:", shift ? "Shift" : "English", turn);
                    for (const std::string& text : one) std::printf(" %s", text.c_str());
                    std::printf("\n");
                }
            }
            CHECK(seen[0] == seen[1] && seen[0].size() > 3);
        }
    }
}

// ---- 8. Another method is chosen while something is typed (issue #115) ----

constexpr std::uint32_t kFull = 0, kShuangpin = 4, kZhuyin = 8, kJyutping = 16;  // SET_INPUT_STYLE

// `out` put `text` in, and nothing of it stays; "" for an answer without a commit.
void check_method_commit(Desk& d, const zhiyi::mac::StatusOutput& out, const std::string& text) {
    CHECK(out.status == cxxime::IPCStatus::OK);
    CHECK_TEXT(out.committed ? out.committed->commit_text : std::string(), text);
    CHECK(out.committed.has_value() == !text.empty());
    if (out.committed) {
        CHECK(out.committed->status == cxxime::IPCStatus::OK && !out.committed->composing);
        CHECK(out.committed->presentation.candidates.items.empty());
        CHECK(out.committed->ime_status.flags == out.ime_status.flags);  // of the new method
    }
    d.typist->refresh();
    if (!text.empty()) CHECK(!d.now().composing);
}

void test_another_method_commits_what_was_typed() {
    const char* const methods = R"({"languages": {"zh_hans": {"methods": ["full", "shuangpin", "wubi"]}}})";
    Desk d({kMethodShell, methods, false, false});
    const auto style = [&](std::uint32_t bits) { return zhiyi::mac::dispatch_set_input_style(d.mgr(), d.id(), bits); };
    const auto mode = [&](cxxime::InputMode to) { return zhiyi::mac::dispatch_switch_input_mode(d.mgr(), d.id(), to); };
    // Letters as typed; a sentence that was edited, as shown.
    d.run("nihao");
    check_method_commit(d, style(kFull), "");  // the method in use
    CHECK(d.now().composing);
    check_method_commit(d, style(kShuangpin), "nihao");
    d.run("nihk");
    check_method_commit(d, style(kFull), "nihk");
    d.run("nihaoshijie Up");
    check_method_commit(d, style(kShuangpin), "你好世界");
    check_method_commit(d, style(kFull), "");  // nothing typed
    d.run("nihao");
    check_method_commit(d, mode(cxxime::InputMode::WUBI), "nihao");
    d.run("gg");
    check_method_commit(d, mode(cxxime::InputMode::WUBI), "");
    CHECK(d.now().composing);
    // The menu's way from wubi to a pinyin method takes two requests: the first has the text.
    check_method_commit(d, mode(cxxime::InputMode::PINYIN), "gg");
    check_method_commit(d, style(kShuangpin), "");
    CHECK(d.now().ime_status.input_mode == cxxime::InputMode::PINYIN);
    // What is learned from it: nothing, they are letters.
    CHECK(d.learned().find("nihao") == std::string::npos);

    // A method that is not ticked is not switched to.
    Desk two({kMethodShell, R"({"languages": {"zh_hans": {"methods": ["full", "shuangpin"]}}})", false, false});
    two.run("nihao");
    check_method_commit(two, zhiyi::mac::dispatch_switch_input_mode(two.mgr(), two.id(), cxxime::InputMode::WUBI), "");

    // The pinyin method used last is not ticked: the ticked one, not a third.
    Desk one({kMethodShell, R"({"languages": {"zh_hans": {"methods": ["wubi", "shuangpin"]}}, "engine": {"input_style": "wubi"}})",
              false, false});
    zhiyi::mac::dispatch_switch_input_mode(one.mgr(), one.id(), cxxime::InputMode::WUBI);
    one.typist->refresh();
    one.run("gg");
    const auto back = zhiyi::mac::dispatch_switch_input_mode(one.mgr(), one.id(), cxxime::InputMode::PINYIN);
    check_method_commit(one, back, "gg");
    CHECK(back.ime_status.pinyin_style() == cxxime::PinyinStyle::kShuangpin);

    // A shell without the capability gets no text; an unknown session no answer.
    Desk old({kShell, methods, false, false});
    old.run("nihao");
    CHECK(!zhiyi::mac::dispatch_set_input_style(old.mgr(), old.id(), kShuangpin).committed);
    const auto nobody = zhiyi::mac::dispatch_set_input_style(old.mgr(), 424242, kShuangpin);
    CHECK(nobody.status == cxxime::IPCStatus::ERR_INVALID_SESSION && !nobody.committed);
}

void test_another_traditional_method_commits_what_was_typed() {
    Desk d({kMethodShell, kHant, false, false});
    d.language(cxxime::LanguageCommand::kTraditional);
    const auto style = [&](std::uint32_t bits) { return zhiyi::mac::dispatch_set_input_style(d.mgr(), d.id(), bits); };
    d.run("toufa");
    check_method_commit(d, style(kJyutping), "toufa");
    d.run("neihou");
    check_method_commit(d, style(kZhuyin), "neihou");
    CHECK(d.now().ime_status.zhuyin());
    // Zhuyin: the sentence, not its symbols.
    d.run("rup_wu0_5j/_eji6");
    check_method_commit(d, style(kZhuyin), "");
    CHECK(d.now().composing);
    check_method_commit(d, style(kFull), "今天中國");
    d.run("zhongguotoufa Up");
    check_method_commit(d, style(kShuangpin), "中國頭髮");
    // A table that is not ticked.
    d.run("toufa");
    check_method_commit(d, style(32u), "");
}

}  // namespace

int main() {
    const int skipped = init_world_tests("zhiyi-word-editing");
    if (skipped != 0) return skipped;
    test_support::start_watchdog(840, "mac_core_word_editing_test");
    const std::vector<std::pair<const char*, void (*)()>> tests = {
        {"Up on the first candidate", test_up_on_the_first_candidate},
        {"where it is not offered", test_where_it_is_not_offered},
        {"a marked word", test_a_marked_word},
        {"the open list", test_the_open_list},
        {"the letters of a word", test_the_letters_of_a_word},
        {"a changed sentence", test_a_changed_sentence},
        {"what a switch commits", test_what_a_switch_commits},
        {"what leaves it open or drops it", test_what_leaves_it_open_or_drops_it},
        {"a reload under an open sentence", test_a_reload_under_an_open_sentence},
        {"what is learned", test_what_is_learned},
        {"English in the sentence", test_english_in_the_sentence},
        {"Traditional and 粵拼", test_traditional_and_jyutping},
        {"a switch between the Chinese languages", test_a_switch_between_the_chinese_languages_keeps_the_text},
        {"Traditional's shuangpin scheme", test_traditional_shuangpin_has_its_own_scheme},
        {"zhuyin by word", test_zhuyin_by_word},
        {"every ending of zhuyin", test_every_ending_of_zhuyin_commits_what_is_shown},
        {"zhuyin learns the words picked", test_zhuyin_learns_the_words_picked},
        {"zhuyin stays when the dictionaries are replaced", test_zhuyin_stays_when_the_dictionaries_are_replaced},
        {"an English word stays when the dictionaries are replaced",
         test_an_english_word_stays_when_the_dictionaries_are_replaced},
        {"another method", test_another_method_commits_what_was_typed},
        {"another method of Traditional", test_another_traditional_method_commits_what_was_typed},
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
