// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The helpers of the input method that this program runs, from Contents/Helpers of the input
// method around it (each finds that input method's data and user data folder by itself): zhiyi-skin
// for the Skins page (mac/bridge/README.md "User skins"), zhiyi-scheme for the scheme manager
// (mac/bridge/README.md "Input schemes") and zhiyi-table for the shape-code tables
// (tools/zhiyi_table). The answer is one JSON value on standard output; exit
// status 0 is success.
//
// A helper is a child process with a limit of time and of answer size; a skin or scheme zip and its
// pictures and tables are untrusted input, and what they do to the helper does not reach this
// program.

import Darwin
import Foundation

/// What one run of the tool said.
struct HelperOutput: Sendable, Equatable {
    var status: Int32
    var output: Data
    /// Standard error (a line, when standard output is empty).
    var message: String
}

protocol HelperTool: Sendable {
    /// Runs the tool with `arguments`; nil when it could not be started, did not end in time or
    /// ended on a signal.
    func run(_ arguments: [String]) async -> HelperOutput?
}

struct ProcessHelperTool: HelperTool {
    let url: URL
    /// After the command: the tests name their own folders here (--data-dir, --user-data).
    var extraArguments: [String] = []
    /// A zip is unpacked and every picture decoded or table read: well under this.
    var timeout: TimeInterval = 120
    /// More than a list of every skin or scheme a person has.
    static let mostBytes = 8 * 1024 * 1024

    /// The helpers of the input method at `application`; nil when it has none.
    static func skin(inputMethod application: URL) -> ProcessHelperTool? { named("zhiyi-skin", in: application) }
    static func scheme(inputMethod application: URL) -> ProcessHelperTool? { named("zhiyi-scheme", in: application) }
    /// A big table takes long to read and compile: ten minutes.
    static func table(inputMethod application: URL) -> ProcessHelperTool? {
        named("zhiyi-table", in: application).map { var tool = $0; tool.timeout = 600; return tool }
    }

    private static func named(_ name: String, in application: URL) -> ProcessHelperTool? {
        let url = application.appendingPathComponent("Contents/Helpers/\(name)")
        return FileManager.default.isExecutableFile(atPath: url.path) ? ProcessHelperTool(url: url) : nil
    }

    func run(_ arguments: [String]) async -> HelperOutput? {
        let url = url, all = arguments + extraArguments, timeout = timeout
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: Self.runAndWait(url: url, arguments: all, timeout: timeout))
            }
        }
    }

    /// Both pipes are read while the tool runs: a long answer must not fill one and stop it.
    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private(set) var tooLong = false

        func read(_ handle: FileHandle) {
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { return }
                lock.withLock {
                    if data.count + chunk.count > ProcessHelperTool.mostBytes {
                        tooLong = true
                    } else {
                        data.append(chunk)
                    }
                }
            }
        }

        var bytes: Data { lock.withLock { data } }
    }

    private static func runAndWait(url: URL, arguments: [String], timeout: TimeInterval) -> HelperOutput? {
        let process = Process()
        process.executableURL = url
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let outputPipe = Pipe(), errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        do {
            try process.run()
        } catch {
            return nil
        }
        let output = Collected(), error = Collected()
        let readers = DispatchGroup()
        for (pipe, into) in [(outputPipe, output), (errorPipe, error)] {
            let handle = pipe.fileHandleForReading
            DispatchQueue.global(qos: .userInitiated).async(group: readers) { into.read(handle) }
        }
        var finished = ended.wait(timeout: .now() + timeout) == .success
        if !finished {
            process.terminate()
            if ended.wait(timeout: .now() + 2) != .success { kill(process.processIdentifier, SIGKILL) }
            finished = false
        }
        _ = readers.wait(timeout: .now() + 5)
        guard finished else { return nil }
        process.waitUntilExit()
        guard process.terminationReason == .exit, !output.tooLong else { return nil }
        return HelperOutput(status: process.terminationStatus, output: output.bytes,
                              message: String(decoding: error.bytes, as: UTF8.self))
    }
}
