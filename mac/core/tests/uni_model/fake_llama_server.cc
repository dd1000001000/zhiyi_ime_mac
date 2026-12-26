// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A stand-in for the patched llama-server in the tests of 高级模型 (README.md): /health, /completion as a stream
// and /score, on 127.0.0.1. It writes what it was given to "<model>.log", one JSON object per line, and behaves as
// "<model>.behaviour" says (key=value lines, read again for every request).
//
// It "writes" the input of the prompt (between <|fim_prefix|> and the next special token), one token for each word.
// A word ending in '?' has the probability 0.5, any other 0.9. The score of a candidate is minus its bytes.
//
//   load_ms=N       /health says 503 that long             exit_at_start=1  ends at once
//   hang_health=1   takes /health and never answers        die=1            ends at a request, without an answer
//   token_ms=N      before each token                      hold=1           no answer until "<model>.go" is there
//   stall_after=N   nothing more after N tokens            pause_after=N    waits for "<model>.go" after N tokens
//   status=N        an error with this HTTP status         garbage=1        an answer that is no HTTP
//   piece=N         the stream in pieces of N bytes, each a chunk of its own (else one for each event)
//   body=length     the stream with a Content-Length; body=close: until the connection closes; else chunked
//   crlf=1          lines end with CR LF                   no_last_newline=1  the last line has no end

#include <arpa/inet.h>
#include <netinet/in.h>
#include <signal.h>
#include <sys/event.h>
#include <sys/socket.h>
#include <unistd.h>

#include <algorithm>
#include <cerrno>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <map>
#include <mutex>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

#include <json.hpp>

namespace {

using Clock = std::chrono::steady_clock;
using nlohmann::json;

std::string g_model;
std::mutex g_log_mutex;
Clock::time_point g_started;

void log_event(const json& event) {
    std::lock_guard<std::mutex> lock(g_log_mutex);
    std::ofstream(g_model + ".log", std::ios::app | std::ios::binary)
        << event.dump(-1, ' ', false, json::error_handler_t::replace) + "\n";
}

struct Behaviour {
    std::map<std::string, std::string> values;
    Behaviour() {
        std::ifstream file(g_model + ".behaviour", std::ios::binary);
        for (std::string line; std::getline(file, line);) {
            const std::size_t equals = line.find('=');
            if (equals != std::string::npos) values[line.substr(0, equals)] = line.substr(equals + 1);
        }
    }
    std::string text(const char* key) const {
        const auto found = values.find(key);
        return found == values.end() ? std::string() : found->second;
    }
    int number(const char* key) const { return std::atoi(text(key).c_str()); }
};

void sleep_ms(int milliseconds) { std::this_thread::sleep_for(std::chrono::milliseconds(milliseconds)); }

[[noreturn]] void sleep_forever() {
    for (;;) pause();
}

void wait_for_go() {
    while (access((g_model + ".go").c_str(), F_OK) != 0) sleep_ms(2);
}

// As the patched llama-server does (server-parent.h).
void watch_parent() {
    const char* value = std::getenv("ZHIYI_PARENT_PID");
    if (!value) return;
    const int queue = kqueue();
    struct kevent change;
    EV_SET(&change, static_cast<uintptr_t>(std::atoi(value)), EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT, 0, nullptr);
    if (queue < 0 || kevent(queue, &change, 1, nullptr, 0, nullptr) != 0) _exit(0);
    std::thread([queue] {
        struct kevent event;
        while (kevent(queue, nullptr, 0, &event, 1, nullptr) < 0 && errno == EINTR) {
        }
        _exit(0);
    }).detach();
}

bool send_all(int fd, const std::string& data) {
    for (std::size_t sent = 0; sent < data.size();) {
        const ssize_t n = send(fd, data.data() + sent, data.size() - sent, 0);
        if (n <= 0) return false;
        sent += static_cast<std::size_t>(n);
    }
    return true;
}

void answer(int fd, int status, const json& body) {
    const std::string text = body.dump();
    send_all(fd, "HTTP/1.1 " + std::to_string(status) + " X\r\nContent-Type: application/json\r\nContent-Length: " +
                     std::to_string(text.size()) + "\r\nConnection: close\r\n\r\n" + text);
}

std::string chunk(const std::string& bytes) {
    char size[24];
    std::snprintf(size, sizeof(size), "%zx\r\n", bytes.size());
    return size + bytes + "\r\n";
}

std::vector<std::string> tokens_of(const std::string& prompt) {
    const std::string mark = "<|fim_prefix|>";
    const std::size_t at = prompt.find(mark);
    if (at == std::string::npos) return {};
    const std::size_t from = at + mark.size();
    std::istringstream words(prompt.substr(from, prompt.find("<|", from) - from));
    std::vector<std::string> tokens;
    for (std::string word; words >> word;) tokens.push_back((tokens.empty() ? "" : " ") + word);
    return tokens;
}

// The number of tokens sent; *closed: the client went away before the end.
int stream(int fd, const json& request, const Behaviour& how, bool* closed) {
    const std::vector<std::string> tokens = tokens_of(request["prompt"].get<std::string>());
    // llama-server writes one token also when it is asked for none.
    const std::size_t most = static_cast<std::size_t>((std::max)(1, request.value("n_predict", 100)));
    const std::string line_end = how.number("crlf") ? "\r\n" : "\n";
    std::vector<std::string> events;
    const auto add = [&](const json& event) { events.push_back("data: " + event.dump() + line_end + line_end); };
    for (std::size_t i = 0; i < tokens.size() && i < most; ++i) {
        const double p = tokens[i].back() == '?' ? 0.5 : 0.9;
        add({{"content", tokens[i]}, {"stop", false}, {"completion_probabilities", {{{"token", tokens[i]}, {"logprob", std::log(p)}}}}});
    }
    const std::size_t written = events.size();
    add({{"content", ""}, {"stop", true}, {"stop_type", tokens.size() < most ? "eos" : "limit"}});
    if (how.number("no_last_newline")) events.back().resize(events.back().size() - 2 * line_end.size());

    std::string head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n";
    const bool chunked = how.text("body").empty();
    if (chunked) head += "Transfer-Encoding: chunked\r\n";
    if (how.text("body") == "length") {
        std::size_t size = 0;
        for (const std::string& event : events) size += event.size();
        head += "Content-Length: " + std::to_string(size) + "\r\n";
    }
    *closed = !send_all(fd, head + "\r\n");
    int sent = 0;
    for (std::size_t i = 0; i < events.size() && !*closed; ++i) {
        if (!how.text("stall_after").empty() && static_cast<int>(i) == how.number("stall_after")) sleep_forever();
        if (!how.text("pause_after").empty() && static_cast<int>(i) == how.number("pause_after")) wait_for_go();
        if (i < written) sleep_ms(how.number("token_ms"));
        const std::size_t piece = how.number("piece") > 0 ? static_cast<std::size_t>(how.number("piece")) : events[i].size();
        for (std::size_t at = 0; at < events[i].size() && !*closed; at += piece) {
            const std::string bytes = events[i].substr(at, piece);
            *closed = !send_all(fd, chunked ? chunk(bytes) : bytes);
            if (how.number("piece") > 0) usleep(50);
        }
        if (!*closed && i < written) ++sent;
    }
    if (!*closed && chunked) *closed = !send_all(fd, "0\r\n\r\n");
    return sent;
}

void respond(int fd, const std::string& path, const std::string& body, bool authorized) {
    const Behaviour how;
    if (path == "/health") {
        if (how.number("hang_health")) sleep_forever();
        const bool ready = Clock::now() - g_started >= std::chrono::milliseconds(how.number("load_ms"));
        answer(fd, ready ? 200 : 503, {{"status", ready ? "ok" : "loading"}});
        return;
    }
    const json request = json::parse(body, nullptr, false);
    log_event({{"event", "request"}, {"path", path}, {"authorized", authorized}, {"body", request}});
    if (!authorized) return answer(fd, 401, {{"error", "Invalid API Key"}});
    if (how.number("die")) _exit(3);
    if (how.number("garbage")) {
        send_all(fd, "this is no answer\r\n\r\n");
        return;
    }
    if (how.number("status")) return answer(fd, how.number("status"), {{"error", "asked for"}});
    if (how.number("hold")) wait_for_go();
    if (!request.is_object() || !request.contains("prompt")) return answer(fd, 400, {{"error", "no prompt"}});
    if (path == "/score") {
        json scores = json::array();
        for (const json& candidate : request["candidates"]) {
            const std::string text = candidate.get<std::string>();
            scores.push_back(text.empty() ? json() : json(-static_cast<double>(text.size())));
        }
        return answer(fd, 200, {{"scores", scores}, {"n_read", 1}, {"ms", 1.0}});
    }
    if (path == "/completion") {
        bool closed = false;
        const int sent = stream(fd, request, how, &closed);
        log_event({{"event", "end"}, {"tokens", sent}, {"closed", closed}});
        return;
    }
    answer(fd, 404, {{"error", "not here"}});
}

void serve(int fd) {
    std::string data;
    char buffer[8192];
    std::size_t head_end = std::string::npos, length = 0;
    while (head_end == std::string::npos || data.size() < head_end + 4 + length) {
        const ssize_t n = recv(fd, buffer, sizeof(buffer), 0);
        if (n <= 0) {
            close(fd);
            return;
        }
        data.append(buffer, static_cast<std::size_t>(n));
        if (head_end != std::string::npos || (head_end = data.find("\r\n\r\n")) == std::string::npos) continue;
        const std::size_t at = data.find("Content-Length: ");
        if (at < head_end) length = std::strtoul(data.c_str() + at + 16, nullptr, 10);
    }
    const std::size_t from = data.find(' ') + 1;
    const char* key = std::getenv("LLAMA_API_KEY");
    const bool authorized =
        key && data.substr(0, head_end + 2).find(std::string("Authorization: Bearer ") + key + "\r\n") != std::string::npos;
    respond(fd, data.substr(from, data.find(' ', from) - from), data.substr(head_end + 4, length), authorized);
    close(fd);
}

}  // namespace

int main(int argc, char** argv) {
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
    char folder[4096] = {};
    const char* key = std::getenv("LLAMA_API_KEY");
    log_event({{"event", "start"}, {"pid", getpid()}, {"arguments", arguments},
               {"folder", getcwd(folder, sizeof(folder)) ? folder : ""}, {"key", key ? key : ""}});
    if (Behaviour().number("exit_at_start")) return 1;

    const int server = socket(AF_INET, SOCK_STREAM, 0);
    const int on = 1;
    setsockopt(server, SOL_SOCKET, SO_REUSEADDR, &on, sizeof(on));
    sockaddr_in address = {};
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address.sin_port = htons(static_cast<uint16_t>(port));
    if (bind(server, reinterpret_cast<sockaddr*>(&address), sizeof(address)) != 0 || listen(server, 64) != 0) return 2;
    for (;;) {
        const int fd = accept(server, nullptr, nullptr);
        if (fd >= 0) std::thread(serve, fd).detach();
    }
}
