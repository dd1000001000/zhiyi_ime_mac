// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// For the language pack and model tests: a signing key made for the run, an HTTP server on
// 127.0.0.1, made-up packs and manifests, zip files.

import CryptoKit
import Darwin
import Foundation

struct TestSigner: Sendable {
    let key = P256.Signing.PrivateKey()
    var publicKey: String { key.publicKey.rawRepresentation.base64EncodedString() }
    func signature(_ data: Data) -> Data {
        Data((try! key.signature(for: data).rawRepresentation.base64EncodedString() + "\n").utf8)
    }
}

func sha256Hex(_ data: Data) -> String { PackFiles.hex(SHA256.hash(data: data)) }

/// Bytes that do not repeat, so that a piece in the wrong place changes the hash.
func testBytes(_ count: Int, seed: UInt64 = 1) -> Data {
    var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
    var out = [UInt8](repeating: 0, count: count)
    for index in 0..<count {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        out[index] = UInt8(truncatingIfNeeded: state >> 24)
    }
    return Data(out)
}

func packFile(_ name: String, _ data: Data) -> PackFile { PackFile(file: name, size: UInt64(data.count), sha256: sha256Hex(data)) }

func fileEntry(_ file: PackFile) -> String { #"{"file":"\#(file.file)","size":\#(file.size),"sha256":"\#(file.sha256)"}"# }

/// A pack file as engine/include/cxxime/glossary.h describes it, with one entry.
func testGlossary(_ source: String, _ target: String, version: UInt32, format: UInt16 = 1,
                  key: String = "hello", translation: String = "hi") -> Data {
    func le(_ value: UInt64, _ count: Int) -> [UInt8] { (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
    func code(_ text: String) -> [UInt8] { Array(text.utf8) + [UInt8](repeating: 0, count: 8 - text.utf8.count) }
    var blob: [UInt8] = Array(key.utf8) + [0]
    let value = blob.count
    blob += [1, 1] + Array(translation.utf8) + [0, 0xFF]
    var out: [UInt8] = Array("ZYGLOSS\0".utf8)
    out += le(UInt64(format), 2) + le(0, 2) + le(UInt64(version), 4)
    out += code(source) + code(target)
    out += le(1, 4) + le(20261208, 4)
    out += [UInt8](repeating: 0, count: 32)
    out += le(96, 4) + le(104, 4) + le(UInt64(blob.count), 4)
    out += [UInt8](repeating: 0, count: 96 - out.count)
    out += le(0, 4) + le(UInt64(value), 4)
    out += blob
    return Data(out)
}

func glossaryItem(_ source: String, _ target: String, version: UInt32, data: Data, format: Int = 1, minApp: String = "1.1.0") -> String {
    let id = source + "-" + target
    return #"{"id":"\#(id)","source":"\#(source)","target":"\#(target)","version":\#(version),"format":\#(format),"min_app":"\#(minApp)","file":"\#(id).v\#(version).gloss","size":\#(data.count),"sha256":"\#(sha256Hex(data))","entries":1}"#
}

func glossaryManifest(_ items: [String]) -> Data { Data(#"{"packs":[\#(items.joined(separator: ","))]}"#.utf8) }

/// The Windows runtime entry is there, as in a real manifest, and names a file nobody has.
func translatorManifest(version: Int, model: PackFile, prompt: String = "zhiyi-mt-1", name: String = "", minApp: String = "1.3.0") -> Data {
    let runtime = PackFile(file: "windows-runtime.zip", size: 12345, sha256: String(repeating: "0", count: 64))
    let named = name.isEmpty ? "" : #""name":"\#(name)","#
    return Data(#"{"version":\#(version),\#(named)"min_app":"\#(minApp)","prompt":"\#(prompt)","model":\#(fileEntry(model)),"runtime":\#(fileEntry(runtime))}"#.utf8)
}

func voiceManifest(version: Int, files: [PackFile], minApp: String = "1.5.0") -> Data {
    Data(#"{"version":\#(version),"min_app":"\#(minApp)","files":[\#(files.map(fileEntry).joined(separator: ","))]}"#.utf8)
}

func voiceFiles(_ kind: VoiceModelKind, size: Int = 3000, seed: UInt64 = 7) -> [(String, Data)] {
    (kind.requiredFiles + ["LICENSE-test.txt"]).enumerated().map { index, name in
        (name, testBytes(size + index, seed: seed &+ UInt64(index)))
    }
}

func writeData(_ data: Data, to url: URL) {
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! data.write(to: url)
}

func readData(_ url: URL) -> Data? { try? Data(contentsOf: url) }

/// Files under `folder`, relative, sorted (folders end in '/').
func packTree(_ folder: URL) -> [String] {
    var out: [String] = []
    func walk(_ path: String, _ prefix: String) {
        for name in ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted() {
            if PackFiles.isDirectory(URL(fileURLWithPath: path + "/" + name)) {
                out.append(prefix + name + "/")
                walk(path + "/" + name, prefix + name + "/")
            } else {
                out.append(prefix + name)
            }
        }
    }
    walk(folder.path, "")
    return out
}

/// /usr/bin/zip over the files of `folder` (no folder names in the entries).
@discardableResult
func makeZip(_ zip: URL, of folder: URL, names: [String], options: [String]) -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    process.arguments = ["-q", "-X"] + options + [zip.path] + names
    process.currentDirectoryURL = folder
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return false }
    process.waitUntilExit()
    return process.terminationStatus == 0
}

// MARK: The server

struct ServedFile: Sendable {
    var body: Data
    /// The first `drops` answers end after `dropAfter` bytes (nil: half of what they send).
    var drops = 0
    var dropAfter: Int?
    var reset = false          // a dropped answer ends with a reset instead of a close
    var ignoreRange = false
    var status: Int?           // answer with this status and no body
    var statusTimes: Int?      // ... only to this many requests (nil: to all)
    var redirect: String?      // answer 302 to this address
    var stallAfter: Int?       // send this much and then nothing (until the server stops)
    var extra: Data = Data()   // sent after the body, without a length
    var type = "application/octet-stream"
    /// A range is answered with "200 OK" and Content-Range, as ModelScope does for small files.
    var okForRange = false
    /// The body goes this many bytes at a time, 20 ms apart.
    var trickle: Int?
    /// Every answer ends after the next of these many bytes, in turn (it says the whole length).
    var cuts: [Int] = []
}

struct ServedRequest: Sendable {
    var path: String
    var headers: [String: String]  // lowercased names
}

/// An HTTP server on 127.0.0.1 that serves from memory, with ranges.
final class TestServer: @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: ServedFile] = [:]
    private var log: [ServedRequest] = []
    private var stopped = false
    private let listener: Int32
    let port: Int

    init() {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        listener = descriptor
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, length) } }
        _ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) } }
        port = Int(UInt16(bigEndian: address.sin_port))
        listen(listener, 16)
        Thread { [self] in
            while !isStopped {
                var waiting = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
                if poll(&waiting, 1, 20) <= 0 { continue }
                let client = accept(listener, nil, nil)
                if client < 0 { continue }
                var one: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
                Thread { [self] in serve(client) }.start()
            }
            close(listener)
        }.start()
    }

    private var isStopped: Bool { lock.withLock { stopped } }
    func stop() { lock.withLock { stopped = true } }

    func put(_ path: String, _ file: ServedFile) { lock.withLock { files["/" + path] = file } }
    func put(_ path: String, _ body: Data) { put(path, ServedFile(body: body)) }
    var requests: [ServedRequest] { lock.withLock { log } }
    func requests(_ path: String) -> [ServedRequest] { requests.filter { $0.path == "/" + path } }
    func forgetRequests() { lock.withLock { log = [] } }

    private func send(_ client: Int32, _ data: Data) {
        data.withUnsafeBytes { buffer in
            var done = 0
            while done < buffer.count {
                let sent = Darwin.send(client, buffer.baseAddress! + done, buffer.count - done, 0)
                if sent <= 0 { return }
                done += sent
            }
        }
    }

    private func serve(_ client: Int32) {
        defer { close(client) }
        var request = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while request.range(of: Data("\r\n\r\n".utf8)) == nil {
            let got = recv(client, &buffer, buffer.count, 0)
            if got <= 0 { return }
            request.append(contentsOf: buffer[0..<got])
        }
        let lines = String(decoding: request, as: UTF8.self).components(separatedBy: "\r\n")
        let path = lines[0].split(separator: " ").dropFirst().first.map(String.init) ?? ""
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
        }
        let (served, dropping) = lock.withLock { () -> (ServedFile?, Bool) in
            log.append(ServedRequest(path: path, headers: headers))
            var file = files[path]
            var dropping = (file?.drops ?? 0) > 0
            if dropping { file!.drops -= 1; files[path] = file }
            if let cut = file?.cuts.first {
                files[path]!.cuts = Array(file!.cuts.dropFirst()) + [cut]
                file!.dropAfter = cut
                dropping = true
            }
            if let times = file?.statusTimes {
                if times > 0 { files[path]!.statusTimes = times - 1 } else { file!.status = nil }
            }
            return (file, dropping)
        }
        func head(_ status: String, _ more: [String]) -> Data {
            Data((["HTTP/1.1 " + status] + more + ["Connection: close", "", ""]).joined(separator: "\r\n").utf8)
        }
        guard let file = served else { return send(client, head("404 Not Found", ["Content-Length: 0"])) }
        if let status = file.status { return send(client, head("\(status) Status", ["Content-Length: 0"])) }
        if let redirect = file.redirect { return send(client, head("302 Found", ["Location: " + redirect, "Content-Length: 0"])) }
        var from = 0
        if let range = headers["range"], range.hasPrefix("bytes="), !file.ignoreRange {
            from = Int(range.dropFirst(6).dropLast()) ?? 0
            if from >= file.body.count { return send(client, head("416 Range Not Satisfiable", ["Content-Length: 0"])) }
        }
        let rest = Data(file.body.dropFirst(from))
        var more = ["Content-Type: " + file.type]
        if file.extra.isEmpty { more.append("Content-Length: \(rest.count)") }
        if from > 0 { more.append("Content-Range: bytes \(from)-\(file.body.count - 1)/\(file.body.count)") }
        send(client, head(from > 0 && !file.okForRange ? "206 Partial Content" : "200 OK", more))
        if let step = file.trickle {
            var at = rest.startIndex
            while at < rest.endIndex && !isStopped {
                let next = min(at + step, rest.endIndex)
                send(client, Data(rest[at..<next]))
                at = next
                usleep(20_000)
            }
            return
        }
        if let stall = file.stallAfter {
            send(client, Data(rest.prefix(stall)))
            while !isStopped && recvWouldBlock(client) { usleep(10_000) }
            return
        }
        if dropping {
            send(client, Data(rest.prefix(file.dropAfter ?? rest.count / 2)))
            usleep(30_000)  // let it arrive
            if file.reset {
                var hard = linger(l_onoff: 1, l_linger: 0)
                setsockopt(client, SOL_SOCKET, SO_LINGER, &hard, socklen_t(MemoryLayout<linger>.size))
            }
            return
        }
        send(client, rest)
        send(client, file.extra)
    }

    /// The client is still there.
    private func recvWouldBlock(_ client: Int32) -> Bool {
        var byte: UInt8 = 0
        let got = recv(client, &byte, 1, MSG_DONTWAIT | MSG_PEEK)
        return got < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)
    }
}

/// A server with a release on it, signed with the run's key, and the trust that accepts it.
@MainActor
struct TestRelease {
    let server = TestServer()
    let signer = TestSigner()
    var trust: PackTrust { PackTrust.testing(publicKey: signer.publicKey, port: server.port) }

    func publish(_ manifest: Data, at path: String) {
        server.put(path, manifest)
        server.put(path + ".sig", signer.signature(manifest))
    }

    func downloader() -> PackDownloader {
        var downloader = PackDownloader(trust: trust, appVersion: "1.7.4")
        downloader.retryDelay = .milliseconds(1)
        downloader.idleTimeout = 5
        return downloader
    }

    /// An offline package's folder: the manifest, its signature and the files.
    func package(_ manifest: Data, name: String, files: [(String, Data)]) -> URL {
        let folder = makeTemporaryDirectory("package")
        writeData(manifest, to: folder.appendingPathComponent(name))
        writeData(signer.signature(manifest), to: folder.appendingPathComponent(name + ".sig"))
        for (file, data) in files { writeData(data, to: folder.appendingPathComponent(file)) }
        return folder
    }
}

/// A data folder whose place the test can change. As the input method's (`InputMethodPhraseFolder`
/// over the socket), it refuses a cancelled task.
final class PackFolder: PhraseFolderLocator, @unchecked Sendable {
    private let lock = NSLock()
    private var url: URL
    private var failure: Error?
    private var queries = 0
    private var after: (queries: Int, url: URL?, failure: Error?)?
    private var step: (query: Int, run: @Sendable () async throws -> Void)?

    init(_ url: URL = makeTemporaryDirectory("data")) { self.url = url }

    var current: URL { lock.withLock { url } }
    func fail(_ error: Error?) { lock.withLock { failure = error } }
    /// From the query after the next `count` on, the folder is `url`, or the query fails.
    func change(after count: Int, to url: URL? = nil, failing failure: Error? = nil) {
        lock.withLock { after = (queries + count, url, failure) }
    }

    /// `run` is part of answering the `number`th query from now.
    func during(query number: Int, _ run: @escaping @Sendable () async throws -> Void) {
        lock.withLock { step = (queries + number, run) }
    }

    func dataFolder() async throws -> URL {
        try Task.checkCancellation()
        let (url, run) = try lock.withLock { () -> (URL, (@Sendable () async throws -> Void)?) in
            queries += 1
            let run = step?.query == queries ? step?.run : nil
            return (try answer(), run)
        }
        try await run?()
        return url
    }

    /// Under the lock.
    private func answer() throws -> URL {
        if let after, queries > after.queries {
            if let failure = after.failure { throw failure }
            return after.url ?? url
        }
        if let failure { throw failure }
        return url
    }
}

/// What `work` throws (nil: nothing).
func packError(_ work: () throws -> Void) -> PackError? {
    do { try work() } catch { return (error as? PackError) ?? .unreadable }
    return nil
}

@MainActor
func packError(_ work: () async throws -> Void) async -> PackError? {
    do { try await work() } catch { return (error as? PackError) ?? .unreadable }
    return nil
}
