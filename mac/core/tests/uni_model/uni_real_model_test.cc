// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// 高级模型 with the real model and the patched llama-server, on Metal and on the processor. Both come from the
// environment (README.md); without them the test is skipped (exit code 77). Prints times and memory; checks only
// what must hold on any Mac.
//
//   ZHIYI_UNI_MODEL_DIR   the folder with uni.json
//   ZHIYI_LLAMA_SERVER    the llama-server of scripts/llama_server_pos
//   mac_core_uni_real_model_test [metal|cpu]

#include <libproc.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <map>

#include <cxxime/data_path.h>

#include "uni_test_support.h"

namespace uni = cxxime::uni;
using namespace uni_test;
using uni::Lora;
using uni::Status;

namespace {

constexpr int kTimeoutMs = 60000;
constexpr int kThreads = 4;

double ms_since(Clock::time_point since) { return std::chrono::duration<double, std::milli>(Clock::now() - since).count(); }

double median(std::vector<double> values) {
    if (values.empty()) return 0;
    std::sort(values.begin(), values.end());
    return values[values.size() / 2];
}

// The memory of the only child process, as Activity Monitor counts it, and with the mapped model file.
std::pair<int, int> child_megabytes() {
    pid_t children[8] = {};
    if (proc_listchildpids(getpid(), children, sizeof(children)) < 1) return {};
    rusage_info_v2 usage = {};
    if (proc_pid_rusage(children[0], RUSAGE_INFO_V2, reinterpret_cast<rusage_info_t*>(&usage)) != 0) return {};
    return {static_cast<int>(usage.ri_phys_footprint >> 20), static_cast<int>(usage.ri_resident_size >> 20)};
}

struct Page {
    Lora lora;
    std::string before, input;
    std::vector<std::string> candidates;  // the first must win, the last must not come close
};

const std::vector<Page>& pages() {
    static const std::vector<Page> all = {
        {Lora::kChoice, "周末我们带孩子去", "gong yuan", {"公园", "公元", "工院", "公猿"}},
        {Lora::kChoice, "这家银行的", "li lv", {"利率", "离率", "理率"}},
        {Lora::kPredict, "今天的天气", "", {"不错", "怎么样", "真", "桌子"}},
        {Lora::kPredict, "我们一起去吃", "", {"火锅", "午饭", "电脑"}},
    };
    return all;
}

uni::Prompt prompt_of(const char* tag, const std::string& before, const std::string& input) {
    uni::Prompt prompt;
    prompt.tag = tag;
    prompt.before = before;
    prompt.input = input;
    return prompt;
}

uni::Scores score(const uni::Model& model, const Page& page) {
    const uni::Scores scores = model.score(page.lora, prompt_of(uni::kTagPinyin, page.before, page.input), page.candidates, kTimeoutMs);
    CHECK(scores.status == Status::kOk && scores.ln_p.size() == page.candidates.size());
    return scores;
}

double largest_difference(const std::vector<double>& a, const std::vector<double>& b) {
    if (a.size() != b.size()) return INFINITY;
    double most = 0;
    for (std::size_t i = 0; i < a.size(); ++i) most = (std::max)(most, std::fabs(a[i] - b[i]));
    return most;
}

std::vector<std::vector<double>> test_scores(const uni::Model& model) {
    std::vector<std::vector<double>> all;
    for (const Page& page : pages()) {
        const std::vector<double> ln_p = score(model, page).ln_p;
        for (const double one : ln_p) CHECK(std::isfinite(one) && one <= 1e-3);
        CHECK(!ln_p.empty() && std::max_element(ln_p.begin(), ln_p.end()) == ln_p.begin());
        CHECK(!ln_p.empty() && ln_p.back() < ln_p.front() - 5);
        all.push_back(ln_p);
    }
    // What cannot be scored does not cost the others theirs.
    std::string long_text;
    for (int i = 0; i < 400; ++i) long_text += "字";
    const uni::Scores odd = model.score(Lora::kChoice, prompt_of(uni::kTagPinyin, "", "gong yuan"),
                                        {"", "公园", long_text, "😀", "<|endoftext|>"}, kTimeoutMs);
    CHECK(odd.status == Status::kOk && odd.ln_p.size() == 5);
    if (odd.ln_p.size() == 5) {
        CHECK(std::isinf(odd.ln_p[0]) && std::isfinite(odd.ln_p[1]) && std::isinf(odd.ln_p[2]));
        CHECK(std::isfinite(odd.ln_p[3]) && std::isfinite(odd.ln_p[4]));
    }
    return all;
}

// The LoRAs take turns: every answer is that of its own LoRA, and a change costs little.
void test_taking_turns(const uni::Model& model, const std::vector<std::vector<double>>& expected) {
    std::vector<double> same, turns;
    double most = 0;
    for (int i = 0; i < 20; ++i) {
        const auto since = Clock::now();
        most = (std::max)(most, largest_difference(score(model, pages()[i % 2]).ln_p, expected[i % 2]));
        same.push_back(ms_since(since));
    }
    for (int i = 0; i < 40; ++i) {
        const std::size_t at = static_cast<std::size_t>(i % 4 < 2 ? i % 2 * 2 : 1 + i % 2 * 2);  // choice, predict, choice ...
        const auto since = Clock::now();
        most = (std::max)(most, largest_difference(score(model, pages()[at]).ln_p, expected[at]));
        turns.push_back(ms_since(since));
    }
    std::printf("  a page: one LoRA %.1f ms, taking turns %.1f ms; scores differ by at most %.4f\n", median(same), median(turns), most);
    CHECK(most < 0.25);

    // While another LoRA writes.
    std::thread writer([&] {
        const uni::Written written = model.write(Lora::kCompose, 0, prompt_of(uni::kTagPinyin, "", "wo men ming tian qu gong yuan wan"), 40, kTimeoutMs);
        CHECK(written.status == Status::kOk);
        CHECK(written.text == "我们明天去公园玩");
    });
    for (int i = 0; i < 12; ++i) CHECK(largest_difference(score(model, pages()[i % 4]).ln_p, expected[i % 4]) < 0.25);
    writer.join();
}

void test_writing(const uni::Model& model) {
    const uni::Prompt convert = prompt_of(uni::kTagPinyin, "", "wo zheng zai check PR de status");
    const uni::Written written = model.write(Lora::kCompose, 0, convert, 40, kTimeoutMs);
    CHECK(written.status == Status::kOk && written.ended);
    CHECK(written.text == "我正在 check PR 的 status");
    std::string joined;
    for (const uni::Token& token : written.tokens) {
        joined += token.text;
        CHECK(token.probability > 0 && token.probability <= 1.0001f);
    }
    CHECK(joined == written.text);

    // 改错 copies most of its input: guessed ahead.
    const std::string wrong = "我昨天去超市买了一些水果，然后回家做饭，在做饭的时后我发现忘记买盐了，所以又去了一趟超市，回来的时候以经很晚了。";
    const std::string right = "我昨天去超市买了一些水果，然后回家做饭，在做饭的时候我发现忘记买盐了，所以又去了一趟超市，回来的时候已经很晚了。";
    const auto since = Clock::now();
    const uni::Written corrected = model.write(Lora::kCorrect, 0, prompt_of(uni::kTagCorrectHans, "", wrong), 200, kTimeoutMs);
    std::printf("  correct 58 characters: %.0f ms\n", ms_since(since));
    CHECK(corrected.status == Status::kOk && corrected.ended);
    CHECK(corrected.text == right);

    // Both slots of correct at once, with the longest prompts there are.
    std::string text;
    while (text.size() < 3 * 600) text += "今天的天气很好，我们一起去公园里走一走。";
    uni::Prompt longest = prompt_of(uni::kTagCorrectHans, text, text);
    longest.after = text;
    longest.recalled.assign(10, text);
    longest.words.assign(10, "输入法");
    std::vector<std::thread> threads;
    for (int slot : {0, 1}) {
        threads.emplace_back([&, slot] { CHECK(model.write(Lora::kCorrect, slot, longest, 30, kTimeoutMs).status == Status::kOk); });
    }
    for (std::thread& thread : threads) thread.join();
}

// Cancelled while it writes: the server stops, and the same slot answers the next request soon.
void test_cancel(const uni::Model& model) {
    std::string text;
    for (int i = 0; i < 12; ++i) text += "第" + std::to_string(i * 37) + "天的天汽很好，我门一起去公园里走一走。";
    const uni::Prompt prompt = prompt_of(uni::kTagCorrectHans, "", text);
    const uni::Prompt next = prompt_of(uni::kTagCorrectHans, "", "你好马？");
    auto since = Clock::now();
    CHECK(model.write(Lora::kCorrect, 0, prompt, 400, kTimeoutMs).status == Status::kOk);
    const double whole = ms_since(since);
    CHECK(model.write(Lora::kCorrect, 0, next, 20, kTimeoutMs).status == Status::kOk);
    since = Clock::now();
    CHECK(model.write(Lora::kCorrect, 0, next, 20, kTimeoutMs).status == Status::kOk);
    const double alone = ms_since(since);

    std::atomic<bool> cancel{false};
    Clock::time_point cancelled_at;
    std::thread canceller([&] {
        std::this_thread::sleep_for(std::chrono::duration<double, std::milli>(whole / 3));
        cancelled_at = Clock::now();
        cancel = true;
    });
    const uni::Written cut = model.write(Lora::kCorrect, 0, prompt, 400, kTimeoutMs, &cancel);
    const auto returned_at = Clock::now();
    canceller.join();
    const double after = std::chrono::duration<double, std::milli>(returned_at - cancelled_at).count();
    CHECK(cut.status == Status::kCancelled);
    CHECK(model.write(Lora::kCorrect, 0, next, 20, kTimeoutMs).status == Status::kOk);
    std::printf("  a write of %.0f ms cancelled after a third: back in %.0f ms; the slot's next answer %.0f ms after the cancel (%.0f alone)\n",
                whole, after, ms_since(cancelled_at), alone);
    CHECK(after < 200);
}

void test_reading_ahead(const uni::Model& model) {
    std::string text;
    while (text.size() < 3 * 600) text += "他说明年春天要搬到南方的一个小城市去住。";
    const uni::Prompt prompt = prompt_of(uni::kTagPinyin, text, "gong yuan");
    const auto timed = [&](const uni::Prompt& asked) {
        const auto since = Clock::now();
        CHECK(model.score(Lora::kChoice, asked, {"公园", "公元"}, kTimeoutMs).status == Status::kOk);
        return ms_since(since);
    };
    const uni::Prompt other = prompt_of(uni::kTagWubi, "", "a");
    timed(other);
    const double cold = timed(prompt);
    timed(other);
    CHECK(model.read(Lora::kChoice, uni::prompt_start(prompt), kTimeoutMs) == Status::kOk);
    const double read = timed(prompt);
    std::printf("  a page after 512 characters: %.0f ms, %.0f ms when they were read ahead\n", cold, read);
    CHECK(read < cold);
}

}  // namespace

int main(int argc, char** argv) {
    const char* folder = std::getenv("ZHIYI_UNI_MODEL_DIR");
    const char* server = std::getenv("ZHIYI_LLAMA_SERVER");
    if (!folder || !*folder || !server || !*server) {
        std::printf("skipped: ZHIYI_UNI_MODEL_DIR (the folder with uni.json) and ZHIYI_LLAMA_SERVER are not set\n");
        return 77;
    }
    test_support::start_watchdog(1100, "mac_core_uni_real_model_test");
    const std::string root = fs::absolute(folder).string();
    uni::set_places_for_testing(root.back() == '/' ? root : root + "/", fs::absolute(server).string());
    cxxime::set_data_dir(ZHIYI_SOURCE_DATA_DIR);
    uni::InstalledModel installed;
    if (!uni::find_installed(false, &installed) || installed.loras.size() != 5) {
        std::printf("FAILED: no base with the five LoRAs in %s, or no program %s\n", folder, server);
        return 1;
    }

    std::map<std::string, std::vector<std::vector<double>>> scores;
    for (const char* device : {"metal", "cpu"}) {
        if (argc > 1 && std::string(argv[1]) != device) continue;
        uni::Model model;
        std::string error;
        const auto since = Clock::now();
        if (!model.start(installed, {device, kThreads}, &error)) {
            std::printf("FAILED: %s: %s\n", device, error.c_str());
            return 1;
        }
        std::printf("%s: ready in %.0f ms, %d MB (%d MB resident)\n", device, ms_since(since), child_megabytes().first, child_megabytes().second);
        scores[device] = test_scores(model);
        test_taking_turns(model, scores[device]);
        test_writing(model);
        test_cancel(model);
        test_reading_ahead(model);
        const int conversion = model.time_conversion();
        std::printf("  time_conversion: %d ms\n", conversion);
        CHECK(conversion > 0);
        CHECK(model.running() && !model.crashed());
        std::printf("  at the end: %d MB (%d MB resident)\n", child_megabytes().first, child_megabytes().second);
        model.stop();
        CHECK(no_children());
        std::fflush(stdout);
    }
    if (scores.size() == 2) {
        double most = 0;
        for (std::size_t i = 0; i < pages().size(); ++i) {
            // Only what matters for the order: a candidate at e^-20 may differ more.
            for (std::size_t c = 0; c < pages()[i].candidates.size(); ++c) {
                const double metal = scores["metal"][i][c], cpu = scores["cpu"][i][c];
                most = (std::max)(most, std::fabs(metal - cpu));
                CHECK(std::fabs(metal - cpu) < (metal > -10 ? 0.5 : 2.0));
            }
        }
        std::printf("metal and cpu differ by at most %.3f\n", most);
    }
    if (test_support::failures() > 0) {
        std::printf("%d check(s) failed\n", static_cast<int>(test_support::failures()));
        return 1;
    }
    std::printf("ok\n");
    return 0;
}
