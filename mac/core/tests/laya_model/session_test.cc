// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Typing with the real model: SessionManager over the real dictionaries (mac/core's bundle,
// ZHIYI_TEST_DATA_DIR) and laya.feather.onnx (ZHIYI_LAYA_MODEL_DIR), the n-gram when given
// (ZHIYI_NGRAM_PATH), as the input method runs them (background continuation started, a client
// that can refresh its page).
//
// Built twice (CMakeLists.txt):
//   laya_model_session_test             the runtime found: the keystroke's word choice and the
//                                       paused composition's sentence are the model's (fixed
//                                       cases, four of them where the dictionary alone says
//                                       otherwise), commits and next words; and the model folder
//                                       missing: every page is the dictionary's
//   laya_model_session_no_runtime_test  no rpath, so no libonnxruntime.dylib, with the real model
//                                       folder: every page is the dictionary's, typing goes on
// Skipped (77) without the model or the dictionaries.

#include <algorithm>
#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <fstream>
#include <functional>
#include <map>
#include <mutex>
#include <set>
#include <string>
#include <utility>
#include <vector>

#include <json.hpp>

#include <cxxime/laya_rerank.h>

#include "laya_model_util.h"
#undef CHECK  // world_support.h brings test_support.h's CHECK, which counts its own failures
#include "world_support.h"

#ifndef LAYA_SESSION_RUNTIME
#error "LAYA_SESSION_RUNTIME is set by CMakeLists.txt"
#endif

using namespace world_support;
using namespace zhiyi::mac;

namespace {

constexpr std::uint64_t kRefreshCapabilities = kMacCapabilities | cxxime::kClientCapabilityCandidateRefresh;
constexpr std::uint64_t kNextWordsCapabilities = kRefreshCapabilities | cxxime::kClientCapabilityNextWords;

// The refresh notifier as the shell has it: counts what it was told, in all and per session.
struct Notes {
    std::mutex mutex;
    std::condition_variable signal;
    size_t fired = 0;
    std::map<std::uint32_t, size_t> by_session;
    SessionManager::RefreshNotifier make() {
        return [this](std::uint32_t id) -> std::function<void()> {
            return [this, id] {
                std::lock_guard<std::mutex> lock(mutex);
                ++fired;
                ++by_session[id];
                signal.notify_all();
            };
        };
    }
    size_t count() {
        std::lock_guard<std::mutex> lock(mutex);
        return fired;
    }
    bool wait(size_t count, int milliseconds = laya_model_test::kBackgroundMs) {
        std::unique_lock<std::mutex> lock(mutex);
        return signal.wait_for(lock, std::chrono::milliseconds(milliseconds), [&] { return fired >= count; });
    }
    // Until session `id` has been told at least once.
    bool wait_session(std::uint32_t id, int milliseconds = laya_model_test::kBackgroundMs) {
        std::unique_lock<std::mutex> lock(mutex);
        return signal.wait_for(lock, std::chrono::milliseconds(milliseconds), [&] {
            const auto it = by_session.find(id);
            return it != by_session.end() && it->second > 0;
        });
    }
};

// Waits until the background has finished every job submitted before the call, so a page fetched after it
// is the one the model's passes leave. There is one worker thread, and it takes the job that is due
// first (continuation_delay_ms 0: the one submitted first), so once another session's job is done,
// every earlier job, and its telling, is done too.
//
// Waiting for a telling of the session typed in is not enough: a key queues background work only for the
// syllable paths whose sentences are not in the shared cache yet, and the paths of the whole input may
// all be there already. The dictionary's completions carry their whole spelling (保护环境 for "baohuh"),
// so an earlier key's pass may have written the sentences of the last key's composition. The last key's
// page then has them at once, and nothing is told. Whether an earlier key's pass gets that far before the
// next key depends on timing.
//
// So the barrier types in a session of its own, and changes its context just before its last key: no
// earlier pass read that context, so the last key's paths are not cached and its pass always runs and
// tells. Any telling of this session will do (an earlier one is done after the earlier jobs too).
// `keys` are a long input of the style in use (`style`, when given, is set on the barrier's session: the same
// as the session typed in, so nothing changes for it). False when nothing is told within kBackgroundMs.
bool background_barrier(SessionManager& mgr, Notes& notes, const std::string& keys = "jintiantianqihenhao",
                        int style = -1) {
    static int round = 0;
    Typist t(mgr, kRefreshCapabilities);
    if (style >= 0) {
        CHECK(dispatch_set_input_style(mgr, t.id(), static_cast<std::uint32_t>(style)).status == cxxime::IPCStatus::OK);
    }
    mgr.set_context(t.id(), "\xE5\x90\xAC\xE8\xAF\xB4", cxxime::kContextTextRead);  // 听说
    t.text(keys.substr(0, keys.size() - 1));
    // A context no composition has had: 第 N 次 (the N of this barrier in the process).
    mgr.set_context(t.id(), "\xE7\xAC\xAC" + std::to_string(++round) + "\xE6\xAC\xA1", cxxime::kContextTextRead);
    t.text(keys.substr(keys.size() - 1));
    const bool told = notes.wait_session(t.id());
    t.key(VK_ESCAPE);
    t.end();
    return told;
}

std::vector<std::string> texts(const KeyDispatchOutput& page) {
    std::vector<std::string> out;
    for (const auto& item : page.presentation.candidates.items) out.push_back(item.text);
    return out;
}

bool first_recommended(const KeyDispatchOutput& page) {
    const auto& items = page.presentation.candidates.items;
    return !items.empty() && items.front().recommended;
}

// The shell's side of the background model: after each telling, a refresh, until `done` says the
// page is the one expected. With continuation_delay_ms 0 the keys before the last one start
// background passes of their own, and a slow build (ThreadSanitizer) tells the client about one of
// those first: the page of the whole input comes with a later telling. False when no telling
// brings it within kBackgroundMs.
bool refresh_until(Notes& notes, size_t before, Typist& t, KeyDispatchOutput& page,
                   const std::function<bool(const KeyDispatchOutput&)>& done) {
    const auto deadline =
        std::chrono::steady_clock::now() + std::chrono::milliseconds(laya_model_test::kBackgroundMs);
    size_t seen = before;
    while (std::chrono::steady_clock::now() < deadline) {
        const auto left = std::chrono::duration_cast<std::chrono::milliseconds>(deadline - std::chrono::steady_clock::now());
        if (!notes.wait(seen + 1, static_cast<int>(left.count()) + 1)) break;
        seen = notes.count();
        page = t.refresh();
        if (done(page)) return true;
    }
    return false;
}

std::string join(const std::vector<std::string>& v, size_t n = 5) {
    std::string out;
    for (size_t i = 0; i < v.size() && i < n; ++i) out += (i ? " " : "") + v[i];
    return out;
}

struct WordCase {
    const char* context;
    const char* keys;
    const char* model_first;  // the first candidate with the model
    bool dictionary_differs;  // the dictionary alone puts another word first
};

// The keystroke's word choice (LayaRerank::apply, synchronous).
const std::vector<WordCase>& word_cases() {
    static const std::vector<WordCase> list = {
        {"数学", "gongshi", "公式", true},        // the dictionary: 公示
        {"我想吃", "shuijiao", "水饺", true},     // 睡觉
        {"股市的", "zhangfu", "涨幅", true},      // 丈夫
        {"医院给病人", "shuxue", "输血", true},   // 数学
        {"她的", "zhangfu", "丈夫", false},
        {"下雨了带", "yusan", "雨伞", false},
        {"这本书的", "zuozhe", "作者", false},
    };
    return list;
}

struct SentenceCase {
    const char* context;
    const char* keys;
    const char* model_first;  // the first candidate once the background model is in
    bool recommended = true;  // kept cases: whether it is marked as the model's
};

// Long pinyin the dictionary alone gets wrong: after the pause, the sentence the model's decoder wrote
// goes first (LayaRerank::promote_model_sentence).
const std::vector<SentenceCase>& sentence_cases() {
    static const std::vector<SentenceCase> list = {
        // zhen-feather-1222 (Windows 1.9.3) leaves zhegexiaohaizizhengzaixuehua at the dictionary's 雪花, where
        // 1212 had 学画; the engine is the same for both.
        {"", "qingbachuanghuguanshang", "请把窗户关上"},                                // the dictionary: 观赏
        {"", "qingbazhezhanghuaguazaiqiangshangguahua", "请把这张画挂在墙上挂画"},      // 这张话
        {"", "chuntiandaolegongyuanlidehuadoukaihua", "春天到了公园里的花都开花"},      // 话都开花
        {"", "laobanrangwojintianxiabanqianjiaobaogao", "老板让我今天下班前交报告"},    // 欠缴
    };
    return list;
}

// Long pinyin the dictionary already gets right: the model's passes leave that sentence first.
const std::vector<SentenceCase>& kept_cases() {
    static const std::vector<SentenceCase> list = {
        {"我觉得", "jintiantianqihenhao", "今天天气很好"},
        {"下周一", "womenmingtianqubeijing", "我们明天去北京"},
        {"他说", "shijianjiushijinqian", "时间就是金钱"},
        // 保护环境 is the one candidate that covers the whole input: nothing to choose between
        // (laya.min_candidates, at least 2) and no other sentence to promote, so no mark.
        {"我们要", "baohuhuanjing", "保护环境", false},
    };
    return list;
}

WorldOptions model_world(const std::string& model_dir, const std::string& ngram) {
    WorldOptions options;
    options.laya = true;
    options.tweak = [model_dir, ngram](cxxime::Config& config) {
        config.laya.model_dir = model_dir;
        config.laya.ngram = ngram;
        config.laya.continuation_delay_ms = 0;
        config.laya.next_words = true;
    };
    return options;
}

// The first page of `keys` after `context`, then Escape.
std::vector<std::string> page_of(SessionManager& mgr, const char* context, const char* keys) {
    Typist t(mgr, kRefreshCapabilities);
    mgr.set_context(t.id(), context, cxxime::kContextTextRead);
    t.text(keys);
    const std::vector<std::string> out = texts(t.last());
    t.key(VK_ESCAPE);
    t.end();
    return out;
}

// The dictionary's pages (the model off), the reference of the other parts.
std::vector<std::vector<std::string>> dictionary_pages() {
    World off;
    std::vector<std::vector<std::string>> pages;
    for (const auto& c : word_cases()) pages.push_back(page_of(off.mgr(), c.context, c.keys));
    for (const auto& c : sentence_cases()) pages.push_back(page_of(off.mgr(), c.context, c.keys));
    for (const auto& c : kept_cases()) pages.push_back(page_of(off.mgr(), c.context, c.keys));
    return pages;
}

// The leading candidates of a page: the ones the model reorders (it compares the first
// 2 * page_size and moves its pick to the front).
std::vector<std::string> head(const std::vector<std::string>& page) {
    return std::vector<std::string>(page.begin(), page.begin() + static_cast<std::ptrdiff_t>(std::min<size_t>(5, page.size())));
}

// With the model unavailable (no runtime, or no model folder): the leading candidates as without
// it, none recommended, and typing and committing go on. (Further down the page laya.rank / laya.compose
// change what the composer lists, model or not: the reference has them off, so only the head is
// compared.)
void check_without_model(const WorldOptions& options, const std::vector<std::vector<std::string>>& reference) {
    World world(options);
    Notes notes;
    world.mgr().start_background_continuation(notes.make());
    size_t i = 0;
    auto check_case = [&](const char* context, const char* keys) {
        Typist t(world.mgr(), kRefreshCapabilities);
        world.mgr().set_context(t.id(), context, cxxime::kContextTextRead);
        t.text(keys);
        const std::vector<std::string> page = texts(t.last());
        CHECK(head(page) == head(reference[i]));
        if (head(page) != head(reference[i]))
            std::printf("  differs: %s | %s\n", join(page).c_str(), join(reference[i]).c_str());
        for (const auto& item : t.last().presentation.candidates.items) CHECK(!item.recommended);
        t.key(VK_SPACE);
        CHECK(!reference[i].empty() && t.committed() == reference[i].front());
        t.end();
        ++i;
    };
    for (const auto& c : word_cases()) check_case(c.context, c.keys);
    for (const auto& c : sentence_cases()) check_case(c.context, c.keys);
    for (const auto& c : kept_cases()) check_case(c.context, c.keys);
    const cxxime::LayaRerankStats stats = cxxime::LayaRerank::instance().stats();
    CHECK(!stats.model_ready);
    CHECK(stats.model_failed);
    CHECK(!cxxime::LayaRerank::instance().has_next_words());
    Typist t(world.mgr(), kNextWordsCapabilities);
    t.text("nihao");
    t.key(VK_SPACE);
    CHECK(t.committed() == "你好");
    CHECK(!t.refresh().predicting);
    world.mgr().stop_background_continuation();
    CHECK(notes.count() == 0);  // no model: nothing in the background to tell the client about
}

void test_with_model(const std::string& dir, const std::string& ngram,
                     const std::vector<std::vector<std::string>>& reference) {
    World world(model_world(dir, ngram));
    SessionManager& mgr = world.mgr();
    Notes notes;
    mgr.start_background_continuation(notes.make());
    // stats() still say failed (the missing folder's part): the wait ends on the engine's log
    // instead, at once if this load fails (wait_for_model).
    const size_t mark = laya_model_test::LogWatch::instance().mark();
    { Typist warm(mgr, kRefreshCapabilities); }  // a session's engine starts loading the model
    const bool loaded = laya_model_test::wait_for_model([] { return cxxime::LayaRerank::instance().stats().model_ready; }, mark);
    CHECK(loaded);
    if (!loaded) {  // the rest waits for the model's answers (kBackgroundMs each): nothing to wait for
        mgr.stop_background_continuation();
        return;
    }
    CHECK(cxxime::LayaRerank::instance().stats().ngram_ready == !ngram.empty());

    // The keystroke: the model's pick first and recommended, on the page of the key itself.
    for (size_t i = 0; i < word_cases().size(); ++i) {
        const WordCase& c = word_cases()[i];
        Typist t(mgr, kRefreshCapabilities);
        mgr.set_context(t.id(), c.context, cxxime::kContextTextRead);
        t.text(c.keys);
        const std::vector<std::string> page = texts(t.last());
        std::printf("  key   %s|%s: %s (dictionary: %s)\n", c.context, c.keys, join(page).c_str(),
                    join(reference[i]).c_str());
        CHECK(!page.empty() && page.front() == c.model_first);
        CHECK(first_recommended(t.last()));
        CHECK(!reference[i].empty() && (reference[i].front() != c.model_first) == c.dictionary_differs);
        t.key(VK_SPACE);
        CHECK(t.committed() == c.model_first);  // what is shown first is what space commits
        t.end();
    }

    // The pause: the background model's sentence, told to the client, fetched with a refresh.
    for (size_t i = 0; i < sentence_cases().size(); ++i) {
        const SentenceCase& c = sentence_cases()[i];
        Typist t(mgr, kRefreshCapabilities);
        mgr.set_context(t.id(), c.context, cxxime::kContextTextRead);
        const size_t before = notes.count();
        t.text(c.keys);
        KeyDispatchOutput page;
        const std::string want = c.model_first;
        CHECK(refresh_until(notes, before, t, page, [&want](const KeyDispatchOutput& p) {
            return first_recommended(p) && p.presentation.candidates.items.front().text == want;
        }));
        const std::vector<std::string> after = texts(page);
        std::printf("  pause %s|%s: %s (dictionary: %s)\n", c.context, c.keys, join(after).c_str(),
                    join(reference[word_cases().size() + i]).c_str());
        CHECK(!after.empty() && after.front() == c.model_first);
        CHECK(first_recommended(page));
        // The page is the model's: the dictionary's composer puts another sentence first.
        CHECK(after != reference[word_cases().size() + i]);
        CHECK(!reference[word_cases().size() + i].empty() && reference[word_cases().size() + i].front() != c.model_first);
        t.key(VK_SPACE);
        CHECK(t.committed() == c.model_first);
        t.end();
    }

    for (const SentenceCase& c : kept_cases()) {
        Typist t(mgr, kRefreshCapabilities);
        mgr.set_context(t.id(), c.context, cxxime::kContextTextRead);
        t.text(c.keys);
        // Every pass of these keys is done (and told): the page is the one the model's passes leave. The last key
        // may have had none of its own to run (background_barrier).
        CHECK(background_barrier(mgr, notes));
        const KeyDispatchOutput page = t.refresh();
        const std::vector<std::string> after = texts(page);
        std::printf("  kept  %s|%s: %s\n", c.context, c.keys, join(after).c_str());
        CHECK(!after.empty() && after.front() == c.model_first);
        CHECK(first_recommended(page) == c.recommended);
        t.key(VK_SPACE);
        CHECK(t.committed() == c.model_first);
        t.end();
    }

    // Windows 1.9.3 (laya.unfinished_penalty): a word whose pinyin is typed whole goes before one that needs
    // more letters (guoji: 国际, not 国家).
    {
        Typist t(mgr, kRefreshCapabilities);
        mgr.set_context(t.id(), "", cxxime::kContextTextRead);
        t.text("guoji");
        CHECK(background_barrier(mgr, notes));
        const std::vector<std::string> page = texts(t.refresh());
        std::printf("  guoji: %s\n", join(page).c_str());
        CHECK(!page.empty() && page.front() == "国际");
        CHECK(std::find(page.begin(), page.end(), "国家") == page.end());  // after the words typed whole
        t.key(VK_SPACE);
        CHECK(t.committed() == "国际");
        t.end();
    }

    // Next words after a commit: the model's decoder (with the n-gram), fetched with a refresh.
    {
        Typist t(mgr, kNextWordsCapabilities);
        mgr.set_context(t.id(), "", cxxime::kContextTextRead);
        const size_t before = notes.count();
        t.text("jintiantianqi");
        t.key(VK_SPACE);
        CHECK(t.committed() == "今天天气");
        KeyDispatchOutput page;
        CHECK(refresh_until(notes, before, t, page, [](const KeyDispatchOutput& p) { return p.predicting; }));
        std::printf("  next words after 今天天气: %s\n", join(texts(page)).c_str());
        CHECK(page.predicting && !page.composing);
        const std::vector<std::string> words = texts(page);
        CHECK(!words.empty());
        CHECK(std::find(words.begin(), words.end(), "不错") != words.end());
        t.end();
    }
    mgr.stop_background_continuation();
}

// Shuangpin (Xiaohe): two keys make a syllable, so the last one is not also read as the start of a longer one: the
// decoder's sentence for "...jiao hua" must not end in 换 (huan, which is typed "hr").
void test_shuangpin_ending(const std::string& dir, const std::string& ngram) {
    World world(model_world(dir, ngram));
    Notes notes;
    world.mgr().start_background_continuation(notes.make());
    const size_t mark = laya_model_test::LogWatch::instance().mark();
    { Typist warm(world.mgr(), kRefreshCapabilities); }
    const bool loaded = laya_model_test::wait_for_model([] { return cxxime::LayaRerank::instance().stats().model_ready; }, mark);
    CHECK(loaded);
    for (const char* keys : {"ndndvgzdyhtduhjnhx", "yeyevgzdyrzilijnhx"}) {
        if (!loaded) break;
        Typist t(world.mgr(), kRefreshCapabilities);
        CHECK(dispatch_set_input_style(world.mgr(), t.id(), 4).status == cxxime::IPCStatus::OK);  // shuangpin
        world.mgr().set_context(t.id(), "", cxxime::kContextTextRead);
        t.text(keys);
        CHECK(background_barrier(world.mgr(), notes, keys, 4));  // every pass of these keys is done
        const std::vector<std::string> after = texts(t.refresh());
        std::printf("  shuangpin %s: %s\n", keys, join(after).c_str());
        CHECK(!after.empty());
        const std::string wrong = "换";
        CHECK(!after.empty() && (after.front().size() < wrong.size() ||
                                 after.front().compare(after.front().size() - wrong.size(), wrong.size(), wrong) != 0));
        t.key(VK_ESCAPE);
        t.end();
    }
    world.mgr().stop_background_continuation();
}

// zhen-feather-1212 (Windows 1.8.2): the next-word decoder offers punctuation marks too, at most
// laya.next_marks_per_page on a page (laya/next_words.h, place_marks), full-width with Chinese
// punctuation. After a question the question mark is among them; with 0 there is no mark.
// The marks are the model's own (next_rows.json: text_zh of the marks_zh rows, text_en of the
// marks_en rows), so a mark the model may offer is never missed when the page is counted.
std::set<std::string> model_marks(const std::string& dir) {
    std::set<std::string> marks;
    std::ifstream in(dir + "/next_rows.json", std::ios::binary);
    const nlohmann::json rows = nlohmann::json::parse(in, nullptr, false);
    if (!rows.is_object()) return marks;
    for (const auto& [rows_key, text_key] : {std::pair<const char*, const char*>{"marks_zh", "text_zh"},
                                             std::pair<const char*, const char*>{"marks_en", "text_en"}}) {
        if (!rows.contains(rows_key) || !rows.contains(text_key)) continue;
        const nlohmann::json& text = rows.at(text_key);
        for (const nlohmann::json& row : rows.at(rows_key)) {
            if (!row.is_number_integer()) continue;
            const auto at = row.get<long long>();
            if (at >= 0 && static_cast<size_t>(at) < text.size() && text.at(at).is_string()) {
                const std::string mark = text.at(at).get<std::string>();
                if (!mark.empty()) marks.insert(mark);
            }
        }
    }
    return marks;
}

void test_next_word_marks(const std::string& dir, const std::string& ngram) {
    const std::string question_mark = "\xEF\xBC\x9F";  // ？
    const std::set<std::string> known_marks = model_marks(dir);
    CHECK(known_marks.size() > 15);  // 1212 has 41 Chinese and 50 English marks
    CHECK(known_marks.count(question_mark) == 1);
    for (const int per_page : {1, 0}) {
        WorldOptions options = model_world(dir, ngram);
        const auto tweak = options.tweak;
        options.tweak = [tweak, per_page](cxxime::Config& config) {
            tweak(config);
            config.laya.next_marks_per_page = per_page;
        };
        World world(options);
        SessionManager& mgr = world.mgr();
        Notes notes;
        mgr.start_background_continuation(notes.make());
        const size_t mark = laya_model_test::LogWatch::instance().mark();
        { Typist warm(mgr, kRefreshCapabilities); }
        const bool loaded = laya_model_test::wait_for_model([] { return cxxime::LayaRerank::instance().stats().model_ready; }, mark);
        CHECK(loaded);
        if (loaded) {
            Typist t(mgr, kNextWordsCapabilities);
            mgr.set_context(t.id(), "", cxxime::kContextTextRead);
            const size_t before = notes.count();
            t.text("nichifanlema");
            t.key(VK_SPACE);
            CHECK(t.committed() == "\xE4\xBD\xA0\xE5\x90\x83\xE9\xA5\xAD\xE4\xBA\x86\xE5\x90\x97");  // 你吃饭了吗
            KeyDispatchOutput page;
            CHECK(refresh_until(notes, before, t, page, [](const KeyDispatchOutput& p) { return p.predicting; }));
            const std::vector<std::string> words = texts(page);
            std::printf("  next words after 你吃饭了吗 (marks per page %d): %s\n", per_page, join(words, 10).c_str());
            CHECK(page.predicting && !words.empty());
            const size_t marks = static_cast<size_t>(std::count_if(
                words.begin(), words.end(), [&](const std::string& w) { return known_marks.count(w) != 0; }));
            if (per_page == 1) {
                CHECK(std::find(words.begin(), words.end(), question_mark) != words.end());
                CHECK(marks == 1);
            } else {
                CHECK(marks == 0);
            }
            t.end();
        }
        mgr.stop_background_continuation();
    }
}

}  // namespace

int main() {
    laya_model_test::LogWatch::instance().start();
    const std::string dir = laya_model_test::model_dir();
    if (dir.empty()) return laya_model_test::kSkipped;
    if (const int skip = init_world_tests("laya-session")) return skip;
    laya_model_test::remove_at_exit(root());
    const std::string ngram = laya_model_test::ngram_path();

    std::vector<std::vector<std::string>> reference;
    laya_model_test::part("the dictionary's pages", [&] { reference = dictionary_pages(); });
    if (LAYA_SESSION_RUNTIME) {
        laya_model_test::part("the model folder missing", [&] {
            check_without_model(model_world(root() + "/no model here", ngram), reference);
        });
        laya_model_test::part("with the model", [&] { test_with_model(dir, ngram, reference); });
        laya_model_test::part("shuangpin", [&] { test_shuangpin_ending(dir, ngram); });
        laya_model_test::part("next-word punctuation marks", [&] { test_next_word_marks(dir, ngram); });
    } else {
        laya_model_test::part("no runtime, the model folder there", [&] {
            check_without_model(model_world(dir, ngram), reference);
        });
    }
    laya_model_test::failures().fetch_add(test_support::failures().load());
    return laya_model_test::finish("laya_model_session_test");
}
