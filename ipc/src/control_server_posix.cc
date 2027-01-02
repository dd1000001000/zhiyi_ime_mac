// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// ControlServer over a Unix domain socket (the macOS side of ipc/src/control_server.cc, which is
// the Windows pipe server and stays as it is). The messages, the rules for each and the
// generation counters are those of the Windows file; what differs is the transport:
// control_socket_posix.h (framing, deadlines, the stop signal, the owner checks).
//
// One thread accepts; one thread serves each client (as on Windows). A client thread waits for
// the client's next frame, a snapshot to push, or the stop signal, whichever comes first; the
// handlers run on it. A client that sends nothing is dropped after idle_timeout_ms unless it has
// subscribed; a frame that is not complete io_timeout_ms after it began, or a write the client
// does not take in that time, ends the connection.

#include <cxxime/control_server.h>

#include <poll.h>
#include <stdlib.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <cerrno>
#include <cstring>
#include <memory>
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

// The values of control_error_codes.h that the mutation results carry.
constexpr unsigned long kErrorSuccess = 0;
constexpr unsigned long kErrorInvalidData = EILSEQ;
constexpr unsigned long kErrorBufferOverflow = EOVERFLOW;
constexpr unsigned long kErrorGeneral = EIO;

std::uint64_t make_server_epoch() {
    std::uint64_t value = 0;
    arc4random_buf(&value, sizeof(value));
    return value == 0 ? 1 : value;
}

std::vector<std::uint8_t> make_packet(ControlMessageType type, ConfigGeneration generation,
                                      const void* payload = nullptr, std::size_t payload_size = 0) {
    std::vector<std::uint8_t> packet;
    build_control_packet(type, generation, payload, payload_size, &packet);
    return packet;
}

} // namespace

class ControlServer::Impl {
public:
    struct ClientContext {
        // Only a snapshot newer than the last one queued is taken: a subscriber's first snapshot
        // (read under the state lock) and a publication (queued under the clients lock) can
        // arrive here in either order, and the older must never replace the newer, nor the same
        // one be sent twice. Revisions only go up within the life of a server.
        void queue_snapshot(std::uint64_t revision, const std::vector<std::uint8_t>& packet) {
            {
                std::lock_guard<std::mutex> lock(pending_mutex);
                if (revision <= queued_revision) {
                    return;
                }
                queued_revision = revision;
                pending_snapshot = packet;
            }
            publish_wakeup.signal();
        }

        bool take_snapshot(std::vector<std::uint8_t>* packet) {
            std::lock_guard<std::mutex> lock(pending_mutex);
            if (pending_snapshot.empty()) {
                return false;
            }
            packet->swap(pending_snapshot);
            pending_snapshot.clear();
            return true;
        }

        Fd socket;
        Wakeup publish_wakeup;
        std::thread worker;
        std::atomic<bool> subscribed{false};
        std::atomic<bool> finished{false};
        std::mutex pending_mutex;
        std::uint64_t queued_revision = 0;
        std::vector<std::uint8_t> pending_snapshot;
    };

    ~Impl() { stop(); }

    bool start(const std::string& initial_config_json, MutationHandler mutation_handler,
               RequestHandler request_handler, const std::string& socket_path,
               const ControlSocketOptions* options) {
        std::lock_guard<std::mutex> lifecycle(lifecycle_mutex_);
        if (running_.load(std::memory_order_acquire)) {
            errno = EALREADY;
            return false;
        }
        if (initial_config_json.empty()) {
            errno = EINVAL;
            return false;
        }
        // Everything that can be refused is refused before the socket exists.
        std::vector<std::uint8_t> snapshot_packet;
        const ConfigGeneration initial = {make_server_epoch(), 1};
        if (!build_control_packet(ControlMessageType::kConfigSnapshot, initial,
                                  initial_config_json.data(), initial_config_json.size(),
                                  &snapshot_packet)) {
            errno = EOVERFLOW;
            return false;
        }
        if (!stop_wakeup_.ok() || !reap_wakeup_.ok()) {
            errno = EMFILE;
            return false;
        }

        options_ = options ? *options : ControlSocketOptions();
        if (options_.io_timeout_ms < 1) options_.io_timeout_ms = 2000;
        if (options_.idle_timeout_ms < 1) options_.idle_timeout_ms = 30000;
        if (options_.max_clients < 1) options_.max_clients = 1;

        const int rc = control_socket::open_listener(socket_path, options_, &listener_);
        if (rc != 0) {
            errno = rc;
            return false;
        }

        mutation_handler_ = std::move(mutation_handler);
        request_handler_ = std::move(request_handler);
        stop_wakeup_.drain();
        reap_wakeup_.drain();
        {
            std::lock_guard<std::mutex> lock(state_mutex_);
            generation_ = initial;
            snapshot_json_ = initial_config_json;
            snapshot_packet_ = std::move(snapshot_packet);
        }
        running_.store(true, std::memory_order_release);
        try {
            accept_thread_ = std::thread([this]() { accept_loop(); });
        } catch (...) {
            running_.store(false, std::memory_order_release);
            control_socket::close_listener(&listener_);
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

        // One signal ends the wait of the accept thread and of every client thread: the pipe
        // stays readable until the next start().
        stop_wakeup_.signal();
        if (accept_thread_.joinable()) {
            accept_thread_.join();
        }

        std::vector<std::shared_ptr<ClientContext>> clients;
        {
            std::lock_guard<std::mutex> lock(clients_mutex_);
            clients.swap(clients_);
        }
        for (const auto& client : clients) {
            if (client->worker.joinable()) {
                client->worker.join();
            }
        }
        control_socket::close_listener(&listener_);
    }

    ConfigGeneration generation() const {
        std::lock_guard<std::mutex> lock(state_mutex_);
        return generation_;
    }

    std::size_t subscriber_count() const {
        std::lock_guard<std::mutex> lock(clients_mutex_);
        return static_cast<std::size_t>(std::count_if(
            clients_.begin(), clients_.end(), [](const std::shared_ptr<ClientContext>& client) {
                return client->subscribed.load(std::memory_order_acquire) &&
                       !client->finished.load(std::memory_order_acquire);
            }));
    }

    bool publish_snapshot(const std::string& config_json, ConfigGeneration* published_generation,
                          bool republish = false) {
        ConfigGeneration generation;
        {
            std::lock_guard<std::mutex> lock(state_mutex_);
            if (republish && !running_.load(std::memory_order_acquire)) return false;
            generation = generation_;
            if (!republish && config_json == snapshot_json_) {
                if (published_generation) *published_generation = generation;
                return true;
            }

            // Choose the current JSON under the same lock as publication. A resource
            // refresh must not undo a concurrent settings change, even in a pending slot.
            const auto& json = republish ? snapshot_json_ : config_json;
            std::vector<std::uint8_t> packet;
            ++generation.revision;
            if (!build_control_packet(ControlMessageType::kConfigSnapshot, generation,
                                      json.data(), json.size(), &packet)) {
                return false;
            }
            generation_ = generation;
            if (!republish) snapshot_json_ = config_json;
            snapshot_packet_ = std::move(packet);
            std::lock_guard<std::mutex> clients_lock(clients_mutex_);
            for (const auto& client : clients_) {
                if (client->subscribed.load(std::memory_order_acquire) &&
                    !client->finished.load(std::memory_order_acquire)) {
                    client->queue_snapshot(generation.revision, snapshot_packet_);
                }
            }
        }
        if (published_generation) {
            *published_generation = generation;
        }
        return true;
    }

private:
    void reap_finished_clients() {
        std::vector<std::shared_ptr<ClientContext>> finished;
        {
            std::lock_guard<std::mutex> lock(clients_mutex_);
            auto it = clients_.begin();
            while (it != clients_.end()) {
                if ((*it)->finished.load(std::memory_order_acquire)) {
                    finished.push_back(*it);
                    it = clients_.erase(it);
                } else {
                    ++it;
                }
            }
        }
        for (const auto& client : finished) {
            if (client->worker.joinable()) {
                client->worker.join();
            }
        }
    }

    std::size_t client_count() const {
        std::lock_guard<std::mutex> lock(clients_mutex_);
        return clients_.size();
    }

    // Takes every connection that is waiting. A peer that is not the user's, or that has gone
    // again before it could be set up, is dropped and the next one taken.
    void accept_pending() {
        for (;;) {
            const int fd = control_socket::accept_client(listener_.socket.get(), options_);
            if (fd < 0) {
                if (errno == EAGAIN || errno == EWOULDBLOCK) {
                    return;
                }
                if (errno == EACCES || errno == ECONNABORTED || errno == EPROTO) {
                    continue;  // a peer that is not the user's, or one that gave up
                }
                // EMFILE and the like: the connection stays in the queue and the socket stays
                // readable; wait a little (the stop signal ends it) instead of spinning.
                pollfd stop = {stop_wakeup_.read_fd(), POLLIN, 0};
                poll(&stop, 1, 100);
                return;
            }

            auto client = std::make_shared<ClientContext>();
            client->socket.reset(fd);
            reap_finished_clients();
            if (!client->publish_wakeup.ok() || client_count() >= options_.max_clients) {
                continue;  // the socket closes with `client`
            }
            {
                std::lock_guard<std::mutex> lock(clients_mutex_);
                clients_.push_back(client);
            }
            try {
                client->worker = std::thread([this, client]() { client_loop(client); });
            } catch (...) {
                std::lock_guard<std::mutex> lock(clients_mutex_);
                clients_.erase(std::remove(clients_.begin(), clients_.end(), client),
                               clients_.end());
            }
        }
    }

    void accept_loop() {
        while (running_.load(std::memory_order_acquire)) {
            pollfd fds[3] = {{listener_.socket.get(), POLLIN, 0},
                             {stop_wakeup_.read_fd(), POLLIN, 0},
                             {reap_wakeup_.read_fd(), POLLIN, 0}};
            if (poll(fds, 3, -1) < 0) {
                if (errno == EINTR) {
                    continue;
                }
                break;
            }
            if (fds[1].revents != 0) {
                break;
            }
            if (fds[2].revents != 0) {
                reap_wakeup_.drain();
                reap_finished_clients();
            }
            if (fds[0].revents != 0) {
                accept_pending();
            }
        }
        reap_finished_clients();
    }

    void queue_current_snapshot(ClientContext* client) {
        std::lock_guard<std::mutex> lock(state_mutex_);
        client->queue_snapshot(generation_.revision, snapshot_packet_);
    }

    bool write_to(ClientContext* client, const std::vector<std::uint8_t>& packet) {
        return control_socket::write_frame(client->socket.get(), stop_wakeup_.read_fd(),
                                           Deadline::after_ms(options_.io_timeout_ms),
                                           packet) == 0;
    }

    bool handle_message(ClientContext* client, const ControlMessage& message) {
        switch (message.type) {
            case ControlMessageType::kSubscribe: {
                ControlSubscribe subscribe = {};
                if (message.generation != ConfigGeneration{} ||
                    !decode_control_subscribe(message.payload, &subscribe) ||
                    subscribe.process_id == 0 ||
                    (subscribe.pointer_size != 4 && subscribe.pointer_size != 8) ||
                    subscribe.reserved != 0) {
                    return false;
                }
                client->subscribed.store(true, std::memory_order_release);
                queue_current_snapshot(client);
                return true;
            }

            case ControlMessageType::kReplaceUserConfig:
            case ControlMessageType::kPatchUserConfig: {
                if (message.generation == ConfigGeneration{} && !message.payload.empty()) {
                    const UserConfigMutationKind kind =
                        message.type == ControlMessageType::kReplaceUserConfig
                            ? UserConfigMutationKind::kReplace
                            : UserConfigMutationKind::kMergePatch;
                    std::string config_json;
                    unsigned long error_code = kErrorInvalidData;
                    bool succeeded = false;
                    try {
                        succeeded = mutation_handler_ &&
                                    mutation_handler_(kind, message.payload, &config_json,
                                                      &error_code);
                    } catch (...) {
                        succeeded = false;
                        error_code = kErrorGeneral;
                    }
                    ConfigGeneration current = generation();
                    if (succeeded && config_json.empty()) {
                        succeeded = false;
                        error_code = kErrorInvalidData;
                    } else if (succeeded && !publish_snapshot(config_json, &current)) {
                        succeeded = false;
                        error_code = kErrorBufferOverflow;
                    }

                    ControlMutationResult result;
                    result.succeeded = succeeded ? 1U : 0U;
                    result.error_code = succeeded ? kErrorSuccess
                                                  : static_cast<std::uint32_t>(error_code);
                    const auto packet = make_packet(ControlMessageType::kMutationResult, current,
                                                    &result, sizeof(result));
                    return write_to(client, packet);
                }
                return false;
            }

            case ControlMessageType::kPing: {
                if (message.generation != ConfigGeneration{} || !message.payload.empty()) {
                    return false;
                }
                return write_to(client, make_packet(ControlMessageType::kPong, generation()));
            }

            case ControlMessageType::kLexiconRequest:
            case ControlMessageType::kUserBackupRequest:
            case ControlMessageType::kWordListRequest:
            case ControlMessageType::kMcpRequest:
            case ControlMessageType::kMemoryRequest:
            case ControlMessageType::kDataFolderRequest:
            case ControlMessageType::kPluginRequest:
            case ControlMessageType::kUniRequest:
            case ControlMessageType::kOwnVoiceRequest:
            case ControlMessageType::kListToolsRequest:
            case ControlMessageType::kClearAppLanguages: {
                if (message.type == ControlMessageType::kClearAppLanguages && !message.payload.empty()) {
                    return false;
                }
                const ControlMessageType expected_response =
                    message.type == ControlMessageType::kLexiconRequest
                        ? ControlMessageType::kLexiconResult
                    : message.type == ControlMessageType::kUserBackupRequest
                        ? ControlMessageType::kUserBackupResult
                    : message.type == ControlMessageType::kMcpRequest
                        ? ControlMessageType::kMcpResult
                    : message.type == ControlMessageType::kMemoryRequest
                        ? ControlMessageType::kMemoryResult
                    : message.type == ControlMessageType::kDataFolderRequest
                        ? ControlMessageType::kDataFolderResult
                    : message.type == ControlMessageType::kPluginRequest
                        ? ControlMessageType::kPluginResult
                    : message.type == ControlMessageType::kUniRequest
                        ? ControlMessageType::kUniResult
                    : message.type == ControlMessageType::kOwnVoiceRequest
                        ? ControlMessageType::kOwnVoiceResult
                    : message.type == ControlMessageType::kListToolsRequest
                        ? ControlMessageType::kListToolsResult
                    : message.type == ControlMessageType::kClearAppLanguages
                        ? ControlMessageType::kMutationResult
                        : ControlMessageType::kWordListResult;
                ControlMessageType response_type = expected_response;
                std::string response_payload;
                bool handled = false;
                try {
                    handled = message.generation == ConfigGeneration{} && request_handler_ &&
                              request_handler_(message.type, message.payload, &response_type,
                                               &response_payload);
                } catch (...) {
                    handled = false;
                }
                if (!handled || response_type != expected_response || response_payload.empty() ||
                    response_payload.size() > CONTROL_MAX_PAYLOAD) {
                    return false;
                }
                return write_to(client, make_packet(response_type, {}, response_payload.data(),
                                                    response_payload.size()));
            }

            default:
                return true;
        }
    }

    void client_loop(const std::shared_ptr<ClientContext>& client) {
        const int socket_fd = client->socket.get();
        auto idle = Deadline::after_ms(options_.idle_timeout_ms);
        bool connected = true;
        while (connected && running_.load(std::memory_order_acquire)) {
            pollfd fds[3] = {{socket_fd, POLLIN, 0},
                             {client->publish_wakeup.read_fd(), POLLIN, 0},
                             {stop_wakeup_.read_fd(), POLLIN, 0}};
            // A subscriber may stay silent for ever; anyone else has to say something.
            const bool subscribed = client->subscribed.load(std::memory_order_acquire);
            const int n = poll(fds, 3, subscribed ? -1 : idle.poll_timeout_ms());
            if (n < 0) {
                if (errno == EINTR) {
                    continue;
                }
                break;
            }
            if (n == 0) {
                if (!subscribed && idle.expired()) {
                    break;
                }
                continue;
            }
            if (fds[2].revents != 0) {
                break;
            }
            if (fds[1].revents != 0) {
                client->publish_wakeup.drain();
                std::vector<std::uint8_t> packet;
                if (client->take_snapshot(&packet) && !write_to(client.get(), packet)) {
                    break;
                }
            }
            if (fds[0].revents != 0) {
                std::vector<std::uint8_t> packet;
                ControlMessage message;
                if (control_socket::read_frame(socket_fd, stop_wakeup_.read_fd(),
                                               Deadline::after_ms(options_.io_timeout_ms),
                                               &packet) != 0 ||
                    !parse_control_packet(packet.data(), packet.size(), &message)) {
                    break;
                }
                connected = handle_message(client.get(), message);
                idle = Deadline::after_ms(options_.idle_timeout_ms);
            }
        }
        client->finished.store(true, std::memory_order_release);
        reap_wakeup_.signal();
    }

    ControlSocketOptions options_;
    MutationHandler mutation_handler_;
    RequestHandler request_handler_;
    control_socket::Listener listener_;
    Wakeup stop_wakeup_;
    Wakeup reap_wakeup_;
    std::atomic<bool> running_{false};
    std::mutex lifecycle_mutex_;
    std::thread accept_thread_;

    mutable std::mutex state_mutex_;
    ConfigGeneration generation_;
    std::string snapshot_json_;
    std::vector<std::uint8_t> snapshot_packet_;

    mutable std::mutex clients_mutex_;
    std::vector<std::shared_ptr<ClientContext>> clients_;
};

namespace {

// The wstring parameters of the Windows signatures are a channel name here (ASCII only:
// control_socket_path(std::wstring) refuses anything else).
std::string socket_path_for_channel(const std::wstring& channel) {
    return control_socket_path(channel);
}

} // namespace

ControlServer::ControlServer()
    : impl_(new Impl()) {}

ControlServer::~ControlServer() = default;

bool ControlServer::start(const std::string& initial_config_json, MutationHandler mutation_handler,
                          const std::wstring& pipe_name) {
    return start(initial_config_json, std::move(mutation_handler), RequestHandler(), pipe_name);
}

bool ControlServer::start(const std::string& initial_config_json, MutationHandler mutation_handler,
                          RequestHandler request_handler, const std::wstring& pipe_name) {
    const std::string path = socket_path_for_channel(pipe_name);
    if (path.empty()) {
        errno = EINVAL;
        return false;
    }
    return impl_->start(initial_config_json, std::move(mutation_handler),
                        std::move(request_handler), path, nullptr);
}

bool ControlServer::start(const std::string& initial_config_json, MutationHandler mutation_handler,
                          RequestHandler request_handler, const std::string& socket_path,
                          const ControlSocketOptions* options) {
    return impl_->start(initial_config_json, std::move(mutation_handler),
                        std::move(request_handler), socket_path, options);
}

void ControlServer::stop() { impl_->stop(); }

bool ControlServer::publish_snapshot(const std::string& config_json, ConfigGeneration* generation) {
    return impl_->publish_snapshot(config_json, generation);
}

bool ControlServer::republish_snapshot() {
    return impl_->publish_snapshot({}, nullptr, true);
}

ConfigGeneration ControlServer::generation() const { return impl_->generation(); }

std::size_t ControlServer::subscriber_count() const { return impl_->subscriber_count(); }

} // namespace cxxime
