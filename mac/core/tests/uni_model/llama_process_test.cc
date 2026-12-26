// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// llama-server as a child process (cxxime/llama_process.h), with the fake one of fake_llama_server.cc.
//
//   mac_core_llama_process_test [case]
//   --helper <server> <model>   run by the test itself as a parent to be killed

#include <poll.h>
#include <spawn.h>

#include <atomic>

#include <cxxime/llama_process.h>

#include "uni_test_support.h"

extern char** environ;

using cxxime::LlamaProcess;
using namespace uni_test;

namespace {

std::string g_temporary;
std::string g_self;

LlamaProcess::Launch launch_of(const Folder& folder) {
    LlamaProcess::Launch launch;
    launch.server = folder.server;
    launch.model = folder.base;
    launch.folder = folder.version;
    launch.device = "cpu";
    launch.threads = 3;
    launch.arguments = {"-np", "2", "--lora", "a b,c"};
    return launch;
}

struct Started {
    Folder folder{g_temporary};
    LlamaProcess process;
    explicit Started(const std::string& behaviour = "") {
        folder.behave(behaviour);
        std::string error;
        const bool started = process.start(launch_of(folder), &error);
        if (!started) std::printf("start: %s\n", error.c_str());
        CHECK(started);
    }
};

std::string words(int count) {
    std::string out;
    for (int i = 0; i < count; ++i) out += (i ? " w" : "w") + std::to_string(i);
    return out;
}

std::string body_of(const std::string& input) {
    return json{{"prompt", "<|fim_prefix|>" + input + "<|fim_middle|>"}, {"n_predict", 1000}}.dump();
}

struct Streamed {
    std::vector<std::string> lines;  // without the empty ones
    int calls = 0;
    int status = -1;
    long long ms = 0;
};

Streamed stream(const LlamaProcess& process, const std::string& input, int timeout_ms = 10000,
                const std::atomic<bool>* cancel = nullptr, const std::function<bool(int)>& go_on = nullptr) {
    Streamed out;
    const auto since = Clock::now();
    process.stream(L"/completion", body_of(input), timeout_ms, cancel, [&](const std::string& line) {
        ++out.calls;
        if (!line.empty()) out.lines.push_back(line);
        return !go_on || go_on(out.calls);
    }, &out.status);
    out.ms = elapsed_ms(since);
    return out;
}

std::string text_of(const std::vector<std::string>& lines) {
    std::string text;
    for (const std::string& line : lines) {
        CHECK(line.rfind("data: ", 0) == 0);
        const json event = json::parse(line.substr(6), nullptr, false);
        CHECK(event.is_object());
        if (event.is_object()) text += event.value("content", "");
    }
    return text;
}

void test_start_and_stop() {
    Started run;
    CHECK(run.process.running());
    CHECK(run.process.device() == "cpu");
    CHECK(!run.process.crashed());
    const json first = run.folder.events("start").at(0);
    CHECK(first["pid"] == run.process.process_id());
    CHECK(first["folder"].get<std::string>() + "/" == run.folder.version);
    const std::vector<std::string> arguments = first["arguments"].get<std::vector<std::string>>();
    const std::string port = arguments.at(17);
    CHECK((arguments == std::vector<std::string>{"-m", run.folder.base, "--device", "none", "-ngl", "0", "-t", "3", "-np", "2",
                                                 "--lora", "a b,c", "--cache-ram", "0", "--host", "127.0.0.1", "--port", port,
                                                 "--no-webui", "--offline", "--log-disable"}));
    const std::string key = first["key"].get<std::string>();
    CHECK(key.size() == 32);

    int status = 0;
    const std::string body = R"({"prompt": "x", "candidates": ["公园", ""]})";
    const json answer = json::parse(run.process.request(L"/score", &body, 5000, &status), nullptr, false);
    CHECK(status == 200);
    CHECK(answer["scores"] == json({-6.0, nullptr}));
    CHECK(run.folder.events("request").at(0)["authorized"] == true);
    CHECK(run.folder.events("request").at(0)["body"] == json::parse(body));
    CHECK(run.process.request(L"/nothing", &body, 5000, &status).find("not here") != std::string::npos);
    CHECK(status == 404);

    run.process.stop();
    CHECK(!run.process.running() && !run.process.crashed() && run.process.process_id() == 0);
    CHECK(run.process.device().empty());
    CHECK(process_gone(first["pid"].get<int>()));
    CHECK(run.process.request(L"/score", &body, 200, &status).empty() && status == 0);
    run.process.stop();

    // Again, on the graphics processor, with another key.
    LlamaProcess::Launch launch = launch_of(run.folder);
    launch.device = "metal";
    std::string error;
    CHECK(run.process.start(launch, &error));
    CHECK(run.process.device() == "metal");
    const json second = run.folder.events("start").at(1);
    CHECK(second["key"] != first["key"]);
    CHECK((std::vector<std::string>(second["arguments"].begin() + 2, second["arguments"].begin() + 8) ==
           std::vector<std::string>{"--device", "MTL0", "-ngl", "99", "-np", "2"}));
    // A start ends the one before.
    CHECK(run.process.start(launch, &error));
    CHECK(process_gone(second["pid"].get<int>()));
}

void test_starts_that_fail() {
    const Folder folder(g_temporary);
    LlamaProcess process;
    std::string error;
    LlamaProcess::Launch launch = launch_of(folder);
    const auto fails = [&](const std::string& reason) {
        error.clear();
        const bool started = process.start(launch, &error);
        if (started || error.find(reason) == std::string::npos) std::printf("wanted \"%s\", got \"%s\"\n", reason.c_str(), error.c_str());
        return !started && error.find(reason) != std::string::npos && !process.running() && process.device().empty();
    };
    launch.server = folder.root + "not there";
    CHECK(fails("cannot start llama-server"));
    write(folder.root + "damaged", "not a program");
    fs::permissions(folder.root + "damaged", fs::perms::owner_all);
    launch.server = folder.root + "damaged";
    CHECK(fails("cannot start llama-server"));
    launch = launch_of(folder);
    launch.folder = folder.root + "no folder/";
    CHECK(fails("cannot start llama-server"));
    launch = launch_of(folder);
    launch.device = "Some Card";
    CHECK(fails("unknown device"));
    CHECK(folder.events("start").empty());

    launch = launch_of(folder);
    folder.behave("exit_at_start=1\n");
    CHECK(fails("llama-server exited"));
    folder.behave("load_ms=60000\n");
    launch.start_timeout_ms = 300;
    CHECK(fails("llama-server did not get ready"));
    CHECK(process_gone(folder.last_pid()));

    // Cancelled before it starts, while the model loads, and while /health gives no answer.
    std::atomic<bool> cancel{true};
    launch.start_timeout_ms = 60000;
    launch.cancel = &cancel;
    const std::size_t starts = folder.events("start").size();
    CHECK(fails("cancelled"));
    CHECK(folder.events("start").size() == starts);
    std::size_t expected = starts;
    for (const char* how : {"load_ms=60000\n", "hang_health=1\n"}) {
        folder.behave(how);
        cancel = false;
        ++expected;
        Clock::time_point cancelled_at;
        std::thread canceller([&] {
            CHECK(wait_until([&] { return folder.events("start").size() == expected; }, 10000));
            std::this_thread::sleep_for(std::chrono::milliseconds(150));
            cancelled_at = Clock::now();
            cancel = true;
        });
        CHECK(fails("cancelled"));
        const auto returned = Clock::now();
        canceller.join();
        CHECK(returned - cancelled_at < std::chrono::milliseconds(500));
        CHECK(process_gone(folder.last_pid()));
    }

    // A slow one is waited for.
    folder.behave("load_ms=400\n");
    launch.cancel = nullptr;
    const auto since = Clock::now();
    CHECK(process.start(launch, &error));
    CHECK(elapsed_ms(since) >= 350);
}

// The same lines, however the bytes are cut.
void test_stream_lines() {
    Started run;
    const std::string input = "一二 three? 四";
    std::vector<std::string> expected;
    for (const char* body : {"", "body=length\n", "body=close\n"}) {
        for (const char* piece : {"", "piece=1\n", "piece=2\n", "piece=7\n", "piece=64\n"}) {
            for (const char* end : {"", "crlf=1\n", "no_last_newline=1\n"}) {
                run.folder.behave(std::string(body) + piece + end);
                const Streamed got = stream(run.process, input);
                CHECK(got.status == 200);
                CHECK(got.lines.size() == 4);
                CHECK(text_of(got.lines) == input);
                if (expected.empty()) expected = got.lines;
                CHECK(got.lines == expected);
            }
        }
    }
    // Longer than one read of the socket, and a line longer than that.
    run.folder.behave("");
    const std::string many = words(900) + " " + std::string(30000, 'x');
    CHECK(text_of(stream(run.process, many).lines) == many);

    // A line is handed over when it comes: the second token is only written once the first is here.
    run.folder.behave("pause_after=1\n");
    const Streamed live = stream(run.process, "one two", 10000, nullptr, [&](int call) {
        if (call == 1) run.folder.go();
        return true;
    });
    CHECK(text_of(live.lines) == "one two");
}

void test_stream_ends_early() {
    Started run;
    // Set by a line: the lines that came with it are not handed over any more.
    std::atomic<bool> cancel{false};
    Streamed got = stream(run.process, words(300), 10000, &cancel, [&](int) { return cancel = true, true; });
    CHECK(got.calls == 1);
    got = stream(run.process, words(300), 10000, nullptr, [](int call) { return call < 3; });
    CHECK(got.calls == 3);
    CHECK(got.status == 200);

    // The server sees that the connection is closed and stops.
    run.folder.behave("token_ms=10\n");
    const std::size_t before = run.folder.events("end").size();
    got = stream(run.process, words(500), 10000, nullptr, [](int call) { return call < 3; });
    CHECK(wait_until([&] { return run.folder.events("end").size() > before; }, 2000));
    const json end = run.folder.events("end").back();
    CHECK(end["closed"] == true);
    CHECK(end["tokens"].get<int>() < 100);

    // While nothing comes: before the answer, and in the middle.
    for (const char* how : {"hold=1\n", "stall_after=2\n"}) {
        run.folder.behave(how);
        cancel = false;
        Clock::time_point cancelled_at;
        std::thread canceller([&] {
            std::this_thread::sleep_for(std::chrono::milliseconds(200));
            cancelled_at = Clock::now();
            cancel = true;
        });
        stream(run.process, "a b c d", 10000, &cancel);
        const auto returned = Clock::now();
        canceller.join();
        CHECK(returned >= cancelled_at && returned - cancelled_at < std::chrono::milliseconds(300));
    }
    cancel = true;
    got = stream(run.process, "a", 10000, &cancel);
    CHECK(got.status == 0 && got.calls == 0);
    CHECK(run.process.running());
}

void test_time_limits() {
    Started run;
    // Each wait is short, all of them together are too long.
    run.folder.behave("token_ms=40\n");
    Streamed got = stream(run.process, words(100), 400);
    CHECK(got.ms >= 400 && got.ms < 1000);
    CHECK(got.calls > 1 && got.status == 200);
    run.folder.behave("stall_after=1\n");
    got = stream(run.process, "a b", 300);
    CHECK(got.ms >= 300 && got.ms < 900);
    CHECK(got.lines.size() == 1);
    run.folder.behave("hold=1\n");
    got = stream(run.process, "a b", 300);
    CHECK(got.ms >= 300 && got.ms < 900);
    CHECK(got.calls == 0 && got.status == 0);

    // Never given up on early: the caller looks at the clock to know why there is no answer.
    const std::string body = body_of("a");
    for (int i = 0; i < 60; ++i) {
        const int limit = 1 + i % 5;
        int status = -1;
        auto deadline = Clock::now() + std::chrono::milliseconds(limit);
        CHECK(run.process.request(L"/score", &body, limit, &status).empty());
        CHECK(Clock::now() >= deadline);
        CHECK(status == 0);
        deadline = Clock::now() + std::chrono::milliseconds(limit);
        stream(run.process, "a", limit);
        CHECK(Clock::now() >= deadline);
    }
}

void test_answers_that_are_none() {
    Started run;
    run.folder.behave("status=500\n");
    Streamed got = stream(run.process, "a");
    CHECK(got.status == 500);
    CHECK(got.lines.size() == 1 && got.lines[0].find("asked for") != std::string::npos);
    run.folder.behave("garbage=1\n");
    got = stream(run.process, "a", 2000);
    CHECK(got.status == 0 && got.calls == 0);
    int status = -1;
    const std::string body = body_of("a");
    CHECK(run.process.request(L"/score", &body, 2000, &status).empty());
    CHECK(status == 0);
}

void test_crash() {
    Started run;
    std::string error;
    run.folder.behave("die=1\n");
    const Streamed got = stream(run.process, "a");
    CHECK(got.status == 0 && got.calls == 0);
    CHECK(got.ms < 2000);  // seen at once, not after the time limit
    CHECK(wait_until([&] { return !run.process.running(); }, 5000));
    CHECK(run.process.crashed());
    CHECK(run.process.process_id() == 0);
    run.process.stop();

    run.folder.behave("");
    CHECK(run.process.start(launch_of(run.folder), &error));
    CHECK(!run.process.crashed());
    kill(run.process.process_id(), SIGKILL);
    CHECK(wait_until([&] { return !run.process.running(); }, 5000));
    CHECK(run.process.crashed());

    // Settings ends a server with SIGTERM before it changes the files: no crash.
    CHECK(run.process.start(launch_of(run.folder), &error));
    kill(run.process.process_id(), SIGTERM);
    CHECK(wait_until([&] { return !run.process.running(); }, 5000));
    CHECK(!run.process.crashed());
}

void test_threads() {
    Started run("token_ms=1\n");
    std::vector<std::thread> threads;
    for (int t = 0; t < 6; ++t) {
        threads.emplace_back([&run, t] {
            for (int i = 0; i < 25; ++i) {
                const std::string input = "t" + std::to_string(t) + " i" + std::to_string(i);
                if (t % 2 == 0) {
                    CHECK(text_of(stream(run.process, input).lines) == input);
                } else {
                    int status = 0;
                    const std::string body = json{{"prompt", "x"}, {"candidates", {input}}}.dump();
                    const json answer = json::parse(run.process.request(L"/score", &body, 10000, &status), nullptr, false);
                    CHECK(status == 200);
                    CHECK(answer.is_object() && answer["scores"][0] == -static_cast<double>(input.size()));
                }
                CHECK(run.process.running());
            }
        });
    }
    for (std::thread& thread : threads) thread.join();
}

int helper(const char* server, const char* model) {
    LlamaProcess process;
    LlamaProcess::Launch launch;
    launch.server = server;
    launch.model = model;
    launch.device = "cpu";
    std::string error;
    std::thread([&] { process.start(launch, &error); }).detach();
    for (;;) pause();
}

// However the parent ends, the server does too: ready, and while the model loads.
void test_parent_ends() {
    for (const char* how : {"", "load_ms=60000\n"}) {
        const Folder folder(g_temporary);
        folder.behave(how);
        std::vector<std::string> strings = {g_self, "--helper", folder.server, folder.base};
        std::vector<char*> arguments;
        for (std::string& one : strings) arguments.push_back(&one[0]);
        arguments.push_back(nullptr);
        pid_t parent = 0;
        CHECK(posix_spawn(&parent, g_self.c_str(), nullptr, nullptr, arguments.data(), environ) == 0);
        CHECK(wait_until([&] { return folder.last_pid() > 0; }, 10000));
        std::this_thread::sleep_for(std::chrono::milliseconds(300));
        const int server = folder.last_pid();
        CHECK(server > 0 && kill(server, 0) == 0);
        kill(parent, SIGKILL);
        CHECK(waitpid(parent, nullptr, 0) == parent);
        CHECK(wait_until([&] { return process_gone(server); }, 5000));
    }
}

}  // namespace

int main(int argc, char** argv) {
    if (argc == 4 && std::string(argv[1]) == "--helper") return helper(argv[2], argv[3]);
    test_support::start_watchdog(240, "mac_core_llama_process_test");
    g_self = fs::absolute(argv[0]).string();
    g_temporary = temporary_root("zhiyi-llama");
    const Case cases[] = {
        {"start_and_stop", test_start_and_stop},
        {"starts_that_fail", test_starts_that_fail},
        {"stream_lines", test_stream_lines},
        {"stream_ends_early", test_stream_ends_early},
        {"time_limits", test_time_limits},
        {"answers_that_are_none", test_answers_that_are_none},
        {"crash", test_crash},
        {"threads", test_threads},
        {"parent_ends", test_parent_ends},
    };
    return run_cases(cases, argc, argv, g_temporary);
}
