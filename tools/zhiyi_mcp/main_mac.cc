// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// zhiyi-mcp on macOS (main.cc is the Windows one): an MCP server on standard input and output, one JSON
// message per line. It ends when the app closes the input. Only protocol messages go to standard output.
// It is in the input method's application (Contents/Helpers), whose Info.plist names the control socket.

#include <cerrno>
#include <csignal>
#include <cstddef>
#include <string>
#include <vector>

#include <unistd.h>

#include "control_socket_posix.h"
#include "mac_helper_application.h"
#include "mcp_server.h"

namespace {

constexpr std::size_t kMaxLineBytes = 1024 * 1024;

void write_line(const std::string& line) {
    const std::string text = line + "\n";
    std::size_t done = 0;
    while (done < text.size()) {
        const ssize_t written = ::write(STDOUT_FILENO, text.data() + done, text.size() - done);
        if (written < 0 && errno == EINTR) continue;
        if (written <= 0) return;
        done += static_cast<std::size_t>(written);
    }
}

} // namespace

int main(int argc, char** argv) {
    std::signal(SIGPIPE, SIG_IGN);  // the app may close the output first
    std::string socket_path;
#ifdef ZHIYI_MCP_SOCKET_OPTION
    // --socket <path>: another control socket than the application's, for tests.
    if (argc == 3 && std::string(argv[1]) == "--socket") socket_path = argv[2];
#else
    (void)argc;
    (void)argv;
#endif
    if (socket_path.empty()) {
        socket_path = cxxime::control_socket_path(cxxime::mac_helper::read_application().channel);
    }

    cxxime::McpServer server(write_line, socket_path);
    std::vector<char> buffer(64 * 1024);
    std::string line;
    bool too_long = false;
    const auto end_line = [&]() {
        if (!line.empty() && line.back() == '\r') line.pop_back();
        if (too_long) server.reject_long_line();
        else if (!line.empty()) server.handle_line(line);
        line.clear();
        too_long = false;
    };
    for (;;) {
        const ssize_t read = ::read(STDIN_FILENO, buffer.data(), buffer.size());
        if (read < 0 && errno == EINTR) continue;
        if (read <= 0) break;
        for (ssize_t i = 0; i < read; ++i) {
            const char c = buffer[static_cast<std::size_t>(i)];
            if (c == '\n') {
                end_line();
            } else if (line.size() < kMaxLineBytes) {
                line += c;
            } else {
                too_long = true;
            }
        }
    }
    end_line();
    return 0;
}
