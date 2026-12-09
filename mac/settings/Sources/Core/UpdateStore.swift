// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What an update keeps between two runs (State, read_state, write_state, clean_downloads and
// clean_installed_downloads of update/src/update_manifest.cc): the version the user skipped, the
// version being installed, and the downloaded packages. Windows has them in the user's data folder.
// Here they are the settings program's own (they must not move with the data folder, and the page
// works while the input method does not answer):
//   ~/Library/Application Support/<settings bundle id>/update-state.json
//   ~/Library/Caches/<settings bundle id>/updates/

import Darwin
import Foundation

struct UpdateState: Equatable, Sendable {
    var skippedVersion = ""
    var pendingVersion = ""
}

struct UpdateFolders: Equatable, Sendable {
    var stateFile: URL
    var downloads: URL

    /// nil without an identifier (an unbundled program): nothing is shared with anything else.
    static func standard(bundleIdentifier: String?) -> UpdateFolders? {
        let files = FileManager.default
        guard let identifier = bundleIdentifier, PackManifests.isSafeName(identifier),
              let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
              let caches = files.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        return UpdateFolders(stateFile: support.appendingPathComponent(identifier).appendingPathComponent("update-state.json"),
                             downloads: caches.appendingPathComponent(identifier).appendingPathComponent("updates", isDirectory: true))
    }

    // MARK: State

    /// An empty state when there is no file or it says nothing.
    func readState() -> UpdateState {
        guard let data = (try? PackFiles.readSmall(stateFile, limit: 64 * 1024)) ?? nil,
              let members = (try? JSONValue.parse(data))?.objectValue else { return UpdateState() }
        return UpdateState(skippedVersion: members["skipped_version"]?.stringValue ?? "",
                           pendingVersion: members["pending_version"]?.stringValue ?? "")
    }

    @discardableResult
    func writeState(_ state: UpdateState) -> Bool {
        var members: [String: JSONValue] = [:]
        if !state.skippedVersion.isEmpty { members["skipped_version"] = .string(state.skippedVersion) }
        if !state.pendingVersion.isEmpty { members["pending_version"] = .string(state.pendingVersion) }
        do {
            try makeFolder(stateFile.deletingLastPathComponent())
            try PackFiles.writeAtomically(Data(JSONValue.object(members).serialized().utf8), to: stateFile)
            return true
        } catch {
            return false
        }
    }

    // MARK: Downloads

    private func makeFolder(_ folder: URL) throws {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            throw PackError.disk(((error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError).map { Int32($0.code) } ?? EIO)
        }
    }

    /// A plain file there (not a link, not a folder).
    private func isPlainFile(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    /// Where the release's package goes. Other downloads of this product are removed, and so is a
    /// file of that name that is not the release's.
    func prepare(_ release: UpdateRelease, product: String) throws -> URL {
        try makeFolder(downloads)
        clean(product: product, keeping: release.file)
        let destination = downloads.appendingPathComponent(release.file)
        if PackFiles.exists(destination), try !(isPlainFile(destination) && PackFiles.matches(destination, release.packFile)) {
            PackFiles.remove(destination)
        }
        // A link where the partial download goes is not written through.
        let part = URL(fileURLWithPath: destination.path + ".part")
        if PackFiles.exists(part), !isPlainFile(part) { PackFiles.remove(part) }
        return destination
    }

    /// Checked once more right before the installer gets it.
    func verify(_ package: URL, is release: UpdateRelease) throws -> Bool {
        try isPlainFile(package) && PackFiles.matches(package, release.packFile)
    }

    /// Deletes this product's downloads except `keeping` (a file name; "": all) and its partial one.
    func clean(product: String, keeping keep: String = "") {
        for name in PackFiles.names(in: downloads) where name.hasPrefix(product + "-v") {
            if !keep.isEmpty && (name == keep || name == keep + ".part") { continue }
            let url = downloads.appendingPathComponent(name)
            if isPlainFile(url) { unlink(url.path) }
        }
    }

    /// Deletes the packages (and partial downloads) of `current` or older.
    func cleanInstalled(product: String, current: String) {
        let prefix = product + "-v", suffix = ".pkg"
        for name in PackFiles.names(in: downloads) {
            var base = Substring(name)
            if base.hasSuffix(".part") { base = base.dropLast(5) }
            guard base.hasPrefix(prefix), base.hasSuffix(suffix), base.count > prefix.count + suffix.count else { continue }
            let version = String(base.dropFirst(prefix.count).dropLast(suffix.count))
            guard let order = ReleaseVersion.compare(version, current), order <= 0 else { continue }
            let url = downloads.appendingPathComponent(name)
            if isPlainFile(url) { unlink(url.path) }
        }
    }
}
