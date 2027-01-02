// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// 混输 as the input method uses it: SessionManager and the dispatch code over the real dictionaries, with a model the test
// answers for. Also what the typing thread leaves to the worker: the files 混输 needs and the words added to a table.

#include <algorithm>
#include <atomic>
#include <filesystem>
#include <fstream>
#include <functional>
#include <set>
#include <string>
#include <vector>

#include <cxxime/config.h>
#include <cxxime/ipc_protocol.h>

#include "memory_worker.h"
#include "process_key_dispatch.h"
#include "support.h"
#include "world_support.h"

namespace {

using cxxime::LanguageCommand;
using uni_functions::written;
using world_support::Typist;
using world_support::World;
using world_support::WorldOptions;
using zhiyi::mac::KeyDispatchOutput;
namespace uni = cxxime::uni;

constexpr std::uint64_t kClient = world_support::kMacCapabilities | cxxime::kClientCapabilityCandidateRefresh |
                                  cxxime::kClientCapabilityLongText | cxxime::kClientCapabilityNextWords |
                                  cxxime::kClientCapabilityNextWordKeys;

struct FakeModel {
    struct Request {
        UniQueue::Priority priority;
        uni::Lora lora;
        uni::Prompt prompt;
        std::function<void(uni::Written)> done;
        bool cancelled = false, answered = false;
    };
    bool installed = true, loaded = true;
    std::vector<Request> requests;  // ticket = place + 1

    MixedModel model() {
        return {[this](const cxxime::Config&) { return installed; }, [this] { return loaded; },
                [this](const UniQueue::Options&, UniQueue::Priority priority, uni::Lora lora, uni::Prompt prompt, int, int,
                       std::function<void(uni::Written)> done) -> UniQueue::Ticket {
                    requests.push_back({priority, lora, std::move(prompt), std::move(done)});
                    return requests.size();
                },
                [this](UniQueue::Ticket ticket) { requests.at(static_cast<std::size_t>(ticket) - 1).cancelled = true; }};
    }
    std::size_t asked() const {
        return static_cast<std::size_t>(std::count_if(requests.begin(), requests.end(), [](const Request& request) {
            return request.priority == UniQueue::Priority::kAsked;
        }));
    }
    Request* open() {
        for (auto request = requests.rbegin(); request != requests.rend(); ++request) {
            if (request->priority == UniQueue::Priority::kAsked && !request->answered && !request->cancelled) return &*request;
        }
        return nullptr;
    }
    bool answer(const uni::Written& what) {
        Request* request = open();
        if (!request) return false;
        request->answered = true;
        const std::function<void(uni::Written)> done = request->done;  // it may ask again
        done(what);
        return true;
    }
    bool answer(const std::string& text) { return answer(written(text)); }
};

WorldOptions mixed_options(const std::string& more, const std::string& languages) {
    WorldOptions options;
    options.tweak = [more, languages](cxxime::Config& config) {
        CHECK(config.load_user_json(R"({"playground": {"uni": {"enable": true, "device": "cpu"}},)"
                                    + languages + more + "}"));
    };
    return options;
}

struct Desk {
    FakeModel fake;
    World world;
    std::atomic<int> told{0};
    Typist typist;

    explicit Desk(const std::string& more = "",
                  const std::string& languages = R"("languages": {"cycle": ["zh_hans", "en", "mixed"]})")
        : world(mixed_options(more, languages)), typist(world.mgr(), kClient, false) {
        world.mgr().set_mixed_model(fake.model());
        CHECK(world.mgr().apply_config(world.config()));
        world.mgr().wait_for_resource_warm_up();
        world.mgr().start_background_continuation(
            [this](std::uint32_t) { return std::function<void()>([this] { ++told; }); });
        typist.open();
        box("");
    }
    ~Desk() {
        typist.end();
        world.mgr().stop_background_continuation();
    }
    void box(const std::string& text, std::uint32_t flags = 0) {
        CHECK(zhiyi::mac::dispatch_set_context(world.mgr(), typist.id(), text, cxxime::kContextTextRead |
                                               cxxime::kContextNewInputBox | flags) == cxxime::IPCStatus::OK);
    }
    KeyDispatchOutput mixed() {
        zhiyi::mac::dispatch_set_language(world.mgr(), typist.id(), LanguageCommand::kMixedTyping);
        return typist.refresh();
    }
};

const std::string kHello = "你好";

void test_a_sentence() {
    Desk desk;
    CHECK(desk.typist.last().ime_status.mixed_ready());
    CHECK(desk.mixed().ime_status.mixed_typing());
    desk.typist.text("nihao");
    CHECK(desk.typist.last().composing && desk.typist.last().preedit == "nihao");
    CHECK(desk.typist.last().mixed && desk.typist.last().mixed->text == "nihao" && desk.typist.last().mixed->caret == 5);
    CHECK(desk.fake.asked() == 0);
    CHECK(desk.typist.key(VK_TAB).eaten);
    CHECK(desk.fake.asked() == 1);
    if (const FakeModel::Request* request = desk.fake.open()) {
        CHECK(request->lora == uni::Lora::kCompose && request->prompt.tag == uni::kTagPinyin);
        CHECK(request->prompt.input == "ni hao" || request->prompt.input == "nihao");
    }
    const int before = desk.told;
    CHECK(desk.fake.answer(kHello));
    CHECK(desk.told == before + 1);  // the shell asks for the page
    const KeyDispatchOutput shown = desk.typist.refresh();
    CHECK(shown.preedit == kHello && shown.composing && shown.commit_text.empty());
    CHECK(shown.mixed && shown.mixed->text == kHello && shown.mixed->keys.find("ni") == 0);
    CHECK(shown.mixed && shown.mixed->candidate_revision == shown.candidate_revision);
    desk.typist.key(VK_SPACE);
    CHECK(desk.typist.committed() == kHello && !desk.typist.last().composing && !desk.typist.last().mixed);
}

// After Tab the caret stands behind the sentence: letters go on there, the left arrow goes back to a word, the right one
// from the last word to the end again, and the down arrow lists the words of the last one.
void test_the_caret_after_a_sentence() {
    Desk desk;
    desk.mixed();
    desk.typist.text("wo ai ni");
    desk.typist.key(VK_TAB);
    desk.fake.answer("我爱你");
    const auto at_the_end = [&](const char* text) {
        const KeyDispatchOutput& now = desk.typist.last();
        return now.mixed && now.mixed->text == text && now.mixed->focus.begin == now.mixed->focus.end &&
               now.mixed->caret == now.mixed->text.size() &&
               now.presentation.logical_preedit.cursor == now.presentation.logical_preedit.text.size();
    };
    const auto on_a_word = [&] {
        const KeyDispatchOutput& now = desk.typist.last();
        return now.mixed && now.mixed->focus.begin < now.mixed->focus.end && now.mixed->caret == std::string::npos;
    };
    desk.typist.refresh();
    CHECK(at_the_end("我爱你"));
    desk.typist.key(VK_LEFT);
    CHECK(on_a_word() && desk.typist.last().mixed->focus.end == std::string("我爱你").size());
    desk.typist.key(VK_RIGHT);
    CHECK(at_the_end("我爱你"));
    desk.typist.key(VK_HOME);
    CHECK(on_a_word() && desk.typist.last().mixed->focus.begin == 0);
    desk.typist.key(VK_END);
    CHECK(at_the_end("我爱你"));
    desk.typist.key(VK_DOWN);
    CHECK(on_a_word() && !desk.typist.last().presentation.candidates.items.empty());
    std::set<std::string> words;
    for (const auto& item : desk.typist.last().presentation.candidates.items) CHECK(words.insert(item.text).second);
    desk.typist.key(VK_ESCAPE);
    desk.typist.key(VK_END);
    desk.typist.key('M');
    CHECK(at_the_end("我爱你m") && desk.typist.last().composing);
}

// Zhuyin in a mixed line: its words are the translators' (the candidate search has no keys to read there), for several
// syllables too, with their tones.
void test_words_of_zhuyin() {
    Desk desk(R"(, "methods": {"mixed": {"hant": "zhuyin"}})", R"("languages": {"cycle": ["zh_hant", "en", "mixed"],
              "zh_hant": {"methods": ["full", "zhuyin"], "variant": "tw"}, "mixed": {"input_style": "zh_hant"}})");
    desk.mixed();
    for (const char key : std::string("rup wu0 ")) desk.typist.key(world_support::vk_for(key));  // ㄐㄧㄣ ㄊㄧㄢ
    CHECK(desk.typist.last().composing);
    desk.typist.key(VK_TAB);
    if (const FakeModel::Request* request = desk.fake.open()) CHECK(request->prompt.tag == uni::kTagZhuyin);
    CHECK(desk.fake.answer("今天"));
    desk.typist.refresh();
    desk.typist.key(VK_HOME);
    desk.typist.key(VK_DOWN);
    std::vector<std::string> listed;
    for (int page = 0; page < 3; ++page) {
        for (const auto& item : desk.typist.last().presentation.candidates.items) listed.push_back(item.text);
        desk.typist.key(VK_NEXT);
    }
    const auto at = [&](const char* text) { return std::find(listed.begin(), listed.end(), text); };
    CHECK(at("今天") == listed.begin() && at("今") != listed.end());
    CHECK(at("今") < at("緊") && at("今") < at("近"));  // Space is the first tone: the other tones come after
}

// Space pressed before the sentence is there: the commit comes with the refresh, or in front of the next letter.
void test_a_commit_that_waits() {
    Desk desk;
    desk.mixed();
    desk.typist.text("nihao");
    desk.typist.key(VK_TAB);
    const KeyDispatchOutput space = desk.typist.key(VK_SPACE);
    CHECK(space.eaten && space.composing && space.commit_text.empty());
    desk.fake.answer(kHello);
    const KeyDispatchOutput fetched = desk.typist.refresh();
    CHECK(fetched.commit_text == kHello && !fetched.composing);
    CHECK(desk.typist.refresh().commit_text.empty());  // once

    desk.typist.text("nihao");
    desk.typist.key(VK_TAB);
    desk.typist.key(VK_SPACE);
    desk.fake.answer(kHello);
    const KeyDispatchOutput letter = desk.typist.key('S');
    CHECK(letter.commit_text == kHello && letter.composing && letter.preedit == "s");
    CHECK(letter.mixed && letter.mixed->text == "s");
    desk.typist.key(VK_ESCAPE);
    CHECK(desk.typist.committed() == kHello + kHello);
}

// Emoji and rare characters in the sentence: every offset of the view is on a character.
void test_offsets_of_the_view() {
    Desk desk;
    desk.mixed();
    desk.typist.text("wo ai ni");
    desk.typist.key(VK_TAB);
    desk.fake.answer("我爱你");
    desk.typist.refresh();
    for (const std::uint32_t code : {VK_LEFT, VK_LEFT, VK_RIGHT, VK_DOWN, VK_UP, VK_BACK}) {
        desk.typist.key(code);
        if (desk.typist.last().composing) CHECK(desk.typist.last().mixed.has_value());
    }
}

void test_who_may_use_the_model() {
    Desk desk;
    desk.mixed();
    // A terminal: no plugin may have its text, the model on this Mac may.
    desk.world.mgr().set_plugins_allowed(desk.typist.id(), false);
    desk.typist.text("nihao");
    desk.typist.key(VK_TAB);
    CHECK(desk.fake.asked() == 1);
    desk.typist.key(VK_ESCAPE);
    desk.typist.key(VK_ESCAPE);
    // A password box: the letters go in without it.
    const std::size_t requests = desk.fake.requests.size();
    desk.box("", cxxime::kContextPrivate);
    desk.typist.text("nihao");
    desk.typist.key(VK_TAB);
    desk.typist.key(VK_SPACE);
    CHECK(desk.fake.requests.size() == requests);
}

// 自动记忆 takes what is typed with 混输, but not in a terminal.
void test_what_the_notes_are_made_from() {
    Desk desk;
    cxxime::Config config = *desk.world.config();
    CHECK(config.load_user_json(R"({"playground": {"uni": {"memory": {"enable": true, "model_access": "add"}}}})"));
    MemoryWorker::instance().configure(config);
    desk.mixed();
    const auto type = [&] {
        desk.typist.text("nihao");
        desk.typist.key(VK_TAB);
        desk.fake.answer(kHello);
        desk.typist.key(VK_SPACE);
    };
    desk.world.mgr().set_plugins_allowed(desk.typist.id(), false);
    type();
    CHECK(desk.typist.committed() == kHello);
    CHECK(MemoryWorker::instance().text_for_testing().empty());
    desk.world.mgr().set_plugins_allowed(desk.typist.id(), true);
    type();
    CHECK(MemoryWorker::instance().text_for_testing() == kHello);
    MemoryWorker::instance().configure(*desk.world.config());
}

// More than the 255 bytes of an ordinary answer.
void test_a_long_line() {
    Desk desk;
    desk.mixed();
    std::string keys, text;
    for (int i = 0; i < 100; ++i) keys += "a";
    for (int i = 0; i < 20; ++i) {
        keys += " nihao";
        text += kHello;
    }
    for (const char key : keys) desk.typist.key(world_support::vk_for(key));
    const std::string shown = desk.typist.last().preedit;
    CHECK(shown.size() > 200);
    CHECK(desk.typist.last().status == cxxime::IPCStatus::OK);
    CHECK(desk.typist.key(VK_RETURN).commit_text.size() == shown.size());
}

// The first key of a language that was just made ready reads no file: the worker has done it.
void test_the_first_key() {
    Desk desk;
    const std::uint64_t loads = SessionManager::resource_loads_on_this_thread();
    const auto from = world_support::Clock::now();
    desk.mixed();
    const auto switched = world_support::Clock::now();
    desk.typist.text("n");
    const auto typed = world_support::Clock::now();
    desk.typist.text("ihao");
    const auto ms = [](auto a, auto b) { return std::chrono::duration<double, std::milli>(b - a).count(); };
    std::printf("  switch %.1f ms, first key %.1f ms, four more %.1f ms\n", ms(from, switched), ms(switched, typed),
                ms(typed, world_support::Clock::now()));
    CHECK(SessionManager::resource_loads_on_this_thread() == loads);
}

// The model comes and goes with the files: noticed after the focus came, not in the call that brings it.
void test_installed_later() {
    Desk desk;
    desk.fake.installed = false;
    CHECK(desk.world.mgr().apply_config(desk.world.config()));
    desk.world.mgr().wait_for_resource_warm_up();
    CHECK(!desk.typist.refresh().ime_status.mixed_ready());
    CHECK(!desk.mixed().ime_status.mixed_typing());
    desk.fake.installed = true;
    zhiyi::mac::dispatch_focus_in(desk.world.mgr(), desk.typist.id());
    desk.world.mgr().wait_for_resource_warm_up();
    CHECK(desk.mixed().ime_status.mixed_typing());
}

// The words a user adds to a table are kept in a file. It is read again when it changed, by the worker: a key waits for
// neither the disk nor the new index.
void test_words_of_a_table() {
    WorldOptions options;
    std::string words;
    options.tweak = [&](cxxime::Config& config) {
        namespace fs = std::filesystem;
        const std::string source = cxxime::user_data_path("tables/mytab/source/mine.txt");
        words = cxxime::user_data_path("tables/mytab.words.tsv");
        fs::create_directories(fs::path(source).parent_path());
        CHECK(world_support::write_file(source, "aa\t工\nab\t式\nabcd\t东\n"));
        CHECK(world_support::write_file(words, "aaab\t工式\n"));
        CHECK(config.load_user_json(
            R"({"shape_tables": [{"id": "mytab", "name": "Mine", "lang": "zh_hans", "file": "tables/mytab/source/mine.txt"}],)"
            R"("languages": {"zh_hans": {"methods": ["full", "table:mytab"]}}, "engine": {"input_style": "table:mytab"}})"));
    };
    World world(options);
    world.mgr().wait_for_resource_warm_up();
    Typist typist(world.mgr());
    const auto offers = [&](const std::string& keys, const std::string& text) {
        const std::size_t before = typist.committed().size();
        typist.text(keys);
        bool found = typist.committed().substr(before) == text;
        for (const auto& item : typist.last().presentation.candidates.items) found = found || item.text == text;
        typist.key(VK_ESCAPE);
        return found;
    };
    CHECK(offers("aaab", "工式"));
    // Changed by hand while typing goes on: there at one of the next words, without a restart.
    CHECK(world_support::write_file(words, "aaab\t工式\naaac\t式工东\n"));
    CHECK(world_support::wait_for([&] { return offers("aaac", "式工东"); }, 20000));
    typist.end();
}

}  // namespace

// The key of 混输 (issue #150): the shell sends it like any other, with the system's repeat.
void test_the_key_of_mixed() {
    Desk desk;
    SessionManager& mgr = desk.world.mgr();
    zhiyi::mac::KeyDispatchInput input;
    input.session_id = desk.typist.id();
    input.event.keycode = 'M';
    input.event.modifiers = cxxime::kKeyModifierControl | cxxime::kKeyModifierAlt;
    const auto press = [&](bool repeat = false) {
        input.is_repeat = repeat;
        return zhiyi::mac::dispatch_process_key(mgr, input);
    };
    KeyDispatchOutput out = press();
    CHECK(out.eaten && out.key_handled && out.ime_status.mixed_typing());
    for (int i = 0; i < 3; ++i) {  // held
        out = press(true);
        CHECK(out.eaten && out.ime_status.mixed_typing());
    }
    // What was typed goes in, and the language of before comes back: English here.
    desk.typist.text("nihao");
    out = press();
    CHECK(out.eaten && !out.composing && out.commit_text == "nihao" && !out.ime_status.mixed_typing());
    CHECK(out.ime_status.chinese_mode());
    zhiyi::mac::dispatch_set_language(mgr, desk.typist.id(), LanguageCommand::kEnglish);
    CHECK(press().ime_status.mixed_typing());
    out = press();
    CHECK(!out.ime_status.mixed_typing() && !out.ime_status.chinese_mode());
    // The menu's way.
    out = zhiyi::mac::dispatch_set_language(mgr, desk.typist.id(), LanguageCommand::kToggleMixed);
    CHECK(out.key_handled && out.ime_status.mixed_typing());
    out = zhiyi::mac::dispatch_set_language(mgr, desk.typist.id(), LanguageCommand::kToggleMixed);
    CHECK(out.key_handled && !out.ime_status.mixed_typing());
    // The key up says nothing.
    input.event.is_key_up = true;
    CHECK(!press().ime_status.mixed_typing());
    input.event.is_key_up = false;
    // Without the model the key is the application's.
    desk.fake.installed = false;
    CHECK(mgr.apply_config(desk.world.config()));
    mgr.wait_for_resource_warm_up();
    out = press();
    CHECK(!out.eaten && out.commit_text.empty() && !out.ime_status.mixed_typing());
}

// Another key chosen for it, none, and one that something else has.
void test_which_key_is_mixed() {
    const auto switches = [](const std::string& shortcuts, std::uint32_t key, std::uint32_t modifiers) {
        Desk desk(R"(, "shortcuts": )" + shortcuts);
        zhiyi::mac::KeyDispatchInput input;
        input.session_id = desk.typist.id();
        input.event.keycode = key;
        input.event.modifiers = modifiers;
        return zhiyi::mac::dispatch_process_key(desk.world.mgr(), input).ime_status.mixed_typing();
    };
    constexpr std::uint32_t both = cxxime::kKeyModifierControl | cxxime::kKeyModifierAlt;
    CHECK(switches(R"({"mixed": "Ctrl+Alt+K"})", 'K', both));
    CHECK(!switches(R"({"mixed": "Ctrl+Alt+K"})", 'M', both));
    CHECK(!switches(R"({"mixed": "disabled"})", 'M', both));
    CHECK(!switches(R"({"mixed": "Ctrl+Alt+K", "correct": "Ctrl+Alt+K"})", 'K', both));
}

int main(int argc, char** argv) {
    if (const int skipped = world_support::init_world_tests("zhiyi-mixed-session-test")) return skipped;
    test_support::start_watchdog(280, "mixed_session_test");
    const uni_functions::Case cases[] = {
        {"a_sentence", test_a_sentence},
        {"the_caret_after_a_sentence", test_the_caret_after_a_sentence},
        {"words_of_zhuyin", test_words_of_zhuyin},
        {"a_commit_that_waits", test_a_commit_that_waits},
        {"offsets_of_the_view", test_offsets_of_the_view},
        {"who_may_use_the_model", test_who_may_use_the_model},
        {"what_the_notes_are_made_from", test_what_the_notes_are_made_from},
        {"a_long_line", test_a_long_line},
        {"the_first_key", test_the_first_key},
        {"installed_later", test_installed_later},
        {"words_of_a_table", test_words_of_a_table},
        {"the_key_of_mixed", test_the_key_of_mixed},
        {"which_key_is_mixed", test_which_key_is_mixed},
    };
    const int result = uni_functions::run_cases(cases, argc, argv);
    test_support::remove_tree(world_support::root());
    return result;
}
