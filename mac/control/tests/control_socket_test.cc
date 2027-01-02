// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The control channel over a Unix domain socket (ipc/src/control_*_posix.*): real sockets in a
// temporary folder of their own, real threads, real child processes for the stale-socket cases.
// What is covered and what cannot be: mac/control/README.md.
//
//   control_socket_test                  every test
//   control_socket_test name [name...]   the named tests
//   control_socket_test --list
//
// A wait that must end is run through must_finish(): when it does not, the process says HANG and
// exits with status 3 instead of waiting for ctest. The test never ignores SIGPIPE.

#include <dirent.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <spawn.h>
#include <sys/file.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <memory>
#include <future>
#include <mutex>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include <cxxime/control_client.h>
#include <cxxime/control_server.h>

#include "control_socket_posix.h"

extern char** environ;

using namespace cxxime;
using namespace std::chrono_literals;
namespace cs = cxxime::control_socket;

namespace {

// ---------------------------------------------------------------------------------------------
// The test frame

std::atomic<int> g_failures{0};
const char* g_current = "";
std::atomic<long long> g_test_started_ms{0};

long long now_ms() {
    return std::chrono::duration_cast<std::chrono::milliseconds>(
               std::chrono::steady_clock::now().time_since_epoch())
        .count();
}

#define CHECK(condition)                                                                          \
    do {                                                                                          \
        if (!(condition)) {                                                                       \
            std::printf("%s:%d: [%s] CHECK failed: %s\n", __FILE__, __LINE__, g_current,          \
                        #condition);                                                              \
            std::fflush(stdout);                                                                  \
            g_failures.fetch_add(1);                                                              \
        }                                                                                         \
    } while (0)

#define CHECK_EQ(a, b)                                                                            \
    do {                                                                                          \
        const auto va_ = (a);                                                                     \
        const auto vb_ = (b);                                                                     \
        if (!(va_ == vb_)) {                                                                      \
            std::printf("%s:%d: [%s] CHECK_EQ failed: %s == %s (%lld vs %lld)\n", __FILE__,       \
                        __LINE__, g_current, #a, #b, static_cast<long long>(va_),                 \
                        static_cast<long long>(vb_));                                             \
            std::fflush(stdout);                                                                  \
            g_failures.fetch_add(1);                                                              \
        }                                                                                         \
    } while (0)

// Stops a test that cannot go on.
#define REQUIRE(condition)                                                                        \
    do {                                                                                          \
        if (!(condition)) {                                                                       \
            std::printf("%s:%d: [%s] REQUIRE failed: %s\n", __FILE__, __LINE__, g_current,        \
                        #condition);                                                              \
            std::fflush(stdout);                                                                  \
            g_failures.fetch_add(1);                                                              \
            return;                                                                               \
        }                                                                                         \
    } while (0)

// Runs f on a thread and waits for it for `milliseconds`: past that, a stop that does not stop is
// a failure, reported as HANG with exit status 3 (the thread cannot be taken back).
template <class F>
void must_finish(const char* what, int milliseconds, F&& f) {
    std::promise<void> done;
    std::future<void> finished = done.get_future();
    std::thread worker([&]() {
        f();
        done.set_value();
    });
    if (finished.wait_for(std::chrono::milliseconds(milliseconds)) != std::future_status::ready) {
        std::printf("HANG [%s]: %s did not finish in %d ms\n", g_current, what, milliseconds);
        std::fflush(stdout);
        _exit(3);
    }
    worker.join();
}

template <class Pred>
bool wait_until(int milliseconds, Pred pred) {
    const auto end = std::chrono::steady_clock::now() + std::chrono::milliseconds(milliseconds);
    for (;;) {
        if (pred()) {
            return true;
        }
        if (std::chrono::steady_clock::now() >= end) {
            return pred();
        }
        std::this_thread::sleep_for(2ms);
    }
}

void msleep(int milliseconds) { std::this_thread::sleep_for(std::chrono::milliseconds(milliseconds)); }

// A folder for sockets: short, 0700, removed with its contents.
class TestDir {
public:
    TestDir() {
        const char* temporary = std::getenv("TMPDIR");
        std::string base = temporary && std::strlen(temporary) <= 80 ? temporary : "/private/tmp";
        while (base.size() > 1 && base.back() == '/') base.pop_back();
        std::string pattern = base + "/zyc-XXXXXX";
        std::vector<char> buffer(pattern.begin(), pattern.end());
        buffer.push_back('\0');
        if (!mkdtemp(buffer.data())) {
            std::perror("mkdtemp");
            std::exit(1);
        }
        path_ = buffer.data();
    }
    ~TestDir() {
        chmod(path_.c_str(), 0700);
        if (DIR* dir = opendir(path_.c_str())) {
            while (dirent* entry = readdir(dir)) {
                const std::string name = entry->d_name;
                if (name != "." && name != "..") {
                    unlink((path_ + "/" + name).c_str());
                }
            }
            closedir(dir);
        }
        rmdir(path_.c_str());
    }
    const std::string& path() const { return path_; }
    std::string file(const char* name) const { return path_ + "/" + name; }
    std::string sock() const { return file("c.sock"); }
    std::vector<std::string> entries() const {
        std::vector<std::string> names;
        if (DIR* dir = opendir(path_.c_str())) {
            while (dirent* entry = readdir(dir)) {
                const std::string name = entry->d_name;
                if (name != "." && name != "..") names.push_back(name);
            }
            closedir(dir);
        }
        std::sort(names.begin(), names.end());
        return names;
    }

private:
    std::string path_;
};

bool exists(const std::string& path) {
    struct stat info;
    return lstat(path.c_str(), &info) == 0;
}

bool is_socket(const std::string& path) {
    struct stat info;
    return lstat(path.c_str(), &info) == 0 && S_ISSOCK(info.st_mode);
}

ino_t inode_of(const std::string& path) {
    struct stat info;
    return lstat(path.c_str(), &info) == 0 ? info.st_ino : 0;
}

int mode_of(const std::string& path) {
    struct stat info;
    return lstat(path.c_str(), &info) == 0 ? (info.st_mode & 07777) : -1;
}

// ---------------------------------------------------------------------------------------------
// Raw sockets: the peer that does things a ControlClient never does

// A connection to the socket. A server that is busy taking many connections may refuse for a
// moment (the queue of a listening socket is short): that is waited out, as the client library
// does.
int raw_connect(const std::string& path) {
    for (int attempt = 0; attempt < 200; ++attempt) {
        int fd = socket(AF_UNIX, SOCK_STREAM, 0);
        if (fd < 0) return -1;
        sockaddr_un address;
        std::memset(&address, 0, sizeof(address));
        address.sun_family = AF_UNIX;
        std::memcpy(address.sun_path, path.data(), path.size());
        // Before connecting: on a socket whose peer has already closed, macOS refuses the option.
        const int on = 1;
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on));
        if (connect(fd, reinterpret_cast<sockaddr*>(&address), sizeof(address)) == 0) {
            return fd;
        }
        const int error = errno;
        close(fd);
        if (error != ECONNREFUSED && error != EAGAIN) return -1;
        usleep(10000);
    }
    return -1;
}

int raw_listen(const std::string& path) {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    sockaddr_un address;
    std::memset(&address, 0, sizeof(address));
    address.sun_family = AF_UNIX;
    std::memcpy(address.sun_path, path.data(), path.size());
    if (bind(fd, reinterpret_cast<sockaddr*>(&address), sizeof(address)) != 0 ||
        listen(fd, 8) != 0) {
        close(fd);
        return -1;
    }
    return fd;
}

// Writes to a socket whose peer may have gone. This (test) thread blocks SIGPIPE around the write
// and takes a pending one away, so that the test's own writes cannot end the process: the threads
// of the product under test have no such help (SIGPIPE keeps its default action in the process).
bool raw_send(int fd, const void* data, size_t size) {
    sigset_t pipe_only, previous;
    sigemptyset(&pipe_only);
    sigaddset(&pipe_only, SIGPIPE);
    pthread_sigmask(SIG_BLOCK, &pipe_only, &previous);
    const char* bytes = static_cast<const char*>(data);
    size_t sent = 0;
    bool ok = true;
    while (sent < size) {
        const ssize_t n = send(fd, bytes + sent, size - sent, 0);
        if (n < 0) {
            if (errno == EINTR) continue;
            ok = false;
            break;
        }
        sent += static_cast<size_t>(n);
    }
    sigset_t pending;
    sigpending(&pending);
    if (sigismember(&pending, SIGPIPE) == 1) {
        int signal_number = 0;
        sigwait(&pipe_only, &signal_number);  // it is pending: returns at once
    }
    pthread_sigmask(SIG_SETMASK, &previous, nullptr);
    return ok;
}

bool raw_send(int fd, const std::vector<std::uint8_t>& bytes) {
    return raw_send(fd, bytes.data(), bytes.size());
}

std::vector<std::uint8_t> frame(ControlMessageType type, const std::string& payload = {},
                                ConfigGeneration generation = {}) {
    std::vector<std::uint8_t> packet;
    build_control_packet(type, generation, payload.data(), payload.size(), &packet);
    return packet;
}

std::vector<std::uint8_t> header_only(std::uint32_t magic, std::uint16_t version,
                                      std::uint16_t type, std::uint32_t payload_size) {
    ControlHeader header;
    header.magic = magic;
    header.protocol_version = version;
    header.message_type = static_cast<ControlMessageType>(type);
    header.payload_size = payload_size;
    std::vector<std::uint8_t> bytes(sizeof(header));
    std::memcpy(bytes.data(), &header, sizeof(header));
    return bytes;
}

std::vector<std::uint8_t> subscribe_frame() {
    ControlSubscribe subscribe;
    subscribe.process_id = static_cast<std::uint32_t>(getpid());
    subscribe.pointer_size = sizeof(void*);
    return frame(ControlMessageType::kSubscribe,
                 std::string(reinterpret_cast<const char*>(&subscribe), sizeof(subscribe)));
}

// What happens on a socket within `milliseconds`: bytes counted, then end of stream (or a reset).
struct Drained {
    bool eof = false;
    size_t bytes = 0;
};

Drained drain_until_eof(int fd, int milliseconds) {
    Drained result;
    const auto end = std::chrono::steady_clock::now() + std::chrono::milliseconds(milliseconds);
    for (;;) {
        const auto left = std::chrono::duration_cast<std::chrono::milliseconds>(
                              end - std::chrono::steady_clock::now())
                              .count();
        if (left <= 0) return result;
        pollfd p = {fd, POLLIN, 0};
        const int n = poll(&p, 1, static_cast<int>(left));
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return result;
        char buffer[4096];
        const ssize_t got = recv(fd, buffer, sizeof(buffer), 0);
        if (got > 0) {
            result.bytes += static_cast<size_t>(got);
            continue;
        }
        if (got == 0 || errno == ECONNRESET) {
            result.eof = true;
            return result;
        }
        if (errno != EINTR && errno != EAGAIN) return result;
    }
}

// Exactly `size` bytes from a raw socket within the time limit.
bool raw_read_exact(int fd, std::uint8_t* out, size_t size, int milliseconds) {
    const auto end = std::chrono::steady_clock::now() + std::chrono::milliseconds(milliseconds);
    size_t got = 0;
    while (got < size) {
        const auto left = std::chrono::duration_cast<std::chrono::milliseconds>(
                              end - std::chrono::steady_clock::now())
                              .count();
        if (left <= 0) return false;
        pollfd p = {fd, POLLIN, 0};
        const int n = poll(&p, 1, static_cast<int>(left));
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return false;
        const ssize_t r = recv(fd, out + got, size - got, 0);
        if (r > 0) {
            got += static_cast<size_t>(r);
        } else if (r == 0 || (errno != EINTR && errno != EAGAIN)) {
            return false;
        }
    }
    return true;
}

// One whole frame from a raw socket.
bool raw_read_frame(int fd, ControlMessage* message, int milliseconds) {
    std::vector<std::uint8_t> packet(sizeof(ControlHeader));
    if (!raw_read_exact(fd, packet.data(), packet.size(), milliseconds)) return false;
    ControlHeader header;
    std::memcpy(&header, packet.data(), sizeof(header));
    if (header.payload_size > CONTROL_MAX_PAYLOAD) return false;
    packet.resize(sizeof(header) + header.payload_size);
    if (header.payload_size != 0 &&
        !raw_read_exact(fd, packet.data() + sizeof(header), header.payload_size, milliseconds)) {
        return false;
    }
    return parse_control_packet(packet.data(), packet.size(), message);
}

// A descriptor closed at the end of the scope.
struct RawFd {
    int fd;
    explicit RawFd(int value = -1) : fd(value) {}
    ~RawFd() {
        if (fd >= 0) close(fd);
    }
    RawFd(const RawFd&) = delete;
    RawFd& operator=(const RawFd&) = delete;
    void reset() {
        if (fd >= 0) close(fd);
        fd = -1;
    }
};

// ---------------------------------------------------------------------------------------------
// The server under test, with handlers that record what they were asked

struct Fixture {
    TestDir dir;
    ControlServer server;
    ControlSocketOptions options;
    std::string initial = R"({"v":0})";

    std::atomic<int> mutation_calls{0};
    std::atomic<int> request_calls{0};
    std::mutex mutex;
    std::vector<std::pair<UserConfigMutationKind, std::string>> mutations;
    // Hooks, set before start().
    std::function<bool(UserConfigMutationKind, const std::string&, std::string*, unsigned long*)>
        mutation_hook;
    std::function<bool(ControlMessageType, const std::string&, ControlMessageType*, std::string*)>
        request_hook;

    Fixture() {
        options.io_timeout_ms = 3000;
        options.idle_timeout_ms = 30000;
    }

    bool start(bool with_request_handler = true) {
        ControlServer::MutationHandler mutation =
            [this](UserConfigMutationKind kind, const std::string& payload, std::string* config,
                   unsigned long* error) {
                mutation_calls.fetch_add(1);
                {
                    std::lock_guard<std::mutex> lock(mutex);
                    mutations.emplace_back(kind, payload);
                }
                if (mutation_hook) return mutation_hook(kind, payload, config, error);
                *config = payload;
                return true;
            };
        ControlServer::RequestHandler request;
        if (with_request_handler) {
            request = [this](ControlMessageType type, const std::string& payload,
                             ControlMessageType* response_type, std::string* response) {
                request_calls.fetch_add(1);
                if (request_hook) return request_hook(type, payload, response_type, response);
                *response = "re:" + payload;
                return true;
            };
        }
        return server.start(initial, mutation, request, dir.sock(), &options);
    }

    bool ping(unsigned long* error = nullptr, int timeout_ms = 3000) {
        ControlMessage response;
        return send_control_request(ControlMessageType::kPing, "", ControlMessageType::kPong,
                                    &response, error, timeout_ms, dir.sock(), 0, &options);
    }

    bool request(const std::string& payload, std::string* reply, unsigned long* error = nullptr,
                 int timeout_ms = 3000, int response_timeout_ms = 0) {
        ControlMessage response;
        const bool ok = send_control_request(
            ControlMessageType::kLexiconRequest, payload, ControlMessageType::kLexiconResult,
            &response, error, timeout_ms, dir.sock(), response_timeout_ms, &options);
        if (ok && reply) *reply = response.payload;
        return ok;
    }

    bool replace(const std::string& json, ConfigGeneration* generation = nullptr,
                 unsigned long* error = nullptr, int timeout_ms = 3000) {
        return replace_user_config(json, generation, error, timeout_ms, dir.sock(), 0, &options);
    }

    int connect_raw() { return raw_connect(dir.sock()); }
};

// Collects what a ControlClient is told.
struct Snapshots {
    std::mutex mutex;
    std::vector<std::pair<ConfigGeneration, std::string>> seen;
    ControlClient::SnapshotHandler handler() {
        return [this](ConfigGeneration generation, const std::string& json) {
            std::lock_guard<std::mutex> lock(mutex);
            seen.emplace_back(generation, json);
        };
    }
    size_t count() {
        std::lock_guard<std::mutex> lock(mutex);
        return seen.size();
    }
    std::string last_json() {
        std::lock_guard<std::mutex> lock(mutex);
        return seen.empty() ? std::string() : seen.back().second;
    }
    ConfigGeneration last_generation() {
        std::lock_guard<std::mutex> lock(mutex);
        return seen.empty() ? ConfigGeneration{} : seen.back().first;
    }
};

// A socket that answers like a server, scripted by the test: for each connection the script gets
// the descriptor and the number of the connection; afterwards the connection is held open until
// the client closes it (so that the client cannot be helped by an end of stream).
class FakeServer {
public:
    using Script = std::function<void(int fd, int index)>;
    FakeServer(const std::string& path, Script script, bool hold_open = true)
        : script_(std::move(script)), hold_open_(hold_open) {
        listener_ = raw_listen(path);
        if (listener_ >= 0) thread_ = std::thread([this]() { loop(); });
    }
    ~FakeServer() {
        stop_.store(true);
        if (thread_.joinable()) thread_.join();
        if (listener_ >= 0) close(listener_);
    }
    bool ok() const { return listener_ >= 0; }
    int connections() const { return connections_.load(); }
    // When each connection was accepted (now_ms()).
    std::vector<long long> accept_times() {
        std::lock_guard<std::mutex> lock(times_mutex_);
        return accept_times_;
    }

private:
    void loop() {
        while (!stop_.load()) {
            pollfd p = {listener_, POLLIN, 0};
            if (poll(&p, 1, 20) <= 0) continue;
            const int fd = accept(listener_, nullptr, nullptr);
            if (fd < 0) continue;
            {
                std::lock_guard<std::mutex> lock(times_mutex_);
                accept_times_.push_back(now_ms());
            }
            const int on = 1;
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on));
            const int index = connections_.fetch_add(1);
            script_(fd, index);
            // Hold it until the client lets go.
            for (int i = 0; hold_open_ && i < 300 && !stop_.load(); ++i) {
                if (drain_until_eof(fd, 20).eof) break;
            }
            close(fd);
        }
    }

    Script script_;
    bool hold_open_ = true;
    int listener_ = -1;
    std::atomic<bool> stop_{false};
    std::atomic<int> connections_{0};
    std::mutex times_mutex_;
    std::vector<long long> accept_times_;
    std::thread thread_;
};

// CPU time (user + system) of the whole process so far, in milliseconds.
long long cpu_ms() {
    rusage usage;
    getrusage(RUSAGE_SELF, &usage);
    return (static_cast<long long>(usage.ru_utime.tv_sec) + usage.ru_stime.tv_sec) * 1000 +
           (usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1000;
}

// What is open in this process.
std::vector<int> open_fds() {
    std::vector<int> fds;
    for (int fd = 0; fd < 1024; ++fd) {
        if (fcntl(fd, F_GETFD) != -1) fds.push_back(fd);
    }
    return fds;
}

// ---------------------------------------------------------------------------------------------
// Paths

void test_paths() {
    CHECK(control_socket_path("dev", "/tmp/x/") == "/tmp/x/zhiyi-dev.sock");
    CHECK(control_socket_path("release", "/tmp/x") == "/tmp/x/zhiyi-release.sock");
    CHECK(control_socket_path("dev", "relative/").empty());
    CHECK(control_socket_path("dev", "").empty());
    for (const char* bad : {"", "Dev", "a/b", "..", ".", "a b", "dev.", "dev\n", "d_ev"}) {
        CHECK(control_socket_path(bad, "/tmp/x/").empty());
    }
    CHECK(control_socket_path(std::string("de\0v", 5), "/tmp/x/").empty());
    CHECK(control_socket_path(std::string(32, 'a'), "/tmp/").size() > 0);
    CHECK(control_socket_path(std::string(33, 'a'), "/tmp/").empty());

    // sun_path holds 104 bytes with the NUL: 103 characters fit, 104 do not.
    std::string base = "/tmp/";
    const size_t name = std::string("zhiyi-dev.sock").size();
    CHECK(control_socket_path("dev", std::string(103 - name - 2, 'x').insert(0, "/") + "/").size() ==
          103);
    CHECK(control_socket_path("dev", std::string(104 - name - 2, 'x').insert(0, "/") + "/").empty());

    // The default is the per-user temporary folder of the system.
    char buffer[1024];
    const size_t needed = confstr(_CS_DARWIN_USER_TEMP_DIR, buffer, sizeof(buffer));
    REQUIRE(needed > 1 && needed <= sizeof(buffer));
    std::string expected = buffer;
    if (expected.back() != '/') expected.push_back('/');
    expected += "zhiyi-dev.sock";
    CHECK(control_socket_path("dev") == expected);
    CHECK(control_socket_path("release") != control_socket_path("dev"));
    CHECK(control_socket_path("dev").size() < sizeof(sockaddr_un::sun_path));
    CHECK(control_socket_path("../x").empty());

    std::string directory;
    std::string file;
    CHECK_EQ(cs::split_socket_path("/a/b.sock", &directory, &file), 0);
    CHECK(directory == "/a" && file == "b.sock");
    CHECK_EQ(cs::split_socket_path("/b.sock", &directory, &file), 0);
    CHECK(directory == "/");
    CHECK_EQ(cs::split_socket_path("b.sock", nullptr, nullptr), EINVAL);
    CHECK_EQ(cs::split_socket_path("/a/", nullptr, nullptr), EINVAL);
    CHECK_EQ(cs::split_socket_path("/a/..", nullptr, nullptr), EINVAL);
    CHECK_EQ(cs::split_socket_path(std::string("/a/b\0c", 7), nullptr, nullptr), EINVAL);
    CHECK_EQ(cs::split_socket_path("/" + std::string(103, 'a'), nullptr, nullptr), ENAMETOOLONG);
    CHECK_EQ(cs::split_socket_path("/" + std::string(102, 'a'), nullptr, nullptr), 0);
    // Control characters in the name of the socket file are refused; a space or UTF-8 is not.
    for (char c : {'\x01', '\n', '\x1f', '\x7f'}) {
        if (cs::split_socket_path(std::string("/a/b") + c + "c", nullptr, nullptr) != EINVAL) {
            std::printf("  control character %d taken\n", c);
        }
        CHECK_EQ(cs::split_socket_path(std::string("/a/b") + c + "c", nullptr, nullptr), EINVAL);
    }
    CHECK_EQ(cs::split_socket_path("/a/b c.sock", nullptr, nullptr), 0);
    CHECK_EQ(cs::split_socket_path("/a/b\xc3\xa9.sock", nullptr, nullptr), 0);
    {
        TestDir dir;
        ControlServer server;
        ControlSocketOptions options;
        errno = 0;
        CHECK(!server.start("{}", nullptr, nullptr, dir.file("a\nb.sock"), &options));
        CHECK_EQ(errno, EINVAL);
        CHECK(dir.entries().empty());
    }

    // The std::wstring channel of the Windows signatures: ASCII only. A cast to char keeps the
    // low byte, so U+0164, U+10064 and the negative 0x80000064 would all become 'd' and the
    // channel "dev"; a NUL is no channel character either. (Only the path is computed here:
    // nothing is bound, also not in the real temporary folder of the user.)
    CHECK(control_socket_path(std::wstring(L"dev"), "/tmp/x/") == "/tmp/x/zhiyi-dev.sock");
    CHECK(control_socket_path(std::wstring(L"release")) == control_socket_path("release"));
    for (std::uint32_t wide : {0x164U, 0x10064U, 0x80000064U, 0xFFFFFF64U}) {
        std::wstring channel = L"dev";
        channel[0] = static_cast<wchar_t>(wide);
        if (!control_socket_path(channel, "/tmp/x/").empty()) {
            std::printf("  0x%x taken as a channel character\n", wide);
        }
        CHECK(control_socket_path(channel, "/tmp/x/").empty());
        CHECK(control_socket_path(channel).empty());
    }
    CHECK(control_socket_path(std::wstring(L"de\0v", 4), "/tmp/x/").empty());
    CHECK(control_socket_path(std::wstring(), "/tmp/x/").empty());
}

// ---------------------------------------------------------------------------------------------
// The ordinary run of the protocol

void test_basic_requests() {
    Fixture f;
    REQUIRE(f.start());
    const ConfigGeneration first = f.server.generation();
    CHECK(first.server_epoch != 0);
    CHECK_EQ(first.revision, 1);

    ControlMessage response;
    unsigned long error = 99;
    CHECK(send_control_request(ControlMessageType::kPing, "", ControlMessageType::kPong, &response,
                               &error, 3000, f.dir.sock(), 0, &f.options));
    CHECK(response.generation == first);
    CHECK(response.payload.empty());

    ConfigGeneration generation;
    CHECK(f.replace(R"({"a":1})", &generation, &error));
    CHECK_EQ(error, 0);
    CHECK_EQ(generation.revision, 2);
    CHECK(generation.server_epoch == first.server_epoch);
    CHECK(f.server.generation() == generation);
    CHECK_EQ(f.mutation_calls.load(), 1);
    {
        std::lock_guard<std::mutex> lock(f.mutex);
        CHECK(f.mutations[0].first == UserConfigMutationKind::kReplace);
        CHECK(f.mutations[0].second == R"({"a":1})");
    }
    // The same configuration again is not a new revision.
    CHECK(f.replace(R"({"a":1})", &generation, &error));
    CHECK_EQ(generation.revision, 2);

    // The numbers on the wire: Windows' next ones, and the Mac's own from 100 on.
    CHECK_EQ(static_cast<int>(ControlMessageType::kMcpRequest), 14);
    CHECK_EQ(static_cast<int>(ControlMessageType::kMcpResult), 15);
    CHECK_EQ(static_cast<int>(ControlMessageType::kMemoryRequest), 16);
    CHECK_EQ(static_cast<int>(ControlMessageType::kMemoryResult), 17);
    CHECK_EQ(static_cast<int>(ControlMessageType::kDataFolderRequest), 100);
    CHECK_EQ(static_cast<int>(ControlMessageType::kDataFolderResult), 101);
    CHECK_EQ(static_cast<int>(ControlMessageType::kPluginRequest), 102);
    CHECK_EQ(static_cast<int>(ControlMessageType::kPluginResult), 103);
    CHECK_EQ(static_cast<int>(ControlMessageType::kUniRequest), 104);
    CHECK_EQ(static_cast<int>(ControlMessageType::kUniResult), 105);
    CHECK_EQ(static_cast<int>(ControlMessageType::kOwnVoiceRequest), 106);
    CHECK_EQ(static_cast<int>(ControlMessageType::kOwnVoiceResult), 107);
    CHECK_EQ(static_cast<int>(ControlMessageType::kClearAppLanguages), 20);
    CHECK_EQ(static_cast<int>(ControlMessageType::kListToolsRequest), 108);
    CHECK_EQ(static_cast<int>(ControlMessageType::kListToolsResult), 109);

    // Every request kind reaches the request handler and comes back as its result kind.
    const std::pair<ControlMessageType, ControlMessageType> kinds[] = {
        {ControlMessageType::kLexiconRequest, ControlMessageType::kLexiconResult},
        {ControlMessageType::kUserBackupRequest, ControlMessageType::kUserBackupResult},
        {ControlMessageType::kWordListRequest, ControlMessageType::kWordListResult},
        {ControlMessageType::kMcpRequest, ControlMessageType::kMcpResult},
        {ControlMessageType::kMemoryRequest, ControlMessageType::kMemoryResult},
        {ControlMessageType::kDataFolderRequest, ControlMessageType::kDataFolderResult},
        {ControlMessageType::kPluginRequest, ControlMessageType::kPluginResult},
        {ControlMessageType::kUniRequest, ControlMessageType::kUniResult},
        {ControlMessageType::kOwnVoiceRequest, ControlMessageType::kOwnVoiceResult},
        {ControlMessageType::kListToolsRequest, ControlMessageType::kListToolsResult}};
    for (const auto& kind : kinds) {
        CHECK(send_control_request(kind.first, "hello", kind.second, &response, &error, 3000,
                                   f.dir.sock(), 0, &f.options));
        CHECK(response.payload == "re:hello");
    }
    // A reply of another kind than the one asked for is not accepted.
    CHECK(!send_control_request(ControlMessageType::kLexiconRequest, "x",
                                ControlMessageType::kWordListResult, &response, &error, 3000,
                                f.dir.sock(), 0, &f.options));
    CHECK_EQ(error, EILSEQ);

    // The socket and its lock are for the owner only.
    CHECK_EQ(mode_of(f.dir.sock()), 0600);
    CHECK_EQ(mode_of(f.dir.sock() + ".lock"), 0600);
    CHECK(is_socket(f.dir.sock()));

    f.server.stop();
    CHECK(!exists(f.dir.sock()));
    unsigned long after = 0;
    CHECK(!f.ping(&after, 50));
    CHECK(after == ENOENT || after == ECONNREFUSED);
}

void test_wire_rules() {
    // What the server does with frames that parse but are not allowed (as on Windows): the
    // connection is closed, the handlers are not called.
    Fixture f;
    f.options.io_timeout_ms = 60000;
    REQUIRE(f.start());
    ControlSubscribe bad_pid;
    bad_pid.process_id = 0;
    bad_pid.pointer_size = 8;
    ControlSubscribe bad_pointer;
    bad_pointer.process_id = 5;
    bad_pointer.pointer_size = 3;
    ControlSubscribe bad_reserved;
    bad_reserved.process_id = 5;
    bad_reserved.pointer_size = 8;
    bad_reserved.reserved = 1;
    ControlSubscribe good;
    good.process_id = 5;
    good.pointer_size = 8;
    auto as_string = [](const ControlSubscribe& s) {
        return std::string(reinterpret_cast<const char*>(&s), sizeof(s));
    };
    const std::vector<std::vector<std::uint8_t>> frames = {
        frame(ControlMessageType::kPing, "x"),                         // a ping has no payload
        frame(ControlMessageType::kPing, "", {1, 1}),                  // nor a generation
        frame(ControlMessageType::kReplaceUserConfig, ""),             // nothing to replace with
        frame(ControlMessageType::kPatchUserConfig, "{}", {1, 1}),     // a request has no generation
        frame(ControlMessageType::kSubscribe, "short"),                // under the baseline size
        frame(ControlMessageType::kSubscribe, as_string(bad_pid)),
        frame(ControlMessageType::kSubscribe, as_string(bad_pointer)),
        frame(ControlMessageType::kSubscribe, as_string(bad_reserved)),
        frame(ControlMessageType::kSubscribe, as_string(good), {1, 1}),  // a good one with a generation
        frame(ControlMessageType::kLexiconRequest, "q", {1, 1}),
    };
    int index = 0;
    for (const auto& bytes : frames) {
        RawFd fd(f.connect_raw());
        REQUIRE(fd.fd >= 0);
        CHECK(raw_send(fd.fd, bytes));
        const Drained drained = drain_until_eof(fd.fd, 5000);
        if (!drained.eof || drained.bytes != 0) std::printf("  frame %d\n", index);
        CHECK(drained.eof);
        CHECK_EQ(drained.bytes, 0);
        ++index;
    }
    CHECK_EQ(f.mutation_calls.load(), 0);
    CHECK_EQ(f.request_calls.load(), 0);
    CHECK_EQ(f.server.subscriber_count(), 0);
    CHECK(f.ping());

    // A kind that is not asked of a server is ignored and the connection goes on.
    RawFd fd(f.connect_raw());
    REQUIRE(fd.fd >= 0);
    CHECK(raw_send(fd.fd, frame(ControlMessageType::kPong)));
    CHECK(raw_send(fd.fd, frame(static_cast<ControlMessageType>(99), "x")));
    CHECK(raw_send(fd.fd, frame(ControlMessageType::kPing)));
    ControlMessage message;
    CHECK(raw_read_frame(fd.fd, &message, 5000));
    CHECK(message.type == ControlMessageType::kPong);
}

void test_subscribers() {
    Fixture f;
    REQUIRE(f.start());
    Snapshots a, b;
    ControlClient ca, cb;
    CHECK(ca.start(a.handler(), f.dir.sock(), &f.options));
    CHECK(cb.start(b.handler(), f.dir.sock(), &f.options));
    CHECK(!ca.start(a.handler(), f.dir.sock(), &f.options));  // already running
    CHECK(ca.is_running());
    CHECK(wait_until(5000, [&] { return a.count() >= 1 && b.count() >= 1; }));
    CHECK(wait_until(5000, [&] { return f.server.subscriber_count() == 2; }));
    CHECK(a.last_json() == R"({"v":0})");
    CHECK_EQ(a.last_generation().revision, 1);

    ConfigGeneration published;
    CHECK(f.server.publish_snapshot(R"({"v":1})", &published));
    CHECK_EQ(published.revision, 2);
    CHECK(wait_until(5000, [&] { return a.last_json() == R"({"v":1})" && b.last_json() == R"({"v":1})"; }));
    CHECK(a.last_generation() == published);

    // Not a change: nothing is pushed.
    const size_t before = a.count();
    CHECK(f.server.publish_snapshot(R"({"v":1})", &published));
    CHECK_EQ(published.revision, 2);
    msleep(50);
    CHECK_EQ(a.count(), before);

    // The dictionaries changed, the settings did not: the same ones again, as a new revision.
    CHECK(f.server.republish_snapshot());
    CHECK_EQ(f.server.generation().revision, 3);
    CHECK(wait_until(5000, [&] { return a.last_generation().revision == 3 && b.last_generation().revision == 3; }));
    CHECK(a.last_json() == R"({"v":1})");

    // A patch from one client: the handler gets it as a merge patch and everyone hears the result.
    ca.patch_user_config(R"({"p":1})");
    CHECK(wait_until(5000, [&] { return a.last_json() == R"({"p":1})" && b.last_json() == R"({"p":1})"; }));
    {
        std::lock_guard<std::mutex> lock(f.mutex);
        REQUIRE(!f.mutations.empty());
        CHECK(f.mutations.back().first == UserConfigMutationKind::kMergePatch);
    }

    // Several patches go one at a time, in order.
    for (int i = 0; i < 20; ++i) ca.patch_user_config("{\"n\":" + std::to_string(i) + "}");
    CHECK(wait_until(5000, [&] { return b.last_json() == "{\"n\":19}"; }));
    {
        std::lock_guard<std::mutex> lock(f.mutex);
        int n = 0;
        for (const auto& m : f.mutations) {
            if (m.second.rfind("{\"n\":", 0) == 0) {
                CHECK(m.second == "{\"n\":" + std::to_string(n) + "}");
                ++n;
            }
        }
        CHECK_EQ(n, 20);
    }

    // A subscriber that goes away is not counted any more.
    cb.stop();
    CHECK(!cb.is_running());
    CHECK(wait_until(5000, [&] { return f.server.subscriber_count() == 1; }));
    ca.stop();
    CHECK(wait_until(5000, [&] { return f.server.subscriber_count() == 0; }));
    // Both can start again.
    CHECK(ca.start(a.handler(), f.dir.sock(), &f.options));
    CHECK(wait_until(5000, [&] { return f.server.subscriber_count() == 1; }));
}

void test_snapshot_burst_keeps_the_latest() {
    Fixture f;
    REQUIRE(f.start());
    Snapshots a;
    ControlClient c;
    CHECK(c.start(a.handler(), f.dir.sock(), &f.options));
    CHECK(wait_until(5000, [&] { return a.count() >= 1; }));
    ConfigGeneration last;
    for (int i = 1; i <= 300; ++i) {
        CHECK(f.server.publish_snapshot("{\"i\":" + std::to_string(i) + "}", &last));
    }
    CHECK(wait_until(5000, [&] { return a.last_generation() == last; }));
    CHECK(a.last_json() == "{\"i\":300}");
    // Revisions only go up.
    std::lock_guard<std::mutex> lock(a.mutex);
    for (size_t i = 1; i < a.seen.size(); ++i) {
        CHECK(a.seen[i].first.revision > a.seen[i - 1].first.revision);
    }
}

// ---------------------------------------------------------------------------------------------
// Framing on a stream

void send_in_pieces(int fd, const std::vector<std::uint8_t>& bytes,
                    const std::vector<size_t>& cuts, int pause_ms) {
    size_t from = 0;
    for (size_t cut : cuts) {
        CHECK(raw_send(fd, bytes.data() + from, cut - from));
        from = cut;
        msleep(pause_ms);
    }
    CHECK(raw_send(fd, bytes.data() + from, bytes.size() - from));
}

void test_split_frames() {
    Fixture f;
    REQUIRE(f.start());
    RawFd fd(f.connect_raw());
    REQUIRE(fd.fd >= 0);
    ControlMessage message;

    // A ping cut in the middle of its header.
    send_in_pieces(fd.fd, frame(ControlMessageType::kPing), {10}, 30);
    CHECK(raw_read_frame(fd.fd, &message, 5000));
    CHECK(message.type == ControlMessageType::kPong);

    // A replacement cut inside the header, at its end, inside the payload.
    std::string payload(300, 'x');
    payload.front() = '{';
    payload.back() = '}';
    send_in_pieces(fd.fd, frame(ControlMessageType::kReplaceUserConfig, payload),
                   {3, 27, 28, 29, 150}, 15);
    CHECK(raw_read_frame(fd.fd, &message, 5000));
    CHECK(message.type == ControlMessageType::kMutationResult);
    {
        std::lock_guard<std::mutex> lock(f.mutex);
        REQUIRE(f.mutations.size() == 1);
        CHECK(f.mutations[0].second == payload);
    }

    // Two frames in one write, and a frame that ends where the next begins in the middle.
    std::vector<std::uint8_t> two = frame(ControlMessageType::kPing);
    const std::vector<std::uint8_t> one = frame(ControlMessageType::kPing);
    two.insert(two.end(), one.begin(), one.end());
    CHECK(raw_send(fd.fd, two));
    CHECK(raw_read_frame(fd.fd, &message, 5000));
    CHECK(raw_read_frame(fd.fd, &message, 5000));
    std::vector<std::uint8_t> three = two;
    three.insert(three.end(), one.begin(), one.begin() + 9);
    CHECK(raw_send(fd.fd, three));
    CHECK(raw_read_frame(fd.fd, &message, 5000));
    CHECK(raw_read_frame(fd.fd, &message, 5000));
    msleep(20);
    CHECK(raw_send(fd.fd, one.data() + 9, one.size() - 9));
    CHECK(raw_read_frame(fd.fd, &message, 5000));
    CHECK(message.type == ControlMessageType::kPong);
}

void test_one_byte_at_a_time() {
    Fixture f;
    REQUIRE(f.start());
    RawFd fd(f.connect_raw());
    REQUIRE(fd.fd >= 0);
    ControlMessage message;
    const std::vector<std::uint8_t> bytes =
        frame(ControlMessageType::kReplaceUserConfig, R"({"slow":"bytes","n":12345})");
    for (std::uint8_t byte : bytes) {
        CHECK(raw_send(fd.fd, &byte, 1));
        usleep(300);
    }
    CHECK(raw_read_frame(fd.fd, &message, 5000));
    CHECK(message.type == ControlMessageType::kMutationResult);
    {
        std::lock_guard<std::mutex> lock(f.mutex);
        REQUIRE(f.mutations.size() == 1);
        CHECK(f.mutations[0].second == R"({"slow":"bytes","n":12345})");
    }

    // The same for what a client reads: a server that answers one byte at a time.
    TestDir dir;
    FakeServer fake(dir.sock(), [](int fd2, int) {
        ControlMessage request;
        if (!raw_read_frame(fd2, &request, 5000)) return;
        for (std::uint8_t byte : frame(ControlMessageType::kPong, "", {7, 9})) {
            raw_send(fd2, &byte, 1);
            usleep(300);
        }
    });
    REQUIRE(fake.ok());
    ControlMessage response;
    unsigned long error = 0;
    CHECK(send_control_request(ControlMessageType::kPing, "", ControlMessageType::kPong, &response,
                               &error, 3000, dir.sock(), 0, &f.options));
    CHECK_EQ(response.generation.server_epoch, 7);
    CHECK_EQ(response.generation.revision, 9);
}

void test_payload_limit_boundary() {
    Fixture f;
    REQUIRE(f.start());
    // Exactly the limit passes, in both directions.
    std::string biggest(CONTROL_MAX_PAYLOAD, 'a');
    ConfigGeneration generation;
    unsigned long error = 0;
    CHECK(f.replace(biggest, &generation, &error, 5000));
    {
        std::lock_guard<std::mutex> lock(f.mutex);
        REQUIRE(f.mutations.size() == 1);
        CHECK_EQ(f.mutations[0].second.size(), CONTROL_MAX_PAYLOAD);
    }
    std::string reply;
    f.request_hook = nullptr;
    // One more is refused by the client without a connection.
    std::string too_big(CONTROL_MAX_PAYLOAD + 1, 'a');
    CHECK(!f.replace(too_big, &generation, &error, 5000));
    CHECK_EQ(f.mutation_calls.load(), 1);
    ControlMessage response;
    CHECK(!send_control_request(ControlMessageType::kLexiconRequest, too_big,
                                ControlMessageType::kLexiconResult, &response, &error, 3000,
                                f.dir.sock(), 0, &f.options));
    CHECK_EQ(error, EILSEQ);
    CHECK_EQ(f.request_calls.load(), 0);

    // And a server that is started with a snapshot over the limit does not start, and leaves
    // nothing behind.
    TestDir dir;
    ControlServer server;
    errno = 0;
    CHECK(!server.start(too_big, nullptr, nullptr, dir.sock()));
    CHECK_EQ(errno, EOVERFLOW);
    CHECK(dir.entries().empty());
    errno = 0;
    CHECK(!server.start("", nullptr, nullptr, dir.sock()));
    CHECK_EQ(errno, EINVAL);
    CHECK(dir.entries().empty());
    // The largest snapshot, pushed to a subscriber.
    CHECK(server.start(biggest, nullptr, nullptr, dir.sock()));
    Snapshots snapshots;
    ControlClient client;
    CHECK(client.start(snapshots.handler(), dir.sock()));
    CHECK(wait_until(5000, [&] { return snapshots.count() == 1; }));
    CHECK_EQ(snapshots.last_json().size(), CONTROL_MAX_PAYLOAD);
    CHECK(!server.publish_snapshot(too_big));
    CHECK_EQ(server.generation().revision, 1);
}

// ---------------------------------------------------------------------------------------------
// A server is given garbage

void test_server_rejects_bad_headers() {
    Fixture f;
    // A server that read the payload it was promised would wait for it for this long.
    f.options.io_timeout_ms = 60000;
    REQUIRE(f.start());

    struct Case {
        const char* name;
        std::vector<std::uint8_t> bytes;
    };
    std::vector<std::uint8_t> ff(sizeof(ControlHeader), 0xff);
    std::string http = "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n";
    std::vector<std::uint8_t> text(http.begin(), http.end());
    const std::vector<Case> cases = {
        {"payload over the limit by one",
         header_only(CONTROL_MAGIC, 1, static_cast<std::uint16_t>(ControlMessageType::kPing),
                     CONTROL_MAX_PAYLOAD + 1)},
        {"payload 4 GiB - 1",
         header_only(CONTROL_MAGIC, 1, static_cast<std::uint16_t>(ControlMessageType::kPing),
                     0xffffffffu)},
        {"payload 2 GiB",
         header_only(CONTROL_MAGIC, 1,
                     static_cast<std::uint16_t>(ControlMessageType::kReplaceUserConfig),
                     0x80000000u)},
        {"bad magic",
         header_only(CONTROL_MAGIC ^ 1, 1, static_cast<std::uint16_t>(ControlMessageType::kPing),
                     0)},
        // A bad header with a payload size that would be fine: the payload is not awaited.
        {"bad magic, payload of 100 bytes announced",
         header_only(CONTROL_MAGIC ^ 1, 1, static_cast<std::uint16_t>(ControlMessageType::kPing),
                     100)},
        {"version 0, payload of 100 bytes announced",
         header_only(CONTROL_MAGIC, 0, static_cast<std::uint16_t>(ControlMessageType::kPing),
                     100)},
        {"magic byte swapped",
         header_only(0x47464343, 1, static_cast<std::uint16_t>(ControlMessageType::kPing), 0)},
        {"version 0",
         header_only(CONTROL_MAGIC, 0, static_cast<std::uint16_t>(ControlMessageType::kPing), 0)},
        {"all ones", ff},
        {"an http request", text},
    };
    for (const Case& c : cases) {
        RawFd fd(f.connect_raw());
        REQUIRE(fd.fd >= 0);
        CHECK(raw_send(fd.fd, c.bytes));
        const Drained drained = drain_until_eof(fd.fd, 5000);
        if (!drained.eof || drained.bytes != 0) std::printf("  case: %s\n", c.name);
        CHECK(drained.eof);
        CHECK_EQ(drained.bytes, 0);
    }
    CHECK_EQ(f.mutation_calls.load(), 0);
    CHECK_EQ(f.request_calls.load(), 0);
    CHECK_EQ(f.server.subscriber_count(), 0);
    // The server did not notice.
    CHECK(f.ping());
    CHECK(f.replace(R"({"after":1})"));
}

void test_server_random_garbage() {
    // A fixed seed: the same bytes every run. Whatever they are, the server closes or waits, and
    // keeps serving the next client.
    Fixture f;
    f.options.io_timeout_ms = 200;
    REQUIRE(f.start());
    std::uint32_t state = 12345;
    auto next = [&state]() {
        state = state * 1664525u + 1013904223u;
        return static_cast<std::uint8_t>(state >> 24);
    };
    for (int round = 0; round < 40; ++round) {
        RawFd fd(f.connect_raw());
        REQUIRE(fd.fd >= 0);
        std::vector<std::uint8_t> junk(1 + (next() % 90));
        for (auto& b : junk) b = next();
        raw_send(fd.fd, junk);
        // Either closed at once (a bad header) or when the frame times out.
        const Drained drained = drain_until_eof(fd.fd, 5000);
        CHECK(drained.eof);
        CHECK_EQ(drained.bytes, 0);
    }
    CHECK_EQ(f.mutation_calls.load(), 0);
    CHECK(f.ping());
}

// ---------------------------------------------------------------------------------------------
// A client is given garbage

void test_client_rejects_bad_replies() {
    Fixture f;  // only for its options
    struct Case {
        const char* name;
        std::function<void(int fd)> reply;
        unsigned long expected;
    };
    ControlHeader big;
    big.payload_size = CONTROL_MAX_PAYLOAD + 1;
    big.message_type = ControlMessageType::kPong;
    std::vector<std::uint8_t> big_bytes(sizeof(big));
    std::memcpy(big_bytes.data(), &big, sizeof(big));
    const std::vector<std::uint8_t> pong = frame(ControlMessageType::kPong);

    const std::vector<Case> cases = {
        {"garbage", [](int fd) { raw_send(fd, std::vector<std::uint8_t>(40, 0x41)); }, EILSEQ},
        {"bad version",
         [](int fd) {
             raw_send(fd, header_only(CONTROL_MAGIC, 0,
                                      static_cast<std::uint16_t>(ControlMessageType::kPong), 0));
         },
         EILSEQ},
        {"bad magic, a payload announced and not sent (the connection stays open)",
         [](int fd) {
             raw_send(fd, header_only(CONTROL_MAGIC ^ 1, 1,
                                      static_cast<std::uint16_t>(ControlMessageType::kPong), 100));
         },
         EILSEQ},
        {"oversize, nothing follows (and the connection stays open)",
         [&big_bytes](int fd) { raw_send(fd, big_bytes); }, EOVERFLOW},
        {"a reply of the wrong kind",
         [](int fd) { raw_send(fd, frame(ControlMessageType::kMutationResult, "12345678")); },
         EILSEQ},
        {"closed with no reply", [](int) {}, ECONNRESET},
        {"cut in the header",
         [&pong](int fd) { raw_send(fd, pong.data(), 10); },
         ECONNRESET},
        {"cut in the payload",
         [](int fd) {
             const auto bytes = frame(ControlMessageType::kPong, std::string(100, 'x'));
             raw_send(fd, bytes.data(), 60);
         },
         ECONNRESET},
    };
    for (const Case& c : cases) {
        TestDir dir;
        // For the cut replies the script closes after sending (an end of stream); for the others
        // the connection is held open by FakeServer.
        const bool closes = std::strstr(c.name, "closed") || std::strstr(c.name, "cut");
        FakeServer fake(dir.sock(), [&](int fd, int) {
            ControlMessage request;
            raw_read_frame(fd, &request, 5000);
            c.reply(fd);
            if (closes) shutdown(fd, SHUT_RDWR);
        });
        REQUIRE(fake.ok());
        ControlMessage response;
        unsigned long error = 0;
        const auto begin = std::chrono::steady_clock::now();
        const bool ok = send_control_request(ControlMessageType::kPing, "",
                                             ControlMessageType::kPong, &response, &error, 3000,
                                             dir.sock(), 20000, &f.options);
        const auto took = std::chrono::steady_clock::now() - begin;
        if (ok || error != c.expected) std::printf("  case: %s (error %lu)\n", c.name, error);
        CHECK(!ok);
        CHECK_EQ(error, c.expected);
        // Refused when it was seen, not when the 20 s ran out.
        CHECK(took < 10s);
    }

    // No reply at all, and half a header and then nothing: a timeout, not a hang.
    for (int half = 0; half < 2; ++half) {
        TestDir dir;
        FakeServer fake(dir.sock(), [&](int fd, int) {
            ControlMessage request;
            raw_read_frame(fd, &request, 5000);
            if (half) raw_send(fd, pong.data(), 12);
        });
        REQUIRE(fake.ok());
        ControlMessage response;
        unsigned long error = 0;
        CHECK(!send_control_request(ControlMessageType::kPing, "", ControlMessageType::kPong,
                                    &response, &error, 3000, dir.sock(), 250, &f.options));
        CHECK_EQ(error, ETIMEDOUT);
    }
}

void test_client_subscriber_ignores_bad_snapshots() {
    TestDir dir;
    ControlSocketOptions options;
    options.io_timeout_ms = 500;
    // Connections 0..4 are bad in five ways (garbage, epoch 0, empty, a result nobody asked for,
    // revision 0); connection 5 is a good server.
    FakeServer fake(dir.sock(), [&](int fd, int index) {
        ControlMessage subscribe;
        if (!raw_read_frame(fd, &subscribe, 5000)) return;
        switch (index) {
            case 0: raw_send(fd, std::vector<std::uint8_t>(60, 0x55)); break;
            case 1: raw_send(fd, frame(ControlMessageType::kConfigSnapshot, "{}", {0, 3})); break;
            case 2: raw_send(fd, frame(ControlMessageType::kConfigSnapshot, "", {5, 3})); break;
            case 3: raw_send(fd, frame(ControlMessageType::kMutationResult, "12345678")); break;
            case 4: raw_send(fd, frame(ControlMessageType::kConfigSnapshot, R"({"r0":1})", {5, 0})); break;
            default: raw_send(fd, frame(ControlMessageType::kConfigSnapshot, R"({"ok":1})", {5, 3}));
        }
    });
    REQUIRE(fake.ok());
    Snapshots snapshots;
    ControlClient client;
    CHECK(client.start(snapshots.handler(), dir.sock(), &options));
    CHECK(wait_until(15000, [&] { return snapshots.count() >= 1; }));
    // Only the good one was handed over, after the five bad connections were dropped.
    CHECK_EQ(snapshots.count(), 1);
    CHECK(snapshots.last_json() == R"({"ok":1})");
    CHECK(fake.connections() >= 6);
}

void test_client_waits_for_a_server_that_is_not_there_yet() {
    Fixture f;
    unsigned long error = 0;
    // Nobody there: the error is the one of the last attempt, after the whole time was used.
    const auto begin = std::chrono::steady_clock::now();
    CHECK(!f.ping(&error, 150));
    CHECK(std::chrono::steady_clock::now() - begin >= 140ms);
    CHECK(error == ENOENT || error == ECONNREFUSED);

    // A socket file nobody listens on: refused.
    {
        TestDir dir;
        int fd = raw_listen(dir.sock());
        REQUIRE(fd >= 0);
        close(fd);  // the file stays
        ControlMessage response;
        CHECK(!send_control_request(ControlMessageType::kPing, "", ControlMessageType::kPong,
                                    &response, &error, 100, dir.sock(), 0, &f.options));
        CHECK_EQ(error, ECONNREFUSED);
    }
    // A file that is not a socket: no waiting.
    {
        TestDir dir;
        int fd = open(dir.sock().c_str(), O_CREAT | O_WRONLY, 0600);
        REQUIRE(fd >= 0);
        close(fd);
        ControlMessage response;
        const auto start = std::chrono::steady_clock::now();
        CHECK(!send_control_request(ControlMessageType::kPing, "", ControlMessageType::kPong,
                                    &response, &error, 5000, dir.sock(), 0, &f.options));
        CHECK(std::chrono::steady_clock::now() - start < 3s);
        CHECK(error != 0);
    }

    // The folder itself is not there yet, and the server comes up in it while the client waits.
    {
        TestDir parent;
        const std::string folder = parent.file("later");
        const std::string path = folder + "/c.sock";
        ControlServer server;
        std::thread creator([&]() {
            msleep(200);
            if (mkdir(folder.c_str(), 0700) != 0) g_failures.fetch_add(1);
            if (!server.start("{}", nullptr, nullptr, path, &f.options)) g_failures.fetch_add(1);
        });
        ControlMessage response;
        CHECK(send_control_request(ControlMessageType::kPing, "", ControlMessageType::kPong,
                                   &response, &error, 10000, path, 0, &f.options));
        creator.join();
        server.stop();
        unlink((path + ".lock").c_str());
        rmdir(folder.c_str());
    }

    // The server comes up while the client waits.
    std::thread late([&]() {
        msleep(200);
        if (!f.start()) g_failures.fetch_add(1);
    });
    CHECK(f.ping(&error, 10000));
    late.join();
}

// ---------------------------------------------------------------------------------------------
// Who owns the socket

std::string g_self;  // argv[0], for the child process

struct Child {
    pid_t pid = -1;
    int out = -1;
};

// Starts this binary as `--serve <path>`: a real ControlServer in another process.
bool spawn_server(const std::string& path, Child* child) {
    int pipes[2];
    if (pipe(pipes) != 0) return false;
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_adddup2(&actions, pipes[1], 1);
    posix_spawn_file_actions_addclose(&actions, pipes[0]);
    posix_spawn_file_actions_addclose(&actions, pipes[1]);
    std::vector<char*> args = {const_cast<char*>(g_self.c_str()), const_cast<char*>("--serve"),
                               const_cast<char*>(path.c_str()), nullptr};
    pid_t pid = 0;
    const int rc = posix_spawn(&pid, g_self.c_str(), &actions, nullptr, args.data(), environ);
    posix_spawn_file_actions_destroy(&actions);
    close(pipes[1]);
    if (rc != 0) {
        close(pipes[0]);
        return false;
    }
    child->pid = pid;
    child->out = pipes[0];
    char line[16] = {};
    size_t got = 0;
    while (got < 6) {
        pollfd p = {pipes[0], POLLIN, 0};
        if (poll(&p, 1, 20000) <= 0) break;
        const ssize_t n = read(pipes[0], line + got, 6 - got);
        if (n <= 0) break;
        got += static_cast<size_t>(n);
    }
    if (got != 6 || std::strncmp(line, "ready\n", 6) != 0) {
        kill(pid, SIGKILL);
        waitpid(pid, nullptr, 0);
        close(pipes[0]);
        return false;
    }
    return true;
}

void kill_child(Child* child) {
    if (child->pid > 0) {
        kill(child->pid, SIGKILL);
        int status = 0;
        waitpid(child->pid, &status, 0);
        child->pid = -1;
    }
    if (child->out >= 0) close(child->out);
    child->out = -1;
}

int serve_forever(const std::string& path) {
    ControlServer server;
    ControlSocketOptions options;
    auto mutation = [](UserConfigMutationKind, const std::string& payload, std::string* config,
                       unsigned long*) {
        *config = payload;
        return true;
    };
    if (!server.start(R"({"child":1})", mutation, nullptr, path, &options)) return 2;
    if (write(1, "ready\n", 6) != 6) return 3;
    for (;;) pause();
}

void test_stale_socket_of_a_dead_server() {
    TestDir dir;
    Child child;
    REQUIRE(spawn_server(dir.sock(), &child));
    // The child's server answers.
    ControlSocketOptions options;
    ControlMessage response;
    unsigned long error = 0;
    CHECK(send_control_request(ControlMessageType::kPing, "", ControlMessageType::kPong, &response,
                               &error, 3000, dir.sock(), 0, &options));
    // A second server on a live one is refused (here a process away).
    {
        ControlServer second;
        errno = 0;
        CHECK(!second.start("{}", nullptr, nullptr, dir.sock(), &options));
        CHECK_EQ(errno, EADDRINUSE);
        CHECK(send_control_request(ControlMessageType::kPing, "", ControlMessageType::kPong,
                                   &response, &error, 3000, dir.sock(), 0, &options));
    }
    // SIGKILL: no clean-up, the file stays.
    kill_child(&child);
    REQUIRE(is_socket(dir.sock()));
    CHECK(!send_control_request(ControlMessageType::kPing, "", ControlMessageType::kPong,
                                &response, &error, 100, dir.sock(), 0, &options));
    CHECK_EQ(error, ECONNREFUSED);

    // A new server takes the path over.
    ControlServer server;
    REQUIRE(server.start(R"({"new":1})", nullptr, nullptr, dir.sock(), &options));
    CHECK(send_control_request(ControlMessageType::kPing, "", ControlMessageType::kPong, &response,
                               &error, 3000, dir.sock(), 0, &options));
    Snapshots snapshots;
    ControlClient client;
    CHECK(client.start(snapshots.handler(), dir.sock(), &options));
    CHECK(wait_until(5000, [&] { return snapshots.count() == 1; }));
    CHECK(snapshots.last_json() == R"({"new":1})");
    client.stop();
    server.stop();
    CHECK(!exists(dir.sock()));
}

void test_stale_socket_variants() {
    ControlSocketOptions options;
    // A socket file with no lock file next to it (what an older or half-cleaned-up run leaves).
    {
        TestDir dir;
        int fd = raw_listen(dir.sock());
        REQUIRE(fd >= 0);
        close(fd);
        REQUIRE(is_socket(dir.sock()));
        CHECK(!exists(dir.sock() + ".lock"));
        ControlServer server;
        CHECK(server.start("{}", nullptr, nullptr, dir.sock(), &options));
        CHECK(is_socket(dir.sock()));
        CHECK_EQ(mode_of(dir.sock()), 0600);
    }
    // Something that is not ours to remove stays.
    {
        TestDir dir;
        {
            int fd = open(dir.sock().c_str(), O_CREAT | O_WRONLY, 0600);
            REQUIRE(fd >= 0);
            REQUIRE(write(fd, "precious", 8) == 8);
            close(fd);
        }
        ControlServer server;
        errno = 0;
        CHECK(!server.start("{}", nullptr, nullptr, dir.sock(), &options));
        CHECK_EQ(errno, EEXIST);
        char buffer[16] = {};
        int fd = open(dir.sock().c_str(), O_RDONLY);
        REQUIRE(fd >= 0);
        CHECK_EQ(read(fd, buffer, sizeof(buffer)), 8);
        close(fd);
        CHECK(std::strncmp(buffer, "precious", 8) == 0);
    }
    // A link: refused, the link and its target stay.
    {
        TestDir dir;
        const std::string target = dir.file("target");
        {
            int fd = open(target.c_str(), O_CREAT | O_WRONLY, 0600);
            REQUIRE(fd >= 0);
            close(fd);
        }
        REQUIRE(symlink(target.c_str(), dir.sock().c_str()) == 0);
        ControlServer server;
        errno = 0;
        CHECK(!server.start("{}", nullptr, nullptr, dir.sock(), &options));
        CHECK_EQ(errno, EEXIST);
        struct stat info;
        CHECK(lstat(dir.sock().c_str(), &info) == 0 && S_ISLNK(info.st_mode));
        CHECK(exists(target));
    }
    // A folder.
    {
        TestDir dir;
        REQUIRE(mkdir(dir.sock().c_str(), 0700) == 0);
        ControlServer server;
        errno = 0;
        CHECK(!server.start("{}", nullptr, nullptr, dir.sock(), &options));
        CHECK_EQ(errno, EEXIST);
        CHECK(exists(dir.sock()));
        rmdir(dir.sock().c_str());
    }
}

void test_second_server_is_refused() {
    Fixture f;
    REQUIRE(f.start());
    const ino_t inode = inode_of(f.dir.sock());
    ControlServer second;
    errno = 0;
    CHECK(!second.start("{}", nullptr, nullptr, f.dir.sock(), &f.options));
    CHECK_EQ(errno, EADDRINUSE);
    // The first one was not touched.
    CHECK_EQ(inode_of(f.dir.sock()), inode);
    CHECK(f.ping());
    CHECK(f.server.generation().revision == 1);
    CHECK(!f.start());  // already running: no second start either
    CHECK(f.ping());

    // After the first one has stopped the second can.
    f.server.stop();
    CHECK(second.start(R"({"second":1})", nullptr, nullptr, f.dir.sock(), &f.options));
    CHECK(f.ping());
}

void test_live_socket_without_the_lock_is_refused() {
    // Whoever listens on the path, whether it holds the lock or not, is not replaced.
    TestDir dir;
    int listener = raw_listen(dir.sock());
    REQUIRE(listener >= 0);
    const ino_t inode = inode_of(dir.sock());
    ControlSocketOptions options;
    ControlServer server;
    errno = 0;
    CHECK(!server.start("{}", nullptr, nullptr, dir.sock(), &options));
    CHECK_EQ(errno, EADDRINUSE);
    CHECK_EQ(inode_of(dir.sock()), inode);
    // The listener still gets its connections.
    RawFd fd(raw_connect(dir.sock()));
    CHECK(fd.fd >= 0);
    pollfd p = {listener, POLLIN, 0};
    CHECK(poll(&p, 1, 2000) == 1);
    close(listener);
}

void test_the_lock_is_honoured() {
    // The lock alone (no socket file yet, as in the instant between two steps of another
    // server's start) is enough to be refused.
    TestDir dir;
    const std::string lock_path = dir.sock() + ".lock";
    int lock = open(lock_path.c_str(), O_RDWR | O_CREAT, 0600);
    REQUIRE(lock >= 0);
    REQUIRE(flock(lock, LOCK_EX | LOCK_NB) == 0);
    ControlSocketOptions options;
    ControlServer server;
    errno = 0;
    CHECK(!server.start("{}", nullptr, nullptr, dir.sock(), &options));
    CHECK_EQ(errno, EADDRINUSE);
    CHECK(!exists(dir.sock()));
    close(lock);
    CHECK(server.start("{}", nullptr, nullptr, dir.sock(), &options));
    // While it runs, the lock is held: another process-level opener cannot take it.
    int other = open(lock_path.c_str(), O_RDWR);
    REQUIRE(other >= 0);
    CHECK(flock(other, LOCK_EX | LOCK_NB) != 0);
    server.stop();
    // Stopped: released.
    CHECK(flock(other, LOCK_EX | LOCK_NB) == 0);
    close(other);
}

void test_stop_removes_only_its_own_socket() {
    Fixture f;
    REQUIRE(f.start());
    // Somebody else's socket under the same name (this one's file removed behind its back).
    REQUIRE(unlink(f.dir.sock().c_str()) == 0);
    int other = raw_listen(f.dir.sock());
    REQUIRE(other >= 0);
    const ino_t inode = inode_of(f.dir.sock());
    f.server.stop();
    CHECK(is_socket(f.dir.sock()));
    CHECK_EQ(inode_of(f.dir.sock()), inode);
    close(other);
}

void test_lock_file_checks() {
    ControlSocketOptions options;
    // A link at the place of the lock file, to a file of the user: not followed (ELOOP). The
    // link and the file stay as they were, no socket is made.
    {
        TestDir dir;
        const std::string lock = dir.sock() + ".lock";
        const std::string target = dir.file("target");
        {
            int fd = open(target.c_str(), O_CREAT | O_WRONLY, 0600);
            REQUIRE(fd >= 0);
            REQUIRE(write(fd, "keep", 4) == 4);
            close(fd);
        }
        REQUIRE(symlink(target.c_str(), lock.c_str()) == 0);
        ControlServer server;
        errno = 0;
        CHECK(!server.start("{}", nullptr, nullptr, dir.sock(), &options));
        CHECK_EQ(errno, ELOOP);
        CHECK(!exists(dir.sock()));
        struct stat info;
        CHECK(lstat(lock.c_str(), &info) == 0 && S_ISLNK(info.st_mode));
        CHECK(lstat(target.c_str(), &info) == 0 && info.st_size == 4);
    }
    // A link to nothing: following it with O_CREAT would create the file it names.
    {
        TestDir dir;
        const std::string target = dir.file("made-through-the-link");
        REQUIRE(symlink(target.c_str(), (dir.sock() + ".lock").c_str()) == 0);
        ControlServer server;
        errno = 0;
        CHECK(!server.start("{}", nullptr, nullptr, dir.sock(), &options));
        CHECK_EQ(errno, ELOOP);
        CHECK(!exists(target));
        CHECK(!exists(dir.sock()));
    }
    // Not a regular file: a FIFO (which open() would take) is refused with EACCES.
    {
        TestDir dir;
        REQUIRE(mkfifo((dir.sock() + ".lock").c_str(), 0600) == 0);
        ControlServer server;
        errno = 0;
        CHECK(!server.start("{}", nullptr, nullptr, dir.sock(), &options));
        CHECK_EQ(errno, EACCES);
        CHECK(!exists(dir.sock()));
        cs::Fd fd;
        CHECK_EQ(cs::open_lock_file(dir.sock() + ".lock", geteuid(), &fd), EACCES);
        CHECK(!fd.valid());
    }
    // A folder.
    {
        TestDir dir;
        REQUIRE(mkdir((dir.sock() + ".lock").c_str(), 0700) == 0);
        ControlServer server;
        errno = 0;
        CHECK(!server.start("{}", nullptr, nullptr, dir.sock(), &options));
        CHECK(errno != 0);
        CHECK(!exists(dir.sock()));
        rmdir((dir.sock() + ".lock").c_str());
    }
    // The owner: another user is simulated by asking for another uid (the folder check of a
    // server start would refuse first, so the step is called directly).
    {
        TestDir dir;
        const std::string lock = dir.sock() + ".lock";
        cs::Fd fd;
        CHECK_EQ(cs::open_lock_file(lock, geteuid() + 1, &fd), EACCES);
        CHECK(!fd.valid());
        CHECK_EQ(cs::open_lock_file(lock, geteuid(), &fd), 0);
        CHECK(fd.valid());
        CHECK_EQ(mode_of(lock), 0600);
        CHECK((fcntl(fd.get(), F_GETFD) & FD_CLOEXEC) != 0);
    }
}

void test_socket_file_checks() {
    // What is at the path before bind (another owner simulated by another uid).
    {
        TestDir dir;
        const uid_t me = geteuid();
        CHECK_EQ(cs::clear_stale_socket(dir.sock(), me), 0);  // nothing there
        int fd = raw_listen(dir.sock());
        REQUIRE(fd >= 0);
        CHECK_EQ(cs::clear_stale_socket(dir.sock(), me), EADDRINUSE);  // somebody listens
        close(fd);                                                     // now it is stale
        const ino_t inode = inode_of(dir.sock());
        CHECK_EQ(cs::clear_stale_socket(dir.sock(), me + 1), EACCES);  // another user's: left
        CHECK_EQ(inode_of(dir.sock()), inode);
        CHECK_EQ(cs::clear_stale_socket(dir.sock(), me), 0);  // ours and dead: removed
        CHECK(!exists(dir.sock()));
        int file = open(dir.sock().c_str(), O_CREAT | O_WRONLY, 0600);
        REQUIRE(file >= 0);
        close(file);
        CHECK_EQ(cs::clear_stale_socket(dir.sock(), me), EEXIST);  // a file: never removed
        CHECK(exists(dir.sock()));
    }
    // The file bind() made.
    {
        TestDir dir;
        dev_t device = 0;
        ino_t inode = 0;
        CHECK_EQ(cs::check_bound_socket(dir.sock(), geteuid(), &device, &inode), ENOENT);
        int fd = raw_listen(dir.sock());
        REQUIRE(fd >= 0);
        CHECK_EQ(cs::check_bound_socket(dir.sock(), geteuid() + 1, &device, &inode), EACCES);
        CHECK_EQ(inode, inode_of(dir.sock()));  // known, so that the refused file can be removed
        device = 0;
        inode = 0;
        CHECK_EQ(cs::check_bound_socket(dir.sock(), geteuid(), &device, &inode), 0);
        CHECK_EQ(inode, inode_of(dir.sock()));
        CHECK(device != 0);
        close(fd);
        unlink(dir.sock().c_str());
        int file = open(dir.sock().c_str(), O_CREAT | O_WRONLY, 0600);
        REQUIRE(file >= 0);
        close(file);
        CHECK_EQ(cs::check_bound_socket(dir.sock(), geteuid(), &device, &inode), EACCES);
    }
}

void test_a_second_subscribe_sends_no_duplicate() {
    // A snapshot is queued for a subscriber only if it is newer than the last one queued for it:
    // a second Subscribe on the same connection, with the configuration unchanged, does not send
    // the same snapshot again. A change still comes.
    Fixture f;
    REQUIRE(f.start());
    RawFd fd(f.connect_raw());
    REQUIRE(fd.fd >= 0);
    CHECK(raw_send(fd.fd, subscribe_frame()));
    ControlMessage message;
    CHECK(raw_read_frame(fd.fd, &message, 5000));
    CHECK(message.type == ControlMessageType::kConfigSnapshot);
    std::vector<std::uint8_t> again = subscribe_frame();
    const std::vector<std::uint8_t> ping = frame(ControlMessageType::kPing);
    again.insert(again.end(), ping.begin(), ping.end());
    CHECK(raw_send(fd.fd, again));
    int snapshots = 0;
    int pongs = 0;
    while (raw_read_frame(fd.fd, &message, 400)) {
        if (message.type == ControlMessageType::kConfigSnapshot) ++snapshots;
        if (message.type == ControlMessageType::kPong) ++pongs;
    }
    CHECK_EQ(snapshots, 0);
    CHECK_EQ(pongs, 1);
    CHECK(f.server.publish_snapshot(R"({"v":2})"));
    CHECK(raw_read_frame(fd.fd, &message, 5000));
    CHECK(message.type == ControlMessageType::kConfigSnapshot);
    CHECK(message.payload == R"({"v":2})");
    CHECK_EQ(f.server.subscriber_count(), 1);
}

// ---------------------------------------------------------------------------------------------
// The folder and the peer

void test_directory_checks() {
    ControlSocketOptions options;
    // Not acceptable: nothing is created in it.
    for (mode_t mode : {0755, 0750, 0705, 0770, 0777, 0710}) {
        TestDir dir;
        REQUIRE(chmod(dir.path().c_str(), mode) == 0);
        ControlServer server;
        errno = 0;
        const bool started = server.start("{}", nullptr, nullptr, dir.sock(), &options);
        if (started || errno != EACCES) std::printf("  mode %o (errno %d)\n", mode, errno);
        CHECK(!started);
        CHECK_EQ(errno, EACCES);
        CHECK(dir.entries().empty());
        REQUIRE(chmod(dir.path().c_str(), 0700) == 0);
    }
    // The right one is accepted.
    {
        TestDir dir;
        ControlServer server;
        CHECK(server.start("{}", nullptr, nullptr, dir.sock(), &options));
    }
    // Owned by someone else: simulated (the check compares with the configured user), and the
    // real thing, a folder of root.
    {
        TestDir dir;
        ControlSocketOptions other = options;
        other.directory_uid = static_cast<std::int64_t>(geteuid()) + 1;
        ControlServer server;
        errno = 0;
        CHECK(!server.start("{}", nullptr, nullptr, dir.sock(), &other));
        CHECK_EQ(errno, EACCES);
        CHECK(dir.entries().empty());
    }
    {
        ControlServer server;
        errno = 0;
        CHECK(!server.start("{}", nullptr, nullptr, "/private/var/empty/zhiyi-test.sock", &options));
        CHECK(errno == EACCES);
        CHECK(!exists("/private/var/empty/zhiyi-test.sock"));
        CHECK(!exists("/private/var/empty/zhiyi-test.sock.lock"));
    }
    // A link where the folder should be, even to a good folder.
    {
        TestDir real, holder;
        const std::string link = holder.file("link");
        REQUIRE(symlink(real.path().c_str(), link.c_str()) == 0);
        ControlServer server;
        errno = 0;
        CHECK(!server.start("{}", nullptr, nullptr, link + "/c.sock", &options));
        CHECK_EQ(errno, ELOOP);
        CHECK(real.entries().empty());
    }
    // A file, a missing folder, a relative path, a path that is too long.
    {
        TestDir dir;
        {
            int fd = open(dir.file("f").c_str(), O_CREAT | O_WRONLY, 0600);
            REQUIRE(fd >= 0);
            close(fd);
        }
        ControlServer server;
        errno = 0;
        CHECK(!server.start("{}", nullptr, nullptr, dir.file("f") + "/c.sock", &options));
        CHECK_EQ(errno, ENOTDIR);
        errno = 0;
        CHECK(!server.start("{}", nullptr, nullptr, dir.file("missing") + "/c.sock", &options));
        CHECK_EQ(errno, ENOENT);
        errno = 0;
        CHECK(!server.start("{}", nullptr, nullptr, "c.sock", &options));
        CHECK_EQ(errno, EINVAL);
        errno = 0;
        CHECK(!server.start("{}", nullptr, nullptr, dir.path() + "/" + std::string(120, 'a'), &options));
        CHECK_EQ(errno, ENAMETOOLONG);
        CHECK(!ControlClient().start(nullptr, std::string("c.sock"), &options));
    }
    // The wstring overloads (the Windows signatures) take a channel name here, and refuse nothing
    // else.
    {
        ControlServer server;
        errno = 0;
        CHECK(!server.start("{}", nullptr, std::wstring()));
        CHECK_EQ(errno, EINVAL);
        errno = 0;
        CHECK(!server.start("{}", nullptr, std::wstring(L"../etc")));
        CHECK_EQ(errno, EINVAL);
        unsigned long error = 0;
        ControlMessage response;
        CHECK(!send_control_request(ControlMessageType::kPing, "", ControlMessageType::kPong,
                                    &response, &error));
        CHECK_EQ(error, EINVAL);
        CHECK(!replace_user_config("{}", nullptr, &error));
        CHECK_EQ(error, EINVAL);
        CHECK(!ControlClient().start(nullptr));
    }
}

void test_client_checks_the_directory() {
    Fixture f;
    REQUIRE(f.start());
    unsigned long error = 0;
    CHECK(f.ping(&error));
    // The folder is opened up after the server started: a client does not go in.
    REQUIRE(chmod(f.dir.path().c_str(), 0755) == 0);
    const auto begin = std::chrono::steady_clock::now();
    CHECK(!f.ping(&error, 5000));
    CHECK_EQ(error, EACCES);
    CHECK(std::chrono::steady_clock::now() - begin < 2s);  // refused at once, not retried
    CHECK(!f.replace("{}", nullptr, &error));
    CHECK_EQ(error, EACCES);
    REQUIRE(chmod(f.dir.path().c_str(), 0700) == 0);
    CHECK(f.ping(&error));

    // Another owner expected.
    ControlSocketOptions other = f.options;
    other.directory_uid = static_cast<std::int64_t>(geteuid()) + 1;
    ControlMessage response;
    CHECK(!send_control_request(ControlMessageType::kPing, "", ControlMessageType::kPong, &response,
                                &error, 3000, f.dir.sock(), 0, &other));
    CHECK_EQ(error, EACCES);

    // A subscriber does not connect either.
    Snapshots snapshots;
    ControlClient client;
    CHECK(client.start(snapshots.handler(), f.dir.sock(), &other));
    msleep(300);
    CHECK_EQ(snapshots.count(), 0);
    CHECK_EQ(f.server.subscriber_count(), 0);
    client.stop();
}

void test_peer_checks() {
    Fixture f;
    REQUIRE(f.start());
    unsigned long error = 0;
    ControlSocketOptions other = f.options;
    other.peer_uid = static_cast<std::int64_t>(geteuid()) + 1;

    // The client does not talk to a server of another user.
    ControlMessage response;
    CHECK(!send_control_request(ControlMessageType::kPing, "", ControlMessageType::kPong, &response,
                                &error, 3000, f.dir.sock(), 0, &other));
    CHECK_EQ(error, EACCES);
    CHECK(f.ping());

    // And the server does not talk to a client of another user: it hangs up without a word.
    Fixture g;
    g.options.peer_uid = static_cast<std::int64_t>(geteuid()) + 1;
    REQUIRE(g.start());
    RawFd fd(g.connect_raw());
    REQUIRE(fd.fd >= 0);
    raw_send(fd.fd, frame(ControlMessageType::kPing));
    const Drained drained = drain_until_eof(fd.fd, 5000);
    CHECK(drained.eof);
    CHECK_EQ(drained.bytes, 0);
    RawFd subscriber(g.connect_raw());
    REQUIRE(subscriber.fd >= 0);
    raw_send(subscriber.fd, subscribe_frame());
    const Drained none = drain_until_eof(subscriber.fd, 5000);
    CHECK(none.eof);
    CHECK_EQ(none.bytes, 0);
    CHECK_EQ(g.server.subscriber_count(), 0);
    // A real client (default options) gets no answer either, and the handler is never asked.
    CHECK(!send_control_request(ControlMessageType::kPing, "", ControlMessageType::kPong, &response,
                                &error, 3000, g.dir.sock(), 2000, nullptr));
    if (error != ECONNRESET && error != EPIPE) std::printf("  hung up on: error %lu\n", error);
    CHECK(error == ECONNRESET || error == EPIPE);
    CHECK_EQ(g.mutation_calls.load(), 0);
}

// ---------------------------------------------------------------------------------------------
// Time: slow handlers, slow peers, idle peers

// A latch the test opens.
class Gate {
public:
    void open() {
        {
            std::lock_guard<std::mutex> lock(mutex_);
            open_ = true;
        }
        cv_.notify_all();
    }
    void wait() {
        std::unique_lock<std::mutex> lock(mutex_);
        cv_.wait(lock, [this] { return open_; });
    }
    // The handler says it is inside.
    void entered() {
        {
            std::lock_guard<std::mutex> lock(mutex_);
            ++inside_;
        }
        cv_.notify_all();
    }
    bool wait_entered(int count, int milliseconds) {
        std::unique_lock<std::mutex> lock(mutex_);
        return cv_.wait_for(lock, std::chrono::milliseconds(milliseconds),
                            [&] { return inside_ >= count; });
    }

private:
    std::mutex mutex_;
    std::condition_variable cv_;
    bool open_ = false;
    int inside_ = 0;
};

void test_slow_handler_against_the_timeout() {
    Gate gate;
    std::atomic<int> completed{0};
    Fixture f;
    f.request_hook = [&](ControlMessageType, const std::string& payload, ControlMessageType*,
                         std::string* reply) {
        if (payload == "slow") {
            gate.entered();
            gate.wait();
            completed.fetch_add(1);
        }
        *reply = "re:" + payload;
        return true;
    };
    REQUIRE(f.start());

    // The answer takes longer than the client waits: the client gives up with ETIMEDOUT. The
    // handler is held until the client has returned, so a client that waited for ever hangs here.
    unsigned long error = 0;
    std::string reply;
    CHECK(!f.request("slow", &reply, &error, 3000, 200));
    CHECK_EQ(error, ETIMEDOUT);
    CHECK(gate.wait_entered(1, 5000));

    // Another client is served while the first handler is still inside (one thread each).
    CHECK(f.ping());
    CHECK(f.request("fast", &reply));
    CHECK(reply == "re:fast");

    // Let it go: the server writes to a client that has gone, and goes on.
    gate.open();
    CHECK(wait_until(5000, [&] { return completed.load() == 1; }));
    CHECK(f.ping());
    CHECK(f.request("again", &reply));

    // response_timeout_ms is what the answer gets (not timeout_ms): 100 ms to connect and write,
    // an answer that takes 400 ms.
    Fixture g;
    g.request_hook = [&](ControlMessageType, const std::string& payload, ControlMessageType*,
                         std::string* answer) {
        msleep(400);
        *answer = "late:" + payload;
        return true;
    };
    REQUIRE(g.start());
    CHECK(g.request("x", &reply, &error, 100, 10000));
    CHECK(reply == "late:x");
    // 0 means timeout_ms.
    CHECK(!g.request("x", &reply, &error, 150, 0));
    CHECK_EQ(error, ETIMEDOUT);
    // Negative means no limit.
    CHECK(g.request("x", &reply, &error, 100, -1));
    CHECK(reply == "late:x");
}

void test_no_sigpipe_when_the_client_is_gone() {
    // The default action of SIGPIPE ends the process: this test is its own failure if a write to
    // a closed socket is not turned into an error.
    signal(SIGPIPE, SIG_DFL);
    Gate gate;
    Fixture f;
    f.request_hook = [&](ControlMessageType, const std::string&, ControlMessageType*,
                         std::string* reply) {
        gate.entered();
        gate.wait();
        *reply = "reply";
        return true;
    };
    REQUIRE(f.start());
    for (int i = 0; i < 5; ++i) {
        RawFd fd(f.connect_raw());
        REQUIRE(fd.fd >= 0);
        CHECK(raw_send(fd.fd, frame(ControlMessageType::kLexiconRequest, "q")));
        CHECK(gate.wait_entered(i + 1, 5000));
        fd.reset();  // gone before the answer
    }
    gate.open();
    CHECK(wait_until(5000, [&] { return f.request_calls.load() == 5; }));
    msleep(100);
    CHECK(f.request("alive", nullptr));
    // The same for a subscriber that vanishes while a snapshot is on its way.
    for (int i = 0; i < 20; ++i) {
        RawFd fd(f.connect_raw());
        REQUIRE(fd.fd >= 0);
        raw_send(fd.fd, subscribe_frame());
        fd.reset();
        f.server.publish_snapshot("{\"i\":" + std::to_string(i) + "}");
    }
    CHECK(f.ping());
}

void test_server_time_limits() {
    Fixture f;
    f.options.io_timeout_ms = 300;
    f.options.idle_timeout_ms = 400;
    REQUIRE(f.start());

    // Half a header, then nothing.
    {
        RawFd fd(f.connect_raw());
        REQUIRE(fd.fd >= 0);
        const auto begin = std::chrono::steady_clock::now();
        const auto bytes = frame(ControlMessageType::kPing);
        CHECK(raw_send(fd.fd, bytes.data(), 5));
        const Drained drained = drain_until_eof(fd.fd, 10000);
        CHECK(drained.eof);
        CHECK(std::chrono::steady_clock::now() - begin >= 250ms);  // it did wait for the rest
    }
    // A header that promises a payload that does not come.
    {
        RawFd fd(f.connect_raw());
        REQUIRE(fd.fd >= 0);
        const auto bytes = frame(ControlMessageType::kReplaceUserConfig, std::string(100, 'x'));
        CHECK(raw_send(fd.fd, bytes.data(), sizeof(ControlHeader) + 10));
        CHECK(drain_until_eof(fd.fd, 10000).eof);
    }
    // One byte every 100 ms: each byte is in time, the frame is not. (28 bytes would take 2.8 s;
    // the deadline is 300 ms for the frame, not for each byte.)
    {
        RawFd fd(f.connect_raw());
        REQUIRE(fd.fd >= 0);
        const auto bytes = frame(ControlMessageType::kPing);
        bool closed = false;
        size_t sent = 0;
        for (std::uint8_t byte : bytes) {
            if (!raw_send(fd.fd, &byte, 1)) {
                closed = true;
                break;
            }
            ++sent;
            if (drain_until_eof(fd.fd, 100).eof) {
                closed = true;
                break;
            }
        }
        CHECK(closed);
        CHECK(sent < bytes.size());
    }
    // Says nothing at all.
    {
        RawFd fd(f.connect_raw());
        REQUIRE(fd.fd >= 0);
        const auto begin = std::chrono::steady_clock::now();
        CHECK(drain_until_eof(fd.fd, 10000).eof);
        CHECK(std::chrono::steady_clock::now() - begin >= 300ms);
    }
    // Talks, and stays: the idle time starts again with each frame.
    {
        RawFd fd(f.connect_raw());
        REQUIRE(fd.fd >= 0);
        ControlMessage message;
        for (int i = 0; i < 4; ++i) {
            msleep(250);
            CHECK(raw_send(fd.fd, frame(ControlMessageType::kPing)));
            CHECK(raw_read_frame(fd.fd, &message, 5000));
        }
    }
    // A subscriber may be quiet for longer than the idle time.
    {
        RawFd fd(f.connect_raw());
        REQUIRE(fd.fd >= 0);
        CHECK(raw_send(fd.fd, subscribe_frame()));
        ControlMessage message;
        CHECK(raw_read_frame(fd.fd, &message, 5000));
        CHECK(message.type == ControlMessageType::kConfigSnapshot);
        msleep(1300);  // over three idle times
        CHECK(f.server.publish_snapshot(R"({"late":1})"));
        CHECK(raw_read_frame(fd.fd, &message, 5000));
        CHECK(message.payload == R"({"late":1})");
        CHECK_EQ(f.server.subscriber_count(), 1);
    }
    CHECK(f.ping());
}

void test_a_subscriber_that_does_not_read_is_dropped() {
    Fixture f;
    f.options.io_timeout_ms = 400;
    REQUIRE(f.start());
    Snapshots good;
    ControlClient client;
    CHECK(client.start(good.handler(), f.dir.sock(), &f.options));
    CHECK(wait_until(5000, [&] { return good.count() == 1; }));

    RawFd stalled(f.connect_raw());
    REQUIRE(stalled.fd >= 0);
    CHECK(raw_send(stalled.fd, subscribe_frame()));
    CHECK(wait_until(5000, [&] { return f.server.subscriber_count() == 2; }));
    // The biggest snapshots, over and over: the socket buffers of the stalled one fill up.
    ConfigGeneration generation;
    for (int i = 0; i < 6; ++i) {
        const std::string big = "{\"k\":\"" + std::string(CONTROL_MAX_PAYLOAD - 20, 'a' + i) + "\"}";
        const auto begin = std::chrono::steady_clock::now();
        CHECK(f.server.publish_snapshot(big, &generation));
        // Publishing never waits for a subscriber.
        CHECK(std::chrono::steady_clock::now() - begin < 1s);
        msleep(50);
    }
    // The stalled one is dropped; the good one has the latest.
    CHECK(wait_until(10000, [&] { return f.server.subscriber_count() == 1; }));
    CHECK(wait_until(5000, [&] { return good.last_generation() == generation; }));
    CHECK(f.ping());
}

// ---------------------------------------------------------------------------------------------
// Stopping

void test_stop_with_nothing_connected() {
    Fixture f;
    f.options.io_timeout_ms = 60000;
    f.options.idle_timeout_ms = 60000;
    REQUIRE(f.start());
    // The accept thread is blocked with nothing to accept.
    msleep(50);
    must_finish("stop with the accept loop blocked", 10000, [&] { f.server.stop(); });
    CHECK(!exists(f.dir.sock()));
    // The lock is free.
    int lock = open((f.dir.sock() + ".lock").c_str(), O_RDWR);
    REQUIRE(lock >= 0);
    CHECK(flock(lock, LOCK_EX | LOCK_NB) == 0);
    close(lock);
    // Stopping twice, and a start after a stop (a new epoch).
    const std::uint64_t epoch = f.server.generation().server_epoch;
    must_finish("second stop", 10000, [&] { f.server.stop(); });
    REQUIRE(f.start());
    CHECK(f.server.generation().server_epoch != epoch);
    CHECK(f.ping());
    // The destructor stops too.
    {
        Fixture g;
        REQUIRE(g.start());
        must_finish("destructor", 10000, [&] { g.server.stop(); });
    }
}

void test_stop_with_clients_blocked() {
    Fixture f;
    f.options.io_timeout_ms = 60000;
    f.options.idle_timeout_ms = 60000;
    REQUIRE(f.start());

    RawFd idle(f.connect_raw());            // says nothing: the server waits for its first byte
    RawFd half_header(f.connect_raw());     // half a header: the server waits for the rest
    RawFd half_payload(f.connect_raw());    // a header and part of the payload
    RawFd subscriber(f.connect_raw());      // subscribed and quiet
    REQUIRE(idle.fd >= 0 && half_header.fd >= 0 && half_payload.fd >= 0 && subscriber.fd >= 0);
    const auto ping = frame(ControlMessageType::kPing);
    CHECK(raw_send(half_header.fd, ping.data(), 11));
    const auto replace = frame(ControlMessageType::kReplaceUserConfig, std::string(200, 'y'));
    CHECK(raw_send(half_payload.fd, replace.data(), sizeof(ControlHeader) + 50));
    CHECK(raw_send(subscriber.fd, subscribe_frame()));
    ControlMessage message;
    CHECK(raw_read_frame(subscriber.fd, &message, 5000));
    Snapshots snapshots;
    ControlClient client;
    CHECK(client.start(snapshots.handler(), f.dir.sock(), &f.options));
    CHECK(wait_until(5000, [&] { return snapshots.count() == 1; }));
    msleep(100);

    must_finish("stop with clients blocked in reads", 10000, [&] { f.server.stop(); });
    // Every one of them saw the connection end.
    CHECK(drain_until_eof(idle.fd, 5000).eof);
    CHECK(drain_until_eof(half_header.fd, 5000).eof);
    CHECK(drain_until_eof(half_payload.fd, 5000).eof);
    CHECK(drain_until_eof(subscriber.fd, 5000).eof);
    CHECK_EQ(f.mutation_calls.load(), 0);
    // The ControlClient notices and keeps trying; it stops promptly.
    must_finish("client stop after the server went away", 10000, [&] { client.stop(); });
}

void test_stop_with_a_write_blocked() {
    Fixture f;
    f.options.io_timeout_ms = 60000;
    REQUIRE(f.start());
    RawFd stalled(f.connect_raw());
    REQUIRE(stalled.fd >= 0);
    CHECK(raw_send(stalled.fd, subscribe_frame()));
    ControlMessage message;
    CHECK(raw_read_frame(stalled.fd, &message, 5000));
    // From here the peer reads nothing. A 64 KiB snapshot is more than the buffers hold (8 KiB each
    // way), so the server's thread is stuck in the write.
    for (int i = 0; i < 3; ++i) {
        const std::string big = "{\"k\":\"" + std::string(CONTROL_MAX_PAYLOAD - 20, 'a' + i) + "\"}";
        CHECK(f.server.publish_snapshot(big));
        msleep(100);
    }
    must_finish("stop with a write blocked", 10000, [&] { f.server.stop(); });
    CHECK(drain_until_eof(stalled.fd, 5000).eof);
}

void test_stop_waits_for_a_handler_and_then_finishes() {
    Gate gate;
    Fixture f;
    f.request_hook = [&](ControlMessageType, const std::string&, ControlMessageType*,
                         std::string* reply) {
        gate.entered();
        gate.wait();
        *reply = "done";
        return true;
    };
    REQUIRE(f.start());
    std::string reply;
    unsigned long error = 0;
    std::thread requester([&]() { f.request("x", &reply, &error, 3000, 20000); });
    CHECK(gate.wait_entered(1, 5000));
    std::atomic<bool> stopped{false};
    std::thread stopper([&]() {
        f.server.stop();
        stopped.store(true);
    });
    msleep(200);
    // A handler cannot be interrupted: stop() is waiting for it, not abandoning it.
    CHECK(!stopped.load());
    gate.open();
    must_finish("stop after the handler returned", 10000, [&] { stopper.join(); });
    requester.join();
    CHECK(stopped.load());
    CHECK(reply == "done");
}

void test_client_stop_while_waiting() {
    TestDir dir;
    ControlSocketOptions options;
    // A client that has no server to connect to is in its retry wait: stop() ends that.
    for (int i = 0; i < 5; ++i) {
        Snapshots snapshots;
        ControlClient client;
        CHECK(client.start(snapshots.handler(), dir.sock(), &options));
        msleep(30 * i);
        must_finish("client stop while reconnecting", 10000, [&] { client.stop(); });
        CHECK(!client.is_running());
    }
    // Connected and quiet (blocked in the read).
    {
        Fixture f;
        f.options.io_timeout_ms = 60000;
        REQUIRE(f.start());
        Snapshots snapshots;
        ControlClient client;
        CHECK(client.start(snapshots.handler(), f.dir.sock(), &f.options));
        CHECK(wait_until(5000, [&] { return snapshots.count() == 1; }));
        must_finish("client stop while connected", 10000, [&] { client.stop(); });
    }
    // Waiting in a connect that the server never completes: a listening socket that never
    // accepts and whose queue is full.
    // (A client stops while a patch is being written to a server that does not read: below.)
    {
        TestDir stalled_dir;
        int listener = raw_listen(stalled_dir.sock());
        REQUIRE(listener >= 0);
        Snapshots snapshots;
        ControlClient client;
        ControlSocketOptions slow = options;
        slow.io_timeout_ms = 60000;
        CHECK(client.start(snapshots.handler(), stalled_dir.sock(), &slow));
        msleep(100);  // connected (the kernel completes it), subscribe written, no answer ever
        for (int i = 0; i < 30; ++i) {
            client.patch_user_config(std::string(CONTROL_MAX_PAYLOAD, 'p'));
        }
        msleep(100);
        must_finish("client stop with a server that does not answer", 10000,
                    [&] { client.stop(); });
        close(listener);
    }
}

void test_client_stop_during_the_reconnect_pause() {
    // With nobody to connect to the pauses grow (100, 200, 400, 800, 1600 ms ...): after 3.6 s the
    // client is in the middle of a long one, and stop() must not wait for it to end.
    TestDir dir;
    ControlSocketOptions options;
    Snapshots snapshots;
    ControlClient client;
    CHECK(client.start(snapshots.handler(), dir.sock(), &options));
    msleep(3600);
    const auto begin = std::chrono::steady_clock::now();
    must_finish("client stop in a long reconnect pause", 10000, [&] { client.stop(); });
    CHECK(std::chrono::steady_clock::now() - begin < 1000ms);
}

void test_client_writes_to_a_server_that_has_gone() {
    // The server of this test reads the subscription and hangs up. The client goes on writing
    // (patches) to the closed connection: an error, not a signal.
    signal(SIGPIPE, SIG_DFL);
    TestDir dir;
    FakeServer fake(
        dir.sock(),
        [](int fd, int) {
            ControlMessage subscribe;
            raw_read_frame(fd, &subscribe, 5000);
        },
        /*hold_open=*/false);
    REQUIRE(fake.ok());
    ControlSocketOptions options;
    Snapshots snapshots;
    ControlClient client;
    CHECK(client.start(snapshots.handler(), dir.sock(), &options));
    for (int i = 0; i < 200; ++i) {
        client.patch_user_config("{\"i\":" + std::to_string(i) + "}");
        msleep(5);
    }
    CHECK(client.is_running());
    CHECK(fake.connections() >= 2);  // it did go on, and came back
    client.stop();
}

// ---------------------------------------------------------------------------------------------
// Reconnecting: pauses

void test_client_backs_off_from_a_server_that_hangs_up() {
    // A listener that accepts and closes at once (what a full server does, or a socket that is no
    // control server): the client must not reconnect in a loop. With the default pauses (100,
    // 200, 400, 800, 1600 ms) that is about 5 connections in 2 s; a client that reconnects without
    // a pause makes tens of thousands and keeps a core busy.
    TestDir dir;
    FakeServer fake(dir.sock(), [](int, int) {}, /*hold_open=*/false);
    REQUIRE(fake.ok());
    ControlSocketOptions options;
    Snapshots snapshots;
    ControlClient client;
    const long long cpu_before = cpu_ms();
    CHECK(client.start(snapshots.handler(), dir.sock(), &options));
    msleep(2000);
    const int connections = fake.connections();
    const long long cpu_used = cpu_ms() - cpu_before;
    must_finish("client stop", 10000, [&] { client.stop(); });
    if (connections > 12 || cpu_used >= 500) {
        std::printf("  %d connections and %lld ms of CPU in 2 s\n", connections, cpu_used);
    }
    CHECK(connections >= 2);  // it does try again
    CHECK(connections <= 12);
    CHECK(cpu_used < 500);
    CHECK_EQ(snapshots.count(), 0);
    // Between two connections there is always at least the first pause (100 ms): the next one
    // starts after the client has seen the previous one end, which is after it was accepted.
    const std::vector<long long> times = fake.accept_times();
    int too_soon = 0;
    for (size_t i = 1; i < times.size(); ++i) {
        if (times[i] - times[i - 1] < 95) ++too_soon;
    }
    if (too_soon != 0) std::printf("  %d connections came less than 95 ms after the one before\n", too_soon);
    CHECK_EQ(too_soon, 0);
}

void test_client_backs_off_from_a_full_server() {
    // The same against a real server that has no room: it accepts and closes each connection.
    // Both sides would burn CPU (the client connecting, the server accepting) without the pause.
    Fixture f;
    f.options.max_clients = 1;
    f.options.idle_timeout_ms = 60000;
    REQUIRE(f.start());
    RawFd held(f.connect_raw());
    REQUIRE(held.fd >= 0);
    ControlMessage message;
    CHECK(raw_send(held.fd, frame(ControlMessageType::kPing)));
    CHECK(raw_read_frame(held.fd, &message, 5000));  // it is served: the one place is taken
    Snapshots snapshots;
    ControlClient client;
    const long long cpu_before = cpu_ms();
    CHECK(client.start(snapshots.handler(), f.dir.sock(), &f.options));
    msleep(2000);
    const long long cpu_used = cpu_ms() - cpu_before;
    if (cpu_used >= 500) std::printf("  %lld ms of CPU in 2 s\n", cpu_used);
    CHECK(cpu_used < 500);
    CHECK_EQ(snapshots.count(), 0);
    // The place comes free: the client gets in after at most one more pause (2 s at most).
    held.reset();
    CHECK(wait_until(10000, [&] { return snapshots.count() == 1; }));
    must_finish("client stop", 10000, [&] { client.stop(); });
}

// The gaps between the accepts of a FakeServer.
std::vector<long long> gaps_of(const std::vector<long long>& times) {
    std::vector<long long> gaps;
    for (size_t i = 1; i < times.size(); ++i) gaps.push_back(times[i] - times[i - 1]);
    return gaps;
}

void test_client_pause_is_capped_and_reset() {
    // The cap: pauses of 20 ms doubling up to 100 ms against a server that hangs up. Ten
    // connections come within about 0.9 s; without the cap the tenth would come after 10 s (and
    // the pause would double until the int overflows).
    {
        TestDir dir;
        FakeServer fake(dir.sock(), [](int, int) {}, /*hold_open=*/false);
        REQUIRE(fake.ok());
        ControlSocketOptions options;
        options.reconnect_min_ms = 20;
        options.reconnect_max_ms = 100;
        Snapshots snapshots;
        ControlClient client;
        CHECK(client.start(snapshots.handler(), dir.sock(), &options));
        const bool ten = wait_until(4000, [&] { return fake.connections() >= 10; });
        must_finish("client stop", 10000, [&] { client.stop(); });
        CHECK(ten);
        const std::vector<long long> gaps = gaps_of(fake.accept_times());
        for (size_t i = 0; i < gaps.size(); ++i) {
            // 20, 40, 80, then 100 for ever: never less than the pause of that step.
            const long long least = i == 0 ? 15 : i == 1 ? 35 : i == 2 ? 75 : 95;
            if (gaps[i] < least) std::printf("  gap %zu: %lld ms\n", i, gaps[i]);
            CHECK(gaps[i] >= least);
        }
    }
    // The reset: connections 0..6 are accepted and closed, so the pause grows 20, 40, ..., 640
    // and then stays at the cap, 1000 ms. Connection 7 delivers a snapshot (a healthy connection)
    // and is closed: the next pause is the first one again (20 ms), not 1000 ms.
    {
        TestDir dir;
        std::atomic<long long> healthy_closed{0};
        FakeServer fake(
            dir.sock(),
            [&](int fd, int index) {
                if (index != 7) return;
                ControlMessage subscribe;
                if (!raw_read_frame(fd, &subscribe, 5000)) return;
                raw_send(fd, frame(ControlMessageType::kConfigSnapshot, R"({"h":1})", {5, 1}));
                healthy_closed.store(now_ms());
            },
            /*hold_open=*/false);
        REQUIRE(fake.ok());
        ControlSocketOptions options;
        options.reconnect_min_ms = 20;
        options.reconnect_max_ms = 1000;
        Snapshots snapshots;
        ControlClient client;
        CHECK(client.start(snapshots.handler(), dir.sock(), &options));
        const bool nine = wait_until(15000, [&] { return fake.connections() >= 9; });
        must_finish("client stop", 10000, [&] { client.stop(); });
        REQUIRE(nine);
        CHECK_EQ(snapshots.count(), 1);
        const std::vector<long long> times = fake.accept_times();
        const std::vector<long long> gaps = gaps_of(times);
        // Before it: the pause grew to the cap (the gap before connection 7 is 1000 ms).
        CHECK(gaps[5] >= 600);
        CHECK(gaps[6] >= 950);
        const long long after_healthy = times[8] - healthy_closed.load();
        if (after_healthy >= 500) std::printf("  %lld ms after the healthy connection\n", after_healthy);
        CHECK(after_healthy < 500);
    }
    // Pauses below 1 ms are the default (100 ms), a maximum below the minimum is the minimum: a
    // client given 0 must not reconnect in a loop.
    for (int bad : {0, -5}) {
        TestDir dir;
        FakeServer fake(dir.sock(), [](int, int) {}, /*hold_open=*/false);
        REQUIRE(fake.ok());
        ControlSocketOptions options;
        options.reconnect_min_ms = bad;
        options.reconnect_max_ms = bad;
        Snapshots snapshots;
        ControlClient client;
        CHECK(client.start(snapshots.handler(), dir.sock(), &options));
        msleep(1000);
        must_finish("client stop", 10000, [&] { client.stop(); });
        const std::vector<long long> gaps = gaps_of(fake.accept_times());
        CHECK(fake.connections() >= 2);
        CHECK(fake.connections() <= 15);
        int too_soon = 0;
        for (long long gap : gaps) {
            if (gap < 95) ++too_soon;
        }
        CHECK_EQ(too_soon, 0);
    }
}

// ---------------------------------------------------------------------------------------------
// Patches

void test_client_drops_patches_it_cannot_send() {
    // An empty patch and one over the limit can never be delivered (the server drops a client
    // that sends an empty one; the big one does not fit a frame): patch_user_config ignores them.
    // Kept in the queue they would block every later patch, and the client would reconnect for
    // ever trying to send them.
    Fixture f;
    REQUIRE(f.start());
    Snapshots snapshots;
    ControlClient client;
    CHECK(client.start(snapshots.handler(), f.dir.sock(), &f.options));
    CHECK(wait_until(5000, [&] { return snapshots.count() == 1; }));
    client.patch_user_config("");
    client.patch_user_config(std::string(CONTROL_MAX_PAYLOAD + 1, 'x'));
    client.patch_user_config(R"({"after":1})");
    CHECK(wait_until(5000, [&] { return snapshots.last_json() == R"({"after":1})"; }));
    // Exactly the limit is sent.
    const std::string biggest = "{\"k\":\"" + std::string(CONTROL_MAX_PAYLOAD - 8, 'b') + "\"}";
    REQUIRE(biggest.size() == CONTROL_MAX_PAYLOAD);
    client.patch_user_config(biggest);
    CHECK(wait_until(5000, [&] { return snapshots.last_json() == biggest; }));
    msleep(300);
    // One connection the whole time: a reconnection would have brought the snapshot again.
    CHECK_EQ(snapshots.count(), 3);
    {
        std::lock_guard<std::mutex> lock(f.mutex);
        CHECK_EQ(f.mutations.size(), 2);
        if (f.mutations.size() == 2) {
            CHECK(f.mutations[0].second == R"({"after":1})");
            CHECK(f.mutations[1].second == biggest);
        }
    }
    must_finish("client stop", 10000, [&] { client.stop(); });
}

std::string mutation_result_payload(bool succeeded) {
    ControlMutationResult result;
    result.succeeded = succeeded ? 1U : 0U;
    return std::string(reinterpret_cast<const char*>(&result), sizeof(result));
}

ConfigGeneration gen(int epoch, int revision) {
    return {static_cast<std::uint64_t>(epoch), static_cast<std::uint64_t>(revision)};
}

void test_a_patch_is_sent_again_after_a_lost_connection() {
    // The server reads the patch and goes away before it answers: the patch has not been
    // confirmed, so it goes again on the next connection (not lost, not stuck as "in flight").
    TestDir dir;
    std::mutex mutex;
    std::vector<std::pair<int, std::string>> received;  // (connection, patch)
    FakeServer fake(dir.sock(), [&](int fd, int index) {
        ControlMessage message;
        if (!raw_read_frame(fd, &message, 5000)) return;  // the subscription
        raw_send(fd, frame(ControlMessageType::kConfigSnapshot, "{\"c\":" + std::to_string(index) + "}",
                           gen(5, index + 1)));
        if (!raw_read_frame(fd, &message, 5000) ||
            message.type != ControlMessageType::kPatchUserConfig) {
            return;
        }
        {
            std::lock_guard<std::mutex> lock(mutex);
            received.emplace_back(index, message.payload);
        }
        if (index == 0) {
            shutdown(fd, SHUT_RDWR);  // gone without an answer
            return;
        }
        raw_send(fd, frame(ControlMessageType::kMutationResult, mutation_result_payload(true),
                           gen(5, index + 1)));
    });
    REQUIRE(fake.ok());
    ControlSocketOptions options;
    Snapshots snapshots;
    ControlClient client;
    client.patch_user_config(R"({"once":1})");  // queued before the start
    CHECK(client.start(snapshots.handler(), dir.sock(), &options));
    CHECK(wait_until(10000, [&] {
        std::lock_guard<std::mutex> lock(mutex);
        return received.size() >= 2;
    }));
    msleep(200);
    must_finish("client stop", 10000, [&] { client.stop(); });
    std::lock_guard<std::mutex> lock(mutex);
    REQUIRE(received.size() == 2);  // and confirmed on the second: not sent a third time
    CHECK(received[0] == std::make_pair(0, std::string(R"({"once":1})")));
    CHECK(received[1] == std::make_pair(1, std::string(R"({"once":1})")));
}

void test_a_stray_mutation_result_is_refused() {
    // Two patches are queued. The server answers the first one twice. The second answer comes
    // when no patch is in flight (the second patch has not been sent yet): it must not be taken
    // as the answer to that patch, which would then count as done without ever having been
    // sent. The client drops the connection and sends the second patch on the next one.
    TestDir dir;
    std::mutex mutex;
    std::vector<std::pair<int, std::string>> received;
    FakeServer fake(dir.sock(), [&](int fd, int index) {
        ControlMessage message;
        if (!raw_read_frame(fd, &message, 5000)) return;
        raw_send(fd, frame(ControlMessageType::kConfigSnapshot, R"({"s":1})", gen(5, index + 1)));
        for (;;) {
            if (!raw_read_frame(fd, &message, 3000)) return;
            if (message.type != ControlMessageType::kPatchUserConfig) continue;
            {
                std::lock_guard<std::mutex> lock(mutex);
                received.emplace_back(index, message.payload);
            }
            std::vector<std::uint8_t> answer = frame(
                ControlMessageType::kMutationResult, mutation_result_payload(true), gen(5, index + 1));
            if (index == 0) {
                const std::vector<std::uint8_t> once = answer;
                answer.insert(answer.end(), once.begin(), once.end());  // the same answer twice
            }
            raw_send(fd, answer);
        }
    });
    REQUIRE(fake.ok());
    ControlSocketOptions options;
    Snapshots snapshots;
    ControlClient client;
    client.patch_user_config(R"({"first":1})");
    client.patch_user_config(R"({"second":2})");
    CHECK(client.start(snapshots.handler(), dir.sock(), &options));
    const bool second_seen = wait_until(10000, [&] {
        std::lock_guard<std::mutex> lock(mutex);
        for (const auto& r : received) {
            if (r.second == R"({"second":2})") return true;
        }
        return false;
    });
    must_finish("client stop", 10000, [&] { client.stop(); });
    CHECK(second_seen);
    std::lock_guard<std::mutex> lock(mutex);
    int first = 0;
    int second = 0;
    for (const auto& r : received) {
        if (r.second == R"({"first":1})") {
            ++first;
            CHECK_EQ(r.first, 0);
        } else if (r.second == R"({"second":2})") {
            ++second;
            CHECK(r.first >= 1);  // on the next connection
        }
    }
    CHECK_EQ(first, 1);  // its answer did come: it is not sent again
    CHECK_EQ(second, 1);
}

// ---------------------------------------------------------------------------------------------
// Time limits of the client side

void test_a_request_write_has_a_deadline() {
    // timeout_ms covers the write of the request. A server that takes the connection and never
    // reads leaves a 64 KiB request stuck in full buffers (8 KiB each way): the call gives up
    // after timeout_ms (300 ms), not after the 20 s of the answer and not when the server finally
    // hangs up (3 s).
    TestDir dir;
    FakeServer fake(dir.sock(), [](int, int) { msleep(3000); }, /*hold_open=*/false);
    REQUIRE(fake.ok());
    ControlSocketOptions options;
    unsigned long error = 0;
    ControlMessage response;
    const auto begin = std::chrono::steady_clock::now();
    CHECK(!send_control_request(ControlMessageType::kLexiconRequest,
                                std::string(CONTROL_MAX_PAYLOAD, 'q'),
                                ControlMessageType::kLexiconResult, &response, &error, 300,
                                dir.sock(), 20000, &options));
    const auto took = std::chrono::steady_clock::now() - begin;
    if (error != ETIMEDOUT || took >= 2500ms) {
        std::printf("  error %lu after %lld ms\n", error,
                    static_cast<long long>(
                        std::chrono::duration_cast<std::chrono::milliseconds>(took).count()));
    }
    CHECK_EQ(error, ETIMEDOUT);
    CHECK(took >= 250ms);
    CHECK(took < 2500ms);
}

void test_client_stop_during_a_half_received_snapshot() {
    // The server sends the header of a snapshot and half of its payload, then nothing. With
    // io_timeout_ms of 60 s the client is inside the read of that frame: stop() must end the
    // read at once, not after the 60 s.
    TestDir dir;
    std::atomic<bool> sent{false};
    FakeServer fake(dir.sock(), [&](int fd, int) {
        ControlMessage subscribe;
        if (!raw_read_frame(fd, &subscribe, 5000)) return;
        const auto bytes =
            frame(ControlMessageType::kConfigSnapshot, std::string(1000, 's'), gen(5, 1));
        raw_send(fd, bytes.data(), sizeof(ControlHeader) + 500);
        sent.store(true);
    });
    REQUIRE(fake.ok());
    ControlSocketOptions options;
    options.io_timeout_ms = 60000;
    Snapshots snapshots;
    ControlClient client;
    CHECK(client.start(snapshots.handler(), dir.sock(), &options));
    CHECK(wait_until(5000, [&] { return sent.load(); }));
    msleep(200);  // the client is waiting for the rest of the frame
    const auto begin = std::chrono::steady_clock::now();
    must_finish("client stop in the middle of a frame", 10000, [&] { client.stop(); });
    CHECK(std::chrono::steady_clock::now() - begin < 2s);
    CHECK_EQ(snapshots.count(), 0);
}

void test_replace_with_nothing_is_refused_locally() {
    // An empty configuration is refused before anything is sent: EILSEQ, the handler is not
    // asked, and no connection is made (with no server there it is EILSEQ at once, not ENOENT
    // after the time limit).
    Fixture f;
    REQUIRE(f.start());
    unsigned long error = 0;
    ConfigGeneration generation = gen(9, 9);
    CHECK(!replace_user_config("", &generation, &error, 3000, f.dir.sock(), 0, &f.options));
    CHECK_EQ(error, EILSEQ);
    CHECK(generation == gen(9, 9));
    CHECK_EQ(f.mutation_calls.load(), 0);
    TestDir nobody;
    const auto begin = std::chrono::steady_clock::now();
    CHECK(!replace_user_config("", nullptr, &error, 3000, nobody.sock(), 0, &f.options));
    CHECK_EQ(error, EILSEQ);
    CHECK(std::chrono::steady_clock::now() - begin < 1s);
    CHECK(f.ping());
}


// ---------------------------------------------------------------------------------------------
// Many clients; limits

void test_many_clients_at_once() {
    Fixture f;
    f.options.io_timeout_ms = 20000;
    // Not a test of the limit (client_limit is): a connection counts until the server's thread has
    // seen it close, so 24 threads that reconnect at once plus 10 subscribers can reach 64 when the
    // machine stalls for a moment, and the server then closes new connections (ECONNRESET).
    f.options.max_clients = 256;
    REQUIRE(f.start());
    constexpr int kSubscribers = 10;
    constexpr int kThreads = 24;
    constexpr int kRounds = 15;

    std::vector<std::unique_ptr<Snapshots>> seen;
    std::vector<std::unique_ptr<ControlClient>> subscribers;
    for (int i = 0; i < kSubscribers; ++i) {
        seen.emplace_back(new Snapshots());
        subscribers.emplace_back(new ControlClient());
        CHECK(subscribers.back()->start(seen.back()->handler(), f.dir.sock(), &f.options));
    }
    CHECK(wait_until(10000, [&] { return f.server.subscriber_count() == kSubscribers; }));

    std::atomic<int> bad{0};
    std::vector<std::thread> threads;
    for (int t = 0; t < kThreads; ++t) {
        threads.emplace_back([&, t]() {
            for (int r = 0; r < kRounds; ++r) {
                unsigned long error = 0;
                std::string reply;
                const std::string tag = std::to_string(t) + "." + std::to_string(r);
                if (r % 3 == 0) {
                    if (!f.ping(&error, 20000)) bad.fetch_add(1);
                } else if (r % 3 == 1) {
                    if (!f.request(tag, &reply, &error, 20000) || reply != "re:" + tag) {
                        bad.fetch_add(1);
                    }
                } else {
                    ConfigGeneration generation;
                    const std::string json = "{\"t\":\"" + tag + "\"}";
                    if (!f.replace(json, &generation, &error, 20000) ||
                        generation.revision < 2) {
                        bad.fetch_add(1);
                    }
                }
            }
        });
    }
    for (auto& thread : threads) thread.join();
    CHECK_EQ(bad.load(), 0);
    CHECK_EQ(f.mutation_calls.load(), kThreads * (kRounds / 3));
    // Every subscriber ends on the last revision the server made.
    const ConfigGeneration last = f.server.generation();
    for (int i = 0; i < kSubscribers; ++i) {
        CHECK(wait_until(10000, [&] { return seen[i]->last_generation() == last; }));
        std::lock_guard<std::mutex> lock(seen[i]->mutex);
        for (size_t k = 1; k < seen[i]->seen.size(); ++k) {
            CHECK(seen[i]->seen[k].first.revision > seen[i]->seen[k - 1].first.revision);
        }
    }
    for (auto& client : subscribers) client->stop();
}

void test_client_limit() {
    Fixture f;
    f.options.max_clients = 4;
    f.options.idle_timeout_ms = 60000;
    f.options.io_timeout_ms = 60000;
    REQUIRE(f.start());
    std::vector<std::unique_ptr<RawFd>> held;
    ControlMessage message;
    for (int i = 0; i < 4; ++i) {
        held.emplace_back(new RawFd(f.connect_raw()));
        REQUIRE(held.back()->fd >= 0);
        CHECK(raw_send(held.back()->fd, frame(ControlMessageType::kPing)));
        CHECK(raw_read_frame(held.back()->fd, &message, 5000));  // it is served: it counts
    }
    // The fifth is closed on the spot.
    {
        RawFd extra(f.connect_raw());
        REQUIRE(extra.fd >= 0);
        const Drained drained = drain_until_eof(extra.fd, 5000);
        CHECK(drained.eof);
        CHECK_EQ(drained.bytes, 0);
    }
    // The others are fine, and when one leaves there is room again.
    CHECK(raw_send(held[0]->fd, frame(ControlMessageType::kPing)));
    CHECK(raw_read_frame(held[0]->fd, &message, 5000));
    held[3]->reset();
    bool served = false;
    for (int attempt = 0; attempt < 100 && !served; ++attempt) {
        RawFd again(f.connect_raw());
        if (again.fd >= 0 && raw_send(again.fd, frame(ControlMessageType::kPing)) &&
            raw_read_frame(again.fd, &message, 500)) {
            served = true;
        } else {
            msleep(20);
        }
    }
    CHECK(served);

    // max_clients 0 counts as 1, not as "nobody". (The one place is free again once the server
    // has seen the first client go, which may take a moment: the second ping may be refused once.)
    Fixture g;
    g.options.max_clients = 0;
    REQUIRE(g.start());
    CHECK(g.ping());
    CHECK(wait_until(5000, [&] { return g.ping(nullptr, 500); }));
}

void test_client_dies() {
    Fixture f;
    f.options.io_timeout_ms = 5000;
    REQUIRE(f.start());
    // In the middle of a header, of a payload, right after a full request, with a reset.
    const auto ping = frame(ControlMessageType::kPing);
    const auto replace = frame(ControlMessageType::kReplaceUserConfig, std::string(500, 'z'));
    for (int round = 0; round < 25; ++round) {
        {
            RawFd fd(f.connect_raw());
            REQUIRE(fd.fd >= 0);
            CHECK(raw_send(fd.fd, ping.data(), 1 + (round % 27)));
        }
        {
            RawFd fd(f.connect_raw());
            REQUIRE(fd.fd >= 0);
            CHECK(raw_send(fd.fd, replace.data(), sizeof(ControlHeader) + (round * 19) % 499));
        }
        {
            RawFd fd(f.connect_raw());
            REQUIRE(fd.fd >= 0);
            CHECK(raw_send(fd.fd, ping));
        }
        {
            RawFd fd(f.connect_raw());
            REQUIRE(fd.fd >= 0);
            linger reset = {1, 0};
            setsockopt(fd.fd, SOL_SOCKET, SO_LINGER, &reset, sizeof(reset));
            CHECK(raw_send(fd.fd, replace.data(), 100));
        }
    }
    // Nothing half-received was acted on.
    CHECK_EQ(f.mutation_calls.load(), 0);
    CHECK(wait_until(5000, [&] { return f.server.subscriber_count() == 0; }));
    unsigned long error = 0;
    const bool pinged = f.ping(&error);
    if (!pinged) std::printf("  ping after the barrage: error %lu\n", error);
    CHECK(pinged);
    CHECK(f.replace(R"({"ok":1})"));

    // A subscriber that vanishes is forgotten.
    {
        RawFd fd(f.connect_raw());
        REQUIRE(fd.fd >= 0);
        CHECK(raw_send(fd.fd, subscribe_frame()));
        CHECK(wait_until(5000, [&] { return f.server.subscriber_count() == 1; }));
    }
    CHECK(wait_until(5000, [&] { return f.server.subscriber_count() == 0; }));
}

// ---------------------------------------------------------------------------------------------
// What the handlers can do

void test_handler_failures() {
    Fixture f;
    f.mutation_hook = [](UserConfigMutationKind, const std::string& payload, std::string* config,
                         unsigned long* error) {
        if (payload == "fail") {
            *error = ENOSPC;
            return false;
        }
        if (payload == "empty") {
            config->clear();
            return true;
        }
        if (payload == "huge") {
            *config = std::string(CONTROL_MAX_PAYLOAD + 1, 'h');
            return true;
        }
        if (payload == "throw") throw 42;
        *config = payload;
        return true;
    };
    f.request_hook = [](ControlMessageType, const std::string& payload, ControlMessageType* type,
                        std::string* reply) {
        if (payload == "no") return false;
        if (payload == "empty") return true;  // an empty reply
        if (payload == "huge") {
            *reply = std::string(CONTROL_MAX_PAYLOAD + 1, 'r');
            return true;
        }
        if (payload == "kind") {
            *type = ControlMessageType::kWordListResult;
            *reply = "x";
            return true;
        }
        if (payload == "throw") throw 42;
        *reply = "ok";
        return true;
    };
    REQUIRE(f.start());
    unsigned long error = 0;
    ConfigGeneration generation;
    CHECK(!f.replace("fail", &generation, &error));
    CHECK_EQ(error, ENOSPC);
    CHECK(!f.replace("empty", &generation, &error));
    CHECK_EQ(error, EILSEQ);
    CHECK(!f.replace("huge", &generation, &error));
    CHECK_EQ(error, EOVERFLOW);
    CHECK(!f.replace("throw", &generation, &error));
    CHECK_EQ(error, EIO);
    CHECK_EQ(f.server.generation().revision, 1);  // none of them changed the configuration
    CHECK(f.replace("fine", &generation, &error));
    CHECK_EQ(generation.revision, 2);

    // A request the handler cannot answer ends the connection (as on Windows).
    for (const char* payload : {"no", "empty", "huge", "kind", "throw"}) {
        std::string reply;
        const bool ok = f.request(payload, &reply, &error);
        if (ok || (error != ECONNRESET && error != EPIPE)) {
            std::printf("  request %s: ok=%d error=%lu\n", payload, ok, error);
        }
        CHECK(!ok);
        CHECK(error == ECONNRESET || error == EPIPE);
    }
    std::string reply;
    CHECK(f.request("good", &reply));

    // No handlers at all: a replacement is refused, a request ends the connection.
    Fixture g;
    ControlServer bare;
    REQUIRE(bare.start("{}", nullptr, nullptr, g.dir.sock(), &g.options));
    CHECK(!replace_user_config("{\"x\":1}", nullptr, &error, 3000, g.dir.sock(), 0, &g.options));
    CHECK_EQ(error, EILSEQ);
    ControlMessage response;
    CHECK(!send_control_request(ControlMessageType::kLexiconRequest, "x",
                                ControlMessageType::kLexiconResult, &response, &error, 3000,
                                g.dir.sock(), 0, &g.options));
    CHECK(error == ECONNRESET || error == EPIPE);
}

void test_reconnect_and_patch_delivery() {
    TestDir dir;
    ControlSocketOptions options;
    options.io_timeout_ms = 2000;
    Snapshots snapshots;
    ControlClient client;
    // The client first, the server later.
    CHECK(client.start(snapshots.handler(), dir.sock(), &options));
    client.patch_user_config(R"({"queued":1})");
    msleep(100);

    std::mutex mutex;
    std::vector<std::string> patches;
    auto mutation = [&](UserConfigMutationKind kind, const std::string& payload,
                        std::string* config, unsigned long*) {
        std::lock_guard<std::mutex> lock(mutex);
        CHECK(kind == UserConfigMutationKind::kMergePatch);
        patches.push_back(payload);
        *config = payload;
        return true;
    };
    std::uint64_t first_epoch = 0;
    {
        ControlServer server;
        REQUIRE(server.start(R"({"s":1})", mutation, nullptr, dir.sock(), &options));
        first_epoch = server.generation().server_epoch;
        CHECK(wait_until(15000, [&] { return snapshots.last_json() == R"({"queued":1})"; }));
        {
            std::lock_guard<std::mutex> lock(mutex);
            CHECK(patches == std::vector<std::string>{R"({"queued":1})"});
        }
        server.stop();
    }
    // The server is gone; a patch made now waits for the next one.
    msleep(100);
    client.patch_user_config(R"({"second":2})");
    {
        ControlServer server;
        REQUIRE(server.start(R"({"s":2})", mutation, nullptr, dir.sock(), &options));
        CHECK(server.generation().server_epoch != first_epoch);
        CHECK(wait_until(15000, [&] { return snapshots.last_json() == R"({"second":2})"; }));
        CHECK(snapshots.last_generation().server_epoch == server.generation().server_epoch);
        std::lock_guard<std::mutex> lock(mutex);
        CHECK(!patches.empty() && patches.back() == R"({"second":2})");
    }
    client.stop();
}

// ---------------------------------------------------------------------------------------------
// Resources

void test_no_descriptors_leak() {
    // One round: a server, subscribers, requests, bad peers, a stop. Before and after, the same
    // descriptors are open.
    auto round = [](int i) {
        Fixture f;
        f.options.io_timeout_ms = 300;
        f.options.idle_timeout_ms = 300;
        if (!f.start()) {
            g_failures.fetch_add(1);
            return;
        }
        Snapshots a;
        ControlClient client;
        client.start(a.handler(), f.dir.sock(), &f.options);
        f.ping();
        f.request("x", nullptr);
        f.replace("{\"i\":" + std::to_string(i) + "}");
        {
            RawFd garbage(f.connect_raw());
            std::vector<std::uint8_t> junk(40, 0xaa);
            raw_send(garbage.fd, junk);
            drain_until_eof(garbage.fd, 2000);
            RawFd half(f.connect_raw());
            raw_send(half.fd, std::vector<std::uint8_t>(5, 1));
            RawFd idle(f.connect_raw());
            drain_until_eof(idle.fd, 2000);
        }
        wait_until(2000, [&] { return a.count() >= 2; });
        client.stop();
        f.server.stop();
    };
    round(0);  // warm up: lazily opened descriptors of the runtime
    const std::vector<int> before = open_fds();
    for (int i = 1; i <= 12; ++i) round(i);
    const std::vector<int> after = open_fds();
    if (before != after) {
        std::printf("  open before:");
        for (int fd : before) std::printf(" %d", fd);
        std::printf("\n  open after:");
        for (int fd : after) std::printf(" %d", fd);
        std::printf("\n");
    }
    CHECK(before == after);
}

void test_descriptors_do_not_cross_exec() {
    Fixture f;
    REQUIRE(f.start());
    const std::vector<int> before = open_fds();
    Snapshots a;
    ControlClient client;
    CHECK(client.start(a.handler(), f.dir.sock(), &f.options));
    CHECK(wait_until(5000, [&] { return a.count() == 1; }));
    CHECK(f.ping());
    // Every descriptor the transport opened (listener, lock, accepted sockets, wake-up pipes,
    // client socket) is close-on-exec: a child process (the translation server, a helper) would
    // otherwise keep them.
    int checked = 0;
    for (int fd : open_fds()) {
        if (std::find(before.begin(), before.end(), fd) != before.end()) continue;
        ++checked;
        CHECK((fcntl(fd, F_GETFD) & FD_CLOEXEC) != 0);
    }
    CHECK(checked >= 3);
    // And the ones of the fixture itself (made before): listener, lock, pipes.
    int cloexec = 0;
    for (int fd : before) {
        if (fd > 2 && (fcntl(fd, F_GETFD) & FD_CLOEXEC) != 0) ++cloexec;
    }
    CHECK(cloexec >= 4);
    for (int fd : before) {
        if (fd > 2) CHECK((fcntl(fd, F_GETFD) & FD_CLOEXEC) != 0);
    }
    client.stop();
}

}  // namespace

int main(int argc, char** argv) {
    g_self = argv[0];
    if (argc == 3 && std::strcmp(argv[1], "--serve") == 0) {
        return serve_forever(argv[2]);
    }
    signal(SIGPIPE, SIG_DFL);

    struct Entry {
        const char* name;
        void (*run)();
    };
    const Entry tests[] = {
        {"paths", test_paths},
        {"basic_requests", test_basic_requests},
        {"wire_rules", test_wire_rules},
        {"subscribers", test_subscribers},
        {"snapshot_burst_keeps_the_latest", test_snapshot_burst_keeps_the_latest},
        {"split_frames", test_split_frames},
        {"one_byte_at_a_time", test_one_byte_at_a_time},
        {"payload_limit_boundary", test_payload_limit_boundary},
        {"server_rejects_bad_headers", test_server_rejects_bad_headers},
        {"server_random_garbage", test_server_random_garbage},
        {"client_rejects_bad_replies", test_client_rejects_bad_replies},
        {"client_subscriber_ignores_bad_snapshots", test_client_subscriber_ignores_bad_snapshots},
        {"client_waits_for_a_server_that_is_not_there_yet",
         test_client_waits_for_a_server_that_is_not_there_yet},
        {"stale_socket_of_a_dead_server", test_stale_socket_of_a_dead_server},
        {"stale_socket_variants", test_stale_socket_variants},
        {"second_server_is_refused", test_second_server_is_refused},
        {"live_socket_without_the_lock_is_refused", test_live_socket_without_the_lock_is_refused},
        {"the_lock_is_honoured", test_the_lock_is_honoured},
        {"stop_removes_only_its_own_socket", test_stop_removes_only_its_own_socket},
        {"lock_file_checks", test_lock_file_checks},
        {"socket_file_checks", test_socket_file_checks},
        {"a_second_subscribe_sends_no_duplicate", test_a_second_subscribe_sends_no_duplicate},
        {"directory_checks", test_directory_checks},
        {"client_checks_the_directory", test_client_checks_the_directory},
        {"peer_checks", test_peer_checks},
        {"slow_handler_against_the_timeout", test_slow_handler_against_the_timeout},
        {"no_sigpipe_when_the_client_is_gone", test_no_sigpipe_when_the_client_is_gone},
        {"server_time_limits", test_server_time_limits},
        {"a_subscriber_that_does_not_read_is_dropped", test_a_subscriber_that_does_not_read_is_dropped},
        {"stop_with_nothing_connected", test_stop_with_nothing_connected},
        {"stop_with_clients_blocked", test_stop_with_clients_blocked},
        {"stop_with_a_write_blocked", test_stop_with_a_write_blocked},
        {"stop_waits_for_a_handler_and_then_finishes", test_stop_waits_for_a_handler_and_then_finishes},
        {"client_stop_while_waiting", test_client_stop_while_waiting},
        {"client_stop_during_the_reconnect_pause", test_client_stop_during_the_reconnect_pause},
        {"client_writes_to_a_server_that_has_gone", test_client_writes_to_a_server_that_has_gone},
        {"client_backs_off_from_a_server_that_hangs_up",
         test_client_backs_off_from_a_server_that_hangs_up},
        {"client_backs_off_from_a_full_server", test_client_backs_off_from_a_full_server},
        {"client_pause_is_capped_and_reset", test_client_pause_is_capped_and_reset},
        {"client_drops_patches_it_cannot_send", test_client_drops_patches_it_cannot_send},
        {"a_patch_is_sent_again_after_a_lost_connection",
         test_a_patch_is_sent_again_after_a_lost_connection},
        {"a_stray_mutation_result_is_refused", test_a_stray_mutation_result_is_refused},
        {"a_request_write_has_a_deadline", test_a_request_write_has_a_deadline},
        {"client_stop_during_a_half_received_snapshot",
         test_client_stop_during_a_half_received_snapshot},
        {"replace_with_nothing_is_refused_locally", test_replace_with_nothing_is_refused_locally},
        {"many_clients_at_once", test_many_clients_at_once},
        {"client_limit", test_client_limit},
        {"client_dies", test_client_dies},
        {"handler_failures", test_handler_failures},
        {"reconnect_and_patch_delivery", test_reconnect_and_patch_delivery},
        {"no_descriptors_leak", test_no_descriptors_leak},
        {"descriptors_do_not_cross_exec", test_descriptors_do_not_cross_exec},
    };
    if (argc == 2 && std::strcmp(argv[1], "--list") == 0) {
        for (const Entry& t : tests) std::printf("%s\n", t.name);
        return 0;
    }
    // No single test takes anywhere near this long: one that does is stuck (a stop() that does
    // not return outside must_finish, a handler that never ends): say so and end the process.
    std::thread([]() {
        for (;;) {
            std::this_thread::sleep_for(250ms);
            const long long since = g_test_started_ms.load();
            if (since != 0 && now_ms() - since > 120000) {
                std::printf("HANG [%s]: the test ran for more than 120 s\n", g_current);
                std::fflush(stdout);
                _exit(3);
            }
        }
    }).detach();
    int ran = 0;
    for (const Entry& t : tests) {
        if (argc > 1) {
            bool wanted = false;
            for (int i = 1; i < argc; ++i) wanted = wanted || std::strcmp(argv[i], t.name) == 0;
            if (!wanted) continue;
        }
        g_current = t.name;
        g_test_started_ms.store(now_ms());
        const int before = g_failures.load();
        const auto begin = std::chrono::steady_clock::now();
        t.run();
        g_test_started_ms.store(0);
        const auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(
                            std::chrono::steady_clock::now() - begin)
                            .count();
        std::printf("%-52s %s (%lld ms)\n", t.name, g_failures.load() == before ? "ok" : "FAILED",
                    static_cast<long long>(ms));
        std::fflush(stdout);
        ++ran;
    }
    if (ran == 0) {
        std::printf("no test ran\n");
        return 1;
    }
    std::printf("%d tests, %d failed checks\n", ran, g_failures.load());
    return g_failures.load() == 0 ? 0 : 1;
}
