// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The checks and downloads (update/src/update_http.cc) with URLSession and the system's proxy: the
// signed manifest of a release, and one of its files, resumed from <file>.part and checked against
// the manifest's size and SHA-256 before it gets its name. The language packs and models can come
// from GitHub or from the ModelScope mirror (PackSources.swift); the application's own updates have
// no mirror (PackTrust.releases). Nothing is cached or kept between requests (an ephemeral session
// without cookies), and nothing a server could take for an account or a key is sent.

import Darwin
import Foundation

struct PackDownloader: Sendable {
    static let manifestLimit = 256 * 1024
    static let signatureLimit = 4 * 1024
    static let maxRetries = 5

    var trust: PackTrust
    var userAgent: String
    /// The wait after the nth try in a row that brought nothing is about n times this.
    var retryDelay: Duration = .seconds(1)
    /// No data for this long ends a request.
    var idleTimeout: TimeInterval = 30
    var tuning = PackTuning()
    var memory = PackSourceMemory()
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
        try await manifest(path) { $0 }.value
    }

    /// The manifest as `parse` reads it, and which source it came from (nil: there is only one). Both
    /// are asked at once, each for the manifest and its own signature; the first answer that passes
    /// the signature and `parse` wins. Without one: what both said, or .network when they differ (a
    /// bad signature on one and no connection to the other is more likely the network than the
    /// release).
    private func manifest<T: Sendable>(_ path: String, _ parse: @escaping @Sendable (Data) -> T?) async throws
        -> (value: T, source: PackSource?) {
        guard let github = trust.url(path) else { throw PackError.invalid }
        guard let mirror = trust.mirrorURL(path) else {
            return (try await signed(github, parse, timeout: idleTimeout), nil)
        }
        let sources: [(PackSource, URL)] = [(.gitHub, github), (.modelScope, mirror)]
        let timeout = min(idleTimeout, tuning.probeIdleTimeout)
        let deadline = tuning.probeDeadline
        typealias Answer = (source: PackSource, result: Result<T, PackError>)
        let (winner, failures) = await withTaskGroup(of: Answer?.self, returning: (Answer?, [PackError]).self) { group in
            for (source, url) in sources {
                group.addTask {
                    do { return (source, .success(try await signed(url, parse, timeout: timeout))) }
                    catch { return (source, .failure((error as? PackError) ?? .network)) }
                }
            }
            group.addTask {  // the limit of the whole question
                try? await Task.sleep(for: deadline)
                return nil
            }
            var failures: [PackError] = []
            while failures.count < sources.count, let next = await group.next(), let answer = next {
                if case .success = answer.result {
                    group.cancelAll()
                    return (answer, failures)
                }
                if case let .failure(error) = answer.result { failures.append(error) }
            }
            group.cancelAll()
            return (nil, failures)
        }
        if Task.isCancelled { throw PackError.cancelled }
        if let winner, case let .success(value) = winner.result { return (value, winner.source) }
        let all = failures + Array(repeating: PackError.network, count: sources.count - failures.count)
        throw all.allSatisfy({ $0 == all[0] }) ? all[0] : PackError.network
    }

    private func signed<T>(_ url: URL, _ parse: @Sendable (Data) -> T?, timeout: TimeInterval) async throws -> T {
        let data = try await fetch(url, limit: Self.manifestLimit, timeout: timeout)
        guard let signatureURL = URL(string: url.absoluteString + ".sig") else { throw PackError.invalid }
        let signature = try await fetch(signatureURL, limit: Self.signatureLimit, timeout: timeout)
        guard trust.verify(data, signature: signature), let value = parse(data) else { throw PackError.invalid }
        return value
    }

    func checkGlossaries() async throws -> [GlossaryPackInfo] {
        let found = try await manifest("glossary/glossary.json") { PackManifests.glossary($0) }
        return found.value.map { pack in
            var pack = pack
            pack.checkedFrom = found.source
            return pack
        }
    }

    func checkTranslator() async throws -> TranslatorManifest {
        var found = try await manifest("translator/translator.json") { PackManifests.translator($0) }
        found.value.checkedFrom = found.source
        return found.value
    }

    func checkVoice(_ kind: VoiceModelKind) async throws -> VoiceManifest {
        var found = try await manifest("voice/" + kind.manifestName) { PackManifests.voice($0, kind: kind) }
        found.value.checkedFrom = found.source
        return found.value
    }

    func checkSpeaker() async throws -> VoiceManifest {
        var found = try await manifest("voice/" + SpeakerModel.manifestName) { PackManifests.speaker($0) }
        found.value.checkedFrom = found.source
        return found.value
    }

    /// A source that still has a version older than `oldest` counts as one without an answer.
    func checkUni(_ kind: UniModelKind = .small, atLeast oldest: UInt32 = 0) async throws -> UniManifest {
        var found = try await manifest("advanced/" + kind.manifestName) { data in
            PackManifests.uni(data).flatMap { $0.version >= oldest ? $0 : nil }
        }
        found.value.checkedFrom = found.source
        return found.value
    }

    /// A small file of GitHub's releases.
    func fetch(_ path: String, limit: Int) async throws -> Data {
        guard let url = trust.url(path) else { throw PackError.invalid }
        return try await fetch(url, limit: limit, timeout: idleTimeout)
    }

    private func fetch(_ url: URL, limit: Int, timeout: TimeInterval) async throws -> Data {
        guard trust.allows(url) else { throw PackError.invalid }
        if Task.isCancelled { throw PackError.cancelled }
        let sink = MemorySink(limit: limit)
        let failed = await transfer(request(url, timeout: timeout), into: sink, timeout: timeout)
        if Task.isCancelled { throw PackError.cancelled }
        if let error = sink.error { throw error }
        if failed || sink.status != 200 { throw PackError.network }
        return sink.data
    }

    // MARK: Files

    /// Puts the release's file `path` at `destination`, with the size and SHA-256 of `file`. A
    /// partial download stays at <destination>.part (also after a cancel) and is resumed, from
    /// either source. `mirror` is the file's path on the mirror (nil: it has none), `checkedFrom` the
    /// source its manifest came from.
    func download(_ path: String, _ file: PackFile, to destination: URL, mirror: String? = nil,
                  checkedFrom: PackSource? = nil, progress: PackProgressHandler? = nil) async throws {
        guard let url = trust.url(path), trust.allows(url) else { throw PackError.invalid }
        let mirrored = mirror.flatMap(trust.mirrorURL).flatMap { trust.allows($0) ? $0 : nil }
        if try PackFiles.matches(destination, file) {
            progress?(file.size, file.size)
            return
        }
        let part = URL(fileURLWithPath: destination.path + ".part")
        let sink = try PartSink(part: part, size: file.size, tuning: tuning, progress: progress)
        defer { sink.close() }
        if let free = freeBytes(destination.deletingLastPathComponent()), free < file.size - sink.done {
            throw PackError.disk(ENOSPC)
        }
        let earlierBytes = sink.done > 0  // from an earlier try, from either source
        let candidates = PackCandidate.order(gitHub: url, mirror: mirrored, last: memory.last, checkedFrom: checkedFrom)
        try await run(candidates, into: sink, slowSwitch: true)
        if try PackFiles.sha256(descriptor: sink.descriptor) != file.sha256 {
            // Once more from byte 0, from one source only, so that one bad source cannot spoil the
            // file again by a mix. One that sent none of it first; when both did, or there were
            // bytes from before, it cannot be told which was bad: GitHub, where the files are
            // published first.
            let usable = candidates.filter(\.usable)
            let mixed = candidates.filter(\.supplied).count >= 2 || earlierBytes
            let preferred = mixed ? usable.first { $0.source == .gitHub } ?? usable.first : usable.first { !$0.supplied }
            guard let again = preferred ?? usable.first else {
                unlink(part.path)
                throw PackError.invalid
            }
            try sink.truncate()
            again.stalls = 0
            again.furthest = 0
            again.reconnects = 0
            try await run([again], into: sink, slowSwitch: false)
            if try PackFiles.sha256(descriptor: sink.descriptor) != file.sha256 {
                unlink(part.path)
                throw PackError.invalid
            }
        }
        try PackFiles.flush(sink.descriptor)
        try PackFiles.rename(part, to: destination)
        if let supplier = sink.supplier { memory.remember(supplier) }
    }

    /// Downloads until the part has the file's size, from the current source as long as it works,
    /// then from the next usable one (Transfer::run). `slowSwitch`: a slow source may hand over, once.
    private func run(_ order: [PackCandidate], into sink: PartSink, slowSwitch: Bool) async throws {
        var current = 0
        var switched = !slowSwitch
        func usable(after index: Int, orAt: Bool) -> Int? {
            for step in (orAt ? 0 : 1)..<order.count where order[(index + step) % order.count].usable {
                return (index + step) % order.count
            }
            return nil
        }
        while sink.done < sink.size {
            if Task.isCancelled { throw PackError.cancelled }
            guard let index = usable(after: current, orAt: true) else {
                // Every source failed: .invalid when they all had another file.
                throw order.allSatisfy(\.wrongFile) ? PackError.invalid : PackError.network
            }
            current = index
            let source = order[current]
            let other = usable(after: current, orAt: false)
            if !switched, let other, source.connected, source.tooSlow(remaining: sink.size - sink.done, tuning) {
                switched = true
                current = other
                continue
            }
            let before = sink.done
            switch try await request(source, into: sink, others: order.count > 1,
                                     slowSwitch: !switched && other != nil) {
            case .finished: break
            case .slow:
                switched = true
                current = other ?? current
            case .failed(.missing), .failed(.badSource): source.usable = false
            case .failed(.wrongFile):
                source.usable = false
                source.wrongFile = true
            case .failed(let reply) where reply == .againFromZero || reply == .busy:
                // The other source when there is one (the part stays); else this one again, a wrong
                // range from byte 0. Both count as requests that brought nothing.
                source.stalls += 1
                if source.stalls > Self.maxRetries {
                    source.usable = false
                } else if let other {
                    current = other
                } else if reply == .againFromZero {
                    try sink.truncate()
                } else if source.connected || order.count > 1 {
                    // It may have the file in a moment: also before it sent any, when what else
                    // there was turned out useless.
                    try await wait(source)
                } else {
                    source.usable = false  // the only source there is, never reached: fails at once
                }
            case .failed, .dropped:
                // A source never reached is given up at once; a connection dropped midway is resumed
                // where it stopped, until it brings nothing new more than maxRetries times in a row, or
                // while the other source is usable, until it was asked again maxReconnects times.
                if !source.connected {
                    source.usable = false
                    break
                }
                // Further than before this request is not enough: a server that restarts from byte 0
                // and cuts at changing lengths would count as progress for ever.
                source.stalls = sink.done > before && sink.done > source.furthest ? 0 : source.stalls + 1
                source.furthest = max(source.furthest, sink.done)
                if other != nil { source.reconnects += 1 }
                if source.stalls > Self.maxRetries || source.reconnects > tuning.maxReconnects {
                    source.usable = false
                    break
                }
                try await wait(source)
            }
        }
    }

    /// Before the same source is asked again; the time counts as its own.
    private func wait(_ source: PackCandidate) async throws {
        let started = ContinuousClock.now
        do { try await Task.sleep(for: retryDelay * (source.stalls + 1)) } catch { throw PackError.cancelled }
        source.time += ContinuousClock.now - started
        source.sample(window: tuning.slowWindow)
    }

    private enum Outcome {
        case finished             // the part has the file's size
        case dropped              // the request failed or ended early
        case slow
        case failed(PackReply)    // what the answer said
    }

    /// One request to `source` from what is there to the end.
    private func request(_ source: PackCandidate, into sink: PartSink, others: Bool, slowSwitch: Bool) async throws -> Outcome {
        let timeout = others ? min(idleTimeout, tuning.switchIdleTimeout) : idleTimeout
        var request = request(source.url, timeout: timeout)
        if sink.done > 0 { request.setValue("bytes=\(sink.done)-", forHTTPHeaderField: "Range") }
        sink.prepare(source, slowSwitch: slowSwitch)
        let failed = await transfer(request, into: sink, timeout: timeout)
        sink.account()
        if Task.isCancelled { throw PackError.cancelled }
        if let error = sink.error { throw error }
        if sink.slow { return .slow }
        switch sink.reply {
        case nil: return .dropped  // no answer
        case .complete: return .finished
        case .resume, .restart:
            if sink.overflow { return .failed(.wrongFile) }
            sink.report()
            return failed || sink.done != sink.size ? .dropped : .finished
        case let reply?: return .failed(reply)
        }
    }

    private func request(_ url: URL, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")  // sizes are those of the file
        if let acceptLanguage { request.setValue(acceptLanguage, forHTTPHeaderField: "Accept-Language") }
        return request
    }

    /// True when the transfer ended in an error (the sink has what arrived).
    private func transfer(_ request: URLRequest, into sink: any PackSink, timeout: TimeInterval) async -> Bool {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = timeout
        configuration.waitsForConnectivity = false
        // The tests' servers are on this computer: no proxy may take a request elsewhere.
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
    private let tuning: PackTuning
    private let progress: PackProgressHandler?
    private(set) var done: UInt64 = 0
    /// What this request's answer said; nil: there was none.
    private(set) var reply: PackReply?
    private(set) var slow = false
    /// The body went past the file's size: not this file.
    private(set) var overflow = false
    private(set) var error: PackError?
    /// The source of the last bytes written.
    private(set) var supplier: PackSource?
    private var source: PackCandidate?
    private var slowSwitch = false
    private var started = ContinuousClock.now
    private var base: Duration = .zero
    private var lastReport = ContinuousClock.now - .seconds(1)
    private var closed = false

    init(part: URL, size: UInt64, tuning: PackTuning, progress: PackProgressHandler?) throws {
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
        self.tuning = tuning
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

    func prepare(_ source: PackCandidate, slowSwitch: Bool) {
        self.source = source
        self.slowSwitch = slowSwitch
        reply = nil
        slow = false
        overflow = false
        error = nil
        started = ContinuousClock.now
        base = source.time
    }

    /// The request's time so far is its source's.
    func account() {
        guard let source else { return }
        source.time = base + (ContinuousClock.now - started)
        source.sample(window: tuning.slowWindow)
    }

    func report() { progress?(done, size) }

    func receive(_ response: HTTPURLResponse) -> Bool {
        let range = response.value(forHTTPHeaderField: "Content-Range").flatMap(PackContentRange.parse)
        // A compressed answer's length is not the file's.
        let encoding = response.value(forHTTPHeaderField: "Content-Encoding")?.lowercased() ?? "identity"
        let length = encoding == "identity"
            ? response.value(forHTTPHeaderField: "Content-Length").flatMap { UInt64($0) } : nil
        // Only text/html: ModelScope guesses other types from the extension.
        let html = (response.value(forHTTPHeaderField: "Content-Type")?.lowercased()
            .trimmingCharacters(in: .whitespaces).hasPrefix("text/html")) ?? false
        let answer = PackReply.classify(status: response.statusCode, range: range, length: length, html: html,
                                        done: done, size: size)
        reply = answer
        guard answer == .resume || answer == .restart else { return false }
        if answer == .restart && done > 0 {
            do { try truncate() }
            catch {
                self.error = (error as? PackError) ?? .disk(EIO)
                return false
            }
        }
        source?.connected = true
        report()
        return true
    }

    func receive(_ data: Data) -> Bool {
        guard reply == .resume || reply == .restart, error == nil, !overflow, !slow else { return false }
        if UInt64(data.count) > size - done {  // more than the file has: not this file
            try? truncate()
            overflow = true
            return false
        }
        do {
            try data.withUnsafeBytes { try PackFiles.writeAll(descriptor, $0, at: off_t(done)) }
        } catch {
            self.error = (error as? PackError) ?? .disk(EIO)
            return false
        }
        done += UInt64(data.count)
        if let source {
            source.bytes += UInt64(data.count)
            source.supplied = true
            supplier = source.source
            account()
            if slowSwitch && done < size && source.tooSlow(remaining: size - done, tuning) {
                slow = true
                return false
            }
        }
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
    /// The task ended before `start` had the continuation (a cancel that came first).
    private var ended: Bool?

    init(trust: PackTrust, sink: any PackSink, range: String?, language: String?) {
        self.trust = trust
        self.sink = sink
        self.range = range
        self.language = language
    }

    func start(_ task: URLSessionDataTask, _ continuation: CheckedContinuation<Bool, Never>) {
        let already = lock.withLock { () -> Bool? in
            if ended == nil { self.continuation = continuation }
            return ended
        }
        if let already { return continuation.resume(returning: already) }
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
            if continuation == nil { ended = error != nil }
            return continuation
        }
        waiting?.resume(returning: error != nil)
    }
}
