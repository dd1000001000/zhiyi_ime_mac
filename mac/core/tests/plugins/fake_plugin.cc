// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A model plugin made up for the tests (plugin_host_test.cc): it speaks the protocol of the SDK's
// zhiyi_plugin.py and misbehaves on request. The manifest's "env" says how:
//   FAKE_MODE    "" answer; hang_start never answers initialize; hang never answers a request;
//                crash exits at the first request; exit_start exits at once; long_line writes a line
//                of 2 MB after initialize; noisy writes 3 MB to stderr and junk and answers to ids
//                never asked to stdout before each answer; flood floods voice notifications
//   FAKE_RECORD  every line received is appended to this file
//   FAKE_REPORT  at start, what the process finds itself in is written there as JSON
//   FAKE_CHILDREN  starts a child in the same process group and one in a session of its own, both
//                  sleeping, and writes their pids into the report
//   FAKE_LEAVE   at "shutdown", waits this many milliseconds and then saves a file in its data
//                folder, which it makes again when it is gone
//   FAKE_START_MS  answers initialize that many milliseconds late
//   FAKE_DEAF    does not answer a request that was cancelled
//   FAKE_CONVERT  a JSON object: the input of "convert" without its spaces -> the text to answer
//   FAKE_CONNECT   connects to this Unix socket and writes into the report whether the other end
//                  closed the connection ("closed"), kept it ("open") or was not there ("none")
// What it is asked may say how to answer (the input, text or context of next, rank, convert, correct and
// remember): "!error:<code>", "!hang" (until it is cancelled), "!wait:<ms>:" (late), "!raw:<result as JSON>",
// "!long:<count>" (a text of that many characters).

#include <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <string>
#include <thread>

#include <json.hpp>

extern char** environ;

namespace {

using Json = nlohmann::json;

std::string env(const char* name) {
    const char* value = std::getenv(name);
    return value ? value : "";
}

void send(const Json& message) {
    const std::string line = message.dump() + "\n";
    std::fwrite(line.data(), 1, line.size(), stdout);
    std::fflush(stdout);
}

pid_t sleeper(bool own_session) {
    const pid_t child = fork();
    if (child == 0) {
        if (own_session) setsid();
        const int null = open("/dev/null", O_RDWR);
        for (int fd = 0; fd < 3; ++fd) dup2(null, fd);
        for (;;) pause();
    }
    return child;
}

std::string connect_to(const std::string& path) {
    sockaddr_un address = {};
    address.sun_family = AF_UNIX;
    if (path.size() >= sizeof(address.sun_path)) return "none";
    std::memcpy(address.sun_path, path.c_str(), path.size() + 1);
    const int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0 || connect(fd, reinterpret_cast<sockaddr*>(&address), sizeof(address)) != 0) return "none";
    // The server says nothing unasked: only its closing ends the wait early.
    pollfd wait = {fd, POLLIN, 0};
    char byte = 0;
    const bool closed = poll(&wait, 1, 1500) > 0 && read(fd, &byte, 1) <= 0;
    close(fd);
    return closed ? "closed" : "open";
}

void report() {
    const std::string path = env("FAKE_REPORT");
    if (path.empty()) return;
    Json out;
    out["pid"] = getpid();
    out["ppid"] = getppid();
    out["pgid"] = getpgrp();
    using Responsible = pid_t (*)(pid_t);
    const auto responsible =
        reinterpret_cast<Responsible>(dlsym(RTLD_DEFAULT, "responsibility_get_pid_responsible_for_pid"));
    out["responsible"] = responsible ? responsible(getpid()) : -1;
    out["parent_responsible"] = responsible ? responsible(getppid()) : -1;
    out["screen"] = CGPreflightScreenCaptureAccess() ? 1 : 0;
    Json fds = Json::array();
    for (int fd = 0; fd < 4096; ++fd) {
        if (fcntl(fd, F_GETFD) >= 0) fds.push_back(fd);
    }
    out["fds"] = fds;
    Json variables = Json::object();
    for (char** entry = environ; *entry; ++entry) {
        const std::string text = *entry;
        const std::size_t equals = text.find('=');
        variables[text.substr(0, equals)] = equals == std::string::npos ? "" : text.substr(equals + 1);
    }
    out["env"] = variables;
    if (!env("FAKE_CONNECT").empty()) out["control"] = connect_to(env("FAKE_CONNECT"));
    char folder[4096];
    out["cwd"] = getcwd(folder, sizeof(folder)) ? folder : "";
    if (!env("FAKE_CHILDREN").empty()) {
        out["group_child"] = sleeper(false);
        out["session_child"] = sleeper(true);
    }
    std::ofstream file(path + ".part");
    file << out.dump(1);
    file.close();
    std::rename((path + ".part").c_str(), path.c_str());
}

// The words of a request that may hold an instruction.
std::string instruction(const std::string& method, const Json& params) {
    const char* member = method == "convert" ? "input" : method == "correct" || method == "remember" ? "text"
                         : method == "next" || method == "rank" ? "context" : "";
    const std::string text = params.is_object() ? params.value(member, std::string()) : std::string();
    const std::size_t at = text.find('!');
    return at == std::string::npos ? std::string() : text.substr(at);
}

bool begins(const std::string& text, const char* with) { return text.rfind(with, 0) == 0; }

}  // namespace

int main() {
    const std::string mode = env("FAKE_MODE");
    if (mode == "exit_start") return 7;
    report();
    std::ofstream record;
    if (!env("FAKE_RECORD").empty()) record.open(env("FAKE_RECORD"), std::ios::app);

    std::string line;
    std::string data;
    while (std::getline(std::cin, line)) {
        if (record.is_open()) record << line << std::endl;
        const Json message = Json::parse(line, nullptr, false);
        if (!message.is_object()) continue;
        const std::string method = message.value("method", std::string());
        const Json params = message.value("params", Json::object());
        if (method == "voice.audio") {
            if (mode == "flood") {
                for (int i = 0; i < 4000; ++i) {
                    send({{"jsonrpc", "2.0"},
                          {"method", "voice.partial"},
                          {"params", {{"session", params.value("session", std::string())},
                                      {"text", std::string(2000, 'x')}}}});
                }
            } else {
                send({{"jsonrpc", "2.0"},
                      {"method", "voice.partial"},
                      {"params", {{"session", params.value("session", std::string())}, {"text", "half"}}}});
            }
            continue;
        }
        if (method == "cancel" && env("FAKE_DEAF").empty()) {
            send({{"jsonrpc", "2.0"}, {"id", params.value("id", 0)}, {"error", {{"code", -32800}, {"message", "cancelled"}}}});
            continue;
        }
        if (method == "initialize") data = params.value("data_dir", std::string());
        if (method == "shutdown") {
            if (!env("FAKE_LEAVE").empty() && !data.empty()) {
                std::this_thread::sleep_for(std::chrono::milliseconds(std::atoi(env("FAKE_LEAVE").c_str())));
                std::error_code ignored;
                std::filesystem::create_directories(data, ignored);
                std::ofstream(data + "/state") << "saved on the way out";
            }
            return 0;
        }
        if (!message.contains("id")) continue;
        const Json id = message["id"];
        const auto answer = [&](Json result) {
            if (mode == "noisy") {
                const std::string noise(64 * 1024, 'n');
                for (int i = 0; i < 48; ++i) std::fwrite(noise.data(), 1, noise.size(), stderr);
                std::fputs("not json at all\n", stdout);
                send({{"jsonrpc", "2.0"}, {"id", 999999}, {"result", nullptr}});
            }
            send({{"jsonrpc", "2.0"}, {"id", id}, {"result", std::move(result)}});
        };
        if (method == "initialize") {
            if (mode == "hang_start") continue;
            if (!env("FAKE_START_MS").empty()) {
                std::this_thread::sleep_for(std::chrono::milliseconds(std::atoi(env("FAKE_START_MS").c_str())));
            }
            send({{"jsonrpc", "2.0"}, {"id", id}, {"result", {{"protocol", 0}}}});
            if (mode == "long_line") {
                const std::string endless(2 * 1024 * 1024, 'a');
                std::fwrite(endless.data(), 1, endless.size(), stdout);
                std::fflush(stdout);
            }
            continue;
        }
        if (mode == "hang") continue;
        if (mode == "crash") return 3;
        const std::string told = instruction(method, params);
        if (begins(told, "!hang")) continue;
        if (begins(told, "!error:")) {
            send({{"jsonrpc", "2.0"}, {"id", id}, {"error", {{"code", std::atoi(told.c_str() + 7)}, {"message", "asked for"}}}});
            continue;
        }
        if (begins(told, "!raw:")) {
            send({{"jsonrpc", "2.0"}, {"id", id}, {"result", Json::parse(told.substr(5), nullptr, false)}});
            continue;
        }
        if (begins(told, "!long:")) {
            std::string text;
            for (int left = std::atoi(told.c_str() + 6); left > 0; --left) text += "字";
            send({{"jsonrpc", "2.0"}, {"id", id}, {"result", {{"text", text}}}});
            continue;
        }
        if (begins(told, "!wait:")) std::this_thread::sleep_for(std::chrono::milliseconds(std::atoi(told.c_str() + 6)));
        if (method == "next") {
            answer({{"words", Json::array({{{"text", "好的"}, {"p", 0.9}}, {{"text", "不错"}}})}});
        } else if (method == "rank" || method == "compose") {
            const std::size_t count = params.value("candidates", Json::array()).size();
            Json scores = Json::array();
            for (std::size_t i = 0; i < count; ++i) scores.push_back(static_cast<double>(i));
            Json result = {{"scores", scores}};
            if (method == "compose") {
                result["sentences"] = Json::array({{{"text", "插件写的句子"}, {"score", 1.0}}});
            }
            answer(result);
        } else if (method == "convert") {
            const std::string input = params.value("input", std::string());
            std::string keys;
            for (const char c : input) if (c != ' ') keys += c;
            const Json lines = Json::parse(env("FAKE_CONVERT"), nullptr, false);
            answer({{"text", lines.is_object() && lines.contains(keys) ? lines[keys].get<std::string>() : "<" + input + ">"}});
        } else if (method == "correct") {
            answer({{"text", "<" + params.value("text", std::string()) + ">"}});
        } else if (method == "remember") {
            answer({{"edits", Json::array({{{"op", "add"}, {"text", params.value("text", std::string())}}})}});
        } else if (method == "translate") {
            Json translations = Json::array();
            for (const Json& item : params.value("items", Json::array())) {
                translations.push_back("T:" + item.value("text", std::string()));
            }
            answer({{"translations", translations}});
        } else if (method == "voice.recognize") {
            answer({{"text", "heard " + std::to_string(params.value("samples", 0))}});
        } else if (method == "voice.begin") {
            answer(Json::object());
        } else if (method == "voice.end") {
            answer({{"text", "streamed " + std::to_string(params.value("total_samples", 0))}});
        } else {
            send({{"jsonrpc", "2.0"}, {"id", id}, {"error", {{"code", -32601}, {"message", "unknown"}}}});
        }
    }
    return 0;
}
