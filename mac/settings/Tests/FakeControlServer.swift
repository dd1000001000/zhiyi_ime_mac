// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A control server the tests script byte by byte (the input method's side of the socket), to show
// what SocketBackend does with frames a real server never sends: split, garbage, wrong magic, too
// large, cut off, late, out of order. It does not use the code under test to read or write frames:
// `TestFrame` builds and reads the bytes on its own, so a mistake in ControlWire.swift cannot hide
// itself. Every blocking call runs on a GCD thread with a deadline; nothing here waits forever.

import Darwin
import Foundation

/// Frames made by hand (the layout of control_protocol.h written again, independently).
enum TestFrame {
    static func le(_ value: UInt64, _ size: Int) -> [UInt8] { (0..<size).map { UInt8((value >> (8 * UInt64($0))) & 0xff) } }

    static func bytes(type: UInt16, epoch: UInt64 = 0, revision: UInt64 = 0, payload: [UInt8] = [],
                      magic: UInt32 = 0x4343_4647, version: UInt16 = 1, size: UInt32? = nil) -> [UInt8] {
        le(UInt64(magic), 4) + le(UInt64(version), 2) + le(UInt64(type), 2) + le(UInt64(size ?? UInt32(payload.count)), 4)
            + le(epoch, 8) + le(revision, 8) + payload
    }

    static func snapshot(_ json: String, epoch: UInt64, revision: UInt64) -> [UInt8] {
        bytes(type: 2, epoch: epoch, revision: revision, payload: Array(json.utf8))
    }

    static func result(succeeded: Bool, code: UInt32 = 0, epoch: UInt64, revision: UInt64) -> [UInt8] {
        bytes(type: 5, epoch: epoch, revision: revision, payload: le(succeeded ? 1 : 0, 4) + le(UInt64(code), 4))
    }

    struct Read: Equatable {
        var type: UInt16
        var epoch: UInt64
        var revision: UInt64
        var payload: [UInt8]
        var text: String { String(decoding: payload, as: UTF8.self) }
    }

    static func number(_ bytes: ArraySlice<UInt8>) -> UInt64 {
        bytes.reversed().reduce(0) { $0 << 8 | UInt64($1) }
    }
}

/// A short folder of mode 0700 for sockets (sun_path holds 103 bytes): under $TMPDIR when that is
/// short enough, else under /private/tmp.
func makeSocketDirectory() -> String {
    var base = temporaryBase().path
    if !base.hasSuffix("/") { base += "/" }
    if base.utf8.count > 70 { base = "/private/tmp/" }
    var template = Array((base + "zs.XXXXXX").utf8CString)
    guard let made = mkdtemp(&template) else { fatalError("mkdtemp failed: \(errno)") }
    return String(cString: made)
}

func removeSocketDirectory(_ path: String) {
    try? FileManager.default.removeItem(atPath: path)
}

/// Runs blocking work on a GCD thread.
func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
        DispatchQueue.global().async { continuation.resume(returning: work()) }
    }
}

final class FakeControlServer: @unchecked Sendable {
    let path: String
    private let listenFD: Int32
    private let lock = NSLock()
    private var closed = false

    /// Listens at `directory`/`name`. nil when the socket could not be made.
    init?(directory: String, name: String = "zhiyi-t.sock") {
        path = directory + "/" + name
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { close(fd); return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in for (i, b) in bytes.enumerated() { raw[i] = b } }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(fd, 16) == 0 else { close(fd); return nil }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        listenFD = fd
    }

    deinit { shutdownListener() }

    /// Closes the listener and removes the socket file (the input method quit).
    func shutdownListener() {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        close(listenFD)
        unlink(path)
    }

    /// The next connection, or nil after `timeout` seconds.
    func accept(timeout: TimeInterval = 5) async -> FakePeer? {
        let fd = listenFD
        return await offMain {
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&poller, 1, Int32(timeout * 1000)) > 0 else { return nil }
            let client = Darwin.accept(fd, nil, nil)
            guard client >= 0 else { return nil }
            var on: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            return FakePeer(fd: client)
        }
    }

    /// True when nobody connects within `seconds`.
    func noConnection(within seconds: TimeInterval) async -> Bool {
        let fd = listenFD
        return await offMain {
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            return poll(&poller, 1, Int32(seconds * 1000)) == 0
        }
    }

    /// Accepts and closes at once every connection for `seconds`; returns how many there were.
    func acceptAndHangUp(for seconds: TimeInterval) async -> Int {
        let fd = listenFD
        return await offMain {
            var count = 0
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                if poll(&poller, 1, 20) > 0 {
                    let client = Darwin.accept(fd, nil, nil)
                    if client >= 0 { count += 1; close(client) }
                }
            }
            return count
        }
    }
}

/// One accepted connection, seen from the server.
final class FakePeer: @unchecked Sendable {
    let fd: Int32
    private let lock = NSLock()
    private var isClosed = false

    init(fd: Int32) { self.fd = fd }
    deinit { close() }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed else { return }
        isClosed = true
        Darwin.close(fd)
    }

    private static func readExact(_ fd: Int32, _ count: Int, until end: Date) -> [UInt8]? {
        var out: [UInt8] = []
        while out.count < count {
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let left = end.timeIntervalSinceNow
            guard left > 0, poll(&poller, 1, Int32(max(1, left * 1000))) > 0 else { return nil }
            var buffer = [UInt8](repeating: 0, count: count - out.count)
            let n = recv(fd, &buffer, buffer.count, 0)
            if n <= 0 { return nil }
            out += buffer[0..<n]
        }
        return out
    }

    /// The client's next frame (read with the test's own decoder), nil on a timeout or a close.
    func readFrame(timeout: TimeInterval = 5) async -> TestFrame.Read? {
        let fd = fd
        return await offMain {
            let end = Date().addingTimeInterval(timeout)
            guard let header = FakePeer.readExact(fd, 28, until: end) else { return nil }
            guard TestFrame.number(header[0..<4]) == 0x4343_4647 else { return nil }
            let size = Int(TestFrame.number(header[8..<12]))
            guard size <= 65536 else { return nil }
            let payload = size == 0 ? [] : FakePeer.readExact(fd, size, until: end)
            guard let payload else { return nil }
            return TestFrame.Read(type: UInt16(TestFrame.number(header[6..<8])), epoch: TestFrame.number(header[12..<20]),
                                  revision: TestFrame.number(header[20..<28]), payload: payload)
        }
    }

    @discardableResult
    func write(_ bytes: [UInt8]) async -> Bool {
        let fd = fd
        return await offMain {
            var sent = 0
            while sent < bytes.count {
                let n = bytes.withUnsafeBytes { send(fd, $0.baseAddress! + sent, bytes.count - sent, 0) }
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }

    /// Writes `bytes` in pieces of `chunk` bytes with `pause` seconds between them.
    @discardableResult
    func writeSlowly(_ bytes: [UInt8], chunk: Int, pause: TimeInterval) async -> Bool {
        var at = 0
        while at < bytes.count {
            let end = min(bytes.count, at + chunk)
            guard await write(Array(bytes[at..<end])) else { return false }
            at = end
            if at < bytes.count { try? await Task.sleep(nanoseconds: UInt64(pause * 1e9)) }
        }
        return true
    }

    /// Seconds until the client closed the connection (end of stream), nil when it did not within
    /// `timeout`. Bytes the client sends meanwhile are read and dropped.
    func closedByClient(within timeout: TimeInterval) async -> TimeInterval? {
        let fd = fd
        return await offMain {
            let start = Date()
            let end = start.addingTimeInterval(timeout)
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let left = end.timeIntervalSinceNow
                if left <= 0 { return nil }
                var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                if poll(&poller, 1, Int32(max(1, left * 1000))) <= 0 { continue }
                let n = recv(fd, &buffer, buffer.count, 0)
                if n <= 0 { return Date().timeIntervalSince(start) }
            }
        }
    }

    /// The subscription a new connection must start with; false when it is not one.
    func expectSubscribe(timeout: TimeInterval = 5) async -> Bool {
        guard let frame = await readFrame(timeout: timeout) else { return false }
        return frame.type == 1 && frame.epoch == 0 && frame.revision == 0 && frame.payload.count == 8
    }
}

/// Descriptors open in this process (to see that nothing leaks).
func openDescriptorCount() -> Int {
    (0..<4096).reduce(0) { $0 + (fcntl(Int32($1), F_GETFD) >= 0 ? 1 : 0) }
}
