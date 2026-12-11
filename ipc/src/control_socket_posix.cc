// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

#include "control_socket_posix.h"

#include <fcntl.h>
#include <poll.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

#include <algorithm>
#include <cerrno>
#include <climits>
#include <cstring>

namespace cxxime {

namespace {

bool valid_channel(const std::string& channel) {
    if (channel.empty() || channel.size() > 32) {
        return false;
    }
    for (char c : channel) {
        const bool ok = (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-';
        if (!ok) {
            return false;
        }
    }
    return true;
}

} // namespace

std::string control_socket_path(const std::string& channel, const std::string& temp_dir) {
    if (!valid_channel(channel) || temp_dir.empty() || temp_dir[0] != '/') {
        return {};
    }
    std::string path = temp_dir;
    if (path.back() != '/') {
        path.push_back('/');
    }
    path += "zhiyi-" + channel + ".sock";
    if (control_socket::split_socket_path(path, nullptr, nullptr) != 0) {
        return {};
    }
    return path;
}

std::string control_socket_path(const std::string& channel) {
    char buffer[PATH_MAX];
    const size_t needed = confstr(_CS_DARWIN_USER_TEMP_DIR, buffer, sizeof(buffer));
    if (needed == 0 || needed > sizeof(buffer)) {
        return {};
    }
    return control_socket_path(channel, std::string(buffer));
}

namespace {

// ASCII only: a cast of a wider character to char would keep its low byte and could name
// another, valid channel. NUL and negative values (wchar_t is signed) are refused too.
bool narrow_channel(const std::wstring& channel, std::string* narrow) {
    narrow->clear();
    for (wchar_t c : channel) {
        if (c <= 0 || c > 0x7f) {
            return false;
        }
        narrow->push_back(static_cast<char>(c));
    }
    return true;
}

} // namespace

std::string control_socket_path(const std::wstring& channel) {
    std::string narrow;
    return narrow_channel(channel, &narrow) ? control_socket_path(narrow) : std::string();
}

std::string control_socket_path(const std::wstring& channel, const std::string& temp_dir) {
    std::string narrow;
    return narrow_channel(channel, &narrow) ? control_socket_path(narrow, temp_dir)
                                            : std::string();
}

namespace control_socket {

namespace {

uid_t pick_uid(std::int64_t configured) {
    return configured >= 0 ? static_cast<uid_t>(configured) : geteuid();
}

// The sockaddr of `path` (already checked to fit).
sockaddr_un make_address(const std::string& path) {
    sockaddr_un address;
    std::memset(&address, 0, sizeof(address));
    address.sun_family = AF_UNIX;
    address.sun_len = static_cast<std::uint8_t>(sizeof(address));
    std::memcpy(address.sun_path, path.data(), path.size());
    return address;
}

// Makes one pass over a poll that may be interrupted.
int poll_retry(pollfd* fds, nfds_t count, int timeout_ms) {
    for (;;) {
        const int n = poll(fds, count, timeout_ms);
        if (n >= 0 || errno != EINTR) {
            return n;
        }
        // EINTR: the timeout would start over; the callers' loops recompute it from the deadline.
        return 0;
    }
}

// recv() that goes on after a signal. Returns bytes, 0 at the end of the stream, or -1.
ssize_t recv_some(int fd, void* buffer, size_t size) {
    for (;;) {
        const ssize_t n = recv(fd, buffer, size, 0);
        if (n < 0 && errno == EINTR) {
            continue;
        }
        return n;
    }
}

ssize_t send_some(int fd, const void* buffer, size_t size) {
    for (;;) {
        const ssize_t n = send(fd, buffer, size, 0);
        if (n < 0 && errno == EINTR) {
            continue;
        }
        return n;
    }
}

int read_exact(int fd, int stop_fd, const Deadline& deadline, std::uint8_t* out, size_t size) {
    size_t got = 0;
    while (got < size) {
        if (deadline.expired()) {
            return ETIMEDOUT;
        }
        const ssize_t n = recv_some(fd, out + got, size - got);
        if (n > 0) {
            got += static_cast<size_t>(n);
            continue;
        }
        if (n == 0) {
            return ECONNRESET;
        }
        if (errno == ENOTCONN) {
            // What a stream socket whose peer has closed reports, when the close wins the race
            // with the call: the same as the end of the stream.
            return ECONNRESET;
        }
        if (errno != EAGAIN && errno != EWOULDBLOCK) {
            return errno;
        }
        const int waited = wait_fd(fd, POLLIN, stop_fd, deadline);
        if (waited != 0) {
            return waited;
        }
    }
    return 0;
}

} // namespace

int Deadline::poll_timeout_ms() const {
    if (infinite) {
        return -1;
    }
    const auto left = at - Clock::now();
    if (left <= Clock::duration::zero()) {
        return 0;
    }
    const auto milliseconds =
        std::chrono::duration_cast<std::chrono::milliseconds>(left + std::chrono::microseconds(999));
    return static_cast<int>(std::min<long long>(milliseconds.count(), INT_MAX / 2));
}

void Fd::reset(int fd) {
    if (fd_ >= 0) {
        close(fd_);
    }
    fd_ = fd;
}

Wakeup::Wakeup() {
    int fds[2];
    if (pipe(fds) != 0) {
        return;
    }
    read_.reset(fds[0]);
    write_.reset(fds[1]);
    for (int fd : fds) {
        const int flags = fcntl(fd, F_GETFL);
        if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) != 0 ||
            fcntl(fd, F_SETFD, FD_CLOEXEC) != 0) {
            read_.reset();
            write_.reset();
            return;
        }
    }
}

void Wakeup::signal() {
    const char byte = 1;
    // A full pipe is already readable: nothing to add.
    ssize_t n;
    do {
        n = write(write_.get(), &byte, 1);
    } while (n < 0 && errno == EINTR);
    (void)n;
}

void Wakeup::drain() {
    char buffer[64];
    while (read(read_.get(), buffer, sizeof(buffer)) > 0) {
    }
}

bool prepare_socket(int fd) {
    const int flags = fcntl(fd, F_GETFL);
    if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) != 0 ||
        fcntl(fd, F_SETFD, FD_CLOEXEC) != 0) {
        return false;
    }
    const int on = 1;
    return setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on)) == 0;
}

int check_directory(const std::string& directory, uid_t uid) {
    struct stat info;
    if (lstat(directory.c_str(), &info) != 0) {
        return errno;
    }
    if (S_ISLNK(info.st_mode)) {
        return ELOOP;
    }
    if (!S_ISDIR(info.st_mode)) {
        return ENOTDIR;
    }
    if (info.st_uid != uid || (info.st_mode & (S_IRWXG | S_IRWXO)) != 0) {
        return EACCES;
    }
    return 0;
}

int split_socket_path(const std::string& path, std::string* directory, std::string* name) {
    if (path.empty() || path[0] != '/' || path.find('\0') != std::string::npos) {
        return EINVAL;
    }
    // One byte of sun_path is the terminating NUL.
    if (path.size() >= sizeof(sockaddr_un::sun_path)) {
        return ENAMETOOLONG;
    }
    const size_t slash = path.rfind('/');
    std::string file = path.substr(slash + 1);
    if (file.empty() || file == "." || file == "..") {
        return EINVAL;
    }
    for (char c : file) {
        if (static_cast<unsigned char>(c) < 0x20 || c == 0x7f) {
            return EINVAL;
        }
    }
    if (directory) {
        *directory = slash == 0 ? std::string("/") : path.substr(0, slash);
    }
    if (name) {
        *name = std::move(file);
    }
    return 0;
}

int check_peer(int fd, uid_t uid) {
    uid_t peer_uid = 0;
    gid_t peer_gid = 0;
    if (getpeereid(fd, &peer_uid, &peer_gid) != 0) {
        return errno;
    }
    return peer_uid == uid ? 0 : EACCES;
}

int wait_fd(int fd, short events, int stop_fd, const Deadline& deadline) {
    for (;;) {
        pollfd fds[2];
        fds[0] = {fd, events, 0};
        nfds_t count = 1;
        if (stop_fd >= 0) {
            fds[1] = {stop_fd, POLLIN, 0};
            count = 2;
        }
        const int n = poll_retry(fds, count, deadline.poll_timeout_ms());
        if (n < 0) {
            return errno;
        }
        if (n == 0) {
            if (deadline.expired()) {
                return ETIMEDOUT;
            }
            continue;  // interrupted
        }
        if (stop_fd >= 0 && fds[1].revents != 0) {
            return ECANCELED;
        }
        if ((fds[0].revents & POLLNVAL) != 0) {
            return EBADF;
        }
        if (fds[0].revents != 0) {
            return 0;
        }
    }
}

int read_frame(int fd, int stop_fd, const Deadline& deadline, std::vector<std::uint8_t>* packet) {
    if (!packet) {
        return EINVAL;
    }
    packet->assign(sizeof(ControlHeader), 0);
    int rc = read_exact(fd, stop_fd, deadline, packet->data(), sizeof(ControlHeader));
    if (rc != 0) {
        packet->clear();
        return rc;
    }

    // The header says what to expect; nothing is believed, and no payload is awaited or
    // allocated, before it has been checked.
    ControlHeader header;
    std::memcpy(&header, packet->data(), sizeof(header));
    if (header.magic != CONTROL_MAGIC ||
        header.protocol_version < CONTROL_PROTOCOL_MIN_COMPATIBLE_VERSION) {
        packet->clear();
        return EILSEQ;
    }
    if (header.payload_size > CONTROL_MAX_PAYLOAD) {
        packet->clear();
        return EOVERFLOW;
    }

    packet->resize(sizeof(ControlHeader) + header.payload_size);
    if (header.payload_size != 0) {
        rc = read_exact(fd, stop_fd, deadline, packet->data() + sizeof(ControlHeader),
                        header.payload_size);
        if (rc != 0) {
            packet->clear();
            return rc;
        }
    }
    return 0;
}

int write_frame(int fd, int stop_fd, const Deadline& deadline,
                const std::vector<std::uint8_t>& packet) {
    size_t sent = 0;
    while (sent < packet.size()) {
        if (deadline.expired()) {
            return ETIMEDOUT;
        }
        const ssize_t n = send_some(fd, packet.data() + sent, packet.size() - sent);
        if (n > 0) {
            sent += static_cast<size_t>(n);
            continue;
        }
        if (n < 0 && errno == ENOTCONN) {
            return EPIPE;  // the peer has gone (see read_exact)
        }
        if (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != ENOBUFS) {
            return errno;
        }
        if (n < 0 && errno == ENOBUFS) {
            // The kernel is short of memory, not the peer's buffer full: POLLOUT would say
            // "ready" at once. Give it a moment (the stop signal ends the wait).
            if (stop_fd >= 0) {
                pollfd stop = {stop_fd, POLLIN, 0};
                if (poll_retry(&stop, 1, 1) > 0) {
                    return ECANCELED;
                }
            } else {
                usleep(1000);
            }
            continue;
        }
        const int waited = wait_fd(fd, POLLOUT, stop_fd, deadline);
        if (waited != 0) {
            return waited;
        }
    }
    return 0;
}

int connect_socket(const std::string& path, const ControlSocketOptions& options,
                   const Deadline& deadline, int stop_fd, Fd* connected) {
    if (!connected) {
        return EINVAL;
    }
    std::string directory;
    int rc = split_socket_path(path, &directory, nullptr);
    if (rc != 0) {
        return rc;
    }
    const uid_t directory_uid = pick_uid(options.directory_uid);
    const uid_t peer_uid = pick_uid(options.peer_uid);
    const sockaddr_un address = make_address(path);

    int last_error = ETIMEDOUT;
    for (;;) {
        rc = check_directory(directory, directory_uid);
        if (rc == 0) {
            Fd fd(socket(AF_UNIX, SOCK_STREAM, 0));
            if (!fd.valid()) {
                return errno;
            }
            if (!prepare_socket(fd.get())) {
                return errno;
            }
            int result = connect(fd.get(), reinterpret_cast<const sockaddr*>(&address),
                                 sizeof(address));
            int error = result == 0 ? 0 : errno;
            if (error == EINTR || error == EINPROGRESS) {
                error = wait_fd(fd.get(), POLLOUT, stop_fd, deadline);
                if (error == 0) {
                    int socket_error = 0;
                    socklen_t length = sizeof(socket_error);
                    if (getsockopt(fd.get(), SOL_SOCKET, SO_ERROR, &socket_error, &length) != 0) {
                        error = errno;
                    } else {
                        error = socket_error;
                    }
                }
            }
            if (error == 0) {
                // The server must be this user's, whatever the file system says.
                rc = check_peer(fd.get(), peer_uid);
                if (rc != 0) {
                    return rc;
                }
                *connected = std::move(fd);
                return 0;
            }
            if (error == ECANCELED) {
                return error;
            }
            if (error != ENOENT && error != ECONNREFUSED && error != EAGAIN) {
                return error;
            }
            last_error = error;
        } else if (rc == ENOENT) {
            last_error = rc;  // no folder, no server (yet)
        } else {
            return rc;  // not the user's folder: never retried
        }

        if (deadline.expired()) {
            return last_error;
        }
        // Not up yet: look again in a few milliseconds.
        Deadline pause = Deadline::after_ms(10);
        if (!deadline.infinite && deadline.at < pause.at) {
            pause = deadline;
        }
        if (stop_fd >= 0) {
            pollfd stop = {stop_fd, POLLIN, 0};
            if (poll_retry(&stop, 1, pause.poll_timeout_ms()) > 0) {
                return ECANCELED;
            }
        } else {
            usleep(static_cast<useconds_t>(std::max(1, pause.poll_timeout_ms())) * 1000);
        }
    }
}

int open_lock_file(const std::string& lock_path, uid_t uid, Fd* lock) {
    // O_NOFOLLOW: a link put there (even one that points to a file of the user, or to nothing,
    // which O_CREAT would create) is refused with ELOOP.
    Fd fd(open(lock_path.c_str(), O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0600));
    if (!fd.valid()) {
        return errno;
    }
    struct stat info;
    if (fstat(fd.get(), &info) != 0) {
        return errno;
    }
    if (!S_ISREG(info.st_mode) || info.st_uid != uid) {
        return EACCES;
    }
    *lock = std::move(fd);
    return 0;
}

int clear_stale_socket(const std::string& path, uid_t uid) {
    struct stat existing;
    if (lstat(path.c_str(), &existing) != 0) {
        return errno == ENOENT ? 0 : errno;
    }
    if (!S_ISSOCK(existing.st_mode)) {
        return EEXIST;  // a file or a link: never removed
    }
    if (existing.st_uid != uid) {
        return EACCES;
    }
    // The caller holds the lock, so the server that made it is dead, unless something else
    // listens there (an old build without the lock): ask.
    Fd probe(socket(AF_UNIX, SOCK_STREAM, 0));
    if (!probe.valid()) {
        return errno;
    }
    if (!prepare_socket(probe.get())) {
        return errno;
    }
    const sockaddr_un address = make_address(path);
    const int result =
        connect(probe.get(), reinterpret_cast<const sockaddr*>(&address), sizeof(address));
    const int error = result == 0 ? 0 : errno;
    if (error != ECONNREFUSED && error != ENOENT) {
        return EADDRINUSE;  // answered, or busy, or unknown: not ours to take
    }
    probe.reset();
    if (unlink(path.c_str()) != 0 && errno != ENOENT) {
        return errno;
    }
    return 0;
}

int check_bound_socket(const std::string& path, uid_t uid, dev_t* device, ino_t* inode) {
    struct stat made;
    if (lstat(path.c_str(), &made) != 0) {
        return errno;
    }
    *device = made.st_dev;
    *inode = made.st_ino;
    if (!S_ISSOCK(made.st_mode) || made.st_uid != uid) {
        return EACCES;
    }
    return 0;
}

int open_listener(const std::string& path, const ControlSocketOptions& options,
                  Listener* listener) {
    if (!listener) {
        return EINVAL;
    }
    *listener = Listener();
    std::string directory;
    int rc = split_socket_path(path, &directory, nullptr);
    if (rc != 0) {
        return rc;
    }
    const uid_t uid = pick_uid(options.directory_uid);
    rc = check_directory(directory, uid);
    if (rc != 0) {
        return rc;
    }

    // The lock: while a server lives it holds this, so the file system's "is the socket there"
    // (which a crash leaves true) is not asked to tell live from dead.
    Fd lock;
    rc = open_lock_file(path + ".lock", uid, &lock);
    if (rc != 0) {
        return rc;
    }
    if (flock(lock.get(), LOCK_EX | LOCK_NB) != 0) {
        return errno == EWOULDBLOCK ? EADDRINUSE : errno;
    }

    // What is at the path now?
    rc = clear_stale_socket(path, uid);
    if (rc != 0) {
        return rc;
    }

    Fd server(socket(AF_UNIX, SOCK_STREAM, 0));
    if (!server.valid()) {
        return errno;
    }
    if (!prepare_socket(server.get())) {
        return errno;
    }
    const sockaddr_un address = make_address(path);
    if (bind(server.get(), reinterpret_cast<const sockaddr*>(&address), sizeof(address)) != 0) {
        return errno;
    }
    // From here on the file at the path is ours to remove if anything fails.
    listener->socket = std::move(server);
    listener->lock = std::move(lock);
    listener->path = path;
    listener->bound = true;
    rc = check_bound_socket(path, uid, &listener->device, &listener->inode);
    if (rc != 0) {
        close_listener(listener);
        return rc;
    }
    // bind() gives the socket the mode of the umask: only the owner may connect.
    if (chmod(path.c_str(), 0600) != 0) {
        rc = errno;
        close_listener(listener);
        return rc;
    }
    if (listen(listener->socket.get(), 128) != 0) {
        rc = errno;
        close_listener(listener);
        return rc;
    }
    return 0;
}

void close_listener(Listener* listener) {
    if (!listener) {
        return;
    }
    if (listener->bound) {
        // Only the file this listener made: after a crash and a restart the path may be another
        // server's.
        struct stat now;
        if (lstat(listener->path.c_str(), &now) == 0 && S_ISSOCK(now.st_mode) &&
            now.st_dev == listener->device && now.st_ino == listener->inode) {
            unlink(listener->path.c_str());
        }
        listener->bound = false;
    }
    listener->socket.reset();
    listener->lock.reset();
}

int accept_client(int listen_fd, const ControlSocketOptions& options) {
    int fd;
    do {
        fd = accept(listen_fd, nullptr, nullptr);
    } while (fd < 0 && errno == EINTR);
    if (fd < 0) {
        return -1;
    }
    // A client that has already gone away again (it connected, wrote and closed before this
    // call) is no longer a socket that can be set up or asked who it is: macOS answers EINVAL
    // or ENOTCONN. That is not an error of the listener: say "gone" and let the caller go on.
    if (!prepare_socket(fd)) {
        close(fd);
        errno = ECONNABORTED;
        return -1;
    }
    const int rc = check_peer(fd, pick_uid(options.peer_uid));
    if (rc != 0) {
        close(fd);
        errno = rc == EACCES ? EACCES : ECONNABORTED;
        return -1;
    }
    if (options.refuse_peer) {
        pid_t peer = 0;
        socklen_t size = sizeof(peer);
        // Gone already: nobody to ask about, and nobody to serve.
        const bool known = getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &peer, &size) == 0;
        if (!known || options.refuse_peer(peer)) {
            close(fd);
            errno = known ? EACCES : ECONNABORTED;
            return -1;
        }
    }
    return fd;
}

} // namespace control_socket
} // namespace cxxime
