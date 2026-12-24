// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

#include <cxxime/mcp_control.h>

#include <utility>

#ifdef _WIN32
#include <windows.h>
#else
#include <cstdint>
#include <vector>
#endif

#include <cxxime/control_client.h>
#ifndef _WIN32
#include "control_socket_posix.h"
#endif

namespace cxxime {

#ifdef _WIN32
McpAnswer send_mcp_request(const std::string& request_json, std::string* answer_json, int answer_timeout_ms,
                           const std::wstring& pipe_name) {
    if (request_json.size() > CONTROL_MAX_PAYLOAD) return McpAnswer::kNotRunning;
    ControlMessage answer;
    unsigned long error = ERROR_SUCCESS;
    if (send_control_request(ControlMessageType::kMcpRequest, request_json, ControlMessageType::kMcpResult, &answer,
                             &error, CONTROL_TIMEOUT_MS, pipe_name, answer_timeout_ms)) {
        *answer_json = std::move(answer.payload);
        return McpAnswer::kAnswered;
    }
    // What connecting to the pipe reports; after that it is ERROR_TIMEOUT or a broken pipe.
    const bool not_connected = error == ERROR_FILE_NOT_FOUND || error == ERROR_SEM_TIMEOUT ||
                               error == ERROR_PIPE_BUSY || error == ERROR_ACCESS_DENIED;
    return not_connected ? McpAnswer::kNotRunning : McpAnswer::kUnknown;
}
#else
// Over the control socket (mac/control/README.md), with its checks: the folder is the user's own and
// so is the process that answers. Not send_control_request: its errno does not say whether the
// request was on its way already, and a request that was may have changed something.
McpAnswer send_mcp_request(const std::string& request_json, std::string* answer_json, int answer_timeout_ms,
                           const std::string& socket_path) {
    using control_socket::Deadline;
    std::vector<std::uint8_t> packet;
    if (request_json.size() > CONTROL_MAX_PAYLOAD ||
        !build_control_packet(ControlMessageType::kMcpRequest, {}, request_json.data(), request_json.size(), &packet)) {
        return McpAnswer::kNotRunning;
    }
    control_socket::Fd socket;
    if (control_socket::connect_socket(socket_path, ControlSocketOptions(), Deadline::after_ms(CONTROL_TIMEOUT_MS), -1,
                                       &socket) != 0) {
        return McpAnswer::kNotRunning;
    }
    ControlMessage answer;
    if (control_socket::write_frame(socket.get(), -1, Deadline::after_ms(CONTROL_TIMEOUT_MS), packet) != 0 ||
        control_socket::read_frame(socket.get(), -1, Deadline::after_ms(answer_timeout_ms), &packet) != 0 ||
        !parse_control_packet(packet.data(), packet.size(), &answer) || answer.type != ControlMessageType::kMcpResult) {
        return McpAnswer::kUnknown;
    }
    *answer_json = std::move(answer.payload);
    return McpAnswer::kAnswered;
}
#endif

} // namespace cxxime
