// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// "Export Diagnostics", the macOS counterpart of scripts/collect_diagnostics.ps1: version and
// build information, the SHA-256 of the app's files, the problem log, the basic records of the
// improvement program, and the crash reports of the product's own processes. Unlike the script it
// has no switches for logs, settings or user data: those are never read. What of each file goes in
// is DiagnosticsFilters.swift.
//
// The files are put together in memory first, the window lists them, and "Save…" writes exactly
// those bytes: what was shown is what is saved.

import CryptoKit
import Darwin
import Foundation

struct DiagnosticsEntry: Equatable, Sendable {
    enum Kind: String, Sendable, CaseIterable {
        case readme, info, files, problems, experience, crash

        /// What the list says the file holds.
        var textKey: String {
            switch self {
            case .readme: return "mac.diag.what_readme"
            case .info: return "mac.diag.what_info"
            case .files: return "mac.diag.what_files"
            case .problems: return "mac.diag.what_problems"
            case .experience: return "mac.diag.what_experience"
            case .crash: return "mac.diag.what_crash"
            }
        }
    }

    /// The name in the zip.
    var name: String
    var kind: Kind
    var data: Data
}

struct DiagnosticsBundle: Equatable, Sendable {
    var entries: [DiagnosticsEntry]
    var madeAt: Date
}

struct DiagnosticsInput: Sendable {
    /// The bundle whose files are hashed: the input method (the settings program is inside), or
    /// the settings program alone when it is not inside one.
    var appBundle: URL
    /// Folders that may hold problems.log and experience.jsonl; the one in use first.
    var logFolders: [URL]
    /// The system's crash report folders.
    var crashFolders: [URL]
    var crashOwners: [DiagnosticsFilters.CrashOwner]
    /// info.json (versions, the system, the input source): strings, numbers and booleans.
    var info: [String: JSONValue]
    var redactor: DiagnosticsRedactor
    var now: Date
}

enum DiagnosticsCollector {
    static let problemLogs = ["problems.log", "problems.log.1"]
    static let experienceLogs = ["experience.jsonl", "experience.1.jsonl"]
    /// A log larger than this is read from its end.
    static let logLimit = 2 * 1024 * 1024
    static let reportLimit = 8 * 1024 * 1024
    /// The newest reports of each process.
    static let reportsPerProcess = 10
    static let fileLimit = 20_000

    /// Reads and writes nothing but what `input` names. Throws only CancellationError.
    static func collect(_ input: DiagnosticsInput) throws -> DiagnosticsBundle {
        var entries: [DiagnosticsEntry] = []
        var notes: [String] = []

        var info = input.info.mapValues(\.foundation)
        info["collected_at"] = ISO8601DateFormatter().string(from: input.now)
        let infoText = DiagnosticsFilters.json(input.redactor.redact(json: info), pretty: true) ?? "{}"
        entries.append(DiagnosticsEntry(name: "info.json", kind: .info, data: Data((infoText + "\n").utf8)))

        entries.append(DiagnosticsEntry(name: "files.txt", kind: .files,
                                        data: Data(try fileList(input.appBundle, redactor: input.redactor).utf8)))

        var seenFolders = Set<String>()
        var folderNumber = 0
        for folder in input.logFolders {
            guard seenFolders.insert(folder.resolvingSymlinksInPath().path).inserted else { continue }
            var found: [DiagnosticsEntry] = []
            let prefix = folderNumber == 0 ? "logs/" : "logs/folder-\(folderNumber + 1)/"
            for name in problemLogs {
                guard let data = readTail(folder.appendingPathComponent(name), limit: logLimit) else { continue }
                let text = DiagnosticsFilters.problems(String(decoding: data, as: UTF8.self), redactor: input.redactor)
                found.append(DiagnosticsEntry(name: prefix + name, kind: .problems, data: Data(text.utf8)))
            }
            for name in experienceLogs {
                guard let data = readTail(folder.appendingPathComponent(name), limit: logLimit) else { continue }
                let text = DiagnosticsFilters.experience(data, redactor: input.redactor)
                found.append(DiagnosticsEntry(name: prefix + name, kind: .experience, data: Data(text.utf8)))
            }
            if !found.isEmpty { folderNumber += 1 }
            entries += found
            try Task.checkCancellation()
        }

        for owner in input.crashOwners {
            var number = 0
            for url in reports(of: owner.process, in: input.crashFolders) {
                if number >= reportsPerProcess { break }
                try Task.checkCancellation()
                guard let data = readWhole(url, limit: reportLimit),
                      let parsed = DiagnosticsFilters.parseReport(data) else {
                    notes.append("A crash report of \(owner.process) could not be read (or is too large) and is left out.")
                    continue
                }
                guard DiagnosticsFilters.belongs(header: parsed.header, body: parsed.body, to: owner),
                      let text = DiagnosticsFilters.crashReport(header: parsed.header, body: parsed.body,
                                                                redactor: input.redactor) else { continue }
                number += 1
                entries.append(DiagnosticsEntry(name: "crashes/\(owner.process)-\(number).ips", kind: .crash,
                                                data: Data(text.utf8)))
            }
        }

        entries.insert(DiagnosticsEntry(name: "README.txt", kind: .readme,
                                        data: Data(readme(entries, notes: notes).utf8)), at: 0)
        return DiagnosticsBundle(entries: entries, madeAt: input.now)
    }

    static func readme(_ entries: [DiagnosticsEntry], notes: [String]) -> String {
        var text = """
        Zhiyi IME diagnostics (macOS)

        info.json   versions and build numbers, macOS and hardware, whether the input source is added
        files.txt   SHA-256 and size of every file of the app
        logs/       the problem log and the basic records of the improvement program, when there are any.
                    Rewritten line by line: only known messages and fields are kept.
        crashes/    crash reports of the input method's own processes, when there are any: stacks and
                    loaded libraries; registers, memory and most of the libraries' messages are removed.

        Never included: what you typed, your words and quick phrases, learning data, the settings
        file, the input records, developer traces, backups.
        Home folder paths, the account name and the computer's names are replaced.
        Nothing is sent anywhere: send this file yourself if you want to.

        In this package:

        """
        for entry in entries { text += "  \(entry.name)\n" }
        if !notes.isEmpty { text += "\n" + notes.map { $0 + "\n" }.joined() }
        return text
    }

    // MARK: The app's files

    /// "<sha256>  <size>  <path in the bundle>", sorted by path. Links are named, never followed;
    /// where one leads is written only when that is inside the application (a name outside it could
    /// be anything of the user's).
    static func fileList(_ bundle: URL, redactor: DiagnosticsRedactor) throws -> String {
        let root = bundle.resolvingSymlinksInPath().path
        var paths: [String] = []
        var pending = [""]
        while let folder = pending.popLast(), paths.count < fileLimit {
            let full = folder.isEmpty ? root : root + "/" + folder
            for name in (try? FileManager.default.contentsOfDirectory(atPath: full)) ?? [] {
                let relative = folder.isEmpty ? name : folder + "/" + name
                var info = stat()
                guard lstat(root + "/" + relative, &info) == 0 else { continue }
                if info.st_mode & S_IFMT == S_IFDIR { pending.append(relative) } else { paths.append(relative) }
            }
        }
        var lines: [String] = []
        for relative in paths.sorted() {
            try Task.checkCancellation()
            let full = root + "/" + relative
            var info = stat()
            guard lstat(full, &info) == 0 else { continue }
            if info.st_mode & S_IFMT == S_IFLNK {
                var target = (try? FileManager.default.destinationOfSymbolicLink(atPath: full)) ?? "?"
                if target.hasPrefix("/") || target.split(separator: "/").contains("..") { target = "(outside)" }
                lines.append("link  \(relative) -> \(target)")
            } else if info.st_mode & S_IFMT == S_IFREG, let digest = try sha256(full) {
                lines.append("\(digest)  \(info.st_size)  \(relative)")
            } else {
                lines.append("unreadable  \(relative)")
            }
        }
        if paths.count >= fileLimit { lines.append("(more files than are listed)") }
        let header = "app: \(bundle.lastPathComponent)\n"
        return redactor.redact(header + lines.map { $0 + "\n" }.joined())
    }

    private static func sha256(_ path: String) throws -> String? {
        guard let descriptor = PackFiles.openRegular(URL(fileURLWithPath: path)) else { return nil }
        defer { close(descriptor) }
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        while true {
            try Task.checkCancellation()
            let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
            if count == 0 { break }
            if count < 0 { return nil }
            buffer.withUnsafeBytes { hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[0..<count])) }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Reading

    /// A regular file that is not a link (a log that is a link could lead anywhere).
    private static func openPlain(_ url: URL) -> (descriptor: Int32, size: Int)? {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if descriptor < 0 { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            close(descriptor)
            return nil
        }
        return (descriptor, Int(info.st_size))
    }

    private static func readBytes(_ descriptor: Int32, count: Int) -> Data? {
        var data = Data(count: count)
        var done = 0
        while done < count {
            let got = data.withUnsafeMutableBytes { read(descriptor, $0.baseAddress! + done, count - done) }
            if got < 0 { return nil }
            if got == 0 { break }
            done += got
        }
        return data.prefix(done)
    }

    /// The whole file, or its last `limit` bytes from the first whole line on.
    static func readTail(_ url: URL, limit: Int) -> Data? {
        guard let file = openPlain(url) else { return nil }
        defer { close(file.descriptor) }
        if file.size <= limit { return readBytes(file.descriptor, count: file.size) }
        // One byte more, so that a line that starts exactly there is not dropped.
        guard lseek(file.descriptor, off_t(file.size - limit - 1), SEEK_SET) >= 0,
              let data = readBytes(file.descriptor, count: limit + 1),
              let newline = data.firstIndex(of: UInt8(ascii: "\n")) else { return nil }
        return Data(data[(newline + 1)...])
    }

    private static func readWhole(_ url: URL, limit: Int) -> Data? {
        guard let file = openPlain(url) else { return nil }
        defer { close(file.descriptor) }
        return file.size <= limit ? readBytes(file.descriptor, count: file.size) : nil
    }

    /// The report files named after `process`, the newest first. Other files are not opened.
    static func reports(of process: String, in folders: [URL]) -> [URL] {
        var found: [(url: URL, time: Int)] = []
        for folder in folders {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            where DiagnosticsFilters.isReport(fileName: name, of: process) {
                let url = folder.appendingPathComponent(name)
                var info = stat()
                guard lstat(url.path, &info) == 0 else { continue }
                found.append((url, info.st_mtimespec.tv_sec))
            }
        }
        return found.sorted { $0.time != $1.time ? $0.time > $1.time : $0.url.path > $1.url.path }.map(\.url)
    }
}

private extension JSONValue {
    /// For JSONSerialization.
    var foundation: Any {
        switch self {
        case .null: return NSNull()
        case let .bool(value): return NSNumber(value: value)
        case let .int(value): return NSNumber(value: value)
        case let .double(value): return NSNumber(value: value)
        case let .string(value): return value
        case let .array(items): return items.map(\.foundation)
        case let .object(members): return members.mapValues(\.foundation)
        }
    }
}
