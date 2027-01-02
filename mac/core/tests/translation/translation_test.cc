// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The macOS offline translator (cxxime/machine_translation.h, server/src/machine_translator.h)
// against the fake llama-server (README.md).
//
//   mac_core_translation_test             everything below
//   mac_core_translation_test --fixtures  the prompts against a fixture file that is not part of
//                                         the repository (77, skipped, without it)
//   --helper-*                            run by the tests themselves as a parent to be killed

#include <arpa/inet.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <poll.h>
#include <spawn.h>
#include <sys/socket.h>

#include <atomic>
#include <cstring>
#include <mutex>

#include <cxxime/data_path.h>
#include <cxxime/machine_translation.h>

#include "machine_translator.h"
#include "translation_test_support.h"
#include "watchdog.h"

extern char** environ;

// A server that is slow to die (SIGKILL normally takes it at once): while a hold is on, this
// program's waitpid(WNOHANG) says that process has not exited yet.
std::atomic<pid_t> g_held_pid{0};
std::atomic<long long> g_held_until_ms{0};
std::atomic<int> g_held_polls{0};

long long steady_ms() {
    return std::chrono::duration_cast<std::chrono::milliseconds>(
               std::chrono::steady_clock::now().time_since_epoch())
        .count();
}

extern "C" pid_t waitpid(pid_t pid, int* status, int options) {
    using Real = pid_t (*)(pid_t, int*, int);
    static const Real real = reinterpret_cast<Real>(dlsym(RTLD_NEXT, "waitpid"));
    if (pid > 0 && pid == g_held_pid.load() && (options & WNOHANG) && steady_ms() < g_held_until_ms.load()) {
        ++g_held_polls;
        return 0;
    }
    return real(pid, status, options);
}

namespace mt = cxxime::mt;
using namespace translation_test;

namespace {

std::string g_root;     // with spaces and Chinese; ends in '/'
std::string g_program;  // the fake server, inside a made-up application
int g_cases = 0;

mt::Runtime runtime_for(const Installation& installation) {
    mt::Runtime runtime;
    runtime.server_program = g_program;
    runtime.translator_dir = installation.dir;
    return runtime;
}

Installation new_installation(const std::string& prompt = "zhiyi-mt-1") {
    const std::string root = g_root + "用户 data " + std::to_string(++g_cases) + "/Application Support/";
    return Installation(root, 8, prompt);
}

mt::InstalledModel installed_model(const Installation& installation) {
    mt::InstalledModel installed;
    CHECK(mt::find_installed(runtime_for(installation), &installed));
    return installed;
}

std::string argument_after(const json& arguments, const std::string& name) {
    for (std::size_t i = 0; i + 1 < arguments.size(); ++i) {
        if (arguments[i] == name) return arguments[i + 1].get<std::string>();
    }
    return "<absent>";
}

// ---- Paths and the installed model ----

void test_paths() {
    CHECK(mt::bundled_server_program("/Library/Input Methods/知意.app/Contents/MacOS/Zhiyi") ==
          "/Library/Input Methods/知意.app/Contents/Helpers/llama-server");
    CHECK(mt::bundled_server_program(
              "/Library/Input Methods/Z.app/Contents/Helpers/ZSettings.app/Contents/MacOS/ZSettings") ==
          "/Library/Input Methods/Z.app/Contents/Helpers/llama-server");
    CHECK(mt::bundled_server_program("/usr/local/bin/zhiyi-cli").empty());
    CHECK(mt::bundled_server_program("zhiyi").empty());
    // This test is not an application: the product's default finds no program.
    CHECK(mt::bundled_server_program(g_program).empty());

    const std::string user = g_root + "home 用户";
    cxxime::set_user_data_dir(user);
    CHECK(mt::translator_directory() == user + "/translator/");
    const Installation under_user(user + "/");
    CHECK(!mt::find_installed(nullptr));  // the model is there, an application with a server is not
    mt::Runtime runtime;
    runtime.server_program = g_program;  // the folder still the user's
    mt::InstalledModel installed;
    CHECK(mt::find_installed(runtime, &installed));
    CHECK(installed.model == under_user.model);
    CHECK(installed.dir == under_user.version_dir);
    CHECK(installed.server == g_program);
    CHECK(installed.version == 8u);
    CHECK(installed.prompt == mt::kStudentPrompt);

    const Installation installation = new_installation("");
    CHECK(installed_model(installation).prompt.empty());
    const std::string state = installation.dir + "translator.json";
    write(state, "{\"version\": \"8\", \"dir\": \"v8\", \"model\": \"nothing.gguf\"}");
    CHECK(!mt::find_installed(runtime_for(installation), nullptr));  // no such model
    write(state, "not json");
    CHECK(!mt::find_installed(runtime_for(installation), nullptr));
    write(state, "{\"dir\": 8, \"model\": \"a\"}");
    CHECK(!mt::find_installed(runtime_for(installation), nullptr));
    write(state, json({{"dir", "v8"}, {"model", "知意 model 8.gguf"}, {"prompt", "zhiyi-mt-9"}}).dump());
    CHECK(!mt::find_installed(runtime_for(installation), nullptr));
    write(state, json({{"version", "x"}, {"dir", "v8"}, {"model", "知意 model 8.gguf"}}).dump());
    CHECK(mt::find_installed(runtime_for(installation), &installed));  // no throw
    CHECK(installed.version == 0u);
    mt::Runtime not_executable = runtime_for(installation);
    not_executable.server_program = installation.model;
    CHECK(!mt::find_installed(not_executable, nullptr));
}

// ---- Starting: what the child is given ----

void test_start() {
    const Installation installation = new_installation();
    installation.behave("load_ms=300\n");
    // None of these may reach the child.
    const int file = open("/dev/null", O_RDONLY);
    int pipes[2] = {-1, -1};
    CHECK(pipe(pipes) == 0);
    const int listener = socket(AF_INET, SOCK_STREAM, 0);
    struct sigaction ignore = {}, old_term = {}, old_int = {};
    ignore.sa_handler = SIG_IGN;
    sigaction(SIGTERM, &ignore, &old_term);
    sigaction(SIGINT, &ignore, &old_int);
    sigset_t block, old_mask;
    sigemptyset(&block);
    sigaddset(&block, SIGUSR1);
    pthread_sigmask(SIG_BLOCK, &block, &old_mask);
    setenv("LLAMA_ARG_HOST", "0.0.0.0", 1);
    setenv("LLAMA_ARG_API_PREFIX", "/x", 1);
    setenv("ZHIYI_PARENT_PID", "1", 1);

    std::string first_key;
    {
        mt::LlamaServer server(runtime_for(installation));
        CHECK(!server.running());
        CHECK(server.process_id() == 0);
        std::string error;
        const auto since = Clock::now();
        CHECK(server.start(installed_model(installation), mt::kCpuDevice, &error));
        CHECK(elapsed_ms(since) >= 250);  // waited while the model "loaded" (503)
        CHECK(server.running());
        CHECK(server.device() == mt::kCpuDevice);
        const std::vector<json> starts = installation.events("start");
        CHECK(starts.size() == 1);
        if (!starts.empty()) {
            const json& start = starts[0];
            const json& arguments = start["arguments"];
            CHECK(start["pid"].get<int>() == server.process_id());
            CHECK(argument_after(arguments, "-m") == installation.model);  // spaces and Chinese
            CHECK(argument_after(arguments, "--device") == "none");
            CHECK(argument_after(arguments, "-ngl") == "0");
            CHECK(argument_after(arguments, "-t") != "<absent>");
            CHECK(argument_after(arguments, "-np") == "10");
            CHECK(argument_after(arguments, "-c") == "5120");
            CHECK(argument_after(arguments, "--cache-ram") == "0");
            CHECK(argument_after(arguments, "--host") == "127.0.0.1");
            const json& environment = start["environment"];
            CHECK(environment.value("ZHIYI_PARENT_PID", "") == std::to_string(getpid()));
            first_key = environment.value("LLAMA_API_KEY", "");
            CHECK(first_key.size() == 32);
            for (const auto& argument : arguments) {
                CHECK(argument.get<std::string>().find(first_key) == std::string::npos);
                CHECK(argument != "--api-key");
            }
            for (const auto& [name, value] : environment.items()) {
                const bool allowed = name == "PATH" || name == "HOME" || name == "TMPDIR" || name == "USER" ||
                                     name == "LOGNAME" || name == "LANG" || name == "LC_ALL" ||
                                     name == "LC_CTYPE" || name == "ZHIYI_PARENT_PID" || name == "LLAMA_API_KEY";
                if (!allowed) std::printf("unexpected variable in the child: %s\n", name.c_str());
                CHECK(allowed);
            }
            if (start["descriptors"] != json({0, 1, 2})) {
                std::printf("child descriptors: %s\n", start["descriptors"].dump().c_str());
            }
            CHECK(start["descriptors"] == json({0, 1, 2}));
            CHECK(start["signals_default"] == true);
            CHECK(start["mask_empty"] == true);
            CHECK(start["nice"].get<int>() >= 0);
        }
        CHECK(installation.events("unauthorized").empty());
        const int pid = server.process_id();
        server.stop();
        CHECK(!server.running());
        CHECK(server.device().empty());
        CHECK(process_gone(pid));

        // Again on the graphics processor: Metal, another key.
        CHECK(server.start(installed_model(installation), mt::kMetalDevice, &error));
        const json start = installation.events("start").back();
        CHECK(argument_after(start["arguments"], "--device") == "MTL0");
        CHECK(argument_after(start["arguments"], "-ngl") == "99");
        CHECK(argument_after(start["arguments"], "-t") == "<absent>");
        CHECK(start["environment"].value("LLAMA_API_KEY", "") != first_key);

        // A Windows card name (an imported setting) is no device here: nothing is started.
        CHECK(!server.start(installed_model(installation), "NVIDIA GeForce RTX 5070 Ti", &error));
        CHECK(error.find("unknown translation device") != std::string::npos);
        CHECK(!server.running());
    }  // the destructor ends it
    CHECK(process_gone(installation.last_pid()));
    CHECK(installation.starts() == 2);

    sigaction(SIGTERM, &old_term, nullptr);
    sigaction(SIGINT, &old_int, nullptr);
    pthread_sigmask(SIG_SETMASK, &old_mask, nullptr);
    unsetenv("LLAMA_ARG_HOST");
    unsetenv("LLAMA_ARG_API_PREFIX");
    unsetenv("ZHIYI_PARENT_PID");
    close(file);
    close(pipes[0]);
    close(pipes[1]);
    close(listener);
    CHECK(no_children());
}

// ---- Prompts and answers on the wire ----

// What the fake received for these items (one request each), in the order of the items.
std::vector<std::string> prompts_sent(const Installation& installation, mt::LlamaServer& server,
                                      const std::vector<mt::Item>& items, const std::string& context) {
    installation.forget_log();
    std::vector<std::string> out;
    for (const mt::Item& item : items) {
        server.translate({item}, context);
        const std::vector<json> requests = installation.requests();
        CHECK(requests.size() == out.size() + 1);
        out.push_back(requests.empty() ? std::string() : requests.back()["prompt"].get<std::string>());
    }
    return out;
}

void test_wire() {
    const Installation installation = new_installation();
    mt::LlamaServer server(runtime_for(installation));
    std::string error;
    CHECK(server.start(installed_model(installation), mt::kMetalDevice, &error));

    const std::string head =
        "<|im_start|>system\nTranslate the input method candidate into German. Use the context only to "
        "pick the meaning. Output only the translation.<|im_end|>\n<|im_start|>user\n";
    const std::string tail = "<|im_end|>\n<|im_start|>assistant\n";
    CHECK(prompts_sent(installation, server, {{"de", "河岸", "zh"}}, "").at(0) ==
          head + "Chinese: 河岸" + tail);
    CHECK(prompts_sent(installation, server, {{"de", "bank", "en"}}, "我们坐在 \"那\" 边\\").at(0) ==
          head + "Context: 我们坐在 \"那\" 边\\\nEnglish: bank" + tail);

    installation.forget_log();
    const std::vector<mt::Translation> results = server.translate({{"en", "苹果"}, {"en", "香蕉"}}, "我吃");
    CHECK(results.size() == 2);
    CHECK(results[0].text == "tr:苹果");  // the first line, trimmed
    CHECK(results[1].text == "tr:香蕉");
    CHECK(results[0].pos.size() == 1 && results[0].pos[0].first == "NOUN");
    CHECK(mt::labelled_translation(results[0], {}) == "n.\x1Ftr:苹果");
    std::vector<json> requests = installation.requests();
    CHECK(requests.size() == 2);  // on the graphics processor one request each
    for (const json& request : requests) {
        CHECK(request["_path"] == "/completion");
        CHECK(!request.contains("shared_prefix"));
        CHECK(request["n_predict"] == 48);
        CHECK(request["temperature"] == 0);
        CHECK(request["top_k"] == 1);
        CHECK(request["stop"] == json({"<|im_end|>"}));
        CHECK(request["pos"] == true);
    }

    // On the processor the first page of a context is one request with a shared prefix.
    CHECK(server.start(installed_model(installation), mt::kCpuDevice, &error));
    installation.forget_log();
    const std::vector<mt::Item> page = {{"en", "苹果"}, {"en", "香蕉"}, {"en", "梨"}};
    const std::vector<mt::Translation> shared = server.translate(page, "水果");
    requests = installation.requests();
    CHECK(requests.size() == 1);
    if (requests.size() == 1) {
        CHECK(requests[0]["shared_prefix"] == true);
        CHECK(requests[0]["prompt"].size() == 3);
        for (std::size_t i = 0; i < page.size(); ++i) {
            CHECK(requests[0]["prompt"][i] == mt::student_prompt(page[i], "水果"));
            CHECK(shared[i].text == "tr:" + page[i].text);
        }
    }
    installation.forget_log();
    server.translate(page, "水果");  // the same context again: the first slot kept it (issue #125)
    CHECK(installation.requests().size() == 1);

    // Chunked answers (split inside characters) are read whole.
    installation.behave("chunked=1\n");
    CHECK(server.translate({{"en", "很长的一段中文候选词"}}, "").at(0).text == "tr:很长的一段中文候选词");
    // An error status is an answer with no translation.
    installation.behave("");
    const std::uint64_t before = server.responses();
    CHECK(server.translate({{"en", "苹果"}}, "").at(0).text == "tr:苹果");
    CHECK(server.responses() == before + 1);
    server.stop();

    // The first model (no "prompt"): Hy-MT2's template through the chat API.
    const Installation old = new_installation("");
    mt::LlamaServer chat(runtime_for(old));
    CHECK(chat.start(installed_model(old), mt::kMetalDevice, &error));
    old.forget_log();
    CHECK(chat.translate({{"en", "苹果"}}, "").at(0).text == "tr:苹果");
    CHECK(chat.translate({{"ja", "苹果"}}, "我吃").at(0).text == "tr:苹果");
    requests = old.requests();
    CHECK(requests.size() == 2);
    if (requests.size() == 2) {
        CHECK(requests[0]["_path"] == "/v1/chat/completions");
        CHECK(requests[0]["messages"][0]["content"] ==
              "将以下文本翻译为英语，注意只需要输出翻译后的结果，不要额外解释：\n\n苹果");
        CHECK(requests[1]["messages"][0]["content"] ==
              "【背景信息】\n我吃\n\n请结合背景信息将以下文本翻译为日语，注意只需要输出翻译后的结果，不要额外解释。"
              "\n\n【待翻译文本】\n苹果");
    }
    // An answer without "message" is no translation (and no crash).
    old.behave("bad_chat=1\n");
    CHECK(chat.translate({{"en", "苹果"}}, "").at(0).text.empty());
    CHECK(old.events("unauthorized").empty());
    chat.stop();
    CHECK(no_children());
}

// The prompts are made of lines: the text before the caret goes into them on one line
// (cxxime::mt::normalize_translation_context, 1.8.0). Each run of line breaks ('\r', '\n', VT, FF,
// U+0085, U+2028, U+2029), with the spaces and tabs next to it, is one space; such a run at either
// end goes; nothing else changes.
void test_prompt_context_lines() {
    const struct {
        const char* context;
        const char* sent;
    } cases[] = {
        {"上一行\n我吃", "上一行 我吃"},
        {"上一行\r我吃", "上一行 我吃"},
        {"上一行\xE2\x80\xA8我吃", "上一行 我吃"},  // U+2028
        {"上一行\xE2\x80\xA9我吃", "上一行 我吃"},  // U+2029
        {"一\r\n二\r\n\n\r\xE2\x80\xA8\xE2\x80\xA9三", "一 二 三"},  // a run is one space
        {"\n我吃", "我吃"},
        {"我吃\r\n", "我吃"},
        {"\n我吃\n", "我吃"},
        {"我 \n 吃", "我 吃"},       // the spaces around a break go with it
        {"\r\n\n", ""},             // nothing but breaks: no context
        {"我\v\f\xC2\x85吃", "我 吃"},  // VT, FF, U+0085
        // One line already: as it is, also U+2027 and U+202A beside the separators.
        {"  我\t吃  \\n \xE2\x80\xA7\xE2\x80\xAA ", "  我\t吃  \\n \xE2\x80\xA7\xE2\x80\xAA "},
    };
    const std::string head =
        "<|im_start|>system\nTranslate the input method candidate into English. Use the context only to "
        "pick the meaning. Output only the translation.<|im_end|>\n<|im_start|>user\nContext: ";
    const std::string tail = "<|im_end|>\n<|im_start|>assistant\n";
    const auto expected = [&](const char* sent, const std::string& word) {
        if (!*sent) return head.substr(0, head.size() - std::strlen("Context: ")) + "Chinese: " + word + tail;
        return head + sent + "\nChinese: " + word + tail;
    };

    const Installation installation = new_installation();
    mt::LlamaServer server(runtime_for(installation));
    std::string error;
    CHECK(server.start(installed_model(installation), mt::kMetalDevice, &error));
    for (const auto& c : cases) {
        CHECK(prompts_sent(installation, server, {{"en", "苹果"}}, c.context).at(0) == expected(c.sent, "苹果"));
    }
    // The processor's one request for a whole page.
    CHECK(server.start(installed_model(installation), mt::kCpuDevice, &error));
    for (const auto& c : cases) {
        server.translate({{"en", "x"}, {"en", "y"}}, "另一个上文");  // so that the next page is "fresh"
        installation.forget_log();
        server.translate({{"en", "苹果"}, {"en", "香蕉"}}, c.context);
        const std::vector<json> requests = installation.requests();
        CHECK(requests.size() == 1);
        if (requests.size() != 1) continue;
        CHECK(requests[0]["prompt"] == json({expected(c.sent, "苹果"), expected(c.sent, "香蕉")}));
    }
    server.stop();

    // The first model's template, through the chat API.
    const Installation old = new_installation("");
    mt::LlamaServer chat(runtime_for(old));
    CHECK(chat.start(installed_model(old), mt::kMetalDevice, &error));
    for (const auto& c : cases) {
        old.forget_log();
        chat.translate({{"en", "苹果"}}, c.context);
        const std::vector<json> requests = old.requests();
        CHECK(requests.size() == 1);
        if (requests.size() != 1) continue;
        CHECK(requests[0]["messages"][0]["content"] ==
              (*c.sent ? std::string("【背景信息】\n") + c.sent +
                             "\n\n请结合背景信息将以下文本翻译为英语，注意只需要输出翻译后的结果，不要额外解释。"
                             "\n\n【待翻译文本】\n苹果"
                       : std::string("将以下文本翻译为英语，注意只需要输出翻译后的结果，不要额外解释：\n\n苹果")));
    }
    chat.stop();
    CHECK(no_children());
}

int test_fixtures() {
    std::ifstream file(ZHIYI_PROMPT_FIXTURES, std::ios::binary);
    if (!file) {
        std::printf("no %s (private); skipped\n", ZHIYI_PROMPT_FIXTURES);
        return 77;
    }
    const json cases = json::parse(file, nullptr, false);
    CHECK(cases.is_array() && cases.size() >= 10);
    if (!cases.is_array()) return 1;
    const Installation installation = new_installation();
    mt::LlamaServer server(runtime_for(installation));
    std::string error;
    CHECK(server.start(installed_model(installation), mt::kMetalDevice, &error));
    for (const json& c : cases) {
        const mt::Item item = {c["target"], c["text"], c["source"]};
        CHECK(prompts_sent(installation, server, {item}, c["context"]).at(0) == c["prompt"].get<std::string>());
    }
    // And through the shared-prefix request of the processor.
    CHECK(server.start(installed_model(installation), mt::kCpuDevice, &error));
    for (const json& c : cases) {
        const mt::Item item = {c["target"], c["text"], c["source"]};
        installation.forget_log();
        // A context of its own each time (or none): a page after one of another context is "fresh".
        server.translate({{"en", "x"}, {"en", "y"}}, "不一样的上文");
        installation.forget_log();
        server.translate({item, item}, c["context"]);
        const std::vector<json> requests = installation.requests();
        CHECK(requests.size() == 1);
        if (requests.size() != 1) continue;
        CHECK(requests[0]["prompt"] == json({c["prompt"], c["prompt"]}));
    }
    std::printf("%zu prompt fixtures\n", cases.size());
    server.stop();
    CHECK(no_children());
    return 0;
}

// ---- Failures, hangs and cancelling ----

void test_start_failures() {
    const Installation installation = new_installation();
    std::string error;
    {
        installation.behave("exit_at_start=1\n");
        mt::LlamaServer server(runtime_for(installation));
        const auto since = Clock::now();
        CHECK(!server.start(installed_model(installation), mt::kCpuDevice, &error));
        CHECK(error == "llama-server exited");
        CHECK(elapsed_ms(since) < 5000);
        CHECK(!server.running());
        CHECK(server.translate({{"en", "苹果"}}, "").at(0).text.empty());
    }
    {
        installation.behave("never_ready=1\n");
        mt::Runtime runtime = runtime_for(installation);
        runtime.start_timeout_ms = 700;
        mt::LlamaServer server(runtime);
        const auto since = Clock::now();
        CHECK(!server.start(installed_model(installation), mt::kCpuDevice, &error));
        CHECK(error == "llama-server did not get ready");
        CHECK(elapsed_ms(since) >= 650 && elapsed_ms(since) < 3000);
        CHECK(process_gone(installation.last_pid()));
    }
    {
        installation.behave("hang=all\n");  // accepts and never answers, /health too
        mt::Runtime runtime = runtime_for(installation);
        runtime.start_timeout_ms = 1500;
        mt::LlamaServer server(runtime);
        const auto since = Clock::now();
        CHECK(!server.start(installed_model(installation), mt::kCpuDevice, &error));
        CHECK(elapsed_ms(since) < 5000);
        CHECK(process_gone(installation.last_pid()));
    }
    {
        installation.behave("hang_on=*\n");  // ready, but the warm-up is never answered
        mt::Runtime runtime = runtime_for(installation);
        runtime.warmup_timeout_ms = 600;
        mt::LlamaServer server(runtime);
        const auto since = Clock::now();
        CHECK(!server.start(installed_model(installation), mt::kMetalDevice, &error));
        CHECK(error == "llama-server does not answer");
        CHECK(elapsed_ms(since) < 4000);  // one batch, not all four
        CHECK(process_gone(installation.last_pid()));
    }
    {
        installation.behave("crash_on=*\n");
        mt::LlamaServer server(runtime_for(installation));
        CHECK(!server.start(installed_model(installation), mt::kMetalDevice, &error));
        CHECK(!server.running());
    }
    {
        mt::InstalledModel installed = installed_model(installation);
        installed.server = installation.dir + "no such program";
        mt::LlamaServer server(runtime_for(installation));
        CHECK(!server.start(installed, mt::kCpuDevice, &error));
        CHECK(error.find("cannot start llama-server") == 0);
        CHECK(!server.running());
    }
    CHECK(no_children());
}

// cancel() from another thread cuts start() and translate() short.
void test_cancel() {
    const Installation installation = new_installation();
    for (const char* how : {"never_ready=1\n", "hang=all\n", "hang_on=*\n", "never_listen=1\n"}) {
        installation.behave(how);
        installation.forget_log();
        mt::LlamaServer server(runtime_for(installation));
        const mt::InstalledModel installed = installed_model(installation);
        std::atomic<bool> returned{false};
        bool started = true;
        std::string error;
        std::thread thread([&] {
            started = server.start(installed, mt::kMetalDevice, &error);
            returned = true;
        });
        CHECK(wait_until([&] { return installation.starts() == 1; }, 5000));
        std::this_thread::sleep_for(std::chrono::milliseconds(200));
        CHECK(!returned);
        const auto since = Clock::now();
        server.cancel();
        thread.join();
        CHECK(elapsed_ms(since) < 1000);
        CHECK(!started);
        CHECK(error == "cancelled");
        CHECK(process_gone(installation.last_pid()));
        // For good.
        CHECK(!server.start(installed, mt::kMetalDevice, &error));
        CHECK(installation.starts() == 1);
    }
    CHECK(no_children());
}

void test_hung_translate() {
    const Installation installation = new_installation();
    mt::LlamaServer server(runtime_for(installation));
    std::string error;
    CHECK(server.start(installed_model(installation), mt::kMetalDevice, &error));
    installation.behave("hang_on=*\n");
    std::uint64_t before = server.responses();
    auto since = Clock::now();
    std::vector<mt::Translation> results = server.translate({{"en", "苹果"}, {"en", "梨"}}, "", 600);
    CHECK(elapsed_ms(since) >= 550 && elapsed_ms(since) < 2500);
    CHECK(results[0].text.empty() && results[1].text.empty());
    CHECK(server.responses() == before);
    CHECK(server.running());

    // A process that is stopped altogether: stop() still ends it.
    installation.behave("");
    const int pid = server.process_id();
    kill(pid, SIGSTOP);
    before = server.responses();
    results = server.translate({{"en", "苹果"}}, "", 600);
    CHECK(results[0].text.empty());
    CHECK(server.responses() == before);
    since = Clock::now();
    server.stop();
    CHECK(elapsed_ms(since) < 2000);
    CHECK(process_gone(pid));
    CHECK(no_children());
}

// Another process takes the port: it gets a connection with nothing in it.
void test_foreign_listener() {
    const Installation installation = new_installation();
    installation.behave("never_listen=1\n");
    mt::LlamaServer server(runtime_for(installation));
    const mt::InstalledModel installed = installed_model(installation);
    bool started = true;
    std::string error;
    std::atomic<bool> stop{false};
    std::atomic<int> connections{0};
    std::atomic<int> bytes{0};
    std::thread thread([&] { started = server.start(installed, mt::kMetalDevice, &error); });
    CHECK(wait_until([&] { return installation.starts() == 1; }, 5000));
    const int port = installation.events("start").at(0)["port"].get<int>();
    const int listener = socket(AF_INET, SOCK_STREAM, 0);
    sockaddr_in address = {};
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address.sin_port = htons(static_cast<std::uint16_t>(port));
    CHECK(bind(listener, reinterpret_cast<sockaddr*>(&address), sizeof(address)) == 0);
    CHECK(listen(listener, 16) == 0);
    std::thread squatter([&] {
        while (!stop) {
            pollfd ready = {listener, POLLIN, 0};
            if (poll(&ready, 1, 20) <= 0) continue;
            const int fd = accept(listener, nullptr, nullptr);
            if (fd < 0) continue;
            ++connections;
            pollfd request = {fd, POLLIN, 0};
            char buffer[4096];
            if (poll(&request, 1, 2000) > 0) {
                const ssize_t n = recv(fd, buffer, sizeof(buffer), 0);
                if (n > 0) {
                    bytes += static_cast<int>(n);
                    const char* ok = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}";
                    send(fd, ok, std::strlen(ok), 0);
                }
            }
            close(fd);
        }
    });
    const auto since = Clock::now();
    thread.join();
    CHECK(elapsed_ms(since) < 5000);
    CHECK(!started);
    CHECK(error == "another process answers on the port");
    CHECK(wait_until([&] { return connections > 0; }, 2000));
    stop = true;
    squatter.join();
    close(listener);
    CHECK(bytes == 0);  // neither the key nor a word
    CHECK(process_gone(installation.last_pid()));
    CHECK(no_children());
}

// ---- MachineTranslator ----

struct Pages {
    std::mutex mutex;
    std::vector<std::pair<std::string, std::string>> done;
    std::atomic<int> calls{0};
    MachineTranslator::Callback callback() {
        return [this](const MachineTranslator::Glosses& glosses, const MachineTranslator::Shown&) {
            std::lock_guard<std::mutex> lock(mutex);
            done.insert(done.end(), glosses.begin(), glosses.end());
            ++calls;
        };
    }
};

// The downloaded model on `device` (no translate plugin).
MachineTranslator::Provider offline_model(const std::string& device, int idle_seconds = 60) {
    MachineTranslator::Provider provider;
    provider.device = device;
    provider.idle_seconds = idle_seconds;
    return provider;
}

void ask(MachineTranslator& translator, const std::string& word, int idle_seconds = 60,
         const std::string& device = mt::kMetalDevice, const std::string& context = "") {
    translator.request({{"en", word}}, context, offline_model(device, idle_seconds), {});
}

bool cached(MachineTranslator& translator, const std::string& word, std::string* out = nullptr,
            const std::string& context = "") {
    std::string translation;
    const bool found = translator.cached("en", context, word, {}, {}, &translation);
    if (out) *out = translation;
    return found;
}

void test_translator_pages_and_idle() {
    const Installation installation = new_installation();
    Pages pages;
    MachineTranslator translator(runtime_for(installation));
    translator.set_callback(pages.callback());
    translator.request({}, "", offline_model(mt::kMetalDevice, 1), {});     // nothing to translate
    translator.request({{"en", "苹果"}}, "", offline_model("", 1), {});      // no device
    std::this_thread::sleep_for(std::chrono::milliseconds(50));
    CHECK(installation.starts() == 0);

    ask(translator, "苹果", 1);
    CHECK(wait_until([&] { return pages.calls == 1; }, 5000));
    std::string gloss;
    CHECK(cached(translator, "苹果", &gloss));
    CHECK(gloss == "n.\x1Ftr:苹果");
    CHECK(!cached(translator, "梨"));
    CHECK(!cached(translator, "苹果", nullptr, "另一个上文"));
    {
        std::lock_guard<std::mutex> lock(pages.mutex);
        CHECK(pages.done.size() == 1 && pages.done[0].first == "苹果" && pages.done[0].second == gloss);
    }
    const int pid = installation.last_pid();
    CHECK(!process_gone(pid));
    // One second with nothing to translate: unloaded, and reaped.
    const auto since = Clock::now();
    CHECK(wait_until([&] { return process_gone(pid); }, 4000));
    CHECK(elapsed_ms(since) >= 500);
    CHECK(no_children());
    // A word already translated does not load it again.
    ask(translator, "苹果", 1);
    std::this_thread::sleep_for(std::chrono::milliseconds(150));
    CHECK(installation.starts() == 1);
    ask(translator, "梨", 1);
    CHECK(wait_until([&] { return cached(translator, "梨"); }, 5000));
    CHECK(installation.starts() == 2);
    // Another device: started again there.
    ask(translator, "桃", 60, mt::kCpuDevice);
    CHECK(wait_until([&] { return cached(translator, "桃"); }, 5000));
    CHECK(installation.starts() == 3);
    translator.stop();
    CHECK(no_children());
}

void test_translator_crash() {
    const Installation installation = new_installation();
    installation.behave("crash_on=榴莲\n");
    MachineTranslator translator(runtime_for(installation));
    ask(translator, "苹果");
    CHECK(wait_until([&] { return cached(translator, "苹果"); }, 5000));
    const int pid = installation.last_pid();
    ask(translator, "榴莲");
    CHECK(wait_until([&] { return process_gone(pid); }, 5000));
    std::this_thread::sleep_for(std::chrono::milliseconds(100));
    CHECK(!cached(translator, "榴莲"));  // nothing is remembered
    installation.behave("");
    ask(translator, "榴莲");  // started again on the next page, without a back-off
    CHECK(wait_until([&] { return cached(translator, "榴莲"); }, 5000));
    CHECK(installation.starts() == 2);
    CHECK(cached(translator, "苹果"));
    // Killed while idle: noticed on the next page.
    const int second = installation.last_pid();
    kill(second, SIGKILL);
    std::this_thread::sleep_for(std::chrono::milliseconds(100));
    ask(translator, "梨");
    CHECK(wait_until([&] { return cached(translator, "梨"); }, 5000));
    CHECK(process_gone(second));
    CHECK(installation.starts() == 3);
    translator.stop();
    CHECK(no_children());
}

void test_translator_hung() {
    const Installation installation = new_installation();
    installation.behave("stick_on=榴莲\n");
    mt::Runtime runtime = runtime_for(installation);
    runtime.page_timeout_ms = 500;
    Pages pages;
    MachineTranslator translator(runtime);
    translator.set_callback(pages.callback());
    ask(translator, "榴莲");
    CHECK(wait_until([&] { return installation.starts() == 1; }, 5000));
    const int pid = installation.last_pid();
    CHECK(wait_until([&] { return process_gone(pid); }, 5000));
    CHECK(!cached(translator, "榴莲"));
    CHECK(pages.calls == 0);
    ask(translator, "苹果");
    CHECK(wait_until([&] { return cached(translator, "苹果"); }, 5000));
    CHECK(installation.starts() == 2);
    translator.stop();
    CHECK(no_children());
}

// A page of which only some candidates are answered in time: those are remembered, the others
// are asked again, not remembered as having no translation.
void test_translator_partial_page() {
    for (const char* how : {"hang_on=榴莲\n", "slow_on=榴莲\nslow_ms=2000\n"}) {
        const Installation installation = new_installation();
        installation.behave(how);
        mt::Runtime runtime = runtime_for(installation);
        runtime.page_timeout_ms = 500;
        Pages pages;
        MachineTranslator translator(runtime);
        translator.set_callback(pages.callback());
        translator.request({{"en", "苹果"}, {"en", "榴莲"}}, "", offline_model(mt::kMetalDevice), {});
        CHECK(wait_until([&] { return pages.calls == 1; }, 5000));
        CHECK(cached(translator, "苹果"));
        CHECK(!cached(translator, "榴莲"));
        {
            std::lock_guard<std::mutex> lock(pages.mutex);
            CHECK(pages.done.size() == 1 && pages.done[0].first == "苹果");
        }
        installation.behave("");
        ask(translator, "榴莲");
        std::string gloss;
        CHECK(wait_until([&] { return cached(translator, "榴莲", &gloss); }, 5000));
        CHECK(gloss == "n.\x1Ftr:榴莲");
        CHECK(installation.starts() == 1);  // the server that answered the rest stays
        translator.stop();
        CHECK(no_children());
    }
    // An answer that holds no translation is an answer: remembered, not asked again.
    const Installation installation = new_installation("");  // the chat model
    installation.behave("bad_chat=1\n");
    MachineTranslator translator(runtime_for(installation));
    ask(translator, "苹果");
    std::string gloss = "x";
    CHECK(wait_until([&] { return cached(translator, "苹果", &gloss); }, 5000));
    CHECK(gloss.empty());
    translator.stop();
    CHECK(no_children());
}

// One candidate the server never answers (in time), while it answers everything else: that is not
// a hung server. It stays, and the candidate alone is left for a while.
void test_translator_slow_candidate() {
    for (const char* how : {"hang_on=榴莲\n", "slow_on=榴莲\nslow_ms=2000\n"}) {
        for (const bool with_others : {true, false}) {  // after a page answered in part, or at once
            const Installation installation = new_installation();
            installation.behave(how);
            mt::Runtime runtime = runtime_for(installation);
            runtime.page_timeout_ms = 300;
            // One of the four goes on to the end of the wait.
            const bool later = !with_others && how[0] == 'h';
            runtime.retry_after_failure_ms = later ? 6000 : 600000;
            Pages pages;
            MachineTranslator translator(runtime);
            translator.set_callback(pages.callback());
            const auto times_asked = [&] {
                int count = 0;
                for (const json& request : installation.requests()) {
                    if (request.dump().find("榴莲") != std::string::npos) ++count;
                }
                return count;
            };
            if (with_others) {
                translator.request({{"en", "苹果"}, {"en", "榴莲"}}, "", offline_model(mt::kMetalDevice), {});
                CHECK(wait_until([&] { return pages.calls == 1; }, 5000));
            }
            const int before = with_others ? 1 : 0;
            ask(translator, "榴莲");  // the refresh: nothing else is left of the page
            CHECK(wait_until([&] { return times_asked() == before + 1; }, 5000));
            const auto since = Clock::now();
            std::this_thread::sleep_for(std::chrono::milliseconds(1000));
            const int pid = installation.last_pid();
            CHECK(installation.starts() == 1);
            CHECK(!process_gone(pid));
            // The next showings do not ask for it again, and other words are translated.
            ask(translator, "榴莲");
            std::this_thread::sleep_for(std::chrono::milliseconds(1000));
            ask(translator, "梨");
            CHECK(wait_until([&] { return cached(translator, "梨"); }, 5000));
            CHECK(times_asked() == before + 1);
            CHECK(installation.starts() == 1);
            CHECK(!cached(translator, "榴莲"));
            if (later) {  // tried again
                installation.behave("");
                std::this_thread::sleep_for(std::chrono::milliseconds(6500 - std::min(elapsed_ms(since), 6500LL)));
                ask(translator, "榴莲");
                CHECK(wait_until([&] { return cached(translator, "榴莲"); }, 5000));
                CHECK(installation.starts() == 1);
            }
            translator.stop();
            CHECK(no_children());
        }
    }
    // The processor's page is one request for all: the slow candidate takes the others with it, and
    // then each is asked alone, so that only the slow one is left aside.
    const Installation installation = new_installation();
    installation.behave("hang_on=榴莲\n");
    mt::Runtime runtime = runtime_for(installation);
    runtime.page_timeout_ms = 300;
    MachineTranslator translator(runtime);
    const std::vector<mt::Item> page = {{"en", "苹果"}, {"en", "榴莲"}};
    translator.request(page, "", offline_model(mt::kCpuDevice), {});
    CHECK(wait_until([&] {
        for (const json& request : installation.requests()) {
            if (request.contains("shared_prefix") && request.dump().find("榴莲") != std::string::npos) return true;
        }
        return false;
    }, 5000));
    std::this_thread::sleep_for(std::chrono::milliseconds(1000));
    translator.request(page, "", offline_model(mt::kCpuDevice), {});
    CHECK(wait_until([&] { return cached(translator, "苹果"); }, 5000));
    CHECK(installation.starts() == 1);
    translator.stop();
    CHECK(no_children());
}

// unload() (the engine stops, the data folder moves) forgets what was translated, as a new
// process would.
void test_translator_unload_forgets() {
    const Installation installation = new_installation();
    MachineTranslator translator(runtime_for(installation));
    ask(translator, "苹果");
    CHECK(wait_until([&] { return cached(translator, "苹果"); }, 5000));
    translator.unload();
    CHECK(!cached(translator, "苹果"));
    installation.behave("tag=new\n");
    ask(translator, "苹果");
    std::string gloss;
    CHECK(wait_until([&] { return cached(translator, "苹果", &gloss); }, 5000));
    CHECK(gloss == "n.\x1Fnew:苹果");
    translator.stop();
    CHECK(no_children());
}

// The idle unload of a server that is slow to die: what the key thread calls does not wait.
void test_translator_idle_stop_unlocked() {
    const Installation installation = new_installation();
    MachineTranslator translator(runtime_for(installation));
    ask(translator, "苹果", 1);
    CHECK(wait_until([&] { return cached(translator, "苹果"); }, 5000));
    const int pid = installation.last_pid();
    g_held_polls = 0;
    g_held_until_ms = steady_ms() + 3000;
    g_held_pid = pid;
    CHECK(wait_until([&] { return g_held_polls.load() > 20; }, 5000));  // it is being stopped
    const auto since = Clock::now();
    CHECK(cached(translator, "苹果"));
    ask(translator, "梨", 60);
    CHECK(elapsed_ms(since) < 500);
    g_held_pid = 0;
    // The page asked for meanwhile is translated by the next server.
    CHECK(wait_until([&] { return cached(translator, "梨"); }, 10000));
    CHECK(installation.starts() == 2);
    translator.stop();
    CHECK(no_children());
}

void test_translator_back_off() {
    const Installation installation = new_installation();
    installation.behave("exit_at_start=1\n");
    mt::Runtime runtime = runtime_for(installation);
    runtime.retry_after_failure_ms = 1000;
    MachineTranslator translator(runtime);
    ask(translator, "苹果");
    CHECK(wait_until([&] { return installation.starts() == 1; }, 5000));
    std::this_thread::sleep_for(std::chrono::milliseconds(300));
    for (int i = 0; i < 20; ++i) ask(translator, "梨");
    std::this_thread::sleep_for(std::chrono::milliseconds(200));
    CHECK(installation.starts() == 1);  // not tried again on this device
    ask(translator, "梨", 60, mt::kCpuDevice);  // another device may be tried
    CHECK(wait_until([&] { return installation.starts() == 2; }, 5000));
    std::this_thread::sleep_for(std::chrono::milliseconds(1300));
    installation.behave("");
    ask(translator, "桃", 60, mt::kCpuDevice);
    CHECK(wait_until([&] { return cached(translator, "桃"); }, 5000));
    CHECK(installation.starts() == 3);
    translator.stop();
    CHECK(no_children());

    // The model is not installed: the same back-off, and nothing is started.
    const Installation later = new_installation();
    fs::remove(later.dir + "translator.json");
    mt::Runtime absent = runtime_for(later);
    absent.retry_after_failure_ms = 600;
    MachineTranslator second(absent);
    ask(second, "苹果");
    std::this_thread::sleep_for(std::chrono::milliseconds(150));
    CHECK(later.starts() == 0);
    Installation(later.dir.substr(0, later.dir.size() - std::strlen("translator/")));
    ask(second, "苹果");
    std::this_thread::sleep_for(std::chrono::milliseconds(100));
    CHECK(later.starts() == 0);
    std::this_thread::sleep_for(std::chrono::milliseconds(600));
    ask(second, "苹果");
    CHECK(wait_until([&] { return cached(second, "苹果"); }, 5000));
    second.stop();
    CHECK(no_children());
}

// Pages lost one after another (hung, crashing): the back-off of a failed start, not a
// new model load for every page. One lost page is not that (translator_hung, translator_crash).
void test_translator_lost_pages_back_off() {
    for (const char* how : {"stick_on=榴莲\n", "crash_on=榴莲\n"}) {
        const Installation installation = new_installation();
        installation.behave(how);
        mt::Runtime runtime = runtime_for(installation);
        runtime.page_timeout_ms = 300;
        runtime.retry_after_failure_ms = 1200;
        MachineTranslator translator(runtime);
        const auto asked = [&](const std::string& word) {
            for (const json& request : installation.requests()) {
                if (request.dump().find(word) != std::string::npos) return true;
            }
            return false;
        };
        // A page that is lost, and its server gone.
        const auto lose = [&](std::size_t starts) {
            ask(translator, "榴莲");
            CHECK(wait_until([&] { return installation.starts() == starts && asked("榴莲"); }, 5000));
            CHECK(wait_until([&] { return process_gone(installation.last_pid()); }, 5000));
            std::this_thread::sleep_for(std::chrono::milliseconds(50));
        };
        const auto not_started = [&](std::size_t starts) {
            for (int i = 0; i < 10; ++i) ask(translator, "梨" + std::to_string(i));
            std::this_thread::sleep_for(std::chrono::milliseconds(150));
            CHECK(installation.starts() == starts);
        };

        // The running server answers no more: lost, and it is gone.
        const auto lose_running = [&] {
            const int pid = installation.last_pid();
            installation.forget_log();
            ask(translator, "榴莲");
            CHECK(wait_until([&] { return asked("榴莲"); }, 5000));
            CHECK(wait_until([&] { return process_gone(pid); }, 5000));
            std::this_thread::sleep_for(std::chrono::milliseconds(50));
        };

        lose(1);
        installation.forget_log();
        lose(1);  // the next page started it again at once; lost too
        not_started(1);
        std::this_thread::sleep_for(std::chrono::milliseconds(1300));
        // After the wait one page is tried; lost again, so the wait starts over.
        installation.forget_log();
        lose(1);
        not_started(1);
        ask(translator, "桃", 60, mt::kCpuDevice);  // another device may be tried
        CHECK(wait_until([&] { return cached(translator, "桃"); }, 5000));
        CHECK(installation.starts() == 2);
        std::this_thread::sleep_for(std::chrono::milliseconds(1300));
        // A page that is answered ends the count: one loss after it is a single loss again.
        ask(translator, "苹果");
        CHECK(wait_until([&] { return cached(translator, "苹果"); }, 5000));
        lose_running();
        ask(translator, "杏");
        CHECK(wait_until([&] { return cached(translator, "杏"); }, 5000));
        // unload() (the data folder moves) forgets the wait.
        lose_running();  // the first of two
        installation.forget_log();
        lose(1);
        not_started(1);
        translator.unload();
        ask(translator, "枣");
        CHECK(wait_until([&] { return cached(translator, "枣"); }, 5000));
        translator.stop();
        CHECK(no_children());
    }

    // A page that arrives while the last attempt is still running is dropped with it: for a page
    // that is lost, and for a start that fails.
    for (const char* how : {"stick_on=榴莲\n", "never_ready=1\n"}) {
        const Installation installation = new_installation();
        installation.behave(how);
        mt::Runtime runtime = runtime_for(installation);
        runtime.page_timeout_ms = 500;
        runtime.start_timeout_ms = 500;
        MachineTranslator translator(runtime);
        const bool hangs = std::strcmp(how, "never_ready=1\n") != 0;
        ask(translator, "榴莲");
        CHECK(wait_until([&] { return installation.starts() == 1; }, 5000));
        if (hangs) {
            CHECK(wait_until([&] { return process_gone(installation.last_pid()); }, 5000));
            std::this_thread::sleep_for(std::chrono::milliseconds(50));
            ask(translator, "榴莲");
            CHECK(wait_until([&] { return installation.starts() == 2; }, 5000));
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(200));
        ask(translator, "梨");  // waiting while this attempt runs
        std::this_thread::sleep_for(std::chrono::milliseconds(1500));
        CHECK(installation.starts() == (hangs ? 2u : 1u));
        translator.stop();
        CHECK(no_children());
    }
}

// stop() and unload() return quickly whatever the server is doing.
void test_translator_quick_stop() {
    const Installation installation = new_installation();
    for (const char* how : {"never_ready=1\n", "load_ms=60000\n", "hang=all\n", "hang_on=*\n", "hang_on=榴莲\n"}) {
        for (const bool for_good : {true, false}) {
            installation.behave(how);
            installation.forget_log();
            Pages pages;
            MachineTranslator translator(runtime_for(installation));
            translator.set_callback(pages.callback());
            ask(translator, "榴莲");
            CHECK(wait_until([&] { return installation.starts() == 1; }, 5000));
            const bool page_hangs = std::strcmp(how, "hang_on=榴莲\n") == 0;
            if (page_hangs) {
                CHECK(wait_until([&] {
                    for (const json& request : installation.requests()) {
                        if (request.dump().find("榴莲") != std::string::npos) return true;
                    }
                    return false;
                }, 5000));
            } else {
                std::this_thread::sleep_for(std::chrono::milliseconds(200));
            }
            const int pid = installation.last_pid();
            const auto since = Clock::now();
            if (for_good) {
                translator.stop();
            } else {
                translator.unload();
            }
            CHECK(elapsed_ms(since) < 1000);
            CHECK(process_gone(pid));
            CHECK(no_children());
            CHECK(pages.calls == 0);
            CHECK(!cached(translator, "榴莲"));

            installation.behave("");
            ask(translator, "苹果");
            if (for_good) {  // stopped for good
                std::this_thread::sleep_for(std::chrono::milliseconds(100));
                CHECK(installation.starts() == 1);
                CHECK(!cached(translator, "苹果"));
            } else {  // unloaded: the next page starts it again, with no back-off
                CHECK(wait_until([&] { return cached(translator, "苹果"); }, 5000));
                CHECK(installation.starts() == 2);
            }
        }
    }
    CHECK(no_children());
}

void test_translator_model_update() {
    Installation installation = new_installation();
    installation.behave("tag=old\n");
    MachineTranslator translator(runtime_for(installation));
    ask(translator, "苹果");
    CHECK(wait_until([&] { return cached(translator, "苹果"); }, 5000));
    const int pid = installation.last_pid();
    installation.install(9);  // Settings installed an update
    installation.behave("tag=new\n");
    ask(translator, "梨");
    CHECK(wait_until([&] { return cached(translator, "梨"); }, 5000));
    std::string gloss;
    CHECK(cached(translator, "梨", &gloss) && gloss == "n.\x1Fnew:梨");
    CHECK(!cached(translator, "苹果"));  // what the old model answered is forgotten
    CHECK(process_gone(pid));
    CHECK(installation.starts() == 1);  // in the new version's log
    translator.stop();
    CHECK(no_children());
}

// Keys, the presentation, a settings change and the exit at once (for the thread sanitizer).
void test_translator_threads() {
    const Installation installation = new_installation();
    installation.behave("slow_on=慢\nslow_ms=30\n");
    Pages pages;
    MachineTranslator translator(runtime_for(installation));
    translator.set_callback(pages.callback());
    std::atomic<bool> done{false};
    std::vector<std::thread> threads;
    for (int t = 0; t < 3; ++t) {
        threads.emplace_back([&, t] {
            for (int i = 0; !done; ++i) {
                const std::string word = (i % 3 == 0 ? "慢" : "快") + std::to_string(t * 100000 + i);
                translator.request({{"en", word}, {"en", word + "们"}}, "上文",
                                   offline_model(i % 50 < 25 ? mt::kMetalDevice : mt::kCpuDevice, 1), {});
                std::string out;
                translator.cached("en", "上文", word, {}, {}, &out);
                if (i % 40 == 0) translator.set_callback(pages.callback());
                std::this_thread::sleep_for(std::chrono::milliseconds(3));
            }
        });
    }
    CHECK(wait_until([&] { return pages.calls > 0; }, 10000));
    for (int i = 0; i < 12; ++i) {
        std::this_thread::sleep_for(std::chrono::milliseconds(15 * (i % 5) + 5));
        translator.unload();
    }
    const int calls = pages.calls;
    CHECK(wait_until([&] { return pages.calls > calls; }, 10000));
    translator.stop();
    done = true;
    for (std::thread& thread : threads) thread.join();
    CHECK(no_children());
}

// ---- The parent ends ----

// Runs this program again in a helper mode; the child's standard output is *output.
pid_t run_helper(const std::string& mode, const Installation& installation, int* output) {
    const char* path = std::getenv("ZHIYI_TRANSLATION_TEST_SELF");
    const std::string self = path ? path : "";
    std::vector<std::string> arguments = {self, mode, g_program, installation.dir};
    std::vector<char*> argv;
    for (std::string& argument : arguments) argv.push_back(&argument[0]);
    argv.push_back(nullptr);
    int fds[2];
    CHECK(pipe(fds) == 0);
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_adddup2(&actions, fds[1], STDOUT_FILENO);
    posix_spawn_file_actions_addclose(&actions, fds[0]);
    posix_spawn_file_actions_addclose(&actions, fds[1]);
    pid_t pid = 0;
    CHECK(posix_spawn(&pid, self.c_str(), &actions, nullptr, argv.data(), environ) == 0);
    posix_spawn_file_actions_destroy(&actions);
    close(fds[1]);
    *output = fds[0];
    return pid;
}

int helper(const std::string& mode, const std::string& program, const std::string& translator_dir) {
    mt::Runtime runtime;
    runtime.server_program = program;
    runtime.translator_dir = translator_dir;
    if (mode == "--helper-exit") {
        // The process returns from main()/exit() while the model loads, with no stop(): the
        // destructor of a translator with static storage (as instance()) ends the server.
        static MachineTranslator translator(runtime);
        translator.request({{"en", "苹果"}}, "", offline_model(mt::kMetalDevice), {});
        std::this_thread::sleep_for(std::chrono::milliseconds(600));
        std::exit(0);
    }
    mt::InstalledModel installed;
    if (!mt::find_installed(runtime, &installed)) return 1;
    mt::LlamaServer server(runtime);
    std::string error;
    std::thread thread([&] { server.start(installed, mt::kMetalDevice, &error); });
    if (!wait_until([&] { return server.process_id() > 0; }, 5000)) return 1;
    std::this_thread::sleep_for(std::chrono::milliseconds(500));  // ready, or still loading
    dprintf(STDOUT_FILENO, "%d\n", server.process_id());
    for (;;) pause();
}

void test_parent_ends() {
    const Installation installation = new_installation();
    for (const char* how : {"", "never_ready=1\n"}) {  // ready, and while loading
        installation.behave(how);
        int output = -1;
        const pid_t parent = run_helper("--helper-wait", installation, &output);
        char buffer[32] = {};
        pollfd ready = {output, POLLIN, 0};
        CHECK(poll(&ready, 1, 10000) == 1);
        CHECK(read(output, buffer, sizeof(buffer) - 1) > 0);
        close(output);
        const int server = std::atoi(buffer);
        CHECK(server > 0 && kill(server, 0) == 0);
        kill(parent, SIGKILL);
        CHECK(waitpid(parent, nullptr, 0) == parent);
        CHECK(wait_until([&] { return process_gone(server); }, 5000));
    }
    installation.behave("never_ready=1\n");
    installation.forget_log();
    int output = -1;
    const pid_t parent = run_helper("--helper-exit", installation, &output);
    const auto since = Clock::now();
    int status = 0;
    CHECK(waitpid(parent, &status, 0) == parent);
    CHECK(WIFEXITED(status) && WEXITSTATUS(status) == 0);
    CHECK(elapsed_ms(since) < 20000);
    close(output);
    CHECK(installation.starts() == 1);
    CHECK(wait_until([&] { return process_gone(installation.last_pid()); }, 5000));
    CHECK(no_children());
}

}  // namespace

int main(int argc, char** argv) {
    if (argc == 4 && std::string(argv[1]).rfind("--helper-", 0) == 0) return helper(argv[1], argv[2], argv[3]);
    test_support::start_watchdog(240, "mac_core_translation_test");
    setenv("ZHIYI_TRANSLATION_TEST_SELF", fs::absolute(argv[0]).c_str(), 1);
    const std::string temporary = test_support::make_temp_dir("zhiyi-mt");
    g_root = temporary + "/知意 test 目录/";
    const std::string helpers = g_root + "Zhiyi 知意.app/Contents/Helpers/";
    fs::create_directories(helpers);
    g_program = helpers + "llama-server";
    fs::copy_file(ZHIYI_FAKE_LLAMA_SERVER, g_program);
    // Nothing here reads or writes the real user's folders.
    setenv("ZHIYI_HOME", (temporary + "/home").c_str(), 1);

    int result = 0;
    if (argc > 1 && std::string(argv[1]) == "--fixtures") {
        result = test_fixtures();
    } else {
        const struct {
            const char* name;
            void (*run)();
        } cases[] = {
            {"paths", test_paths},
            {"start", test_start},
            {"wire", test_wire},
            {"prompt_context_lines", test_prompt_context_lines},
            {"start_failures", test_start_failures},
            {"cancel", test_cancel},
            {"hung_translate", test_hung_translate},
            {"foreign_listener", test_foreign_listener},
            {"translator_pages_and_idle", test_translator_pages_and_idle},
            {"translator_partial_page", test_translator_partial_page},
            {"translator_slow_candidate", test_translator_slow_candidate},
            {"translator_unload_forgets", test_translator_unload_forgets},
            {"translator_idle_stop_unlocked", test_translator_idle_stop_unlocked},
            {"translator_crash", test_translator_crash},
            {"translator_hung", test_translator_hung},
            {"translator_back_off", test_translator_back_off},
            {"translator_lost_pages_back_off", test_translator_lost_pages_back_off},
            {"translator_quick_stop", test_translator_quick_stop},
            {"translator_model_update", test_translator_model_update},
            {"translator_threads", test_translator_threads},
            {"parent_ends", test_parent_ends},
        };
        for (const auto& c : cases) {
            if (argc > 1 && std::string(argv[1]) != c.name) continue;
            const int before = test_support::failures();
            const auto since = Clock::now();
            c.run();
            std::printf("%s %s (%lld ms)\n", test_support::failures() == before ? "ok    " : "FAILED", c.name,
                        elapsed_ms(since));
            std::fflush(stdout);
        }
    }
    test_support::remove_tree(temporary);
    if (test_support::failures() > 0) {
        std::printf("%d checks failed\n", test_support::failures().load());
        return 1;
    }
    return result;
}
