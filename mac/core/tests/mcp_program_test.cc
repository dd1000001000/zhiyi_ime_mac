// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// zhiyi-mcp (tools/zhiyi_mcp) as an AI app starts it: the real program, its standard input and output,
// and a real control socket with a made-up input method behind it.

#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#include <atomic>
#include <chrono>
#include <cstdio>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include <json.hpp>

#include <cxxime/control_server.h>

#include "test_support.h"

extern char** environ;

namespace {

using Json = nlohmann::json;

// What the input method answers, and what it was asked.
struct FakeInputMethod {
    cxxime::ControlServer server;
    std::mutex mutex;
    std::vector<Json> asked;
    Json tools = Json::array({{{"name", "list_settings"}}});
    std::function<bool(const Json&, std::string*)> on_call;

    bool start(const std::string& path) {
        return server.start("{}", [](cxxime::UserConfigMutationKind, const std::string&, std::string*, unsigned long*) { return false; },
                            [this](cxxime::ControlMessageType type, const std::string& payload,
                                   cxxime::ControlMessageType* answer_type, std::string* answer) {
                                CHECK(type == cxxime::ControlMessageType::kMcpRequest);
                                const Json request = Json::parse(payload);
                                std::lock_guard<std::mutex> lock(mutex);
                                asked.push_back(request);
                                *answer_type = cxxime::ControlMessageType::kMcpResult;
                                if (request["operation"] == "tools") {
                                    *answer = Json{{"tools", tools}}.dump();
                                    return true;
                                }
                                return on_call && on_call(request, answer);
                            },
                            path);
    }
    std::vector<Json> calls() {
        std::lock_guard<std::mutex> lock(mutex);
        std::vector<Json> out;
        for (const Json& one : asked) {
            if (one["operation"] == "call") out.push_back(one);
        }
        return out;
    }
};

struct Program {
    pid_t pid = -1;
    int input = -1, output = -1;
    std::string rest;
    int next_id = 1;

    explicit Program(const std::string& socket_path) {
        int in[2], out[2];
        CHECK(::pipe(in) == 0 && ::pipe(out) == 0);
        for (const int fd : {in[1], out[0]}) ::fcntl(fd, F_SETFD, FD_CLOEXEC);
        posix_spawn_file_actions_t actions;
        posix_spawn_file_actions_init(&actions);
        posix_spawn_file_actions_adddup2(&actions, in[0], 0);
        posix_spawn_file_actions_adddup2(&actions, out[1], 1);
        posix_spawn_file_actions_addclose(&actions, in[0]);
        posix_spawn_file_actions_addclose(&actions, out[1]);
        const char* arguments[] = {ZHIYI_MCP_PROGRAM, "--socket", socket_path.c_str(), nullptr};
        CHECK(::posix_spawn(&pid, ZHIYI_MCP_PROGRAM, &actions, nullptr, const_cast<char**>(arguments), environ) == 0);
        posix_spawn_file_actions_destroy(&actions);
        ::close(in[0]);
        ::close(out[1]);
        input = in[1];
        output = out[0];
    }
    ~Program() {
        if (pid > 0) end();
        if (output >= 0) ::close(output);
    }
    // The app closes the input: the program's exit status.
    int end() {
        if (input >= 0) ::close(input);
        input = -1;
        int status = 0;
        for (int i = 0; i < 1000; ++i) {
            if (::waitpid(pid, &status, WNOHANG) == pid) {
                pid = -1;
                return WIFEXITED(status) ? WEXITSTATUS(status) : 1000 + WTERMSIG(status);
            }
            ::usleep(10000);
        }
        ::kill(pid, SIGKILL);
        ::waitpid(pid, &status, 0);
        pid = -1;
        return -1;
    }
    void write(const std::string& text) {
        for (std::size_t done = 0; done < text.size();) {
            const ssize_t n = ::write(input, text.data() + done, text.size() - done);
            if (n <= 0) return;
            done += static_cast<std::size_t>(n);
        }
    }
    // The next message, null after `timeout_ms` without one.
    Json read(int timeout_ms = 15000) {
        const auto due = std::chrono::steady_clock::now() + std::chrono::milliseconds(timeout_ms);
        for (;;) {
            const std::size_t line = rest.find('\n');
            if (line != std::string::npos) {
                const Json message = Json::parse(rest.substr(0, line), nullptr, false);
                rest.erase(0, line + 1);
                CHECK(message.is_object());  // nothing else goes to the output
                return message;
            }
            const auto left = std::chrono::duration_cast<std::chrono::milliseconds>(due - std::chrono::steady_clock::now()).count();
            pollfd ready = {output, POLLIN, 0};
            if (left <= 0 || ::poll(&ready, 1, static_cast<int>(left)) <= 0) return nullptr;
            char buffer[4096];
            const ssize_t n = ::read(output, buffer, sizeof(buffer));
            if (n <= 0) return nullptr;
            rest.append(buffer, static_cast<std::size_t>(n));
        }
    }
    // The answer to one request; the notifications before it are counted.
    int notified = 0;
    Json ask(const std::string& method, const Json& params = Json::object()) {
        const int id = next_id++;
        write(Json{{"jsonrpc", "2.0"}, {"id", id}, {"method", method}, {"params", params}}.dump() + "\n");
        for (;;) {
            const Json message = read();
            if (message.is_null()) return nullptr;
            if (message.contains("id") && message["id"] == id) return message;
            CHECK(message["method"] == "notifications/tools/list_changed");
            ++notified;
        }
    }
    Json initialize() {
        const Json answer = ask("initialize", {{"protocolVersion", "2025-06-18"}, {"clientInfo", {{"name", "Test app"}}}});
        write("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}\n");
        return answer;
    }
    Json call(const std::string& name, const Json& arguments = Json::object()) {
        return ask("tools/call", {{"name", name}, {"arguments", arguments}});
    }
};

// The code of a tool's error, "" for a result.
std::string tool_error(const Json& answer) {
    if (!answer.is_object() || !answer.contains("result")) return "no result";
    if (!answer["result"].value("isError", false)) return "";
    return Json::parse(answer["result"]["content"][0]["text"].get<std::string>())["code"];
}

struct Folder {
    std::string path = test_support::make_temp_dir("zmcp");
    std::string socket = path + "/s.sock";
    ~Folder() { test_support::remove_tree(path); }
};

void test_protocol() {
    Folder folder;
    FakeInputMethod ime;
    CHECK(ime.start(folder.socket));
    Program program(folder.socket);
    const Json hello = program.initialize();
    CHECK(hello["result"]["protocolVersion"] == "2025-06-18");
    CHECK(hello["result"]["capabilities"]["tools"]["listChanged"] == true);
    const std::string instructions = hello["result"]["instructions"];
    CHECK(instructions.find("macOS") != std::string::npos && instructions.find("Windows") == std::string::npos);
    CHECK(program.ask("ping")["result"].empty());
    CHECK(program.ask("resources/list")["error"]["code"] == -32601);
    program.write("not json\n");
    CHECK(program.read()["error"]["code"] == -32700);
    program.write("[]\n\r\n");
    CHECK(program.read()["error"]["code"] == -32600);
    program.write(std::string(2 * 1024 * 1024, 'x') + "\n");
    CHECK(program.read()["error"]["code"] == -32600);
    CHECK(program.ask("ping").contains("result"));  // the lines after it are read
    CHECK(program.ask("tools/list")["result"]["tools"] == ime.tools);
    CHECK(program.end() == 0);
}

void test_calls() {
    Folder folder;
    FakeInputMethod ime;
    ime.on_call = [](const Json& request, std::string* answer) {
        const std::string name = request["name"];
        if (name == "broken") return false;  // the connection ends without an answer
        if (name == "nothing") *answer = "{}";
        else if (name == "refused") *answer = R"({"error":{"code":"method_off","message":"no"}})";
        else if (name == "unknown") *answer = R"({"error":{"code":"unknown_method","message":"There is no such method"}})";
        else *answer = Json{{"result", {{"seen", request["arguments"]}}}}.dump();
        return true;
    };
    CHECK(ime.start(folder.socket));
    Program program(folder.socket);
    program.initialize();
    const Json arguments = {{"changes", {{{"name", "engine.page_size"}, {"value", "7"}}}}};
    const Json answer = program.call("change_appearance", arguments);
    CHECK(tool_error(answer).empty());
    CHECK((Json::parse(answer["result"]["content"][0]["text"].get<std::string>()) == Json{{"seen", arguments}}));
    CHECK(ime.calls().back()["client"] == "Test app");
    CHECK(tool_error(program.call("refused")) == "method_off");
    CHECK(program.call("unknown")["error"]["code"] == -32602);
    // Sent and not answered: it may have been done, and it is not sent again.
    const std::size_t before = ime.calls().size();
    CHECK(tool_error(program.call("broken")) == "unknown_result");
    CHECK(ime.calls().size() == before + 1);
    CHECK(tool_error(program.call("nothing")) == "unknown_result");
    // Over what a control message takes: not sent.
    CHECK(tool_error(program.call("change_typing", {{"x", std::string(70000, 'x')}})) == "too_many");
    CHECK(program.ask("tools/call", {{"name", "list_settings"}, {"arguments", "x"}})["error"]["code"] == -32602);
    CHECK(ime.calls().size() == before + 2);
}

void test_not_running() {
    Folder folder;
    Program program(folder.socket);
    CHECK(program.initialize().contains("result"));
    CHECK(program.ask("tools/list")["result"]["tools"].empty());
    const Json answer = program.call("list_settings");
    CHECK(tool_error(answer) == "not_running");
    CHECK(answer.dump().find("computer") == std::string::npos);
    {
        // It starts later: the app is told that there are methods now.
        FakeInputMethod ime;
        CHECK(ime.start(folder.socket));
        const Json told = program.read();
        CHECK(told["method"] == "notifications/tools/list_changed");
        CHECK(program.ask("tools/list")["result"]["tools"] == ime.tools);
        // The user opens another one.
        {
            std::lock_guard<std::mutex> lock(ime.mutex);
            ime.tools.push_back({{"name", "change_keys"}});
        }
        CHECK(ime.server.publish_snapshot(R"({"playground":{}})"));
        CHECK(program.read()["method"] == "notifications/tools/list_changed");
        CHECK(program.ask("tools/list")["result"]["tools"].size() == 2);
        // A snapshot without a change of the methods is not told.
        CHECK(ime.server.publish_snapshot("{}"));
        CHECK(program.read(500).is_null());
        ime.server.stop();
    }
    CHECK(tool_error(program.call("list_settings")) == "not_running");
    CHECK(program.end() == 0);
}

// A folder that others can write to: whoever answers there is not asked.
void test_foreign_folder() {
    Folder folder;
    FakeInputMethod ime;
    CHECK(ime.start(folder.socket));
    CHECK(::chmod(folder.path.c_str(), 0777) == 0);
    Program program(folder.socket);
    program.initialize();
    CHECK(tool_error(program.call("list_settings")) == "not_running");
    CHECK(ime.asked.empty());
    CHECK(::chmod(folder.path.c_str(), 0700) == 0);
}

void test_app_is_gone() {
    Folder folder;
    Program program(folder.socket);
    program.initialize();
    ::close(program.output);
    program.output = -1;
    program.write("{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"ping\"}\n");
    CHECK(program.end() == 0);  // not SIGPIPE
}

}  // namespace

int main() {
    ::signal(SIGPIPE, SIG_IGN);
    test_protocol();
    test_calls();
    test_not_running();
    test_foreign_folder();
    test_app_is_gone();
    std::printf("%d failures\n", test_support::failures().load());
    return test_support::failures() == 0 ? 0 : 1;
}
