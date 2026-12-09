// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The staging area of the file imports and exports. The input method
// runs in the background as the user; if it opened a file the user picked on the Desktop, in
// Documents or in Downloads, macOS would stop it with a privacy prompt nobody sees. So the settings
// program does the user's file I/O and the input method only touches the staging area:
//
//   import: the bytes of the picked file are copied to <root>/<uuid>/<the picked name> (the name
//           is kept: a word list stores it; a new 0600 file, without the source's flags, so a file
//           locked in the Finder does not give a copy that cannot be deleted), the input method gets
//           that path, and the copy is deleted afterwards (success, failure, cancel, and the app
//           quitting; the removal clears the user's flags first).
//   export: the input method writes <root>/<uuid>/export.zhiyi-backup, then the settings program
//           moves the file to where the user chose (atomically: a rename over an existing file). The
//           staged name is not the chosen one: the input method writes a temporary file beside it
//           under a longer name, which a long chosen name would not leave room for.
//
// <root> is <folder of the socket>/<socket name without .sock>-staging, for the release socket
// <user temporary folder>/zhiyi-<channel>-staging: the per-user temporary folder of
// confstr(_CS_DARWIN_USER_TEMP_DIR), which no privacy rule covers and the input method reaches. The
// root and every folder in it are 0700 and the user's (a root that is a link, another user's or
// open to others is refused, like the socket's folder). Folders older than a day are left by a
// program that did not end normally; they are removed when the program starts.

import Darwin
import Foundation

final class StagingArea: @unchecked Sendable {
    /// One staged file: its own folder and the file in it.
    struct Item: Equatable, Sendable {
        let folder: URL
        /// The file's path, its name byte for byte as it was given. A URL made from a name
        /// decomposes it (NFD): the name gets longer (a Korean syllable three times as long), so a
        /// name near the volume's limit could not be created. What opens the file or is sent to
        /// the input method takes this.
        let path: String
        var file: URL { URL(fileURLWithPath: path, isDirectory: false) }
    }

    /// The name of an export's file in its folder, whatever name the user chose: the input method
    /// writes `<path>.tmp.<pid>.<n>` first (platform/macos/file.cc write_file_atomically).
    static let exportSlotName = "export." + BackupOps.fileExtension

    /// Folders older than this are left over from a program that did not end normally.
    static let maxAge: TimeInterval = 24 * 60 * 60

    let root: URL?
    private let uid: uid_t
    private let lock = NSLock()
    private var live: Set<String> = []   // paths of the folders this program made and has not removed yet

    /// `root` nil: there is no socket (no channel), so nothing can be staged (EINVAL).
    init(root: URL?, uid: uid_t = geteuid()) {
        self.root = root
        self.uid = uid
    }

    /// <folder of the socket>/<name of the socket without ".sock">-staging.
    static func root(forSocketPath path: String?) -> URL? {
        guard let path else { return nil }
        let parts = ControlSocketPath.split(path)
        guard parts.error == 0 else { return nil }
        var name = parts.name
        if name.hasSuffix(".sock") { name.removeLast(5) }
        guard !name.isEmpty else { return nil }
        return URL(fileURLWithPath: parts.directory, isDirectory: true).appendingPathComponent(name + "-staging", isDirectory: true)
    }

    /// Folders of this program not removed yet (tests).
    var liveCount: Int { lock.withLock { live.count } }

    // MARK: Staging

    /// Copies the bytes of `source` (a link is followed) into a new folder of its own, under the
    /// name the user picked (the extension was checked on it, and a word list keeps it).
    func stage(copyOf source: URL) throws -> Item {
        let item = try makeItem(named: source.lastPathComponent)
        do {
            try Self.copyData(from: source.path, to: item.path)
        } catch {
            discard(item)
            throw error
        }
        return item
    }

    /// Only the data: the copy is a new 0600 file of its own. A copy of the whole file
    /// (FileManager.copyItem, copyfile COPYFILE_ALL) keeps the source's flags, so a file locked in
    /// the Finder (uchg) gave a locked copy that nothing could delete; its ACL and extended
    /// attributes are not wanted either. Errors are `.errno(code, path:)` with the path that
    /// failed: the source when it cannot be opened or read (EISDIR, or EINVAL for anything else
    /// that is not a file, when it is not a regular file), the target when it cannot be made or
    /// written (`isWriteFailure` for the copy itself); nothing is left.
    static func copyData(from source: String, to target: String) throws {
        // O_NONBLOCK: a named pipe picked by mistake must not hang the open (a file ignores it).
        let input = open(source, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        if input < 0 { throw SettingsError.errno(errno, path: source) }
        defer { close(input) }
        var info = stat()
        if fstat(input, &info) != 0 { throw SettingsError.errno(errno, path: source) }
        let kind = info.st_mode & S_IFMT
        if kind != S_IFREG { throw SettingsError.errno(kind == S_IFDIR ? EISDIR : EINVAL, path: source) }
        let output = open(target, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if output < 0 { throw SettingsError.errno(errno, path: target) }
        var code: Int32 = 0
        var failed = target
        if fchmod(output, 0o600) != 0 {
            code = errno
        } else if fcopyfile(input, output, nil, copyfile_flags_t(COPYFILE_DATA)) != 0 {
            code = errno
            if !isWriteFailure(code) { failed = source }
        }
        if close(output) != 0, code == 0 { code = errno }
        if code != 0 {
            unlink(target)
            throw SettingsError.errno(code, path: failed)
        }
    }

    /// An errno of the copy that only the side being written gives: the disk or the quota is full,
    /// the file too large for it, the volume read-only. Anything else is taken for the source's.
    private static func isWriteFailure(_ code: Int32) -> Bool {
        code == ENOSPC || code == EDQUOT || code == EFBIG || code == EROFS
    }

    /// A place for the input method to write `name` into (nothing is created there but the folder).
    func slot(named name: String) throws -> Item {
        try makeItem(named: name)
    }

    /// Moves the file the input method wrote to `destination` (an existing file there is replaced
    /// in one step: the move goes to a hidden name beside it, then a rename), then removes the
    /// staged folder. A missing file is the input method's failure (`.serverError(EIO)`); a move
    /// that fails is `.errno(code, path: destination)`. The staged folder is removed either way.
    func deliver(_ item: Item, to destination: URL) throws {
        defer { discard(item) }
        var info = stat()
        guard lstat(item.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw SettingsError.serverError(EIO)
        }
        // A name of its own length (51 ASCII characters): one made from the chosen name would be too
        // long for a chosen name near the volume's limit (APFS: 255 UTF-16 code units; some other
        // file systems: 255 bytes).
        let partial = destination.deletingLastPathComponent()
            .appendingPathComponent(".zhiyi-\(UUID().uuidString).partial")
        do {
            try FileManager.default.moveItem(at: item.file, to: partial)
        } catch {
            throw Self.settingsError(error, path: destination.path)
        }
        if rename(partial.path, destination.path) != 0 {
            let code = errno
            unlink(partial.path)
            throw SettingsError.errno(code, path: destination.path)
        }
    }

    /// Removes a staged folder (nothing happens when it is gone already). One that cannot be
    /// removed stays one of this program's, so `discardAll` tries again.
    func discard(_ item: Item) {
        let removed = Self.removeTree(item.folder.path)
        lock.withLock { if removed { _ = live.remove(item.folder.path) } }
    }

    /// Removes every folder this program staged and has not removed yet (the app quits).
    func discardAll() {
        let folders = lock.withLock { live }
        for folder in folders where Self.removeTree(folder) {
            lock.withLock { _ = live.remove(folder) }
        }
    }

    /// Removes the folders of the root that are older than `maxAge` (left by a program that did not
    /// end normally); never one of this program's. Returns how many were removed.
    @discardableResult
    func removeStale(now: Date = Date()) -> Int {
        guard let root, checkRoot(root) == 0 else { return 0 }
        let mine = lock.withLock { live }
        var removed = 0
        for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] {
            let entry = root.path + "/" + name
            var info = stat()
            guard lstat(entry, &info) == 0, !mine.contains(entry) else { continue }
            let modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
            if now.timeIntervalSince(modified) > Self.maxAge, Self.removeTree(entry) {
                removed += 1
            }
        }
        return removed
    }

    /// Removes `path` and everything in it, links not followed. The user's flags are cleared first
    /// (a locked file, uchg, cannot be deleted: a copy made by an older build, or a file the input
    /// method left locked) and a folder is opened to its owner. True when nothing is left.
    @discardableResult
    static func removeTree(_ path: String) -> Bool {
        var info = stat()
        if lstat(path, &info) != 0 { return errno == ENOENT }
        if info.st_flags != 0 { lchflags(path, 0) }
        if info.st_mode & S_IFMT == S_IFDIR {
            if info.st_mode & S_IRWXU != S_IRWXU { chmod(path, 0o700) }
            for name in (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [] {
                removeTree(path + "/" + name)
            }
            return rmdir(path) == 0 || errno == ENOENT
        }
        return unlink(path) == 0 || errno == ENOENT
    }

    /// The staging root of `--selftest` and `--fake-backend` (no socket): zhiyi-fake-staging in
    /// $TMPDIR when it is set (NSTemporaryDirectory() ignores it on macOS), else in the user's
    /// temporary folder.
    static func fakeRoot(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let base: String
        if let tmp = environment["TMPDIR"], tmp.hasPrefix("/") {
            base = tmp
        } else {
            base = NSTemporaryDirectory()
        }
        return URL(fileURLWithPath: base, isDirectory: true).appendingPathComponent("zhiyi-fake-staging", isDirectory: true)
    }

    // MARK: Folders

    private func makeItem(named name: String) throws -> Item {
        guard let root else { throw SettingsError.errno(EINVAL) }
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.utf8.contains(0) else {
            throw SettingsError.errno(EINVAL, path: name)
        }
        let made = prepareRoot(root)
        if made != 0 { throw SettingsError.errno(made, path: root.path) }
        let folder = URL(fileURLWithPath: root.path + "/" + UUID().uuidString, isDirectory: true)
        if mkdir(folder.path, 0o700) != 0 { throw SettingsError.errno(errno, path: folder.path) }
        lock.withLock { _ = live.insert(folder.path) }
        return Item(folder: folder, path: folder.path + "/" + name)
    }

    /// The root exists (made 0700 when missing) and passes `checkRoot`: 0, or the errno.
    private func prepareRoot(_ root: URL) -> Int32 {
        if mkdir(root.path, 0o700) == 0 {
            chmod(root.path, 0o700)  // whatever the umask
        } else if errno != EEXIST {
            return errno
        }
        return checkRoot(root)
    }

    /// A real folder (not a link: ELOOP) of the user, closed to group and others (EACCES).
    private func checkRoot(_ root: URL) -> Int32 {
        var info = stat()
        if lstat(root.path, &info) != 0 { return errno }
        let kind = info.st_mode & S_IFMT
        if kind == S_IFLNK { return ELOOP }
        if kind != S_IFDIR { return ENOTDIR }
        if info.st_uid != uid || info.st_mode & (S_IRWXG | S_IRWXO) != 0 { return EACCES }
        return 0
    }

    /// What a failed FileManager call means: its POSIX code (EIO when it has none), with the path.
    static func settingsError(_ error: Error, path: String) -> SettingsError {
        if let settings = error as? SettingsError { return settings }
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain { return .errno(Int32(truncatingIfNeeded: ns.code), path: path) }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError, underlying.domain == NSPOSIXErrorDomain {
            return .errno(Int32(truncatingIfNeeded: underlying.code), path: path)
        }
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case NSFileNoSuchFileError, NSFileReadNoSuchFileError: return .errno(ENOENT, path: path)
            case NSFileReadNoPermissionError, NSFileWriteNoPermissionError: return .errno(EACCES, path: path)
            case NSFileWriteOutOfSpaceError: return .errno(ENOSPC, path: path)
            case NSFileWriteVolumeReadOnlyError: return .errno(EROFS, path: path)
            case NSFileWriteFileExistsError: return .errno(EEXIST, path: path)
            default: break
            }
        }
        return .errno(EIO, path: path)
    }
}
