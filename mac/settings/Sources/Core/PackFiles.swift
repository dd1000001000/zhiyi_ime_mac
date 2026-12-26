// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the downloader, the offline import and the installer share: the errors, and the few things
// done with files (hashing, atomic replacing, folders).

import CryptoKit
import Darwin
import Foundation

enum PackError: Error, Equatable, Sendable {
    case notFound            // the server has no such release information (HTTP 404)
    case network             // no connection, timeout, HTTP error
    case invalid             // a bad manifest or signature, or a file that does not match it
    case disk(Int32)         // a file could not be written (an errno)
    case unreadable          // the chosen file cannot be read
    case ambiguous           // a folder with the manifests of several parts: choose one
    case otherSystem         // the advanced model's package for Windows
    case cancelled
    case needsApp(String)    // a newer program is needed (min_app)
    case unsupportedModel    // a model asked in a way this program does not know
    case moving              // the input method moved, or is moving, its data folder
    case busy                // another window is installing here
    case stateUnreadable(path: String)  // glossary/state.json: left as it is
}

enum PackFiles {
    static let chunkSize = 1 << 20

    static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// The SHA-256 of the whole file behind `descriptor`.
    static func sha256(descriptor: Int32) throws -> String {
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var offset: off_t = 0
        while true {
            if Task.isCancelled { throw PackError.cancelled }
            let count = buffer.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, $0.count, offset) }
            if count < 0 && errno == EINTR { continue }
            if count < 0 { throw PackError.disk(errno) }
            if count == 0 { return hex(hasher.finalize()) }
            buffer.withUnsafeBytes { hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[0..<count])) }
            offset += off_t(count)
        }
    }

    /// nil when there is no regular file there that can be read.
    static func sha256(of url: URL) throws -> String? {
        guard let descriptor = openRegular(url) else { return nil }
        defer { close(descriptor) }
        return try sha256(descriptor: descriptor)
    }

    static func matches(_ url: URL, _ file: PackFile) throws -> Bool {
        guard size(of: url) == file.size else { return false }
        return try sha256(of: url) == file.sha256
    }

    /// A regular file open for reading (links followed); O_NONBLOCK so that a FIFO cannot hang.
    static func openRegular(_ url: URL) -> Int32? {
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        if descriptor < 0 { return nil }
        var info = stat()
        if fstat(descriptor, &info) != 0 || info.st_mode & S_IFMT != S_IFREG {
            close(descriptor)
            errno = EINVAL
            return nil
        }
        return descriptor
    }

    /// The size of the regular file at `url`; nil when there is none.
    static func size(of url: URL) -> UInt64? {
        var info = stat()
        guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return UInt64(info.st_size)
    }

    static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    static func isDirectory(_ url: URL) -> Bool {
        var info = stat()
        return stat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    static func freeBytes(at folder: URL) -> UInt64? {
        var info = statfs()
        guard statfs(folder.path, &info) == 0 else { return nil }
        return UInt64(info.f_bavail) &* UInt64(info.f_bsize)
    }

    /// One level only: the data folder itself is never made (it may be on a disk that is not there).
    static func makeDirectory(_ url: URL) throws {
        if mkdir(url.path, 0o700) == 0 { return }
        let code = errno
        if code == EEXIST && isDirectory(url) { return }
        throw PackError.disk(code == EEXIST ? ENOTDIR : code)
    }

    /// A small regular file; nil when there is none, an error when it cannot be read or is larger.
    static func readSmall(_ url: URL, limit: Int) throws -> Data? {
        guard let descriptor = openRegular(url) else {
            if errno == ENOENT && !exists(url) { return nil }
            throw PackError.unreadable
        }
        defer { close(descriptor) }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
            if count < 0 && errno == EINTR { continue }
            if count < 0 { throw PackError.unreadable }
            if count == 0 { return data }
            data.append(contentsOf: buffer[0..<count])
            if data.count > limit { throw PackError.unreadable }
        }
    }

    static func writeAll(_ descriptor: Int32, _ bytes: UnsafeRawBufferPointer, at offset: off_t? = nil) throws {
        var done = 0
        while done < bytes.count {
            let count = offset.map { pwrite(descriptor, bytes.baseAddress! + done, bytes.count - done, $0 + off_t(done)) }
                ?? write(descriptor, bytes.baseAddress! + done, bytes.count - done)
            if count < 0 {
                if errno == EINTR { continue }
                throw PackError.disk(errno)
            }
            done += count
        }
    }

    static func flush(_ descriptor: Int32) throws {
        if fcntl(descriptor, F_FULLFSYNC) != 0 && fsync(descriptor) != 0 { throw PackError.disk(errno) }
    }

    static func rename(_ from: URL, to: URL) throws {
        if Darwin.rename(from.path, to.path) != 0 { throw PackError.disk(errno) }
    }

    /// Locks `folder` for one change at a time, also from another window, until the returned
    /// descriptor is closed.
    static func lock(_ folder: URL) throws -> Int32 {
        let lock = open(folder.path, O_RDONLY | O_CLOEXEC)
        if lock < 0 { throw PackError.disk(errno) }
        if flock(lock, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            close(lock)
            throw code == EWOULDBLOCK ? PackError.busy : PackError.disk(code)
        }
        return lock
    }

    /// A second name of `source`, or a copy where the disk has none.
    static func link(_ source: URL, _ destination: URL) throws {
        if Darwin.link(source.path, destination.path) != 0 { try copy(source, to: destination) }
    }

    /// Written beside it, flushed, renamed over: a reader sees the old file or the new one.
    static func writeAtomically(_ data: Data, to url: URL) throws {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".zhiyi-\(UUID().uuidString.prefix(8)).tmp")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        if descriptor < 0 { throw PackError.disk(errno) }
        var renamed = false
        defer {
            close(descriptor)
            if !renamed { unlink(temporary.path) }
        }
        try data.withUnsafeBytes { try writeAll(descriptor, $0) }
        try flush(descriptor)
        try rename(temporary, to: url)
        renamed = true
    }

    /// A new file with the bytes of `source` (its own date: the input method looks at it).
    static func copy(_ source: URL, to destination: URL) throws {
        guard let input = openRegular(source) else { throw PackError.disk(errno) }
        defer { close(input) }
        unlink(destination.path)
        let output = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        if output < 0 { throw PackError.disk(errno) }
        var done = false
        defer {
            close(output)
            if !done { unlink(destination.path) }
        }
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        while true {
            if Task.isCancelled { throw PackError.cancelled }
            let count = buffer.withUnsafeMutableBytes { read(input, $0.baseAddress, $0.count) }
            if count < 0 && errno == EINTR { continue }
            if count < 0 { throw PackError.disk(errno) }
            if count == 0 { break }
            try buffer.withUnsafeBytes { try writeAll(output, UnsafeRawBufferPointer(rebasing: $0[0..<count])) }
        }
        try flush(output)
        done = true
    }

    /// Removes a file or a folder with what is in it (a link is removed, not followed). False when
    /// something stayed.
    @discardableResult
    static func remove(_ url: URL) -> Bool {
        guard exists(url) else { return true }
        try? FileManager.default.removeItem(at: url)
        return !exists(url)
    }

    static func names(in folder: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    }
}

/// `work` off the main actor; cancelling the caller cancels it.
func packOffMain<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
    let task = Task.detached(priority: .utility, operation: work)
    return try await withTaskCancellationHandler {
        try await task.value
    } onCancel: {
        task.cancel()
    }
}

/// How far a download or an import is, in bytes.
typealias PackProgressHandler = @Sendable (_ done: UInt64, _ total: UInt64) -> Void
