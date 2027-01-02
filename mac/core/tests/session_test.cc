// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// SessionManager and the dispatch code of mac/core as the macOS input method uses them, over the
// real dictionaries: sessions, typing and committing, learning that survives a restart, a
// settings change while a composition is open, several threads, a session destroyed while a
// thread types in it, and a dictionary reload while typing. Run it under the sanitizers too
// (platform/README.md).
//
// Needs the dictionary bundle (platform/README.md, "Runtime data"): ctest makes one under the
// build directory; ZHIYI_TEST_DATA_DIR points at another. Everything the tests write goes to a
// new directory under TMPDIR, which ZHIYI_HOME points at before anything runs.

#include <sys/stat.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cerrno>
#include <cstdint>
#include <cstdlib>
#include <fstream>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

#include <zhiyi/vk_codes.h>

#include <json.hpp>

#include <cxxime/aux_code.h>
#include <cxxime/aux_table_import.h>
#include <cxxime/config.h>
#include <cxxime/context_budget.h>
#include <cxxime/data_path.h>
#include <cxxime/dict.h>
#include <cxxime/engine.h>
#include <cxxime/engine_runtime.h>
#include <cxxime/english_learning.h>
#include <cxxime/fuzzy_pinyin.h>
#include <cxxime/ime_menu.h>
#include <cxxime/input_methods.h>
#include <cxxime/key_event.h>
#include <cxxime/model_provider.h>
#include <cxxime/pinyin_resource.h>
#include <cxxime/pinyin_scheme.h>
#include <cxxime/typo_suppressions.h>

#include <cxxime/extension_lexicon.h>
#include <cxxime/lexicon_control.h>
#include <cxxime/word_list_control.h>

#include "config_store.h"
#include "config_write_coordinator.h"
#include "process_key_dispatch.h"
#include "test_support.h"
#include "word_list_service.h"

namespace {

using namespace zhiyi::mac;
using Clock = std::chrono::steady_clock;

// The segmented capabilities the shell of the input method asks for.
constexpr std::uint64_t kMacCapabilities = cxxime::kClientCapabilitySegmentedSelection |
                                           cxxime::kClientCapabilitySegmentedPreeditPresentation;

std::string g_root;       // ZHIYI_HOME
std::string g_data_dir;   // the dictionary bundle
int g_world_count = 0;

bool wait_for(const std::function<bool()>& condition, int milliseconds) {
    const auto deadline = Clock::now() + std::chrono::milliseconds(milliseconds);
    while (Clock::now() < deadline) {
        if (condition()) return true;
        std::this_thread::sleep_for(std::chrono::milliseconds(2));
    }
    return condition();
}

bool file_exists(const std::string& path) {
    struct stat info;
    return ::stat(path.c_str(), &info) == 0;
}

std::string read_file(const std::string& path) {
    std::ifstream file(path, std::ios::binary);
    std::stringstream contents;
    contents << file.rdbuf();
    return contents.str();
}

std::shared_ptr<cxxime::Config> load_config(bool laya) {
    auto config = std::make_shared<cxxime::Config>();
    if (!config->load(cxxime::data_path("default.json"))) {
        std::printf("cannot load %s\n", cxxime::data_path("default.json").c_str());
        std::exit(1);
    }
    // The model's switches (issue #95): on, laya.rank and laya.compose (laya.next_words as default.json has
    // it); off, all three, as the package overlay of a build without the model.
    config->laya.rank = laya;
    config->laya.compose = laya;
    if (!laya) config->laya.next_words = false;
    return config;
}

// A user data directory of its own and a SessionManager over the dictionaries.
class World {
public:
    explicit World(bool laya = false) : user_dir_(g_root + "/user-" + std::to_string(++g_world_count)) {
        ::mkdir(user_dir_.c_str(), 0700);
        cxxime::set_user_data_dir(user_dir_);
        config_ = load_config(laya);
        start();
    }
    ~World() { shut_down(); }

    void start() {
        cxxime::set_user_data_dir(user_dir_);
        mgr_ = std::make_unique<SessionManager>();
        mgr_->set_query_deadline_ms(0);  // no deadline: the candidates do not depend on the speed
        if (!mgr_->initialize(cxxime::data_path("pinyin.dict.bin"), config_)) {
            std::printf("cannot start the session manager\n");
            std::exit(1);
        }
    }

    // The exit of the input method, in the order of session_manager.h.
    void shut_down() {
        if (!mgr_) return;
        mgr_->stop_background_continuation();
        CHECK(mgr_->freeze_and_save_candidate_preferences());
        CHECK(mgr_->close_english_learning());
        CHECK(mgr_->save_input_state());
        mgr_.reset();
    }

    // The input method started again over the same user data.
    void restart() {
        shut_down();
        start();
    }

    SessionManager& mgr() { return *mgr_; }
    const std::string& user_dir() const { return user_dir_; }
    std::shared_ptr<cxxime::Config> config() const { return config_; }

private:
    std::string user_dir_;
    std::shared_ptr<cxxime::Config> config_;
    std::unique_ptr<SessionManager> mgr_;
};

std::uint32_t vk_for(char ch) {
    if (ch >= 'a' && ch <= 'z') return static_cast<std::uint32_t>(ch - 'a' + 'A');
    if (ch >= '0' && ch <= '9') return static_cast<std::uint32_t>(ch);
    if (ch == ' ') return VK_SPACE;
    if (ch == '\'') return VK_OEM_7;
    return 0;
}

// The letters of a preedit: the engine may show syllable separators.
std::string letters_of(const std::string& preedit) {
    std::string result;
    for (const char ch : preedit) {
        if ((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9'))
            result += ch;
    }
    return result;
}

// The shell's side of one client: what it remembers between keys.
class Typist {
public:
    Typist(SessionManager& mgr, std::uint64_t capabilities = kMacCapabilities, bool open = true)
        : mgr_(mgr), capabilities_(capabilities) {
        if (open) this->open();
    }

    void open() {
        const SessionStart start = start_session(mgr_, capabilities_);
        id_ = start.session_id;
        last_.status = start.status;
        last_.candidate_revision = start.candidate_revision;
        if (id_ != 0) last_ = dispatch_focus_in(mgr_, id_);
    }

    std::uint32_t id() const { return id_; }
    const KeyDispatchOutput& last() const { return last_; }
    const std::string& committed() const { return committed_; }
    void clear_committed() { committed_.clear(); }

    // One key down and up. The answer of the key down is returned (and is `last()` afterwards
    // unless the key up changed the composition).
    KeyDispatchOutput key(std::uint32_t vk, std::uint32_t modifiers = 0) {
        KeyDispatchOutput down = send(vk, modifiers, false);
        send(vk, modifiers, true);
        return down;
    }

    // Letters, digits, the space bar and the apostrophe.
    void text(const std::string& keys) {
        for (const char ch : keys) key(vk_for(ch));
    }

    KeyDispatchOutput click(int index) {
        const KeyDispatchOutput out =
            dispatch_select_candidate(mgr_, id_, index, last_.candidate_revision);
        committed_ += out.commit_text;
        last_ = out;
        return out;
    }

    // Issue #69: a click on a cell of the expanded panel, by its global index.
    KeyDispatchOutput click_global(int global_index) {
        const KeyDispatchOutput out =
            dispatch_select_global_candidate(mgr_, id_, global_index, last_.candidate_revision);
        committed_ += out.commit_text;
        last_ = out;
        return out;
    }

    // Issue #69: the panel's button or a wheel step, the window showing the page.
    KeyDispatchOutput panel(cxxime::ExpandedPanelAction action) {
        const auto& items = last_.presentation.candidates.items;
        const KeyDispatchOutput out = dispatch_expanded_panel(
            mgr_, id_, action, last_.composing && !items.empty(),
            static_cast<std::uint32_t>(items.size()), expand_supported);
        committed_ += out.commit_text;
        last_ = out;
        return out;
    }

    // What the shell read around the caret, sent with the next key down only (issue #63).
    cxxime::CaretText next_caret;
    // The shell's window draws the expanded panel: sent with every key down (issue #69).
    bool expand_supported = false;

    KeyDispatchOutput send(std::uint32_t vk, std::uint32_t modifiers, bool key_up) {
        KeyDispatchInput input;
        input.session_id = id_;
        input.event.keycode = vk;
        input.event.modifiers = modifiers;
        input.event.is_key_up = key_up;
        input.was_composing = last_.composing;
        const auto& items = last_.presentation.candidates.items;
        input.candidate_panel_visible = (last_.composing || last_.predicting) && !items.empty();
        input.shell_visible_count = static_cast<std::uint32_t>(items.size());
        if (!key_up) {
            input.caret = next_caret;
            input.expand_supported = expand_supported;
            next_caret = cxxime::CaretText();
        }
        const KeyDispatchOutput out = dispatch_process_key(mgr_, input);
        committed_ += out.commit_text;
        // The answer to a key up repeats the composition (the engine rejects the key itself, and
        // the server answers an error for a rejected key while composing): it does not replace
        // what the key down showed unless it changed something.
        if (!key_up || !out.commit_text.empty() || out.composing != last_.composing ||
            out.preedit != last_.preedit) {
            last_ = out;
        }
        return out;
    }

    std::string first_candidate() const {
        const auto& items = last_.presentation.candidates.items;
        return items.empty() ? std::string() : items.front().text;
    }

private:
    SessionManager& mgr_;
    std::uint64_t capabilities_;
    std::uint32_t id_ = 0;
    KeyDispatchOutput last_;
    std::string committed_;
};

// ---------------------------------------------------------------------------------------------

void test_sessions_created_and_destroyed() {
    World world;
    SessionManager& mgr = world.mgr();

    const SessionStart first = start_session(mgr, kMacCapabilities);
    const SessionStart second = start_session(mgr, 0);
    CHECK(first.session_id != 0 && second.session_id != 0 && first.session_id != second.session_id);
    CHECK(first.status == cxxime::IPCStatus::OK);
    CHECK(first.candidate_revision == 1);   // a client with segmented selection starts at 1
    CHECK(second.candidate_revision == 0);
    // start_session adds the key of 混输, which dispatch_process_key reads (1.9.6, issue #150).
    constexpr std::uint64_t kAlways = cxxime::kClientCapabilityMixedShortcut;
    CHECK(mgr.client_capabilities(first.session_id) == (kMacCapabilities | kAlways));
    CHECK(mgr.client_capabilities(second.session_id) == kAlways);
    // A capability this port does not have yet is not kept (VoiceInput, VoiceKey stay off).
    const SessionStart voice = start_session(
        mgr, kMacCapabilities | (1ULL << 40));
    CHECK(mgr.client_capabilities(voice.session_id) == (kMacCapabilities | kAlways));
    end_session(mgr, voice.session_id);

    // The two sessions compose on their own.
    Typist a(mgr, kMacCapabilities, false);
    Typist b(mgr, 0, false);
    a.open();
    b.open();
    a.text("nihao");
    b.text("shi");
    CHECK(a.last().composing && b.last().composing);
    CHECK(a.last().preedit == "ni'hao");
    CHECK(b.last().preedit == "shi");   // no segmented preedit asked for: no boundary marks
    CHECK(a.first_candidate() != b.first_candidate());

    // A destroyed session answers ERR_INVALID_SESSION to everything and the other is untouched.
    end_session(mgr, a.id());
    KeyDispatchInput input;
    input.session_id = a.id();
    input.event.keycode = 'A';
    const KeyDispatchOutput gone = dispatch_process_key(mgr, input);
    CHECK(gone.status == cxxime::IPCStatus::ERR_INVALID_SESSION);
    CHECK(!gone.eaten && !gone.composing);
    CHECK(dispatch_select_candidate(mgr, a.id(), 0, 1).status ==
          cxxime::IPCStatus::ERR_INVALID_SESSION);
    CHECK(dispatch_commit_composition(mgr, a.id()).status == cxxime::IPCStatus::ERR_INVALID_SESSION);
    CHECK(dispatch_clear_composition(mgr, a.id()).status == cxxime::IPCStatus::ERR_INVALID_SESSION);
    CHECK(dispatch_focus_in(mgr, a.id()).status == cxxime::IPCStatus::ERR_INVALID_SESSION);
    CHECK(dispatch_focus_out(mgr, a.id()).status == cxxime::IPCStatus::ERR_INVALID_SESSION);
    CHECK(dispatch_refresh_candidates(mgr, a.id()).status == cxxime::IPCStatus::ERR_INVALID_SESSION);
    CHECK(dispatch_get_status(mgr, a.id()).status == cxxime::IPCStatus::ERR_INVALID_SESSION);
    CHECK(dispatch_set_input_target(mgr, a.id(), "app", "title") ==
          cxxime::IPCStatus::ERR_INVALID_SESSION);
    CHECK(dispatch_set_context(mgr, a.id(), "text", cxxime::kContextTextRead) ==
          cxxime::IPCStatus::ERR_INVALID_SESSION);
    CHECK(mgr.client_capabilities(a.id()) == 0);
    end_session(mgr, a.id());  // twice: nothing
    end_session(mgr, 987654);  // never existed
    b.key('A');
    CHECK(b.last().status == cxxime::IPCStatus::OK && b.last().composing);
    CHECK(b.last().preedit == "shia");

    // A session that is not asked for does not exist; 0 is never a session.
    CHECK(dispatch_get_status(mgr, 0).status == cxxime::IPCStatus::ERR_INVALID_SESSION);

    // Many in a row, composing in the middle: the ids are not reused and nothing is left over.
    std::vector<std::uint32_t> seen;
    for (int i = 0; i < 40; ++i) {
        Typist t(mgr);
        t.text("wo");
        CHECK(t.last().composing);
        seen.push_back(t.id());
        end_session(mgr, t.id());
    }
    std::sort(seen.begin(), seen.end());
    CHECK(std::adjacent_find(seen.begin(), seen.end()) == seen.end());
    end_session(mgr, b.id());
    end_session(mgr, second.session_id);
    end_session(mgr, first.session_id);
}

void test_typing_and_committing() {
    World world;
    Typist t(world.mgr());

    // A phrase, typed whole and committed with the space bar.
    t.text("jintiantianqihenhao");
    CHECK(t.last().composing && t.last().status == cxxime::IPCStatus::OK);
    CHECK(t.last().preedit.find('\'') != std::string::npos);  // syllable boundaries
    CHECK(t.last().presentation.has_syllable_boundaries);
    CHECK(t.last().presentation.logical_preedit.text == u"jintiantianqihenhao");
    CHECK(t.last().presentation.display_preedit.text.size() > 19);
    CHECK(!t.last().presentation.candidates.items.empty());
    CHECK(t.committed().empty());
    const KeyDispatchOutput space = t.key(VK_SPACE);
    CHECK(t.committed() == "\xE4\xBB\x8A\xE5\xA4\xA9\xE5\xA4\xA9\xE6\xB0\x94\xE5\xBE\x88\xE5\xA5\xBD");  // 今天天气很好
    CHECK(space.commit_text == t.committed());
    CHECK(space.eaten && !space.composing);
    CHECK(space.presentation.candidates.items.empty());

    // Every letter of a composition is eaten; with nothing composing a digit is the application's.
    t.clear_committed();
    const KeyDispatchOutput letter = t.key('N');
    CHECK(letter.eaten && letter.composing && letter.result == cxxime::ProcessResult::ACCEPTED);
    t.key('I');
    // Backspace removes a letter, Esc ends the composition, and both are eaten.
    KeyDispatchOutput out = t.key(VK_BACK);
    CHECK(out.eaten && out.composing && out.preedit == "n");
    out = t.key(VK_ESCAPE);
    CHECK(out.eaten && !out.composing && t.committed().empty());
    out = t.key(VK_ESCAPE);          // nothing composing: the application's key
    CHECK(!out.eaten && !out.composing);
    out = t.key(VK_BACK);
    CHECK(!out.eaten);

    // Selecting with a digit equals a click on the same candidate.
    t.text("shi");
    std::string second_text = t.last().presentation.candidates.items.at(1).text;
    t.key('2');
    CHECK(t.committed() == second_text);
    t.clear_committed();
    t.text("shi");   // (the pick is learned: it is the first now)
    second_text = t.last().presentation.candidates.items.at(1).text;
    const KeyDispatchOutput clicked = t.click(1);
    CHECK(clicked.status == cxxime::IPCStatus::OK && t.committed() == second_text);
    CHECK(!clicked.composing);

    // A click that holds the revision of an older page is refused, and the answer is the page
    // that is current; nothing was committed.
    t.clear_committed();
    t.text("shi");
    const std::uint64_t old_revision = t.last().candidate_revision;
    t.text("shi");   // the page changes
    CHECK(t.last().candidate_revision != old_revision);
    const KeyDispatchOutput stale =
        dispatch_select_candidate(world.mgr(), t.id(), 0, old_revision);
    CHECK(stale.status == cxxime::IPCStatus::ERR_STALE_CANDIDATE);
    CHECK(stale.commit_text.empty() && stale.composing);
    CHECK(stale.candidate_revision == t.last().candidate_revision);
    CHECK(stale.preedit == t.last().preedit);
    CHECK(stale.presentation.candidates.items.size() == t.last().presentation.candidates.items.size());
    CHECK(t.committed().empty());
    // A click on a candidate that is not there.
    const KeyDispatchOutput nothing =
        dispatch_select_candidate(world.mgr(), t.id(), 99, t.last().candidate_revision);
    CHECK(nothing.status == cxxime::IPCStatus::ERR_ENGINE_PROCESS_FAILED && nothing.composing);

    // The application takes the composition away: commit as typed / clear.
    const KeyDispatchOutput cleared = dispatch_clear_composition(world.mgr(), t.id());
    CHECK(cleared.status == cxxime::IPCStatus::OK && !cleared.composing);
    t.open();  // a new client
    t.text("nihao");
    CHECK(t.first_candidate() == "\xE4\xBD\xA0\xE5\xA5\xBD");
    const KeyDispatchOutput as_typed = dispatch_commit_composition(world.mgr(), t.id());
    // (The engine commits what the window highlights.)
    CHECK(as_typed.status == cxxime::IPCStatus::OK && as_typed.commit_text == "\xE4\xBD\xA0\xE5\xA5\xBD");
    CHECK(!as_typed.composing);
    t.text("nihao");
    const KeyDispatchOutput focus_out = dispatch_focus_out(world.mgr(), t.id());
    CHECK(!focus_out.composing && focus_out.commit_text.empty());

    // The page: a long list pages with Page Down and the window gets the page numbers.
    Typist p(world.mgr());
    p.text("shi");
    const std::size_t page_size = p.last().presentation.candidates.items.size();
    CHECK(page_size > 0 && page_size <= 7);
    CHECK(p.last().presentation.page_current == 1);
    CHECK(p.last().presentation.page_total >= 2);
    p.key(VK_NEXT);
    CHECK(p.last().presentation.page_current == 2);
    CHECK(p.last().presentation.candidates.page_offset == static_cast<int>(page_size));
    p.key(VK_PRIOR);
    CHECK(p.last().presentation.page_current == 1);

    // Wubi's own mode, switched by the shell: the same requests answer.
    const StatusOutput wubi = dispatch_switch_input_mode(world.mgr(), p.id(), cxxime::InputMode::WUBI);
    CHECK(wubi.status == cxxime::IPCStatus::OK && wubi.ime_status.input_mode == cxxime::InputMode::WUBI);
    Typist w(world.mgr());
    w.text("wqvb");
    CHECK(w.last().composing);
}

void test_status_requests() {
    World world;
    Typist t(world.mgr());
    const std::uint32_t id = t.id();

    StatusOutput status = dispatch_get_status(world.mgr(), id);
    CHECK(status.status == cxxime::IPCStatus::OK && status.ime_status.chinese_mode() && !status.ascii_mode);
    status = dispatch_toggle_chinese(world.mgr(), id);
    CHECK(status.status == cxxime::IPCStatus::OK && status.ascii_mode && !status.ime_status.chinese_mode());
    t.text("hel");  // English now: no pinyin composition of Chinese words
    CHECK(!t.last().presentation.candidates.items.empty() || !t.last().composing);
    status = dispatch_toggle_chinese(world.mgr(), id);
    CHECK(status.ime_status.chinese_mode());
    const bool shape = dispatch_get_status(world.mgr(), id).ime_status.full_shape();
    status = dispatch_toggle_shape(world.mgr(), id);
    CHECK(status.ime_status.full_shape() == !shape);
    const bool punct = dispatch_get_status(world.mgr(), id).ime_status.chinese_punct();
    status = dispatch_toggle_punct(world.mgr(), id);
    CHECK(status.ime_status.chinese_punct() == !punct);
    // Bit 1 alone was the initials style, which Windows 1.8.3 removed (#79): full pinyin now.
    status = dispatch_set_input_style(world.mgr(), id, 4);   // shuangpin
    CHECK(status.status == cxxime::IPCStatus::OK &&
          status.ime_status.pinyin_style() == cxxime::PinyinStyle::kShuangpin);
    status = dispatch_set_input_style(world.mgr(), id, 2);   // the old initials bits
    CHECK(status.status == cxxime::IPCStatus::OK &&
          status.ime_status.pinyin_style() == cxxime::PinyinStyle::kFull);
    status = dispatch_set_input_style(world.mgr(), id, 0);   // full pinyin
    CHECK(status.status == cxxime::IPCStatus::OK);
    status = dispatch_sync_caps_lock(world.mgr(), id, true);
    CHECK(status.status == cxxime::IPCStatus::OK && status.ime_status.caps_lock());
    status = dispatch_sync_caps_lock(world.mgr(), id, false);
    CHECK(!status.ime_status.caps_lock());
    const KeyDispatchOutput mode = dispatch_set_chinese_mode(world.mgr(), id, false);
    CHECK(mode.status == cxxime::IPCStatus::OK && !mode.ime_status.chinese_mode());
    dispatch_set_chinese_mode(world.mgr(), id, true);
    CHECK(dispatch_set_input_target(world.mgr(), id, "com.apple.TextEdit", "Untitled") == cxxime::IPCStatus::OK);
    CHECK(dispatch_set_context(world.mgr(), id, "\xE4\xBD\xA0\xE5\xA5\xBD", cxxime::kContextTextRead) ==
          cxxime::IPCStatus::OK);

    // What was switched is written at the exit and read back at the next start.
    CHECK(world.mgr().save_input_state());
    CHECK(file_exists(world.user_dir() + "/input_state.json"));
    end_session(world.mgr(), id);
    world.restart();
    Typist again(world.mgr());
    const StatusOutput kept = dispatch_get_status(world.mgr(), again.id());
    CHECK(kept.ime_status.full_shape() == !shape);
    CHECK(kept.ime_status.chinese_punct() == !punct);
}

struct RecordingVoice : VoiceHooks {
    std::vector<std::string> calls;
    void toggle(std::uint32_t) override { calls.push_back("toggle"); }
    void finish(std::uint32_t) override { calls.push_back("finish"); }
    void cancel(std::uint32_t) override { calls.push_back("cancel"); }
    std::uint32_t state(std::uint32_t) override { return cxxime::kVoiceListening; }
    void focus_in(std::uint32_t) override { calls.push_back("focus_in"); }
    void focus_out(std::uint32_t) override { calls.push_back("focus_out"); }
    void session_ended(std::uint32_t) override { calls.push_back("ended"); }
};

void test_voice_hooks() {
    World world;
    RecordingVoice voice;
    const SessionStart start = start_session(world.mgr(), kMacCapabilities);
    dispatch_focus_in(world.mgr(), start.session_id, &voice);
    KeyDispatchInput input;
    input.session_id = start.session_id;
    input.event.keycode = 'N';
    // With hooks the voice state is the hooks'; without, voice is idle.
    CHECK(dispatch_process_key(world.mgr(), input, &voice).voice_state == cxxime::kVoiceListening);
    CHECK(dispatch_process_key(world.mgr(), input, nullptr).voice_state == cxxime::kVoiceIdle);
    dispatch_focus_out(world.mgr(), start.session_id, &voice);
    end_session(world.mgr(), start.session_id, &voice);
    CHECK((voice.calls == std::vector<std::string>{"focus_in", "focus_out", "ended"}));
}

// ---------------------------------------------------------------------------------------------

void test_learning_after_restart() {
    World world;
    std::string learned;
    {
        Typist t(world.mgr());
        t.text("shishi");
        const auto& page = t.last().presentation.candidates.items;
        CHECK(page.size() >= 3);
        learned = page.at(2).text;
        CHECK(learned != page.at(0).text);
        CHECK(!page.at(2).learned);
        t.key('3');                  // pick the third
        CHECK(t.committed() == learned);
        t.text("shishi");
        // Learned at once: the pick is first now and marked.
        CHECK(t.first_candidate() == learned);
        CHECK(t.last().presentation.candidates.items.front().learned);
        t.key(VK_ESCAPE);
        end_session(world.mgr(), t.id());
    }
    world.restart();   // the input method quits and starts again
    {
        CHECK(file_exists(world.user_dir() + "/learning_pinyin.tsv"));
        Typist t(world.mgr());
        t.text("shishi");
        CHECK(t.first_candidate() == learned);
        CHECK(t.last().presentation.candidates.items.front().learned);
        // A different input is not changed by it.
        t.key(VK_ESCAPE);
        t.text("nihao");
        CHECK(t.first_candidate() == "\xE4\xBD\xA0\xE5\xA5\xBD");
        t.key(VK_ESCAPE);
        // A click on a candidate of a later page is learned the same way.
        t.text("shi");
        t.key(VK_NEXT);
        const std::string from_page_two = t.last().presentation.candidates.items.at(0).text;
        t.click(0);
        CHECK(t.committed().size() > 0);
        end_session(world.mgr(), t.id());
        (void)from_page_two;
    }
    world.restart();
    {
        Typist t(world.mgr());
        t.text("shi");
        CHECK(t.first_candidate().size() > 0);
        t.key(VK_ESCAPE);
        end_session(world.mgr(), t.id());
    }
}

// ---------------------------------------------------------------------------------------------

// The settings path of the shell: ConfigStore, ConfigWriteCoordinator and SessionManager wired as
// ServerApp wires them (prepare, write, apply), with the session composing while it runs.
void test_config_apply_while_composing() {
    World world(true);   // the settings file does not say laya is off: its default is on
    const std::string base = cxxime::data_path("default.json");
    const std::string user = cxxime::user_data_path("default.json");
    ConfigStore store;
    std::shared_ptr<const cxxime::Config> loaded;
    unsigned long error = 0;
    CHECK(store.initialize(base, user, cxxime::data_path("themes.json"), &loaded, &error));
    CHECK(loaded && loaded->page_size == 7);

    std::atomic<int> prepared{0}, applied{0}, cancelled{0};
    std::atomic<std::thread::id> apply_thread{std::thread::id()};
    ConfigWriteCoordinator writer;
    SessionManager& mgr = world.mgr();
    CHECK(writer.start(
        &store,
        [&](const std::shared_ptr<const cxxime::Config>& config) {
            apply_thread = std::this_thread::get_id();
            if (!mgr.apply_config(config)) {
                mgr.cancel_prepared_config();
                return;
            }
            ++applied;
        },
        [&](const std::shared_ptr<const cxxime::Config>& config, unsigned long* code) {
            ++prepared;
            return mgr.prepare_config(config, code);
        },
        [&]() {
            ++cancelled;
            mgr.cancel_prepared_config();
        }));

    Typist t(mgr);
    t.text("shishi");
    CHECK(t.last().composing && t.last().presentation.candidates.items.size() == 7);
    const std::uint32_t id = t.id();

    // The settings window changes the page size. The main thread only queues it.
    const auto before = Clock::now();
    CHECK(writer.enqueue_patch("{\"engine\":{\"page_size\":5}}"));
    const auto queued_in = std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now() - before);
    CHECK(queued_in.count() < 200);  // it does not wait for the write or the new dictionaries
    // (Typing while the writer works is exercised below, from another thread. Here nothing is typed
    // between the queueing and the apply, so that what the apply does to the composition is exact.)
    CHECK(wait_for([&] { return applied.load() == 1; }, 20000));
    CHECK(apply_thread.load() != std::this_thread::get_id());  // the writer thread applied it
    CHECK(prepared.load() == 1 && cancelled.load() == 0);
    // The next key sees the new settings: 5 to a page, same composition around the new letter.
    t.key('C');
    CHECK(t.last().status == cxxime::IPCStatus::OK && t.last().composing);
    // Applying settings rebuilds the engine pipeline; on macOS the open composition is carried
    // over (Engine::apply_runtime_state(.., true)) because its letters mean the same, so the new
    // letter continues it. (The Windows server drops the composition there. A change after which
    // the letters would mean something else ends it: `config change keeps or ends it`.)
    CHECK(t.last().presentation.candidates.items.size() <= 5);
    CHECK(letters_of(t.last().preedit) == "shishic");
    t.key(VK_ESCAPE);
    CHECK(!t.last().composing);
    t.text("shi");
    CHECK(t.last().presentation.candidates.items.size() == 5);
    // The settings were written for the next start.
    CHECK(read_file(user).find("\"page_size\": 5") != std::string::npos ||
          read_file(user).find("\"page_size\":5") != std::string::npos);
    CHECK(file_exists(user));

    // A patch that does not hold is refused (as the settings window is told) and changes nothing,
    // while a composition is open.
    t.text("shi");
    std::string json;
    error = 0;
    CHECK(!writer.submit(cxxime::UserConfigMutationKind::kMergePatch, "{\"engine\":", &json, &error));
    CHECK(error == EILSEQ);   // errno on macOS (ipc/include/cxxime/control_error_codes.h)
    error = 0;
    CHECK(!writer.submit(cxxime::UserConfigMutationKind::kMergePatch, "[1]", &json, &error));
    CHECK(error == EILSEQ);
    CHECK(applied.load() == 1);
    t.key('A');
    CHECK(t.last().composing && t.last().presentation.candidates.items.size() <= 5);

    // A change that rebuilds the dictionaries: another pinyin scheme, with a session composing and
    // another one typing from this thread while the writer prepares it.
    std::atomic<bool> typing{true};
    std::atomic<int> typed{0};
    std::atomic<int> typer_wrong{0};
    std::atomic<bool> changing{false};
    std::thread typer([&] {
        Typist other(mgr);
        while (typing) {
            const bool before_change = !changing.load();
            other.text("nihao");
            // Until the change starts the session types as before; once it is applied the input
            // style differs and the composition may be cut by the rebuild, so nothing is asserted.
            if (before_change && !changing.load() &&
                (!other.last().composing || other.last().presentation.candidates.items.empty())) {
                ++typer_wrong;
            }
            other.key(VK_ESCAPE);
            ++typed;
        }
        end_session(mgr, other.id());
    });
    std::string result_json;
    unsigned long result_error = 0;
    CHECK(wait_for([&] { return typed.load() > 3; }, 5000));  // it types before the change
    changing = true;
    const bool ok = writer.submit(cxxime::UserConfigMutationKind::kMergePatch,
                                  "{\"engine\":{\"page_size\":9,\"input_style\":\"shuangpin\"}}",
                                  &result_json, &result_error);
    typing = false;
    typer.join();
    CHECK(ok && result_error == 0);
    CHECK(typer_wrong.load() == 0);
    CHECK(applied.load() == 2);
    // (Until 1.8.3 the change was to the initials style, which Windows removed (#79): "initials"
    // now reads as full pinyin and would change no scheme. Shuangpin does: Xiaohe "bjdx" is ban die.)
    CHECK(dispatch_get_status(mgr, t.id()).ime_status.pinyin_style() == cxxime::PinyinStyle::kShuangpin);
    t.key(VK_ESCAPE);
    t.text("bjdx");
    CHECK(t.last().composing && !t.last().presentation.candidates.items.empty());

    // The snapshot of the user's file, as the settings window asks for it.
    std::string user_json;
    CHECK(writer.snapshot_user_config(&user_json, &error));
    CHECK(user_json.find("page_size") != std::string::npos);

    writer.stop();
    CHECK(!writer.enqueue_patch("{}"));
    // After the stop the session still types.
    t.key(VK_ESCAPE);
    t.text("ni");
    CHECK(t.last().composing);
    end_session(mgr, id);
}

// What a settings change does to an open composition on macOS (Engine::apply_runtime_state(.., true)
// through SessionManager::apply_config):
//   * a change that leaves the letters meaning what they meant (a page size, any other setting)
//     keeps the composition: the letters, the cursor, the page, the highlight, the picks;
//   * a change after which the letters would mean something else (the shuangpin scheme in use, the
//     input mode) ends it: nothing is committed, the engine has no composition, and the next key
//     starts a new one. (The Windows server drops the composition on every change.)
void test_config_change_keeps_or_ends_composition() {
    World world;
    SessionManager& mgr = world.mgr();
    auto changed = [&](const std::function<void(cxxime::Config&)>& change) {
        auto next = std::make_shared<cxxime::Config>(*world.config());
        change(*next);
        CHECK(mgr.apply_config(next));
    };

    {   // Kept: another page size, with the highlight and the cursor as they were.
        Typist t(mgr);
        t.text("shishi");
        t.key(VK_DOWN);
        t.key(VK_LEFT);
        const std::size_t cursor = t.last().preedit_cursor_bytes;
        CHECK(t.last().presentation.candidates.highlighted == 1);
        changed([](cxxime::Config& config) { config.page_size = 5; });
        // The engine still has the composition: the notice of the shell would find it.
        CHECK(dispatch_refresh_candidates(mgr, t.id()).status == cxxime::IPCStatus::OK);
        t.key(VK_RIGHT);
        CHECK(t.last().status == cxxime::IPCStatus::OK && t.last().composing);
        CHECK(letters_of(t.last().preedit) == "shishi");
        CHECK(t.last().presentation.candidates.items.size() <= 5);
        CHECK(t.last().preedit_cursor_bytes > cursor);
        CHECK(t.last().presentation.candidates.highlighted == 1);
        t.key('C');
        CHECK(letters_of(t.last().preedit) == "shishic");
        t.key(VK_ESCAPE);
        CHECK(!t.last().composing);
        end_session(mgr, t.id());
    }
    {   // Kept: a setting that changes nothing the composition reads.
        Typist t(mgr);
        t.text("nihao");
        changed([](cxxime::Config&) {});
        t.key('A');
        CHECK(t.last().composing && letters_of(t.last().preedit) == "nihaoa");
        t.key(VK_ESCAPE);
        end_session(mgr, t.id());
    }
    {   // Ended: the shuangpin scheme in use is another one. The session reads shuangpin by the
        // style key while the settings still say full pinyin (`style ahead of the settings`), so
        // that what ends the composition is the other scheme's spelling table, not the style:
        // the engine keeps the session's style across the swap and only the scheme differs.
        CHECK(world.config()->pinyin_style == cxxime::PinyinStyle::kFull);
        Typist t(mgr);
        CHECK(dispatch_set_input_style(mgr, t.id(), 4).status == cxxime::IPCStatus::OK);  // shuangpin
        t.text("uigu");
        CHECK(t.last().composing && !t.last().presentation.candidates.items.empty());
        t.clear_committed();
        changed([](cxxime::Config& config) {
            config.shuangpin_scheme = config.shuangpin_scheme == "ziranma_shuangpin"
                                          ? "xiaohe_shuangpin" : "ziranma_shuangpin";
        });
        // The engine has no composition any more (the shell's notice ends the marked text), and
        // nothing was committed or taught.
        CHECK(dispatch_refresh_candidates(mgr, t.id()).status ==
              cxxime::IPCStatus::ERR_ENGINE_PROCESS_FAILED);
        t.key('A');
        CHECK(t.last().status == cxxime::IPCStatus::OK && t.last().composing);
        CHECK(letters_of(t.last().preedit) == "a");
        CHECK(t.committed().empty());
        t.key(VK_ESCAPE);
        CHECK(!t.last().composing);
        // The style is still shuangpin.
        CHECK(dispatch_get_status(mgr, t.id()).ime_status.pinyin_style() ==
              cxxime::PinyinStyle::kShuangpin);
        end_session(mgr, t.id());
    }
    {   // Kept: initials, a style Windows 1.8.3 removed (#79), reads as full pinyin, so settings
        // that name it are no change of the style.
        Typist t(mgr);
        CHECK(dispatch_set_input_style(mgr, t.id(), 0).status == cxxime::IPCStatus::OK);
        t.text("nihao");
        CHECK(t.last().composing && !t.last().presentation.candidates.items.empty());
        changed([](cxxime::Config& config) { config.pinyin_style = cxxime::PinyinStyle::kInitials; });
        CHECK(dispatch_refresh_candidates(mgr, t.id()).status == cxxime::IPCStatus::OK);
        // The status still names the old value, as on Windows (the server keeps the configuration's
        // style); the input method shows it as full pinyin.
        CHECK(t.last().composing);
        t.key(VK_ESCAPE);
        end_session(mgr, t.id());
    }
    {   // Ended: the input mode is Wubi now.
        Typist t(mgr);
        CHECK(dispatch_set_input_style(mgr, t.id(), 0).status == cxxime::IPCStatus::OK);
        t.text("nihao");
        CHECK(t.last().composing);
        changed([](cxxime::Config& config) { config.input_mode = 1; });
        CHECK(dispatch_refresh_candidates(mgr, t.id()).status ==
              cxxime::IPCStatus::ERR_ENGINE_PROCESS_FAILED);
        t.key('A');
        CHECK(t.last().composing && letters_of(t.last().preedit) == "a");
        t.key(VK_ESCAPE);
        end_session(mgr, t.id());
    }
}

// ---------------------------------------------------------------------------------------------

void test_two_sessions_from_two_threads() {
    World world;
    SessionManager& mgr = world.mgr();
    std::atomic<int> wrong_a{0}, wrong_b{0};
    constexpr int kRounds = 60;
    std::thread thread_a([&] {
        Typist t(mgr);
        for (int i = 0; i < kRounds; ++i) {
            t.clear_committed();
            t.text("nihao");
            const KeyDispatchOutput out = t.key(VK_SPACE);
            if (t.committed() != "\xE4\xBD\xA0\xE5\xA5\xBD" || out.composing || !out.eaten) ++wrong_a;
        }
        end_session(mgr, t.id());
    });
    std::thread thread_b([&] {
        Typist t(mgr);
        for (int i = 0; i < kRounds; ++i) {
            t.text("woshi");
            if (!t.last().composing || t.last().preedit.find("wo'shi") != 0) ++wrong_b;
            t.key(VK_ESCAPE);
            if (t.last().composing || !t.committed().empty()) ++wrong_b;
        }
        end_session(mgr, t.id());
    });
    // The main thread makes and drops sessions meanwhile (a client coming and going).
    for (int i = 0; i < 25; ++i) {
        Typist t(mgr);
        t.text("ni");
        end_session(mgr, t.id());
    }
    thread_a.join();
    thread_b.join();
    CHECK(wrong_a.load() == 0);
    CHECK(wrong_b.load() == 0);
}

void test_destroy_while_typing() {
    World world;
    SessionManager& mgr = world.mgr();
    for (int round = 0; round < 20; ++round) {
        Typist t(mgr);
        const std::uint32_t id = t.id();
        std::atomic<bool> started{false};
        std::atomic<int> ok_after_error{0};
        std::atomic<int> answers{0};
        std::atomic<int> wrong{0};
        std::thread typist([&] {
            bool gone = false;
            const std::string keys = "shishinihao";
            for (int n = 0; n < 4000 && !gone; ++n) {
                KeyDispatchInput input;
                input.session_id = id;
                input.event.keycode = vk_for(keys[static_cast<std::size_t>(n) % keys.size()]);
                const KeyDispatchOutput out = dispatch_process_key(mgr, input);
                started = true;
                ++answers;
                if (out.status == cxxime::IPCStatus::ERR_INVALID_SESSION) {
                    gone = true;
                    if (out.eaten || out.composing) ++wrong;
                } else if (out.status != cxxime::IPCStatus::OK) {
                    ++wrong;
                }
                if (n % 17 == 16) {
                    KeyDispatchInput esc;
                    esc.session_id = id;
                    esc.event.keycode = VK_ESCAPE;
                    dispatch_process_key(mgr, esc);
                }
            }
            // Once it is gone it stays gone, for every kind of request.
            for (int i = 0; i < 20; ++i) {
                KeyDispatchInput input;
                input.session_id = id;
                input.event.keycode = 'N';
                if (dispatch_process_key(mgr, input).status == cxxime::IPCStatus::OK) ++ok_after_error;
            }
        });
        wait_for([&] { return started.load(); }, 5000);
        std::this_thread::sleep_for(std::chrono::microseconds(100 * (round % 7)));
        end_session(mgr, id);
        typist.join();
        CHECK(wrong.load() == 0);
        CHECK(ok_after_error.load() == 0);
        CHECK(answers.load() > 0);
        CHECK(dispatch_process_key(mgr, KeyDispatchInput{id, {}, false, 0, false}).status ==
              cxxime::IPCStatus::ERR_INVALID_SESSION);
    }
}

void test_reload_while_typing() {
    World world;
    SessionManager& mgr = world.mgr();
    Typist t(mgr);
    const std::string nihao = "\xE4\xBD\xA0\xE5\xA5\xBD";

    std::atomic<bool> reloading{false};
    std::atomic<int> reloads_done{0};
    std::atomic<int> reload_failed{0};
    std::thread reloader([&] {
        for (int i = 0; i < 3; ++i) {
            reloading = true;
            if (mgr.reload_dictionaries() != cxxime::IPCStatus::OK) ++reload_failed;
            reloading = false;
            ++reloads_done;
            std::this_thread::sleep_for(std::chrono::milliseconds(20));
        }
    });
    long long keys_during_reload = 0;
    long long worst_us = 0;
    int wrong = 0;
    int cut_by_reload = 0;
    int created_during_reload = 0;
    while (reloads_done.load() < 3) {
        const bool in_reload = reloading.load();
        const int done_before = reloads_done.load();
        const auto start = Clock::now();
        t.key(VK_ESCAPE);
        t.clear_committed();
        t.text("nihao");
        const std::string first = t.first_candidate();
        t.key(VK_SPACE);
        const auto us = std::chrono::duration_cast<std::chrono::microseconds>(Clock::now() - start).count();
        worst_us = std::max<long long>(worst_us, us);
        if (in_reload && reloading.load()) ++keys_during_reload;
        // The swap of the new dictionaries into this session rebuilds its engine pipeline and
        // reads an open composition again from the letters typed; a phrase typed across that
        // instant comes out whole. `touched` only tells which phrases overlapped a reload.
        const bool touched = in_reload || reloading.load() || reloads_done.load() != done_before;
        const bool right =
            t.committed().size() >= nihao.size() &&
            t.committed().compare(t.committed().size() - nihao.size(), nihao.size(), nihao) == 0;
        if (touched) {
            if (!right) ++cut_by_reload;
        } else if (!right) {
            ++wrong;
            std::printf("first='%s' committed='%s'\n", first.c_str(), t.committed().c_str());
        }
        if (in_reload && reloading.load()) {
            // A client coming and going in the middle of a reload does not wait for it either.
            const auto s2 = Clock::now();
            Typist extra(mgr);
            end_session(mgr, extra.id());
            worst_us = std::max<long long>(
                worst_us,
                std::chrono::duration_cast<std::chrono::microseconds>(Clock::now() - s2).count());
            ++created_during_reload;
        }
    }
    reloader.join();
    CHECK(reload_failed.load() == 0);
    CHECK(wrong == 0);
    // A composition is kept across the swap (Engine::apply_runtime_state(.., true)): no phrase
    // is cut by it.
    CHECK(cut_by_reload == 0);
    // Typing went on during the reloads (a reload takes 100 ms or more): the keys did not wait.
    CHECK(keys_during_reload > 0);
    CHECK(created_during_reload > 0);
    std::printf("reload while typing: %lld keys during reloads, %d phrases cut by the swap, "
                "worst key or session call %.1f ms\n",
                keys_during_reload, cut_by_reload, worst_us / 1000.0);
    // Far below one reload; generous, so that a loaded machine does not fail it.
    CHECK(worst_us < 1000 * 1000);
    // And the session is as before afterwards.
    t.clear_committed();
    t.text("nihao");
    CHECK(t.first_candidate() == nihao);
    t.key(VK_SPACE);
    CHECK(t.committed() == nihao);
    end_session(mgr, t.id());
}

// A dictionary reload while a composition is open: the new runtime is applied by the reload
// thread or by the next key (whichever takes the session's lock first); either way the
// composition continues and no key is lost.
void test_reload_keeps_composition() {
    World world;
    SessionManager& mgr = world.mgr();
    const std::string nihao = "\xE4\xBD\xA0\xE5\xA5\xBD";
    auto reload = [&] { CHECK(mgr.reload_dictionaries() == cxxime::IPCStatus::OK); };

    {   // The letters typed before the reload are not lost.
        Typist t(mgr);
        t.text("ni");
        CHECK(letters_of(t.last().preedit) == "ni");
        const std::uint64_t revision = t.last().candidate_revision;
        reload();
        t.key('H');
        CHECK(t.last().status == cxxime::IPCStatus::OK && t.last().composing);
        CHECK(letters_of(t.last().preedit) == "nih");
        CHECK(!t.last().presentation.candidates.items.empty());
        CHECK(t.last().candidate_revision > revision);
        end_session(mgr, t.id());
    }
    {   // A phrase typed across the reload commits whole, and the Space is not swallowed.
        Typist t(mgr);
        t.text("nihao");
        reload();
        const KeyDispatchOutput out = t.key(VK_SPACE);
        CHECK(out.status == cxxime::IPCStatus::OK && out.eaten);
        CHECK(t.committed() == nihao);
        CHECK(!t.last().composing);
        end_session(mgr, t.id());
    }
    {   // The reload comes right after the letters, before any other key; twice. What is
        // asserted is the answer to a key sent after them (`t.last()` before it is the answer of
        // the last letter, from before the reloads).
        Typist t(mgr);
        t.text("nihao");
        const std::uint64_t before = t.last().candidate_revision;
        reload();
        reload();
        const KeyDispatchOutput out = t.key(VK_END);
        CHECK(out.status == cxxime::IPCStatus::OK && out.composing && out.eaten);
        CHECK(letters_of(out.preedit) == "nihao");
        CHECK(!out.presentation.candidates.items.empty() &&
              out.presentation.candidates.items.front().text == nihao);
        CHECK(out.candidate_revision > before);  // the page shown is the new runtime's
        t.key('A');
        CHECK(letters_of(t.last().preedit) == "nihaoa");
        t.key(VK_ESCAPE);
        CHECK(!t.last().composing);
        end_session(mgr, t.id());
    }
    {   // The cursor stays where it was among the letters.
        Typist t(mgr);
        t.text("nhao");
        t.key(VK_LEFT);
        t.key(VK_LEFT);
        t.key(VK_LEFT);
        const std::size_t cursor = t.last().preedit_cursor_bytes;
        CHECK(cursor < t.last().preedit.size());
        reload();
        t.key('I');
        CHECK(letters_of(t.last().preedit) == "nihao");
        t.key(VK_SPACE);
        CHECK(t.committed().find(nihao) != std::string::npos);
        end_session(mgr, t.id());
    }
    {   // A stale click on the page shown before the reload is refused, the page now is shown.
        Typist t(mgr);
        t.text("ni");
        const std::uint64_t old_revision = t.last().candidate_revision;
        reload();
        const KeyDispatchOutput out = dispatch_select_candidate(mgr, t.id(), 0, old_revision);
        CHECK(out.status == cxxime::IPCStatus::ERR_STALE_CANDIDATE);
        CHECK(out.commit_text.empty());
        CHECK(out.candidate_revision > old_revision);
        CHECK(!out.presentation.candidates.items.empty());
        end_session(mgr, t.id());
    }
    {   // U mode: the prefix is kept, and the next letter continues it.
        Typist t(mgr);
        t.key('U');
        CHECK(t.last().composing && t.last().preedit == "u");
        reload();
        t.key('A');
        CHECK(t.last().status == cxxime::IPCStatus::OK && t.last().composing);
        CHECK(t.last().preedit == "ua");
        t.key(VK_ESCAPE);
        CHECK(!t.last().composing);
        end_session(mgr, t.id());
    }
    {   // An English word begun with Shift + letter stays too (1.9.5; before, it was dropped).
        Typist t(mgr);
        t.key('A', cxxime::kKeyModifierShift);
        CHECK(t.last().composing && t.last().preedit == "A");
        reload();
        t.key('B');
        CHECK(t.last().composing && t.last().preedit == "Ab");
        t.key(VK_ESCAPE);
        end_session(mgr, t.id());
    }
    // The reload thread and a typing thread meet: nothing is lost whatever the order.
    {
        Typist t(mgr);
        std::atomic<bool> stop{false};
        std::thread reloader([&] {
            while (!stop) {
                mgr.reload_dictionaries();
                std::this_thread::sleep_for(std::chrono::milliseconds(5));
            }
        });
        int wrong = 0;
        for (int i = 0; i < 60; ++i) {
            t.clear_committed();
            t.text("nihao");
            t.key(VK_SPACE);
            if (t.committed() != nihao) ++wrong;
        }
        stop = true;
        reloader.join();
        CHECK(wrong == 0);
        end_session(mgr, t.id());
    }
    {   // Wubi: the same (the mode is shared by every session: last).
        Typist p(mgr);
        const StatusOutput wubi = dispatch_switch_input_mode(mgr, p.id(), cxxime::InputMode::WUBI);
        CHECK(wubi.status == cxxime::IPCStatus::OK);
        Typist w(mgr);
        w.text("wqv");
        CHECK(w.last().composing);
        reload();
        w.key('B');
        CHECK(w.last().composing && w.last().preedit == "wqvb");
        end_session(mgr, w.id());
        end_session(mgr, p.id());
    }
}

std::vector<std::string> item_texts(const KeyDispatchOutput& out) {
    std::vector<std::string> texts;
    for (const auto& item : out.presentation.candidates.items) texts.push_back(item.text);
    return texts;
}

// Clicks the candidate `text`, on whichever of the first pages it is.
bool click_text(Typist& t, const std::string& text) {
    for (int page = 0; page < 20; ++page) {
        const auto items = item_texts(t.last());
        for (std::size_t i = 0; i < items.size(); ++i) {
            if (items[i] != text) continue;
            t.click(static_cast<int>(i));
            return true;
        }
        t.key(VK_NEXT);
        if (item_texts(t.last()) == items) return false;  // the last page
    }
    return false;
}

// A reload under an open composition keeps what the user sees: the page, the highlighted
// candidate and the words already picked (Engine::apply_runtime_state(.., true)). Every case
// types, notes the answer, reloads, and sends a key that changes nothing (End, with the cursor at
// the end): the answer to it is what the engine holds after the swap, which the next key acts on.
void test_reload_keeps_highlight_page_and_picks() {
    World world;
    SessionManager& mgr = world.mgr();
    auto reload = [&] { CHECK(mgr.reload_dictionaries() == cxxime::IPCStatus::OK); };

    {   // The highlight (Down, Down) stays: Space then commits the third candidate, not the first.
        Typist t(mgr);
        t.text("shi");
        const std::vector<std::string> page1 = item_texts(t.last());
        CHECK(page1.size() >= 4);
        t.key(VK_DOWN);
        t.key(VK_DOWN);
        const KeyDispatchOutput before = t.last();
        CHECK(before.presentation.candidates.highlighted == 2);
        reload();
        const KeyDispatchOutput out = t.key(VK_END);
        CHECK(out.status == cxxime::IPCStatus::OK && out.composing);
        CHECK(item_texts(out) == page1);
        CHECK(out.presentation.candidates.highlighted == 2);
        CHECK(out.presentation.page_current == 1);
        t.clear_committed();
        t.key(VK_SPACE);
        CHECK(t.committed() == page1[2]);
        CHECK(t.committed() != page1[0]);
        end_session(mgr, t.id());
    }
    {   // The page (Page Down) stays, with its highlight, and the way back works.
        Typist t(mgr);
        t.text("shi");
        const std::vector<std::string> page1 = item_texts(t.last());
        t.key(VK_NEXT);
        const std::vector<std::string> page2 = item_texts(t.last());
        CHECK(t.last().presentation.page_current == 2);
        CHECK(page2.size() >= 2 && page2 != page1);
        t.key(VK_DOWN);
        CHECK(t.last().presentation.candidates.highlighted == 1);
        reload();
        const KeyDispatchOutput out = t.key(VK_END);
        CHECK(out.status == cxxime::IPCStatus::OK && out.composing);
        CHECK(out.presentation.page_current == 2);
        CHECK(item_texts(out) == page2);
        CHECK(out.presentation.candidates.highlighted == 1);
        CHECK(out.presentation.candidates.page_offset == t.last().presentation.candidates.page_offset);
        // The digit picks on the page that is shown.
        const KeyDispatchOutput back = t.key(VK_PRIOR);
        CHECK(back.presentation.page_current == 1);
        CHECK(item_texts(back) == page1);
        t.key(VK_NEXT);
        CHECK(item_texts(t.last()) == page2);
        t.clear_committed();
        t.key('1');
        CHECK(t.committed() == page2[0]);
        end_session(mgr, t.id());
    }
    {   // A digit right after the reload picks from the page the user is on.
        Typist t(mgr);
        t.text("shi");
        t.key(VK_NEXT);
        const std::vector<std::string> page2 = item_texts(t.last());
        reload();
        t.clear_committed();
        t.key('2');
        CHECK(page2.size() >= 2 && t.committed() == page2[1]);
        end_session(mgr, t.id());
    }
    {   // Two pages deep.
        Typist t(mgr);
        t.text("shi");
        t.key(VK_NEXT);
        t.key(VK_NEXT);
        const KeyDispatchOutput deep = t.last();
        CHECK(deep.presentation.page_current == 3);
        reload();
        const KeyDispatchOutput out = t.key(VK_END);
        CHECK(out.presentation.page_current == 3);
        CHECK(item_texts(out) == item_texts(deep));
        t.key(VK_PRIOR);
        CHECK(t.last().presentation.page_current == 2);
        t.key(VK_PRIOR);
        CHECK(t.last().presentation.page_current == 1);
        end_session(mgr, t.id());
    }
    // (A pick teaches: the next cases start from user data of their own.)
    {   // A word already picked stays picked, with the highlight on the rest.
        World fresh;
        SessionManager& mgr = fresh.mgr();
        auto reload = [&] { CHECK(mgr.reload_dictionaries() == cxxime::IPCStatus::OK); };
        Typist t(mgr);
        t.text("nihao");
        CHECK(click_text(t, "\xE4\xBD\xA0"));  // 你
        CHECK(t.last().composing && t.last().converted_prefix_bytes == 3);
        t.key(VK_DOWN);
        const KeyDispatchOutput before = t.last();
        const int highlighted = before.presentation.candidates.highlighted;
        CHECK(highlighted == 1);
        reload();
        const KeyDispatchOutput out = t.key(VK_END);
        CHECK(out.status == cxxime::IPCStatus::OK && out.composing);
        CHECK(out.preedit == before.preedit);
        CHECK(out.converted_prefix_bytes == 3);
        CHECK(item_texts(out) == item_texts(before));
        CHECK(out.presentation.candidates.highlighted == highlighted);
        t.clear_committed();
        t.key(VK_SPACE);
        CHECK(t.committed() == "\xE4\xBD\xA0" + item_texts(before)[static_cast<std::size_t>(highlighted)]);
        end_session(mgr, t.id());
    }
    {   // The word picked, then a letter after the reload: the pick is still there.
        World fresh;
        SessionManager& mgr = fresh.mgr();
        auto reload = [&] { CHECK(mgr.reload_dictionaries() == cxxime::IPCStatus::OK); };
        Typist t(mgr);
        t.text("nihao");
        CHECK(click_text(t, "\xE4\xBD\xA0"));
        reload();
        t.key('A');
        CHECK(t.last().composing && t.last().converted_prefix_bytes == 3);
        CHECK(t.last().preedit.compare(0, 3, "\xE4\xBD\xA0") == 0);
        CHECK(letters_of(t.last().preedit) == "haoa");
        end_session(mgr, t.id());
    }
    {   // The cursor, the pick and the highlight together; Escape ends it as ever.
        Typist t(mgr);
        t.text("shishi");
        t.key(VK_DOWN);
        t.key(VK_LEFT);
        const std::size_t cursor = t.last().preedit_cursor_bytes;
        const int highlighted = t.last().presentation.candidates.highlighted;
        CHECK(highlighted == 1);
        reload();
        // Left and Right: the cursor comes back to where it was only if the reload kept it.
        t.key(VK_LEFT);
        CHECK(t.last().preedit_cursor_bytes < cursor);
        t.key(VK_RIGHT);
        CHECK(t.last().composing);
        CHECK(t.last().preedit_cursor_bytes == cursor);
        t.key(VK_ESCAPE);
        CHECK(!t.last().composing);
        end_session(mgr, t.id());
    }
}

// ---------------------------------------------------------------------------------------------
// What a reload (or a settings change: both go through Engine::apply_runtime_state(.., true))
// does to the page, the highlight, the style and the other kinds of composition.

std::string joined(const std::vector<std::string>& texts) {
    std::string all;
    for (const auto& text : texts) all += text + "|";
    return all;
}

// The first page of `letters` typed in a session of its own with `page_size` to a page, and what
// Page Down then shows (page number, texts). The settings are applied before the session exists.
struct PageDownProbe {
    std::vector<std::string> first;
    std::vector<std::string> after;
    std::uint32_t page_after = 0;
    bool advanced() const { return page_after == 2; }
    bool at_end() const { return page_after == 1 && after == first; }
};

void set_page_size(World& world, int page_size) {
    auto next = std::make_shared<cxxime::Config>(*world.config());
    next->page_size = page_size;
    CHECK(world.mgr().apply_config(next));
}

PageDownProbe probe_page_down(World& world, const std::string& letters, int page_size) {
    set_page_size(world, page_size);
    Typist t(world.mgr());
    t.text(letters);
    PageDownProbe probe;
    probe.first = item_texts(t.last());
    const KeyDispatchOutput out = t.key(VK_NEXT);
    probe.after = item_texts(out);
    probe.page_after = out.presentation.page_current;
    end_session(world.mgr(), t.id());
    return probe;
}

// The highlight is an index on the page: a page that is shorter after the reload (a settings
// change to fewer candidates a page) clamps it to the last candidate, and Space commits that one.
void test_reload_clamps_highlight() {
    World world;
    SessionManager& mgr = world.mgr();
    Typist t(mgr);
    t.text("shi");
    for (int i = 0; i < 6; ++i) t.key(VK_DOWN);
    CHECK(t.last().presentation.candidates.items.size() == 7);   // page_size 7 in default.json
    CHECK(t.last().presentation.candidates.highlighted == 6);
    set_page_size(world, 3);
    const KeyDispatchOutput out = t.key(VK_END);
    CHECK(out.status == cxxime::IPCStatus::OK && out.composing);
    CHECK(out.presentation.candidates.items.size() == 3);
    CHECK(out.presentation.candidates.highlighted == 2);   // 6 clamped to the last of 3
    const std::vector<std::string> page = item_texts(out);
    t.clear_committed();
    t.key(VK_SPACE);
    CHECK(page.size() == 3 && t.committed() == page[2]);
    end_session(mgr, t.id());
}

// The walk to the page the user was on stops where the new runtime has no such page, and what it
// stops on is a page like any other: the first candidate highlighted (not the old index), the
// letters the same.
void test_reload_stops_on_the_last_page_that_exists() {
    World world;
    SessionManager& mgr = world.mgr();
    // An input of a few candidates only (a syllable that few words have): all on one page at 9 a
    // page, on three or four at 2.
    std::string letters;
    for (const char* candidate : {"nei", "eng", "kei", "hei", "ei", "dei", "gei"}) {
        const PageDownProbe probe = probe_page_down(world, candidate, 9);
        if (probe.at_end() && probe.first.size() >= 4 && probe.first.size() < 9) {
            letters = candidate;
            break;
        }
    }
    CHECK(!letters.empty());   // none of them is short any more: the dictionaries changed
    set_page_size(world, 2);
    Typist t(mgr);
    t.text(letters);
    t.key(VK_NEXT);
    CHECK(t.last().presentation.page_current == 2);
    t.key(VK_DOWN);
    CHECK(t.last().presentation.candidates.highlighted == 1);   // the second of the page
    set_page_size(world, 9);
    const KeyDispatchOutput out = t.key(VK_END);
    CHECK(out.status == cxxime::IPCStatus::OK && out.composing);
    CHECK(letters_of(out.preedit) == letters);
    CHECK(out.presentation.page_current == 1);
    CHECK(out.presentation.candidates.highlighted == 0);   // not 1: it is not the page it was on
    set_page_size(world, 9);
    Typist control(mgr);
    control.text(letters);
    CHECK(item_texts(out) == item_texts(control.last()));
    end_session(mgr, control.id());
    end_session(mgr, t.id());
}

// Inputs whose second page used to be asked of a list that did not agree with the first page's
// (before 1.8.0 the sequence was then invalid and the composition went back to its first page).
// The later pages are now built from the first page (Engine::translate_later_page): Page Down
// moves on, and the walk after a reload reaches the page the user was on, with nothing of the
// first page shown again.
void test_reload_walks_to_a_later_page_built_from_the_first() {
    World world;
    SessionManager& mgr = world.mgr();
    std::string letters;
    PageDownProbe at_nine;
    for (const char* candidate : {"youxiangde", "haorenke", "youxiangguo", "haorensi", "youxiangke"}) {
        const PageDownProbe big = probe_page_down(world, candidate, 9);
        const PageDownProbe small = probe_page_down(world, candidate, 5);
        if (big.advanced() && small.advanced() && big.after.size() >= 2) {
            letters = candidate;
            at_nine = big;
            break;
        }
    }
    CHECK(!letters.empty());   // none of them has a second page any more: the dictionaries changed
    if (letters.empty()) return;
    for (const std::string& text : at_nine.after) {
        CHECK(std::find(at_nine.first.begin(), at_nine.first.end(), text) == at_nine.first.end());
    }

    set_page_size(world, 5);
    Typist t(mgr);
    t.text(letters);
    t.key(VK_NEXT);
    CHECK(t.last().presentation.page_current == 2);
    t.key(VK_DOWN);
    set_page_size(world, 9);
    const KeyDispatchOutput out = t.key(VK_END);
    CHECK(out.status == cxxime::IPCStatus::OK && out.composing);
    CHECK(letters_of(out.preedit) == letters);
    CHECK(out.presentation.page_current == 2);
    CHECK(out.presentation.candidates.highlighted == 1);
    // The second page of the new page size, as a session that had never had another shows it.
    CHECK(item_texts(out) == at_nine.after);
    // And the composition goes on from there.
    t.key(VK_PRIOR);
    CHECK(item_texts(t.last()) == at_nine.first);
    t.key('A');
    CHECK(letters_of(t.last().preedit) == letters + "a");
    end_session(mgr, t.id());
}

// A reload with different dictionaries: the highlight stays at its index on the page, which now
// holds other words, and the page the user was on is asked of the new ones. The other dictionary
// here is the same bundle after a few picks taught it a new order for "shi" (a pick in another
// session; the reload carries what was learned into the new dictionaries).
void test_reload_with_other_dictionaries() {
    World world;
    SessionManager& mgr = world.mgr();
    Typist t(mgr);
    t.text("shi");
    t.key(VK_DOWN);
    t.key(VK_DOWN);
    const std::vector<std::string> before = item_texts(t.last());
    CHECK(before.size() == 7 && t.last().presentation.candidates.highlighted == 2);
    for (int round = 0; round < 3; ++round) {
        Typist other(mgr);
        other.text("shi");
        other.click(6);   // the last of the page, again and again: it rises
        other.key(VK_ESCAPE);
        end_session(mgr, other.id());
    }
    CHECK(mgr.reload_dictionaries() == cxxime::IPCStatus::OK);
    const KeyDispatchOutput out = t.key(VK_END);
    CHECK(out.status == cxxime::IPCStatus::OK && out.composing);
    const std::vector<std::string> after = item_texts(out);
    CHECK(after.size() == before.size());
    CHECK(after != before);                                  // other dictionaries, other page
    CHECK(out.presentation.candidates.highlighted == 2);    // the same index ...
    CHECK(after.size() == 7 && after[2] != before[2]);      // ... which names another word
    t.clear_committed();
    t.key(VK_SPACE);
    CHECK(t.committed() == after[2]);
    CHECK(t.committed() != before[2]);
    end_session(mgr, t.id());
}

// An English word being typed (English mode with word completion) stays across a reload, as in
// 1.8.0: the letters and the cursor, the words listed again, the page and highlight kept. A settings change
// that switches word completion off drops it.
void test_reload_keeps_an_english_word() {
    World world;
    SessionManager& mgr = world.mgr();
    Typist t(mgr);
    CHECK(dispatch_set_chinese_mode(mgr, t.id(), false).status == cxxime::IPCStatus::OK);
    if (!dispatch_get_status(mgr, t.id()).ime_status.english_words()) {
        t.key(VK_OEM_1, cxxime::kKeyModifierControl);   // Ctrl+; : English word completion
    }
    CHECK(dispatch_get_status(mgr, t.id()).ime_status.english_words());
    t.text("hel");
    CHECK(t.last().composing && letters_of(t.last().preedit) == "hel");
    CHECK(t.last().presentation.candidates.items.size() > 1);   // words that complete it
    t.key(VK_NEXT);   // the second page of the words
    CHECK(t.last().presentation.page_current == 2);
    t.key(VK_DOWN);
    CHECK(t.last().presentation.candidates.highlighted == 1);
    const KeyDispatchOutput shown = t.last();
    CHECK(mgr.reload_dictionaries() == cxxime::IPCStatus::OK);
    const KeyDispatchOutput kept = dispatch_refresh_candidates(mgr, t.id());
    CHECK(kept.status == cxxime::IPCStatus::OK && kept.composing);
    CHECK(kept.preedit == shown.preedit);
    CHECK(item_texts(kept) == item_texts(shown));
    CHECK(kept.presentation.page_current == 2);
    CHECK(kept.presentation.candidates.highlighted == 1);
    t.clear_committed();
    t.key('A');   // the word goes on
    CHECK(t.last().composing && letters_of(t.last().preedit) == "hela");
    CHECK(t.committed().empty());
    {   // Word completion in English mode switched off: the word is dropped.
        auto next = std::make_shared<cxxime::Config>(*world.config());
        next->english.completion_in_ascii = false;
        CHECK(mgr.apply_config(next));
        CHECK(dispatch_refresh_candidates(mgr, t.id()).status ==
              cxxime::IPCStatus::ERR_ENGINE_PROCESS_FAILED);
        CHECK(t.committed().empty());
    }
    end_session(mgr, t.id());
}

// Letters typed as they are (an inline ASCII run: a capital, then a mark) depend on no dictionary:
// they stay across a reload, in every method, with the words picked before them.
void test_reload_keeps_an_ascii_run() {
    for (const char* method : {"full", "shuangpin", "wubi"}) {
        World world;
        SessionManager& mgr = world.mgr();
        if (std::string(method) != "full") {
            auto next = std::make_shared<cxxime::Config>(*world.config());
            if (std::string(method) == "wubi") next->input_mode = 1;
            else next->pinyin_style = cxxime::PinyinStyle::kShuangpin;
            CHECK(mgr.apply_config(next));
        }
        Typist t(mgr);
        const auto status = dispatch_get_status(mgr, t.id()).ime_status;
        CHECK((status.input_mode == cxxime::InputMode::WUBI) == (std::string(method) == "wubi"));
        CHECK((status.pinyin_style() == cxxime::PinyinStyle::kShuangpin) == (std::string(method) == "shuangpin"));
        t.key('Y', cxxime::kKeyModifierShift);
        t.key(VK_OEM_MINUS);
        t.text("jl");
        const KeyDispatchOutput before = t.last();
        CHECK(before.composing && before.preedit == "Y-jl");
        CHECK(mgr.reload_dictionaries() == cxxime::IPCStatus::OK);
        const KeyDispatchOutput kept = dispatch_refresh_candidates(mgr, t.id());
        CHECK(kept.status == cxxime::IPCStatus::OK && kept.composing && kept.preedit == before.preedit);
        CHECK(item_texts(kept) == item_texts(before));
        // The next key goes on with it, where the cursor was.
        t.key(VK_LEFT);
        CHECK(mgr.reload_dictionaries() == cxxime::IPCStatus::OK);
        t.key('6');
        if (t.last().preedit != "Y-j6l") std::printf("  ascii run %s: %s\n", method, t.last().preedit.c_str());
        CHECK(t.last().composing && t.last().preedit == "Y-j6l");
        CHECK(mgr.reload_dictionaries() == cxxime::IPCStatus::OK);
        CHECK(t.committed().empty());
        t.key(VK_RETURN);
        CHECK(t.committed() == "Y-j6l" && !t.last().composing);
        // The next word is Chinese again.
        t.text("a");
        CHECK(t.last().composing && !t.last().presentation.candidates.items.empty());
        end_session(mgr, t.id());
    }
}

// The same after a word was picked, for a run that Shift makes of the letters left (inline_ascii).
void test_reload_keeps_an_ascii_run_after_a_pick() {
    std::string committed[2];
    for (const bool reloaded : {false, true}) {
        World world;
        SessionManager& mgr = world.mgr();
        auto next = std::make_shared<cxxime::Config>(*world.config());
        next->ascii_switch_key["Shift_L"] = "inline_ascii";
        CHECK(mgr.apply_config(next));
        Typist t(mgr);
        t.text("nihao");
        CHECK(click_text(t, "\xE4\xBD\xA0"));  // U+4F60
        t.key(VK_LSHIFT);
        t.text("b");
        CHECK(t.last().composing && t.last().preedit == "\xE4\xBD\xA0" "haob");
        if (reloaded) CHECK(mgr.reload_dictionaries() == cxxime::IPCStatus::OK);
        t.text("c");
        CHECK(t.last().composing && t.last().preedit == "\xE4\xBD\xA0" "haobc");
        CHECK(t.last().converted_prefix_bytes == 3);
        t.clear_committed();
        t.key(VK_RETURN);
        committed[reloaded] = t.committed();
        CHECK(dispatch_get_status(mgr, t.id()).ime_status.chinese_mode());
        end_session(mgr, t.id());
    }
    // The word and the letters (with the space of engine.auto_space between them).
    CHECK(committed[0].compare(0, 3, "\xE4\xBD\xA0") == 0 && letters_of(committed[0].substr(3)) == "haobc");
    CHECK(committed[1] == committed[0]);
}

// The aux code of a kept composition goes when the aux settings no longer mean what they meant
// (apply_runtime_state, as the Windows server's); the pinyin stays and takes the next letters.
void test_config_change_drops_the_aux_code() {
    cxxime::AuxCodeFiles files;
    files.data = "\xe4\xbd\xa0\tre\twqiy\tpsps\n";   // U+4F60 of "ni"
    files.data_version = 1;
    files.data_present = true;
    cxxime::AuxCodeTable::set_shared(cxxime::AuxCodeTable::parse(files));
    const std::vector<std::pair<const char*, std::function<void(cxxime::Config&)>>> changes = {
        {"switched off", [](cxxime::Config& c) { c.advanced.aux_code = false; }},
        {"switched off, hints on",
         [](cxxime::Config& c) { c.advanced.aux_code = false; c.advanced.aux_code_show = true; }},
        {"another scheme", [](cxxime::Config& c) { c.advanced.aux_code_scheme = "wubi"; }},
        {"another lead key", [](cxxime::Config& c) { c.advanced.aux_code_key = "/"; }},
        {"another match mode", [](cxxime::Config& c) { c.advanced.aux_code_match = "any"; }},
    };
    for (const auto& change : changes) {
        World world;
        SessionManager& mgr = world.mgr();
        auto current = std::make_shared<cxxime::Config>(*world.config());
        auto changed = [&](const std::function<void(cxxime::Config&)>& edit) {
            current = std::make_shared<cxxime::Config>(*current);
            edit(*current);
            CHECK(mgr.apply_config(current));
        };
        changed([](cxxime::Config& c) { c.advanced.aux_code = true; });
        Typist t(mgr);
        t.text("ni");
        t.key(VK_OEM_3);   // the lead key `
        t.key('R');
        CHECK(t.last().composing && t.last().preedit.find("`r") != std::string::npos);
        // A change that is none of the aux code's keeps it.
        changed([](cxxime::Config& c) { c.page_size = 5; });
        CHECK(dispatch_refresh_candidates(mgr, t.id()).preedit == t.last().preedit);
        changed(change.second);
        const KeyDispatchOutput out = dispatch_refresh_candidates(mgr, t.id());
        const bool dropped = out.status == cxxime::IPCStatus::OK && out.composing &&
                             letters_of(out.preedit) == "ni" &&
                             out.preedit.find('`') == std::string::npos;
        if (!dropped) std::printf("  aux %s: preedit %s\n", change.first, out.preedit.c_str());
        CHECK(dropped);
        t.key('A');
        CHECK(t.last().composing && letters_of(t.last().preedit) == "nia");
        t.key(VK_ESCAPE);
        end_session(mgr, t.id());
    }
    cxxime::AuxCodeTable::set_shared(nullptr);
}

// Aux codes typed as uppercase letters right after the code ("niR") show as the lead key's do: the
// aux suffix of the preedit, no syllable boundary before it; matching nothing, the error state with
// nothing highlighted, which the later pages keep (Windows 1.8.0, public cb0f21b).
void test_uppercase_aux_letters_in_the_preedit() {
    cxxime::AuxCodeFiles files;
    files.data = "\xe4\xbd\xa0\tre\twqiy\tpsps\n";   // U+4F60 of "ni"
    files.data_version = 1;
    files.data_present = true;
    cxxime::AuxCodeTable::set_shared(cxxime::AuxCodeTable::parse(files));
    {
        World world;
        SessionManager& mgr = world.mgr();
        auto current = std::make_shared<cxxime::Config>(*world.config());
        current->advanced.aux_code = true;
        CHECK(mgr.apply_config(current));
        Typist t(mgr, kMacCapabilities | cxxime::kClientCapabilityAuxCode);
        const auto& shown = t.last();

        t.text("nihao");
        t.key('R', cxxime::kKeyModifierShift);
        CHECK(shown.composing && shown.preedit == "ni'haoR");
        CHECK(shown.presentation.display_preedit.aux_suffix == 1);
        CHECK(shown.presentation.logical_preedit.text == u"nihaoR");
        CHECK(shown.presentation.logical_preedit.aux_suffix == 1);
        CHECK(shown.presentation.display_preedit.focused_end <=
              shown.presentation.display_preedit.text.size() - 1);
        t.key(VK_ESCAPE);

        t.text("ni");
        t.key('R', cxxime::kKeyModifierShift);
        CHECK(shown.composing && !shown.presentation.aux_error);
        CHECK(shown.presentation.display_preedit.aux_suffix == 1);
        CHECK(shown.presentation.candidates.highlighted == 0);
        t.key(VK_ESCAPE);

        t.text("ni");
        t.key('Q', cxxime::kKeyModifierShift);   // no candidate has this code
        CHECK(shown.composing && shown.presentation.aux_error);
        CHECK(shown.presentation.display_preedit.aux_suffix == 1);
        CHECK(shown.presentation.candidates.highlighted == -1);
        t.key(VK_NEXT);
        CHECK(shown.presentation.page_current == 2);
        CHECK(shown.presentation.aux_error);
        CHECK(shown.presentation.display_preedit.aux_suffix == 1);
        CHECK(shown.presentation.candidates.highlighted == -1);
        t.key(VK_ESCAPE);
        end_session(mgr, t.id());
    }
    cxxime::AuxCodeTable::set_shared(nullptr);
}

// Issue #93 (Windows 1.9.1) through the macOS dispatch: shuangpin's direct aux codes. The shell
// sends every key of a composition to the core (mac/ime InputAdapter); the gather key '/' after two
// aux letters is the engine's (eaten, the aux state, its letters shown as the aux suffix "jz/"), not
// the symbol menu's; with nothing composed '/' still does what it did. An odd key count puts the aux
// reading after the first candidate. The table: a small 小鹤形-like one, imported as a plain table.
void test_shuangpin_direct_aux_codes_through_dispatch() {
    const std::string root = g_root + "/aux-direct";
    {
        const cxxime::AuxTableImport pack = cxxime::convert_aux_table("真=zm\n镇=jz\n针=js\n震=yc\n", "xhx.txt");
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
    const auto texts = [](const KeyDispatchOutput& out) {
        std::vector<std::string> list;
        for (const auto& item : out.presentation.candidates.items) list.push_back(item.text);
        return list;
    };
    for (const bool direct : {true, false}) {
        World world;
        SessionManager& mgr = world.mgr();
        auto current = std::make_shared<cxxime::Config>(*world.config());
        current->pinyin_style = cxxime::PinyinStyle::kShuangpin;
        current->shuangpin_scheme = "xiaohe_shuangpin";
        current->advanced.aux_code = true;
        current->advanced.aux_code_scheme = "custom:xhx";
        current->advanced.aux_code_key = "`";
        current->advanced.aux_direct = direct;
        current->advanced.aux_gather_key = "/";
        current->laya.rank = false;
        current->laya.compose = false;
        current->laya.next_words = false;
        // The same in the shuangpin method's own settings (methods.zh_hans.shuangpin, method_config).
        for (auto* methods : {&current->input_methods.hans_pinyin, &current->input_methods.hant_pinyin}) {
            cxxime::PinyinMethodSettings& sp = (*methods)["shuangpin"];
            sp.shuangpin_scheme = "xiaohe_shuangpin";
            sp.aux_code = true;
            sp.aux_code_scheme = "custom:xhx";
            sp.aux_code_key = "`";
            sp.aux_direct = direct;
            sp.aux_gather_key = "/";
        }
        CHECK(mgr.apply_config(current));
        Typist t(mgr, kMacCapabilities | cxxime::kClientCapabilityAuxCode);
        CHECK(dispatch_set_input_style(mgr, t.id(), 4).status == cxxime::IPCStatus::OK);  // shuangpin
        const auto& shown = t.last();

        t.text("vfjz");
        CHECK(shown.composing && shown.presentation.display_preedit.aux_suffix == 0);
        const KeyDispatchOutput slash = t.key(VK_OEM_2);
        if (direct) {
            // The gather key: eaten, the two letters before it are the code, 镇 (jz) first.
            CHECK(slash.status == cxxime::IPCStatus::OK && slash.eaten && slash.commit_text.empty());
            CHECK(shown.composing && shown.presentation.display_preedit.aux_suffix == 3);
            CHECK(shown.presentation.logical_preedit.text == u"vfjz/");
            CHECK(!shown.presentation.aux_error);
            CHECK(!texts(shown).empty() && texts(shown).front() == "镇");
            // Backspace gives the letters back; '/' again; Space commits 镇.
            t.key(VK_BACK);
            CHECK(shown.composing && shown.presentation.display_preedit.aux_suffix == 0);
            CHECK(shown.presentation.logical_preedit.text == u"vfjz");
            t.key(VK_OEM_2);
            CHECK(shown.presentation.display_preedit.aux_suffix == 3);
            t.key(VK_SPACE);
            CHECK(t.committed() == "镇" && !shown.composing);
        } else {
            // Off: no aux state from '/' (it does what it did before 1.9.1).
            CHECK(shown.presentation.display_preedit.aux_suffix == 0);
            t.key(VK_ESCAPE);
        }

        // An odd key count: with the switch on, 镇 (j) right after the usual first candidate, before its emoji.
        t.text("vfj");
        const std::vector<std::string> odd = texts(shown);
        CHECK(odd.size() >= 2);
        if (direct) CHECK(odd.size() >= 2 && odd[1] == "镇" && odd[0] != "镇");
        t.key(VK_ESCAPE);
        CHECK(!shown.composing);

        // Nothing composed: '/' is the same with the switch on or off (the symbol menu's key).
        const KeyDispatchOutput alone = t.key(VK_OEM_2);
        static std::string first_preedit;
        static bool first_composing = false;
        if (direct) {
            first_preedit = alone.preedit;
            first_composing = alone.composing;
        } else {
            CHECK(alone.preedit == first_preedit && alone.composing == first_composing);
        }
        t.key(VK_ESCAPE);
        end_session(mgr, t.id());
    }
    cxxime::AuxCodeTable::set_shared(nullptr);
    test_support::remove_tree(root);
}

// How much text before the caret a translate or voice plugin alone, the built-in model off, makes the
// shell read (context_budget.h), where this build can run plugins at all (kPluginHostAvailable). The
// box itself is reported whatever is chosen (mac/ime/Tests/ContextTests.swift).
void test_text_read_for_translate_and_voice_plugins() {
    cxxime::Config config;
    config.laya.rank = false;
    config.laya.compose = false;
    config.laya.next_words = false;
    config.mt_enable = false;
    CHECK(cxxime::context_read_units(config) == 0);
    config.plugins.enable = true;
    config.plugins.voice = "my.voice";
    CHECK(cxxime::voice_plugin_chosen(config) == cxxime::kPluginHostAvailable);
    CHECK(cxxime::context_read_units(config) == 0);  // a voice plugin has no number of its own
    config.plugins.voice.clear();
    config.plugins.translate = "my.translate";
    CHECK(cxxime::translate_plugin_chosen(config) == cxxime::kPluginHostAvailable);
    CHECK(cxxime::context_read_units(config) == 0);  // no translations are shown
    // The translate plugin gets exactly context.translate, while learning mode shows translations.
    config.chinese_gloss_target = "en";
    config.layout = "vertical";
    const int chars = cxxime::role_chars(config, cxxime::ContextRole::kTranslate);
    CHECK(cxxime::role_read_units(config, cxxime::ContextRole::kTranslate) ==
          (cxxime::kPluginHostAvailable ? chars : 0));
    CHECK(cxxime::context_read_units(config) == (cxxime::kPluginHostAvailable ? chars : 0));
}

// The pinyin style the user chose with the style key is the session's, and the settings may not
// have heard of it yet (the patch lands later; here it never does): a reload, or a settings change
// that is none of the style's, keeps what the session reads in and its composition. A settings
// change of the style itself is a change: the composition ends and the session takes it. A
// settings change to the style the key chose is no change at all.
void test_style_ahead_of_settings() {
    World world;
    SessionManager& mgr = world.mgr();
    CHECK(world.config()->pinyin_style == cxxime::PinyinStyle::kFull);
    auto style_of = [&](Typist& t) { return dispatch_get_status(mgr, t.id()).ime_status.pinyin_style(); };
    auto changed = [&](const std::function<void(cxxime::Config&)>& change) {
        auto next = std::make_shared<cxxime::Config>(*world.config());
        change(*next);
        CHECK(mgr.apply_config(next));
    };

    Typist t(mgr);
    CHECK(dispatch_set_input_style(mgr, t.id(), 4).status == cxxime::IPCStatus::OK);  // shuangpin
    t.text("uigu");
    CHECK(t.last().composing && !t.last().presentation.candidates.items.empty());
    const KeyDispatchOutput shown = t.last();

    {   // A dictionary reload: the same page, the same style, the letters go on.
        CHECK(mgr.reload_dictionaries() == cxxime::IPCStatus::OK);
        const KeyDispatchOutput out = t.key(VK_END);
        CHECK(out.status == cxxime::IPCStatus::OK && out.composing);
        CHECK(out.preedit == shown.preedit);
        CHECK(item_texts(out) == item_texts(shown));
        CHECK(style_of(t) == cxxime::PinyinStyle::kShuangpin);
    }
    {   // A setting that is none of the style's.
        changed([](cxxime::Config& config) { config.page_size = 5; });
        CHECK(dispatch_refresh_candidates(mgr, t.id()).status == cxxime::IPCStatus::OK);
        CHECK(t.key(VK_END).preedit == shown.preedit);
        CHECK(style_of(t) == cxxime::PinyinStyle::kShuangpin);
    }
    {   // The settings catch up with the key: the style they say now is the one in use.
        changed([](cxxime::Config& config) { config.pinyin_style = cxxime::PinyinStyle::kShuangpin; });
        CHECK(dispatch_refresh_candidates(mgr, t.id()).status == cxxime::IPCStatus::OK);
        CHECK(t.key(VK_END).preedit == shown.preedit);
        CHECK(style_of(t) == cxxime::PinyinStyle::kShuangpin);
    }
    {   // The settings change the style (full pinyin, while the session reads shuangpin). Since
        // Windows 1.9.0 the composition stays: the letters typed are read again in the new style
        // (Engine::set_pinyin_style), shown as typed, and the session reads full pinyin now.
        // (Before 1.9.0 the composition ended here. Until 1.8.3 this went to the initials style,
        // which Windows removed (#79); "bjdx" is now an abbreviation of full pinyin.)
        changed([](cxxime::Config& config) { config.pinyin_style = cxxime::PinyinStyle::kFull; });
        const KeyDispatchOutput reread = dispatch_refresh_candidates(mgr, t.id());
        CHECK(reread.status == cxxime::IPCStatus::OK && reread.composing);
        std::string letters;  // the display preedit without the syllable marks
        for (char c : reread.preedit) {
            if (c != '\'' && c != ' ') letters.push_back(c);
        }
        CHECK(letters == "uigu");
        CHECK(style_of(t) == cxxime::PinyinStyle::kFull);
        t.key(VK_ESCAPE);
        t.text("bjdx");
        CHECK(t.last().composing && !t.last().presentation.candidates.items.empty());
    }
    end_session(mgr, t.id());
}

// ---------------------------------------------------------------------------------------------
// Engine::apply_runtime_state(.., true) on runtimes put together by hand from the bundle, for
// what a SessionManager cannot make: a runtime without the Wubi dictionary (a reload of the
// product fails when it is missing and keeps the old one), and a deadline that is set after the
// typing.

class EngineRig {
public:
    EngineRig() : dir_(g_root + "/engine-rig-" + std::to_string(++g_world_count)) {
        ::mkdir(dir_.c_str(), 0700);
        config_ = *load_config(false);
        pinyin_ = std::make_shared<cxxime::Dict>(cxxime::UserDictKind::PINYIN);
        CHECK(pinyin_->open_bundle(cxxime::data_path("pinyin.dict.bin"), dir_ + "/pinyin.user",
                                   cxxime::data_path("pinyin.dict.idx"),
                                   cxxime::data_path("pinyin.topn.bin")));
        wubi_ = std::make_shared<cxxime::Dict>(cxxime::UserDictKind::WUBI);
        CHECK(wubi_->open_wubi_bundle(cxxime::data_path("wubi86.dict.bin"), dir_ + "/wubi.user",
                                      cxxime::data_path("wubi86.dict.idx")));
        const auto& scheme = cxxime::resolve_pinyin_scheme(config_.pinyin_scheme);
        resources_ = cxxime::PinyinResourceSet::create(
            scheme.id, scheme.kind, cxxime::data_path("pinyin.spellings.bin"),
            cxxime::PinyinSpellingRequirement::kOptionalForFullPinyin);
        CHECK(resources_ != nullptr);
    }

    // A new runtime over the same dictionaries (a reload makes one like it).
    std::shared_ptr<const cxxime::EngineRuntimeState> runtime(bool with_wubi) const {
        return cxxime::EngineRuntimeState::create(config_, pinyin_, with_wubi ? wubi_ : nullptr,
                                                  resources_);
    }

    // Jyutping without its n-gram: the translators' list, not the candidate search's.
    std::shared_ptr<const cxxime::EngineRuntimeState> jyutping_runtime() {
        if (!jyutping_) {
            jyutping_ = std::make_shared<cxxime::Dict>(cxxime::UserDictKind::PINYIN);
            CHECK(jyutping_->open_bundle(cxxime::data_path("jyutping.dict.bin"), dir_ + "/jyutping.user",
                                         cxxime::data_path("jyutping.dict.idx"),
                                         cxxime::data_path("jyutping.topn.bin")));
        }
        const auto& scheme = cxxime::resolve_pinyin_scheme("jyutping");
        cxxime::Config config = config_;
        config.laya.ngram_yue.clear();
        return cxxime::EngineRuntimeState::create(
            cxxime::method_config(config, cxxime::Language::kHant, "jyutping"), jyutping_, nullptr,
            cxxime::PinyinResourceSet::create(scheme.id, scheme.kind, cxxime::data_path("jyutping.spellings.bin"),
                                              cxxime::PinyinSpellingRequirement::kRequired));
    }

    static void type(cxxime::Engine& engine, const std::string& letters) {
        for (const char ch : letters) {
            cxxime::KeyEvent event;
            event.keycode = vk_for(ch);
            CHECK(engine.process_key(event) == cxxime::ProcessResult::ACCEPTED);
        }
    }

private:
    std::string dir_;
    cxxime::Config config_;
    std::shared_ptr<cxxime::Dict> pinyin_;
    std::shared_ptr<cxxime::Dict> wubi_;
    std::shared_ptr<cxxime::Dict> jyutping_;
    std::shared_ptr<const cxxime::PinyinResourceSet> resources_;
};

// The composition's letters are read as the input mode reads them: the Wubi dictionary gone ends a
// Wubi composition (its letters as pinyin would be another text), while a new runtime that still
// has it keeps the composition.
void test_reload_without_the_wubi_dictionary() {
    EngineRig rig;
    cxxime::Engine engine;
    CHECK(engine.initialize(rig.runtime(true)));
    engine.switch_mode(cxxime::InputMode::WUBI);
    CHECK(engine.mode() == cxxime::InputMode::WUBI);
    EngineRig::type(engine, "wqv");
    CHECK(engine.context().is_composing() && engine.context().active_input() == "wqv");
    CHECK(engine.context().candidate_count() > 0);
    const std::string first = engine.context().candidate_entry(0)->candidate.text;

    // The control: the Wubi dictionary is there in the new runtime: kept, the same page.
    CHECK(engine.apply_runtime_state(rig.runtime(true), true));
    CHECK(engine.mode() == cxxime::InputMode::WUBI);
    CHECK(engine.context().is_composing() && engine.context().active_input() == "wqv");
    CHECK(engine.context().candidate_entry(0) &&
          engine.context().candidate_entry(0)->candidate.text == first);

    // It is gone: the mode falls back to pinyin and the composition ends.
    CHECK(engine.apply_runtime_state(rig.runtime(false), true));
    CHECK(engine.mode() == cxxime::InputMode::PINYIN);
    CHECK(!engine.context().is_composing());
    EngineRig::type(engine, "ni");
    CHECK(engine.context().is_composing() && engine.context().active_input() == "ni");
}

// A first page that the query deadline cuts: the letters stay (the next key asks again), with no
// candidates, and the result left in the context is an empty one, not the failed result of the cut.
// (With the candidates of the translators: the candidate search of 1.9.5 has a first page in that time.)
void test_reload_deadline_cuts_the_first_page() {
    EngineRig rig;
    cxxime::Engine engine;
    CHECK(engine.initialize(rig.jyutping_runtime()));
    // So long that one millisecond does not do for its first page (typing it with that deadline
    // shows no candidates at all), and short enough to type quickly without one.
    const std::string letters = "ngosoengzidougogemantaidikdaaponhaimatje";
    // No deadline while typing: the default 30 ms cuts the first page of this long input under a
    // sanitizer, which is not what this test is about. 1 ms is set only for the reload below.
    engine.set_query_deadline_ms(0);
    EngineRig::type(engine, letters);
    CHECK(engine.context().is_composing() && engine.context().candidate_count() > 0);

    engine.set_query_deadline_ms(1);
    CHECK(engine.apply_runtime_state(rig.jyutping_runtime(), true));
    CHECK(engine.context().is_composing() && engine.context().active_input() == letters);
    CHECK(engine.context().candidate_count() == 0);                         // cut: nothing to show
    CHECK(engine.context().translation().status == cxxime::TranslationStatus::kSuccess);
    CHECK(engine.context().highlighted() == -1);

    // The deadline gone, the next key asks again and the page is there.
    engine.set_query_deadline_ms(0);
    EngineRig::type(engine, "a");
    CHECK(engine.context().is_composing() && engine.context().active_input() == letters + "a");
    CHECK(engine.context().candidate_count() > 0);
}

// Next words arrive on a worker thread: the notifier queues the refresh to "the main thread" (here
// a queue this thread drains), the shell asks for the page, shows it, and a digit types a word.
void test_next_words_through_the_notifier() {
    World world(true);   // laya.rank, laya.compose and next_words are on in the settings
    SessionManager& mgr = world.mgr();
    mgr.set_next_words_source([](const std::string&, const std::string& lang, std::size_t) {
        return lang == "zh" ? std::vector<std::string>{"\xE4\xB8\x96\xE7\x95\x8C", "\xE6\x9C\x8B\xE5\x8F\x8B"}
                            : std::vector<std::string>();
    });
    std::mutex queue_mutex;
    std::condition_variable queue_signal;
    std::vector<std::uint32_t> queue;  // session ids to refresh on the "main thread"
    std::atomic<std::thread::id> notifier_thread{std::thread::id()};
    mgr.start_background_continuation([&](std::uint32_t id) -> std::function<void()> {
        notifier_thread = std::this_thread::get_id();
        // Only looks the session up and queues; never waits for the main thread.
        return [&, id] {
            std::lock_guard<std::mutex> lock(queue_mutex);
            queue.push_back(id);
            queue_signal.notify_all();
        };
    });
    Typist t(mgr, kMacCapabilities | cxxime::kClientCapabilityCandidateRefresh |
                      cxxime::kClientCapabilityNextWords);
    t.text("nihao");
    t.key(VK_SPACE);
    CHECK(t.committed() == "\xE4\xBD\xA0\xE5\xA5\xBD");
    {
        std::unique_lock<std::mutex> lock(queue_mutex);
        CHECK(queue_signal.wait_for(lock, std::chrono::seconds(10), [&] { return !queue.empty(); }));
        CHECK(!queue.empty() && queue.front() == t.id());
    }
    CHECK(notifier_thread.load() != std::this_thread::get_id());
    // The main thread runs the closure's work: asks for the page.
    const KeyDispatchOutput page = dispatch_refresh_candidates(mgr, t.id());
    CHECK(page.status == cxxime::IPCStatus::OK);
    CHECK(page.predicting && !page.composing);
    CHECK(page.presentation.candidates.items.size() == 2);
    CHECK(page.presentation.candidates.items.at(0).text == "\xE4\xB8\x96\xE7\x95\x8C");
    CHECK(page.commit_text.empty());
    // A digit types the word; a key that is not a digit closes the words and goes on.
    KeyDispatchInput input;
    input.session_id = t.id();
    input.event.keycode = '1';
    input.candidate_panel_visible = true;
    input.shell_visible_count = 2;
    const KeyDispatchOutput typed = dispatch_process_key(mgr, input);
    CHECK(typed.commit_text == "\xE4\xB8\x96\xE7\x95\x8C" && typed.eaten);
    mgr.stop_background_continuation();
    // The shell's own state of the words: Esc closes them and is eaten.
    t.open();
    t.text("nihao");
    t.key(VK_SPACE);
    CHECK(t.committed().size() > 0);
}


// Issue #87: a session with kClientCapabilityNextWordKeys moves a highlight over shown next words
// with the arrow keys (none before the first one: NoHighlight gives -1) and Space types the
// highlighted word; only while the shell says its window shows them. A session without the bit
// keeps the old page: the first word highlighted, an arrow key closes the words.
void test_next_word_arrow_keys() {
    World world(true);
    SessionManager& mgr = world.mgr();
    const std::string world_word = "\xE4\xB8\x96\xE7\x95\x8C";   // 世界
    const std::string friend_word = "\xE6\x9C\x8B\xE5\x8F\x8B";  // 朋友
    mgr.set_next_words_source([&](const std::string&, const std::string& lang, std::size_t) {
        return lang == "zh" ? std::vector<std::string>{world_word, friend_word}
                            : std::vector<std::string>();
    });
    std::mutex queue_mutex;
    std::condition_variable queue_signal;
    std::vector<std::uint32_t> queue;
    mgr.start_background_continuation([&](std::uint32_t id) -> std::function<void()> {
        return [&, id] {
            std::lock_guard<std::mutex> lock(queue_mutex);
            queue.push_back(id);
            queue_signal.notify_all();
        };
    });
    const std::uint64_t base = kMacCapabilities | cxxime::kClientCapabilityCandidateRefresh |
                               cxxime::kClientCapabilityNextWords;
    // Waits for the next words of the last commit (one notification each) and asks for the page,
    // as the shell does.
    const auto next_page = [&](Typist& t) {
        {
            std::unique_lock<std::mutex> lock(queue_mutex);
            CHECK(queue_signal.wait_for(lock, std::chrono::seconds(10), [&] { return !queue.empty(); }));
            queue.clear();
        }
        return dispatch_refresh_candidates(mgr, t.id());
    };
    const auto words_after_nihao = [&](Typist& t) {
        t.text("nihao");
        t.key(VK_SPACE);
        return next_page(t);
    };
    const auto key = [&](Typist& t, std::uint32_t vk, bool shown, bool up = false,
                         std::uint32_t modifiers = 0) {
        KeyDispatchInput input;
        input.session_id = t.id();
        input.event.keycode = vk;
        input.event.modifiers = modifiers;
        input.event.is_key_up = up;
        input.candidate_panel_visible = shown;
        input.shell_visible_count = shown ? 2 : 0;
        return dispatch_process_key(mgr, input);
    };

    Typist t(mgr, base | cxxime::kClientCapabilityNextWordKeys);
    CHECK(mgr.client_capabilities(t.id()) & cxxime::kClientCapabilityNextWordKeys);
    KeyDispatchOutput page = words_after_nihao(t);
    CHECK(page.status == cxxime::IPCStatus::OK && page.predicting);
    CHECK(page.presentation.candidates.items.size() == 2);
    CHECK(page.presentation.candidates.highlighted == -1);  // nothing before an arrow key
    // The first arrow key (any of the four) highlights the first word; the others move and stop.
    KeyDispatchOutput moved = key(t, VK_LEFT, true);
    CHECK(moved.eaten && moved.predicting && moved.commit_text.empty());
    CHECK(moved.presentation.candidates.highlighted == 0);
    CHECK(key(t, VK_LEFT, true, true).eaten);  // its key up is the words' too
    moved = key(t, VK_DOWN, true);
    CHECK(moved.eaten && moved.presentation.candidates.highlighted == 1);
    moved = key(t, VK_RIGHT, true);
    CHECK(moved.eaten && moved.presentation.candidates.highlighted == 1);  // the last one: stays
    moved = key(t, VK_UP, true);
    CHECK(moved.eaten && moved.presentation.candidates.highlighted == 0);
    moved = key(t, VK_DOWN, true);
    // Space types the highlighted word, like its digit.
    const KeyDispatchOutput typed = key(t, VK_SPACE, true);
    CHECK(typed.eaten && typed.commit_text == friend_word);
    // The words after it come with no highlight again.
    page = next_page(t);
    CHECK(page.predicting && page.presentation.candidates.highlighted == -1);
    // The key up of an arrow key comes first from the shell (before its key down): with no
    // highlight yet it leaves the words open.
    const KeyDispatchOutput first_up = key(t, VK_DOWN, true, true);
    CHECK(first_up.predicting);
    moved = key(t, VK_DOWN, true);
    CHECK(moved.eaten && moved.presentation.candidates.highlighted == 0);
    // Enter closes them and goes to the application, highlight or not.
    const KeyDispatchOutput enter = key(t, VK_RETURN, true);
    CHECK(!enter.eaten && enter.commit_text.empty() && !enter.predicting);

    // Space before any arrow key is a space: the words close and the key goes to the application.
    page = words_after_nihao(t);
    CHECK(page.predicting && page.presentation.candidates.highlighted == -1);
    const KeyDispatchOutput space = key(t, VK_SPACE, true);
    CHECK(!space.eaten && space.commit_text.empty() && !space.predicting);

    // Words the window does not show: an arrow key goes to the application and closes them.
    page = words_after_nihao(t);
    CHECK(page.predicting);
    const KeyDispatchOutput hidden = key(t, VK_DOWN, false);
    CHECK(!hidden.eaten && !hidden.predicting);

    // Shift with an arrow key is the application's (selecting text): the words close.
    page = words_after_nihao(t);
    CHECK(page.predicting);
    const KeyDispatchOutput shifted = key(t, VK_DOWN, true, false, cxxime::kKeyModifierShift);
    CHECK(!shifted.eaten && !shifted.predicting);

    // A session without the bit: the first word highlighted, an arrow key closes the words.
    Typist old(mgr, base);
    page = words_after_nihao(old);
    CHECK(page.predicting && page.presentation.candidates.highlighted == 0);
    const KeyDispatchOutput closed = key(old, VK_DOWN, true);
    CHECK(!closed.eaten && !closed.predicting);
    mgr.stop_background_continuation();
}

// ---------------------------------------------------------------------------------------------

// What keys learn while the dictionaries are reloaded is in the new dictionaries afterwards, every
// pick of it: the old and the new dictionary share one store of preferences.
void test_reload_keeps_learning() {
    World world;
    SessionManager& mgr = world.mgr();
    Typist t(mgr);
    // The second candidate of each is a word: a symbol (xia ↓, shang ↑, dui √) or an English word
    // (you) is not learned (CandidatePreference::record), and counting one failed the check below
    // whenever the reload lasted long enough for the loop to reach it.
    const char* codes[] = {"ni", "wo", "ta", "shi", "he", "ye", "yi", "er", "san", "si", "wu", "liu",
                           "qi", "ba", "jiu", "bu", "de", "le", "ma", "zhe", "na", "li", "ke", "gei",
                           "hui", "xue", "sheng", "lai", "qu", "kan", "zuo", "mei", "zai", "hao"};
    const auto preferences = [&] {
        return mgr.query_lexicon_entries(cxxime::LexiconResource::kCandidatePreference, "",
                                         cxxime::UserDictKind::PINYIN, 0, 1, false)
            .resource_total;
    };
    // A pick of the second candidate learns a preference for the code. A click refused because the
    // session took the new dictionaries after the page was shown (ERR_STALE_CANDIDATE: nothing is
    // committed, the page now is shown) is made again on that page, as the user would.
    std::size_t next = 0;
    int refused = 0;
    const auto pick = [&] {
        t.key(VK_ESCAPE);
        t.text(codes[next++ % (sizeof(codes) / sizeof(codes[0]))]);
        for (int attempt = 0; attempt < 2; ++attempt) {
            if (t.last().presentation.candidates.items.size() < 2) return false;
            const std::string shown = t.last().presentation.candidates.items[1].text;
            const KeyDispatchOutput out = t.click(1);
            if (out.status == cxxime::IPCStatus::ERR_STALE_CANDIDATE) {
                CHECK(out.commit_text.empty());
                ++refused;
                continue;
            }
            CHECK(out.status == cxxime::IPCStatus::OK && out.commit_text == shown);
            t.key(VK_ESCAPE);
            return out.commit_text == shown;
        }
        return false;
    };
    for (int i = 0; i < 4; ++i) CHECK(pick());
    const std::size_t before = preferences();
    CHECK(before == 4);
    const auto retired = mgr.dictionary(cxxime::UserDictKind::PINYIN);

    std::atomic<bool> reloading{true};
    std::atomic<bool> reload_ok{false};
    std::thread reloader([&] {
        reload_ok = mgr.reload_dictionaries() == cxxime::IPCStatus::OK;
        reloading = false;
    });
    int made = 0;
    std::size_t learned = 0;  // every pick of the loop, also one that ended after the reload
    while (reloading.load() && next < 30) {
        const bool before_pick = reloading.load();
        const bool picked = pick();
        if (picked) ++learned;
        if (picked && before_pick && reloading.load()) ++made;
        std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
    reloader.join();
    CHECK(reload_ok.load());
    CHECK(made >= 3);  // the reload takes 100 ms or more; a pick takes a few
    const std::size_t after = preferences();
    std::printf("reload keeps learning: %d picks during the reload (%d clicks refused as stale), "
                "%zu preferences before, %zu after\n",
                made, refused, before, after);
    CHECK(after == before + learned);
    // A key of a session that had not yet taken the new dictionaries learns through the old one:
    // the same, without the timing.
    CHECK(mgr.dictionary(cxxime::UserDictKind::PINYIN) != retired);
    cxxime::Candidate late;
    late.text = "\xE6\x99\x9A\xE5\x88\xB0";
    late.code = "wandao";
    late.syllables = "wan:dao";
    late.source = cxxime::CandidateSource::kPinyin;
    CHECK(retired && retired->record_candidate_preference(late, "wandao"));
    CHECK(preferences() == after + 1);
    CHECK(mgr.dictionary(cxxime::UserDictKind::PINYIN)->has_candidate_preference(late.text, "wandao"));
    // The fuzzy pinyin picks and the typo suppressions kept with the preferences are shared the
    // same way (Dict::share_candidate_preferences): learned through the old dictionary, they are in
    // the new one and in its files.
    const auto current = mgr.dictionary(cxxime::UserDictKind::PINYIN);
    const std::uint64_t fuzzy_version = current->fuzzy_picks().version();
    retired->fuzzy_picks().add(1, 0);
    CHECK(current->fuzzy_picks().version() != fuzzy_version);
    CHECK(current->fuzzy_picks().units() == retired->fuzzy_picks().units());
    CHECK(retired->typo_suppressions().add("wsihn"));
    CHECK(current->typo_suppressions().contains("wsihn"));
    // And on disk, for the next start.
    CHECK(mgr.save_candidate_preferences(true));
    CHECK(!read_file(world.user_dir() + "/learning_fuzzy.txt").empty());
    CHECK(read_file(world.user_dir() + "/learning_typo.txt").find("wsihn") != std::string::npos);
    // The old dictionary's last save writes the same store, not an older copy.
    CHECK(retired->save_candidate_preferences());
    CHECK(read_file(world.user_dir() + "/learning_typo.txt").find("wsihn") != std::string::npos);
    end_session(mgr, t.id());
    world.restart();
    SessionManager& again = world.mgr();
    const auto restored = again.query_lexicon_entries(cxxime::LexiconResource::kCandidatePreference, "",
                                                      cxxime::UserDictKind::PINYIN, 0, 1, false);
    CHECK(restored.resource_total == after + 1);
    CHECK(again.dictionary(cxxime::UserDictKind::PINYIN)->typo_suppressions().contains("wsihn"));
}

// A word list import resolves the list for a long time with the store unlocked. A reload that
// finishes meanwhile swaps the dictionaries: the list must be in the new ones, not only in the
// retired ones the request was started with.
void test_word_list_import_during_reload() {
    World world;
    SessionManager& mgr = world.mgr();
    WordListService service(&mgr);
    const auto call = [&](cxxime::WordListControlRequest request, cxxime::WordListControlResult* result) {
        std::string payload, response;
        CHECK(cxxime::encode_word_list_request(request, &payload));
        CHECK(service.handle_request(payload, &response));
        CHECK(cxxime::decode_word_list_result(response, result));
    };
    const char* chars[] = {"\xE5\xA4\xA9", "\xE5\x9C\xB0", "\xE7\x8E\x84", "\xE9\xBB\x84", "\xE5\xAE\x87",
                           "\xE5\xAE\x99", "\xE6\xB4\xAA", "\xE8\x8D\x92", "\xE6\x97\xA5", "\xE6\x9C\x88",
                           "\xE7\x9B\x88", "\xE6\x98\x83", "\xE8\xBE\xB0", "\xE5\xAE\xBF", "\xE5\x88\x97",
                           "\xE5\xBC\xA0"};
    const char* pinyin[] = {"tian", "di", "xuan", "huang", "yu", "zhou", "hong", "huang",
                            "ri", "yue", "ying", "ze", "chen", "su", "lie", "zhang"};
    // Resolving a word costs a lot more under a sanitizer: a smaller list, still long enough for
    // a reload to end meanwhile.
#if defined(__has_feature)
#if __has_feature(address_sanitizer) || __has_feature(thread_sanitizer)
    constexpr int kWords = 12000;
#else
    constexpr int kWords = 120000;
#endif
#else
    constexpr int kWords = 120000;
#endif
    const std::string path = g_root + "/import-during-reload.txt";
    {
        std::ofstream file(path, std::ios::binary);
        for (int i = 0; i < kWords; ++i) {
            int digit[5];
            for (int k = 0, v = i; k < 5; ++k, v /= 16) digit[k] = v % 16;
            for (int k = 0; k < 5; ++k) file << chars[digit[k]];
            file << "\t";
            for (int k = 0; k < 5; ++k) file << (k ? " " : "") << pinyin[digit[k]];
            file << "\n";
        }
    }
    const auto live_words = [&] {
        mgr.wait_for_word_lists();  // applied in the background since 1.9.5
        const auto extension = mgr.dictionary(cxxime::UserDictKind::PINYIN)->extension();
        return extension ? extension->size() : std::size_t(0);
    };
    cxxime::WordListControlRequest request;
    request.operation = cxxime::WordListOperation::kImport;
    request.path = path;
    cxxime::WordListControlResult result;
    std::atomic<bool> imported{false};
    std::thread importer([&] {
        call(request, &result);
        imported = true;
    });
    // The reload starts while the list is read and resolved, and ends before the import is done
    // when that takes long enough; whichever way they interleave the list must be live afterwards.
    std::this_thread::sleep_for(std::chrono::milliseconds(60));
    const bool during = !imported.load();
    const auto status = mgr.reload_dictionaries();
    const bool reload_ended_first = !imported.load();
    importer.join();
    CHECK(status == cxxime::IPCStatus::OK);
    CHECK(result.succeeded);
    CHECK(result.list.added > 0);
    CHECK(live_words() == result.list.added);
    std::printf("import during reload: %llu words added, reload started %s the import and ended %s it; live %zu\n",
                static_cast<unsigned long long>(result.list.added), during ? "during" : "after",
                reload_ended_first ? "before the end of" : "after", live_words());
    // A reload afterwards keeps it.
    CHECK(mgr.reload_dictionaries() == cxxime::IPCStatus::OK);
    CHECK(live_words() == result.list.added);
    // Switching it off and on, with reloads from another thread: applied to the live ones. (Each reload
    // begins the applying again, since 1.9.5 in the background: reloads that never pause would put it off for
    // as long as they go on, so it is looked at after them.)
    cxxime::WordListControlRequest list_request;
    list_request.operation = cxxime::WordListOperation::kList;
    cxxime::WordListControlResult listed;
    call(list_request, &listed);
    CHECK(listed.lists.size() == 1);
    const std::string id = listed.lists.empty() ? std::string() : listed.lists[0].id;
    for (int round = 0; round < 6; ++round) {
        std::atomic<bool> stop{false};
        std::thread reloader([&] {
            // One after another with a pause, as a folder being edited would make them (std::mutex is
            // not fair: a reload loop with no pause starves everything that waits for reload_mutex_).
            while (!stop) {
                mgr.reload_dictionaries();
                std::this_thread::sleep_for(std::chrono::milliseconds(20));
            }
        });
        std::this_thread::sleep_for(std::chrono::milliseconds(30));
        cxxime::WordListControlRequest toggle;
        toggle.operation = cxxime::WordListOperation::kSetEnabled;
        toggle.id = id;
        toggle.enabled = round % 2 == 1;
        cxxime::WordListControlResult toggled;
        call(toggle, &toggled);
        CHECK(toggled.succeeded);
        std::this_thread::sleep_for(std::chrono::milliseconds(60));  // reloads while it is applied
        stop = true;
        reloader.join();
        CHECK(live_words() == (toggle.enabled ? result.list.added : 0));
    }
    std::remove(path.c_str());
}

// The shared state is committed field by field: the settings writer changing the input style is
// not undone by the main thread's switches (shape, punctuation), which committed the whole state
// from an older copy.
void test_shared_state_updates_are_not_lost() {
    World world;
    SessionManager& mgr = world.mgr();
    ConfigStore store;
    std::shared_ptr<const cxxime::Config> loaded;
    unsigned long error = 0;
    CHECK(store.initialize(cxxime::data_path("default.json"), cxxime::user_data_path("default.json"),
                           cxxime::data_path("themes.json"), &loaded, &error));
    ConfigWriteCoordinator writer;
    CHECK(writer.start(
        &store,
        [&](const std::shared_ptr<const cxxime::Config>& config) {
            if (!mgr.apply_config(config)) mgr.cancel_prepared_config();
        },
        [&](const std::shared_ptr<const cxxime::Config>& config, unsigned long* code) {
            return mgr.prepare_config(config, code);
        },
        [&]() { mgr.cancel_prepared_config(); }));
    // Several sessions switching all the time (each has its own lock; the shared state's lock is
    // taken for the copy and again for the commit): the change of the writer has to land between
    // the two of one of them to be undone.
    constexpr int kSwitchers = 4;
    std::vector<std::unique_ptr<Typist>> typists;
    for (int i = 0; i < kSwitchers; ++i) typists.push_back(std::make_unique<Typist>(mgr));
    std::atomic<bool> stop{false};
    std::vector<std::thread> switchers;
    for (int i = 0; i < kSwitchers; ++i) {
        switchers.emplace_back([&, i] {
            const std::uint32_t id = typists[i]->id();
            while (!stop) {
                mgr.toggle_shape(id);
                mgr.toggle_punct(id);
            }
        });
    }
    int lost = 0;
    constexpr int kRounds = 240;
    for (int round = 0; round < kRounds; ++round) {
        const bool wubi = round % 2 == 0;
        std::string json;
        unsigned long code = 0;
        CHECK(writer.submit(cxxime::UserConfigMutationKind::kMergePatch,
                            std::string("{\"engine\":{\"input_style\":\"") + (wubi ? "wubi" : "full") +
                                "\"}}",
                            &json, &code));
        const auto status = mgr.get_ime_status(typists[0]->id()).second;
        const bool is_wubi = status.input_mode == cxxime::InputMode::WUBI;
        if (is_wubi != wubi) ++lost;
    }
    stop = true;
    for (auto& thread : switchers) thread.join();
    writer.stop();
    std::printf("shared state: %d of %d settings changes overwritten by the switches\n", lost, kRounds);
    CHECK(lost == 0);
    for (auto& typist : typists) end_session(mgr, typist->id());
}

// The Mac settings program writes only what the user changed. Windows writes the whole
// configuration, so its files always have schema.version, "learning" and "context"; without them
// the engine reads a file as an older version's (the user's horizontal layout dropped, the model
// roles' context numbers migrated, the old migrations run again). ConfigStore gives the engine the
// file as Windows would have written it (ConfigStore::engine_user_json): each file here gives the
// same effective settings as that whole file. The file itself, and so a backup, keeps only what
// the user changed.
void test_settings_file_read_as_windows_writes_it() {
    World world;
    const std::string base = cxxime::data_path("default.json");
    const std::string user = cxxime::user_data_path("default.json");
    cxxime::Config package_config;
    CHECK(package_config.load(base));
    const nlohmann::json package = nlohmann::json::parse(package_config.to_user_json());

    // A member of a parsed file, or null: the checks below report a missing one, they do not throw.
    const auto member = [](const nlohmann::json& j, const char* a, const char* b = nullptr) -> nlohmann::json {
        if (!j.is_object() || !j.contains(a)) return nullptr;
        const nlohmann::json& x = j.at(a);
        if (!b) return x;
        if (!x.is_object() || !x.contains(b)) return nullptr;
        return x.at(b);
    };
    CHECK(member(package, "schema", "version").is_string() && member(package, "context").is_object());
    const auto write_user = [&](const std::string& text) {
        std::ofstream file(user, std::ios::binary | std::ios::trunc);
        file << text;
    };
    const auto start = [&](ConfigStore* store, std::shared_ptr<const cxxime::Config>* loaded) {
        unsigned long error = 0;
        return store->initialize(base, user, cxxime::data_path("themes.json"), loaded, &error);
    };
    // What the engine makes of `text` as the user layer of a whole Windows file: the package's
    // settings written out in full, with `text` merged over them.
    const auto as_windows = [&](const std::string& text) {
        nlohmann::json whole = package;
        // A file that does not say has the switch keys of before 1.9.5, which the package turned off since.
        whole["shortcuts"].erase("punct_toggle");
        whole["shortcuts"].erase("shape_toggle");
        whole.merge_patch(nlohmann::json::parse(text));
        auto config = std::make_shared<cxxime::Config>();
        CHECK(config->load(base) && config->load_user_json(whole.dump()));
        return config;
    };
    // The store gives the engine no key for 改错 while its model is not there (1.9.5), as here; the engine alone,
    // which makes `b`, does not look.
    const auto same_effect = [&](const cxxime::Config& a, cxxime::Config b) {
        CHECK(!a.correct_shortcut.enabled() && b.correct_shortcut.enabled());
        b.correct_shortcut = {};
        return a.layout == b.layout && a.context.rank == b.context.rank &&
               a.context.compose == b.context.compose && a.context.next == b.context.next &&
               a.context.translate == b.context.translate && a.to_user_json() == b.to_user_json();
    };
    const auto engine_reads = [&](const std::string& text) {
        return nlohmann::json::parse(ConfigStore::engine_user_json(package_config, text));
    };

    // The candidate window made horizontal on the Skins page, the Learning page never touched.
    {
        const std::string text = R"({"style":{"layout":"horizontal"}})";
        write_user(text);
        ConfigStore store;
        std::shared_ptr<const cxxime::Config> loaded;
        CHECK(start(&store, &loaded));
        CHECK(loaded && loaded->layout == "horizontal");
        CHECK(loaded && same_effect(*loaded, *as_windows(text)));
        // The settings stay as the user wrote them (a backup carries only this).
        CHECK(nlohmann::json::parse(store.user_config_json()) == nlohmann::json::parse(text));
        CHECK(read_file(user) == text);
        const nlohmann::json read = engine_reads(text);
        CHECK(member(read, "schema", "version") == member(package, "schema", "version"));
        CHECK(member(read, "learning") == nlohmann::json::object());
        CHECK(member(read, "context") == member(package, "context"));
        CHECK(member(read, "style", "layout") == "horizontal");

        // A change: the file gets only the change; the engine still reads the layout.
        PreparedConfigUpdate update;
        unsigned long error = 0;
        CHECK(store.prepare_update({{cxxime::UserConfigMutationKind::kMergePatch, R"({"engine":{"page_size":5}})"}},
                                   &update, &error));
        CHECK(nlohmann::json::parse(update.user_config_json) ==
              nlohmann::json::parse(R"({"style":{"layout":"horizontal"},"engine":{"page_size":5}})"));
        CHECK(update.config && update.config->layout == "horizontal" && update.config->page_size == 5);
        CHECK(store.prepare_update({{cxxime::UserConfigMutationKind::kReplace, text}}, &update, &error));
        CHECK(nlohmann::json::parse(update.user_config_json) == nlohmann::json::parse(text));
        CHECK(update.config && update.config->layout == "horizontal");
    }

    // A plugin chosen for word choice and next words on the Models page: the roles keep the numbers
    // of the package. A plugin counts only where plugin_barrier() is kNone (a hardened build with
    // the zhiyi-plugin-guard helper): only there would the engine migrate the roles to 32. On this
    // test build the effect checks pass either way; the check of what the engine reads is the one
    // that guards the completion (the first case checks that the engine is given it).
    {
        const std::string text = R"({"plugins":{"enable":true,"rank":"example.rank","next":"example.next"}})";
        write_user(text);
        const std::string plugins = cxxime::user_data_path("plugins");
        {   // Not in the plugins folder (a backup brought the choice): not used; the file keeps the choice (1.9.5).
            ConfigStore store;
            std::shared_ptr<const cxxime::Config> loaded;
            CHECK(start(&store, &loaded));
            CHECK(loaded && loaded->plugins.rank.empty() && loaded->plugins.next.empty());
            CHECK(nlohmann::json::parse(store.user_config_json()) == nlohmann::json::parse(text));
        }
        ::mkdir(plugins.c_str(), 0700);
        for (const char* id : {"/example.rank", "/example.next"}) CHECK(::mkdir((plugins + id).c_str(), 0700) == 0);
        ConfigStore store;
        std::shared_ptr<const cxxime::Config> loaded;
        CHECK(start(&store, &loaded));
        CHECK(loaded && same_effect(*loaded, *as_windows(text)));
        CHECK(loaded && member(package, "context", "rank") == loaded->context.rank &&
              member(package, "context", "next") == loaded->context.next);
        CHECK(member(engine_reads(text), "context") == member(package, "context"));
    }

    // No schema.version: the migrations for older files do not run again. A rank_prior_weight of
    // 0.4 is what a file older than 1.1 meant by the default, and is reset only there.
    {
        const std::string text = R"({"laya":{"rank_prior_weight":0.4}})";
        write_user(text);
        ConfigStore store;
        std::shared_ptr<const cxxime::Config> loaded;
        CHECK(start(&store, &loaded));
        CHECK(loaded && same_effect(*loaded, *as_windows(text)));
        CHECK(member(nlohmann::json::parse(loaded ? loaded->to_user_json() : "{}"), "laya", "rank_prior_weight") == 0.4);
    }

    // No settings file yet: the same as the package. Written is only that the two switch keys are off (1.9.5),
    // so that a later start does not take the file for an older one.
    {
        std::remove(user.c_str());
        ConfigStore store;
        std::shared_ptr<const cxxime::Config> loaded;
        CHECK(start(&store, &loaded));
        CHECK(loaded && same_effect(*loaded, package_config));
        const nlohmann::json first =
            nlohmann::json::parse(R"({"shortcuts":{"punct_toggle":"disabled","shape_toggle":"disabled"}})");
        CHECK(nlohmann::json::parse(store.user_config_json()) == first);
        CHECK(file_exists(user) && nlohmann::json::parse(read_file(user)) == first);
    }

    // What the file already says is kept: its own version (a backup from Windows, migrated as that
    // version), its "learning" and "context".
    {
        const std::string text =
            R"({"schema":{"version":"1.2"},"learning":{"chinese_target":""},"context":{"rank":100}})";
        CHECK(engine_reads(text) == nlohmann::json::parse(text));
        write_user(text);
        ConfigStore store;
        std::shared_ptr<const cxxime::Config> loaded;
        CHECK(start(&store, &loaded));
        CHECK(loaded && loaded->context.rank == 64);  // since 1.9.4 the step below (context_step)
    }

    // The old keys of an older Windows file: its context is still migrated from them (64, not the
    // package's numbers).
    {
        const std::string text = R"({"schema":{"version":"1.2"},"laya":{"context_chars":64}})";
        CHECK(member(package, "context", "rank") != 64);
        CHECK(engine_reads(text) == nlohmann::json::parse(text));
        write_user(text);
        ConfigStore store;
        std::shared_ptr<const cxxime::Config> loaded;
        CHECK(start(&store, &loaded));
        CHECK(loaded && loaded->context.rank == 64 && loaded->context.compose == 64);
    }
    // (A whole file of a later Windows has a "context" section, so it is no model for these.)
    for (const char* text : {R"({"plugins":{"context_chars":64}})",
                             R"({"learning":{"translator_context_chars":200}})"}) {
        const nlohmann::json read = engine_reads(text);
        CHECK(!read.contains("context") && member(read, "schema", "version").is_string());
    }
    {
        CHECK(member(package, "context", "translate") != 200);
        write_user(R"({"learning":{"translator_context_chars":200}})");
        ConfigStore store;
        std::shared_ptr<const cxxime::Config> loaded;
        CHECK(start(&store, &loaded));
        CHECK(loaded && loaded->context.translate == 128);  // 200 on its step
    }

    // A file Windows wrote before the "learning" section existed (it has a version): read as
    // Windows reads it, the layout dropped.
    {
        const std::string text = R"({"schema":{"version":"1.0"},"style":{"layout":"horizontal"}})";
        const nlohmann::json read = engine_reads(text);
        CHECK(!read.contains("learning") && member(read, "context") == member(package, "context"));
        write_user(text);
        ConfigStore store;
        std::shared_ptr<const cxxime::Config> loaded;
        CHECK(start(&store, &loaded));
        CHECK(loaded && loaded->layout == "vertical");
    }

    // A "learning" section, no version (a Learning page change): the version and the context are
    // added, the section is the user's.
    {
        const std::string text = R"({"learning":{"chinese_target":""},"style":{"layout":"horizontal"}})";
        const nlohmann::json read = engine_reads(text);
        CHECK(member(read, "learning") == member(nlohmann::json::parse(text), "learning"));
        CHECK(member(read, "schema", "version") == member(package, "schema", "version") &&
              member(read, "context") == member(package, "context"));
        write_user(text);
        ConfigStore store;
        std::shared_ptr<const cxxime::Config> loaded;
        CHECK(start(&store, &loaded));
        CHECK(loaded && loaded->layout == "horizontal" && same_effect(*loaded, *as_windows(text)));
    }

    // Another migration: next_min_probability 0.01 is kept in a file of this program, migrated in
    // a file that says it is older than 1.3.
    {
        const auto next_min = [&](const std::string& text) {
            write_user(text);
            ConfigStore store;
            std::shared_ptr<const cxxime::Config> loaded;
            CHECK(start(&store, &loaded));
            return member(nlohmann::json::parse(loaded ? loaded->to_user_json() : "{}"), "laya",
                          "next_min_probability");
        };
        CHECK(next_min(R"({"laya":{"next_min_probability":0.01}})") == 0.01);
        CHECK(next_min(R"({"schema":{"version":"1.2"},"laya":{"next_min_probability":0.01}})") != 0.01);
    }
    std::remove(user.c_str());
}

// A style key writes a patch that the writer applies later (patches within 16 ms go together).
// Two keys in a row, the second after the writer took the first patch: the first patch, applied
// after the second key, does not put the user back in the first style.
void test_style_keys_are_not_echoed_back() {
    World world;
    SessionManager& mgr = world.mgr();
    ConfigStore store;
    std::shared_ptr<const cxxime::Config> loaded;
    unsigned long error = 0;
    CHECK(store.initialize(cxxime::data_path("default.json"), cxxime::user_data_path("default.json"),
                           cxxime::data_path("themes.json"), &loaded, &error));
    std::atomic<int> applied{0};
    ConfigWriteCoordinator writer;
    CHECK(writer.start(
        &store,
        [&](const std::shared_ptr<const cxxime::Config>& config) {
            if (!mgr.apply_config(config)) {
                mgr.cancel_prepared_config();
                return;
            }
            ++applied;
        },
        [&](const std::shared_ptr<const cxxime::Config>& config, unsigned long* code) {
            return mgr.prepare_config(config, code);
        },
        [&]() { mgr.cancel_prepared_config(); }));
    mgr.set_config_patch_handler([&](const std::string& patch) { writer.enqueue_patch(patch); });
    Typist t(mgr);
    const auto style = [&] { return mgr.get_ime_status(t.id()).second.pinyin_style(); };
    const auto words = [&] { return mgr.get_ime_status(t.id()).second.english_words(); };
    const auto settled = [&] {  // the writer has done everything queued before
        std::string json;
        unsigned long code = 0;
        CHECK(writer.snapshot_user_config(&json, &code));
    };
    CHECK(style() == cxxime::PinyinStyle::kFull);

    // The gap between the keys runs from inside the batch window to past the write of the first
    // patch (an fsync).
    // The flag is an epoch (odd: the second key is down). The sampler counts a wrong style only when
    // the epoch was the same odd value before and after it read the style; with a plain bool, a read
    // of the flag from the round before could meet the first key of the next round.
    std::atomic<int> second_pressed{0};
    std::atomic<int> wrong{0};
    std::atomic<bool> sampling{true};
    std::thread sampler([&] {
        while (sampling) {
            const int before = second_pressed.load();
            if (before % 2 == 1) {
                const bool off = style() != cxxime::PinyinStyle::kFull;
                if (off && second_pressed.load() == before) ++wrong;
            }
            std::this_thread::sleep_for(std::chrono::microseconds(200));
        }
    });
    for (const int gap_ms : {0, 10, 18, 22, 26, 30, 36, 44, 60}) {
        if (second_pressed.load() % 2 == 1) ++second_pressed;  // even: no second key yet
        // (The other style was initials until Windows 1.8.3 removed it (#79): it is full pinyin now.)
        mgr.set_pinyin_style(t.id(), cxxime::PinyinStyle::kShuangpin);
        if (gap_ms > 0) std::this_thread::sleep_for(std::chrono::milliseconds(gap_ms));
        mgr.set_pinyin_style(t.id(), cxxime::PinyinStyle::kFull);
        ++second_pressed;  // odd
        settled();
        CHECK(style() == cxxime::PinyinStyle::kFull);
    }
    sampling = false;
    sampler.join();
    CHECK(wrong.load() == 0);

    // The same for the English words style.
    const bool words_before = words();
    std::atomic<int> words_second{0};
    std::atomic<int> words_wrong{0};
    sampling = true;
    std::thread words_sampler([&] {
        while (sampling) {
            const int before = words_second.load();
            if (before % 2 == 1) {
                const bool off = words() != words_before;
                if (off && words_second.load() == before) ++words_wrong;
            }
            std::this_thread::sleep_for(std::chrono::microseconds(200));
        }
    });
    for (const int gap_ms : {0, 22, 30, 44}) {
        if (words_second.load() % 2 == 1) ++words_second;
        mgr.set_english_style(t.id(), !words_before);
        if (gap_ms > 0) std::this_thread::sleep_for(std::chrono::milliseconds(gap_ms));
        mgr.set_english_style(t.id(), words_before);
        ++words_second;
        settled();
        CHECK(words() == words_before);
    }
    sampling = false;
    words_sampler.join();
    CHECK(words_wrong.load() == 0);

    // A change made in the settings window is not taken for one of the keys' own, also after keys
    // of the same values (their notes expire after two seconds).
    std::this_thread::sleep_for(std::chrono::milliseconds(2200));
    std::string json;
    CHECK(writer.submit(cxxime::UserConfigMutationKind::kMergePatch,
                        "{\"engine\":{\"input_style\":\"shuangpin\"}}", &json, &error));
    CHECK(style() == cxxime::PinyinStyle::kShuangpin);
    CHECK(writer.submit(cxxime::UserConfigMutationKind::kMergePatch,
                        "{\"engine\":{\"input_style\":\"full\"}}", &json, &error));
    CHECK(style() == cxxime::PinyinStyle::kFull);
    // And a key afterwards still goes through.
    mgr.set_pinyin_style(t.id(), cxxime::PinyinStyle::kShuangpin);
    settled();
    CHECK(style() == cxxime::PinyinStyle::kShuangpin);
    CHECK(read_file(cxxime::user_data_path("default.json")).find("shuangpin") != std::string::npos);
    writer.stop();
    mgr.set_config_patch_handler({});
    end_session(mgr, t.id());
}

// Caps Lock is the text service's own key: eaten down and up, whatever the engine answers.
void test_caps_lock_key_is_eaten() {
    World world;
    SessionManager& mgr = world.mgr();
    Typist t(mgr);
    KeyDispatchOutput down = t.send(VK_CAPITAL, cxxime::kKeyModifierCapsLock, false);
    CHECK(down.status == cxxime::IPCStatus::OK && down.eaten);
    KeyDispatchOutput up = t.send(VK_CAPITAL, cxxime::kKeyModifierCapsLock, true);
    CHECK(up.status == cxxime::IPCStatus::OK && up.eaten && up.key_up_handled);
    CHECK(!up.ime_status.chinese_mode());  // the engine saw the lock: not Chinese while it is on
    // The lock off again, typed without it.
    down = t.send(VK_CAPITAL, 0, false);
    CHECK(down.eaten);
    up = t.send(VK_CAPITAL, 0, true);
    CHECK(up.eaten && up.key_up_handled && up.ime_status.chinese_mode());
    t.text("ni");
    CHECK(t.last().composing);
    // No session: the key up is eaten as well (the text service does not ask the server).
    KeyDispatchInput input;
    input.session_id = 0xFFFFFF;
    input.event.keycode = VK_CAPITAL;
    input.event.is_key_up = true;
    CHECK(dispatch_process_key(mgr, input).eaten);
    end_session(mgr, t.id());
}

// The default switch keys of the macOS port through the whole path, over the default config:
// Ctrl+; is the style key (Ctrl+Space is the system's, and is not ours), and Option / Control combinations
// nothing else uses go to the application: since 1.9.5 Ctrl+. and Shift+Space too, which switch punctuation and
// width once they are set, and for a user of an earlier version.
void test_default_shortcuts_on_macos() {
    World world;
    SessionManager& mgr = world.mgr();
    Typist t(mgr);
    const auto status = [&] { return mgr.get_ime_status(t.id()).second; };
    // The input style is the input mode and the pinyin style together (Wubi is a mode).
    const auto style = [&] {
        const cxxime::ImeStatus now = status();
        return std::make_pair(static_cast<int>(now.input_mode), static_cast<int>(now.pinyin_style()));
    };
    const auto first_style = style();
    const cxxime::PinyinStyle first = status().pinyin_style();
    CHECK(first == cxxime::PinyinStyle::kFull);

    // Ctrl+Space is not a switch key here: nothing changes and an idle key is not eaten.
    KeyDispatchOutput out = t.key(VK_SPACE, cxxime::kKeyModifierControl);
    CHECK(out.status == cxxime::IPCStatus::OK);
    CHECK(out.result == cxxime::ProcessResult::REJECTED);
    CHECK(!out.eaten && !out.key_handled && out.commit_text.empty() && !out.composing);
    CHECK(style() == first_style && status().chinese_mode());

    // Ctrl+; cycles the input style in Chinese mode, and comes back to where it began.
    auto before = style();
    int presses = 0;
    do {
        out = t.key(VK_OEM_1, cxxime::kKeyModifierControl);
        CHECK(out.status == cxxime::IPCStatus::OK);
        CHECK(out.result == cxxime::ProcessResult::CYCLE_INPUT_STYLE);
        CHECK(out.eaten && out.key_handled);
        CHECK(style() != before);
        before = style();
    } while (++presses < 8 && style() != first_style);
    CHECK(style() == first_style && presses > 1);

    // ... and switches the English word style in English mode.
    CHECK(dispatch_set_chinese_mode(mgr, t.id(), false).status == cxxime::IPCStatus::OK);
    const bool words = status().english_words();
    out = t.key(VK_OEM_1, cxxime::kKeyModifierControl);
    CHECK(out.result == cxxime::ProcessResult::TOGGLE_ENGLISH_STYLE);
    CHECK(out.eaten && out.key_handled);
    CHECK(status().english_words() == !words);
    t.key(VK_OEM_1, cxxime::kKeyModifierControl);
    CHECK(status().english_words() == words);
    CHECK(dispatch_set_chinese_mode(mgr, t.id(), true).status == cxxime::IPCStatus::OK);

    // Shift+Space and Ctrl+.: no keys of ours in a new installation.
    const bool shape = status().full_shape();
    const bool punct = status().chinese_punct();
    for (const auto& [key, modifiers] : {std::pair{VK_SPACE, cxxime::kKeyModifierShift},
                                         std::pair{VK_OEM_PERIOD, cxxime::kKeyModifierControl}}) {
        out = t.key(key, modifiers);
        CHECK(out.result != cxxime::ProcessResult::TOGGLE_SHAPE && out.result != cxxime::ProcessResult::TOGGLE_PUNCT);
        CHECK(!out.composing);
        CHECK(status().full_shape() == shape && status().chinese_punct() == punct);
    }

    // Set (as in the settings of a user of an earlier version): each switches, and comes back.
    auto with_keys = std::make_shared<cxxime::Config>(*world.config());
    with_keys->shape_toggle_shortcut = {cxxime::kKeyModifierShift, VK_SPACE};
    with_keys->punct_toggle_shortcut = {cxxime::kKeyModifierControl, VK_OEM_PERIOD};
    CHECK(mgr.apply_config(with_keys));
    out = t.key(VK_SPACE, cxxime::kKeyModifierShift);
    CHECK(out.result == cxxime::ProcessResult::TOGGLE_SHAPE);  // the shell eats it by the result
    CHECK(status().full_shape() == !shape);
    t.key(VK_SPACE, cxxime::kKeyModifierShift);
    CHECK(status().full_shape() == shape);
    out = t.key(VK_OEM_PERIOD, cxxime::kKeyModifierControl);
    CHECK(out.result == cxxime::ProcessResult::TOGGLE_PUNCT);
    CHECK(status().chinese_punct() == !punct);
    t.key(VK_OEM_PERIOD, cxxime::kKeyModifierControl);
    CHECK(status().chinese_punct() == punct);

    // Option (Alt) and Control combinations that are no switch key are the application's.
    for (const std::uint32_t modifiers : {cxxime::kKeyModifierAlt, cxxime::kKeyModifierControl}) {
        out = t.key('A', modifiers);
        CHECK(out.result == cxxime::ProcessResult::REJECTED);
        CHECK(!out.eaten && !out.key_handled && out.commit_text.empty() && !out.composing);
    }
    out = t.key(VK_SPACE, cxxime::kKeyModifierAlt);
    CHECK(out.result == cxxime::ProcessResult::REJECTED && !out.eaten);
    out = t.key(VK_OEM_1, cxxime::kKeyModifierAlt);  // Option+; is a symbol of the keyboard
    CHECK(out.result == cxxime::ProcessResult::REJECTED && !out.eaten);
    CHECK(style() == first_style && status().chinese_mode());

    // While composing: the style key still cycles (and the composition stays), Ctrl+Space and
    // Option+key change nothing.
    t.text("nihao");
    CHECK(t.last().composing && t.last().preedit == "ni'hao");
    out = t.key(VK_SPACE, cxxime::kKeyModifierControl);
    CHECK(out.result == cxxime::ProcessResult::REJECTED);
    CHECK(style() == first_style);
    out = t.key('A', cxxime::kKeyModifierAlt);
    CHECK(out.result == cxxime::ProcessResult::REJECTED);
    CHECK(style() == first_style && status().chinese_mode());
    out = t.key(VK_OEM_1, cxxime::kKeyModifierControl);
    CHECK(out.result == cxxime::ProcessResult::CYCLE_INPUT_STYLE);
    CHECK(style() != first_style);
    end_session(mgr, t.id());
}

// ---------------------------------------------------------------------------------------------
// A typed apostrophe (xi'an, fang'an) with the syllable boundaries the shell asks for: the typed
// mark is the boundary, so no second one is added and none may be counted for the cursor or the
// focused part (engine/src/composition_presentation.cc). Counting it gave offsets past the end of
// the preedit, and the whole answer failed: no preedit, no candidates.

std::string without_apostrophes(std::string text) {
    text.erase(std::remove(text.begin(), text.end(), '\''), text.end());
    return text;
}

// An open composition with nothing picked yet: the answer decoded, and its offsets are in it.
bool presentation_is_whole(const KeyDispatchOutput& out) {
    const DecodedPresentation& p = out.presentation;
    const std::string logical = without_apostrophes(out.preedit);
    return out.composing && !out.preedit.empty() && out.preedit_cursor_bytes <= out.preedit.size() &&
           p.display_preedit.text == std::u16string(out.preedit.begin(), out.preedit.end()) &&
           p.logical_preedit.text == std::u16string(logical.begin(), logical.end()) &&
           p.display_preedit.focused_start <= p.display_preedit.focused_end &&
           p.display_preedit.focused_end <= out.preedit.size() &&
           p.logical_preedit.cursor <= logical.size();
}

// Types `keys` one at a time; false when one of the answers was not a whole composition.
bool type_whole(Typist& t, const std::string& keys) {
    bool whole = true;
    for (const char ch : keys) {
        const KeyDispatchOutput out = t.key(vk_for(ch));
        if (out.status != cxxime::IPCStatus::OK || !presentation_is_whole(out)) {
            std::printf("  after '%c' of %s: status %d, preedit \"%s\"\n", ch, keys.c_str(),
                        static_cast<int>(out.status), out.preedit.c_str());
            whole = false;
        }
    }
    return whole;
}

bool has_candidate(const KeyDispatchOutput& out, const std::string& text) {
    for (const auto& item : out.presentation.candidates.items) {
        if (item.text == text) return true;
    }
    return false;
}

void test_apostrophe_separates_syllables() {
    World world;
    Typist t(world.mgr());

    CHECK(type_whole(t, "xi'an"));
    CHECK(t.last().preedit == "xi'an");
    CHECK(t.last().preedit_cursor_bytes == 5);
    CHECK(t.last().presentation.has_syllable_boundaries);
    CHECK(t.first_candidate() == "\xE8\xA5\xBF\xE5\xAE\x89");  // 西安
    CHECK(t.last().presentation.display_preedit.focused_start == 0);
    CHECK(t.last().presentation.display_preedit.focused_end == 5);
    CHECK(t.last().presentation.logical_preedit.text == u"xian");
    CHECK(t.last().presentation.logical_preedit.cursor == 4);
    t.key(VK_SPACE);
    CHECK(t.committed() == "\xE8\xA5\xBF\xE5\xAE\x89" && !t.last().composing);

    t.clear_committed();
    CHECK(type_whole(t, "fang'an"));
    CHECK(t.last().preedit == "fang'an" && t.last().preedit_cursor_bytes == 7);
    CHECK(t.first_candidate() == "\xE6\x96\xB9\xE6\xA1\x88");  // 方案
    t.key(VK_ESCAPE);

    // The apostrophe as the last key of a longer input, and after one.
    CHECK(type_whole(t, "xi'an'"));
    CHECK(t.last().preedit == "xi'an'" && t.last().preedit_cursor_bytes == 6);
    CHECK(has_candidate(t.last(), "\xE8\xA5\xBF\xE5\xAE\x89"));
    t.key(VK_ESCAPE);

    // Typed marks and the engine's own in one input, in both orders.
    CHECK(type_whole(t, "nihao'ma"));
    CHECK(t.last().preedit == "ni'hao'ma" && t.last().preedit_cursor_bytes == 9);
    t.key(VK_ESCAPE);
    CHECK(type_whole(t, "xi'anshi"));
    CHECK(t.last().preedit == "xi'an'shi" && t.last().preedit_cursor_bytes == 9);
    t.key(VK_ESCAPE);
    CHECK(type_whole(t, "tian'an'men"));
    CHECK(t.last().preedit == "tian'an'men" && t.last().preedit_cursor_bytes == 11);
    t.key(VK_ESCAPE);

    // Two in a row are not typed.
    CHECK(type_whole(t, "xi''an"));
    CHECK(t.last().preedit == "xi'an");
    t.key(VK_ESCAPE);
    CHECK(t.committed().empty());

    // Without a composition the apostrophe is a quotation mark, not the start of one.
    const KeyDispatchOutput quote = t.key(VK_OEM_7);
    CHECK(quote.status == cxxime::IPCStatus::OK && !quote.composing);
    CHECK(quote.commit_text == "\xE2\x80\x98");  // ‘

    // The old initials bits (Windows 1.8.3 removed the style, #79) type full pinyin: an
    // abbreviation with an apostrophe keeps it.
    CHECK(dispatch_set_input_style(world.mgr(), t.id(), 2).ime_status.pinyin_style() ==
          cxxime::PinyinStyle::kFull);
    t.clear_committed();
    CHECK(type_whole(t, "x'a"));
    CHECK(t.last().preedit == "x'a" && t.last().preedit_cursor_bytes == 3);
    t.key(VK_ESCAPE);

    // Double pinyin has no apostrophe in its codes: the key ends the composition.
    CHECK(dispatch_set_input_style(world.mgr(), t.id(), 4).status == cxxime::IPCStatus::OK);
    t.clear_committed();
    CHECK(type_whole(t, "xi"));
    const KeyDispatchOutput ends = t.key(VK_OEM_7);
    CHECK(ends.status == cxxime::IPCStatus::OK && !ends.composing && !ends.commit_text.empty());
    CHECK(ends.commit_text.find('\'') == std::string::npos);

    // A client that did not ask for the boundaries sees the letters as typed.
    CHECK(dispatch_set_input_style(world.mgr(), t.id(), 0).status == cxxime::IPCStatus::OK);
    Typist plain(world.mgr(), 0);
    plain.text("xi'an");
    CHECK(plain.last().composing && plain.last().preedit == "xi'an");
    CHECK(plain.last().preedit_cursor_bytes == 5 && !plain.last().presentation.has_syllable_boundaries);
    end_session(world.mgr(), plain.id());
    end_session(world.mgr(), t.id());
}

// Issue #69 (Windows 1.8.2): the expanded candidate panel, as the shell drives it. Only a session
// whose shell declared the capability and whose window draws the panel (expand_supported, with
// every key) opens it; the view of the session goes with every answer.
void test_expanded_panel() {
    World world;
    SessionManager& mgr = world.mgr();
    auto next = std::make_shared<cxxime::Config>(*world.config());
    next->layout = "horizontal";
    next->expand_on_down = true;
    CHECK(mgr.apply_config(next));
    constexpr std::uint64_t kExpanding = kMacCapabilities | cxxime::kClientCapabilityExpandedPanel;

    // The capability is kept (start_session) and the view comes with the keys.
    Typist t(mgr, kExpanding);
    CHECK(mgr.client_capabilities(t.id()) == (kExpanding | cxxime::kClientCapabilityMixedShortcut));
    t.expand_supported = true;
    t.text("shi");
    CHECK(t.last().composing && t.last().presentation.candidates.items.size() >= 2);
    CHECK(t.last().expanded && t.last().expanded->allowed && !t.last().expanded->open);
    const std::string first_page = t.first_candidate();

    // Down opens it; the key up does not close it.
    const KeyDispatchOutput down = t.key(VK_DOWN);
    CHECK(down.status == cxxime::IPCStatus::OK && down.composing);
    CHECK(down.expanded && down.expanded->open);
    CHECK(down.expanded && down.expanded->cells.size() > t.last().presentation.candidates.items.size());
    CHECK(down.expanded && down.expanded->cells.size() <= cxxime::kExpandedCandidateCapacity);
    CHECK(t.last().expanded && t.last().expanded->open);
    KeyDispatchOutput status = dispatch_refresh_candidates(mgr, t.id());
    CHECK(status.expanded && status.expanded->open);
    // The Caps Lock key up never reaches the engine, but its answer still carries the open panel.
    const KeyDispatchOutput caps_up = t.send(VK_CAPITAL, 0, true);
    CHECK(caps_up.eaten && caps_up.key_up_handled);
    CHECK(caps_up.expanded && caps_up.expanded->open);

    // The button and the wheel: close, open, a step.
    CHECK(t.panel(cxxime::ExpandedPanelAction::kClose).expanded &&
          !t.last().expanded->open);
    CHECK(t.panel(cxxime::ExpandedPanelAction::kOpen).expanded && t.last().expanded->open);
    const int highlighted = t.last().expanded->highlighted;
    const KeyDispatchOutput step = t.panel(cxxime::ExpandedPanelAction::kStepNext);
    CHECK(step.status == cxxime::IPCStatus::OK && step.composing && step.expanded && step.expanded->open);
    CHECK(step.expanded && step.expanded->highlighted != highlighted);

    // A click on a cell commits it.
    const cxxime::ExpandedCandidateView view = *t.last().expanded;
    const std::size_t pick = view.cells.size() - 1;
    const int global_index = view.first_index + static_cast<int>(pick);
    t.clear_committed();
    const KeyDispatchOutput clicked = t.click_global(global_index);
    CHECK(clicked.status == cxxime::IPCStatus::OK && !clicked.composing);
    CHECK(clicked.commit_text == view.cells[pick].text);
    CHECK(!clicked.expanded || !clicked.expanded->open);
    // Nothing typed: no panel to act on.
    CHECK(t.panel(cxxime::ExpandedPanelAction::kOpen).status ==
          cxxime::IPCStatus::ERR_ENGINE_PROCESS_FAILED);

    // A window that cannot draw it (the shell says so with the key): Down moves as before.
    t.expand_supported = false;
    t.text("shi");
    CHECK(t.first_candidate() == first_page);
    CHECK(!t.last().expanded);
    t.key(VK_DOWN);
    CHECK(!t.last().expanded || !t.last().expanded->open);
    t.key(VK_ESCAPE);
    end_session(mgr, t.id());

    // A shell that did not declare it: never, whatever the key says.
    Typist plain(mgr);
    plain.expand_supported = true;
    plain.text("shi");
    plain.key(VK_DOWN);
    CHECK(plain.last().composing && !plain.last().expanded);
    end_session(mgr, plain.id());
}

// Issue #63 (Windows 1.8.2): punctuation.auto_pair, where the shell read the text around the caret.
void test_auto_pair() {
    World world;
    SessionManager& mgr = world.mgr();
    auto next = std::make_shared<cxxime::Config>(*world.config());
    next->punctuation_auto_pair = true;
    CHECK(mgr.apply_config(next));
    Typist t(mgr);
    const auto read = [](std::uint32_t before, std::uint32_t after) {
        cxxime::CaretText caret;
        caret.readable = true;
        caret.before = before;
        caret.after = after;
        return caret;
    };

    // ( at the end of the text: the pair, the caret between them.
    t.next_caret = read(0, 0);
    KeyDispatchOutput out = t.key('9', cxxime::kKeyModifierShift);
    CHECK(out.status == cxxime::IPCStatus::OK && !out.composing);
    CHECK(out.commit_text == "\xEF\xBC\x88\xEF\xBC\x89");  // （）
    CHECK(out.caret_shift == -1);
    // ) right before the ） typed with it: steps over it, nothing typed.
    t.next_caret = read(0xFF08, 0xFF09);
    out = t.key('0', cxxime::kKeyModifierShift);
    CHECK(out.status == cxxime::IPCStatus::OK && out.eaten);
    CHECK(out.commit_text.empty() && out.caret_shift == 1);
    // Not read (a client whose caret move is not verified): as before.
    out = t.key('9', cxxime::kKeyModifierShift);
    CHECK(out.commit_text == "\xEF\xBC\x88" && out.caret_shift == 0);
    // Only the character before known: no pair either.
    cxxime::CaretText before_only;
    before_only.before_only = true;
    t.next_caret = before_only;
    out = t.key('9', cxxime::kKeyModifierShift);
    CHECK(out.commit_text == "\xEF\xBC\x88" && out.caret_shift == 0);
    // A pair after a composition: the composition and the pair, the caret between the symbols.
    t.text("ni");
    t.next_caret = read(0, 0);
    out = t.key('9', cxxime::kKeyModifierShift);
    CHECK(out.status == cxxime::IPCStatus::OK && !out.composing);
    CHECK(out.commit_text.size() > 6 &&
          out.commit_text.compare(out.commit_text.size() - 6, 6, "\xEF\xBC\x88\xEF\xBC\x89") == 0);
    CHECK(out.caret_shift == -1);
    end_session(mgr, t.id());
}

// engine.auto_space (Windows 1.8.2): the shell reads the character before the caret only
// (caretBeforeWanted); a word after an English letter is spaced from it.
void test_auto_space_before_caret() {
    World world;
    SessionManager& mgr = world.mgr();
    CHECK(world.config()->english_spaced());
    Typist t(mgr);
    cxxime::CaretText caret;
    caret.before_only = true;
    caret.before = 'a';
    t.next_caret = caret;
    t.text("xie");
    t.clear_committed();
    t.key(VK_SPACE);
    CHECK(t.committed().size() > 1 && t.committed()[0] == ' ');
    // Nothing read before the caret: no space is guessed.
    t.text("xie");
    t.clear_committed();
    t.key(VK_SPACE);
    CHECK(!t.committed().empty() && t.committed()[0] != ' ');
    // A Chinese character before the caret: none either.
    caret.before = 0x4F60;  // 你
    t.next_caret = caret;
    t.text("xie");
    t.clear_committed();
    t.key(VK_SPACE);
    CHECK(!t.committed().empty() && t.committed()[0] != ' ');
    end_session(mgr, t.id());
}

// ---------------------------------------------------------------------------------------------
// Issue #62 / #76 / PR #88: languages, Traditional's methods, the composition-only flag
// (server_app.cc 1.9.0: SET_LANGUAGE, SET_INPUT_STYLE bits 3-5).

// Simplified, English and Traditional ticked (or the given lists), applied to the running
// session manager as a settings change would be.
void tick_languages(World& world, const std::vector<cxxime::Language>& cycle,
                    const std::vector<std::string>& hant_methods = {"full"}) {
    auto next = std::make_shared<cxxime::Config>(*world.config());
    next->input_methods.language_cycle = cycle;
    next->input_methods.hant.methods = hant_methods;
    cxxime::normalize_languages(next->input_methods);
    CHECK(world.mgr().apply_config(next));
}

// A tapped Shift (the left one, down then up with nothing between), as the shell sends a
// flagsChanged pair.
KeyDispatchOutput tap_shift(Typist& t) {
    t.send(VK_LSHIFT, cxxime::kKeyModifierShift, false);
    return t.send(VK_LSHIFT, 0, true);
}

// The bundle of this run has the Traditional data that needs no download (pinyin-hant, zhuyin's
// tones and layouts, 粵拼). The ctest bundle (prepare_test_data.cmake) makes it from the
// repository's data/; a bundle made otherwise (ZHIYI_TEST_DATA_DIR pointing at a folder without it)
// makes the tests that need it say so and check nothing else.
bool bundle_has_traditional() {
    return file_exists(g_data_dir + "/pinyin-hant.dict.bin") &&
           file_exists(g_data_dir + "/zhuyin-tones.bin") &&
           file_exists(g_data_dir + "/zhuyin_layouts.json") &&
           file_exists(g_data_dir + "/jyutping.dict.bin");
}

void test_set_language_and_styles() {
    World world;
    SessionManager& mgr = world.mgr();
    Typist t(mgr);
    const std::uint32_t id = t.id();

    // SET_INPUT_STYLE bit 5 with a table this build does not know: ERR_UNKNOWN_COMMAND, nothing
    // changes (server_app.cc).
    const cxxime::ImeStatus before = dispatch_get_status(mgr, id).ime_status;
    StatusOutput status = dispatch_set_input_style(mgr, id, 32u | (cxxime::kStatusTableCount << 8));
    CHECK(status.status == cxxime::IPCStatus::ERR_UNKNOWN_COMMAND);
    status = dispatch_set_input_style(mgr, id, 32u | (0xFFFFu << 8));
    CHECK(status.status == cxxime::IPCStatus::ERR_UNKNOWN_COMMAND);
    CHECK(dispatch_get_status(mgr, id).ime_status.flags == before.flags);
    // Bit 0 wins over the others (English style), as the server reads them.
    status = dispatch_set_input_style(mgr, id, 1u | 8u | 32u);
    CHECK(status.status == cxxime::IPCStatus::OK && !status.ime_status.english_words());
    status = dispatch_set_input_style(mgr, id, 1u | 2u);
    CHECK(status.status == cxxime::IPCStatus::OK && status.ime_status.english_words());

    // SET_LANGUAGE: English commits the letters typed as they are (as SET_CHINESE_MODE).
    t.text("ni");
    CHECK(t.last().composing);
    KeyDispatchOutput out = dispatch_set_language(mgr, id, cxxime::LanguageCommand::kEnglish);
    CHECK(out.status == cxxime::IPCStatus::OK && out.commit_text == "ni" && !out.composing);
    CHECK(!out.ime_status.chinese_mode() && !out.ime_status.traditional());
    // The same language again: nothing.
    out = dispatch_set_language(mgr, id, cxxime::LanguageCommand::kEnglish);
    CHECK(out.status == cxxime::IPCStatus::OK && out.commit_text.empty() && !out.ime_status.chinese_mode());
    // Traditional is not ticked: nothing changes.
    out = dispatch_set_language(mgr, id, cxxime::LanguageCommand::kTraditional);
    CHECK(out.status == cxxime::IPCStatus::OK && !out.ime_status.chinese_mode() &&
          !out.ime_status.traditional());
    out = dispatch_set_language(mgr, id, cxxime::LanguageCommand::kSimplified);
    CHECK(out.ime_status.chinese_mode() && !out.ime_status.traditional());
    // The next ticked language and back (Simplified, English).
    out = dispatch_set_language(mgr, id, cxxime::LanguageCommand::kNext);
    CHECK(!out.ime_status.chinese_mode());
    out = dispatch_set_language(mgr, id, cxxime::LanguageCommand::kNext);
    CHECK(out.ime_status.chinese_mode());
    // A value this build does not know: no change.
    out = dispatch_set_language(mgr, id, static_cast<cxxime::LanguageCommand>(7));
    CHECK(out.status == cxxime::IPCStatus::OK && out.ime_status.chinese_mode());
    // No such session.
    CHECK(dispatch_set_language(mgr, 999999, cxxime::LanguageCommand::kEnglish).status ==
          cxxime::IPCStatus::ERR_INVALID_SESSION);

    // A Shift tap goes through the ticked languages (Simplified, English) ...
    out = tap_shift(t);
    CHECK(!dispatch_get_status(mgr, id).ime_status.chinese_mode());
    tap_shift(t);
    CHECK(dispatch_get_status(mgr, id).ime_status.chinese_mode());
    // ... and with one language ticked it does nothing; what is typed stays.
    tick_languages(world, {cxxime::Language::kHans});
    t.text("ni");
    tap_shift(t);
    CHECK(dispatch_get_status(mgr, id).ime_status.chinese_mode());
    CHECK(t.last().composing && letters_of(t.last().preedit) == "ni");
    CHECK(t.committed().empty());  // the "ni" before went in by SET_LANGUAGE, not a key
    t.key(VK_ESCAPE);
    end_session(mgr, id);
}

// Traditional asked to be ticked while it is not (tick_language, shared server code): with
// its data, Traditional is ticked by a settings patch (languages.cycle, the other ticked languages
// kept in their order), and SET_LANGUAGE Traditional works once the writer applied it.
void test_tick_traditional_for_input_source() {
    if (!bundle_has_traditional()) {
        std::printf("  (no Traditional data in %s: skipped)\n", g_data_dir.c_str());
        return;
    }
    World world;
    SessionManager& mgr = world.mgr();
    using Tick = SessionManager::LanguageTick;
    Typist t(mgr);
    const std::uint32_t id = t.id();
    ConfigStore store;
    std::shared_ptr<const cxxime::Config> loaded;
    unsigned long error = 0;
    CHECK(store.initialize(cxxime::data_path("default.json"), cxxime::user_data_path("default.json"),
                           cxxime::data_path("themes.json"), &loaded, &error));
    ConfigWriteCoordinator writer;
    CHECK(writer.start(
        &store,
        [&](const std::shared_ptr<const cxxime::Config>& config) {
            if (!mgr.apply_config(config)) mgr.cancel_prepared_config();
        },
        [&](const std::shared_ptr<const cxxime::Config>& config, unsigned long* code) {
            return mgr.prepare_config(config, code);
        },
        [&]() { mgr.cancel_prepared_config(); }));
    // The user ticked English first, then Simplified (the settings' order), not Traditional.
    std::string json;
    CHECK(writer.submit(cxxime::UserConfigMutationKind::kMergePatch,
                        R"({"languages":{"order":["en","zh_hant","zh_hans"],"cycle":["zh_hans","en"]}})",
                        &json, &error));
    const auto settled = [&] {  // the writer has done everything queued before
        std::string snapshot;
        unsigned long code = 0;
        CHECK(writer.snapshot_user_config(&snapshot, &code));
    };

    // No patch handler: nothing can be saved, nothing changes.
    CHECK(mgr.tick_language(cxxime::Language::kHant, false) == Tick::kNotTicked);
    CHECK(mgr.tick_language(cxxime::Language::kHant, true) == Tick::kNotSaved);
    KeyDispatchOutput out = dispatch_set_language(mgr, id, cxxime::LanguageCommand::kTraditional);
    CHECK(out.status == cxxime::IPCStatus::OK && !out.ime_status.traditional());

    mgr.set_config_patch_handler([&](const std::string& patch) { writer.enqueue_patch(patch); });
    // Asked without writing: still not ticked, nothing queued.
    CHECK(mgr.tick_language(cxxime::Language::kHant, false) == Tick::kNotTicked);
    settled();
    CHECK(mgr.tick_language(cxxime::Language::kHant, false) == Tick::kNotTicked);
    // Written: ticked once the writer applied it, the others kept, in the settings' order.
    CHECK(mgr.tick_language(cxxime::Language::kHant, true) == Tick::kQueued);
    settled();
    CHECK(mgr.tick_language(cxxime::Language::kHant, false) == Tick::kTicked);
    CHECK(mgr.tick_language(cxxime::Language::kHant, true) == Tick::kTicked);
    const nlohmann::json saved = nlohmann::json::parse(read_file(cxxime::user_data_path("default.json")));
    CHECK(saved["languages"]["cycle"] == nlohmann::json::array({"en", "zh_hant", "zh_hans"}));
    t.text("ni");
    out = dispatch_set_language(mgr, id, cxxime::LanguageCommand::kTraditional);
    CHECK(out.status == cxxime::IPCStatus::OK && out.ime_status.chinese_mode() && out.ime_status.traditional());
    CHECK(out.commit_text == "ni");  // as SET_LANGUAGE always does with letters typed
    t.text("toufa");
    CHECK(t.first_candidate() == "頭髮");
    t.key(VK_ESCAPE);
    writer.stop();
    mgr.set_config_patch_handler({});
    end_session(mgr, id);
}

// Simplified asked to be ticked while it is not (a zh-TW user who ticked only
// Traditional and English): Simplified is ticked by the same settings patch (languages.cycle in
// the settings' order), and SET_LANGUAGE Simplified works once the writer applied it. Needs no
// Traditional data; only the two Chinese languages are ticked this way.
void test_tick_simplified_for_input_source() {
    World world;
    SessionManager& mgr = world.mgr();
    using Tick = SessionManager::LanguageTick;
    Typist t(mgr);
    const std::uint32_t id = t.id();
    ConfigStore store;
    std::shared_ptr<const cxxime::Config> loaded;
    unsigned long error = 0;
    CHECK(store.initialize(cxxime::data_path("default.json"), cxxime::user_data_path("default.json"),
                           cxxime::data_path("themes.json"), &loaded, &error));
    ConfigWriteCoordinator writer;
    CHECK(writer.start(
        &store,
        [&](const std::shared_ptr<const cxxime::Config>& config) {
            if (!mgr.apply_config(config)) mgr.cancel_prepared_config();
        },
        [&](const std::shared_ptr<const cxxime::Config>& config, unsigned long* code) {
            return mgr.prepare_config(config, code);
        },
        [&]() { mgr.cancel_prepared_config(); }));
    std::string json;
    CHECK(writer.submit(cxxime::UserConfigMutationKind::kMergePatch,
                        R"({"languages":{"order":["zh_hant","en","zh_hans"],"cycle":["zh_hant","en"]}})",
                        &json, &error));
    const auto settled = [&] {
        std::string snapshot;
        unsigned long code = 0;
        CHECK(writer.snapshot_user_config(&snapshot, &code));
    };
    settled();
    // English is the only other language usable without Traditional's data: Simplified is not
    // ticked, and SET_LANGUAGE Simplified is refused.
    CHECK(mgr.tick_language(cxxime::Language::kHans, false) == Tick::kNotTicked);
    CHECK(mgr.tick_language(cxxime::Language::kHans, true) == Tick::kNotSaved);  // no handler
    CHECK(mgr.tick_language(cxxime::Language::kEnglish, false) == Tick::kNotSaved);
    KeyDispatchOutput out = dispatch_set_language(mgr, id, cxxime::LanguageCommand::kEnglish);
    CHECK(out.status == cxxime::IPCStatus::OK && !out.ime_status.chinese_mode());
    out = dispatch_set_language(mgr, id, cxxime::LanguageCommand::kSimplified);
    CHECK(out.status == cxxime::IPCStatus::OK && !out.ime_status.chinese_mode());

    mgr.set_config_patch_handler([&](const std::string& patch) { writer.enqueue_patch(patch); });
    CHECK(mgr.tick_language(cxxime::Language::kHans, false) == Tick::kNotTicked);
    settled();
    CHECK(mgr.tick_language(cxxime::Language::kHans, false) == Tick::kNotTicked);
    CHECK(mgr.tick_language(cxxime::Language::kEnglish, true) == Tick::kNotSaved);  // never written
    CHECK(mgr.tick_language(cxxime::Language::kHans, true) == Tick::kQueued);
    settled();
    CHECK(mgr.tick_language(cxxime::Language::kHans, false) == Tick::kTicked);
    CHECK(mgr.tick_language(cxxime::Language::kHans, true) == Tick::kTicked);
    const nlohmann::json saved = nlohmann::json::parse(read_file(cxxime::user_data_path("default.json")));
    CHECK(saved["languages"]["cycle"] == nlohmann::json::array({"zh_hant", "en", "zh_hans"}));
    out = dispatch_set_language(mgr, id, cxxime::LanguageCommand::kSimplified);
    CHECK(out.status == cxxime::IPCStatus::OK && out.ime_status.chinese_mode() && !out.ime_status.traditional());
    t.text("toufa");
    CHECK(t.first_candidate() == "头发");
    t.key(VK_ESCAPE);
    writer.stop();
    mgr.set_config_patch_handler({});
    end_session(mgr, id);
}

void test_composition_only_flag() {
    World world;
    SessionManager& mgr = world.mgr();
    // Issue #120: English begun by Shift+letter offers words, the letters first: a page to show.
    Typist with(mgr, kMacCapabilities | cxxime::kClientCapabilityCompositionOnly);
    CHECK(dispatch_get_status(mgr, with.id()).ime_status.english_words());
    with.key('H', cxxime::kKeyModifierShift);
    KeyDispatchOutput out = with.key('E');
    CHECK(out.composing && !out.presentation.composition_only);
    CHECK(out.presentation.candidates.items.size() > 1 && item_texts(out).front() == "He");
    with.key(VK_ESCAPE);
    // PR #88: without them (Config::english.completion_in_ascii) nothing but the letters is there: flagged for
    // a client that understands it ...
    auto config = std::make_shared<cxxime::Config>(*world.config());
    config->english.completion_in_ascii = false;
    CHECK(mgr.apply_config(config));
    out = with.key('H', cxxime::kKeyModifierShift);
    CHECK(out.status == cxxime::IPCStatus::OK && out.composing);
    CHECK(out.presentation.candidates.items.empty());
    CHECK(out.presentation.composition_only);
    with.key(VK_ESCAPE);
    // ... a pinyin composition with candidates is not.
    with.text("ni");
    CHECK(with.last().composing && !with.last().presentation.candidates.items.empty());
    CHECK(!with.last().presentation.composition_only);
    with.key(VK_ESCAPE);
    end_session(mgr, with.id());

    // Without the capability the flag is never sent.
    Typist without(mgr);
    out = without.key('H', cxxime::kKeyModifierShift);
    CHECK(out.composing && !out.presentation.composition_only);
    without.key(VK_ESCAPE);
    end_session(mgr, without.id());
}

void test_traditional_languages_and_methods() {
    if (!bundle_has_traditional()) {
        std::printf("  (no Traditional data in %s: pinyin-hant.dict.bin, zhuyin-tones.bin, zhuyin_layouts.json "
                    "or jyutping.dict.bin is missing (prepare_test_data.cmake makes them from data/): "
                    "skipped)\n",
                    g_data_dir.c_str());
        return;
    }
    World world;
    SessionManager& mgr = world.mgr();
    tick_languages(world, {cxxime::Language::kHans, cxxime::Language::kEnglish, cxxime::Language::kHant},
                   {"full", "zhuyin", "jyutping"});
    Typist t(mgr, kMacCapabilities | cxxime::kClientCapabilityCompositionOnly);
    const std::uint32_t id = t.id();

    // Traditional, from SET_LANGUAGE: its own dictionary.
    KeyDispatchOutput out = dispatch_set_language(mgr, id, cxxime::LanguageCommand::kTraditional);
    CHECK(out.status == cxxime::IPCStatus::OK && out.ime_status.chinese_mode() &&
          out.ime_status.traditional());
    t.text("toufa");
    CHECK(t.first_candidate() == "頭髮");
    t.key(VK_ESCAPE);

    // A Shift tap: Traditional -> Simplified -> English -> Traditional (the ticked order).
    tap_shift(t);
    cxxime::ImeStatus status = dispatch_get_status(mgr, id).ime_status;
    CHECK(status.chinese_mode() && !status.traditional());
    tap_shift(t);
    CHECK(!dispatch_get_status(mgr, id).ime_status.chinese_mode());
    tap_shift(t);
    status = dispatch_get_status(mgr, id).ime_status;
    CHECK(status.chinese_mode() && status.traditional());

    // SET_INPUT_STYLE bit 3: zhuyin (dachen). The window is shut while typing: composition only.
    StatusOutput style = dispatch_set_input_style(mgr, id, 8);
    CHECK(style.status == cxxime::IPCStatus::OK && style.ime_status.zhuyin() &&
          !style.ime_status.jyutping() && style.ime_status.traditional());
    t.text("rup ");
    CHECK(t.last().composing);
    CHECK(t.last().preedit.find("今") != std::string::npos);
    CHECK(t.last().presentation.composition_only);
    // In-sentence caret: Left moves it back over a syllable, Right moves it to the end again.
    t.text("wu0 ");
    const std::size_t end = t.last().preedit_cursor_bytes;
    CHECK(end == t.last().preedit.size());
    t.key(VK_LEFT);
    CHECK(t.last().composing && t.last().preedit_cursor_bytes < end);
    t.key(VK_RIGHT);
    CHECK(t.last().preedit_cursor_bytes == end);
    // Down opens the list: candidates, no longer composition only.
    out = t.key(VK_DOWN);
    CHECK(out.composing && !out.presentation.candidates.items.empty());
    CHECK(!out.presentation.composition_only);
    t.key(VK_ESCAPE);
    t.key(VK_ESCAPE);
    CHECK(!t.last().composing);

    // Bit 4: 粵拼.
    style = dispatch_set_input_style(mgr, id, 16);
    CHECK(style.status == cxxime::IPCStatus::OK && style.ime_status.jyutping() && !style.ime_status.zhuyin());
    t.text("neihou");
    CHECK(t.first_candidate() == "你好");
    t.key(VK_ESCAPE);

    // Full pinyin again (in Traditional set_pinyin_style is Traditional's method).
    style = dispatch_set_input_style(mgr, id, 0);
    CHECK(style.status == cxxime::IPCStatus::OK && !style.ime_status.zhuyin() &&
          !style.ime_status.jyutping() && style.ime_status.traditional());
    // A built-in table that is not installed (no table data in this bundle): the first ticked
    // method stays in use.
    style = dispatch_set_input_style(mgr, id, 32u | (1u << 8));
    CHECK(style.status == cxxime::IPCStatus::OK &&
          style.ime_status.input_mode != cxxime::InputMode::WUBI);

    // The menu offers the three languages, Simplified first, and Traditional's ticked methods.
    const cxxime::ImeMenuChoices choices = mgr.menu_choices();
    CHECK((choices.languages == std::vector<cxxime::ImeMenuCommand>{
              cxxime::ImeMenuCommand::kChinese, cxxime::ImeMenuCommand::kEnglish,
              cxxime::ImeMenuCommand::kTraditional}));
    CHECK((choices.hant_methods == std::vector<cxxime::ImeMenuCommand>{
              cxxime::ImeMenuCommand::kPinyin, cxxime::ImeMenuCommand::kZhuyin,
              cxxime::ImeMenuCommand::kJyutping}));
    end_session(mgr, id);
}

// Windows 1.8.3: nothing typed in a password or private box is learned (the engine's
// private_input_): neither a candidate picked nor English letters committed with Enter. Elsewhere
// letters committed with Enter in Chinese input become an English word of the user's.
void test_private_box_learns_nothing() {
    World world;
    SessionManager& mgr = world.mgr();
    const auto preferences = [&] {
        return mgr.query_lexicon_entries(cxxime::LexiconResource::kCandidatePreference, "",
                                         cxxime::UserDictKind::PINYIN, 0, 1, false)
            .resource_total;
    };
    const auto english_word = [](const std::string& typed) {
        const auto english = cxxime::EnglishLearning::shared();
        return english && english->is_user_word(typed);
    };
    Typist t(mgr);
    CHECK(dispatch_set_context(mgr, t.id(), "", cxxime::kContextPrivate) == cxxime::IPCStatus::OK);
    const std::size_t before = preferences();
    t.text("shi");
    CHECK(t.last().presentation.candidates.items.size() >= 2);
    t.click(1);
    CHECK(preferences() == before);
    for (int i = 0; i < 3; ++i) {
        t.text("zyqtest");
        t.clear_committed();
        t.key(VK_RETURN);
        CHECK(t.committed() == "zyqtest");
    }
    CHECK(!english_word("zyqtest"));
    end_session(mgr, t.id());

    // The same in a box that is not private.
    Typist open(mgr);
    CHECK(dispatch_set_context(mgr, open.id(), "", cxxime::kContextTextRead) == cxxime::IPCStatus::OK);
    open.text("shi");
    open.click(1);
    CHECK(preferences() == before + 1);
    for (int i = 0; i < 3; ++i) {
        open.text("zyqtest");
        open.clear_committed();
        open.key(VK_RETURN);
        CHECK(open.committed() == "zyqtest");
    }
    CHECK(english_word("zyqtest"));
    end_session(mgr, open.id());
}

// The diagnostic log (diagnostics.trace_mode) says what was typed only for a key whose box the shell
// asked and found not private (KeyDispatchInput::typed_may_be_logged), and never once the session knows
// that the box is private. The other keys leave a record marked private, with no code and no counts.
void test_private_box_in_the_diagnostic_log() {
    World world;
    SessionManager& mgr = world.mgr();
    auto config = std::make_shared<cxxime::Config>(*world.config());
    config->diagnostics.trace_mode = cxxime::DiagnosticTraceMode::kVerbose;
    CHECK(mgr.apply_config(config));
    const std::string path = world.user_dir() + "/logs/server-trace.jsonl";
    Typist t(mgr);
    const auto type = [&](const std::string& letters, std::optional<bool> may_be_logged) {
        for (const char ch : letters) {
            KeyDispatchInput input;
            input.session_id = t.id();
            input.event.keycode = vk_for(ch);
            if (may_be_logged) input.typed_may_be_logged = *may_be_logged;
            CHECK(dispatch_process_key(mgr, input).composing);
        }
        dispatch_clear_composition(mgr, t.id());
    };
    type("ni", true);
    type("hao", std::nullopt);  // the default
    CHECK(dispatch_set_context(mgr, t.id(), "", cxxime::kContextPrivate) == cxxime::IPCStatus::OK);
    type("zhong", true);  // the session knows better
    CHECK(dispatch_set_context(mgr, t.id(), "", cxxime::kContextNewInputBox) == cxxime::IPCStatus::OK);
    type("wo", true);

    // The records are written in order, so the last one brings all before it.
    const auto has = [](const std::string& log, const char* code) {
        return log.find(std::string("\"input\":\"") + code + "\"") != std::string::npos;
    };
    CHECK(wait_for([&] { return has(read_file(path), "wo"); }, 20000));
    const std::string log = read_file(path);
    CHECK(has(log, "n") && has(log, "ni"));
    for (const char* code : {"h", "ha", "hao", "z", "zh", "zho", "zhon", "zhong"}) CHECK(!has(log, code));
    std::size_t hidden = 0;
    std::istringstream lines(log);
    for (std::string line; std::getline(lines, line);) {
        const auto record = nlohmann::json::parse(line, nullptr, false);
        CHECK(record.is_object());
        if (!record.is_object() || !record.value("private", false)) continue;
        ++hidden;
        CHECK(record.value("input", "?").empty());
    }
    CHECK(hidden >= 8);  // "hao" and "zhong", a key each
    end_session(mgr, t.id());
    config = std::make_shared<cxxime::Config>(*config);
    config->diagnostics.trace_mode = cxxime::DiagnosticTraceMode::kOff;
    CHECK(mgr.apply_config(config));
}

// Issue #64 (Windows 1.8.3): a typo the engine reads as other letters is marked in the preedit
// (the corrected range, display and logical) while a candidate that corrects it is highlighted;
// Enter commits the letters as typed.
void test_corrected_range_and_enter() {
    World world;
    Typist t(world.mgr());
    // "yinweo" does not read as pinyin: the candidates of "yinwei" come after the list as typed.
    t.text("yinweo");
    CHECK(t.last().composing && !t.last().presentation.candidates.items.empty());
    bool marked = false;
    for (int i = 0; i < 9 && !marked; ++i) {
        const KeyDispatchOutput& shown = t.last();
        const PreeditText& display = shown.presentation.display_preedit;
        const PreeditText& logical = shown.presentation.logical_preedit;
        if (!display.corrected.empty()) {
            marked = true;
            CHECK(logical.corrected.size() == display.corrected.size() &&
                  shown.presentation.corrected_bytes.size() == display.corrected.size());
            for (std::size_t n = 0; n < display.corrected.size() && n < logical.corrected.size(); ++n) {
                const cxxime::KeyRange on_screen = display.corrected[n], typed = logical.corrected[n];
                std::printf("corrected: preedit %s, range %zu..%zu (logical %zu..%zu), highlighted %d\n",
                            shown.preedit.c_str(), on_screen.begin, on_screen.end, typed.begin, typed.end,
                            shown.presentation.candidates.highlighted);
                CHECK(on_screen.begin < on_screen.end && on_screen.end <= display.text.size());
                CHECK(typed.begin < typed.end && typed.end <= logical.text.size());
            }
            break;
        }
        t.key(VK_DOWN);
    }
    CHECK(marked);
    t.clear_committed();
    const KeyDispatchOutput enter = t.key(VK_RETURN);
    CHECK(enter.status == cxxime::IPCStatus::OK && !enter.composing);
    CHECK(t.committed() == "yinweo");
    // As typed, without a typo: no range.
    t.text("nihao");
    CHECK(t.last().presentation.display_preedit.corrected.empty());
    t.key(VK_ESCAPE);
    end_session(world.mgr(), t.id());
}

// Windows 1.8.2: the Shoudao shuangpin scheme (5 in the status).
void test_shoudao_status() {
    World world;
    SessionManager& mgr = world.mgr();
    auto next = std::make_shared<cxxime::Config>(*world.config());
    next->pinyin_style = cxxime::PinyinStyle::kShuangpin;
    next->shuangpin_scheme = "shoudao_shuangpin";
    CHECK(mgr.apply_config(next));
    Typist t(mgr);
    const cxxime::ImeStatus status = dispatch_get_status(mgr, t.id()).ime_status;
    CHECK(status.pinyin_style() == cxxime::PinyinStyle::kShuangpin);
    CHECK(status.shuangpin_scheme() == 5);
    t.text("nihd");  // the scheme's sample: ni hao
    CHECK(t.last().composing && t.first_candidate() == "\xE4\xBD\xA0\xE5\xA5\xBD");  // 你好
    t.key(VK_ESCAPE);
    end_session(mgr, t.id());
}

void test_apostrophe_cursor_focus_and_editing() {
    World world;
    Typist t(world.mgr());

    // Left across the typed mark and back, Home and End: the cursor is where it is in the input.
    CHECK(type_whole(t, "xi'an"));
    for (std::size_t expected = 5; expected-- > 0;) {
        const KeyDispatchOutput out = t.key(VK_LEFT);
        CHECK(out.status == cxxime::IPCStatus::OK && presentation_is_whole(out));
        CHECK(out.preedit == "xi'an" && out.preedit_cursor_bytes == expected);
    }
    for (std::size_t expected = 1; expected <= 5; ++expected) {
        const KeyDispatchOutput out = t.key(VK_RIGHT);
        CHECK(out.status == cxxime::IPCStatus::OK && presentation_is_whole(out));
        CHECK(out.preedit == "xi'an" && out.preedit_cursor_bytes == expected);
    }
    KeyDispatchOutput out = t.key(VK_HOME);
    CHECK(presentation_is_whole(out) && out.preedit_cursor_bytes == 0);
    out = t.key(VK_END);
    CHECK(presentation_is_whole(out) && out.preedit_cursor_bytes == 5);
    t.key(VK_ESCAPE);

    // "nihao'ma": one mark of the engine's (after ni) and one typed. A cursor after the engine's
    // mark is one byte further on; the typed one moves nothing.
    CHECK(type_whole(t, "nihao'ma"));
    // Shown as ni'hao'ma; the places after Left, Left, ... from the end.
    for (const std::size_t expected : {8, 7, 6, 5, 4, 3, 1, 0}) {
        out = t.key(VK_LEFT);
        CHECK(out.status == cxxime::IPCStatus::OK && presentation_is_whole(out));
        CHECK(out.preedit == "ni'hao'ma" && out.preedit_cursor_bytes == expected);
    }
    t.key(VK_ESCAPE);

    // The focused part follows the highlighted candidate: all of it for 西安, the first syllable
    // with its mark for a candidate of "xi" alone.
    CHECK(type_whole(t, "xi'an"));
    const std::string xi = "\xE8\xA5\xBF";  // 西
    int partial = -1;
    for (int page = 0; page < 6 && partial < 0; ++page) {
        const auto& items = t.last().presentation.candidates.items;
        for (std::size_t index = 0; index < items.size(); ++index) {
            if (items[index].text == xi) partial = static_cast<int>(index);
        }
        if (partial < 0) t.key(VK_NEXT);
        CHECK(presentation_is_whole(t.last()));
    }
    CHECK(partial >= 0);
    if (partial >= 0) {
        while (t.last().presentation.candidates.highlighted < partial) t.key(VK_DOWN);
        CHECK(presentation_is_whole(t.last()));
        CHECK(t.last().preedit == "xi'an" && t.last().preedit_cursor_bytes == 5);
        CHECK(t.last().presentation.display_preedit.focused_start == 0);
        CHECK(t.last().presentation.display_preedit.focused_end == 3);

        // Picking it takes the mark with the syllable; the rest stays to be typed.
        out = t.click(partial);
        CHECK(out.status == cxxime::IPCStatus::OK && out.composing && out.commit_text.empty());
        CHECK(out.preedit == xi + "an" && out.preedit_cursor_bytes == 5);
        CHECK(out.converted_prefix_bytes == 3);
        // Backspace at the start of the rest opens the picked word again, mark and all.
        t.key(VK_LEFT);
        t.key(VK_LEFT);
        out = t.key(VK_BACK);
        CHECK(out.status == cxxime::IPCStatus::OK && presentation_is_whole(out));
        CHECK(out.preedit == "xi'an");
    }
    t.key(VK_ESCAPE);

    // Editing can leave a mark first or two together, which typing does not.
    CHECK(type_whole(t, "xi'an"));
    t.key(VK_HOME);
    out = t.key(VK_DELETE);
    CHECK(presentation_is_whole(out) && without_apostrophes(out.preedit) == "ian");
    out = t.key(VK_DELETE);
    CHECK(out.status == cxxime::IPCStatus::OK && presentation_is_whole(out));
    CHECK(out.preedit == "'an" && out.preedit_cursor_bytes == 0);
    out = t.key(VK_END);
    CHECK(presentation_is_whole(out) && out.preedit_cursor_bytes == 3);
    t.key(VK_ESCAPE);

    CHECK(type_whole(t, "xi'an"));
    t.key(VK_LEFT);
    out = t.key(VK_OEM_7);
    CHECK(presentation_is_whole(out) && out.preedit == "xi'a'n" && out.preedit_cursor_bytes == 5);
    t.key(VK_LEFT);
    out = t.key(VK_BACK);
    CHECK(out.status == cxxime::IPCStatus::OK && presentation_is_whole(out));
    CHECK(out.preedit == "xi''n" && out.preedit_cursor_bytes == 3);
    out = t.key(VK_END);
    CHECK(presentation_is_whole(out) && out.preedit_cursor_bytes == 5);
    // No third one beside them.
    t.key(VK_LEFT);
    out = t.key(VK_OEM_7);
    CHECK(out.preedit == "xi''n");
    t.key(VK_ESCAPE);
    CHECK(t.committed().empty());

    // Many edits in a fixed order: no answer may come out empty or with offsets outside it.
    const std::uint32_t keys[] = {'X', 'I', 'A', 'N', 'G', 'H', VK_OEM_7, VK_OEM_7, VK_OEM_7,
                                  VK_LEFT, VK_LEFT, VK_RIGHT, VK_BACK, VK_DELETE, VK_HOME, VK_END,
                                  VK_DOWN};
    std::uint32_t seed = 12345;
    int bad = 0;
    for (int step = 0; step < 2000; ++step) {
        seed = seed * 1103515245u + 12345u;
        const std::uint32_t vk = keys[(seed >> 16) % (sizeof(keys) / sizeof(keys[0]))];
        if (t.last().composing && t.last().preedit.size() > 24) t.key(VK_ESCAPE);
        out = t.key(vk);
        if (out.composing && !presentation_is_whole(out)) ++bad;
    }
    CHECK(bad == 0);
    CHECK(t.committed().find('\'') == std::string::npos);
    end_session(world.mgr(), t.id());
}

// ---------------------------------------------------------------------------------------------

} // namespace

int main() {
    const char* data = std::getenv("ZHIYI_TEST_DATA_DIR");
    if (!data || !*data) {
        std::printf("ZHIYI_TEST_DATA_DIR is not set (see platform/README.md); skipped\n");
        return 77;
    }
    g_data_dir = data;
    g_root = test_support::make_temp_dir("zhiyi-session-test");
    setenv("ZHIYI_HOME", g_root.c_str(), 1);
    for (const char* name : {"ZHIYI_USER_DATA_DIR", "ZHIYI_LOCAL_DATA_DIR", "ZHIYI_LOG_DIR",
                             "ZHIYI_RESOURCE_DIR", "ZHIYI_TEMP_DIR"}) {
        unsetenv(name);
    }
    cxxime::set_data_dir(g_data_dir);

    const std::vector<std::pair<const char*, std::function<void()>>> tests = {
        {"sessions created and destroyed", test_sessions_created_and_destroyed},
        {"typing and committing", test_typing_and_committing},
        {"status requests", test_status_requests},
        {"voice hooks", test_voice_hooks},
        {"learning after a restart", test_learning_after_restart},
        {"config apply while composing", test_config_apply_while_composing},
        {"config change keeps or ends it", test_config_change_keeps_or_ends_composition},
        {"two sessions from two threads", test_two_sessions_from_two_threads},
        {"destroy while typing", test_destroy_while_typing},
        {"reload while typing", test_reload_while_typing},
        {"reload keeps the composition", test_reload_keeps_composition},
        {"reload keeps highlight, page, picks", test_reload_keeps_highlight_page_and_picks},
        {"reload clamps the highlight", test_reload_clamps_highlight},
        {"reload stops on the last page", test_reload_stops_on_the_last_page_that_exists},
        {"reload: later page rebuilt", test_reload_walks_to_a_later_page_built_from_the_first},
        {"reload with other dictionaries", test_reload_with_other_dictionaries},
        {"reload keeps an English word", test_reload_keeps_an_english_word},
        {"reload keeps an ASCII run", test_reload_keeps_an_ascii_run},
        {"reload keeps an ASCII run after a pick", test_reload_keeps_an_ascii_run_after_a_pick},
        {"config change drops the aux code", test_config_change_drops_the_aux_code},
        {"uppercase aux letters", test_uppercase_aux_letters_in_the_preedit},
        {"shuangpin direct aux codes (#93)", test_shuangpin_direct_aux_codes_through_dispatch},
        {"text for translate, voice plugins", test_text_read_for_translate_and_voice_plugins},
        {"style ahead of the settings", test_style_ahead_of_settings},
        {"reload without the Wubi dictionary", test_reload_without_the_wubi_dictionary},
        {"reload: deadline cuts the page", test_reload_deadline_cuts_the_first_page},
        {"next words through the notifier", test_next_words_through_the_notifier},
        {"next words: the arrow keys and Space (#87)", test_next_word_arrow_keys},
        {"reload keeps learning", test_reload_keeps_learning},
        {"word list import during a reload", test_word_list_import_during_reload},
        {"shared state updates are not lost", test_shared_state_updates_are_not_lost},
        {"style keys are not echoed back", test_style_keys_are_not_echoed_back},
        {"settings file read as Windows", test_settings_file_read_as_windows_writes_it},
        {"caps lock key is eaten", test_caps_lock_key_is_eaten},
        {"default shortcuts on macOS", test_default_shortcuts_on_macos},
        {"apostrophe separates syllables", test_apostrophe_separates_syllables},
        {"apostrophe: cursor, focus, editing", test_apostrophe_cursor_focus_and_editing},
        {"expanded panel", test_expanded_panel},
        {"private box learns nothing", test_private_box_learns_nothing},
        {"private box in the diagnostic log", test_private_box_in_the_diagnostic_log},
        {"corrected range and Enter", test_corrected_range_and_enter},
        {"Shoudao status", test_shoudao_status},
        {"auto pair", test_auto_pair},
        {"auto space before the caret", test_auto_space_before_caret},
        {"set language and input styles", test_set_language_and_styles},
        {"composition-only flag (#88)", test_composition_only_flag},
        {"Traditional languages and methods", test_traditional_languages_and_methods},
        {"Traditional ticked by tick_language", test_tick_traditional_for_input_source},
        {"Simplified ticked by tick_language", test_tick_simplified_for_input_source},
    };
    // ZHIYI_TEST_ONLY=text: only the tests whose name has it (while working on one).
    const char* only = std::getenv("ZHIYI_TEST_ONLY");
    for (const auto& [name, run] : tests) {
        if (only && *only && std::string(name).find(only) == std::string::npos) continue;
        const int before = test_support::failures().load();
        const auto start = Clock::now();
        run();
        std::printf("%-36s %s (%lld ms)\n", name,
                    test_support::failures().load() == before ? "ok" : "FAILED",
                    static_cast<long long>(std::chrono::duration_cast<std::chrono::milliseconds>(
                                               Clock::now() - start).count()));
    }
    if (test_support::failures().load() != 0) {
        std::printf("%d check(s) failed; files kept in %s\n", test_support::failures().load(),
                    g_root.c_str());
        return 1;
    }
    test_support::remove_tree(g_root);
    std::printf("all session checks passed\n");
    return 0;
}
