// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The transport of the control channel on the settings program's side: the rules of
// ipc/src/control_socket_posix.cc (the input method's side), written again in Swift.
//
//  * The socket is <confstr(_CS_DARWIN_USER_TEMP_DIR)>/zhiyi-<channel>.sock; the channel is
//    lower-case letters, digits and '-', 1...32 of them; the path must fit sun_path (104 bytes with
//    the NUL).
//  * Before connecting, the folder must be a real directory (not a link) of the user with no access
//    for group and others; after connecting, the peer (getpeereid) must be the user. Neither is
//    retried: EACCES (ELOOP, ENOTDIR) at once.
//  * A frame is read header first: magic, version and size are checked before the payload is
//    waited for or allocated. A frame must be complete before its deadline; a write waits while the
//    peer's buffer is full, until its deadline. Sockets are non-blocking, close-on-exec and have
//    SO_NOSIGPIPE (a write to a peer that has gone is EPIPE, never a signal).
//
// Everything here blocks the calling thread (poll): it is called from the backend's own thread or
// from a request thread, never from the main thread. Results are errno values (0 is success), the
// same values as the C++ side: ENOENT / ECONNREFUSED nobody listens, EACCES not the user's,
// ETIMEDOUT, ECANCELED (the stop signal), ECONNRESET (the peer closed, also in the middle of a
// frame), EILSEQ (not a control frame), EOVERFLOW (more than 64 KiB announced).

import Darwin
import Foundation

enum ControlSocketPath {
    /// sizeof(sockaddr_un.sun_path).
    static let sunPathSize = MemoryLayout.size(ofValue: sockaddr_un().sun_path)

    static func isValidChannel(_ channel: String) -> Bool {
        guard (1...32).contains(channel.utf8.count) else { return false }
        return channel.utf8.allSatisfy { ($0 >= 0x61 && $0 <= 0x7a) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2d }
    }

    /// control_socket_path(channel, temp_dir): nil for an invalid channel, a folder that is not
    /// absolute, or a path that does not fit sun_path.
    static func path(channel: String, temporaryDirectory: String) -> String? {
        guard isValidChannel(channel), temporaryDirectory.hasPrefix("/") else { return nil }
        var path = temporaryDirectory
        if !path.hasSuffix("/") { path += "/" }
        path += "zhiyi-\(channel).sock"
        return split(path).error == 0 ? path : nil
    }

    /// control_socket_path(channel): under the user's temporary folder (per user, mode 0700; not
    /// $TMPDIR and not the data folder).
    static func path(channel: String) -> String? {
        guard let folder = userTemporaryDirectory() else { return nil }
        return path(channel: channel, temporaryDirectory: folder)
    }

    static func userTemporaryDirectory() -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let needed = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        guard needed > 0, needed <= buffer.count else { return nil }
        return String(decoding: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// split_socket_path: the folder and the name of an absolute socket path. `error` is 0, EINVAL
    /// (not absolute, no name, "." or "..", a control character in the name) or ENAMETOOLONG.
    static func split(_ path: String) -> (directory: String, name: String, error: Int32) {
        let bytes = Array(path.utf8)
        guard bytes.first == UInt8(ascii: "/"), !bytes.contains(0) else { return ("", "", EINVAL) }
        guard bytes.count < sunPathSize else { return ("", "", ENAMETOOLONG) }
        let slash = bytes.lastIndex(of: UInt8(ascii: "/"))!
        let name = Array(bytes[(slash + 1)...])
        if name.isEmpty || name == [0x2e] || name == [0x2e, 0x2e] { return ("", "", EINVAL) }
        if name.contains(where: { $0 < 0x20 || $0 == 0x7f }) { return ("", "", EINVAL) }
        let directory = slash == 0 ? "/" : String(decoding: bytes[..<slash], as: UTF8.self)
        return (directory, String(decoding: name, as: UTF8.self), 0)
    }
}

/// A moment after which a wait gives up (monotonic clock). nil seconds: never.
struct ControlDeadline: Sendable {
    let at: UInt64?   // nanoseconds of CLOCK_UPTIME_RAW

    static func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    static func after(_ seconds: TimeInterval?) -> ControlDeadline {
        guard let seconds else { return ControlDeadline(at: nil) }
        let clamped = max(0, min(seconds, 1e6))
        return ControlDeadline(at: now() + UInt64(clamped * 1e9))
    }

    var expired: Bool { at.map { ControlDeadline.now() >= $0 } ?? false }

    /// For poll(): -1 for never, else the milliseconds left rounded up (0 when expired).
    var pollTimeout: Int32 {
        guard let at else { return -1 }
        let now = ControlDeadline.now()
        if now >= at { return 0 }
        return Int32(min((at - now + 999_999) / 1_000_000, UInt64(Int32.max / 2)))
    }
}

/// A pipe whose read end is readable from signal() until drain(): what wakes a poll(). `ok` is
/// false when the pipe could not be made (no descriptors left); then nothing waits on it.
final class ControlWakeup: @unchecked Sendable {
    let readFD: Int32
    private let writeFD: Int32

    init() {
        var fds: [Int32] = [-1, -1]
        var made = pipe(&fds) == 0
        if made {
            for fd in fds {
                let flags = fcntl(fd, F_GETFL)
                if flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) != 0 || fcntl(fd, F_SETFD, FD_CLOEXEC) != 0 {
                    made = false
                }
            }
            if !made {
                close(fds[0])
                close(fds[1])
            }
        }
        readFD = made ? fds[0] : -1
        writeFD = made ? fds[1] : -1
    }

    deinit {
        if readFD >= 0 { close(readFD) }
        if writeFD >= 0 { close(writeFD) }
    }

    var ok: Bool { readFD >= 0 }

    func signal() {
        guard writeFD >= 0 else { return }
        var byte: UInt8 = 1
        while write(writeFD, &byte, 1) < 0 && errno == EINTR {}
    }

    func drain() {
        guard readFD >= 0 else { return }
        var buffer = [UInt8](repeating: 0, count: 64)
        while read(readFD, &buffer, buffer.count) > 0 {}
    }
}

enum ControlSocketIO {
    /// Non-blocking, close-on-exec, no SIGPIPE.
    static func prepare(_ fd: Int32) -> Bool {
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0, fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else { return false }
        var on: Int32 = 1
        return setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) == 0
    }

    /// check_directory: 0, or ENOENT / ELOOP (a link) / ENOTDIR / EACCES (not the user's, or open to
    /// group or others).
    static func checkDirectory(_ directory: String, uid: uid_t) -> Int32 {
        var info = stat()
        if lstat(directory, &info) != 0 { return errno }
        let kind = info.st_mode & S_IFMT
        if kind == S_IFLNK { return ELOOP }
        if kind != S_IFDIR { return ENOTDIR }
        if info.st_uid != uid || (info.st_mode & (S_IRWXG | S_IRWXO)) != 0 { return EACCES }
        return 0
    }

    /// check_peer: the user on the other end of a connected local socket must be `uid`.
    static func checkPeer(_ fd: Int32, uid: uid_t) -> Int32 {
        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        if getpeereid(fd, &peerUID, &peerGID) != 0 { return errno }
        return peerUID == uid ? 0 : EACCES
    }

    static func address(_ path: String) -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (i, byte) in bytes.enumerated() where i < raw.count - 1 { raw[i] = byte }
        }
        return address
    }

    /// wait_fd: 0 when `fd` is ready for `events` (hang-up and errors count), ETIMEDOUT at the
    /// deadline, ECANCELED when `stopFD` (-1: none) is readable.
    static func wait(_ fd: Int32, events: Int16, stopFD: Int32, deadline: ControlDeadline) -> Int32 {
        while true {
            var fds = [pollfd(fd: fd, events: events, revents: 0), pollfd(fd: stopFD, events: Int16(POLLIN), revents: 0)]
            let count: nfds_t = stopFD >= 0 ? 2 : 1
            let n = poll(&fds, count, deadline.pollTimeout)
            if n < 0 {
                if errno == EINTR { continue }
                return errno
            }
            if n == 0 {
                if deadline.expired { return ETIMEDOUT }
                continue
            }
            if stopFD >= 0 && fds[1].revents != 0 { return ECANCELED }
            if fds[0].revents & Int16(POLLNVAL) != 0 { return EBADF }
            if fds[0].revents != 0 { return 0 }
        }
    }

    /// One connection attempt, or attempts until `deadline` when `retry` (ENOENT, ECONNREFUSED and
    /// EAGAIN: the server is not up yet or is full). Folder and peer are checked; their refusal
    /// is never retried. Returns the descriptor (the caller closes it) or the errno.
    static func connect(path: String, directoryUID: uid_t, peerUID: uid_t, deadline: ControlDeadline,
                        stopFD: Int32, retry: Bool) -> (fd: Int32, error: Int32) {
        let parts = ControlSocketPath.split(path)
        if parts.error != 0 { return (-1, parts.error) }
        var lastError: Int32 = ETIMEDOUT
        while true {
            let folder = checkDirectory(parts.directory, uid: directoryUID)
            if folder == 0 {
                let fd = socket(AF_UNIX, SOCK_STREAM, 0)
                if fd < 0 { return (-1, errno) }
                guard prepare(fd) else {
                    let error = errno
                    close(fd)
                    return (-1, error)
                }
                var address = address(path)
                var result = withUnsafePointer(to: &address) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                    }
                }
                var error: Int32 = result == 0 ? 0 : errno
                if error == EINTR || error == EINPROGRESS {
                    error = wait(fd, events: Int16(POLLOUT), stopFD: stopFD, deadline: deadline)
                    if error == 0 {
                        var socketError: Int32 = 0
                        var length = socklen_t(MemoryLayout<Int32>.size)
                        result = getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &length)
                        error = result == 0 ? socketError : errno
                    }
                }
                if error == 0 {
                    let peer = checkPeer(fd, uid: peerUID)
                    if peer != 0 {
                        close(fd)
                        return (-1, peer)
                    }
                    return (fd, 0)
                }
                close(fd)
                if error == ECANCELED || (error != ENOENT && error != ECONNREFUSED && error != EAGAIN) {
                    return (-1, error)
                }
                lastError = error
            } else if folder == ENOENT {
                lastError = ENOENT  // no folder, no server (yet)
            } else {
                return (-1, folder)
            }
            if !retry || deadline.expired { return (-1, lastError) }
            // Not up yet: look again in 10 ms (the stop signal ends the pause).
            let pause = ControlDeadline.after(0.01)
            let until = deadline.at.map { min($0, pause.at!) } ?? pause.at!
            if stopFD >= 0 {
                var stop = pollfd(fd: stopFD, events: Int16(POLLIN), revents: 0)
                if poll(&stop, 1, ControlDeadline(at: until).pollTimeout) > 0 { return (-1, ECANCELED) }
            } else {
                usleep(UInt32(max(1, ControlDeadline(at: until).pollTimeout)) * 1000)
            }
        }
    }

    private static func readExact(_ fd: Int32, count: Int, stopFD: Int32, deadline: ControlDeadline,
                                  into buffer: inout [UInt8]) -> Int32 {
        var got = 0
        let start = buffer.count
        buffer.append(contentsOf: repeatElement(0, count: count))
        while got < count {
            if deadline.expired { return ETIMEDOUT }
            let n = buffer.withUnsafeMutableBytes { raw in
                recv(fd, raw.baseAddress! + start + got, count - got, 0)
            }
            if n > 0 {
                got += n
                continue
            }
            if n == 0 { return ECONNRESET }
            let error = errno
            if error == EINTR { continue }
            if error == ENOTCONN { return ECONNRESET }  // a close that won the race with the call
            if error != EAGAIN && error != EWOULDBLOCK { return error }
            let waited = wait(fd, events: Int16(POLLIN), stopFD: stopFD, deadline: deadline)
            if waited != 0 { return waited }
        }
        return 0
    }

    /// read_frame: one whole frame; the header is checked before the payload is read. `deadline`
    /// covers the whole frame.
    static func readFrame(_ fd: Int32, stopFD: Int32, deadline: ControlDeadline) -> (frame: ControlFrame?, error: Int32) {
        var packet: [UInt8] = []
        packet.reserveCapacity(ControlWire.headerSize)
        var rc = readExact(fd, count: ControlWire.headerSize, stopFD: stopFD, deadline: deadline, into: &packet)
        if rc != 0 { return (nil, rc) }
        let header: ControlHeader
        switch ControlHeader.decode(packet) {
        case let .failure(error): return (nil, error.errno)
        case let .success(decoded): header = decoded
        }
        if header.payloadSize > 0 {
            rc = readExact(fd, count: Int(header.payloadSize), stopFD: stopFD, deadline: deadline, into: &packet)
            if rc != 0 { return (nil, rc) }
        }
        switch ControlFrame.parse(packet) {
        case let .failure(error): return (nil, error.errno)
        case let .success(frame): return (frame, 0)
        }
    }

    /// write_frame: all of `bytes`, waiting while the peer's buffer is full.
    static func writeAll(_ fd: Int32, _ bytes: [UInt8], stopFD: Int32, deadline: ControlDeadline) -> Int32 {
        var sent = 0
        while sent < bytes.count {
            if deadline.expired { return ETIMEDOUT }
            let n = bytes.withUnsafeBytes { raw in send(fd, raw.baseAddress! + sent, bytes.count - sent, 0) }
            if n > 0 {
                sent += n
                continue
            }
            let error = n < 0 ? errno : EAGAIN
            if error == EINTR { continue }
            if error == ENOTCONN { return EPIPE }
            if error == ENOBUFS {
                // The kernel is short of memory: POLLOUT would say "ready" at once. Wait a little.
                if stopFD >= 0 {
                    var stop = pollfd(fd: stopFD, events: Int16(POLLIN), revents: 0)
                    if poll(&stop, 1, 1) > 0 { return ECANCELED }
                } else {
                    usleep(1000)
                }
                continue
            }
            if error != EAGAIN && error != EWOULDBLOCK { return error }
            let waited = wait(fd, events: Int16(POLLOUT), stopFD: stopFD, deadline: deadline)
            if waited != 0 { return waited }
        }
        return 0
    }
}
