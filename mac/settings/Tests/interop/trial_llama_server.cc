// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A stand-in for llama-server for the tests of the translator's trial run
// (Sources/Core/TranslatorTrial.swift): it listens where it is told and answers /health,
// /completion and /v1/chat/completions with made-up translations. The "model" file it is given
// says how it behaves (words, separated by spaces), and what it was asked goes to <model>.log:
//
//   exit        ends at once              unready     /health answers 503 for ever
//   mute        closes without answering  empty       translations are empty
//   nometal     ends at once on MTL0      slowmetal   a request takes 300 ms there, far more
//   chunked     answers with chunked      than a loaded machine adds to one on the CPU
//               transfer coding
//   elsewhere   does not listen: another process listens at its port, and answers like it. That one
//               logs "other pid=", "other accepted" and, for what it is sent, "other heard"

#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <mutex>
#include <set>
#include <sstream>
#include <string>
#include <thread>

namespace {

std::set<std::string> words;
std::string log_path;
std::mutex log_mutex;
bool metal = false;
bool other = false;  // the process of "elsewhere" that listens

void log(const std::string& line) {
    std::lock_guard<std::mutex> lock(log_mutex);
    std::ofstream(log_path, std::ios::app) << line << "\n";
}

std::size_t count(const std::string& text, const std::string& part) {
    std::size_t found = 0;
    for (std::size_t at = text.find(part); at != std::string::npos; at = text.find(part, at + part.size())) ++found;
    return found;
}

void send_all(int fd, const std::string& data) {
    for (std::size_t sent = 0; sent < data.size();) {
        const ssize_t n = send(fd, data.data() + sent, data.size() - sent, 0);
        if (n <= 0) return;
        sent += static_cast<std::size_t>(n);
    }
}

void reply(int fd, const std::string& status, const std::string& body) {
    std::string out = "HTTP/1.1 " + status + "\r\nContent-Type: application/json\r\nConnection: close\r\n";
    if (words.count("chunked")) {
        char size[32];
        std::snprintf(size, sizeof(size), "%zx", body.size());
        out += "Transfer-Encoding: chunked\r\n\r\n" + std::string(size) + "\r\n" + body + "\r\n0\r\n\r\n";
    } else {
        out += "Content-Length: " + std::to_string(body.size()) + "\r\n\r\n" + body;
    }
    send_all(fd, out);
}

void serve(int fd) {
    std::string request;
    char buffer[4096];
    std::size_t header_end = std::string::npos;
    std::size_t length = 0;
    for (;;) {
        header_end = request.find("\r\n\r\n");
        if (header_end != std::string::npos) {
            const std::size_t at = request.find("Content-Length: ");
            length = at < header_end ? std::strtoul(request.c_str() + at + 16, nullptr, 10) : 0;
            if (request.size() >= header_end + 4 + length) break;
        }
        const ssize_t got = recv(fd, buffer, sizeof(buffer), 0);
        if (got <= 0) {
            close(fd);
            return;
        }
        if (other) log("other heard " + std::to_string(got) + " bytes");
        request.append(buffer, static_cast<std::size_t>(got));
    }
    const std::string line = request.substr(0, request.find("\r\n"));
    const std::string body = request.substr(header_end + 4, length);
    const char* key = std::getenv("LLAMA_API_KEY");
    const bool authorized = key && request.find("Authorization: Bearer " + std::string(key) + "\r\n") != std::string::npos;
    log("request " + line + (authorized ? " authorized " : " refused ") + body);
    if (!authorized) {
        reply(fd, "401 Unauthorized", "{}");
    } else if (line.rfind("GET /health ", 0) == 0) {
        reply(fd, words.count("unready") ? "503 Loading" : "200 OK", "{}");
    } else if (!words.count("mute")) {
        if (metal && words.count("slowmetal")) usleep(300000);
        const std::string content = words.count("empty") ? "" : "a word";
        const std::string one = "{\"content\":\"" + content + "\"}";
        if (line.rfind("POST /completion ", 0) == 0) {
            if (body.find("\"shared_prefix\":true") != std::string::npos) {
                std::string all = "[";
                for (std::size_t i = 0; i < count(body, "<|im_start|>assistant"); ++i) all += (i ? "," : "") + one;
                reply(fd, "200 OK", all + "]");
            } else {
                reply(fd, "200 OK", one);
            }
        } else if (line.rfind("POST /v1/chat/completions ", 0) == 0) {
            reply(fd, "200 OK", "{\"choices\":[{\"message\":{\"content\":\"" + content + "\"}}]}");
        } else {
            reply(fd, "404 Not Found", "{}");
        }
    }
    close(fd);
}

}  // namespace

int main(int argc, char** argv) {
    std::string model, arguments;
    int port = 0;
    for (int i = 1; i < argc; ++i) {
        const std::string argument = argv[i];
        arguments += " " + argument;
        if (argument == "-m" && i + 1 < argc) model = argv[i + 1];
        if (argument == "--port" && i + 1 < argc) port = std::atoi(argv[i + 1]);
        if (argument == "--device" && i + 1 < argc) metal = std::strcmp(argv[i + 1], "MTL0") == 0;
    }
    std::ifstream file(model);
    for (std::string word; file >> word;) words.insert(word);
    log_path = model + ".log";
    const char* parent = std::getenv("ZHIYI_PARENT_PID");
    log("start" + arguments);
    log(std::string("environment key=") + (std::getenv("LLAMA_API_KEY") ? "yes" : "no") +
        " parent=" + (parent && std::atoi(parent) == getppid() ? "yes" : "no") + " pid=" + std::to_string(getpid()));
    if (words.count("exit") || (metal && words.count("nometal"))) return 1;
    if (words.count("elsewhere")) {
        const pid_t started_by = getppid();
        const pid_t listening = fork();
        if (listening < 0) return 2;
        if (listening > 0) {
            // Runs, as a server that did not get its port would still be loading, and listens nowhere.
            while (getppid() == started_by) usleep(100000);
            return 0;
        }
        other = true;
        log("other pid=" + std::to_string(getpid()));
    }

    const int listener = socket(AF_INET, SOCK_STREAM, 0);
    sockaddr_in address = {};
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address.sin_port = htons(static_cast<uint16_t>(port));
    if (listener < 0 || bind(listener, reinterpret_cast<sockaddr*>(&address), sizeof(address)) != 0 ||
        listen(listener, 32) != 0) {
        return 2;
    }
    // Ends with the test program, as the patched runtime ends with its parent.
    std::thread([parent_pid = getppid()] {
        for (;;) {
            if (getppid() != parent_pid) {
                if (other) usleep(500000);  // what was sent to it just before is still logged
                _exit(0);
            }
            usleep(100000);
        }
    }).detach();
    for (;;) {
        const int client = accept(listener, nullptr, nullptr);
        if (client < 0) continue;
        if (other) log("other accepted");
        std::thread(serve, client).detach();
    }
}
