// Copyright (c) 2026 CxxIME Contributors. Apache License 2.0.

#ifndef CXXIME_CONTROL_SERVER_H_
#define CXXIME_CONTROL_SERVER_H_

#include <cstddef>
#include <functional>
#include <memory>
#include <string>

#include <cxxime/control_protocol.h>

namespace cxxime {

#ifndef _WIN32
struct ControlSocketOptions;  // ipc/src/control_socket_posix.h
#endif

class ControlServer {
public:
    using MutationHandler =
        std::function<bool(UserConfigMutationKind kind, const std::string& payload,
                           std::string* config_json, unsigned long* error_code)>;
    using RequestHandler =
        std::function<bool(ControlMessageType request_type, const std::string& payload,
                           ControlMessageType* response_type,
                           std::string* response_payload)>;

    ControlServer();
    ~ControlServer();

    ControlServer(const ControlServer&) = delete;
    ControlServer& operator=(const ControlServer&) = delete;

    bool start(const std::string& initial_config_json, MutationHandler mutation_handler,
               const std::wstring& pipe_name = L"");
    bool start(const std::string& initial_config_json, MutationHandler mutation_handler,
               RequestHandler request_handler, const std::wstring& pipe_name = L"");
#ifndef _WIN32
    // macOS: the control channel is a Unix domain socket (ipc/src/control_socket_posix.h).
    // `socket_path` is absolute, e.g. control_socket_path("dev"); its folder must be the user's
    // and mode 0700. `options` (nullptr: the defaults) is for tests. start() fails (false, the
    // reason in errno) when the folder is not acceptable, when another server owns the socket
    // (EADDRINUSE), when something that is not a stale socket is at the path (EEXIST), or when
    // "<socket_path>.lock" is a link (ELOOP) or not a regular file of the user (EACCES).
    // The wstring overloads above take the channel name ("dev", "release") on macOS and fail
    // (EINVAL) for an empty or invalid one (any character outside ASCII included). stop() must
    // not be called from a handler.
    bool start(const std::string& initial_config_json, MutationHandler mutation_handler,
               RequestHandler request_handler, const std::string& socket_path,
               const ControlSocketOptions* options = nullptr);
#endif
    void stop();

    bool publish_snapshot(const std::string& config_json, ConfigGeneration* generation = nullptr);
    // Resource availability changed independently of the settings JSON.
    bool republish_snapshot();
    ConfigGeneration generation() const;
    std::size_t subscriber_count() const;

private:
    class Impl;
    std::unique_ptr<Impl> impl_;
};

} // namespace cxxime

#endif // CXXIME_CONTROL_SERVER_H_
