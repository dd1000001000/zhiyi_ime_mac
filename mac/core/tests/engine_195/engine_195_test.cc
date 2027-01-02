// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What Windows 1.9.5 brought to the engine, and what differs from it on macOS:
//
//   - Backspace after a commit when the dictionary that learned it is gone (a reload between the two);
//   - the settings: playground.uni.memory.sure_delete of an older file, the keys for punctuation and
//     full/half width of an earlier and of a new user;
//   - freed_aside: the object is freed, on another thread, and once;
//   - the candidate search over the real dictionaries.
//
// The last needs the dictionary bundle (ZHIYI_TEST_DATA_DIR) and is skipped, and said so, without it.

#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <memory>
#include <string>
#include <thread>
#include <vector>

#include <zhiyi/vk_codes.h>

#include <cxxime/config.h>
#include <cxxime/data_path.h>
#include <cxxime/engine.h>
#include <cxxime/freed_aside.h>
#include <cxxime/spellings_index.h>

#include "test_support.h"

namespace {

using cxxime::Config;
using cxxime::KeyboardShortcut;

std::string g_temp;

// ---- learning taken back ----

struct SmallDictionary {
    std::string path;
    std::shared_ptr<cxxime::Dict> dict = std::make_shared<cxxime::Dict>(cxxime::UserDictKind::PINYIN);

    explicit SmallDictionary(const char* name) : path(g_temp + "/" + name) {
        CHECK(cxxime::Dict::create_test_dict(path, {{"zhen", "真", 900}, {"zhen", "针", 300}, {"wo", "我", 900}}));
        CHECK(dict->open_dict(path));
    }
    bool learned(const char* text) const {
        cxxime::Candidate word;
        word.text = text;
        word.code = word.syllables = "zhen";
        word.source = cxxime::CandidateSource::kPinyin;
        return dict->recent_use(word, "zhen").weight > 0.0;
    }
};

Config small_config() {
    Config config;
    config.page_size = 5;
    config.laya.rank = config.laya.compose = config.laya.next_words = false;
    config.emoji_candidates = false;
    config.english.mixed_in_chinese = false;
    return config;
}

struct Desk {
    std::shared_ptr<const cxxime::PinyinResourceSet> resources;
    Config config;
    cxxime::Engine engine;

    Desk(const Config& settings, const std::shared_ptr<cxxime::Dict>& dict, const std::string& spellings) : config(settings) {
        const auto& scheme = cxxime::resolve_pinyin_scheme(config.pinyin_scheme);
        resources = cxxime::PinyinResourceSet::create(scheme.id, scheme.kind, spellings);
        CHECK(resources != nullptr);
        CHECK(engine.initialize(state(dict)));
        engine.set_query_deadline_ms(0);
        engine.set_trace_enabled(false);
    }
    ~Desk() { engine.finalize(); }
    std::shared_ptr<const cxxime::EngineRuntimeState> state(const std::shared_ptr<cxxime::Dict>& dict) const {
        return cxxime::EngineRuntimeState::create(config, dict, nullptr, resources, nullptr);
    }
    void press(std::uint32_t vk) {
        cxxime::KeyEvent event;
        event.keycode = vk;
        engine.process_key(event);
    }
    void type(const std::string& letters) {
        for (const char ch : letters) press(static_cast<std::uint32_t>(ch - 'a' + 'A'));
    }
    std::vector<std::string> page() const {
        std::vector<std::string> texts;
        for (const auto& entry : engine.context().translation().entries) texts.push_back(entry.candidate.text);
        return texts;
    }
    // Commits `text` from the first page.
    bool pick(const std::string& text) {
        const std::vector<std::string> texts = page();
        const auto at = std::find(texts.begin(), texts.end(), text);
        if (at == texts.end()) return false;
        press(static_cast<std::uint32_t>('1' + (at - texts.begin())));
        return engine.take_commit_text_with_source().first == text;
    }
};

std::string small_spellings() {
    const std::string path = g_temp + "/small.spellings";
    CHECK(cxxime::SpellingsIndex::create_test_trie(
        path, {{"zhen", "zhen", cxxime::kNormalSpelling, 0.0f}, {"wo", "wo", cxxime::kNormalSpelling, 0.0f}}));
    return path;
}

void test_backspace_takes_a_commit_back() {
    SmallDictionary one("undo.dict");
    Desk desk(small_config(), one.dict, small_spellings());
    desk.type("zhen");
    CHECK(desk.pick("针"));
    CHECK(one.learned("针"));
    desk.press(VK_BACK);
    CHECK(!one.learned("针"));
}

void test_backspace_after_the_dictionary_was_replaced() {
    auto old_one = std::make_unique<SmallDictionary>("old.dict");
    const std::weak_ptr<cxxime::Dict> old_dict = old_one->dict;
    SmallDictionary new_one("new.dict");
    Desk desk(small_config(), old_one->dict, small_spellings());
    desk.type("zhen");
    CHECK(desk.pick("针"));
    CHECK(old_one->learned("针"));

    // A reload: nobody but the receipt knows the old dictionary any more, and it does not keep it.
    CHECK(desk.engine.apply_runtime_state(desk.state(new_one.dict)));
    old_one.reset();
    CHECK(old_dict.expired());

    desk.press(VK_BACK);  // reads freed memory if the receipt holds a bare pointer
    CHECK(!new_one.learned("针"));
    desk.type("zhen");
    CHECK(desk.pick("针"));
    CHECK(new_one.learned("针"));
    desk.press(VK_BACK);  // and the new dictionary's own commits are taken back as ever
    CHECK(!new_one.learned("针"));
}

// Replaced, but alive in another session: what was learned there is taken back there.
void test_backspace_when_the_old_dictionary_lives_on() {
    SmallDictionary old_one("kept.dict"), new_one("kept-new.dict");
    Desk desk(small_config(), old_one.dict, small_spellings());
    desk.type("zhen");
    CHECK(desk.pick("针"));
    CHECK(desk.engine.apply_runtime_state(desk.state(new_one.dict)));
    CHECK(old_one.learned("针"));
    desk.press(VK_BACK);
    CHECK(!old_one.learned("针"));
}

// ---- settings ----

double sure_delete_of(const std::string& user) {
    Config config;
    CHECK(config.load_user_json(user));
    return config.uni.memory.sure_delete;
}

std::string memory_file(const char* version, const char* value) {
    const std::string schema = version ? std::string("\"schema\":{\"version\":\"") + version + "\"}," : std::string();
    return "{" + schema + "\"playground\":{\"uni\":{\"memory\":{\"sure_delete\":" + value + "}}}}";
}

void test_sure_delete() {
    CHECK(Config().uni.memory.sure_delete == -0.2);
    CHECK(sure_delete_of("{}") == -0.2);
    // The old default of an older file. 1.9.6 (schema 1.7) counts the files of 1.9.5 (1.6) with them: 1.9.5 on Windows
    // left -1.0 there.
    for (const char* version : {"1.0", "1.4", "1.5", "1.6"}) CHECK(sure_delete_of(memory_file(version, "-1.0")) == -0.2);
    CHECK(sure_delete_of(memory_file("1.4", "-1")) == -0.2);
    CHECK(sure_delete_of(memory_file(nullptr, "-1.0")) == -0.2);
    // Anything else was chosen.
    CHECK(sure_delete_of(memory_file("1.4", "-1.5")) == -1.5);
    CHECK(sure_delete_of(memory_file("1.4", "-0.99")) == -0.99);
    CHECK(sure_delete_of(memory_file("1.4", "0")) == 0.0);
    // So was -1.0 in a file of 1.9.6 or later.
    for (const char* version : {"1.7", "1.10", "2.0"}) CHECK(sure_delete_of(memory_file(version, "-1.0")) == -1.0);
    // The neighbours, whose default is still -1.0 or what it was, are left alone.
    Config config;
    CHECK(config.load_user_json("{\"schema\":{\"version\":\"1.4\"},\"playground\":{\"uni\":{\"memory\":"
                                "{\"sure_add\":-1.0,\"sure_change\":-1.0,\"sure_delete\":-1.0}}}}"));
    CHECK(config.uni.memory.sure_add == -1.0 && config.uni.memory.sure_change == -1.0);
    CHECK(config.uni.memory.sure_delete == -0.2);
    // What is written then is of this version, and read back as it is.
    config.uni.memory.sure_delete = -1.0;
    CHECK(sure_delete_of(config.to_user_json()) == -1.0);
}

const KeyboardShortcut kCtrlPeriod{cxxime::kKeyModifierControl, VK_OEM_PERIOD};
const KeyboardShortcut kShiftSpace{cxxime::kKeyModifierShift, VK_SPACE};

Config with_user_file(const std::string& user) {
    Config config;
    CHECK(config.load(ZHIYI_DEFAULT_JSON));
    CHECK(!config.punct_toggle_shortcut.enabled() && !config.shape_toggle_shortcut.enabled());
    CHECK(config.load_user_json(user));
    return config;
}

void test_switch_keys() {
    // macOS up to 1.9.4 used Ctrl+. and Shift+Space, as Windows did: a file without them is an earlier user's.
    for (const char* user : {"{}", "{\"engine\":{\"page_size\":6}}", "{\"schema\":{\"version\":\"1.4\"}}",
                             "{\"shortcuts\":{\"english_style\":\"Ctrl+Space\"}}"}) {
        const Config config = with_user_file(user);
        CHECK(config.punct_toggle_shortcut == kCtrlPeriod);
        CHECK(config.shape_toggle_shortcut == kShiftSpace);
    }
    // A new user's file says there are none (ConfigStore::initialize writes it).
    const Config fresh = with_user_file("{\"shortcuts\":{\"punct_toggle\":\"disabled\",\"shape_toggle\":\"disabled\"}}");
    CHECK(!fresh.punct_toggle_shortcut.enabled() && !fresh.shape_toggle_shortcut.enabled());
    // The keys chosen stay, and one of them alone leaves the other as it was.
    const Config one = with_user_file("{\"shortcuts\":{\"punct_toggle\":\"disabled\"}}");
    CHECK(!one.punct_toggle_shortcut.enabled() && one.shape_toggle_shortcut == kShiftSpace);
    // macOS's own key for the input style is no part of this.
    for (const char* user : {"{}", "{\"shortcuts\":{\"punct_toggle\":\"disabled\",\"shape_toggle\":\"disabled\"}}"}) {
        CHECK(with_user_file(user).english_style_shortcut == (KeyboardShortcut{cxxime::kKeyModifierControl, VK_OEM_1}));
    }
}

// ---- freed_aside ----

struct Heavy {
    std::atomic<int>* freed;
    std::atomic<bool>* aside;
    std::thread::id owner = std::this_thread::get_id();
    ~Heavy() {
        aside->store(std::this_thread::get_id() != owner);
        freed->fetch_add(1);
    }
};

void test_freed_aside() {
    std::atomic<int> freed{0};
    std::atomic<bool> aside{false};
    std::shared_ptr<Heavy> first = cxxime::freed_aside(std::unique_ptr<Heavy>(new Heavy{&freed, &aside}));
    std::shared_ptr<Heavy> second = first;
    first.reset();
    std::this_thread::sleep_for(std::chrono::milliseconds(20));
    CHECK(freed == 0);
    second.reset();
    for (int i = 0; i < 1000 && freed == 0; ++i) std::this_thread::sleep_for(std::chrono::milliseconds(10));
    CHECK(freed == 1);
    CHECK(aside);
    cxxime::freed_aside(std::unique_ptr<Heavy>()).reset();
}

// ---- the candidate search ----

struct Bundle {
    std::string folder;
    std::shared_ptr<cxxime::Dict> dict = std::make_shared<cxxime::Dict>(cxxime::UserDictKind::PINYIN);
    explicit Bundle(const std::string& data) : folder(data) { CHECK(dict->open_dict(folder + "/pinyin.dict.bin")); }
};

std::string first_of(Desk& desk, const std::string& letters) {
    desk.type(letters);
    const std::vector<std::string> page = desk.page();
    desk.engine.clear();
    return page.empty() ? std::string() : page.front();
}

void check_first(Desk& desk, const char* letters, const char* wanted) {
    const std::string got = first_of(desk, letters);
    if (got != wanted) std::printf("%s: got %s, wanted %s\n", letters, got.c_str(), wanted);
    CHECK(got == wanted);
}

void test_candidate_search(const std::string& data) {
    Bundle bundle(data);
    Config config = small_config();
    config.candidate_learning = false;
    Desk desk(config, bundle.dict, data + "/pinyin.spellings.bin");
    CHECK(desk.state(bundle.dict)->lattice_source() != nullptr);
    check_first(desk, "nihao", "你好");
    check_first(desk, "zhongguo", "中国");
    check_first(desk, "women", "我们");
    check_first(desk, "xianzai", "现在");
    // A word by its initials, one with a slip, what is typed after it, and pages.
    desk.type("zhogngguo");
    const std::vector<std::string> slipped = desk.page();
    CHECK(std::find(slipped.begin(), slipped.end(), "中国") != slipped.end());
    desk.engine.clear();

    desk.type("shi");
    const std::vector<std::string> first = desk.page();
    CHECK(first.size() == 5);
    desk.press(VK_NEXT);
    const std::vector<std::string> second = desk.page();
    CHECK(second.size() == 5);
    for (const std::string& text : second) CHECK(std::find(first.begin(), first.end(), text) == first.end());
    desk.press(VK_PRIOR);
    CHECK(desk.page() == first);
    desk.engine.clear();

    // The same list each time: it goes by counts, not by the clock.
    for (const char* letters : {"woxiangquchifan", "jintiantianqihenhao", "zgr"}) {
        desk.type(letters);
        const std::vector<std::string> once = desk.page();
        desk.engine.clear();
        CHECK(!once.empty());
        desk.type(letters);
        CHECK(desk.page() == once);
        desk.engine.clear();
    }

    // A pick is learned and taken back with Backspace here too, also when the dictionary is replaced.
    config.candidate_learning = true;
    auto old_one = std::make_unique<Bundle>(data);
    const std::weak_ptr<cxxime::Dict> old_dict = old_one->dict;
    Desk learning(config, old_one->dict, data + "/pinyin.spellings.bin");
    learning.type("shi");
    const std::vector<std::string> before = learning.page();
    CHECK(before.size() == 5 && learning.pick(before[2]));
    learning.press(VK_BACK);
    learning.type("shi");
    CHECK(learning.page() == before);
    CHECK(learning.pick(before[2]));
    CHECK(learning.engine.apply_runtime_state(learning.state(bundle.dict)));
    old_one.reset();
    CHECK(old_dict.expired());
    learning.press(VK_BACK);
    learning.type("shi");
    CHECK(learning.page() == before);
}

// The ranges of keys drawn faded for the highlighted candidate (typed and shown text differ by the apostrophes).
std::size_t faded_ranges(const Desk& desk) {
    const auto& page = desk.engine.context().translation();
    if (page.entries.empty()) return 0;
    const auto* action = std::get_if<cxxime::TextSelectionAction>(&page.entries.front().selection);
    std::size_t ranges = 0;
    for (std::size_t i = 0; action && i < action->corrected_keys.size(); ++i) {
        if (i == 0 || action->corrected_keys[i] != action->corrected_keys[i - 1] + 1) ++ranges;
    }
    return ranges;
}

// What the notes of 1.9.5 say of typing, without a model and an n-gram.
void test_described_typing(const std::string& data) {
    Bundle bundle(data);
    Config config = small_config();
    config.candidate_learning = false;
    Desk desk(config, bundle.dict, data + "/pinyin.spellings.bin");
    desk.engine.set_partial_selection_enabled(true);  // as a session does
    for (const auto& [letters, wanted] : {std::pair("weisehnme", "为什么"), std::pair("jnitian", "今天"),
                                          std::pair("woziajia", "我在家")}) {
        desk.type(letters);
        const std::vector<std::string> page = desk.page();
        std::printf("%s: ", letters);
        for (const std::string& text : page) std::printf("%s ", text.c_str());
        std::printf("(%zu ranges)\n", faded_ranges(desk));
        CHECK(!page.empty() && page.front() == wanted && faded_ranges(desk) == 1);
        desk.engine.clear();
    }
    desk.type("weisehnmejnitian");  // two slips in one sentence
    std::printf("two: %s (%zu ranges)\n", desk.page().front().c_str(), faded_ranges(desk));
    CHECK(desk.page().front() == "为什么今天" && faded_ranges(desk) == 2);
    desk.engine.clear();

    // Every character of the first syllable can be reached.
    desk.type("yuhui");
    bool reached = false;
    int pages = 0;
    for (std::vector<std::string> page = desk.page(), last; !page.empty() && page != last && pages < 400 && !reached; ++pages) {
        reached = std::find(page.begin(), page.end(), "俞") != page.end();
        last = page;
        desk.press(VK_NEXT);
        page = desk.page();
    }
    std::printf("yuhui: page %d\n", pages);
    CHECK(reached);
    desk.engine.clear();

    // Issue #119: a long word used three times comes second from its fourth syllable on, never first.
    config.candidate_learning = true;
    Desk own(config, bundle.dict, data + "/pinyin.spellings.bin");
    own.engine.set_partial_selection_enabled(true);
    const std::string word = "中华人民共和国";
    const auto place = [&](const std::string& letters) {
        own.type(letters);
        const std::vector<std::string> page = own.page();
        std::printf("%s: ", letters.c_str());
        for (const std::string& text : page) std::printf("%s ", text.c_str());
        std::printf("\n");
        own.engine.clear();
        return std::find(page.begin(), page.end(), word) - page.begin();
    };
    place("zhonghuarenmin");
    for (int i = 0; i < 3; ++i) {
        own.type("zhonghuarenmingongheguo");
        CHECK(own.pick(word));
    }
    CHECK(place("zhonghuarenmin") == 1);
    CHECK(place("zhhrm") == 1);
    CHECK(place("zhonghuaren") > 1);
}

}  // namespace

int main() {
    g_temp = test_support::make_temp_dir("zhiyi-engine-195");
    setenv("ZHIYI_HOME", g_temp.c_str(), 1);
    for (const char* name : {"ZHIYI_USER_DATA_DIR", "ZHIYI_LOCAL_DATA_DIR", "ZHIYI_LOG_DIR", "ZHIYI_RESOURCE_DIR", "ZHIYI_TEMP_DIR"}) {
        unsetenv(name);
    }
    cxxime::set_user_data_dir(g_temp);
    test_backspace_takes_a_commit_back();
    test_backspace_after_the_dictionary_was_replaced();
    test_backspace_when_the_old_dictionary_lives_on();
    test_sure_delete();
    test_switch_keys();
    test_freed_aside();
    const char* data = std::getenv("ZHIYI_TEST_DATA_DIR");
    if (data && *data) {
        cxxime::set_data_dir(data);
        test_candidate_search(data);
        test_described_typing(data);
    } else {
        std::printf("the candidate search: skipped (ZHIYI_TEST_DATA_DIR is not set)\n");
    }
    test_support::remove_tree(g_temp);
    const int failures = test_support::failures().load();
    if (failures) std::printf("%d checks failed\n", failures);
    else std::printf("all checks passed\n");
    return failures ? 1 : 0;
}
