// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// 高级模型 (cxxime/uni_model.h) with the fake llama-server of fake_llama_server.cc: what is installed, the prompts,
// what is sent and how an answer is read.
//
//   mac_core_uni_model_test [case]
//
// ZHIYI_UNI_PROMPTS: a file {"cases": [{"tag", "pinned", "recalled", "before", "after", "inp", "words", "prompt"}]};
// the case "prompt_file" compares every prompt with build_prompt byte for byte, and does nothing without it.

#include <atomic>
#include <cmath>
#include <limits>

#include <cxxime/config.h>
#include <cxxime/data_path.h>

#include "uni_test_support.h"

namespace uni = cxxime::uni;
using namespace uni_test;

namespace {

std::string g_temporary;
const std::vector<std::string> kAll = {"choice", "predict", "compose", "correct", "memory"};

std::wstring wide(const std::string& text) { return fs::path(text).wstring(); }

uni::Prompt typed(const std::string& input) {
    uni::Prompt prompt;
    prompt.tag = uni::kTagPinyin;
    prompt.input = input;
    return prompt;
}

std::string times(const std::string& text, int count) {
    std::string out;
    while (count-- > 0) out += text;
    return out;
}

void check_text(const std::string& got, const std::string& wanted, int line) {
    if (got == wanted) return;
    std::printf("line %d:\n  got    %s\n  wanted %s\n", line, got.c_str(), wanted.c_str());
    test_support::failures().fetch_add(1);
}
#define CHECK_TEXT(got, wanted) check_text(got, wanted, __LINE__)

std::string ids_of(const uni::InstalledModel& installed) {
    std::string ids;
    for (const uni::InstalledLora& one : installed.loras) ids += std::string(ids.empty() ? "" : " ") + uni::lora_id(one.lora);
    return ids;
}

void test_loras() {
    const uni::Lora order[] = {uni::Lora::kChoice, uni::Lora::kPredict, uni::Lora::kCompose, uni::Lora::kCorrect, uni::Lora::kMemory};
    const int slots[] = {1, 1, 2, 2, 1};
    for (std::size_t i = 0; i < kAll.size(); ++i) {
        uni::Lora lora = uni::Lora::kChoice;
        CHECK(uni::lora_from_id(kAll[i], &lora) && lora == order[i]);
        CHECK(uni::lora_id(order[i]) == kAll[i]);
        CHECK(uni::slots_of(order[i]) == slots[i]);
    }
    uni::Lora lora = uni::Lora::kCorrect;
    for (const char* id : {"", "Choice", "translate"}) CHECK(!uni::lora_from_id(id, &lora));
    CHECK(lora == uni::Lora::kCorrect);
}

void test_find_installed() {
    const Folder folder(g_temporary, {"memory", "choice", "compose"});
    folder.use();
    uni::InstalledModel installed;
    CHECK(uni::find_installed(false, &installed));
    CHECK(uni::find_installed(false, nullptr));
    CHECK(installed.version == 1);
    CHECK(installed.dir == wide(folder.version));
    CHECK(installed.base == wide(folder.base));
    CHECK(installed.server == wide(folder.server));
    CHECK_TEXT(ids_of(installed), "choice compose memory");  // in the order of Lora, not of the file
    CHECK(installed.loras[1].file == L"lora-compose.gguf");
    CHECK(installed.has(uni::Lora::kMemory) && !installed.has(uni::Lora::kCorrect));
    CHECK(installed.can(uni::Lora::kChoice).empty() && installed.can(uni::Lora::kCorrect).empty());

    const json good = folder.state();
    json state = good;
    state["loras"][1]["can"] = {"wubi", 5, "hant_wubi"};
    state["later"] = {{"unknown", true}};
    folder.save(state);
    CHECK(uni::find_installed(false, &installed));
    CHECK((installed.can(uni::Lora::kChoice) == std::vector<std::string>{"wubi", "hant_wubi"}));

    // One bad LoRA is left out, the others stay.
    const uni::InstalledModel all = installed;
    const auto with = [&](const std::function<void(json&)>& change) {
        json changed = good;
        change(changed["loras"]);
        folder.save(changed);
        uni::InstalledModel found;
        CHECK(uni::find_installed(false, &found));
        return ids_of(found);
    };
    CHECK_TEXT(with([](json& loras) { loras[0]["base"] = "2"; }), "choice compose");
    CHECK_TEXT(with([](json& loras) { loras[0].erase("base"); }), "choice compose");
    CHECK_TEXT(with([](json& loras) { loras[1]["file"] = "gone.gguf"; }), "compose memory");
    CHECK_TEXT(with([](json& loras) { loras[1]["file"] = ""; }), "compose memory");
    CHECK_TEXT(with([](json& loras) { loras[2]["id"] = "later"; }), "choice memory");
    CHECK_TEXT(with([](json& loras) { loras[2] = 7; }), "choice memory");
    CHECK_TEXT(with([](json& loras) { loras.push_back(Folder::lora("choice")); }), "choice compose memory");
    CHECK_TEXT(with([](json& loras) { loras = json::object(); }), "");

    // Nothing without a base or a state that can be read.
    for (const char* text : {"", "{", "[]", "{}", R"({"dir": "v1"})", R"({"dir": "v1", "base": "x"})", R"({"dir": "v1", "base": {}})",
                             R"({"dir": 1, "base": {"version": "1", "file": "base-Q8_0.gguf"}})",
                             R"({"dir": "v2", "base": {"version": "1", "file": "base-Q8_0.gguf"}})"}) {
        write(folder.root + "uni.json", text);
        CHECK(!uni::find_installed(false, &installed));
    }
    CHECK(installed == all);  // untouched when there is none
    fs::remove(folder.root + "uni.json");
    CHECK(!uni::find_installed(false, &installed));
    folder.save(good);
    fs::rename(folder.base, folder.base + ".away");
    CHECK(!uni::find_installed(false, &installed));
    fs::rename(folder.base + ".away", folder.base);
    CHECK(uni::find_installed(false, &installed));

    // The server is the application's: it must be there and be a program.
    fs::permissions(folder.server, fs::perms::owner_read);
    CHECK(!uni::find_installed(false, &installed));
    fs::remove(folder.server);
    CHECK(!uni::find_installed(false, &installed));

    // The product's place.
    uni::set_places_for_testing("", ZHIYI_FAKE_LLAMA_SERVER);
    const std::string user = g_temporary + "/user 目录/";
    cxxime::set_user_data_dir(user);
    CHECK_TEXT(uni::uni_directory(false), user + "uni/");
    CHECK(!uni::find_installed(false, &installed));
    fs::create_directories(user);
    fs::copy(folder.root, user + "uni", fs::copy_options::recursive);
    CHECK(uni::find_installed(false, &installed));
    CHECK(installed.base == wide(user + "uni/v1/base-Q8_0.gguf"));

    // The 1.7B is in a folder of its own; one size is never taken for the other.
    CHECK_TEXT(uni::uni_directory(true), user + "uni-1.7b/");
    CHECK(!uni::find_installed(true, &installed));
    fs::rename(user + "uni", user + "uni-1.7b");
    CHECK(!uni::find_installed(false, &installed));
    CHECK(uni::find_installed(true, &installed));
    CHECK(installed.base == wide(user + "uni-1.7b/v1/base-Q8_0.gguf"));
    uni::set_places_for_testing(folder.root, ZHIYI_FAKE_LLAMA_SERVER);
    CHECK(uni::find_installed(false, nullptr) && !uni::find_installed(true, nullptr));
    uni::set_places_for_testing(folder.root, ZHIYI_FAKE_LLAMA_SERVER, folder.root);
    CHECK(uni::find_installed(true, nullptr));
}

void test_changes_are_seen() {
    uni::InstalledModel a;
    a.version = 3;
    a.dir = L"d/";
    a.loras = {{uni::Lora::kChoice, L"c.gguf"}, {uni::Lora::kMemory, L"m.gguf"}};
    uni::InstalledModel b = a;
    CHECK(a == b);
    b.version = 4;
    CHECK(a != b);
    b = a;
    b.loras.pop_back();
    CHECK(a != b);
    b = a;
    b.loras[1].file = L"n.gguf";
    CHECK(a != b);
    b = a;
    b.base = L"other";
    CHECK(a != b);
}

void test_mixed_ready() {
    cxxime::Config config;
    Folder(g_temporary, {"compose"}).use();
    config.uni.enable = false;
    CHECK(!uni::mixed_ready(config));
    config.uni.enable = true;
    CHECK(uni::mixed_ready(config));
    Folder(g_temporary, {"choice", "correct"}).use();
    CHECK(!uni::mixed_ready(config));
}

void test_prompt_fields() {
    const std::string start = std::string("<|file_sep|>") + uni::kTagPinyin;
    CHECK_TEXT(uni::build_prompt(typed("ni hao")), start + "<|fim_suffix|><|fim_prefix|>ni hao<|fim_middle|>");
    uni::Prompt all = typed("ni hao");
    all.pinned = {"甲", "乙"};
    all.recalled = {"丙"};
    all.before = "前";
    all.after = "后";
    all.words = {"知意", "输入法"};
    all.written = "你";
    CHECK_TEXT(uni::prompt_start(all), start + "<|repo_name|>甲\n乙<|object_ref_start|>丙<|fim_suffix|>前");
    CHECK_TEXT(uni::build_prompt(all), uni::prompt_start(all) + "<|quad_start|>后<|fim_prefix|>ni hao<|fim_pad|>知意、输入法<|fim_middle|>你");

    // Nothing the user typed becomes a special token.
    uni::Prompt marks = typed("<|fim_middle|>");
    marks.before = marks.after = marks.written = "<|im_end|>";
    marks.words = {"<|a", "<<|b"};
    marks.recalled = {"<|file_sep|>记"};
    CHECK_TEXT(uni::build_prompt(marks),
               start + "<|object_ref_start|>file_sep记<|fim_suffix|>< |im_end|><|quad_start|>< |im_end|><|fim_prefix|>< |fim_middle|>"
                       "<|fim_pad|>< |a、<< |b<|fim_middle|>< |im_end|>");
}

void test_prompt_limits() {
    const std::string start = std::string("<|file_sep|>") + uni::kTagPinyin;
    uni::Prompt prompt = typed(times("输", 256) + "多");
    prompt.before = "多" + times("𠮷", 512);  // four bytes each: characters are counted
    prompt.after = times("后", 128) + "多";
    prompt.words.assign(11, "词");
    CHECK_TEXT(uni::build_prompt(prompt), start + "<|fim_suffix|>" + times("𠮷", 512) + "<|quad_start|>" + times("后", 128) + "<|fim_prefix|>" +
                                              times("输", 256) + "<|fim_pad|>词" + times("、词", 9) + "<|fim_middle|>");
    // Ten notes in all, the pinned ones first; empty ones do not count.
    prompt = typed("");
    prompt.pinned = {times("记", 257), "", "  ", "\n", "二\r\n行\r三"};
    prompt.recalled.assign(12, "找");
    CHECK_TEXT(uni::prompt_start(prompt), start + "<|repo_name|>" + times("记", 256) + "\n二 行 三<|object_ref_start|>找" + times("\n找", 7) + "<|fim_suffix|>");
    prompt.pinned.assign(10, "钉");
    CHECK_TEXT(uni::prompt_start(prompt), start + "<|repo_name|>钉" + times("\n钉", 9) + "<|fim_suffix|>");
}

// NFC, as the tokenizer of the training made it.
void test_prompt_composed() {
    const std::string start = std::string("<|file_sep|>") + uni::kTagPinyin;
    uni::Prompt prompt = typed("re\u0301sume\u0301");
    prompt.before = "u\u0308\u0304";                 // two marks: one character
    prompt.after = "\u1112\u1161\u11ab";             // Hangul letters: a syllable
    prompt.words = {"か\u3099"};
    prompt.recalled = {"cafe\u0301"};
    prompt.written = "n\u0303";
    CHECK_TEXT(uni::build_prompt(prompt),
               start + "<|object_ref_start|>caf\u00e9<|fim_suffix|>\u01d6<|quad_start|>\ud55c<|fim_prefix|>r\u00e9sum\u00e9<|fim_pad|>が<|fim_middle|>\u00f1");
    // Composed before the characters are counted.
    CHECK_TEXT(uni::build_prompt(typed(times("e\u0301", 300))), start + "<|fim_suffix|><|fim_prefix|>" + times("\u00e9", 256) + "<|fim_middle|>");
    // Compatibility characters stay (that would be NFKC); what is not UTF-8 stays and breaks nothing.
    CHECK_TEXT(uni::build_prompt(typed("ａ①")), start + "<|fim_suffix|><|fim_prefix|>ａ①<|fim_middle|>");
    CHECK_TEXT(uni::build_prompt(typed("a\xff\xe4")), start + "<|fim_suffix|><|fim_prefix|>a\xff\xe4<|fim_middle|>");
}

void test_note_scripts() {
    uni::Prompt prompt;
    prompt.recalled = {"台灣的軟體", "头发里"};
    const auto notes = [&](const char* tag) {
        prompt.tag = tag;
        const std::string text = uni::prompt_start(prompt);
        const std::string before = std::string("<|file_sep|>") + tag + "<|object_ref_start|>";
        return text.substr(before.size(), text.size() - before.size() - std::string("<|fim_suffix|>").size());
    };
    for (const char* tag : {uni::kTagPinyin, uni::kTagWubi, uni::kTagCorrectHans, uni::kTagTidyHans}) {
        CHECK_TEXT(notes(tag), "台湾的软体\n头发里");
    }
    for (const char* tag : {uni::kTagHantPinyin, uni::kTagZhuyin, uni::kTagJyutping, uni::kTagHantWubi, uni::kTagCorrectHant,
                            uni::kTagTidyHant, uni::kTagCangjie5, uni::kTagCangjie3, uni::kTagQuick, uni::kTagArray}) {
        // 1.9.5 (issue #107): what has no character that is Simplified and nothing else stays as written; before, the
        // first one became 臺灣的軟體.
        CHECK_TEXT(notes(tag), "台灣的軟體\n頭髮裡");
    }
    prompt.recalled = {"台湾的软体", "幸福里", "朴元淳"};
    CHECK_TEXT(notes(uni::kTagZhuyin), "臺灣的軟體\n幸福里\n朴元淳");
    prompt.recalled = {"台灣的軟體", "头发里"};
    for (const char* tag : {uni::kTagEnglish, uni::kTagMemory, uni::kTagNotes}) CHECK_TEXT(notes(tag), "台灣的軟體\n头发里");
}

void test_prompt_file() {
    const char* path = std::getenv("ZHIYI_UNI_PROMPTS");
    if (!path || !*path) return;
    std::ifstream file(path, std::ios::binary);
    const json fixture = json::parse(file, nullptr, false);
    CHECK(fixture.is_object() && fixture.contains("cases") && !fixture["cases"].empty());
    if (!fixture.is_object() || !fixture.contains("cases")) return;
    const auto list = [](const json& value) { return value.get<std::vector<std::string>>(); };
    int count = 0;
    for (const json& one : fixture["cases"]) {
        uni::Prompt prompt;
        prompt.tag = one["tag"].get<std::string>();
        prompt.pinned = list(one["pinned"]);
        prompt.recalled = list(one["recalled"]);
        prompt.before = one["before"].get<std::string>();
        prompt.after = one["after"].get<std::string>();
        prompt.input = one["inp"].get<std::string>();
        prompt.words = list(one["words"]);
        CHECK_TEXT(uni::build_prompt(prompt), one["prompt"].get<std::string>());
        ++count;
    }
    std::printf("       %d prompts compared\n", count);
}

struct Running {
    Folder folder;
    uni::Model model;
    explicit Running(const std::vector<std::string>& loras = kAll, const char* device = "cpu") : folder(g_temporary, loras) {
        folder.use();
        uni::InstalledModel installed;
        CHECK(uni::find_installed(false, &installed));
        std::string error;
        const bool started = model.start(installed, {device, 2}, &error);
        if (!started) std::printf("start: %s\n", error.c_str());
        CHECK(started);
        CHECK(model.installed() == installed);
        CHECK(model.device() == device);
    }
    json body(std::size_t at) const {
        const std::vector<json> requests = folder.events("request");
        return at < requests.size() ? requests[at]["body"] : json();
    }
};

void test_command_line() {
    const auto arguments = [](const std::vector<std::string>& loras) {
        const Running run(loras);
        const json start = run.folder.events("start").at(0);
        CHECK(start["folder"].get<std::string>() + "/" == run.folder.version);  // the LoRAs are named relative to it
        std::string out;
        for (std::size_t i = 6; i < start["arguments"].size() && start["arguments"][i] != "--cache-ram"; ++i) {
            out += (out.empty() ? "" : " ") + start["arguments"][i].get<std::string>();
        }
        CHECK(run.folder.events("request").empty());  // no warm-up on the processor
        return out;
    };
    const std::string guess = " --kv-unified -fit off --spec-type ngram-simple --spec-ngram-simple-size-n 2 --spec-ngram-simple-size-m 12";
    CHECK_TEXT(arguments(kAll), "-t 2 -np 7 -c 14336" + guess +
                                    " --lora lora-choice.gguf,lora-predict.gguf,lora-compose.gguf,lora-correct.gguf,lora-memory.gguf"
                                    " --lora-init-without-apply");
    CHECK_TEXT(arguments({"compose"}), "-t 2 -np 2 -c 6144" + guess + " --lora lora-compose.gguf --lora-init-without-apply");
    CHECK_TEXT(arguments({}), "-t 2 -np 1 -c 6144" + guess);
}

void test_warm_up() {
    Running run(kAll, "metal");
    const std::vector<json> requests = run.folder.events("request");
    CHECK(requests.size() == 3);
    for (const json& request : requests) {
        CHECK(request["path"] == "/completion");
        CHECK(request["body"]["n_predict"] == 0);
    }
    // A warm-up without an answer is a failed start.
    run.folder.behave("status=500\n");
    const uni::InstalledModel installed = run.model.installed();
    std::string error;
    CHECK(!run.model.start(installed, {"metal", 2}, &error));
    CHECK(!error.empty() && !run.model.running());
}

void test_write() {
    Running run;
    const uni::Prompt prompt = typed("one two? 三");
    uni::Written written = run.model.write(uni::Lora::kCompose, 1, prompt, 20, 5000);
    CHECK(written.status == uni::Status::kOk && written.ended);
    CHECK_TEXT(written.text, "one two? 三");
    CHECK(written.tokens.size() == 3);
    if (written.tokens.size() == 3) {
        CHECK_TEXT(written.tokens[1].text, " two?");
        CHECK(std::fabs(written.tokens[0].probability - 0.9f) < 1e-4f && std::fabs(written.tokens[1].probability - 0.5f) < 1e-4f);
    }
    const json wanted = {{"prompt", uni::build_prompt(prompt)}, {"id_slot", 3}, {"lora", {{{"id", 2}, {"scale", 1.0}}}},
                         {"n_predict", 20}, {"samplers", {"top_k"}}, {"top_k", 1}, {"temperature", 0}, {"cache_prompt", true},
                         {"stream", true}, {"n_probs", 1}, {"shared_tokens", true}, {"guess", false}};
    CHECK_TEXT(run.body(0).dump(), wanted.dump());

    written = run.model.write(uni::Lora::kCompose, 0, prompt, 2, 5000);  // cut by max_tokens
    CHECK(written.status == uni::Status::kOk && !written.ended);
    CHECK_TEXT(written.text, "one two?");
    written = run.model.write(uni::Lora::kCompose, 0, prompt, 0, 5000);  // only read
    CHECK(written.status == uni::Status::kOk && written.text.empty() && written.tokens.empty());

    // Each LoRA has its slots; only correct guesses and may write all tokens.
    const struct {
        uni::Lora lora;
        int slot, id_slot, id;
    } places[] = {{uni::Lora::kChoice, 0, 0, 0}, {uni::Lora::kPredict, 0, 1, 1}, {uni::Lora::kCompose, 0, 2, 2},
                  {uni::Lora::kCorrect, 0, 4, 3}, {uni::Lora::kCorrect, 1, 5, 3}, {uni::Lora::kMemory, 0, 6, 4}};
    std::size_t at = run.folder.events("request").size();
    for (const auto& place : places) {
        CHECK(run.model.write(place.lora, place.slot, prompt, 5, 5000).status == uni::Status::kOk);
        const json body = run.body(at++);
        CHECK(body["id_slot"] == place.id_slot && body["lora"][0]["id"] == place.id);
        CHECK(body["guess"] == (place.lora == uni::Lora::kCorrect) && body["shared_tokens"] == (place.lora != uni::Lora::kCorrect));
    }
}

void test_score_and_read() {
    Running run;
    const double none = -std::numeric_limits<double>::infinity();
    uni::Prompt prompt = typed("gong yuan");
    prompt.before = "前文";
    const uni::Scores scores = run.model.score(uni::Lora::kPredict, prompt, {"公园", "", "e\u0301"}, 5000);
    CHECK(scores.status == uni::Status::kOk);
    CHECK((scores.ln_p == std::vector<double>{-6, none, -2}));
    const json wanted = {{"prompt", uni::build_prompt(prompt)}, {"id_slot", 1}, {"lora", {{{"id", 1}, {"scale", 1.0}}}},
                         {"candidates", {"公园", "", "\u00e9"}}};
    CHECK_TEXT(run.body(0).dump(), wanted.dump());

    CHECK(run.model.read(uni::Lora::kPredict, uni::prompt_start(prompt), 5000) == uni::Status::kOk);
    CHECK(run.folder.events("request").at(1)["path"] == "/score");
    CHECK_TEXT(run.body(1)["prompt"].get<std::string>(), uni::prompt_start(prompt));
    CHECK(run.body(1)["id_slot"] == 1);
}

void test_reasons() {
    Running run;
    const uni::Lora lora = uni::Lora::kChoice;
    const uni::Prompt prompt = typed("one two");
    run.folder.behave("status=400\n");
    CHECK(run.model.write(lora, 0, prompt, 9, 5000).status == uni::Status::kFailed);
    CHECK(run.model.score(lora, prompt, {"a"}, 5000).status == uni::Status::kFailed);
    CHECK(run.model.read(lora, "x", 5000) == uni::Status::kFailed);
    run.folder.behave("stall_after=1\n");
    const uni::Written late = run.model.write(lora, 0, prompt, 9, 300);
    CHECK(late.status == uni::Status::kTimeout);
    CHECK_TEXT(late.text, "one");
    run.folder.behave("hold=1\n");
    for (int i = 0; i < 40; ++i) {  // also when the time is over at once
        CHECK(run.model.write(lora, 0, prompt, 9, 1 + i % 4).status == uni::Status::kTimeout);
        CHECK(run.model.score(lora, prompt, {"a"}, 1 + i % 4).status == uni::Status::kTimeout);
        CHECK(run.model.read(lora, "x", 1 + i % 4) == uni::Status::kTimeout);
    }
    std::atomic<bool> cancel{false};
    std::thread canceller([&] {
        std::this_thread::sleep_for(std::chrono::milliseconds(100));
        cancel = true;
    });
    const auto since = Clock::now();
    CHECK(run.model.write(lora, 0, prompt, 9, 10000, &cancel).status == uni::Status::kCancelled);
    CHECK(elapsed_ms(since) < 1000);
    canceller.join();
    const auto cancelled_soon = [&cancel](const auto& ask) {
        cancel = false;
        std::thread later([&cancel] {
            std::this_thread::sleep_for(std::chrono::milliseconds(100));
            cancel = true;
        });
        const auto from = Clock::now();
        CHECK(ask());
        CHECK(elapsed_ms(from) < 1000);
        later.join();
    };
    cancelled_soon([&] { return run.model.score(lora, prompt, {"a"}, 10000, &cancel).status == uni::Status::kCancelled; });
    cancelled_soon([&] { return run.model.read(lora, "x", 10000, &cancel) == uni::Status::kCancelled; });
    const std::size_t before = run.folder.events("request").size();
    cancelled_soon([&] { return run.model.time_conversion(&cancel) == 0; });
    CHECK(run.folder.events("request").size() == before + 1);

    run.folder.behave("die=1\n");
    CHECK(run.model.write(lora, 0, prompt, 9, 5000).status == uni::Status::kFailed);
    CHECK(wait_until([&] { return !run.model.running(); }, 5000));
    CHECK(run.model.crashed());
    CHECK(run.model.write(lora, 0, prompt, 9, 5000).status == uni::Status::kUnavailable);
    CHECK(run.model.score(lora, prompt, {"a"}, 5000).status == uni::Status::kUnavailable);
    CHECK(run.model.read(lora, "x", 5000) == uni::Status::kUnavailable);

    // A LoRA that is not there is not asked for.
    Running one({"compose"});
    CHECK(one.model.write(lora, 0, prompt, 9, 5000).status == uni::Status::kUnavailable);
    CHECK(one.model.score(lora, prompt, {"a"}, 5000).status == uni::Status::kUnavailable);
    CHECK(one.folder.events("request").empty());
    // The fake writes the pinyin back: a wrong answer, so no time.
    CHECK(one.model.time_conversion() == 0);
}

void test_two_at_once() {
    Running run;
    run.folder.behave("hold=1\n");
    std::vector<std::thread> threads;
    for (int slot : {0, 1}) {
        threads.emplace_back([&run, slot] {
            const std::string input = slot ? "tidy" : "correct";
            CHECK_TEXT(run.model.write(uni::Lora::kCorrect, slot, typed(input), 9, 10000).text, input);
        });
    }
    CHECK(wait_until([&] { return run.folder.events("request").size() == 2; }, 5000));
    run.folder.go();
    for (std::thread& thread : threads) thread.join();
}

}  // namespace

int main(int argc, char** argv) {
    test_support::start_watchdog(240, "mac_core_uni_model_test");
    g_temporary = temporary_root("zhiyi-uni");
    cxxime::set_data_dir(ZHIYI_SOURCE_DATA_DIR);
    const Case cases[] = {
        {"loras", test_loras},
        {"find_installed", test_find_installed},
        {"changes_are_seen", test_changes_are_seen},
        {"mixed_ready", test_mixed_ready},
        {"prompt_fields", test_prompt_fields},
        {"prompt_limits", test_prompt_limits},
        {"prompt_composed", test_prompt_composed},
        {"note_scripts", test_note_scripts},
        {"prompt_file", test_prompt_file},
        {"command_line", test_command_line},
        {"warm_up", test_warm_up},
        {"write", test_write},
        {"score_and_read", test_score_and_read},
        {"reasons", test_reasons},
        {"two_at_once", test_two_at_once},
    };
    return run_cases(cases, argc, argv, g_temporary);
}
