// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The records of the user experience improvement program, for the two buttons of the Privacy page:
// "Delete all records" and "Open log folder". As on Windows the settings program does both itself
// (there is no control message for either); what it asks the input method is where its data folder
// is (kDataFolderRequest, DataFolder.swift), because on macOS the logs are in <data folder>/logs/
// (cxxime::set_user_data_dir, shared/src/diagnostic_log_path.cc) and move with the data.
//
// What is deleted is what cxxime::ExperienceLog::delete_all_logs deletes
// (engine/src/experience_log.cc): experience.jsonl, experience.1.jsonl, every input-*.jsonl and,
// since Windows 1.9.3, every diagnostic log (server-trace.jsonl and its older parts, and the names of
// the Windows text service) that is not a folder. Everything else in the log folder (problems.log)
// stays. A file that cannot be deleted is reported with its path: the page says "all records were
// deleted" only when they were. The input method may have server-trace.jsonl open; it makes a new one.
//
// The logs of one channel can be in more than one folder: the data folder in use, the default one
// (written while a chosen folder was not there) and a chosen folder that is not in use now. All of
// them are cleared; a chosen folder that cannot be reached is named in the failure.

import Darwin
import Foundation

enum ExperienceRecords {
    static let logFolderName = "logs"
    /// kExperienceFile, kExperienceOldFile.
    static let experienceFiles = ["experience.jsonl", "experience.1.jsonl"]
    /// kInputPrefix and the suffix of input_files: input-YYYYMMDD.jsonl.
    static let inputPrefix = "input-"
    static let inputSuffix = ".jsonl"

    /// Whether a file of this name (its bytes, as the folder has them) is an input log.
    static func isInputLog(_ name: [UInt8]) -> Bool {
        name.count >= inputPrefix.utf8.count + inputSuffix.utf8.count
            && name.starts(with: inputPrefix.utf8) && name.reversed().starts(with: inputSuffix.utf8.reversed())
    }

    /// Whether a file of this name is a diagnostic log (is_trace_log_filename of
    /// shared/src/diagnostic_log_maintenance.cc): server-trace.jsonl, tsf-<n>-trace.jsonl, each maybe
    /// with a number after it, and host-<name>.jsonl, in either case.
    static func isTraceLog(_ name: [UInt8]) -> Bool {
        let lower = name.map { $0 >= UInt8(ascii: "A") && $0 <= UInt8(ascii: "Z") ? $0 + 32 : $0 }
        func number(_ text: ArraySlice<UInt8>) -> Bool {
            !text.isEmpty && text.allSatisfy { $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }
        }
        /// Nothing, or "." and a number.
        func part(_ text: ArraySlice<UInt8>) -> Bool { text.isEmpty || (text.first == UInt8(ascii: ".") && number(text.dropFirst())) }
        let server = Array("server-trace.jsonl".utf8), tsf = Array("-trace.jsonl".utf8), jsonl = Array(".jsonl".utf8)
        if lower.starts(with: server) { return part(lower[server.count...]) }
        if lower.starts(with: "tsf-".utf8) {
            let rest = lower.dropFirst(4)
            let digits = rest.prefix { $0 != UInt8(ascii: "-") }
            let tail = rest.dropFirst(digits.count)
            return number(digits) && tail.starts(with: tsf) && part(tail.dropFirst(tsf.count))
        }
        if lower.starts(with: "host-".utf8) {
            let rest = lower.dropFirst(5)
            let host = rest.prefix {
                ($0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "z")) || number([$0]) || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_")
            }
            let tail = rest.dropFirst(host.count)
            return !host.isEmpty && (tail.elementsEqual(jsonl) || tail.elementsEqual(".jsonl.1".utf8))
        }
        return false
    }

    // MARK: Where the records are

    struct Folders: Equatable, Sendable {
        /// Data folders whose logs/ to clear, the one in use first.
        var dataFolders: [String]
        /// A chosen data folder that cannot be reached now: records there stay.
        var unreachable: String?
    }

    /// The data folders of an answer to "query". Throws while a move is copying (the copy could
    /// bring records back) and when the answer names no folder.
    static func folders(of info: DataFolderInfo) throws -> Folders {
        switch info.lastMove.state {
        case .none, .done, .failed, .deletingOld: break
        case .scheduled, .stopping, .copying, .starting, .unknown:
            throw SettingsError.errno(EBUSY, path: info.path)
        }
        guard let current = normalized(info.path) else { throw SettingsError.malformedReply("no data folder") }
        var result = Folders(dataFolders: [current], unreachable: nil)
        if let other = normalized(info.defaultPath), !result.dataFolders.contains(other), isFolder(other) {
            result.dataFolders.append(other)
        }
        if let pointed = normalized(info.pointedPath), !result.dataFolders.contains(pointed) {
            if isFolder(pointed) {
                result.dataFolders.append(pointed)
            } else {
                result.unreachable = pointed
            }
        }
        return result
    }

    /// An absolute path without its trailing slashes; nil for anything else and for "/".
    static func normalized(_ path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        var result = path
        while result.count > 1 && result.hasSuffix("/") { result.removeLast() }
        return result == "/" ? nil : result
    }

    private static func isFolder(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    private static func requireFolder(_ path: String) throws {
        var info = stat()
        guard stat(path, &info) == 0 else { throw SettingsError.errno(errno, path: path) }
        guard info.st_mode & S_IFMT == S_IFDIR else { throw SettingsError.errno(ENOTDIR, path: path) }
    }

    // MARK: Deleting

    /// "Delete all records": asks the input method where its data is, then deletes the logs.
    static func delete(asking client: DataFolderClient) async throws {
        try delete(try folders(of: try await client.query()))
    }

    /// Every folder is tried; the first failure is thrown afterwards.
    static func delete(_ folders: Folders) throws {
        var failure: Error?
        for (index, dataFolder) in folders.dataFolders.enumerated() {
            do {
                // The folder in use must be there: "nothing to delete" in a folder that is not
                // would be a wrong answer.
                if index == 0 { try requireFolder(dataFolder) }
                try delete(inLogFolder: dataFolder + "/" + logFolderName)
            } catch {
                failure = failure ?? error
            }
        }
        if let failure { throw failure }
        if let unreachable = folders.unreachable { throw SettingsError.recordsUnreachable(path: unreachable) }
    }

    /// delete_all_logs for one log folder. A folder that does not exist has no records.
    static func delete(inLogFolder folder: String) throws {
        var failure: SettingsError?
        func remove(_ path: [CChar], _ shown: String) {
            var info = stat()
            // A folder of such a name is not a record (and unlink would not remove it). A link of
            // such a name is removed whatever it leads to: lstat, so that it is not passed over.
            if lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR { return }
            if unlink(path) != 0 && errno != ENOENT && failure == nil {
                failure = SettingsError.errno(errno, path: shown)
            }
        }
        for name in experienceFiles {
            let path = folder + "/" + name
            remove(Array(path.utf8CString), path)
        }
        guard let directory = opendir(folder) else {
            if errno == ENOENT { return }
            throw failure ?? SettingsError.errno(errno, path: folder)
        }
        var names: [[UInt8]] = []
        let nameOffset = MemoryLayout<dirent>.offset(of: \dirent.d_name)!
        while true {
            errno = 0
            guard let entry = readdir(directory) else { break }
            let length = Int(entry.pointee.d_namlen)
            // The name is read where it is: an entry ends after its name, so taking the whole
            // d_name array by value reads past readdir's buffer.
            let name = Array(UnsafeRawBufferPointer(start: UnsafeRawPointer(entry) + nameOffset, count: length))
            if isInputLog(name) || isTraceLog(name) { names.append(name) }
        }
        let readFailure = errno
        closedir(directory)
        for name in names {
            let path = Array(folder.utf8) + [UInt8(ascii: "/")] + name
            remove(path.map { CChar(bitPattern: $0) } + [0], folder + "/" + String(decoding: name, as: UTF8.self))
        }
        if let failure { throw failure }
        if readFailure != 0 { throw SettingsError.errno(readFailure, path: folder) }
    }

    // MARK: Opening

    /// The log folder of the data folder in use, made when it is missing (as
    /// diagnostic_log_directory does). The data folder itself is never made here.
    static func logFolder(asking client: DataFolderClient) async throws -> URL {
        let info = try await client.query()
        guard let current = normalized(info.path) else { throw SettingsError.malformedReply("no data folder") }
        try requireFolder(current)
        let logs = current + "/" + logFolderName
        if mkdir(logs, 0o700) != 0 && errno != EEXIST { throw SettingsError.errno(errno, path: logs) }
        // Only a folder is opened: a file of that name would be opened by its application.
        try requireFolder(logs)
        return URL(fileURLWithPath: logs, isDirectory: true)
    }
}

extension ConfigModel {
    /// "Open log folder". `open` shows the folder (NSWorkspace in the app); a failure is reported
    /// like a failed button. True when the folder was opened.
    @discardableResult
    func openLogFolder(_ open: (URL) -> Bool) async -> Bool {
        do {
            guard let transport = backend as? DataFolderTransport else { throw SettingsError.serverUnavailable }
            let folder = try await ExperienceRecords.logFolder(asking: DataFolderClient(transport: transport))
            guard open(folder) else { throw SettingsError.cannotOpen(path: folder.path) }
            return true
        } catch {
            report(error)
            return false
        }
    }
}
