// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The real Laya model (laya.feather.onnx, ZHIYI_LAYA_MODEL_DIR) through laya::Reranker,
// laya::DecoderComposer and laya::NextWords on macOS: it loads (the one graph with the context's
// cache, the next-word decoder and the composition decoder), the arm64 workaround is applied, fixed
// word choices, long-pinyin sentences and next words give the expected first answer, the answers do not change between runs, thread counts,
// loads and paths, and two threads can use one model (and two models) at once. Skipped (77) when
// the model is not given. The synthetic half of the matmulnbits test runs without it.

#include <dlfcn.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/time.h>
#include <unistd.h>

#include <atomic>
#include <cstdint>
#include <filesystem>
#include <cmath>
#include <cstdio>
#include <fstream>
#include <iterator>
#include <memory>
#include <string>
#include <thread>
#include <vector>

#include "laya/decoder_composer.h"
#include "laya/model_sentences.h"
#include "laya/next_words.h"
#include "laya/ngram.h"
#include "laya/reranker.h"
#include "laya/slots.h"
#include "laya_model_util.h"

using namespace laya_model_test;

namespace {

struct Choice {
    const char* context;
    std::vector<std::string> candidates;
    size_t expected;  // the index the model must put first
};

// Word choices with an obvious answer from the context (and one without context).
const std::vector<Choice>& choices() {
    static const std::vector<Choice> list = {
        {"今天的", {"天启", "天气", "添置"}, 1},
        {"我们一起去", {"背景", "北京", "被禁"}, 1},
        {"这个问题的", {"关键", "官舰", "观鉴"}, 0},
        {"他在银行", {"工作", "公座", "攻做"}, 0},
        {"请把文件", {"罚给", "法戈", "发给"}, 2},
        {"", {"拟好", "你好", "泥号"}, 1},
        {"我喜欢吃", {"平果", "评过", "苹果"}, 2},
    };
    return list;
}

struct Sentence {
    const char* context;
    std::vector<const char*> syllables;  // typed in full
    const char* expected;                // the decoder's best sentence
};

const std::vector<Sentence>& sentences() {
    static const std::vector<Sentence> list = {
        {"我觉得", {"jin", "tian", "tian", "qi", "hen", "hao"}, "今天天气很好"},
        {"", {"wo", "men", "ming", "tian", "qu", "bei", "jing"}, "我们明天去北京"},
        {"", {"ren", "gong", "zhi", "neng", "de", "fa", "zhan"}, "人工智能的发展"},
        {"他说", {"shi", "jian", "jiu", "shi", "jin", "qian"}, "时间就是金钱"},
    };
    return list;
}

std::vector<laya::Unit> full_units(const std::vector<const char*>& syllables) {
    std::vector<laya::Unit> units;
    for (const char* s : syllables) units.push_back({'f', s});
    return units;
}

laya::RerankerOptions options(const std::string& dir, int threads) {
    laya::RerankerOptions opt;
    opt.model_dir = dir;
    opt.onnx_file = "laya.int8g.onnx";  // the engine's default; not shipped: the one graph runs
    opt.intra_threads = threads;
    return opt;
}

// The decoder's sentences for one input, as the engine asks for them (run_compose, laya_rerank.cc):
// the config's beam, sentences and language-model weight; none when the model fails.
std::vector<laya::ScoredSentence> composed(const laya::DecoderComposer& composer, const Sentence& s) {
    const std::vector<laya::Unit> units = full_units(s.syllables);
    return composer
        .compose_scored(s.context, composer.sequence(s.context, units), {}, laya::kComposeLmWeightSimplified, {})
        .value_or(std::vector<laya::ScoredSentence>{});
}

// Everything the checks compare: the choices' probabilities, the decoder's sentences (best rows)
// and the next words.
struct Answers {
    std::vector<std::vector<float>> choice;
    std::vector<std::vector<laya::ScoredSentence>> rows;
    std::vector<std::vector<laya::NextWord>> next;
};

const char* const kNextContexts[] = {"今天天气", "我们明天去", "谢谢你的"};

// `dir`: the folder the model was loaded from (the composer reads its tokenizer there too).
Answers answers(const laya::Reranker& model, const std::string& dir, const laya::NextWords* next) {
    Answers a;
    for (const auto& c : choices()) a.choice.push_back(model.score(c.context, c.candidates, {}));
    const laya::DecoderComposer composer(model, dir);
    for (const auto& s : sentences()) a.rows.push_back(composed(composer, s));
    if (next) {
        for (const char* ctx : kNextContexts) a.next.push_back(next->predict(ctx, "zh", 5, 12));
    }
    return a;
}

bool same(const Answers& x, const Answers& y, double tolerance) {
    if (x.choice.size() != y.choice.size() || x.rows.size() != y.rows.size() || x.next.size() != y.next.size())
        return false;
    for (size_t i = 0; i < x.choice.size(); ++i) {
        if (x.choice[i].size() != y.choice[i].size()) return false;
        for (size_t k = 0; k < x.choice[i].size(); ++k)
            if (std::fabs(x.choice[i][k] - y.choice[i][k]) > tolerance) return false;
    }
    for (size_t i = 0; i < x.rows.size(); ++i) {
        if (x.rows[i].size() != y.rows[i].size()) return false;
        for (size_t k = 0; k < x.rows[i].size(); ++k) {
            if (x.rows[i][k].text != y.rows[i][k].text) return false;
            if (std::fabs(x.rows[i][k].ln_p - y.rows[i][k].ln_p) > tolerance * 10) return false;
        }
    }
    for (size_t i = 0; i < x.next.size(); ++i) {
        if (x.next[i].size() != y.next[i].size()) return false;
        for (size_t k = 0; k < x.next[i].size(); ++k) {
            if (x.next[i][k].text != y.next[i][k].text) return false;
            if (std::fabs(x.next[i][k].ln_p - y.next[i][k].ln_p) > tolerance * 10) return false;
        }
    }
    return true;
}

void check_answers(const Answers& a) {
    for (size_t i = 0; i < choices().size(); ++i) {
        const auto& p = a.choice[i];
        CHECK(p.size() == choices()[i].candidates.size());
        if (p.size() != choices()[i].candidates.size()) continue;
        const size_t want = choices()[i].expected;
        std::printf("  choice after \"%s\": %s %.4f\n", choices()[i].context, choices()[i].candidates[want].c_str(),
                    p[want]);
        CHECK(p[want] > 0.9f);
    }
    for (size_t i = 0; i < sentences().size(); ++i) {
        const auto& rows = a.rows[i];
        CHECK(rows.size() >= 2);
        if (rows.size() < 2) continue;
        std::printf("  sentence: %s %.3f (next %s %.3f)\n", rows[0].text.c_str(), rows[0].ln_p, rows[1].text.c_str(),
                    rows[1].ln_p);
        CHECK(rows[0].text == sentences()[i].expected);
        CHECK(rows[0].ln_p > rows[1].ln_p + 1.0);  // not a near tie: stable across builds
    }
    if (a.next.empty()) return;
    // The decoder alone, its list of words (predict: dec_word's word mode), after 今天天气.
    std::printf("  next words after 今天天气:");
    for (const laya::NextWord& w : a.next[0]) std::printf(" %s %.3f", w.text.c_str(), w.ln_p);
    std::printf("\n");
    // zhen-feather-1222 (Windows 1.9.3) has 不错 first; 1212 had 怎么样.
    CHECK(!a.next[0].empty() && a.next[0][0].text == "不错");
    CHECK(std::any_of(a.next[0].begin(), a.next[0].end(), [](const laya::NextWord& w) { return w.text == "怎么样"; }));
    for (const auto& words : a.next) {
        CHECK(!words.empty());
        for (const auto& w : words) {
            CHECK(w.text.size() >= 6);  // a Chinese word of two characters or more
            CHECK(w.ln_p < 0.0);
        }
    }
}

// ---------------------------------------------------------------------------------------------

// matmulnbits_int8_compute_to_fp32 on made-up bytes: only accuracy_level 4 attributes, every one,
// the value byte only.
void test_matmulnbits_patch_synthetic() {
    const std::string attr = std::string("\x0a\x0e", 2) + "accuracy_level" + std::string("\x18", 1);
    std::string text = "head" + attr + '\x04' + "mid" + attr + '\x03' + "x" + attr + '\x04';
    std::vector<char> bytes(text.begin(), text.end());
    CHECK(laya::matmulnbits_int8_compute_to_fp32(bytes) == 2);
    std::string want = "head" + attr + '\x01' + "mid" + attr + '\x03' + "x" + attr + '\x01';
    CHECK(std::string(bytes.begin(), bytes.end()) == want);
    CHECK(laya::matmulnbits_int8_compute_to_fp32(bytes) == 0);  // nothing left to change
    // A pattern cut by the end of the buffer, and another attribute name of the same length.
    std::string cut = "y" + attr;
    std::vector<char> cut_bytes(cut.begin(), cut.end());
    CHECK(laya::matmulnbits_int8_compute_to_fp32(cut_bytes) == 0);
    std::string other = std::string("\x0a\x0e", 2) + "accuracy_lever" + std::string("\x18\x04", 2);
    std::vector<char> other_bytes(other.begin(), other.end());
    CHECK(laya::matmulnbits_int8_compute_to_fp32(other_bytes) == 0);
}

void test_matmulnbits_patch_model(const std::string& dir) {
    std::ifstream in(dir + "/laya.feather.onnx", std::ios::binary);
    std::vector<char> bytes((std::istreambuf_iterator<char>(in)), {});
    const std::vector<char> original = bytes;
    CHECK(bytes.size() > (10u << 20));
    CHECK(laya::matmulnbits_int8_compute_to_fp32(bytes) == 119);
    size_t changed = 0;
    for (size_t i = 0; i < bytes.size(); ++i) {
        if (bytes[i] == original[i]) continue;
        ++changed;
        CHECK(original[i] == 4 && bytes[i] == 1);
    }
    CHECK(changed == 119);
}

void test_load(const laya::Reranker& model) {
    std::printf("  %s\n", model.load_note().c_str());
    CHECK(model.has_slots());
    CHECK(model.has_continuation());
    CHECK(model.composes_by_decoder());
    CHECK(model.has_next());
    CHECK(model.context_cached());
    CHECK(!model.on_gpu());
    CHECK(!model.has_decoder());
    CHECK(model.load_note().find("laya.feather.onnx with the context's cache and the next-word decoder and the "
                                 "composition decoder") != std::string::npos);
#if defined(__aarch64__) || defined(__arm64__)
    CHECK(model.load_note().find("119 MatMulNBits with fp32 compute (arm64)") != std::string::npos);
#endif
    CHECK(model.vocab()->char_count() > 5000);
}

void test_english(const laya::Reranker& model) {
    const auto p = model.score("I would like to", "go", {"good", "go", "got", "gone"}, laya::Task::kEnglish);
    CHECK(p.size() == 4);
    if (p.size() == 4) CHECK(p[1] > 0.9f);
}

// Windows 1.9.3: a time the model is stopped at. A run that is stopped answers nothing, soon, and is no
// failure; the model answers as before afterwards.
void test_stopped_in_time(const laya::Reranker& model) {
    using Clock = std::chrono::steady_clock;
    const std::string context = "这个问题的";
    std::vector<std::string> candidates;
    for (int i = 0; i < 12; ++i) {
        candidates.push_back("关键在于我们怎样一起把这件事情做好" + std::to_string(i));
    }
    const auto full = model.score(context, candidates, {});
    CHECK(full.size() == candidates.size());
    CHECK(model.score(context, candidates, {}, Clock::now()).empty());  // over already: not run
    // A time with room for the run: the same answer as without one, to the bit.
    CHECK(model.score(context, candidates, {}, Clock::now() + std::chrono::minutes(5)) == full);

    // Shorter times until the run is stopped in the middle.
    const Clock::time_point begin = Clock::now();
    CHECK(model.score(context, candidates, {}) == full);
    const auto whole = Clock::now() - begin;
    int stopped = 0;
    for (int part = 2; part <= 10; ++part) {
        const Clock::time_point start = Clock::now();
        const auto answer = model.score(context, candidates, {}, start + whole / part);
        CHECK(answer.empty() || answer == full);
        if (answer.empty()) ++stopped;
        CHECK(model.score(context, candidates, {}) == full);
    }
    std::printf("  a run of %.2f ms: %d of 9 stopped\n", std::chrono::duration<double, std::milli>(whole).count(), stopped);
    CHECK(stopped > 0);
}

void test_next_with_ngram(const laya::Reranker& model, const laya::NextWords& next) {
    const std::string path = ngram_path();
    if (path.empty()) return;
    laya::Ngram ngram;
    CHECK(ngram.open(path));
    const auto words = next.predict_mixed("今天天气", "zh", 5, 12, &ngram, 0.75, 5, 10, 0.01);
    CHECK(!words.empty());
    for (const auto& w : words) std::printf("  next (n-gram mixed): %s\n", w.text.c_str());
    (void)model;
}

// The model's folder under a name with Chinese characters, a space, a ü and an apostrophe (links
// to the files): the same answers as from the real folder.
void test_non_ascii_path(const std::string& dir, const Answers& reference) {
    const std::string root = make_temp_dir("laya-model");
    const std::string linked = root + "/模型 ü'目录";
    CHECK(::mkdir(linked.c_str(), 0700) == 0);
    for (const char* name : {"laya.feather.onnx", "tokenizer.json", "unified_vocab.json", "next_rows.json"}) {
        CHECK(::symlink((dir + "/" + name).c_str(), (linked + "/" + name).c_str()) == 0);
    }
    laya::Reranker model(options(linked, 4));
    laya::NextWords next(model, linked + "/next_rows.json");
    CHECK(same(answers(model, linked, &next), reference, 0.0));
}

// The key of the model's cache (laya.cache/<key>/, reranker.cpp cache_key) on macOS, computed here
// the way the engine is meant to: FNV-1a over "<file name>|<size>|<mtime in ns>|" of the model file
// (RerankerOptions::onnx_file under model_dir, here the engine's default laya.int8g.onnx, which is
// not shipped: the standard library's answers for a missing file, as the engine gets them) and of
// tokenizer.json, then ONNX Runtime's version string (the loaded dylib's GetVersionString) and the
// CPU's identity (sysctl: the brand string, then |0 or |1 or |-1 for each feature MLAS picks
// kernels by). Each part is checked by a change that must give another folder.
#if defined(__aarch64__) || defined(__arm64__)
std::string engine_like_cpu_identity() {
    std::string id;
    char brand[256] = {};
    size_t size = sizeof(brand) - 1;
    if (sysctlbyname("machdep.cpu.brand_string", brand, &size, nullptr, 0) == 0) id += brand;
    for (const char* feature : {"hw.optional.arm.FEAT_DotProd", "hw.optional.arm.FEAT_I8MM", "hw.optional.arm.FEAT_BF16",
                                "hw.optional.arm.FEAT_FP16", "hw.optional.arm.FEAT_SME", "hw.optional.arm.FEAT_SME2"}) {
        int on = 0;
        size_t on_size = sizeof(on);
        if (sysctlbyname(feature, &on, &on_size, nullptr, 0) != 0) on = -1;
        id += '|' + std::to_string(on);
    }
    return id;
}

std::string loaded_runtime_version() {
    struct Base {
        const void* (*GetApi)(uint32_t);
        const char* (*GetVersionString)();
    };
    void* image = dlopen("@rpath/libonnxruntime.dylib", RTLD_NOLOAD | RTLD_LAZY);
    if (!image) return "";
    using GetBase = const Base* (*)();
    const auto get = reinterpret_cast<GetBase>(dlsym(image, "OrtGetApiBase"));
    const Base* base = get ? get() : nullptr;
    const char* version = base && base->GetVersionString ? base->GetVersionString() : nullptr;
    dlclose(image);  // only drops the count RTLD_NOLOAD added
    return version ? version : "";
}

std::string expected_cache_key(const std::string& model_file, const std::string& tokenizer_file) {
    std::string id;
    for (const std::string& path : {model_file, tokenizer_file}) {
        const std::filesystem::path file(path);
        std::error_code ec;
        id += file.filename().string();
        id += '|' + std::to_string(std::filesystem::file_size(file, ec));
        id += '|' + std::to_string(static_cast<long long>(std::filesystem::last_write_time(file, ec).time_since_epoch().count())) + '|';
    }
    id += loaded_runtime_version();
    id += engine_like_cpu_identity();
    uint64_t h = 1469598103934665603ull;
    for (unsigned char c : id) {
        h ^= c;
        h *= 1099511628211ull;
    }
    char buf[17];
    std::snprintf(buf, sizeof(buf), "%016llx", static_cast<unsigned long long>(h));
    return buf;
}

std::vector<std::string> cache_folders(const std::string& cache) {
    std::vector<std::string> names;
    std::error_code ec;
    for (const auto& entry : std::filesystem::directory_iterator(cache, ec)) {
        if (entry.is_directory()) names.push_back(entry.path().filename().string());
    }
    std::sort(names.begin(), names.end());
    return names;
}

bool set_mtime(const std::string& path, long long seconds, long nanoseconds) {
    const struct timespec times[2] = {{seconds, nanoseconds}, {seconds, nanoseconds}};
    return ::utimensat(AT_FDCWD, path.c_str(), times, 0) == 0;
}

void test_cache_key(const std::string& dir) {
    const std::string root = make_temp_dir("laya-cache-key");
    const std::string model = root + "/model";
    const std::string cache = root + "/cache";
    CHECK(::mkdir(model.c_str(), 0700) == 0);
    // tokenizer.json is a copy (its time is set below); the rest are links to the real files.
    std::error_code ec;
    std::filesystem::copy_file(dir + "/tokenizer.json", model + "/tokenizer.json", ec);
    CHECK(!ec);
    for (const char* name : {"laya.feather.onnx", "unified_vocab.json", "next_rows.json"}) {
        CHECK(::symlink((dir + "/" + name).c_str(), (model + "/" + name).c_str()) == 0);
    }
    const std::string tokenizer = model + "/tokenizer.json";
    CHECK(set_mtime(tokenizer, 1700000000, 123456789));
    laya::RerankerOptions opt = options(model, 2);
    opt.cache_dir = cache;
    const std::string model_file = model + "/" + opt.onnx_file;
    std::string first_key;
    {
        laya::Reranker loaded(opt);
        const std::vector<std::string> folders = cache_folders(cache);
        CHECK(folders.size() == 1);
        if (!folders.empty()) first_key = folders.front();
        const std::string expected = expected_cache_key(model_file, tokenizer);
        std::printf("  cache key %s, expected %s (runtime %s)\n", first_key.c_str(), expected.c_str(),
                    loaded_runtime_version().c_str());
        CHECK(!loaded_runtime_version().empty());
        CHECK(first_key == expected);
        CHECK(first_key.size() == 16 && first_key.find_first_not_of("0123456789abcdef") == std::string::npos);
        CHECK(is_regular_file(cache + "/" + first_key + "/tokenizer.bin"));
    }
    // The same files: the same folder, the tokenizer mapped from it.
    {
        laya::Reranker again(opt);
        CHECK(cache_folders(cache) == std::vector<std::string>{first_key});
        CHECK(again.load_note().find("tokenizer mapped") != std::string::npos);
    }
    // The tokenizer's time one nanosecond later: another key (nanoseconds, not seconds).
    CHECK(set_mtime(tokenizer, 1700000000, 123456790));
    {
        laya::Reranker later(opt);
        const std::vector<std::string> folders = cache_folders(cache);
        const std::string key = expected_cache_key(model_file, tokenizer);
        std::printf("  after the tokenizer's time moved by 1 ns: %s\n", key.c_str());
        CHECK(key != first_key);
        CHECK(folders.size() == 2);
        CHECK(std::find(folders.begin(), folders.end(), key) != folders.end());
        CHECK(is_regular_file(cache + "/" + key + "/tokenizer.bin"));
        (void)later;
    }
}
#endif

// Loaded and unloaded five times: every load answers the same.
void test_reload(const std::string& dir, const Answers& reference) {
    for (int i = 0; i < 5; ++i) {
        auto model = std::make_unique<laya::Reranker>(options(dir, 4));
        auto next = std::make_unique<laya::NextWords>(*model, dir + "/next_rows.json");
        CHECK(same(answers(*model, dir, next.get()), reference, 0.0));
        next.reset();
        model.reset();
    }
}

// One model, two threads (the key path's word choice and the background's sentences and next
// words), each answer the same as alone. The contexts of the two threads differ, so the model's
// small cache of contexts (four) is filled and evicted under both.
void test_two_threads(const laya::Reranker& model, const std::string& dir, const laya::NextWords& next,
                      const Answers& reference, int rounds) {
    const laya::DecoderComposer composer(model, dir);
    std::atomic<int> mismatches{0};
    std::thread keys([&] {
        for (int r = 0; r < rounds; ++r) {
            for (size_t i = 0; i < choices().size(); ++i) {
                const auto p = model.score(choices()[i].context, choices()[i].candidates, {});
                if (p != reference.choice[i]) mismatches.fetch_add(1);
            }
        }
    });
    std::thread background([&] {
        for (int r = 0; r < rounds; ++r) {
            for (size_t i = 0; i < sentences().size(); ++i) {
                const auto rows = composed(composer, sentences()[i]);
                if (rows.empty() || rows.size() != reference.rows[i].size() || rows[0].text != reference.rows[i][0].text ||
                    rows[0].ln_p != reference.rows[i][0].ln_p)
                    mismatches.fetch_add(1);
            }
            const auto words = next.predict(kNextContexts[r % 3], "zh", 5, 12);
            const auto& want = reference.next[static_cast<size_t>(r % 3)];
            if (words.size() != want.size() || (!words.empty() && words[0].text != want[0].text)) mismatches.fetch_add(1);
        }
    });
    keys.join();
    background.join();
    std::printf("  %d rounds, %d answers differ\n", rounds, mismatches.load());
    CHECK(mismatches.load() == 0);
}

// Two models at once: one loads while the other answers.
void test_two_models(const std::string& dir, const laya::Reranker& running, const Answers& reference) {
    std::atomic<int> mismatches{0};
    std::atomic<bool> loaded{false};
    std::thread loader([&] {
        laya::Reranker second(options(dir, 2));
        if (!same(answers(second, dir, nullptr), Answers{reference.choice, reference.rows, {}}, 1e-3)) mismatches.fetch_add(1);
        loaded = true;
    });
    int rounds = 0;
    while (!loaded.load() || rounds < 3) {
        for (size_t i = 0; i < choices().size(); ++i) {
            if (running.score(choices()[i].context, choices()[i].candidates, {}) != reference.choice[i])
                mismatches.fetch_add(1);
        }
        ++rounds;
    }
    loader.join();
    CHECK(mismatches.load() == 0);
}

}  // namespace

int main() {
    part("matmulnbits patch, synthetic", test_matmulnbits_patch_synthetic);
    const std::string dir = model_dir();
    if (dir.empty()) {
        finish("laya_model_reranker_test (synthetic part)");
        return failures().load() == 0 ? kSkipped : 1;
    }
    const int rounds = env("LAYA_MODEL_TEST_ROUNDS").empty() ? 20 : std::atoi(env("LAYA_MODEL_TEST_ROUNDS").c_str());
    part("matmulnbits patch, the model", [&] { test_matmulnbits_patch_model(dir); });

    laya::Reranker model(options(dir, 4));
    laya::NextWords next(model, dir + "/next_rows.json");
    Answers reference;
    part("load", [&] { test_load(model); });
    part("answers", [&] {
        reference = answers(model, dir, &next);
        check_answers(reference);
        // Asked again: the same, to the bit (the context cache serves them now).
        CHECK(same(answers(model, dir, &next), reference, 0.0));
    });
    part("english", [&] { test_english(model); });
    part("stopped in time", [&] { test_stopped_in_time(model); });
    part("next words with the n-gram", [&] { test_next_with_ngram(model, next); });
    // LAYA_MODEL_TEST_THREADS_ONLY=1 (ThreadSanitizer runs, where every load takes minutes): only
    // the parts with threads after the answers; the loads of the other parts are left out.
    const bool threads_only = env("LAYA_MODEL_TEST_THREADS_ONLY") == "1";
    if (!threads_only) part("one thread", [&] {
        laya::Reranker single(options(dir, 1));
        laya::NextWords single_next(single, dir + "/next_rows.json");
        const Answers a = answers(single, dir, &single_next);
        check_answers(a);
        CHECK(same(a, reference, 1e-3));
    });
    if (!threads_only) part("non-ASCII path", [&] { test_non_ascii_path(dir, reference); });
    if (!threads_only) part("load and unload", [&] { test_reload(dir, reference); });
#if defined(__aarch64__) || defined(__arm64__)
    if (!threads_only) part("the cache key", [&] { test_cache_key(dir); });
#endif
    part("two threads, one model", [&] { test_two_threads(model, dir, next, reference, rounds); });
    part("two models", [&] { test_two_models(dir, model, reference); });
    return finish("laya_model_reranker_test");
}
