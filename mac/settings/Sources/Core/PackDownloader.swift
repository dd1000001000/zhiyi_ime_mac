// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The checks and downloads (update/src/update_http.cc) with URLSession and the system's proxy: the
// signed manifest of a release, and one of its files, resumed from <file>.part and checked against
// the manifest's size and SHA-256 before it gets its name. Nothing is cached or kept between
// requests (an ephemeral session without cookies).

import Darwin
import Foundation

struct PackDownloader: Sendable {
    static let manifestLimit = 256 * 1024
    static let signatureLimit = 4 * 1024
    static let maxRetries = 5

    var trust: PackTrust
    var userAgent: String
    /// The wait after the nth try in a row that brought nothing is n times this.
    var retryDelay: Duration = .seconds(1)
    /// No data for this long ends a request.
    var idleTimeout: TimeInterval = 30
    var freeBytes: @Sendable (URL) -> UInt64? = { PackFiles.freeBytes(at: $0) }
    /// The Accept-Language of the requests: any, because the pages say nothing is sent, and
    /// URLSession would by itself send the system's languages (it does when this is nil).
    var acceptLanguage: String? = "*"

    init(trust: PackTrust, appVersion: String) {
        self.trust = trust
        userAgent = "ZhiyiIME-Update/" + appVersion
    }

    // MARK: Manifests

    /// <path> and <path>.sig of a release; the bytes only when the signature holds.
    func signedManifest(_ path: String) async throws -> Data {
        let manifest = try await fetch(path, limit: Self.manifestLimit)
        let signature = try await fetch(path + ".sig", limit: Self.signatureLimit)
        guard trust.verify(manifest, signature: signature) else { throw PackError.invalid }
        return manifest
    }

    func checkGlossaries() async throws -> [GlossaryPackInfo] {
        guard let packs = PackManifests.glossary(try await signedManifest("glossary/glossary.json")) else { throw PackError.invalid }
        return packs
    }

    func checkTranslator() async throws -> TranslatorManifest {
        guard let manifest = PackManifests.translator(try await signedManifest("translator/translator.json")) else {
            throw PackError.invalid
        }
        return manifest
    }

    func checkVoice(_ kind: VoiceModelKind) async throws -> VoiceManifest {
        guard let manifest = PackManifests.voice(try await signedManifest("voice/" + kind.manifestName), kind: kind) else {
            throw PackError.invalid
        }
        return manifest
    }

    func fetch(_ path: String, limit: Int) async throws -> Data {
        guard let url = trust.url(path), trust.allows(url) else { throw PackError.invalid }
        let sink = MemorySink(limit: limit)
        let failed = await transfer(request(url), into: sink)
        if Task.isCancelled { throw PackError.cancelled }
        if let error = sink.error { throw error }
        if failed || sink.status != 200 { throw PackError.network }
        return sink.data
    }

    // MARK: Files

    /// Puts the release's file `path` at `destination`, with the size and SHA-256 of `file`. A
    /// partial download stays at <destination>.part (also after a cancel) and is resumed.
    func download(_ path: String, _ file: PackFile, to destination: URL, progress: PackProgressHandler? = nil) async throws {
        guard let url = trust.url(path), trust.allows(url) else { throw PackError.invalid }
        if try PackFiles.matches(destination, file) {
            progress?(file.size, file.size)
            return
        }
        let part = URL(fileURLWithPath: destination.path + ".part")
        let sink = try PartSink(part: part, size: file.size, progress: progress)
        defer { sink.close() }
        if let free = freeBytes(destination.deletingLastPathComponent()), free < file.size - sink.done {
            throw PackError.disk(ENOSPC)
        }
        // A connection dropped midway is resumed where it stopped: up to maxRetries tries in a row
        // that bring nothing new, a few seconds apart. A server never reached fails at once.
        var failures = 0
        while sink.done < file.size {
            if Task.isCancelled { throw PackError.cancelled }
            let before = sink.done
            do {
                try await fetchRest(url, into: sink)
                break
            } catch PackError.network where sink.connected {
                failures = sink.done > before ? 1 : failures + 1
                if failures > Self.maxRetries { throw PackError.network }
                do { try await Task.sleep(for: retryDelay * failures) } catch { throw PackError.cancelled }
            }
        }
        if try PackFiles.sha256(descriptor: sink.descriptor) != file.sha256 {
            unlink(part.path)
            throw PackError.invalid
        }
        try PackFiles.flush(sink.descriptor)
        try PackFiles.rename(part, to: destination)
    }

    /// One request from what is there to the end.
    private func fetchRest(_ url: URL, into sink: PartSink) async throws {
        for _ in 0..<2 {
            var request = request(url)
            if sink.done > 0 { request.setValue("bytes=\(sink.done)-", forHTTPHeaderField: "Range") }
            sink.prepare()
            let failed = await transfer(request, into: sink)
            if Task.isCancelled { throw PackError.cancelled }
            if let error = sink.error { throw error }
            if sink.restart {  // 416: the .part does not match, from the start
                try sink.truncate()
                continue
            }
            sink.report()
            if failed || !sink.accepted || sink.done != sink.size { throw PackError.network }
            return
        }
        throw PackError.network
    }

    private func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: idleTimeout)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")  // sizes are those of the file
        if let acceptLanguage { request.setValue(acceptLanguage, forHTTPHeaderField: "Accept-Language") }
        return request
    }

    /// True when the transfer ended in an error (the sink has what arrived).
    private func transfer(_ request: URLRequest, into sink: any PackSink) async -> Bool {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = idleTimeout
        configuration.waitsForConnectivity = false
        // The tests' server is on this computer: no proxy may take a request elsewhere.
        if trust.loopbackPort != nil { configuration.connectionProxyDictionary = [:] }
        let delegate = PackTransferDelegate(trust: trust, sink: sink, range: request.value(forHTTPHeaderField: "Range"),
                                            language: acceptLanguage)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                delegate.start(task, continuation)
            }
        } onCancel: {
            task.cancel()
        }
    }
}

/// Takes what a transfer brings. Called on the session's delegate queue, one at a time; the caller
/// reads it again after the transfer ended.
private protocol PackSink: AnyObject, Sendable {
    func receive(_ response: HTTPURLResponse) -> Bool
    func receive(_ data: Data) -> Bool
}

private final class MemorySink: PackSink, @unchecked Sendable {
    let limit: Int
    var status = 0
    var data = Data()
    var error: PackError?

    init(limit: Int) { self.limit = limit }

    func receive(_ response: HTTPURLResponse) -> Bool {
        status = response.statusCode
        if status == 404 { error = .notFound }
        return status == 200
    }

    func receive(_ chunk: Data) -> Bool {
        if data.count + chunk.count > limit {
            error = .invalid
            return false
        }
        data.append(chunk)
        return true
    }
}

/// <file>.part, held with a lock so that two windows never write one.
private final class PartSink: PackSink, @unchecked Sendable {
    let descriptor: Int32
    let size: UInt64
    private let progress: PackProgressHandler?
    private(set) var done: UInt64 = 0
    /// The server answered once.
    private(set) var connected = false
    /// This request's answer was taken.
    private(set) var accepted = false
    private(set) var restart = false
    private(set) var error: PackError?
    private var lastReport = ContinuousClock.now - .seconds(1)
    private var closed = false

    init(part: URL, size: UInt64, progress: PackProgressHandler?) throws {
        let descriptor = open(part.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        if descriptor < 0 { throw PackError.disk(errno) }
        var info = stat()
        var failure: PackError?
        if flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            failure = errno == EWOULDBLOCK ? .busy : .disk(errno)
        } else if fstat(descriptor, &info) != 0 || info.st_mode & S_IFMT != S_IFREG {
            failure = .disk(EINVAL)
        }
        if let failure {
            Darwin.close(descriptor)
            throw failure
        }
        self.descriptor = descriptor
        self.size = size
        self.progress = progress
        done = UInt64(info.st_size)
        if done > size { try truncate() }
    }

    deinit { close() }

    func close() {
        if !closed { Darwin.close(descriptor) }
        closed = true
    }

    func truncate() throws {
        if ftruncate(descriptor, 0) != 0 { throw PackError.disk(errno) }
        done = 0
    }

    func prepare() {
        accepted = false
        restart = false
        error = nil
    }

    func report() { progress?(done, size) }

    func receive(_ response: HTTPURLResponse) -> Bool {
        let status = response.statusCode
        if status == 416 && done > 0 {
            restart = true
            return false
        }
        guard status == 200 || status == 206 else { return false }
        do {
            if status == 200 && done > 0 { try truncate() }  // no range support: from the start
            if status == 206, let range = response.value(forHTTPHeaderField: "Content-Range"),
               !range.hasPrefix("bytes \(done)-") {
                try truncate()
                error = .invalid
                return false
            }
        } catch {
            self.error = (error as? PackError) ?? .disk(EIO)
            return false
        }
        connected = true
        accepted = true
        report()
        return true
    }

    func receive(_ data: Data) -> Bool {
        guard accepted, error == nil else { return false }
        if UInt64(data.count) > size - done {  // more than the file has: not this file
            try? truncate()
            error = .invalid
            return false
        }
        do {
            try data.withUnsafeBytes { try PackFiles.writeAll(descriptor, $0, at: off_t(done)) }
        } catch {
            self.error = (error as? PackError) ?? .disk(EIO)
            return false
        }
        done += UInt64(data.count)
        let now = ContinuousClock.now
        if now - lastReport >= .milliseconds(100) {
            lastReport = now
            report()
        }
        return true
    }
}

private final class PackTransferDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let trust: PackTrust
    private let sink: any PackSink
    private let range: String?
    private let language: String?
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?

    init(trust: PackTrust, sink: any PackSink, range: String?, language: String?) {
        self.trust = trust
        self.sink = sink
        self.range = range
        self.language = language
    }

    func start(_ task: URLSessionDataTask, _ continuation: CheckedContinuation<Bool, Never>) {
        lock.withLock { self.continuation = continuation }
        task.resume()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let url = request.url, trust.allows(url) else { return completionHandler(nil) }
        var next = request
        if let range { next.setValue(range, forHTTPHeaderField: "Range") }
        if let language { next.setValue(language, forHTTPHeaderField: "Accept-Language") }
        completionHandler(next)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else { return completionHandler(.cancel) }
        completionHandler(sink.receive(http) ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if !sink.receive(data) { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let waiting = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(returning: error != nil)
    }
}
