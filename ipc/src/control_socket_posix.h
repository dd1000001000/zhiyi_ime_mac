// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The macOS transport of the control channel: an AF_UNIX stream socket
// in the user's temporary folder. macOS has no SOCK_SEQPACKET, so a frame is the ControlHeader
// of control_protocol.h (28 bytes, with the payload size in it) followed by the payload, written
// one after the other; the reader takes the header first, checks it, and only then reads the
// payload. The codecs (build_control_packet, parse_control_packet) are those of the Windows pipe.
//
// This header is shared by control_server_posix.cc and control_client_posix.cc and is also what
// the tests include. It is not an installed header. Everything returns errno values (0 is
// success); the values the callers see are listed in control_error_codes.h.
//
//   ENOENT / ECONNREFUSED  nobody is listening (the client retries these until its deadline)
//   EACCES                 the folder, the socket or the peer is not the user's
//   EADDRINUSE             another server owns the socket (live, or holds its lock)
//   ETIMEDOUT              a deadline passed
//   ECANCELED              the stop signal was raised
//   ECONNRESET             the peer closed the connection (also in the middle of a frame)
//   EILSEQ                 not a control frame (bad magic, version, or a reply of the wrong kind)
//   EOVERFLOW              the header announces more than CONTROL_MAX_PAYLOAD
#ifndef CXXIME_CONTROL_SOCKET_POSIX_H_
#define CXXIME_CONTROL_SOCKET_POSIX_H_

#ifdef _WIN32
#error "control_socket_posix.h is the POSIX transport; Windows uses the named pipe"
#endif

#include <sys/types.h>

#include <chrono>
#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

#include <cxxime/control_protocol.h>

namespace cxxime {

// What a test, or a caller with a reason, may change. The defaults are the product's.
struct ControlSocketOptions {
    // Who must own the folder of the socket (-1: the effective user). A test sets another one to
    // see the check refuse.
    std::int64_t directory_uid = -1;
    // Who must be on the other end (getpeereid; -1: the effective user).
    std::int64_t peer_uid = -1;
    // A frame (and a write of one) has to be complete this long after its first byte.
    int io_timeout_ms = 2000;
    // Server: a client that has not subscribed is dropped after this long without a frame.
    int idle_timeout_ms = 30000;
    // Server: connections beyond this are closed at once (each one is a thread). 0 counts as 1.
    std::size_t max_clients = 64;
    // ControlClient: the pause before the next connection attempt. There is one after every
    // attempt, whether it failed or a connection ended: it starts at reconnect_min_ms, doubles
    // after each attempt that brought no snapshot (refused, or accepted and closed again, as a
    // full server does) up to reconnect_max_ms, and is back at reconnect_min_ms only after a
    // connection that delivered a snapshot. Below 1: 100; a maximum below the minimum: the minimum.
    int reconnect_min_ms = 100;
    int reconnect_max_ms = 2000;
    // Server: a connection from a process this says yes to is closed at once (nullptr: none).
    // `pid` is the one that connected (LOCAL_PEERPID).
    bool (*refuse_peer)(int pid) = nullptr;
};

// The default socket: <temporary folder of the user>/zhiyi-<channel>.sock, the folder being
// confstr(_CS_DARWIN_USER_TEMP_DIR) (per user, mode 0700). `channel` is "dev" or "release" (the
// CHANNEL of mac/package/product.env): lowercase letters, digits and '-' only, 1..32. Returns ""
// when the channel is not valid or the path would not fit sockaddr_un (104 bytes with the NUL).
std::string control_socket_path(const std::string& channel);
// The same under a given folder (tests).
std::string control_socket_path(const std::string& channel, const std::string& temp_dir);
// The channel as the std::wstring parameter of the Windows signatures gives it. Only ASCII is
// taken: any other character gives "" (a cast to char keeps the low byte: U+0164 would be 'd').
std::string control_socket_path(const std::wstring& channel);
std::string control_socket_path(const std::wstring& channel, const std::string& temp_dir);

namespace control_socket {

using Clock = std::chrono::steady_clock;

// Moment after which a wait gives up. Negative milliseconds: never.
struct Deadline {
    bool infinite = true;
    Clock::time_point at;

    static Deadline after_ms(long long milliseconds) {
        Deadline deadline;
        if (milliseconds >= 0) {
            deadline.infinite = false;
            deadline.at = Clock::now() + std::chrono::milliseconds(milliseconds);
        }
        return deadline;
    }
    bool expired() const { return !infinite && Clock::now() >= at; }
    // For poll(): -1 for never, else the milliseconds left rounded up (0 when expired).
    int poll_timeout_ms() const;
};

// A descriptor that is closed by its owner.
class Fd {
public:
    Fd() = default;
    explicit Fd(int fd) : fd_(fd) {}
    ~Fd() { reset(); }
    Fd(const Fd&) = delete;
    Fd& operator=(const Fd&) = delete;
    Fd(Fd&& other) noexcept : fd_(other.release()) {}
    Fd& operator=(Fd&& other) noexcept {
        if (this != &other) reset(other.release());
        return *this;
    }
    int get() const { return fd_; }
    bool valid() const { return fd_ >= 0; }
    int release() {
        int fd = fd_;
        fd_ = -1;
        return fd;
    }
    void reset(int fd = -1);

private:
    int fd_ = -1;
};

// A pipe whose read end becomes readable when signal() is called and stays so until drain():
// what wakes a poll() that waits on a socket. Both ends are non-blocking and close-on-exec.
class Wakeup {
public:
    Wakeup();
    bool ok() const { return read_.valid() && write_.valid(); }
    int read_fd() const { return read_.get(); }
    void signal();
    void drain();

private:
    Fd read_;
    Fd write_;
};

// Marks a socket close-on-exec, non-blocking, and (for a stream) free of SIGPIPE: a write to a
// peer that has gone fails with EPIPE instead of killing the process.
bool prepare_socket(int fd);

// The folder of a socket: a real directory (not a link), owned by `uid`, without any access for
// group and others (mode & 077 == 0). 0 or an errno (ENOENT, ELOOP, ENOTDIR, EACCES).
int check_directory(const std::string& directory, uid_t uid);

// Splits an absolute socket path into folder and name, and checks that it fits sockaddr_un.
// 0, EINVAL (not absolute, no name, a control character 0x00..0x1f or 0x7f in the name) or
// ENAMETOOLONG.
int split_socket_path(const std::string& path, std::string* directory, std::string* name);

// The user on the other end of a connected local socket must be `uid`: 0 or EACCES (or the errno
// of getpeereid).
int check_peer(int fd, uid_t uid);

// Waits until `fd` is ready for `events` (POLLIN, POLLOUT). 0 when it is (hang-up and errors count:
// the next call on the socket reports them), ETIMEDOUT at the deadline, ECANCELED when `stop_fd`
// (-1: none) is readable.
int wait_fd(int fd, short events, int stop_fd, const Deadline& deadline);

// The frame: reads one whole control packet (header, then payload) into `packet` (header + payload
// bytes, ready for parse_control_packet) with the checks of the header done before the payload is
// read. `deadline` covers the whole frame.
int read_frame(int fd, int stop_fd, const Deadline& deadline, std::vector<std::uint8_t>* packet);
// Writes all of `packet`, waiting while the peer's buffer is full.
int write_frame(int fd, int stop_fd, const Deadline& deadline,
                const std::vector<std::uint8_t>& packet);

// Connects to a server socket and checks the folder and the peer. Retries ENOENT, ECONNREFUSED and
// EAGAIN (the server is not up yet, or is full) until `deadline`, then returns the last of them;
// any other failure (EACCES above all) is returned at once. At least one attempt is made.
// `stop_fd` (-1: none) ends the wait with ECANCELED.
int connect_socket(const std::string& path, const ControlSocketOptions& options,
                   const Deadline& deadline, int stop_fd, Fd* connected);

// The listening side: the socket plus the lock that says its owner is alive.
struct Listener {
    Fd socket;
    Fd lock;
    std::string path;
    dev_t device = 0;
    ino_t inode = 0;
    bool bound = false;
};

// Makes the socket at `path`: checks the folder, takes the exclusive lock of "<path>.lock" (the
// kernel drops it when the process dies, so a socket whose lock can be taken has no owner), then
// deals with what is at `path`: nothing, or a socket that nobody listens on (removed), or else the
// start is refused (EADDRINUSE for a live one, EEXIST for a file or a link, EACCES for another
// owner). Binds with mode 0600 and listens. 0 or an errno.
int open_listener(const std::string& path, const ControlSocketOptions& options,
                  Listener* listener);
// Removes the socket file if it is still the one this listener made, closes the socket and
// releases the lock (in that order). The lock file stays.
void close_listener(Listener* listener);

// The steps of open_listener, each with its own test (another owner is simulated by passing
// another `uid`):
// The lock file: opened read-write (created 0600 if missing) without following a link (ELOOP),
// and kept only if it is a regular file owned by `uid` (else EACCES). Not locked yet.
int open_lock_file(const std::string& lock_path, uid_t uid, Fd* lock);
// What is at the socket path before bind: 0 when nothing is there, or when it was a socket file
// of `uid` that nobody listens on (then it is removed). EEXIST for anything that is not a socket
// (a file, a link, a folder: never removed), EACCES for a socket of another owner, EADDRINUSE for
// one that answers (or does not say "refused").
int clear_stale_socket(const std::string& path, uid_t uid);
// The file bind() made: it must be a socket owned by `uid` (EACCES). `device` and `inode` are set
// whenever the file could be looked at, so that close_listener can remove it after a refusal.
int check_bound_socket(const std::string& path, uid_t uid, dev_t* device, ino_t* inode);

// A client for the server: an accepted connection with the options' peer check applied.
// Returns the descriptor or -1 (errno set); a refused peer is closed.
int accept_client(int listen_fd, const ControlSocketOptions& options);

} // namespace control_socket
} // namespace cxxime

#endif // CXXIME_CONTROL_SOCKET_POSIX_H_
