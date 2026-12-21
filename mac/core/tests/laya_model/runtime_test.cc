// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// ONNX Runtime as the engine opens it outside Windows (laya/reranker.h load_onnx_runtime: dlopen of
// "@rpath/libonnxruntime.dylib", no link against it) and the product around it. One source, built
// once per case (CMakeLists.txt), each executable with its own rpath:
//
//   LAYA_RUNTIME_CASE  rpath                         expected
//   none               none                          not found; the product runs without the model
//   garbage            a folder with a text file     dlopen refuses it; the same
//                      named libonnxruntime.dylib
//   foreign            a dylib without OrtGetApiBase refused: not ONNX Runtime; the same
//   null_base          OrtGetApiBase gives NULL      refused; the same
//   old                GetApi(ORT_API_VERSION) NULL  refused: too old, its version named; the same
//   counting           a dylib that counts its       accepted; eight threads at once open it and
//                      OrtGetApiBase calls (50 ms    ask for the API once in all (the mutex and the
//                      each)                         loaded flag of load_onnx_runtime); never used
//                                                    for a model
//   real               the build's copy of ORT       loaded, but only once a model is really there:
//                                                    disabled, missing and broken models never
//                                                    reach it or fail cleanly; the real model
//                                                    (ZHIYI_LAYA_MODEL_DIR, when given) then loads
//
// "The same" is: LayaRerank reports the model failed right away (no loader thread), every call
// leaves the candidates as they are, and the process goes on; the dummy model files of the test
// pass the engine's file checks, so the runtime is the only thing missing (and, when the real
// model is given, with the real files too).

#include <dlfcn.h>
#include <unistd.h>

#include <atomic>
#include <chrono>
#include <cstdio>
#include <fstream>
#include <memory>
#include <string>
#include <thread>
#include <vector>

#include <cxxime/config.h>
#include <cxxime/english_lexicon.h>
#include <cxxime/laya_rerank.h>
#include <cxxime/pinyin_composer.h>
#include <cxxime/translation_result.h>

#include "laya/reranker.h"
#include "laya_model_util.h"

#ifndef LAYA_RUNTIME_CASE
#error "LAYA_RUNTIME_CASE is set by CMakeLists.txt"
#endif

using namespace laya_model_test;

namespace {

const std::string kCase = LAYA_RUNTIME_CASE;

// The part of `why` that names the case's failure.
const char* expected_reason() {
    if (kCase == "none") return "cannot open @rpath/libonnxruntime.dylib";
    if (kCase == "garbage") return "cannot open @rpath/libonnxruntime.dylib";
    if (kCase == "foreign") return "has no OrtGetApiBase";
    if (kCase == "null_base") return "OrtGetApiBase gave nothing";
    if (kCase == "old") return "(version 1.1.0-fake) does not offer API version";
    return "";
}

// Whether libonnxruntime.dylib (any image of that install name or file) is in the process.
bool runtime_in_process() {
    void* handle = dlopen("@rpath/libonnxruntime.dylib", RTLD_NOLOAD | RTLD_LAZY);
    if (handle) dlclose(handle);  // only drops the count RTLD_NOLOAD added
    return handle != nullptr;
}

void write_file(const std::string& path, const std::string& text) {
    std::ofstream out(path, std::ios::binary | std::ios::trunc);
    out << text;
}

// A folder with the files the engine looks for before it opens the runtime, none of them a model.
std::string dummy_model_dir(const std::string& root) {
    const std::string dir = root + "/dummy model";
    ::mkdir(dir.c_str(), 0700);
    write_file(dir + "/tokenizer.json", "{ not a tokenizer");
    write_file(dir + "/laya.feather.onnx", "not a model");
    write_file(dir + "/unified_vocab.json", "{}");
    write_file(dir + "/next_rows.json", "{}");
    return dir;
}

cxxime::Config laya_config(const std::string& model_dir) {
    cxxime::Config config;
    config.laya.rank = true;
    config.laya.compose = true;
    config.laya.model_dir = model_dir;
    config.laya.ngram = "";  // the n-gram is not what is tested here
    config.laya.threads = 2;
    return config;
}

cxxime::TranslationResult three_candidates(const std::string& input) {
    cxxime::TranslationResult result;
    for (const char* text : {"天启", "天气", "添置"}) {
        cxxime::Candidate c;
        c.text = text;
        c.syllables = "tian:qi";
        result.entries.push_back(cxxime::make_text_candidate_entry(c, input.size()));
    }
    return result;
}

std::vector<std::string> texts(const cxxime::TranslationResult& result) {
    std::vector<std::string> out;
    for (const auto& e : result.entries) out.push_back(e.candidate.text);
    return out;
}

// Every entry point of LayaRerank with `config` when the model cannot be had: nothing changes.
void check_untouched(const cxxime::Config& config) {
    auto& laya = cxxime::LayaRerank::instance();
    cxxime::TranslationResult result = three_candidates("tianqi");
    const std::vector<std::string> before = texts(result);
    CHECK(!laya.apply(config, "今天的", "tianqi", result));
    CHECK(texts(result) == before);
    for (const auto& e : result.entries) CHECK(!e.candidate.recommended);
    CHECK(laya.span_scorer(config, "今天的") == nullptr);
    CHECK(laya.next_words(config, "今天天气", "zh", 5).empty());
    CHECK(!laya.has_next_words());
    std::vector<cxxime::EnglishWord> words(2);
    words[0].text = "weather";
    words[1].text = "whether";
    CHECK(!laya.apply_english(config, "the ", "we", words));
    CHECK(words[0].text == "weather");
}

void test_refused() {
    std::string why;
    CHECK(!laya::load_onnx_runtime(&why));
    std::printf("why: %s\n", why.c_str());
    CHECK(why.find(expected_reason()) != std::string::npos);
    // Asked again (a new model key does): refused again, for the same reason; nothing kept.
    std::string again;
    CHECK(!laya::load_onnx_runtime(&again));
    CHECK(again == why);
    CHECK(!laya::load_onnx_runtime(nullptr));
#ifdef LAYA_PLANTED_DIR
    // Only the rpaths: a libonnxruntime.dylib in the current directory is not opened (dlopen of a
    // bare file name would search the current directory). The planted one is a stand-in without
    // OrtGetApiBase, so opening it would change the reason.
    {
        char previous[4096];
        CHECK(::getcwd(previous, sizeof(previous)) != nullptr);
        CHECK(::chdir(LAYA_PLANTED_DIR) == 0);
        std::string planted;
        CHECK(!laya::load_onnx_runtime(&planted));
        std::printf("with a dylib in the current directory: %s\n", planted.c_str());
        CHECK(planted == why);
        void* image = dlopen(LAYA_PLANTED_DIR "/libonnxruntime.dylib", RTLD_NOLOAD | RTLD_LAZY);
        CHECK(image == nullptr);
        if (image) dlclose(image);
        CHECK(::chdir(previous) == 0);
    }
#endif

    // The Reranker refuses before it reads a file: its message names the runtime, not the tokenizer.
    const std::string root = make_temp_dir("laya-runtime");
    const std::string dummy = dummy_model_dir(root);
    laya::RerankerOptions opt;
    opt.model_dir = dummy;
    std::string what;
    try {
        laya::Reranker model(opt);
    } catch (const std::exception& e) {
        what = e.what();
    }
    std::printf("Reranker: %s\n", what.c_str());
    CHECK(what.find("ONNX Runtime: ") == 0);
    CHECK(what.find(expected_reason()) != std::string::npos);

    // The product: the model files are there, the runtime is not. Failed at once, from the
    // thread that asked (no loader thread is started), and nothing changes.
    for (const std::string& dir : {dummy, model_dir_or_empty()}) {
        if (dir.empty()) continue;
        const cxxime::Config config = laya_config(dir);
        auto& laya = cxxime::LayaRerank::instance();
        laya.preload(config);
        const cxxime::LayaRerankStats stats = laya.stats();
        CHECK(stats.model_failed);
        CHECK(!stats.model_ready);
        check_untouched(config);
        CHECK(laya.stats().model_failed);
    }
}

// Eight threads ask at once, after a barrier: one of them opens the dylib and calls OrtGetApiBase,
// the others wait for it (the mutex) and then find it loaded. Each call there takes 50 ms, so
// without the mutex the calls overlap and are counted more than once; without the loaded flag every
// later call counts again.
void test_counting() {
    constexpr int kThreads = 8;
    std::atomic<int> waiting{kThreads};
    std::atomic<int> refused{0};
    std::vector<std::thread> threads;
    for (int i = 0; i < kThreads; ++i) {
        threads.emplace_back([&] {
            waiting.fetch_sub(1);
            while (waiting.load() > 0) std::this_thread::yield();
            std::string why;
            if (!laya::load_onnx_runtime(&why)) refused.fetch_add(1);
        });
    }
    for (auto& t : threads) t.join();
    CHECK(refused.load() == 0);
    void* image = dlopen("@rpath/libonnxruntime.dylib", RTLD_NOLOAD | RTLD_LAZY);
    CHECK(image != nullptr);
    if (!image) return;
    using Calls = int (*)();
    const auto calls = reinterpret_cast<Calls>(dlsym(image, "fake_onnxruntime_calls"));
    CHECK(calls != nullptr);
    if (calls) {
        std::printf("OrtGetApiBase calls after %d threads: %d\n", kThreads, calls());
        CHECK(calls() == 1);
        for (int i = 0; i < 3; ++i) CHECK(laya::load_onnx_runtime(nullptr));
        std::printf("after three more calls: %d\n", calls());
        CHECK(calls() == 1);
    }
    dlclose(image);  // only drops the count RTLD_NOLOAD added
}

void test_real() {
    auto& laya = cxxime::LayaRerank::instance();
    // Nothing has opened the runtime yet: the engine is linked, the dylib is not.
    CHECK(!runtime_in_process());

    // The model switched off (issue #95: all three switches, laya.rank, laya.compose and
    // laya.next_words): no runtime, and nothing is loaded.
    const std::string root = make_temp_dir("laya-runtime");
    cxxime::Config off = laya_config(root + "/no such folder");
    off.laya.rank = false;
    off.laya.compose = false;
    off.laya.next_words = false;
    laya.preload(off);
    check_untouched(off);
    CHECK(!runtime_in_process());

    // A model folder that is not there: failed at once, and still no runtime (the files are
    // checked first, as the Windows build does before it touches onnxruntime.dll). Next words alone
    // (laya.rank and laya.compose off) need the model too: the load is tried.
    cxxime::Config missing = laya_config(root + "/no such folder");
    missing.laya.rank = false;
    missing.laya.compose = false;
    CHECK(missing.laya.next_words);
    laya.preload(missing);
    CHECK(laya.stats().model_failed);
    check_untouched(missing);
    CHECK(!runtime_in_process());

    // A folder of files that only look like a model: the runtime is opened (the files pass the
    // engine's checks), the loader thread fails to read the model, and the result is the same as
    // without one. (Its end cannot be seen in stats(): they keep the last finished load's values,
    // here those of `missing`, until a load of the new configuration ends.)
    const cxxime::Config broken = laya_config(dummy_model_dir(root));
    laya.preload(broken);
    CHECK(runtime_in_process());
    std::this_thread::sleep_for(std::chrono::milliseconds(500));
    CHECK(laya.stats().model_failed);
    CHECK(!laya.stats().model_ready);
    check_untouched(broken);
    // What that loader thread runs, here: an exception, not a crash.
    {
        laya::RerankerOptions opt;
        opt.model_dir = broken.laya.model_dir;
        bool threw = false;
        try {
            laya::Reranker model(opt);
        } catch (const std::exception& e) {
            threw = true;
            std::printf("broken model: %s\n", e.what());
        }
        CHECK(threw);
    }

    std::string why;
    CHECK(laya::load_onnx_runtime(&why));
    CHECK(laya::load_onnx_runtime(nullptr));  // once loaded, always

    // The real model after all that: a new configuration is a new try.
    const std::string real = model_dir_or_empty();
    if (real.empty()) return;
    // And the configuration changes again while it loads (another n-gram path: another model key;
    // the file does not exist, so the model comes without an n-gram): the first load's end must not
    // keep the second from starting. Before the fix in laya_rerank.cc the loader of a configuration
    // that changed returned with `loading` still set, and no model was ever loaded again.
    const cxxime::Config first = laya_config(real);
    cxxime::Config second = laya_config(real);
    second.laya.ngram = root + "/no such n-gram.ngram";
    // stats() still say failed (the broken folder's load): the wait ends on the engine's log
    // instead, at once if one of these loads fails (wait_for_model).
    const size_t mark = LogWatch::instance().mark();
    laya.preload(first);
    laya.preload(second);  // while the first loads (it takes hundreds of milliseconds)
    // Every key asks for the model (LayaRerank::apply calls get_model): so does this loop.
    const bool loaded = wait_for_model([&] {
        laya.preload(second);
        return laya.stats().model_ready;
    }, mark);
    CHECK(loaded);
    if (!loaded) return;
    CHECK(!laya.stats().model_failed);
    CHECK(!laya.stats().ngram_ready);
    CHECK(laya.has_next_words());
    cxxime::TranslationResult result = three_candidates("tianqi");
    CHECK(laya.apply(second, "今天的", "tianqi", result));
    CHECK(result.entries.front().candidate.text == "天气");
    CHECK(result.entries.front().candidate.recommended);
    CHECK(!laya.next_words(second, "今天天气", "zh", 5).empty());
}

// LogWatch::mark is after every line written before it, even one the reader thread has not read yet:
// a failure line of an earlier load must not end the wait for a later one. Each round writes a
// failure line, takes the mark at once and looks 10 ms later, as wait_for_model would on its next
// turns. Without the marker through the pipe (mark() = the lines seen so far) the reader has
// usually not read the line when the mark is taken, so most rounds see it.
void test_log_mark() {
    int seen = 0;
    for (int i = 0; i < 100; ++i) {
        std::fprintf(stderr, "[ZhiyiIME][laya] disabled: log mark self-check %d (not a real load)\n", i);
        const size_t mark = LogWatch::instance().mark();
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
        if (!LogWatch::instance().failure_since(mark).empty()) ++seen;
    }
    if (seen != 0) std::printf("a line written before the mark counted after it in %d of 100 rounds\n", seen);
    CHECK(seen == 0);
    // ... and a line written after the mark is found.
    const size_t mark = LogWatch::instance().mark();
    std::fprintf(stderr, "[ZhiyiIME][laya] disabled: log mark self-check, after the mark\n");
    std::string found;
    for (int i = 0; i < 2000 && found.empty(); ++i) {
        found = LogWatch::instance().failure_since(mark);
        if (found.empty()) std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
    CHECK(found.find("after the mark") != std::string::npos);
}

}  // namespace

int main() {
    LogWatch::instance().start();
    std::printf("case %s\n", kCase.c_str());
    isolate_home("laya-runtime-home");  // the model's cache (laya.cache) goes under it
    part("the log mark", test_log_mark);
    if (kCase == "real") {
        part("real runtime", test_real);
    } else if (kCase == "counting") {
        part("counting runtime, threads at once", test_counting);
    } else {
        part("refused runtime", test_refused);
    }
    return finish(("laya_model_runtime_" + kCase).c_str());
}
