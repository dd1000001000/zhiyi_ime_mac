// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Reading and writing phrases/phrases.ini of the data folder. The input method watches the file
// (server/src/phrase_service.cc) and reads it again when it changes; a write goes to a temporary
// file beside it, is flushed to the disk and renamed over, so it never reads half of one. The rules
// that keep the user's file:
//   * a file that cannot be read is an error, never "no phrases";
//   * the data folder itself is never made (it may be on a disk that is not there);
//   * a symbolic link stays one (the file it leads to is replaced); a read-only file stays;
//   * the file is replaced only while it still holds what was read.

import Darwin
import Foundation

/// What can stop a change of the phrases, apart from the system's errors (SettingsError).
enum PhraseError: Error, Equatable, Sendable {
    /// The file or the phrase is no longer what the window shows.
    case changed
    /// The file holds bytes that writing it again would lose.
    case unreadable(path: String)
    /// The format cannot hold this text.
    case unstorable
    /// The text can be held here, but not by every program that writes the file again.
    case firstLine
    case tooLong
    /// Larger than the input method reads (or would become so).
    case fileTooLarge(path: String)
    /// The input method is moving its data folder.
    case moving
    /// An export onto the phrase file in use.
    case exportOverOwn
    case full
}

enum PhraseFile {
    static let relativePath = "phrases/phrases.ini"
    /// phrase_service.cc reads no larger file.
    static let maxBytes = 64 * 1024 * 1024

    static func url(inDataFolder folder: URL) -> URL { folder.appendingPathComponent(relativePath) }

    /// The bytes of the file; nil when there is none yet.
    static func read(inDataFolder folder: URL) throws -> [UInt8]? {
        var info = stat()
        if stat(folder.path, &info) != 0 { throw SettingsError.errno(errno, path: folder.path) }
        let file = url(inDataFolder: folder)
        // phrases/ as a link that leads nowhere (a disk that is not there): the phrases cannot be
        // read, which is not the same as having none.
        let parent = file.deletingLastPathComponent().path
        if lstat(parent, &info) == 0 && stat(parent, &info) != 0 { throw SettingsError.errno(errno, path: parent) }
        return try read(file, missingIsNil: true)
    }

    static func read(_ url: URL, missingIsNil: Bool = false) throws -> [UInt8]? {
        let path = url.path
        // O_NONBLOCK: opening a FIFO must not wait for a writer.
        let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        if descriptor < 0 {
            let code = errno
            var link = stat()
            // A link that leads nowhere is a file that cannot be read, not a missing one.
            if code == ENOENT && missingIsNil && lstat(path, &link) != 0 && errno == ENOENT { return nil }
            throw SettingsError.errno(code, path: path)
        }
        defer { close(descriptor) }
        var info = stat()
        if fstat(descriptor, &info) != 0 { throw SettingsError.errno(errno, path: path) }
        if info.st_mode & S_IFMT != S_IFREG {
            throw SettingsError.errno(info.st_mode & S_IFMT == S_IFDIR ? EISDIR : EINVAL, path: path)
        }
        if info.st_size > maxBytes { throw PhraseError.fileTooLarge(path: path) }
        var out: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            let count = chunk.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
            if count < 0 && errno == EINTR { continue }
            if count < 0 { throw SettingsError.errno(errno, path: path) }
            if count == 0 { return out }
            out += chunk[0..<count]
            if out.count > maxBytes { throw PhraseError.fileTooLarge(path: path) }
        }
    }

    /// Replaces the phrase file of `folder` with `bytes`, if it still holds `expected` (nil: there
    /// was none). `suffix` set: a copy of the old bytes is first kept as <name><suffix>.
    static func replace(inDataFolder folder: URL, with bytes: [UInt8], expecting expected: [UInt8]?,
                        keepingCopy suffix: String? = nil, beforeRename: () -> Void = {}) throws {
        let file = url(inDataFolder: folder)
        let parent = file.deletingLastPathComponent().path
        // Not createDirectory: that would make the data folder too.
        if mkdir(parent, 0o700) != 0 && errno != EEXIST { throw SettingsError.errno(errno, path: parent) }
        let target = try resolved(file)
        if let suffix, let expected { try keepCopy(of: expected, beside: target, suffix: suffix) }
        try writeAtomically(bytes, to: target, newMode: 0o600) {
            beforeRename()
            if try read(inDataFolder: folder) != expected { throw PhraseError.changed }
        }
    }

    /// An export, to the file the user chose (the save dialog has asked about replacing it).
    static func export(_ bytes: [UInt8], to url: URL, own: URL) throws {
        let target = try resolved(url)
        if sameFile(target, own) { throw PhraseError.exportOverOwn }
        try writeAtomically(bytes, to: target, newMode: 0o644) {}
    }

    static func sameFile(_ a: URL, _ b: URL) -> Bool {
        var first = stat(), second = stat()
        return stat(a.path, &first) == 0 && stat(b.path, &second) == 0
            && first.st_dev == second.st_dev && first.st_ino == second.st_ino
    }

    /// The file a link leads to; `url` itself when it is none.
    private static func resolved(_ url: URL) throws -> URL {
        var info = stat()
        if lstat(url.path, &info) != 0 || info.st_mode & S_IFMT != S_IFLNK { return url }
        guard let real = realpath(url.path, nil) else { throw SettingsError.errno(errno, path: url.path) }
        defer { free(real) }
        return URL(fileURLWithPath: String(cString: real))
    }

    /// <name><suffix>, <name><suffix>-2, ...: an existing one with the same bytes is the copy.
    private static func keepCopy(of bytes: [UInt8], beside file: URL, suffix: String) throws {
        for number in 1...1000 {
            let path = file.path + suffix + (number == 1 ? "" : "-\(number)")
            let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            if descriptor < 0 {
                if errno != EEXIST { throw SettingsError.errno(errno, path: path) }
                if (try? read(URL(fileURLWithPath: path))) == bytes { return }
                continue
            }
            var failure = writeAll(descriptor, bytes) ? 0 : errno
            if failure == 0 && !flush(descriptor) { failure = errno }
            if close(descriptor) != 0 && failure == 0 { failure = errno }
            if failure != 0 {
                unlink(path)
                throw SettingsError.errno(failure, path: path)
            }
            return
        }
        throw SettingsError.errno(EEXIST, path: file.path + suffix)
    }

    private static func writeAll(_ descriptor: Int32, _ bytes: [UInt8]) -> Bool {
        bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += written
            }
            return true
        }
    }

    private static func flush(_ descriptor: Int32) -> Bool {
        fcntl(descriptor, F_FULLFSYNC) == 0 || fsync(descriptor) == 0
    }

    private static func writeAtomically(_ bytes: [UInt8], to url: URL, newMode: mode_t,
                                        check: () throws -> Void) throws {
        let path = url.path
        var info = stat()
        let exists = stat(path, &info) == 0
        if exists && info.st_mode & S_IFMT != S_IFREG {
            throw SettingsError.errno(info.st_mode & S_IFMT == S_IFDIR ? EISDIR : EINVAL, path: path)
        }
        // rename() replaces a read-only file; it stays as it is here, as on Windows.
        if exists && access(path, W_OK) != 0 { throw SettingsError.errno(errno, path: path) }
        // A short name of its own: the chosen name may be as long as a name can be.
        let temporary = url.deletingLastPathComponent().path + "/.zhiyi-phrases-\(UUID().uuidString.prefix(8)).tmp"
        let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        if descriptor < 0 { throw SettingsError.errno(errno, path: path) }
        var renamed = false
        defer { if !renamed { unlink(temporary) } }
        var failure: Int32 = 0
        if fchmod(descriptor, exists ? info.st_mode & 0o777 : newMode) != 0 || !writeAll(descriptor, bytes)
            || !flush(descriptor) {
            failure = errno
        }
        if close(descriptor) != 0 && failure == 0 { failure = errno }
        if failure != 0 { throw SettingsError.errno(failure, path: path) }
        try check()
        if rename(temporary, path) != 0 { throw SettingsError.errno(errno, path: path) }
        renamed = true
        let parent = open(url.deletingLastPathComponent().path, O_RDONLY | O_CLOEXEC)
        if parent >= 0 {
            _ = flush(parent)  // best effort: some file systems refuse it on folders
            close(parent)
        }
    }
}

/// Where the input method keeps the user's data now (the user may have moved it).
protocol PhraseFolderLocator: Sendable {
    func dataFolder() async throws -> URL
}

/// Asks the input method (DataFolder.swift), each time: it is the one that knows.
struct InputMethodPhraseFolder: PhraseFolderLocator {
    let client: DataFolderClient

    func dataFolder() async throws -> URL {
        let info = try await client.query()
        switch info.lastMove.state {
        case .none, .done, .failed, .deletingOld: break
        case .scheduled, .stopping, .copying, .starting, .unknown: throw PhraseError.moving
        }
        guard info.path.hasPrefix("/") else { throw SettingsError.malformedReply("no data folder") }
        return URL(fileURLWithPath: info.path, isDirectory: true)
    }
}

/// A folder of its own for `--selftest`, `--fake-backend` and the tests, made when asked for.
struct FixedPhraseFolder: PhraseFolderLocator {
    let folder: URL

    /// zhiyi-fake-data beside the fake staging area, under the temporary folder.
    static func fake() -> FixedPhraseFolder {
        FixedPhraseFolder(folder: StagingArea.fakeRoot().deletingLastPathComponent()
            .appendingPathComponent("zhiyi-fake-data", isDirectory: true))
    }

    func dataFolder() async throws -> URL {
        if mkdir(folder.path, 0o700) != 0 && errno != EEXIST { throw SettingsError.errno(errno, path: folder.path) }
        return folder
    }
}
