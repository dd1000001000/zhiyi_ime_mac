// Copyright (c) 2026 CxxIME Contributors. Apache License 2.0.

#ifndef CXXIME_CONTROL_CLIENT_H_
#define CXXIME_CONTROL_CLIENT_H_

#include <functional>
#include <memory>
#include <string>

#include <cxxime/control_protocol.h>

namespace cxxime {

#ifndef _WIN32
struct ControlSocketOptions;  // ipc/src/control_socket_posix.h
#endif

class ControlClient {
public:
    using SnapshotHandler =
        std::function<void(ConfigGeneration generation, const std::string& config_json)>;

    ControlClient();
    ~ControlClient();

    ControlClient(const ControlClient&) = delete;
    ControlClient& operator=(const ControlClient&) = delete;

    bool start(SnapshotHandler handler, const std::wstring& pipe_name = L"");
#ifndef _WIN32
    // macOS: the Unix domain socket of the server (see control_server.h). The wstring overload
    // takes the channel name (ASCII; an empty one fails with EINVAL). The client reconnects until
    // stop(), with a pause before every attempt (ControlSocketOptions::reconnect_min_ms, doubled
    // up to reconnect_max_ms while connections bring no snapshot). A patch whose result did not
    // come before the connection ended is sent again on the next one; an empty patch or one over
    // CONTROL_MAX_PAYLOAD is ignored.
    bool start(SnapshotHandler handler, const std::string& socket_path,
               const ControlSocketOptions* options = nullptr);
#endif
    void stop();
    void patch_user_config(const std::string& merge_patch_json);
    bool is_running() const;

private:
    class Impl;
    std::unique_ptr<Impl> impl_;
};

// How long a request waits for the server, and one that saves for its answer: the server rebuilds the
// engine and registers the shortcuts first, slow while a dictionary loads.
constexpr int CONTROL_TIMEOUT_MS = 1500;
constexpr int CONTROL_SAVE_TIMEOUT_MS = 10000;

// #134: clear just the server's local input state for applications.
bool clear_app_languages(unsigned long* error_code = nullptr, const std::wstring& pipe_name = L"");

// The server applies the configuration before it answers: `response_timeout_ms` (0: timeout_ms)
// gives it longer than the connection. A wait that runs out reports ERROR_TIMEOUT.
bool replace_user_config(const std::string& config_json, ConfigGeneration* generation = nullptr,
                         unsigned long* error_code = nullptr, int timeout_ms = 1500,
                         const std::wstring& pipe_name = L"", int response_timeout_ms = 0);

// The same with a merge patch (RFC 7386) over the user's settings, waiting for the server to have
// applied it. "{}" changes nothing and applies the settings again (a skin is read again).
bool patch_user_config(const std::string& merge_patch_json, ConfigGeneration* generation = nullptr,
                       unsigned long* error_code = nullptr, int timeout_ms = 1500,
                       const std::wstring& pipe_name = L"", int response_timeout_ms = 0);

// `stop_event` (a HANDLE, optional): the request ends when it is set. A program run as administrator takes no answer
// from a sandboxed one: any program may serve a pipe of this name.
bool send_control_request(ControlMessageType request_type, const std::string& request_payload,
                          ControlMessageType response_type, ControlMessage* response,
                          unsigned long* error_code = nullptr, int timeout_ms = 1500,
                          const std::wstring& pipe_name = L"", int response_timeout_ms = 0,
                          void* stop_event = nullptr);

#ifndef _WIN32
// macOS (the one above ignores `stop_event`): the same over the Unix domain socket `socket_path`. `timeout_ms` covers the connection
// (a server that is not there yet is waited for) and the write; `response_timeout_ms` the answer
// (0: timeout_ms, negative: no limit). On failure `error_code` is an errno value
// (control_error_codes.h): ENOENT / ECONNREFUSED nobody listens, EACCES not the user's socket,
// ETIMEDOUT, ECONNRESET, EILSEQ for an answer that is not a control frame or not of the kind
// asked for, EOVERFLOW for one that announces more than CONTROL_MAX_PAYLOAD.
bool send_control_request(ControlMessageType request_type, const std::string& request_payload,
                          ControlMessageType response_type, ControlMessage* response,
                          unsigned long* error_code, int timeout_ms, const std::string& socket_path,
                          int response_timeout_ms = 0,
                          const ControlSocketOptions* options = nullptr);

bool replace_user_config(const std::string& config_json, ConfigGeneration* generation,
                         unsigned long* error_code, int timeout_ms, const std::string& socket_path,
                         int response_timeout_ms = 0, const ControlSocketOptions* options = nullptr);
#endif

} // namespace cxxime

#endif // CXXIME_CONTROL_CLIENT_H_
