// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// How long the real model takes on the Mac that runs it: P50 and
// P95 over 200 runs (LAYA_LATENCY_RUNS) of
//   the model alone (laya::Reranker, 4 threads, the product's default):
//     key, cold context    the keystroke's word choice (score with the typed input as slots, 14
//                          candidates, 2 * page_size) after a context not seen before
//     key, warm context    the same with the context's cache in (the next keys of one word)
//     sentence             the background composition: the decoder's sentences (6 to 8 syllables,
//                          compose_scored with the config's beam, sentences and weight)
//     next words           the decoder's next words after a commit (5 words, beam 12)
//   typing (SessionManager over the real dictionaries, as the input method runs it):
//     last key, model off  dispatch_process_key of a word's last letter without the model
//     last key, model on   the same with the model (LayaRerank::apply, synchronous)
//     pause to sentence    from the last key of a long pinyin to the client being told that the
//                          background model's page is in (continuation_delay_ms 0)
// Every run has a context of its own, so no answer comes from a cache of answers. The numbers are
// printed, not checked: they depend on the machine and its load (the checks are only that every
// run gave an answer). Skipped (77) without the model or the dictionaries.

#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <functional>
#include <mutex>
#include <string>
#include <vector>

#include <cxxime/laya_rerank.h>

#include "laya/decoder_composer.h"
#include "laya/next_words.h"
#include "laya/reranker.h"
#include "laya/slots.h"
#include "laya_model_util.h"
#undef CHECK  // world_support.h brings test_support.h's CHECK, which counts its own failures
#include "world_support.h"

using namespace world_support;
using namespace zhiyi::mac;
using Clock = std::chrono::steady_clock;

namespace {

double ms_since(Clock::time_point start) {
    return std::chrono::duration<double, std::milli>(Clock::now() - start).count();
}

void report(const char* name, const std::vector<double>& ms) {
    std::printf("  %-22s runs %3zu  P50 %7.2f ms  P95 %7.2f ms  max %7.2f ms\n", name, ms.size(),
                laya_model_test::percentile(ms, 50), laya_model_test::percentile(ms, 95),
                laya_model_test::percentile(ms, 100));
    std::fflush(stdout);
}

int runs() {
    const std::string value = laya_model_test::env("LAYA_LATENCY_RUNS");
    const int n = value.empty() ? 200 : std::atoi(value.c_str());
    return n > 0 ? n : 200;
}

// Contexts no two runs share: a subject, a time and a place, in 20 x 10 x 3 ways.
std::string context(int i) {
    static const char* const who[] = {"我", "你", "他", "她", "我们", "你们", "他们", "老师", "同学", "妈妈",
                                      "爸爸", "朋友", "医生", "经理", "孩子", "邻居", "司机", "记者", "厨师", "作者"};
    static const char* const when[] = {"今天", "昨天", "明天", "上午", "下午", "晚上", "周末", "刚才", "后来", "每天"};
    static const char* const where[] = {"在家里", "在公司", "在学校"};
    return std::string(who[i % 20]) + when[(i / 20) % 10] + where[(i / 200) % 3];
}

struct KeyCase {
    std::vector<const char*> syllables;
    std::vector<std::string> candidates;
};

// Pages of 14 candidates with their reading.
const std::vector<KeyCase>& key_cases() {
    static const std::vector<KeyCase> list = {
        {{"shi", "yan"}, {"实验", "试验", "誓言", "事宴", "失言", "食盐", "试演", "实言", "十燕", "诗言", "时艳", "石岩", "示演", "世宴"}},
        {{"gong", "shi"}, {"公式", "公示", "工事", "攻势", "共识", "宫室", "公事", "工时", "供事", "宫市", "攻螫", "工师", "公使", "功施"}},
        {{"zhang", "fu"}, {"丈夫", "涨幅", "账簿", "仗父", "掌付", "长富", "章甫", "张福", "胀腹", "障附", "杖扶", "彰服", "樟府", "长夫"}},
        {{"jiao", "yu"}, {"教育", "交于", "郊域", "角宇", "娇予", "胶鱼", "焦虞", "椒语", "蕉雨", "骄语", "较于", "饺余", "教谕", "缴予"}},
        {{"xin", "xi"}, {"信息", "心细", "新西", "辛溪", "欣喜", "新禧", "心系", "芯片", "薪息", "鑫喜", "信习", "新戏", "心息", "新席"}},
    };
    return list;
}

struct SentenceCase {
    const char* keys;
    std::vector<const char*> syllables;
};

const std::vector<SentenceCase>& sentence_cases() {
    static const std::vector<SentenceCase> list = {
        {"jintiantianqihenhao", {"jin", "tian", "tian", "qi", "hen", "hao"}},
        {"womenmingtianqubeijing", {"wo", "men", "ming", "tian", "qu", "bei", "jing"}},
        {"rengongzhinengdefazhan", {"ren", "gong", "zhi", "neng", "de", "fa", "zhan"}},
        {"shijianjiushijinqian", {"shi", "jian", "jiu", "shi", "jin", "qian"}},
        {"woxiangquchifanle", {"wo", "xiang", "qu", "chi", "fan", "le"}},
    };
    return list;
}

std::vector<laya::Unit> units_of(const std::vector<const char*>& syllables) {
    std::vector<laya::Unit> units;
    for (const char* s : syllables) units.push_back({'f', s});
    return units;
}

void model_alone(const std::string& dir) {
    laya::RerankerOptions opt;
    opt.model_dir = dir;
    opt.intra_threads = 4;
    laya::Reranker model(opt);
    laya::NextWords next(model, dir + "/next_rows.json");
    const int n = runs();
    // Warm up once (first runs allocate).
    model.score("你好", key_cases()[0].candidates, units_of(key_cases()[0].syllables));

    std::vector<double> cold, warm, sentence, words;
    for (int i = 0; i < n; ++i) {
        const KeyCase& c = key_cases()[static_cast<size_t>(i) % key_cases().size()];
        const std::string ctx = context(i) + "的";
        auto t0 = Clock::now();
        const std::vector<float> p = model.score(ctx, c.candidates, units_of(c.syllables));
        cold.push_back(ms_since(t0));
        CHECK(p.size() == c.candidates.size());
        // The same context again, another page (another reading's candidates): the cache is in.
        const KeyCase& d = key_cases()[static_cast<size_t>(i + 1) % key_cases().size()];
        t0 = Clock::now();
        const std::vector<float> q = model.score(ctx, d.candidates, units_of(d.syllables));
        warm.push_back(ms_since(t0));
        CHECK(q.size() == d.candidates.size());
    }
    const laya::DecoderComposer composer(model, dir);
    for (int i = 0; i < n; ++i) {
        const SentenceCase& c = sentence_cases()[static_cast<size_t>(i) % sentence_cases().size()];
        const std::string ctx = context(i);
        const auto t0 = Clock::now();
        const auto rows = composer.compose_scored(ctx, composer.sequence(ctx, units_of(c.syllables)), {},
                                                  laya::kComposeLmWeightSimplified, {});
        sentence.push_back(ms_since(t0));
        CHECK(rows && !rows->empty());
    }
    for (int i = 0; i < n; ++i) {
        const auto t0 = Clock::now();
        const auto list = next.predict(context(i) + "去", "zh", 5, 12);
        words.push_back(ms_since(t0));
        CHECK(!list.empty());
    }
    std::printf("the model alone (4 threads):\n");
    report("key, cold context", cold);
    report("key, warm context", warm);
    report("sentence", sentence);
    report("next words", words);
}

// Counts what the background model told the client.
struct Notes {
    std::mutex mutex;
    std::condition_variable signal;
    size_t fired = 0;
    Clock::time_point last;
    SessionManager::RefreshNotifier make() {
        return [this](std::uint32_t) -> std::function<void()> {
            return [this] {
                std::lock_guard<std::mutex> lock(mutex);
                ++fired;
                last = Clock::now();
                signal.notify_all();
            };
        };
    }
    size_t count() {
        std::lock_guard<std::mutex> lock(mutex);
        return fired;
    }
    // Waits until nothing has been told for `quiet_ms`; the count then.
    size_t settle(int quiet_ms) {
        std::unique_lock<std::mutex> lock(mutex);
        for (;;) {
            const size_t before = fired;
            signal.wait_for(lock, std::chrono::milliseconds(quiet_ms), [&] { return fired != before; });
            if (fired == before) return fired;
        }
    }
    // The time of the first telling after `count`, or a negative number after `timeout_ms`.
    double wait_after(size_t count, Clock::time_point start, int timeout_ms) {
        std::unique_lock<std::mutex> lock(mutex);
        if (!signal.wait_for(lock, std::chrono::milliseconds(timeout_ms), [&] { return fired > count; })) return -1;
        return std::chrono::duration<double, std::milli>(last - start).count();
    }
};

constexpr std::uint64_t kRefreshCapabilities = kMacCapabilities | cxxime::kClientCapabilityCandidateRefresh;

WorldOptions world_options(bool laya, const std::string& dir, const std::string& ngram) {
    WorldOptions options;
    options.laya = laya;
    options.tweak = [dir, ngram](cxxime::Config& config) {
        config.laya.model_dir = dir;
        config.laya.ngram = ngram;
        config.laya.continuation_delay_ms = 0;
    };
    return options;
}

// dispatch_process_key of the last letter of a word after a context of its own.
std::vector<double> last_keys(SessionManager& mgr) {
    static const char* const words[] = {"shiyan", "gongshi", "zhangfu", "jiaoyu", "xinxi", "shuijiao", "yusan"};
    std::vector<double> ms;
    for (int i = 0; i < runs(); ++i) {
        const std::string keys = words[i % 7];
        Typist t(mgr, kRefreshCapabilities);
        mgr.set_context(t.id(), context(i) + "的", cxxime::kContextTextRead);
        t.text(keys.substr(0, keys.size() - 1));
        const auto t0 = Clock::now();
        t.key(vk_for(keys.back()));
        ms.push_back(ms_since(t0));
        CHECK(!t.last().presentation.candidates.items.empty());
        t.key(VK_ESCAPE);
        t.end();
    }
    return ms;
}

void typing(const std::string& dir, const std::string& ngram) {
    std::vector<double> off_ms, on_ms, pause_ms;
    {
        World off(world_options(false, dir, ngram));
        off_ms = last_keys(off.mgr());
    }
    {
        World on(world_options(true, dir, ngram));
        SessionManager& mgr = on.mgr();
        Notes notes;
        mgr.start_background_continuation(notes.make());
        const size_t mark = laya_model_test::LogWatch::instance().mark();
        { Typist warm(mgr, kRefreshCapabilities); }  // a session's engine starts loading the model
        const bool loaded = laya_model_test::wait_for_model([] { return cxxime::LayaRerank::instance().stats().model_ready; }, mark);
        CHECK(loaded);
        if (!loaded) {  // the rest waits for the model's answers: nothing to wait for
            mgr.stop_background_continuation();
            return;
        }
        on_ms = last_keys(mgr);
        int missing = 0;
        for (int i = 0; i < runs(); ++i) {
            const std::string keys = sentence_cases()[static_cast<size_t>(i) % sentence_cases().size()].keys;
            Typist t(mgr, kRefreshCapabilities);
            mgr.set_context(t.id(), context(i), cxxime::kContextTextRead);
            t.text(keys.substr(0, keys.size() - 1));
            const size_t before = notes.settle(150);
            const auto t0 = Clock::now();
            t.key(vk_for(keys.back()));
            const double ms = notes.wait_after(before, t0, 10000);
            if (ms < 0) {
                ++missing;
            } else {
                pause_ms.push_back(ms);
            }
            t.key(VK_ESCAPE);
            t.end();
        }
        CHECK(missing == 0);
        if (missing) std::printf("  %d pauses were never told to the client\n", missing);
        mgr.stop_background_continuation();
    }
    std::printf("typing (SessionManager, the real dictionaries):\n");
    report("last key, model off", off_ms);
    report("last key, model on", on_ms);
    report("pause to sentence", pause_ms);
}

}  // namespace

int main() {
    laya_model_test::LogWatch::instance().start();
    const std::string dir = laya_model_test::model_dir();
    if (dir.empty()) return laya_model_test::kSkipped;
    laya_model_test::part("the model alone", [&] { model_alone(dir); });
    if (const int skip = init_world_tests("laya-latency")) {
        std::printf("no dictionaries: the typing part is skipped\n");
        if (skip != laya_model_test::kSkipped) return skip;
    } else {
        laya_model_test::remove_at_exit(root());
        const std::string ngram = laya_model_test::ngram_path();
        laya_model_test::part("typing", [&] { typing(dir, ngram); });
    }
    laya_model_test::failures().fetch_add(test_support::failures().load());
    return laya_model_test::finish("laya_model_latency_test");
}
