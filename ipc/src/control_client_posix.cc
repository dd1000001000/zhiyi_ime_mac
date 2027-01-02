// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// ControlClient and the one-request calls over a Unix domain socket (the macOS side of
// ipc/src/control_client.cc, which is the Windows pipe client and stays as it is). Same messages
// and same rules for what a reply must look like; the transport is control_socket_posix.h.
//
// Errors are errno values (control_error_codes.h), not Win32 codes.

#include <cxxime/control_client.h>

#include <poll.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <cerrno>
#include <cstdint>
#include <cstring>
#include <deque>
#include <mutex>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include "control_socket_posix.h"

namespace cxxime {
namespace {

using control_socket::Deadline;
using control_socket::Fd;
using control_socket::Wakeup;

constexpr int kConnectSliceMs = 50;

ControlSocketOptions normalized(const ControlSocketOptions* options) {
    ControlSocketOptions result = options ? *options : ControlSocketOptions();
    if (result.io_timeout_ms < 1) {
        result.io_timeout_ms = 2000;
    }
    if (result.reconnect_min_ms < 1) {
        result.reconnect_min_ms = 100;
    }
    if (result.reconnect_max_ms < result.reconnect_min_ms) {
        result.reconnect_max_ms = result.reconnect_min_ms;
    }
    return result;
}

// The wstring parameters of the Windows signatures are a channel name here (ASCII only).
std::string socket_path_for_channel(const std::wstring& channel) {
    return control_socket_path(channel);
}

} // namespace

class ControlClient::Impl {
public:
    ~Impl() { stop(); }

    bool start(SnapshotHandler handler, const std::string& socket_path,
               const ControlSocketOptions* options) {
        std::lock_guard<std::mutex> lifecycle(lifecycle_mutex_);
        if (running_.load(std::memory_order_acquire)) {
            errno = EALREADY;
            return false;
        }
        if (!stop_wakeup_.ok() || !mutation_wakeup_.ok()) {
            errno = EMFILE;
            return false;
        }
        std::string directory;
        const int rc = control_socket::split_socket_path(socket_path, &directory, nullptr);
        if (rc != 0) {
            errno = rc;
            return false;
        }
        handler_ = std::move(handler);
        socket_path_ = socket_path;
        options_ = normalized(options);
        stop_wakeup_.drain();
        mutation_wakeup_.drain();
        running_.store(true, std::memory_order_release);
        try {
            worker_ = std::thread([this]() { run(); });
        } catch (...) {
            running_.store(false, std::memory_order_release);
            errno = EAGAIN;
            return false;
        }
        return true;
    }

    void stop() {
        std::lock_guard<std::mutex> lifecycle(lifecycle_mutex_);
        if (!running_.exchange(false)) {
            return;
        }
        stop_wakeup_.signal();
        if (worker_.joinable()) {
            worker_.join();
        }
    }

    void patch_user_config(const std::string& merge_patch_json) {
        if (merge_patch_json.empty() || merge_patch_json.size() > CONTROL_MAX_PAYLOAD) {
            return;
        }
        {
            std::lock_guard<std::mutex> lock(mutation_mutex_);
            pending_patches_.push_back(merge_patch_json);
        }
        if (running_.load(std::memory_order_acquire)) {
            mutation_wakeup_.signal();
        }
    }

    bool is_running() const { return running_.load(std::memory_order_acquire); }

private:
    bool write_packet(int fd, const std::vector<std::uint8_t>& packet) {
        return control_socket::write_frame(fd, stop_wakeup_.read_fd(),
                                           Deadline::after_ms(options_.io_timeout_ms),
                                           packet) == 0;
    }

    bool send_subscribe(int fd) {
        ControlSubscribe subscribe;
        subscribe.process_id = static_cast<std::uint32_t>(getpid());
        subscribe.pointer_size = static_cast<std::uint16_t>(sizeof(void*));

        std::vector<std::uint8_t> packet;
        if (!build_control_packet(ControlMessageType::kSubscribe, {}, &subscribe, sizeof(subscribe),
                                  &packet)) {
            return false;
        }
        return write_packet(fd, packet);
    }

    // One frame of the server. `got_snapshot` is set when a valid snapshot was handed over.
    bool process_message(const std::vector<std::uint8_t>& packet, bool* got_snapshot) {
        ControlMessage message;
        if (!parse_control_packet(packet.data(), packet.size(), &message)) {
            return false;
        }
        if (message.type == ControlMessageType::kConfigSnapshot) {
            if (message.generation.server_epoch == 0 || message.generation.revision == 0 ||
                message.payload.empty()) {
                return false;
            }
            *got_snapshot = true;
            if (handler_) {
                handler_(message.generation, message.payload);
            }
        } else if (message.type == ControlMessageType::kMutationResult) {
            ControlMutationResult result = {};
            if (!decode_control_mutation_result(message.payload, &result)) {
                return false;
            }
            {
                // A result answers the patch in flight. One that comes when none is (a server
                // that answers twice) is a broken server: the connection ends, and the queued
                // patch is sent on the next one instead of being taken as done.
                std::lock_guard<std::mutex> lock(mutation_mutex_);
                if (!patch_in_flight_ || pending_patches_.empty()) {
                    return false;
                }
                pending_patches_.pop_front();
                patch_in_flight_ = false;
                if (!pending_patches_.empty()) {
                    mutation_wakeup_.signal();
                }
            }
        }
        return true;
    }

    bool send_next_patch(int fd) {
        std::string patch;
        {
            std::lock_guard<std::mutex> lock(mutation_mutex_);
            if (patch_in_flight_ || pending_patches_.empty()) {
                return true;
            }
            patch = pending_patches_.front();
            patch_in_flight_ = true;
        }

        std::vector<std::uint8_t> packet;
        if (!build_control_packet(ControlMessageType::kPatchUserConfig, {}, patch.data(),
                                  patch.size(), &packet) ||
            !write_packet(fd, packet)) {
            std::lock_guard<std::mutex> lock(mutation_mutex_);
            patch_in_flight_ = false;
            return false;
        }
        return true;
    }

    // Serves one connection until it ends. True when the server delivered a snapshot over it
    // (a healthy connection), false for one that was closed or broken before that.
    bool connected_loop(int fd) {
        bool got_snapshot = false;
        if (!send_subscribe(fd)) {
            return false;
        }
        {
            std::lock_guard<std::mutex> lock(mutation_mutex_);
            if (!pending_patches_.empty()) {
                mutation_wakeup_.signal();
            }
        }

        while (running_.load(std::memory_order_acquire)) {
            pollfd fds[3] = {{fd, POLLIN, 0},
                             {mutation_wakeup_.read_fd(), POLLIN, 0},
                             {stop_wakeup_.read_fd(), POLLIN, 0}};
            if (poll(fds, 3, -1) < 0) {
                if (errno == EINTR) {
                    continue;
                }
                break;
            }
            if (fds[2].revents != 0) {
                break;
            }
            // The server's frame first: a result read here is matched with the patch that is in
            // flight now, before the next patch is sent.
            if (fds[0].revents != 0) {
                std::vector<std::uint8_t> packet;
                if (control_socket::read_frame(fd, stop_wakeup_.read_fd(),
                                               Deadline::after_ms(options_.io_timeout_ms),
                                               &packet) != 0 ||
                    !process_message(packet, &got_snapshot)) {
                    break;
                }
            }
            if (fds[1].revents != 0) {
                mutation_wakeup_.drain();
                if (!send_next_patch(fd)) {
                    break;
                }
            }
        }
        // A patch whose result did not come is sent again on the next connection (a merge
        // patch applied twice gives the same configuration).
        std::lock_guard<std::mutex> lock(mutation_mutex_);
        patch_in_flight_ = false;
        return got_snapshot;
    }

    void run() {
        const int min_pause_ms = options_.reconnect_min_ms;
        const int max_pause_ms = options_.reconnect_max_ms;
        int pause_ms = min_pause_ms;
        while (running_.load(std::memory_order_acquire)) {
            Fd socket;
            const int rc = control_socket::connect_socket(
                socket_path_, options_, Deadline::after_ms(kConnectSliceMs),
                stop_wakeup_.read_fd(), &socket);
            // Only a connection that brought a snapshot is a success. One that was accepted and
            // closed again (a server that is full, a socket that is no control server) is a
            // failed attempt like a refused one: without the pause the client would reconnect as
            // fast as the server accepts.
            if (rc == 0 && connected_loop(socket.get())) {
                pause_ms = min_pause_ms;
            }
            socket.reset();
            // Always a pause before the next try; the stop signal ends it.
            if (control_socket::wait_fd(stop_wakeup_.read_fd(), POLLIN, -1,
                                        Deadline::after_ms(pause_ms)) == 0) {
                break;
            }
            pause_ms = pause_ms > max_pause_ms / 2 ? max_pause_ms : pause_ms * 2;
        }
    }

    std::mutex lifecycle_mutex_;
    Wakeup stop_wakeup_;
    Wakeup mutation_wakeup_;
    std::atomic<bool> running_{false};
    std::thread worker_;
    SnapshotHandler handler_;
    std::string socket_path_;
    ControlSocketOptions options_;
    std::mutex mutation_mutex_;
    std::deque<std::string> pending_patches_;
    bool patch_in_flight_ = false;
};

ControlClient::ControlClient()
    : impl_(new Impl()) {}

ControlClient::~ControlClient() = default;

bool ControlClient::start(SnapshotHandler handler, const std::wstring& pipe_name) {
    const std::string path = socket_path_for_channel(pipe_name);
    if (path.empty()) {
        errno = EINVAL;
        return false;
    }
    return impl_->start(std::move(handler), path, nullptr);
}

bool ControlClient::start(SnapshotHandler handler, const std::string& socket_path,
                          const ControlSocketOptions* options) {
    return impl_->start(std::move(handler), socket_path, options);
}

void ControlClient::stop() { impl_->stop(); }

void ControlClient::patch_user_config(const std::string& merge_patch_json) {
    impl_->patch_user_config(merge_patch_json);
}

bool ControlClient::is_running() const { return impl_->is_running(); }

namespace {

bool request_on_socket(ControlMessageType request_type, const std::string& request_payload,
                       ControlMessageType response_type, ControlMessage* response,
                       unsigned long* error_code, int timeout_ms, const std::string& socket_path,
                       int response_timeout_ms, const ControlSocketOptions* options) {
    auto fail = [&](int code) {
        if (error_code) {
            *error_code = static_cast<unsigned long>(code);
        }
        return false;
    };
    if (!response || request_payload.size() > CONTROL_MAX_PAYLOAD) {
        return fail(EILSEQ);
    }
    const ControlSocketOptions resolved = normalized(options);

    Fd socket;
    int rc = control_socket::connect_socket(socket_path, resolved, Deadline::after_ms(timeout_ms),
                                            -1, &socket);
    if (rc != 0) {
        return fail(rc);
    }

    std::vector<std::uint8_t> request;
    if (!build_control_packet(request_type, {}, request_payload.data(), request_payload.size(),
                              &request)) {
        return fail(EILSEQ);
    }
    rc = control_socket::write_frame(socket.get(), -1, Deadline::after_ms(timeout_ms), request);
    if (rc != 0) {
        return fail(rc);
    }

    std::vector<std::uint8_t> packet;
    const int read_timeout =
        response_timeout_ms < 0 ? -1 : (response_timeout_ms > 0 ? response_timeout_ms : timeout_ms);
    rc = control_socket::read_frame(socket.get(), -1, Deadline::after_ms(read_timeout), &packet);
    if (rc != 0) {
        return fail(rc);
    }
    if (!parse_control_packet(packet.data(), packet.size(), response) ||
        response->type != response_type) {
        return fail(EILSEQ);
    }
    return true;
}

} // namespace

bool send_control_request(ControlMessageType request_type, const std::string& request_payload,
                          ControlMessageType response_type, ControlMessage* response,
                          unsigned long* error_code, int timeout_ms, const std::wstring& pipe_name,
                          int response_timeout_ms, void* /*stop_event*/) {
    const std::string path = socket_path_for_channel(pipe_name);
    if (path.empty()) {
        if (error_code) {
            *error_code = EINVAL;
        }
        return false;
    }
    return request_on_socket(request_type, request_payload, response_type, response, error_code,
                             timeout_ms, path, response_timeout_ms, nullptr);
}

bool send_control_request(ControlMessageType request_type, const std::string& request_payload,
                          ControlMessageType response_type, ControlMessage* response,
                          unsigned long* error_code, int timeout_ms, const std::string& socket_path,
                          int response_timeout_ms, const ControlSocketOptions* options) {
    return request_on_socket(request_type, request_payload, response_type, response, error_code,
                             timeout_ms, socket_path, response_timeout_ms, options);
}

namespace {

bool send_mutation(ControlMessageType type, const std::string& payload, ConfigGeneration* generation,
                   unsigned long* error_code, int timeout_ms, const std::string& socket_path,
                   int response_timeout_ms, const ControlSocketOptions* options) {
    if (type != ControlMessageType::kClearAppLanguages && payload.empty()) {
        if (error_code) {
            *error_code = EILSEQ;
        }
        return false;
    }

    ControlMessage message;
    const bool transaction_ok = request_on_socket(
        type, payload, ControlMessageType::kMutationResult, &message, error_code, timeout_ms,
        socket_path, response_timeout_ms, options);
    ControlMutationResult result = {};
    bool ok = transaction_ok && decode_control_mutation_result(message.payload, &result);
    if (transaction_ok && !ok && error_code) {
        *error_code = EILSEQ;
    }
    if (ok) {
        if (generation) {
            *generation = message.generation;
        }
        if (error_code) {
            *error_code = result.error_code;
        }
        ok = result.succeeded != 0;
    }
    return ok;
}

} // namespace

bool replace_user_config(const std::string& config_json, ConfigGeneration* generation,
                         unsigned long* error_code, int timeout_ms, const std::wstring& pipe_name,
                         int response_timeout_ms) {
    const std::string path = socket_path_for_channel(pipe_name);
    if (path.empty()) {
        if (error_code) {
            *error_code = EINVAL;
        }
        return false;
    }
    return send_mutation(ControlMessageType::kReplaceUserConfig, config_json, generation, error_code,
                         timeout_ms, path, response_timeout_ms, nullptr);
}

bool replace_user_config(const std::string& config_json, ConfigGeneration* generation,
                         unsigned long* error_code, int timeout_ms, const std::string& socket_path,
                         int response_timeout_ms, const ControlSocketOptions* options) {
    return send_mutation(ControlMessageType::kReplaceUserConfig, config_json, generation, error_code,
                         timeout_ms, socket_path, response_timeout_ms, options);
}

bool clear_app_languages(unsigned long* error_code, const std::wstring& pipe_name) {
    const std::string path = socket_path_for_channel(pipe_name);
    if (path.empty()) {
        if (error_code) {
            *error_code = EINVAL;
        }
        return false;
    }
    return send_mutation(ControlMessageType::kClearAppLanguages, {}, nullptr, error_code,
                         CONTROL_TIMEOUT_MS, path, CONTROL_SAVE_TIMEOUT_MS, nullptr);
}

} // namespace cxxime
