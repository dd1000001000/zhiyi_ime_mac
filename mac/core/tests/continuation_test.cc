// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The background model paths of SessionManager (start_background_continuation, the continuation
// worker and the next words worker) end to end, over the real dictionaries and the test-only
// model of fake_laya_rerank.cc: a long jyutping is typed, the model "finishes" later, the client is
// told, asks for the page (REFRESH_CANDIDATES) and gets the model's sentence; and the cases around
// it: a newer composition, a session that ended, a client that cannot be told, a model that is
// not ready, stop() while the model runs, and many starts and stops while sessions type.
//
// Needs the dictionary bundle (ZHIYI_TEST_DATA_DIR, or ctest's fixture). Run it under the
// sanitizers (platform/README.md); the stress tests are written for ThreadSanitizer.

#include <algorithm>
#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <cstdio>
#include <functional>
#include <mutex>
#include <random>
#include <string>
#include <thread>
#include <vector>

#include <dirent.h>
#include <unistd.h>

#include <json.hpp>

#include <cxxime/dict.h>
#include <cxxime/engine_runtime.h>
#include <cxxime/experience_log.h>
#include <cxxime/input_methods.h>
#include <cxxime/pinyin_resource.h>
#include <cxxime/steady_text.h>

#include "fake_laya_rerank.h"
#include "test_support.h"
#include "watchdog.h"
#include "world_support.h"

namespace {

using namespace world_support;
using namespace zhiyi::mac;
using namespace std::chrono_literals;

constexpr std::uint64_t kRefreshCapabilities =
    kMacCapabilities | cxxime::kClientCapabilityCandidateRefresh;
constexpr std::uint64_t kNextWordsCapabilities =
    kRefreshCapabilities | cxxime::kClientCapabilityNextWords;
const char* const kLongPinyin = "gamjattintinheihouhou";  // jyutping, 今日天天氣好好

// The shell's side of the refresh notifier: it only looks the session up and queues; the "main
// thread" (the test) asks for the page.
struct Notifications {
    std::mutex mutex;
    std::condition_variable signal;
    std::vector<std::uint32_t> asked;  // the notifier was asked about these sessions
    std::vector<std::uint32_t> fired;  // and the closure it returned ran for these
    bool can_notify = true;            // false: the client cannot be told (an empty closure)
    std::atomic<bool> closed{false};   // set after stop_background_continuation returned

    SessionManager::RefreshNotifier make() {
        return [this](std::uint32_t id) -> std::function<void()> {
            CHECK(!closed.load());  // the workers are joined: nothing is asked any more
            {
                std::lock_guard<std::mutex> lock(mutex);
                asked.push_back(id);
                signal.notify_all();
                if (!can_notify) return {};
            }
            return [this, id] {
                std::lock_guard<std::mutex> lock(mutex);
                fired.push_back(id);
                signal.notify_all();
            };
        };
    }
    bool wait_fired(std::size_t count, int milliseconds = 10000) {
        std::unique_lock<std::mutex> lock(mutex);
        return signal.wait_for(lock, std::chrono::milliseconds(milliseconds),
                               [&] { return fired.size() >= count; });
    }
    std::size_t fired_count() {
        std::lock_guard<std::mutex> lock(mutex);
        return fired.size();
    }
    std::size_t asked_count() {
        std::lock_guard<std::mutex> lock(mutex);
        return asked.size();
    }
    bool wait_asked(std::size_t count, int milliseconds = 10000) {
        std::unique_lock<std::mutex> lock(mutex);
        return signal.wait_for(lock, std::chrono::milliseconds(milliseconds),
                               [&] { return asked.size() >= count; });
    }
};

// A gate in the model: while it is closed every compute_continuation / next_words call waits.
class ModelGate {
public:
    void close() {
        std::lock_guard<std::mutex> lock(mutex_);
        open_ = false;
    }
    void open() {
        std::lock_guard<std::mutex> lock(mutex_);
        open_ = true;
        signal_.notify_all();
    }
    // Called in the model: counts the arrival, waits for open().
    void pass() {
        std::unique_lock<std::mutex> lock(mutex_);
        ++arrived_;
        signal_.notify_all();
        signal_.wait(lock, [&] { return open_; });
    }
    bool wait_arrived(int count, int milliseconds = 10000) {
        std::unique_lock<std::mutex> lock(mutex_);
        return signal_.wait_for(lock, std::chrono::milliseconds(milliseconds),
                                [&] { return arrived_ >= count; });
    }

private:
    std::mutex mutex_;
    std::condition_variable signal_;
    bool open_ = true;
    int arrived_ = 0;
};

WorldOptions laya_world(int continuation_delay_ms = 0) {
    WorldOptions options;
    options.laya = true;
    options.tweak = [continuation_delay_ms](cxxime::Config& config) {
        config.laya.continuation_delay_ms = continuation_delay_ms;
        config.laya.next_words = true;
        // Scoring the composer's lattice and going on from it is the translators' way to a model's sentence, which
        // 1.9.5 keeps for what the candidate search does not read: jyutping without its n-gram (long_input). The
        // search's way (LayaRerank::sentence_scores) has the real model in laya_model/session_test.cc.
        config.laya.ngram_yue.clear();
        config.input_methods.language_cycle = {cxxime::Language::kHans, cxxime::Language::kEnglish, cxxime::Language::kHant};
        config.input_methods.hant.methods = {"full", "jyutping"};
        // The fake model's pick is the composer's second sentence; these tests are about the
        // continuation path, not how many sentences lead page 1: no long-input cut to one or two
        // of them (issue #89, engine.long_input_syllables), as Windows' later_pages_test does.
        config.long_input_syllables = 0;
    };
    return options;
}

// A session that types jyutping.
void to_jyutping(Typist& t, SessionManager& mgr) {
    CHECK(dispatch_set_language(mgr, t.id(), cxxime::LanguageCommand::kTraditional).status == cxxime::IPCStatus::OK);
    CHECK(dispatch_set_input_style(mgr, t.id(), 16).ime_status.jyutping());
}

std::vector<std::string> texts(const KeyDispatchOutput& page) {
    std::vector<std::string> out;
    for (const auto& item : page.presentation.candidates.items) out.push_back(item.text);
    return out;
}

// ---------------------------------------------------------------------------------------------
// The test model is the one linked

void test_the_fake_model_is_linked() {
    fake_laya::reset();
    CHECK(fake_laya::linked());
    // The engine's stub has no way to say yes here: only the fake follows the test's settings.
    CHECK(!cxxime::LayaRerank::instance().has_next_words());
    fake_laya::set_next_words(true, {"x"});
    CHECK(cxxime::LayaRerank::instance().has_next_words());
    fake_laya::set_next_words(false, {});
    CHECK(!cxxime::LayaRerank::instance().has_next_words());
    CHECK(&cxxime::LayaRerank::instance() == &cxxime::LayaRerank::instance());
    cxxime::LayaRerank::instance().set_continuation_in_background(true);
    CHECK(fake_laya::background());
    cxxime::LayaRerank::instance().set_continuation_in_background(false);
    CHECK(!fake_laya::background());
}

// ---------------------------------------------------------------------------------------------
// Long pinyin

// The whole path: type, the model finishes, the client is told, REFRESH_CANDIDATES, the model's
// sentence is first and recommended, and committing takes it.
void test_long_pinyin_refresh_path() {
    fake_laya::reset();
    ModelGate model;
    fake_laya::set_compute_hook([&](const cxxime::ContinuationWork&) { model.pass(); });
    Notifications notes;
    World world(laya_world());
    SessionManager& mgr = world.mgr();
    mgr.start_background_continuation(notes.make());
    CHECK(fake_laya::background());

    model.close();  // type with the model busy: only the latest composition keeps a job
    Typist t(mgr, kRefreshCapabilities);
    to_jyutping(t, mgr);
    t.text(kLongPinyin);
    CHECK(t.last().composing && t.last().status == cxxime::IPCStatus::OK);
    const std::vector<std::string> before = texts(t.last());
    CHECK(before.size() >= 2);
    const auto typed = fake_laya::counters();
    CHECK(typed.span_scorers > 0);
    CHECK(typed.prepare_missing > 0);   // the paths the model lacked were noted
    CHECK(typed.prepare_cached == 0);
    CHECK(typed.works_taken > 0);
    CHECK(typed.applies_lattice == 0);  // the page of the key was composed without the model
    CHECK(model.wait_arrived(1));
    CHECK(notes.fired_count() == 0);    // nothing is told while the model works
    model.open();

    CHECK(notes.wait_fired(1));
    CHECK(notes.fired.at(0) == t.id());
    const auto done = fake_laya::counters();
    CHECK(done.computes_finished >= 1);
    CHECK(!fake_laya::computed_keys().empty());
    for (const std::string& key : fake_laya::computed_keys()) {
        CHECK(key.find('\x1f') != std::string::npos && key.find(':') != std::string::npos);
    }
    // Nothing changes until the client asks: the page it shows is the page of the key.
    CHECK(texts(t.last()) == before);

    const std::uint64_t revision_before = t.last().candidate_revision;
    const KeyDispatchOutput page = t.refresh();
    CHECK(page.status == cxxime::IPCStatus::OK && page.composing);
    const std::vector<std::string> after = texts(page);
    CHECK(after.size() >= 2);
    CHECK(after.at(0) == before.at(1) && after.at(1) == before.at(0));  // the model's pick first
    CHECK(page.presentation.candidates.items.at(0).recommended);
    CHECK(!page.presentation.candidates.items.at(1).recommended);
    CHECK(page.candidate_revision > revision_before);  // the shell sees a new page
    CHECK(fake_laya::counters().applies_lattice >= 1);
    CHECK(fake_laya::counters().prepare_cached > 0);  // composed from the cache, not asked again

    // Asking again does not change it, and no new work is made for the same composition.
    const auto works = fake_laya::counters().works_taken;
    const KeyDispatchOutput again = t.refresh();
    CHECK(texts(again) == after);
    CHECK(fake_laya::counters().works_taken == works);

    // What the client shows is what space commits.
    t.key(VK_SPACE);
    CHECK(!t.committed().empty() && t.committed() == after.at(0));
    mgr.stop_background_continuation();
    notes.closed = true;
    CHECK(notes.fired_count() == 1);
}

// While the model works on one composition the user types on: the result of the older one is
// not told, the newest one is, and the keys in between are never computed.
void test_a_newer_composition_replaces_the_job_and_the_old_result_is_not_told() {
    fake_laya::reset();
    ModelGate model;
    fake_laya::set_compute_hook([&](const cxxime::ContinuationWork&) { model.pass(); });
    Notifications notes;
    World world(laya_world());
    SessionManager& mgr = world.mgr();
    mgr.start_background_continuation(notes.make());
    Typist t(mgr, kRefreshCapabilities);
    to_jyutping(t, mgr);
    model.close();
    t.text("gamjattintinhei");         // 5 syllables: the model is asked
    CHECK(model.wait_arrived(1));      // it is working on this one
    const std::size_t first_keys = fake_laya::computed_keys().size();
    CHECK(first_keys == 0);            // (not finished)
    t.text("hou");                     // the composition moves on, twice
    t.text("hou");
    const std::vector<std::string> latest = texts(t.last());
    model.open();
    CHECK(notes.wait_fired(1));
    mgr.stop_background_continuation();
    notes.closed = true;
    // The first job finished for a composition that is gone: not told. The newest was.
    CHECK(notes.fired_count() == 1);
    const auto counters = fake_laya::counters();
    CHECK(counters.computes_started == 2);  // the old one, and the latest; the keys in between: never
    // The page asked for now is the page of the composition on screen, with the model's pick.
    const KeyDispatchOutput page = t.refresh();
    CHECK(page.composing && page.preedit == t.last().preedit);
    CHECK(texts(page).size() >= 2 && texts(page).at(0) == latest.at(1));
}

// The session ends while the model works: the result finds nobody, nothing is asked or told.
void test_the_session_ends_before_the_model_finishes() {
    fake_laya::reset();
    ModelGate model;
    fake_laya::set_compute_hook([&](const cxxime::ContinuationWork&) { model.pass(); });
    Notifications notes;
    World world(laya_world());
    SessionManager& mgr = world.mgr();
    mgr.start_background_continuation(notes.make());
    Typist t(mgr, kRefreshCapabilities);
    to_jyutping(t, mgr);
    model.close();
    t.text(kLongPinyin);
    CHECK(model.wait_arrived(1));
    t.end();
    model.open();
    mgr.stop_background_continuation();  // joins: the worker has reported by now
    notes.closed = true;
    CHECK(fake_laya::counters().computes_finished >= 1);
    CHECK(notes.asked_count() == 0);
    CHECK(notes.fired_count() == 0);
}

// A client without the refresh capability would show one page and commit another: no job at all.
void test_a_client_that_cannot_refresh_gets_no_background_work() {
    fake_laya::reset();
    Notifications notes;
    World world(laya_world());
    SessionManager& mgr = world.mgr();
    mgr.start_background_continuation(notes.make());
    Typist t(mgr, kMacCapabilities);  // no kClientCapabilityCandidateRefresh
    to_jyutping(t, mgr);
    t.text(kLongPinyin);
    CHECK(t.last().composing);
    CHECK(fake_laya::counters().prepare_missing > 0);  // the engine noted what it lacked
    mgr.stop_background_continuation();
    notes.closed = true;
    CHECK(fake_laya::counters().computes_started == 0);  // but nothing was computed
    CHECK(notes.asked_count() == 0);
}

// The model is not ready (no model file yet, or no continuation head): nothing is told, the page
// stays the page of the key, and typing is not affected.
void test_a_model_that_is_not_ready_changes_nothing() {
    fake_laya::reset();
    fake_laya::set_model_ready(false);
    Notifications notes;
    World world(laya_world());
    SessionManager& mgr = world.mgr();
    mgr.start_background_continuation(notes.make());
    Typist t(mgr, kRefreshCapabilities);
    to_jyutping(t, mgr);
    t.text(kLongPinyin);
    const std::vector<std::string> before = texts(t.last());
    CHECK(wait_for([] { return fake_laya::counters().computes_finished >= 1; }, 10000));
    mgr.stop_background_continuation();
    notes.closed = true;
    CHECK(notes.asked_count() == 0 && notes.fired_count() == 0);
    CHECK(fake_laya::computed_keys().empty());
    const KeyDispatchOutput page = t.refresh();
    CHECK(texts(page) == before);
    CHECK(fake_laya::counters().applies_lattice == 0);  // nothing was ever cached
}

// The client cannot be reached (its notifier gives no closure): the result is not kept for a
// refresh nobody asked for.
void test_a_client_that_cannot_be_told_keeps_its_page() {
    fake_laya::reset();
    Notifications notes;
    notes.can_notify = false;
    World world(laya_world());
    SessionManager& mgr = world.mgr();
    mgr.start_background_continuation(notes.make());
    Typist t(mgr, kRefreshCapabilities);
    to_jyutping(t, mgr);
    t.text(kLongPinyin);
    const std::vector<std::string> before = texts(t.last());
    CHECK(wait_for([&] { return notes.asked_count() >= 1; }, 10000));
    mgr.stop_background_continuation();
    notes.closed = true;
    CHECK(notes.fired_count() == 0);
    // (A later key may use what the model has cached for its own composition; the refresh itself
    // must not compose the page again.)
    const int lattice_before = fake_laya::counters().applies_lattice;
    CHECK(texts(t.refresh()) == before);
    CHECK(fake_laya::counters().applies_lattice == lattice_before);
}

// Without laya in the settings the model is not even asked for a scorer.
void test_no_model_work_when_laya_is_off() {
    fake_laya::reset();
    Notifications notes;
    WorldOptions options = laya_world();
    options.laya = false;
    World world(options);
    SessionManager& mgr = world.mgr();
    mgr.start_background_continuation(notes.make());
    Typist t(mgr, kRefreshCapabilities);
    to_jyutping(t, mgr);
    t.text(kLongPinyin);
    CHECK(t.last().composing);
    mgr.stop_background_continuation();
    notes.closed = true;
    CHECK(fake_laya::counters().span_scorers == 0);
    CHECK(fake_laya::counters().computes_started == 0);
}

// stop_background_continuation waits for the model call that runs and tells nobody afterwards;
// the flag goes back; typing goes on without the background; start again works.
void test_stop_waits_for_the_model_and_start_again_works() {
    fake_laya::reset();
    ModelGate model;
    fake_laya::set_compute_hook([&](const cxxime::ContinuationWork&) { model.pass(); });
    Notifications notes;
    World world(laya_world());
    SessionManager& mgr = world.mgr();
    mgr.start_background_continuation(notes.make());
    mgr.start_background_continuation(notes.make());  // already started: nothing
    CHECK(fake_laya::counters().background_on == 1);
    Typist t(mgr, kRefreshCapabilities);
    to_jyutping(t, mgr);
    model.close();
    t.text(kLongPinyin);
    CHECK(model.wait_arrived(1));
    std::atomic<bool> stopped{false};
    std::thread stopper([&] {
        mgr.stop_background_continuation();
        stopped = true;
    });
    std::this_thread::sleep_for(50ms);
    CHECK(!stopped.load());  // it waits for the model call
    model.open();
    stopper.join();
    notes.closed = true;
    CHECK(stopped.load());
    CHECK(!fake_laya::background());
    CHECK(notes.fired_count() == 0);  // the result of the call that was running is dropped
    // Typing goes on: the model is asked inside the key now (no background work is made).
    const auto before = fake_laya::counters();
    t.key(vk_for('a'));
    CHECK(t.last().composing);
    CHECK(fake_laya::counters().works_taken == before.works_taken);
    CHECK(fake_laya::counters().computes_started == before.computes_started);
    mgr.stop_background_continuation();  // again: nothing
    CHECK(fake_laya::counters().background_off == 1);

    // And a new start works again, with a worker of its own.
    notes.closed = false;
    model.open();
    mgr.start_background_continuation(notes.make());
    CHECK(fake_laya::background());
    Typist u(mgr, kRefreshCapabilities);
    to_jyutping(u, mgr);
    u.text(kLongPinyin);
    CHECK(notes.wait_fired(1));
    mgr.stop_background_continuation();
    notes.closed = true;
    CHECK(notes.fired.size() >= 1);
}

// A SessionManager that goes away with the workers running: its destructor stops them.
void test_destroying_the_session_manager_stops_the_workers() {
    fake_laya::reset();
    ModelGate model;
    fake_laya::set_compute_hook([&](const cxxime::ContinuationWork&) { model.pass(); });
    Notifications notes;
    {
        World world(laya_world());
        SessionManager& mgr = world.mgr();
        mgr.start_background_continuation(notes.make());
        Typist t(mgr, kRefreshCapabilities);
        to_jyutping(t, mgr);
        model.close();
        t.text(kLongPinyin);
        CHECK(model.wait_arrived(1));
        std::thread opener([&] {
            std::this_thread::sleep_for(30ms);
            model.open();
        });
        world.shut_down();  // stops the workers first, as the exit of the input method does
        opener.join();
    }
    notes.closed = true;
    CHECK(!fake_laya::background());
}

// Many starts and stops while sessions type and end on other threads. The model is slowed a
// little so that stops land inside a call. Nothing may be asked of the notifier after a stop
// returned, and ThreadSanitizer sees every access.
void test_start_stop_while_sessions_type() {
    fake_laya::reset();
    fake_laya::set_compute_hook([](const cxxime::ContinuationWork&) {
        std::this_thread::sleep_for(std::chrono::microseconds(300));
    });
    World world(laya_world());
    SessionManager& mgr = world.mgr();
    std::mt19937 random(777);
#if defined(__has_feature)
#if __has_feature(address_sanitizer) || __has_feature(thread_sanitizer)
    const int cycles = 8;
#else
    const int cycles = 25;
#endif
#else
    const int cycles = 25;
#endif
    for (int cycle = 0; cycle < cycles; ++cycle) {
        Notifications notes;
        mgr.start_background_continuation(notes.make());
        std::atomic<bool> go{false};
        std::atomic<bool> finish{false};
        std::vector<std::thread> typists;
        for (int i = 0; i < 2; ++i) {
            typists.emplace_back([&] {
                while (!go.load()) std::this_thread::yield();
                while (!finish.load()) {
                    Typist t(mgr, kRefreshCapabilities);
                    to_jyutping(t, mgr);
                    for (const char* c = kLongPinyin; *c && !finish.load(); ++c) t.key(vk_for(*c));
                    t.key(VK_ESCAPE);
                    t.end();
                }
            });
        }
        go = true;
        std::this_thread::sleep_for(std::chrono::microseconds(1000 + random() % 8000));
        mgr.stop_background_continuation();
        notes.closed = true;
        finish = true;
        for (auto& typist : typists) typist.join();
        CHECK(!fake_laya::background());
    }
    CHECK(fake_laya::counters().background_on == fake_laya::counters().background_off);
}

// ---------------------------------------------------------------------------------------------
// Next words

// Commits "nihao" and waits for the notification of the page of next words.
void commit_nihao(Typist& t) {
    t.text("nihao");
    t.key(VK_SPACE);
}

void test_next_words_from_the_model() {
    fake_laya::reset();
    fake_laya::set_next_words(true, {"\xE4\xB8\x96\xE7\x95\x8C", "\xE6\x9C\x8B\xE5\x8F\x8B"});
    Notifications notes;
    World world(laya_world());
    SessionManager& mgr = world.mgr();
    mgr.start_background_continuation(notes.make());
    Typist t(mgr, kNextWordsCapabilities);
    commit_nihao(t);
    CHECK(t.committed() == "\xE4\xBD\xA0\xE5\xA5\xBD");
    CHECK(notes.wait_fired(1));
    CHECK(notes.fired.at(0) == t.id());
    const KeyDispatchOutput page = t.refresh();
    CHECK(page.predicting && !page.composing);
    CHECK((texts(page) == std::vector<std::string>{"\xE4\xB8\x96\xE7\x95\x8C", "\xE6\x9C\x8B\xE5\x8F\x8B"}));
    mgr.stop_background_continuation();
    notes.closed = true;
    const auto contexts = fake_laya::next_words_contexts();
    CHECK(contexts.size() == 1);
    CHECK(!contexts.empty() && contexts[0].size() >= 6 &&
          contexts[0].compare(contexts[0].size() - 6, 6, "\xE4\xBD\xA0\xE5\xA5\xBD") == 0);  // 你好
}

// Windows 1.9.6 (#141, #144): Tab types the highlighted word, else the first; ← on the first word and → on the
// last do nothing once and then close the page and are the application's.
void test_next_words_tab_and_the_ends() {
    fake_laya::reset();
    fake_laya::set_next_words(true, {"甲", "乙", "丙"});
    Notifications notes;
    World world(laya_world());
    SessionManager& mgr = world.mgr();
    mgr.start_background_continuation(notes.make());
    Typist t(mgr, kNextWordsCapabilities | cxxime::kClientCapabilityNextWordKeys);
    int asked = 0;
    const auto open_page = [&] {
        t.key(VK_ESCAPE);
        commit_nihao(t);
        CHECK(notes.wait_fired(++asked));
        const KeyDispatchOutput page = t.refresh();
        CHECK(page.predicting && texts(page).size() == 3 && page.presentation.candidates.highlighted < 0);
    };
    const auto at = [&] { return t.last().presentation.candidates.highlighted; };

    open_page();
    CHECK(!t.key(VK_TAB, MOD_SHIFT).eaten);  // not a plain Tab

    open_page();
    KeyDispatchOutput out = t.key(VK_TAB);
    CHECK(out.eaten && out.commit_text == "甲");

    CHECK(notes.wait_fired(++asked));  // the words after it: Tab again
    CHECK(texts(t.refresh()).size() == 3);
    t.key(VK_RIGHT);
    CHECK(t.last().eaten && at() == 0);
    t.key(VK_RIGHT);
    CHECK(at() == 1);
    out = t.key(VK_TAB);
    CHECK(out.eaten && out.commit_text == "乙");
    CHECK(notes.wait_fired(++asked));
    t.refresh();

    // ← on the first word.
    open_page();
    t.key(VK_LEFT);
    CHECK(at() == 0);
    out = t.key(VK_LEFT);
    CHECK(out.eaten && out.predicting && at() == 0);
    out = t.key(VK_LEFT);
    CHECK(!out.eaten && !out.predicting && out.commit_text.empty());

    // → on the last; another direction in between counts anew, ↓ stays.
    open_page();
    for (int i = 0; i < 3; ++i) t.key(VK_RIGHT);
    CHECK(at() == 2);
    CHECK(t.key(VK_RIGHT).eaten);
    CHECK(t.key(VK_LEFT).eaten && at() == 1);
    CHECK(t.key(VK_RIGHT).eaten && at() == 2);
    CHECK(t.key(VK_RIGHT).eaten && t.key(VK_DOWN).eaten && t.key(VK_DOWN).eaten && at() == 2);
    CHECK(t.key(VK_RIGHT).eaten);
    CHECK(!t.key(VK_RIGHT).eaten);

    // The last is the last one shown: the shell draws two. A window not measured yet says nothing about it.
    open_page();
    const auto press = [&](std::uint32_t vk, std::uint32_t shown) {
        KeyDispatchInput input;
        input.session_id = t.id();
        input.event.keycode = vk;
        input.candidate_panel_visible = true;
        input.shell_visible_count = shown;
        return zhiyi::mac::dispatch_process_key(mgr, input);
    };
    for (int i = 0; i < 2; ++i) out = press(VK_RIGHT, 0);
    CHECK(out.presentation.candidates.highlighted == 1);
    out = press(VK_RIGHT, 0);
    CHECK(out.eaten && out.presentation.candidates.highlighted == 2);
    // The third word went out of the window: the first Tab only brings the highlight back.
    out = press(VK_TAB, 2);
    CHECK(out.eaten && out.commit_text.empty() && out.presentation.candidates.highlighted == 1);
    out = press(VK_TAB, 2);
    CHECK(out.eaten && out.commit_text == "乙");

    // No page: Tab is the application's.
    t.end();
    Typist other(mgr, kNextWordsCapabilities | cxxime::kClientCapabilityNextWordKeys);
    CHECK(!other.key(VK_TAB).eaten);
    mgr.stop_background_continuation();
    notes.closed = true;
}

void test_next_words_without_a_decoder_are_not_asked_for() {
    fake_laya::reset();
    fake_laya::set_next_words(false, {"x"});
    Notifications notes;
    World world(laya_world());
    SessionManager& mgr = world.mgr();
    mgr.start_background_continuation(notes.make());
    Typist t(mgr, kNextWordsCapabilities);
    commit_nihao(t);
    mgr.stop_background_continuation();
    notes.closed = true;
    CHECK(fake_laya::counters().next_words_started == 0);
    CHECK(notes.asked_count() == 0);
    CHECK(!t.refresh().predicting);
}

void test_next_words_for_a_client_without_the_capability_are_not_asked_for() {
    fake_laya::reset();
    fake_laya::set_next_words(true, {"x"});
    Notifications notes;
    World world(laya_world());
    SessionManager& mgr = world.mgr();
    mgr.start_background_continuation(notes.make());
    Typist t(mgr, kRefreshCapabilities);  // no kClientCapabilityNextWords
    commit_nihao(t);
    mgr.stop_background_continuation();
    notes.closed = true;
    CHECK(fake_laya::counters().next_words_started == 0);
}

void test_next_words_switched_off_in_the_settings_are_not_asked_for() {
    fake_laya::reset();
    fake_laya::set_next_words(true, {"x"});
    Notifications notes;
    WorldOptions options = laya_world();
    options.tweak = [](cxxime::Config& config) { config.laya.next_words = false; };
    World world(options);
    SessionManager& mgr = world.mgr();
    mgr.start_background_continuation(notes.make());
    Typist t(mgr, kNextWordsCapabilities);
    commit_nihao(t);
    mgr.stop_background_continuation();
    notes.closed = true;
    CHECK(fake_laya::counters().next_words_started == 0);
}

// An empty answer is not shown and tells nobody.
void test_next_words_empty_answer_tells_nobody() {
    fake_laya::reset();
    fake_laya::set_next_words(true, {});
    Notifications notes;
    World world(laya_world());
    SessionManager& mgr = world.mgr();
    mgr.start_background_continuation(notes.make());
    Typist t(mgr, kNextWordsCapabilities);
    commit_nihao(t);
    CHECK(wait_for([] { return fake_laya::counters().next_words_finished >= 1; }, 10000));
    mgr.stop_background_continuation();  // joins: the report has been made
    notes.closed = true;
    CHECK(notes.asked_count() == 0 && notes.fired_count() == 0);
    CHECK(!t.refresh().predicting);
}

// The session ends while the model works on the words.
void test_next_words_session_ends_before_the_model_finishes() {
    fake_laya::reset();
    fake_laya::set_next_words(true, {"w"});
    ModelGate model;
    fake_laya::set_next_words_hook([&](const std::string&, const std::string&) { model.pass(); });
    Notifications notes;
    World world(laya_world());
    SessionManager& mgr = world.mgr();
    mgr.start_background_continuation(notes.make());
    model.close();
    Typist t(mgr, kNextWordsCapabilities);
    commit_nihao(t);
    CHECK(model.wait_arrived(1));
    t.end();
    model.open();
    mgr.stop_background_continuation();
    notes.closed = true;
    CHECK(fake_laya::counters().next_words_finished == 1);
    CHECK(notes.asked_count() == 0 && notes.fired_count() == 0);
}

// Issue #95: laya.next_words is a switch of its own. With word choice and sentences off
// (laya.rank, laya.compose) the model still answers a commit with next words.
void test_next_words_without_rank_and_compose_are_still_shown() {
    fake_laya::reset();
    fake_laya::set_next_words(true, {"x"});
    Notifications notes;
    WorldOptions options = laya_world();
    options.tweak = [](cxxime::Config& config) {
        config.laya.rank = false;
        config.laya.compose = false;
        config.laya.next_words = true;
        config.long_input_syllables = 0;  // as laya_world
    };
    World world(options);
    SessionManager& mgr = world.mgr();
    mgr.start_background_continuation(notes.make());
    Typist t(mgr, kNextWordsCapabilities);
    commit_nihao(t);
    CHECK(notes.wait_fired(1));
    const KeyDispatchOutput page = t.refresh();
    CHECK(page.predicting && (texts(page) == std::vector<std::string>{"x"}));
    mgr.stop_background_continuation();
    notes.closed = true;
    CHECK(fake_laya::counters().next_words_started == 1);
}

// Issue #95: laya.rank and laya.compose off: typing asks the model for nothing (no word choice,
// no sentence scoring, no continuation); laya.compose off alone: no sentence work either.
void test_rank_and_compose_switched_off_ask_nothing() {
    for (const bool rank : {false, true}) {
        fake_laya::reset();
        WorldOptions options = laya_world();
        options.tweak = [rank](cxxime::Config& config) {
            config.laya.rank = rank;
            config.laya.compose = false;
            config.laya.next_words = true;
            config.long_input_syllables = 0;  // as laya_world
        };
        World world(options);
        Typist t(world.mgr(), kNextWordsCapabilities);
        t.text("nihao");
        const auto counted = fake_laya::counters();
        CHECK(counted.span_scorers == 0);
        CHECK(counted.applies_lattice == 0);
        CHECK(counted.works_taken == 0 && counted.computes_started == 0);
        if (!rank) CHECK(counted.applies == 0);
        t.end();
    }
}

// laya.next_words off with the other two on: no model work for next words.
void test_next_words_switched_off_are_not_asked_for() {
    fake_laya::reset();
    fake_laya::set_next_words(true, {"x"});
    Notifications notes;
    WorldOptions options = laya_world();
    options.tweak = [](cxxime::Config& config) {
        config.laya.rank = true;
        config.laya.compose = true;
        config.laya.next_words = false;
        config.long_input_syllables = 0;  // as laya_world
    };
    World world(options);
    SessionManager& mgr = world.mgr();
    mgr.start_background_continuation(notes.make());
    Typist t(mgr, kNextWordsCapabilities);
    commit_nihao(t);
    mgr.stop_background_continuation();
    notes.closed = true;
    CHECK(fake_laya::counters().next_words_started == 0);
    CHECK(notes.fired_count() == 0);
}

// The user types on while the model works on the words: they are for an earlier place and are
// dropped; the words of the commit after it are shown.
void test_next_words_for_an_earlier_place_are_dropped() {
    fake_laya::reset();
    fake_laya::set_next_words(true, {"w1", "w2"});
    ModelGate model;
    fake_laya::set_next_words_hook([&](const std::string&, const std::string&) { model.pass(); });
    Notifications notes;
    World world(laya_world());
    SessionManager& mgr = world.mgr();
    mgr.start_background_continuation(notes.make());
    model.close();
    Typist t(mgr, kNextWordsCapabilities);
    commit_nihao(t);                // the words for the first commit are being computed
    CHECK(model.wait_arrived(1));
    commit_nihao(t);                // the user committed again meanwhile: a newer request
    model.open();
    CHECK(notes.wait_fired(1));
    mgr.stop_background_continuation();
    notes.closed = true;
    CHECK(fake_laya::counters().next_words_started == 2);
    CHECK(notes.fired_count() == 1);  // only the newer request's words are told
    const KeyDispatchOutput page = t.refresh();
    CHECK(page.predicting && texts(page).size() == 2);
}

// Next words belong to the text of the box they were asked in: in another box, and in a private one, those
// still computed are dropped and those shown are gone. The same box reporting its text drops nothing.
void test_next_words_stay_in_their_box() {
    struct Report {
        const char* text;
        std::uint32_t flags;
        bool kept;
    };
    const std::vector<Report> reports = {
        {"other", cxxime::kContextTextRead | cxxime::kContextNewInputBox, false},
        {"", cxxime::kContextNewInputBox, false},
        {"", cxxime::kContextPrivate, false},
        {"", cxxime::kContextPrivate | cxxime::kContextNewInputBox, false},
        {"\xE4\xBD\xA0\xE5\xA5\xBD", cxxime::kContextTextRead, true},
    };
    for (const Report& report : reports) {
        for (const bool shown : {false, true}) {
            fake_laya::reset();
            fake_laya::set_next_words(true, {"w1", "w2"});
            ModelGate model;
            fake_laya::set_next_words_hook([&](const std::string&, const std::string&) { model.pass(); });
            Notifications notes;
            World world(laya_world());
            SessionManager& mgr = world.mgr();
            mgr.start_background_continuation(notes.make());
            if (!shown) model.close();
            Typist t(mgr, kNextWordsCapabilities);
            commit_nihao(t);
            CHECK(model.wait_arrived(1));
            if (shown) {
                CHECK(notes.wait_fired(1));
                CHECK(t.refresh().predicting);
            }
            CHECK(dispatch_set_context(mgr, t.id(), report.text, report.flags) == cxxime::IPCStatus::OK);
            model.open();
            if (!shown) CHECK(notes.wait_asked(1));  // asked before the words are taken or dropped
            mgr.stop_background_continuation();
            notes.closed = true;
            CHECK(notes.fired_count() == (shown || report.kept ? 1u : 0u));
            const KeyDispatchOutput page = t.refresh();
            if (page.predicting != report.kept) std::printf("  flags %u, shown %d\n", report.flags, shown);
            CHECK(page.predicting == report.kept);
            CHECK((t.key('1').commit_text == "w1") == report.kept);
        }
    }
}

// stop() with the model on the words: it waits and tells nobody.
void test_next_words_stop_waits_for_the_model() {
    fake_laya::reset();
    fake_laya::set_next_words(true, {"w"});
    ModelGate model;
    fake_laya::set_next_words_hook([&](const std::string&, const std::string&) { model.pass(); });
    Notifications notes;
    World world(laya_world());
    SessionManager& mgr = world.mgr();
    mgr.start_background_continuation(notes.make());
    model.close();
    Typist t(mgr, kNextWordsCapabilities);
    commit_nihao(t);
    CHECK(model.wait_arrived(1));
    std::atomic<bool> stopped{false};
    std::thread stopper([&] {
        mgr.stop_background_continuation();
        stopped = true;
    });
    std::this_thread::sleep_for(50ms);
    CHECK(!stopped.load());
    model.open();
    stopper.join();
    notes.closed = true;
    CHECK(stopped.load() && notes.fired_count() == 0);
}

// The source a test sets replaces the model (set_next_words_source): the model is not asked.
void test_next_words_source_replaces_the_model() {
    fake_laya::reset();
    fake_laya::set_next_words(true, {"model"});
    Notifications notes;
    World world(laya_world());
    SessionManager& mgr = world.mgr();
    mgr.set_next_words_source([](const std::string&, const std::string&, std::size_t) {
        return std::vector<std::string>{"source"};
    });
    mgr.start_background_continuation(notes.make());
    Typist t(mgr, kNextWordsCapabilities);
    commit_nihao(t);
    CHECK(notes.wait_fired(1));
    const KeyDispatchOutput page = t.refresh();
    CHECK((texts(page) == std::vector<std::string>{"source"}));
    mgr.stop_background_continuation();
    notes.closed = true;
    CHECK(fake_laya::counters().next_words_started == 0);
}

// The page of next words is a new page: next_words_done raises the candidate revision, so the
// shell, which redraws only for a new revision, shows the words the refresh brings.
void test_next_words_raise_the_candidate_revision() {
    fake_laya::reset();
    fake_laya::set_next_words(true, {"w1", "w2"});
    Notifications notes;
    World world(laya_world());
    SessionManager& mgr = world.mgr();
    mgr.start_background_continuation(notes.make());
    Typist t(mgr, kNextWordsCapabilities);
    commit_nihao(t);
    const std::uint64_t at_commit = t.last().candidate_revision;
    CHECK(!t.last().predicting);  // the words are not there yet
    CHECK(notes.wait_fired(1));
    const KeyDispatchOutput page = t.refresh();
    CHECK(page.predicting && texts(page).size() == 2);
    if (page.candidate_revision <= at_commit) {
        std::printf("  revision at the commit %llu, with the next words %llu\n",
                    static_cast<unsigned long long>(at_commit),
                    static_cast<unsigned long long>(page.candidate_revision));
    }
    CHECK(page.candidate_revision > at_commit);
    // asking again is the same page: the same revision
    CHECK(t.refresh().candidate_revision == page.candidate_revision);
    mgr.stop_background_continuation();
    notes.closed = true;
}

// The text before the caret as an editor gives it ("\r\n" from Windows programs, a lone "\r"
// from old Mac ones) reaches the model with "\n" only, as the model learned line breaks.
void test_next_words_context_line_breaks() {
    fake_laya::reset();
    fake_laya::set_next_words(true, {"w"});
    Notifications notes;
    World world(laya_world());
    SessionManager& mgr = world.mgr();
    mgr.start_background_continuation(notes.make());
    Typist t(mgr, kNextWordsCapabilities);
    CHECK(mgr.set_context(t.id(), "a\r\nb\rc\r\r\nd\n\re\r", cxxime::kContextTextRead));
    commit_nihao(t);
    CHECK(notes.wait_fired(1));
    mgr.stop_background_continuation();
    notes.closed = true;
    const auto contexts = fake_laya::next_words_contexts();
    CHECK(contexts.size() == 1);
    const std::string expected = std::string("a\nb\nc\n\nd\n\ne\n") + "\xE4\xBD\xA0\xE5\xA5\xBD";  // + 你好
    if (contexts.size() == 1 && contexts[0] != expected) {
        std::printf("  the model was given:");
        for (const unsigned char c : contexts[0]) std::printf(" %02X", c);
        std::printf("\n");
    }
    CHECK(contexts.size() == 1 && contexts[0] == expected);
}

// Every switch of the input mode or scheme ends the next words, shown or still being computed:
// none stays behind for a later digit to type (the Windows server leaves them on its menu bar
// toggle and on a choice of input method).
void test_next_words_end_at_every_switch() {
    struct Switch {
        const char* name;
        std::function<void(World&, std::uint32_t)> run;
        bool told_here;  // the session itself is switched: the words are gone without a key
    };
    const auto settings = [](World& world, const std::function<void(cxxime::Config&)>& edit) {
        auto next = std::make_shared<cxxime::Config>(*world.config());
        edit(*next);
        CHECK(world.mgr().apply_config(next));
    };
    const std::vector<Switch> switches = {
        {"menu bar toggle",
         [](World& w, std::uint32_t id) { dispatch_toggle_chinese(w.mgr(), id); }, true},
        {"menu: English", [](World& w, std::uint32_t id) { dispatch_set_chinese_mode(w.mgr(), id, false); },
         true},
        {"session manager: English", [](World& w, std::uint32_t id) { w.mgr().set_chinese_mode(id, false); }, true},
        {"Caps Lock sync", [](World& w, std::uint32_t id) { dispatch_sync_caps_lock(w.mgr(), id, true); },
         true},
        {"input mode: Wubi",
         [](World& w, std::uint32_t id) {
             dispatch_switch_input_mode(w.mgr(), id, cxxime::InputMode::WUBI);
         },
         true},
        {"pinyin style: shuangpin",
         [](World& w, std::uint32_t id) { dispatch_set_input_style(w.mgr(), id, 4u); }, true},
        {"English word completion",
         [](World& w, std::uint32_t id) {
             const bool on = dispatch_get_status(w.mgr(), id).ime_status.english_words();
             dispatch_set_input_style(w.mgr(), id, 1u | (on ? 0u : 2u));
         },
         true},
        {"another shuangpin scheme",
         [&](World& w, std::uint32_t) {
             settings(w, [](cxxime::Config& c) { c.shuangpin_scheme = "ziranma_shuangpin"; });
         },
         true},
        {"settings: Wubi",
         [&](World& w, std::uint32_t) {
             settings(w, [](cxxime::Config& c) {
                 c.input_mode = static_cast<int>(cxxime::InputMode::WUBI);
             });
         },
         true},
        {"another program's toggle",
         [](World& w, std::uint32_t) {
             Typist other(w.mgr(), kNextWordsCapabilities);
             dispatch_toggle_chinese(w.mgr(), other.id());
             other.end();
         },
         false},
        {"punctuation toggle",
         [](World& w, std::uint32_t id) { dispatch_toggle_punct(w.mgr(), id); }, true},
        // Windows 1.8.2: a punctuation change from another program counts as a switch too (the
        // words were asked with the other punctuation's marks; NextWordsAsk::chinese_punctuation).
        {"another program's punctuation toggle",
         [](World& w, std::uint32_t) {
             Typist other(w.mgr(), kNextWordsCapabilities);
             dispatch_toggle_punct(w.mgr(), other.id());
             other.end();
         },
         false},
    };

    // The words are still being computed when `change` (none: null) is made, and arrive after it.
    const auto computing = [](const Switch* change) {
        fake_laya::reset();
        fake_laya::set_next_words(true, {"w1", "w2"});
        ModelGate model;
        fake_laya::set_next_words_hook([&](const std::string&, const std::string&) { model.pass(); });
        Notifications notes;
        World world(laya_world());
        world.mgr().start_background_continuation(notes.make());
        model.close();
        Typist t(world.mgr(), kNextWordsCapabilities);
        commit_nihao(t);
        CHECK(model.wait_arrived(1));
        const std::size_t asked = notes.asked_count();
        if (change) change->run(world, t.id());
        model.open();
        // The worker asks the notifier before it takes or drops the words: once it has asked, stop()
        // joins it after that decision (a stop before would discard the words whatever the switch did).
        CHECK(notes.wait_asked(asked + 1));
        world.mgr().stop_background_continuation();
        notes.closed = true;
        // Another program's switch reaches this session at its next key or refresh: it is still told.
        CHECK(notes.fired_count() == (change && change->told_here ? 0u : 1u));
        CHECK(t.refresh().predicting == !change);
        if (!change) CHECK(t.key('1').commit_text == "w1");
    };

    // Control: without a switch the digit types the word.
    computing(nullptr);
    {
        fake_laya::reset();
        fake_laya::set_next_words(true, {"w1", "w2"});
        Notifications notes;
        World world(laya_world());
        world.mgr().start_background_continuation(notes.make());
        Typist t(world.mgr(), kNextWordsCapabilities);
        commit_nihao(t);
        CHECK(notes.wait_fired(1));
        CHECK(t.refresh().predicting);
        CHECK(t.key('1').commit_text == "w1");
        world.mgr().stop_background_continuation();
        notes.closed = true;
    }
    for (const Switch& change : switches) {
        const int before = test_support::failures().load();
        {   // shown
            fake_laya::reset();
            fake_laya::set_next_words(true, {"w1", "w2"});
            Notifications notes;
            World world(laya_world());
            world.mgr().start_background_continuation(notes.make());
            Typist t(world.mgr(), kNextWordsCapabilities);
            commit_nihao(t);
            CHECK(notes.wait_fired(1));
            CHECK(t.refresh().predicting);
            change.run(world, t.id());
            if (change.told_here) CHECK(!t.refresh().predicting);
            const KeyDispatchOutput digit = t.key('1');
            CHECK(!digit.predicting && digit.commit_text.find("w1") == std::string::npos);
            world.mgr().stop_background_continuation();
            notes.closed = true;
        }
        computing(&change);
        if (test_support::failures().load() != before) std::printf("  switch: %s\n", change.name);
    }
}

// How many words are asked for: the page size, at least 1 and at most 10.
void test_next_words_count_follows_the_page_size() {
    for (const auto& [page_size, expected] : {std::pair<int, std::size_t>{0, 1}, {1, 1}, {5, 5}, {10, 10},
                                              {20, 10}}) {
        fake_laya::reset();
        Notifications notes;
        WorldOptions options = laya_world();
        const int size = page_size;
        const auto tweak = options.tweak;
        options.tweak = [&](cxxime::Config& config) {
            tweak(config);
            config.laya.next_words = true;
            config.page_size = size;
        };
        World world(options);
        SessionManager& mgr = world.mgr();
        std::mutex mutex;
        std::vector<std::size_t> counts;
        mgr.set_next_words_source([&](const std::string&, const std::string&, std::size_t count) {
            std::lock_guard<std::mutex> lock(mutex);
            counts.push_back(count);
            return std::vector<std::string>{"w"};
        });
        mgr.start_background_continuation(notes.make());
        Typist t(mgr, kNextWordsCapabilities);
        to_jyutping(t, mgr);  // a page of 0, which no settings file gives, is empty with the candidate search
        t.text("neihou");
        t.key(VK_SPACE);
        CHECK(notes.wait_fired(1));
        mgr.stop_background_continuation();
        notes.closed = true;
        std::lock_guard<std::mutex> lock(mutex);
        if (counts.size() != 1 || counts[0] != expected) {
            std::printf("  page size %d: asked for %zu words (expected %zu)\n", page_size,
                        counts.empty() ? std::size_t(0) : counts[0], expected);
        }
        CHECK(counts.size() == 1 && counts[0] == expected);
    }
}

// The model finished and the client was told, but the composition is gone before the client
// asks (Escape): that refresh finds nothing and forgets the result. When the same composition is
// typed again, a refresh does not compose the page again from the forgotten result.
//
// Typing the composition again can start new model work for the same key. If that work finished
// first, its fresh result would rightly be applied by the refresh, so the test holds any such work
// in the model (the gate) until the refresh has been answered: only the forgotten result could
// then be applied, and the check no longer depends on timing.
void test_a_refresh_without_a_composition_forgets_the_result() {
    fake_laya::reset();
    ModelGate model;
    fake_laya::set_compute_hook([&](const cxxime::ContinuationWork&) { model.pass(); });
    Notifications notes;
    World world(laya_world());
    SessionManager& mgr = world.mgr();
    mgr.start_background_continuation(notes.make());
    Typist t(mgr, kRefreshCapabilities);
    to_jyutping(t, mgr);
    t.text(kLongPinyin);
    CHECK(notes.wait_fired(1));  // the result is ready for this composition
    t.key(VK_ESCAPE);
    CHECK(!t.last().composing);
    const KeyDispatchOutput idle = t.refresh();
    CHECK(!idle.composing);
    CHECK(idle.status == cxxime::IPCStatus::ERR_ENGINE_PROCESS_FAILED);
    model.close();
    t.text(kLongPinyin);  // the same composition, the same key
    CHECK(t.last().composing);
    // Whether the retype starts new model work depends on what the model already has cached:
    // either way, any such work waits in the closed gate and cannot be told before the refresh.
    const std::size_t fired = notes.fired_count();
    const int lattice = fake_laya::counters().applies_lattice;
    const KeyDispatchOutput page = t.refresh();
    CHECK(page.status == cxxime::IPCStatus::OK && page.composing);
    if (fake_laya::counters().applies_lattice != lattice) {
        std::printf("  the refresh composed the page again from a result that was forgotten\n");
    }
    CHECK(fake_laya::counters().applies_lattice == lattice);
    CHECK(notes.fired_count() == fired);  // no new result could have been told meanwhile
    model.open();
    mgr.stop_background_continuation();
    notes.closed = true;
}

// Commits on several sessions, sessions ending and the workers stopping, together.
void test_next_words_stress() {
    fake_laya::reset();
    fake_laya::set_next_words(true, {"a", "b", "c"});
    fake_laya::set_next_words_hook([](const std::string&, const std::string&) {
        std::this_thread::sleep_for(std::chrono::microseconds(200));
    });
    World world(laya_world());
    SessionManager& mgr = world.mgr();
    std::mt19937 random(4242);
#if defined(__has_feature)
#if __has_feature(address_sanitizer) || __has_feature(thread_sanitizer)
    const int cycles = 10;
#else
    const int cycles = 30;
#endif
#else
    const int cycles = 30;
#endif
    for (int cycle = 0; cycle < cycles; ++cycle) {
        Notifications notes;
        mgr.start_background_continuation(notes.make());
        std::atomic<bool> go{false};
        std::atomic<bool> finish{false};
        std::vector<std::thread> typists;
        for (int i = 0; i < 2; ++i) {
            typists.emplace_back([&] {
                while (!go.load()) std::this_thread::yield();
                while (!finish.load()) {
                    Typist t(mgr, kNextWordsCapabilities);
                    commit_nihao(t);
                    commit_nihao(t);
                    t.end();
                }
            });
        }
        go = true;
        std::this_thread::sleep_for(std::chrono::microseconds(1000 + random() % 8000));
        mgr.stop_background_continuation();
        notes.closed = true;
        finish = true;
        for (auto& typist : typists) typist.join();
    }
}

// ---------------------------------------------------------------------------------------------
// Issue #115: the input log has the context the model read, not another cut of the text before the caret

// The records of the input log in `directory`, in order.
std::vector<nlohmann::json> logged_inputs(const std::string& directory) {
    std::vector<nlohmann::json> records;
    DIR* dir = ::opendir(directory.c_str());
    if (!dir) return records;
    std::vector<std::string> names;
    while (const dirent* entry = ::readdir(dir)) {
        const std::string name = entry->d_name;
        if (name.rfind("input-", 0) == 0) names.push_back(name);
    }
    ::closedir(dir);
    std::sort(names.begin(), names.end());  // by day
    for (const std::string& name : names) {
        std::istringstream lines(read_file(directory + "/" + name));
        for (std::string line; std::getline(lines, line);) {
            nlohmann::json record = nlohmann::json::parse(line, nullptr, false);
            if (record.is_object() && record.value("event", "") == "input") records.push_back(std::move(record));
        }
    }
    return records;
}

void test_the_log_has_the_context_the_model_read() {
    const std::string before = "一二三四五六七八";  // longer than what the model reads
    const std::string read = cxxime::last_characters(before, fake_laya::kReadCharacters);
    CHECK(read != before);
    for (const bool laya : {true, false}) {
        fake_laya::reset();
        const std::string logs = root() + (laya ? "/log-model" : "/log-none");
        CHECK(::mkdir(logs.c_str(), 0700) == 0);
        cxxime::ExperienceLog& log = cxxime::ExperienceLog::instance();
        log.begin_new_run();
        log.set_directory_for_testing(std::wstring(logs.begin(), logs.end()));
        WorldOptions options = laya_world();
        const auto tweak = options.tweak;
        options.laya = laya;
        options.tweak = [&](cxxime::Config& config) {
            tweak(config);
            config.laya.next_words = false;
            config.experience_program = config.collect_input = true;
        };
        World world(options);
        SessionManager& mgr = world.mgr();
        Typist t(mgr);
        const auto place = [&] {
            CHECK(dispatch_set_context(mgr, t.id(), before, cxxime::kContextTextRead) == cxxime::IPCStatus::OK);
        };
        const auto last_context = [&](std::size_t count) {
            const std::vector<nlohmann::json> records = logged_inputs(logs);
            CHECK(records.size() == count);
            return records.empty() ? std::string() : records.back().value("laya_context", "");
        };

        place();
        t.text("nihao");
        t.key(VK_SPACE);
        CHECK(!t.last().composing);
        CHECK(last_context(1) == (laya ? read : before));  // without the model: the text before the caret

        // A word picked in the input: the model reads it behind that text.
        // (Not jintian: it offers the date, and an input that offered a phrase is not logged since 1.9.6.)
        place();
        t.text("zhongguorenmin");
        int part = -1;
        for (int page = 0; page < 20 && part < 0; ++page) {
            const std::vector<std::string> shown = texts(t.last());
            for (std::size_t i = 0; i < shown.size() && part < 0; ++i) {
                if (cxxime::count_characters(shown[i]) == 2) part = static_cast<int>(i);
            }
            if (part < 0) t.key(VK_NEXT);
        }
        CHECK(part >= 0);
        if (part < 0) return;
        const std::string picked = texts(t.last()).at(static_cast<std::size_t>(part));
        t.key(static_cast<std::uint32_t>('1' + part));
        CHECK(t.last().composing);
        t.key(VK_SPACE);
        CHECK(!t.last().composing);
        CHECK(last_context(2) ==
              (laya ? cxxime::last_characters(before + picked, fake_laya::kReadCharacters) : before));

        // English words.
        CHECK(dispatch_set_chinese_mode(mgr, t.id(), false).status == cxxime::IPCStatus::OK);
        if (!dispatch_get_status(mgr, t.id()).ime_status.english_words()) {
            t.key(VK_OEM_1, cxxime::kKeyModifierControl);
        }
        CHECK(dispatch_get_status(mgr, t.id()).ime_status.english_words());
        place();
        t.text("hel");
        CHECK(t.last().composing);
        t.key(VK_SPACE);
        CHECK(!t.last().composing);
        CHECK(last_context(3) == (laya ? read : before));
        t.end();
        world.shut_down();
        log.begin_new_run();
    }
}

// Zhuyin: the pieces around a picked word are translated after the page; what was read for the page stays. The open
// window's words have their own. (Windows: zhuyin_pieces_do_not_change_what_was_read.)
void test_zhuyin_pieces_do_not_change_what_was_read() {
    fake_laya::reset();
    const std::string path = root() + "/read-zhuyin.bin";
    CHECK(cxxime::Dict::create_test_dict(path, {{"jin", "今", 8000}, {"jin", "金", 7000}, {"tian", "天", 8000},
                                                {"tian", "田", 5000}, {"ni", "你", 8000}, {"ni", "妳", 7000},
                                                {"hao", "好", 8000}, {"hao", "郝", 5000}}));
    const auto dict = std::make_shared<cxxime::Dict>(cxxime::UserDictKind::PINYIN);
    CHECK(dict->open_dict(path));
    cxxime::Config config;
    CHECK(config.load(cxxime::data_path("default.json")));
    config.laya.rank = config.laya.compose = true;
    cxxime::Engine engine;
    CHECK(engine.initialize(cxxime::EngineRuntimeState::create(
        cxxime::method_config(config, cxxime::Language::kHant, "zhuyin"), dict, nullptr,
        cxxime::PinyinResourceSet::create("full_pinyin", cxxime::PinyinSchemeKind::kFullPinyin,
                                          cxxime::data_path("pinyin.spellings.bin")),
        nullptr)));
    CHECK(engine.zhuyin_input());
    engine.set_query_deadline_ms(0);
    engine.set_text_before_caret("下午");
    CHECK(engine.context_read().empty());
    const auto press = [&](std::uint32_t key) {
        cxxime::KeyEvent event;
        event.keycode = key;
        engine.process_key(event);
    };
    for (const char key : std::string("RUP WU0 SU3CL3")) press(static_cast<std::uint32_t>(key));  // 今天你好
    CHECK(engine.context_read() == "下午");
    press(VK_HOME);
    press(VK_RIGHT);
    press(VK_DOWN);
    CHECK(engine.context().zhuyin.window_open);
    CHECK(!engine.context_read().empty());
    const int applies = fake_laya::counters().applies;
    press('2');
    CHECK(!engine.context().zhuyin.window_open && !engine.context().zhuyin.locks.empty());
    CHECK(fake_laya::counters().applies > applies + 1);  // the page and the pieces around the picked word
    CHECK(engine.context_read() == "下午");
    engine.finalize();
    dict->close();
    ::unlink(path.c_str());
}

}  // namespace

int main() {
    test_support::start_watchdog(900, "continuation_test");
    if (init_world_tests("zhiyi-continuation-test") != 0) return 77;
    const std::vector<std::pair<const char*, std::function<void()>>> tests = {
        {"the fake model is linked", test_the_fake_model_is_linked},
        {"long pinyin refresh path", test_long_pinyin_refresh_path},
        {"newer composition replaces the job", test_a_newer_composition_replaces_the_job_and_the_old_result_is_not_told},
        {"session ends before the model", test_the_session_ends_before_the_model_finishes},
        {"client that cannot refresh", test_a_client_that_cannot_refresh_gets_no_background_work},
        {"model that is not ready", test_a_model_that_is_not_ready_changes_nothing},
        {"client that cannot be told", test_a_client_that_cannot_be_told_keeps_its_page},
        {"laya off in the settings", test_no_model_work_when_laya_is_off},
        {"stop waits, start again", test_stop_waits_for_the_model_and_start_again_works},
        {"destroying the session manager", test_destroying_the_session_manager_stops_the_workers},
        {"start/stop while sessions type", test_start_stop_while_sessions_type},
        {"next words from the model", test_next_words_from_the_model},
        {"next words: Tab and the ends (#141, #144)", test_next_words_tab_and_the_ends},
        {"next words: no decoder", test_next_words_without_a_decoder_are_not_asked_for},
        {"next words: no capability", test_next_words_for_a_client_without_the_capability_are_not_asked_for},
        {"next words: off in settings", test_next_words_switched_off_in_the_settings_are_not_asked_for},
        {"next words: without rank and compose (#95)", test_next_words_without_rank_and_compose_are_still_shown},
        {"next words: switched off", test_next_words_switched_off_are_not_asked_for},
        {"rank and compose switched off (#95)", test_rank_and_compose_switched_off_ask_nothing},
        {"next words: empty answer", test_next_words_empty_answer_tells_nobody},
        {"next words: session ends", test_next_words_session_ends_before_the_model_finishes},
        {"next words: earlier place dropped", test_next_words_for_an_earlier_place_are_dropped},
        {"next words: stay in their box", test_next_words_stay_in_their_box},
        {"next words: stop waits", test_next_words_stop_waits_for_the_model},
        {"next words: source replaces model", test_next_words_source_replaces_the_model},
        {"next words: revision rises", test_next_words_raise_the_candidate_revision},
        {"next words: context line breaks", test_next_words_context_line_breaks},
        {"next words: count from page size", test_next_words_count_follows_the_page_size},
        {"next words: every switch ends them", test_next_words_end_at_every_switch},
        {"refresh without composition forgets", test_a_refresh_without_a_composition_forgets_the_result},
        {"next words: stress", test_next_words_stress},
        {"the log has what the model read (#115)", test_the_log_has_the_context_the_model_read},
        {"zhuyin pieces and what was read (#115)", test_zhuyin_pieces_do_not_change_what_was_read},
    };
    const char* only = std::getenv("ZHIYI_TEST_ONLY");
    for (const auto& [name, run] : tests) {
        if (only && *only && std::string(name).find(only) == std::string::npos) continue;
        const int before = test_support::failures().load();
        const auto start = Clock::now();
        run();
        std::printf("%-40s %s (%lld ms)\n", name,
                    test_support::failures().load() == before ? "ok" : "FAILED",
                    static_cast<long long>(std::chrono::duration_cast<std::chrono::milliseconds>(
                                               Clock::now() - start).count()));
    }
    if (test_support::failures().load() != 0) {
        std::printf("%d check(s) failed; files kept in %s\n", test_support::failures().load(),
                    root().c_str());
        return 1;
    }
    test_support::remove_tree(root());
    std::printf("all continuation checks passed\n");
    return 0;
}
