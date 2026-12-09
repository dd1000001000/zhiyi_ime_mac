// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

#include "machine_translation_posix.h"

#include <arpa/inet.h>
#include <fcntl.h>
#include <libproc.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <sys/proc_info.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

#include <algorithm>
#include <cctype>
#include <cerrno>
#include <chrono>
#include <cstdlib>
#include <cstring>

namespace cxxime {
namespace mt {
namespace posix {
namespace {

constexpr int kNiceness = 5;            // BELOW_NORMAL_PRIORITY_CLASS of the Windows build
constexpr int kReapTimeoutMs = 5000;    // as the Windows build waits after ending the job
constexpr std::size_t kMaxResponse = 4u << 20;

using Clock = std::chrono::steady_clock;

int milliseconds_left(Clock::time_point deadline) {
    const auto left = std::chrono::duration_cast<std::chrono::milliseconds>(deadline - Clock::now()).count();
    return left > 0 ? static_cast<int>((std::min)(left, static_cast<decltype(left)>(1000000))) : 0;
}

struct Descriptor {
    int fd = -1;
    explicit Descriptor(int value) : fd(value) {}
    ~Descriptor() {
        if (fd >= 0) close(fd);
    }
    Descriptor(const Descriptor&) = delete;
    Descriptor& operator=(const Descriptor&) = delete;
};

void close_on_exec(int fd) { fcntl(fd, F_SETFD, FD_CLOEXEC); }

// Waits for `events` on fd; false on timeout, cancel or error.
bool wait_fd(int fd, short events, Clock::time_point deadline, const CancelSignal& cancel) {
    for (;;) {
        if (cancel.cancelled()) return false;
        const int left = milliseconds_left(deadline);
        if (left == 0) return false;
        pollfd fds[2] = {{fd, events, 0}, {cancel.fd(), POLLIN, 0}};
        const int ready = poll(fds, 2, left);
        if (ready < 0) {
            if (errno == EINTR) continue;
            return false;
        }
        if (fds[1].revents) return false;
        if (fds[0].revents) return true;  // an error or hang-up shows in the next call on fd
    }
}

// Children that were killed but had not exited when we stopped waiting (it takes the kernel
// holding them); reaped when the next one is started.
std::mutex g_straggler_mutex;
std::vector<pid_t> g_stragglers;

void reap_stragglers() {
    std::lock_guard<std::mutex> lock(g_straggler_mutex);
    g_stragglers.erase(std::remove_if(g_stragglers.begin(), g_stragglers.end(),
                                      [](pid_t pid) { return waitpid(pid, nullptr, WNOHANG) != 0; }),
                       g_stragglers.end());
}

std::vector<std::string> child_environment(const std::vector<std::string>& extra) {
    std::vector<std::string> environment = {"PATH=/usr/bin:/bin:/usr/sbin:/sbin"};
    for (const char* name : {"HOME", "TMPDIR", "USER", "LOGNAME", "LANG", "LC_ALL", "LC_CTYPE"}) {
        const char* value = std::getenv(name);
        if (value && *value) environment.push_back(std::string(name) + "=" + value);
    }
    environment.insert(environment.end(), extra.begin(), extra.end());
    return environment;
}

std::vector<char*> pointers(std::vector<std::string>& strings) {
    std::vector<char*> out;
    out.reserve(strings.size() + 1);
    for (std::string& s : strings) out.push_back(&s[0]);
    out.push_back(nullptr);
    return out;
}

// The value of a header in `head` (lower case), "" when absent.
std::string header_value(const std::string& head, const std::string& name) {
    const std::size_t at = head.find("\r\n" + name + ":");
    if (at == std::string::npos) return {};
    std::size_t begin = at + 2 + name.size() + 1;
    const std::size_t end = head.find("\r\n", begin);
    while (begin < end && (head[begin] == ' ' || head[begin] == '\t')) ++begin;
    return head.substr(begin, end == std::string::npos ? std::string::npos : end - begin);
}

// The body of a chunked response; false while it is not complete (or is not valid).
bool decode_chunked(const std::string& data, std::string* body) {
    body->clear();
    std::size_t at = 0;
    for (;;) {
        const std::size_t line = data.find("\r\n", at);
        if (line == std::string::npos) return false;
        std::size_t size = 0;
        std::size_t digits = 0;
        for (std::size_t i = at; i < line; ++i, ++digits) {
            const int c = std::tolower(static_cast<unsigned char>(data[i]));
            if (c >= '0' && c <= '9') size = size * 16 + static_cast<std::size_t>(c - '0');
            else if (c >= 'a' && c <= 'f') size = size * 16 + static_cast<std::size_t>(c - 'a' + 10);
            else break;
            if (size > kMaxResponse) return false;
        }
        if (digits == 0) return false;
        at = line + 2;
        if (size == 0) return true;
        if (data.size() < at + size + 2) return false;
        body->append(data, at, size);
        at += size + 2;
    }
}

// Whether `data` holds a whole response; `closed`: the server has closed the connection.
bool parse_response(const std::string& data, bool closed, int* status, std::string* body) {
    const std::size_t end = data.find("\r\n\r\n");
    if (end == std::string::npos || data.compare(0, 5, "HTTP/") != 0) return false;
    std::string head = data.substr(0, end + 2);
    std::transform(head.begin(), head.end(), head.begin(),
                   [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
    const std::size_t space = head.find(' ');
    if (space == std::string::npos) return false;
    const int code = std::atoi(head.c_str() + space + 1);
    if (code < 100 || code > 599) return false;
    const std::string rest = data.substr(end + 4);
    if (header_value(head, "transfer-encoding").find("chunked") != std::string::npos) {
        if (!decode_chunked(rest, body)) return false;
    } else if (const std::string length = header_value(head, "content-length"); !length.empty()) {
        const unsigned long long size = std::strtoull(length.c_str(), nullptr, 10);
        if (size > kMaxResponse || rest.size() < size) return false;
        *body = rest.substr(0, static_cast<std::size_t>(size));
    } else {
        if (!closed) return false;
        *body = rest;
    }
    *status = code;
    return true;
}

}  // namespace

// ---- CancelSignal ----

CancelSignal::CancelSignal() {
    if (pipe(pipe_) != 0) {
        pipe_[0] = pipe_[1] = -1;
        return;
    }
    close_on_exec(pipe_[0]);
    close_on_exec(pipe_[1]);
}

CancelSignal::~CancelSignal() {
    for (int fd : pipe_) {
        if (fd >= 0) close(fd);
    }
}

void CancelSignal::cancel() {
    if (cancelled_.exchange(true, std::memory_order_acq_rel)) return;
    if (pipe_[1] >= 0) {
        const char byte = 1;
        while (write(pipe_[1], &byte, 1) < 0 && errno == EINTR) {
        }
    }
}

bool CancelSignal::sleep_ms(int milliseconds) const {
    const Clock::time_point deadline = Clock::now() + std::chrono::milliseconds(milliseconds);
    for (;;) {
        if (cancelled()) return false;
        const int left = milliseconds_left(deadline);
        if (left == 0) return true;
        pollfd fd = {pipe_[0], POLLIN, 0};
        poll(&fd, 1, left);
    }
}

// ---- ChildProcess ----

bool ChildProcess::start(const std::string& program, const std::vector<std::string>& arguments,
                         const std::vector<std::string>& environment, const CancelSignal& cancel,
                         std::string* error) {
    stop();
    reap_stragglers();
    std::vector<std::string> argv_strings = {program};
    argv_strings.insert(argv_strings.end(), arguments.begin(), arguments.end());
    std::vector<std::string> env_strings = child_environment(environment);
    std::vector<char*> argv = pointers(argv_strings);
    std::vector<char*> envp = pointers(env_strings);

    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attributes;
    int failed = posix_spawn_file_actions_init(&actions);
    if (failed == 0) {
        failed = posix_spawnattr_init(&attributes);
        if (failed != 0) posix_spawn_file_actions_destroy(&actions);
    }
    if (failed != 0) {
        if (error) *error = std::string("cannot start llama-server: ") + std::strerror(failed);
        return false;
    }
    // POSIX_SPAWN_CLOEXEC_DEFAULT: only the descriptors the file actions make reach the child.
    posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
    posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0);
    sigset_t all, none;
    sigfillset(&all);
    sigemptyset(&none);
    posix_spawnattr_setsigdefault(&attributes, &all);
    posix_spawnattr_setsigmask(&attributes, &none);
    posix_spawnattr_setflags(&attributes, static_cast<short>(POSIX_SPAWN_CLOEXEC_DEFAULT |
                                                             POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK));
    pid_t pid = 0;
    {
        // Under the lock, so that kill_now() either comes before (nothing is started) or finds it.
        std::lock_guard<std::mutex> lock(mutex_);
        if (cancel.cancelled()) {
            failed = ECANCELED;
        } else {
            failed = posix_spawn(&pid, program.c_str(), &actions, &attributes, argv.data(), envp.data());
            if (failed == 0) pid_ = pid;
        }
    }
    posix_spawnattr_destroy(&attributes);
    posix_spawn_file_actions_destroy(&actions);
    if (failed != 0) {
        if (error) *error = std::string("cannot start llama-server: ") + std::strerror(failed);
        return false;
    }
    setpriority(PRIO_PROCESS, static_cast<id_t>(pid), kNiceness);
    return true;
}

void ChildProcess::reap_locked() {
    if (pid_ <= 0) return;
    pid_t reaped;
    do {
        reaped = waitpid(pid_, nullptr, WNOHANG);
    } while (reaped < 0 && errno == EINTR);
    // ECHILD: somebody else reaped it (SIGCHLD ignored); it is gone either way.
    if (reaped == pid_ || (reaped < 0 && errno == ECHILD)) pid_ = 0;
}

bool ChildProcess::running() {
    std::lock_guard<std::mutex> lock(mutex_);
    reap_locked();
    return pid_ > 0;
}

int ChildProcess::pid() {
    std::lock_guard<std::mutex> lock(mutex_);
    reap_locked();
    return static_cast<int>(pid_);
}

void ChildProcess::kill_now() {
    std::lock_guard<std::mutex> lock(mutex_);
    reap_locked();
    if (pid_ > 0) kill(pid_, SIGKILL);
}

void ChildProcess::stop() {
    std::lock_guard<std::mutex> lock(mutex_);
    reap_locked();
    if (pid_ <= 0) return;
    kill(pid_, SIGKILL);
    const Clock::time_point deadline = Clock::now() + std::chrono::milliseconds(kReapTimeoutMs);
    for (;;) {
        reap_locked();
        if (pid_ <= 0) return;
        if (Clock::now() >= deadline) break;
        usleep(1000);
    }
    std::lock_guard<std::mutex> stragglers(g_straggler_mutex);
    g_stragglers.push_back(pid_);
    pid_ = 0;
}

ChildProcess::Peer ChildProcess::peer_of(int server_port, int client_port) {
    std::lock_guard<std::mutex> lock(mutex_);  // not reaped meanwhile: the pid stays the child's
    reap_locked();
    if (pid_ <= 0) return Peer::kNotYet;
    const int needed = proc_pidinfo(pid_, PROC_PIDLISTFDS, 0, nullptr, 0);
    if (needed <= 0) return Peer::kNotYet;
    std::vector<proc_fdinfo> descriptors(static_cast<std::size_t>(needed) / sizeof(proc_fdinfo) + 32);
    const int got = proc_pidinfo(pid_, PROC_PIDLISTFDS, 0, descriptors.data(),
                                 static_cast<int>(descriptors.size() * sizeof(proc_fdinfo)));
    if (got <= 0) return Peer::kNotYet;
    descriptors.resize(static_cast<std::size_t>(got) / sizeof(proc_fdinfo));
    bool listens = false;
    for (const proc_fdinfo& descriptor : descriptors) {
        if (descriptor.proc_fdtype != PROX_FDTYPE_SOCKET) continue;
        socket_fdinfo info = {};
        if (proc_pidfdinfo(pid_, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &info, sizeof(info)) !=
            static_cast<int>(sizeof(info))) {
            continue;
        }
        if (info.psi.soi_kind != SOCKINFO_TCP) continue;
        const tcp_sockinfo& tcp = info.psi.soi_proto.pri_tcp;
        if (ntohs(static_cast<std::uint16_t>(tcp.tcpsi_ini.insi_lport)) != server_port) continue;
        if (tcp.tcpsi_state == TSI_S_LISTEN) {
            listens = true;
        } else if (ntohs(static_cast<std::uint16_t>(tcp.tcpsi_ini.insi_fport)) == client_port &&
                   tcp.tcpsi_ini.insi_faddr.ina_46.i46a_addr4.s_addr == htonl(INADDR_LOOPBACK)) {
            return Peer::kChild;
        }
    }
    return listens ? Peer::kNotYet : Peer::kForeign;
}

// ---- Loopback ----

int free_port() {
    const Descriptor s(socket(AF_INET, SOCK_STREAM, IPPROTO_TCP));
    if (s.fd < 0) return 0;
    close_on_exec(s.fd);
    sockaddr_in address = {};
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    socklen_t length = sizeof(address);
    if (bind(s.fd, reinterpret_cast<sockaddr*>(&address), sizeof(address)) != 0 ||
        getsockname(s.fd, reinterpret_cast<sockaddr*>(&address), &length) != 0) {
        return 0;
    }
    return ntohs(address.sin_port);
}

std::string LoopbackHttp::request(const char* path, const std::string* body, int timeout_ms, int* status) {
    *status = 0;
    if (!child || !cancel || cancel->cancelled() || port <= 0) return {};
    const Clock::time_point deadline = Clock::now() + std::chrono::milliseconds(timeout_ms);
    const Descriptor s(socket(AF_INET, SOCK_STREAM, IPPROTO_TCP));
    if (s.fd < 0) return {};
    close_on_exec(s.fd);
    const int on = 1;
    setsockopt(s.fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on));
    fcntl(s.fd, F_SETFL, fcntl(s.fd, F_GETFL) | O_NONBLOCK);

    sockaddr_in address = {};
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address.sin_port = htons(static_cast<std::uint16_t>(port));
    if (connect(s.fd, reinterpret_cast<sockaddr*>(&address), sizeof(address)) != 0) {
        if (errno != EINPROGRESS && errno != EINTR) return {};
        if (!wait_fd(s.fd, POLLOUT, deadline, *cancel)) return {};
        int failed = 0;
        socklen_t length = sizeof(failed);
        if (getsockopt(s.fd, SOL_SOCKET, SO_ERROR, &failed, &length) != 0 || failed != 0) return {};
    }
    sockaddr_in local = {};
    socklen_t length = sizeof(local);
    if (getsockname(s.fd, reinterpret_cast<sockaddr*>(&local), &length) != 0) return {};
    const int client_port = ntohs(local.sin_port);
    if (client_port == port) return {};  // nobody listens: TCP connected the port to itself

    // The server accepts at once; it is looked for until it has (less and less often: a server
    // that is stuck is looked at 50 times a second, not 1000).
    for (int pause_ms = 1;; pause_ms = (std::min)(pause_ms * 2, 20)) {
        const ChildProcess::Peer peer = child->peer_of(port, client_port);
        if (peer == ChildProcess::Peer::kChild) break;
        if (peer == ChildProcess::Peer::kForeign && child->running()) {
            foreign.store(true);
            return {};
        }
        if (!child->running() || milliseconds_left(deadline) == 0 || !cancel->sleep_ms(pause_ms)) return {};
    }

    std::string request = std::string(body ? "POST " : "GET ") + path + " HTTP/1.1\r\n" +
                          "Host: 127.0.0.1:" + std::to_string(port) + "\r\n" +
                          "Authorization: Bearer " + key + "\r\n" + "Connection: close\r\n";
    if (body) {
        request += "Content-Type: application/json\r\nContent-Length: " + std::to_string(body->size()) +
                   "\r\n\r\n" + *body;
    } else {
        request += "\r\n";
    }
    for (std::size_t sent = 0; sent < request.size();) {
        const ssize_t n = send(s.fd, request.data() + sent, request.size() - sent, 0);
        if (n > 0) {
            sent += static_cast<std::size_t>(n);
            continue;
        }
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) && wait_fd(s.fd, POLLOUT, deadline, *cancel)) {
            continue;
        }
        return {};
    }

    std::string data, response;
    char buffer[4096];
    for (;;) {
        if (!wait_fd(s.fd, POLLIN, deadline, *cancel)) return {};
        const ssize_t n = recv(s.fd, buffer, sizeof(buffer), 0);
        if (n < 0) {
            if (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK) continue;
            return {};
        }
        data.append(buffer, static_cast<std::size_t>(n));
        if (parse_response(data, n == 0, status, &response)) {
            responses.fetch_add(1);
            return response;
        }
        if (n == 0 || data.size() > kMaxResponse) return {};
    }
}

}  // namespace posix
}  // namespace mt
}  // namespace cxxime
