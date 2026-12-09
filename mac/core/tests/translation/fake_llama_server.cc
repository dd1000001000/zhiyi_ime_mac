// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A stand-in for llama-server in the translator's tests (README.md). It takes llama-server's
// arguments, answers /health, /completion and /v1/chat/completions on 127.0.0.1 and writes what
// it was given to "<model>.log", one JSON object per line. It behaves as "<model>.behaviour" says
// (key=value lines, read again for every request); stick_on=<word> hangs the request with that word
// and every one after it, hang_on=<word> only those with it. It honours ZHIYI_PARENT_PID as the
// patched llama-server does. Its "translation" of a candidate is "<tag>:<candidate>".

#include <arpa/inet.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <signal.h>
#include <sys/event.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <unistd.h>

#include <atomic>
#include <cerrno>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <map>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include <json.hpp>

extern char** environ;

namespace {

using Clock = std::chrono::steady_clock;
using nlohmann::json;

std::string g_model;
std::mutex g_log_mutex;
std::atomic<bool> g_stuck{false};
Clock::time_point g_started;

void log_event(const json& event) {
    std::lock_guard<std::mutex> lock(g_log_mutex);
    std::ofstream file(g_model + ".log", std::ios::app | std::ios::binary);
    file << event.dump(-1, ' ', false, json::error_handler_t::replace) << "\n";
}

std::map<std::string, std::string> behaviour() {
    std::map<std::string, std::string> out;
    std::ifstream file(g_model + ".behaviour", std::ios::binary);
    std::string line;
    while (std::getline(file, line)) {
        const std::size_t equals = line.find('=');
        if (equals != std::string::npos) out[line.substr(0, equals)] = line.substr(equals + 1);
    }
    return out;
}

// scripts/llama_server_pos: exit when the process named by ZHIYI_PARENT_PID does, at once when
// it is gone already.
void watch_parent() {
    const char* value = std::getenv("ZHIYI_PARENT_PID");
    if (!value) return;
    const pid_t parent = static_cast<pid_t>(std::atoi(value));
    if (parent <= 0) return;
    const int queue = kqueue();
    struct kevent change;
    EV_SET(&change, parent, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT, 0, nullptr);
    if (queue < 0 || kevent(queue, &change, 1, nullptr, 0, nullptr) != 0) _exit(0);
    std::thread([queue] {
        struct kevent event;
        while (kevent(queue, nullptr, 0, &event, 1, nullptr) < 0 && errno == EINTR) {
        }
        _exit(0);
    }).detach();
}

void send_all(int fd, const std::string& data) {
    for (std::size_t sent = 0; sent < data.size();) {
        const ssize_t n = send(fd, data.data() + sent, data.size() - sent, 0);
        if (n <= 0) return;
        sent += static_cast<std::size_t>(n);
    }
}

void answer(int fd, int status, const std::string& body, bool chunked) {
    std::string out = "HTTP/1.1 " + std::to_string(status) + (status == 200 ? " OK" : " No") +
                      "\r\nContent-Type: application/json\r\nConnection: close\r\n";
    if (!chunked) {
        send_all(fd, out + "Content-Length: " + std::to_string(body.size()) + "\r\n\r\n" + body);
        return;
    }
    send_all(fd, out + "Transfer-Encoding: chunked\r\n\r\n");
    for (std::size_t at = 0; at < body.size(); at += 7) {  // splits characters on purpose
        const std::string piece = body.substr(at, 7);
        char size[16];
        std::snprintf(size, sizeof(size), "%zx\r\n", piece.size());
        send_all(fd, size + piece + "\r\n");
        usleep(100);
    }
    send_all(fd, "0\r\n\r\n");
}

// The candidate of a prompt: the text after the last "<language>: " (student) or the last line.
std::string candidate_of(const std::string& prompt) {
    const std::size_t end = prompt.rfind("<|im_end|>");
    if (end == std::string::npos) return prompt.substr(prompt.rfind('\n') + 1);
    const std::size_t line = prompt.rfind('\n', end) + 1;
    const std::size_t colon = prompt.find(": ", line);
    return prompt.substr(colon + 2, end - colon - 2);
}

[[noreturn]] void sleep_forever() {
    for (;;) pause();
}

void serve(int fd) {
    std::string data;
    char buffer[4096];
    std::size_t head_end = std::string::npos;
    std::size_t length = 0;
    for (;;) {
        const ssize_t n = recv(fd, buffer, sizeof(buffer), 0);
        if (n <= 0) break;
        data.append(buffer, static_cast<std::size_t>(n));
        head_end = data.find("\r\n\r\n");
        if (head_end == std::string::npos) continue;
        const std::size_t at = data.find("Content-Length: ");
        length = at != std::string::npos && at < head_end ? std::strtoul(data.c_str() + at + 16, nullptr, 10) : 0;
        if (data.size() >= head_end + 4 + length) break;
    }
    if (head_end == std::string::npos || data.size() < head_end + 4 + length) {
        close(fd);
        return;
    }
    const std::string method = data.substr(0, data.find(' '));
    const std::size_t path_at = method.size() + 1;
    const std::string path = data.substr(path_at, data.find(' ', path_at) - path_at);
    const std::string body = data.substr(head_end + 4, length);
    std::string authorization;
    const std::size_t at = data.find("Authorization: ");
    if (at != std::string::npos && at < head_end) {
        authorization = data.substr(at + 15, data.find("\r\n", at) - at - 15);
    }
    if (path != "/health") log_event({{"event", "request"}, {"path", path}, {"body", body}});

    std::map<std::string, std::string> how = behaviour();
    const bool chunked = how["chunked"] == "1";
    const auto word_in_body = [&](const char* key) {
        const std::string word = how[key];
        return !word.empty() && (word == "*" || body.find(word) != std::string::npos);
    };
    if (how["hang"] == "all") sleep_forever();
    if (path == "/health") {
        const int load_ms = std::atoi(how["load_ms"].c_str());
        const bool loading = how["never_ready"] == "1" || Clock::now() - g_started < std::chrono::milliseconds(load_ms);
        answer(fd, loading ? 503 : 200, loading ? "{\"error\":\"Loading model\"}" : "{\"status\":\"ok\"}", chunked);
        close(fd);
        return;
    }
    const char* key = std::getenv("LLAMA_API_KEY");
    if (!key || authorization != std::string("Bearer ") + key) {
        log_event({{"event", "unauthorized"}});
        answer(fd, 401, "{}", false);
        close(fd);
        return;
    }
    if (word_in_body("crash_on")) _exit(3);
    if (word_in_body("stick_on")) g_stuck = true;
    if (g_stuck || word_in_body("hang_on")) sleep_forever();
    if (word_in_body("slow_on")) usleep(static_cast<useconds_t>(std::atoi(how["slow_ms"].c_str())) * 1000);

    const std::string tag = how.count("tag") ? how["tag"] : "tr";
    const json request = json::parse(body, nullptr, false);
    json reply;
    if (path == "/completion" && request.is_object() && request.contains("prompt")) {
        const auto one = [&](const std::string& prompt) {
            json out = {{"content", " " + tag + ":" + candidate_of(prompt) + "\nand more"}};
            if (request.value("pos", false)) out["pos_top"] = {{{"tag", "NOUN"}, {"prob", 0.9}}};
            return out;
        };
        if (request["prompt"].is_array()) {
            reply = json::array();
            for (const auto& prompt : request["prompt"]) reply.push_back(one(prompt.get<std::string>()));
        } else {
            reply = one(request["prompt"].get<std::string>());
        }
    } else if (path == "/v1/chat/completions" && request.is_object()) {
        const std::string content = request["messages"][0]["content"].get<std::string>();
        reply["choices"] = {{{"message", {{"content", tag + ":" + candidate_of(content)}}}}};
        if (how["bad_chat"] == "1") reply["choices"] = {{{"nothing", 1}}};
    } else {
        answer(fd, 404, "{}", false);
        close(fd);
        return;
    }
    answer(fd, 200, reply.dump(), chunked);
    close(fd);
}

}  // namespace

int main(int argc, char** argv) {
    // First of all, before anything here opens a descriptor.
    std::vector<int> descriptors;
    for (int fd = 0; fd < 4096; ++fd) {
        if (fcntl(fd, F_GETFD) != -1) descriptors.push_back(fd);
    }
    struct sigaction term = {}, pipe_action = {}, interrupt = {};
    sigaction(SIGTERM, nullptr, &term);
    sigaction(SIGPIPE, nullptr, &pipe_action);
    sigaction(SIGINT, nullptr, &interrupt);
    sigset_t mask;
    sigemptyset(&mask);
    pthread_sigmask(SIG_BLOCK, nullptr, &mask);
    const bool signals_default =
        term.sa_handler == SIG_DFL && pipe_action.sa_handler == SIG_DFL && interrupt.sa_handler == SIG_DFL;
    const bool mask_empty = !sigismember(&mask, SIGTERM) && !sigismember(&mask, SIGUSR1);

    g_started = Clock::now();
    json arguments = json::array();
    int port = 0;
    for (int i = 1; i < argc; ++i) {
        arguments.push_back(argv[i]);
        if (std::strcmp(argv[i], "-m") == 0 && i + 1 < argc) g_model = argv[i + 1];
        if (std::strcmp(argv[i], "--port") == 0 && i + 1 < argc) port = std::atoi(argv[i + 1]);
    }
    if (g_model.empty() || port == 0) return 64;
    watch_parent();
    signal(SIGPIPE, SIG_IGN);

    json environment = json::object();
    for (char** entry = environ; *entry; ++entry) {
        const std::string pair = *entry;
        environment[pair.substr(0, pair.find('='))] = pair.substr(pair.find('=') + 1);
    }
    log_event({{"event", "start"},
               {"pid", getpid()},
               {"port", port},
               {"arguments", arguments},
               {"environment", environment},
               {"descriptors", descriptors},
               {"signals_default", signals_default},
               {"mask_empty", mask_empty},
               {"nice", getpriority(PRIO_PROCESS, 0)}});

    std::map<std::string, std::string> how = behaviour();
    if (how["exit_at_start"] == "1") return 1;
    if (how["never_listen"] == "1") sleep_forever();

    const int server = socket(AF_INET, SOCK_STREAM, 0);
    const int on = 1;
    setsockopt(server, SOL_SOCKET, SO_REUSEADDR, &on, sizeof(on));
    sockaddr_in address = {};
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address.sin_port = htons(static_cast<uint16_t>(port));
    if (bind(server, reinterpret_cast<sockaddr*>(&address), sizeof(address)) != 0 || listen(server, 64) != 0) {
        log_event({{"event", "bind_failed"}});
        return 2;
    }
    for (;;) {
        const int fd = accept(server, nullptr, nullptr);
        if (fd < 0) continue;
        std::thread(serve, fd).detach();
    }
}
