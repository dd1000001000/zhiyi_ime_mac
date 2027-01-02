// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The settings backend of the real program: the control channel of the input method.
// The input method runs cxxime::ControlServer
// (ipc/src/control_server_posix.cc) on <user temporary folder>/zhiyi-<channel>.sock; this is the
// settings program's client of it, in Swift (ControlWire.swift: the bytes; ControlWireSocket.swift:
// the transport).
//
// One thread of its own keeps one connection subscribed (as cxxime::ControlClient does):
//
//   connect -> kSubscribe -> kConfigSnapshot ... (pushed by the server whenever the configuration
//   changes) and, on the same connection, kPatchUserConfig -> kMutationResult, one at a time.
//
//  * The latest snapshot is kept: `loadConfig` returns it (it waits for the first one, at most
//    `loadTimeout`, and fails as soon as the connection attempt fails: the window then shows that
//    the input method is not running, and loads by itself when a snapshot comes). A load while the
//    last attempt failed ends the pause before the next attempt: it waits for an attempt made now
//    (the window's "Try again"), not for the next one of the backoff.
//    Within one server (epoch) a snapshot that is not newer than the one kept is ignored; a
//    snapshot of another epoch (the input method restarted) always replaces it.
//  * `applyPatch` sends a merge patch on the subscribed connection (only after the connection's
//    first snapshot). The server applies it, answers kMutationResult carrying the generation of the
//    configuration after the patch, and pushes that snapshot after the result: the call returns the
//    latest snapshot once it is at least that generation (or of a newer server). A result that
//    says "failed" throws `.serverError(code)` (an errno of control_error_codes.h). The call fails
//    with `.serverUnavailable` when no connection could be made in `connectTimeout`, and with
//    `.timedOut` (the settings may have been saved) when the answer did not come in
//    `patchTimeout`. A patch whose result did not come before its connection ended is sent again
//    on the next connection (a merge patch applied twice gives the same configuration: the rule of
//    ControlClient).
//  * Snapshots are yielded to `changes()` streams (a new stream starts with the latest one), except
//    while a patch is outstanding: then the patch's reply carries the latest snapshot, and a
//    snapshot that came during a patch that then failed is yielded when it fails.
//  * When the connection ends (the input method quit or restarted) the thread connects again, with
//    a pause before every attempt: `reconnectMin`, doubled after each attempt that brought no
//    snapshot, up to `reconnectMax`; back to `reconnectMin` after a connection that brought one
//    (the rule of ControlClient).
//  * `request` (lexicon, user backup, word list) is a one-request call on a connection of its own:
//    connect (retried until `connectTimeout`), send, read one answer of the matching type within the
//    call's timeout, close. It runs on a thread of GCD, never on the main thread.
//
// Socket work happens on those threads only; the async functions never block their caller.
// All state is behind one lock; continuations are resumed outside of it.

import Darwin
import Foundation

struct SocketBackendOptions: Sendable {
    /// How long `loadConfig` waits for the first snapshot when the connection attempt is not over.
    var loadTimeout: TimeInterval = 2
    /// A patch fails when no connection carried it within this time; a request's connection must be
    /// made within it (its write then has `ioTimeout`).
    var connectTimeout: TimeInterval = 2
    /// The answer to a patch (the server writes the file and applies it: settings/editor_app.cc
    /// gives a save 10 s).
    var patchTimeout: TimeInterval = 10
    /// The default answer time of a request (an import may take long).
    var requestTimeout: TimeInterval = 30
    /// A frame must be complete this long after the reader started on it; a write must be taken.
    var ioTimeout: TimeInterval = 2
    var reconnectMin: TimeInterval = 0.1
    var reconnectMax: TimeInterval = 2
    /// Who must own the folder of the socket and be the peer (tests set others to see a refusal).
    var directoryUID: uid_t = geteuid()
    var peerUID: uid_t = geteuid()
}

/// The one-request calls of the control channel.
enum ControlRequestKind: Sendable, CaseIterable {
    case lexicon, userBackup, wordList, plugin, mcp, memory, uni, ownVoice, listTools
    /// Not JSON: no payload, answered with a mutation result (`SocketBackend.perform`).
    case clearAppLanguages

    var requestType: ControlMessageType {
        switch self {
        case .lexicon: return .lexiconRequest
        case .userBackup: return .userBackupRequest
        case .wordList: return .wordListRequest
        case .plugin: return .pluginRequest
        case .mcp: return .mcpRequest
        case .memory: return .memoryRequest
        case .uni: return .uniRequest
        case .ownVoice: return .ownVoiceRequest
        case .listTools: return .listToolsRequest
        case .clearAppLanguages: return .clearAppLanguages
        }
    }

    var responseType: ControlMessageType {
        switch self {
        case .lexicon: return .lexiconResult
        case .userBackup: return .userBackupResult
        case .wordList: return .wordListResult
        case .plugin: return .pluginResult
        case .mcp: return .mcpResult
        case .memory: return .memoryResult
        case .uni: return .uniResult
        case .ownVoice: return .ownVoiceResult
        case .listTools: return .listToolsResult
        case .clearAppLanguages: return .mutationResult
        }
    }
}

enum SocketBackendStatus: Equatable, Sendable {
    /// Not started yet, or stopped.
    case stopped
    /// An attempt is under way, or the pause before the next one after a connection ended.
    case connecting
    /// Connected and subscribed; no snapshot yet on this connection.
    case subscribed
    /// The latest snapshot came over the connection that is open.
    case live
    /// The last attempt failed (or its connection ended before a snapshot) with this errno.
    /// ENOENT / ECONNREFUSED: the input method is not running.
    case unavailable(Int32)
}

final class SocketBackend: SettingsBackend, @unchecked Sendable {
    let socketPath: String?
    let options: SocketBackendOptions
    private let backendInfo: BackendInfo

    private struct Snapshot {
        var generation: ControlGeneration
        var config: JSONValue
    }

    private struct Patch {
        let id: Int
        let packet: [UInt8]
        let continuation: CheckedContinuation<JSONValue, Error>
        var timer: Task<Void, Never>?
        /// Written on a connection at least once.
        var sent = false
        /// The result said "done" with this generation: waiting for that snapshot.
        var target: ControlGeneration?
    }

    /// A patch call: whether its task was cancelled before the patch was queued. Guarded by the
    /// backend's lock; it lives as long as the call (no set of ids that could grow).
    private final class PatchTicket: @unchecked Sendable {
        var queued = false
        var cancelled = false
    }

    private let lock = NSLock()
    private let stopSignal = ControlWakeup()
    private let patchSignal = ControlWakeup()
    /// Ends the pause before the next attempt (a load while the input method was not reachable).
    private let retrySignal = ControlWakeup()
    private let finished = DispatchSemaphore(value: 0)
    // Everything below is guarded by `lock`.
    private var started = false
    private var threadRunning = false
    private var stopping = false
    private var statusValue: SocketBackendStatus = .stopped
    private var latest: Snapshot?
    private var queue: [Patch] = []                  // not answered yet; the first may be in flight
    private var inFlight: (id: Int, abandoned: Bool)?  // the patch whose result the connection awaits
    private var awaiting: [Patch] = []               // answered "done", waiting for the snapshot
    private var suppressed = false                   // a snapshot was not yielded (patch outstanding)
    private var streams: [Int: AsyncStream<JSONValue>.Continuation] = [:]
    private var loadWaiters: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var nextID = 0
    private var connections = 0

    init(socketPath: String?, options: SocketBackendOptions = SocketBackendOptions(),
         info: BackendInfo = BackendInfo(version: "", build: "")) {
        self.socketPath = socketPath
        self.options = options
        self.backendInfo = info
    }

    // MARK: State for the window and the tests

    var status: SocketBackendStatus { lock.withLock { statusValue } }
    /// Connections made so far (each one subscribed).
    var connectionCount: Int { lock.withLock { connections } }
    var latestGeneration: ControlGeneration? { lock.withLock { latest?.generation } }
    /// Loads waiting for a snapshot or an attempt (tests).
    var waitingLoadCount: Int { lock.withLock { loadWaiters.count } }
    /// Patches the server said "done" to, waiting for the snapshot of their generation (tests).
    var patchesAwaitingSnapshot: Int { lock.withLock { awaiting.count } }

    // MARK: Life

    /// Starts the connection thread (the calls below start it too). Does nothing once stopped.
    func start() {
        lock.lock()
        guard !started, !stopping else { lock.unlock(); return }
        started = true
        guard socketPath != nil, stopSignal.ok, patchSignal.ok, retrySignal.ok else {
            statusValue = .unavailable(socketPath == nil ? EINVAL : EMFILE)
            lock.unlock()
            finished.signal()
            return
        }
        statusValue = .connecting
        threadRunning = true
        lock.unlock()
        let thread = Thread { [self] in
            run()
            finished.signal()
        }
        thread.name = "zhiyi.settings.control"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    /// Ends the connection and waits for the thread (a moment: every wait of the thread also waits
    /// for the stop signal). Patches and loads still waiting fail with `.serverUnavailable`, the
    /// change streams finish. A stopped backend is not started again.
    func stop() {
        lock.lock()
        if stopping { lock.unlock(); return }
        stopping = true
        let wasStarted = started
        lock.unlock()
        if wasStarted {
            stopSignal.signal()
            finished.wait()
        }
        lock.lock()
        statusValue = .stopped
        let patches = queue + awaiting
        queue.removeAll()
        awaiting.removeAll()
        inFlight = nil
        let waiters = Array(loadWaiters.values)
        loadWaiters.removeAll()
        let ending = Array(streams.values)
        streams.removeAll()
        lock.unlock()
        for patch in patches {
            patch.timer?.cancel()
            patch.continuation.resume(throwing: SettingsError.serverUnavailable)
        }
        for waiter in waiters { waiter.resume(throwing: SettingsError.serverUnavailable) }
        for stream in ending { stream.finish() }
    }

    // MARK: SettingsBackend

    func loadConfig() async throws -> JSONValue {
        start()
        let id = lock.withLock { () -> Int in nextID += 1; return nextID }
        return try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if stopping {
                lock.unlock()
                continuation.resume(throwing: SettingsError.serverUnavailable)
                return
            }
            if let latest {
                lock.unlock()
                continuation.resume(returning: latest.config)
                return
            }
            if case let .unavailable(code) = statusValue {
                guard threadRunning else {   // no socket path: nothing will ever connect
                    lock.unlock()
                    continuation.resume(throwing: Self.connectionError(code))
                    return
                }
                // "Try again": the connection thread ends its pause and attempts now; that attempt
                // ends this load (under the lock, so that the thread cannot drain the signal of a
                // load it has not seen yet: see run()).
                retrySignal.signal()
            }
            loadWaiters[id] = continuation
            lock.unlock()
            schedule(after: options.loadTimeout) { [weak self] in self?.loadTimedOut(id) }
        }
    }

    func applyPatch(_ patch: JSONValue) async throws -> JSONValue {
        let payload = Array(patch.serialized().utf8)
        guard !payload.isEmpty, let packet = ControlFrame(.patchUserConfig, payload: payload).encoded() else {
            throw SettingsError.serverError(EOVERFLOW)  // what ControlClient refuses: it could never be sent
        }
        start()
        let id = lock.withLock { () -> Int in nextID += 1; return nextID }
        let ticket = PatchTicket()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<JSONValue, Error>) in
                lock.lock()
                if stopping || ticket.cancelled {
                    let error: Error = stopping ? SettingsError.serverUnavailable : CancellationError()
                    lock.unlock()
                    continuation.resume(throwing: error)
                    return
                }
                ticket.queued = true
                queue.append(Patch(id: id, packet: packet, continuation: continuation))
                let index = queue.count - 1
                queue[index].timer = schedule(after: options.connectTimeout) { [weak self] in
                    self?.patchConnectTimedOut(id)
                }
                lock.unlock()
                patchSignal.signal()
            }
        } onCancel: {
            self.cancel(patch: id, ticket: ticket)
        }
    }

    func info() async throws -> BackendInfo { backendInfo }

    func perform(_ action: SettingsAction) async throws {
        switch action {
        case .clearLearningData:
            // settings/editor_general_panel.cc: clear_preferences of both kinds.
            for kind in ["pinyin", "wubi"] {
                let request = JSONValue.object(["operation": .string("clear"), "kind": .string(kind),
                                                "resource": .string("candidate_preference")])
                try Self.checkSucceeded(try await requestJSON(.lexicon, request))
            }
        case .deleteExperienceRecords:
            // As Windows: the settings program deletes the logs itself; the input method only
            // says where its data folder is (ExperienceRecords.swift).
            try await ExperienceRecords.delete(asking: DataFolderClient(transport: self))
        case .clearProfileStats:
            // web_api_basic.cc profile.clear. Unlike Windows, nothing is deleted here when the input
            // method does not answer: only it knows which data folder is in use.
            let request = JSONValue.object(["operation": .string("clear_profile_stats"), "kind": .string("pinyin"),
                                            "resource": .string("user_lexicon")])
            try Self.checkSucceeded(try await requestJSON(.lexicon, request))
        case .clearAppLanguages:
            guard let result = ControlMutationResult.decode(try await request(.clearAppLanguages, payload: [])) else {
                throw SettingsError.malformedReply("not a mutation result")
            }
            if result.succeeded == 0 {
                throw result.errorCode == 0 ? SettingsError.rejected
                    : SettingsError.serverError(Int32(truncatingIfNeeded: result.errorCode))
            }
        }
    }

    func changes() async -> AsyncStream<JSONValue> {
        start()
        let (stream, continuation) = AsyncStream<JSONValue>.makeStream(bufferingPolicy: .bufferingNewest(16))
        let id = lock.withLock { () -> Int in nextID += 1; return nextID }
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            self.lock.withLock { _ = self.streams.removeValue(forKey: id) }
        }
        let registered = lock.withLock { () -> Bool in
            guard !stopping else { return false }
            streams[id] = continuation
            // Under the lock, so that no newer snapshot can be yielded before it.
            if let latest { continuation.yield(latest.config) }
            return true
        }
        if !registered { continuation.finish() }
        return stream
    }

    // MARK: One-request calls

    /// Sends one request and returns the answer's payload. Throws `.serverUnavailable` when nobody
    /// listens (after `connectTimeout`), `.timedOut` when no answer came in `timeout`
    /// (`requestTimeout` when nil; the request may have been carried out), `.malformedReply` for an
    /// answer of another type or not a frame, `.errno` for the rest (EACCES: not the user's socket;
    /// ECONNRESET: the server closed the connection, which is also how it refuses a request).
    func request(_ kind: ControlRequestKind, payload: [UInt8], timeout: TimeInterval? = nil) async throws -> [UInt8] {
        guard let path = socketPath else { throw SettingsError.errno(EINVAL) }
        guard let packet = ControlFrame(kind.requestType, payload: payload).encoded() else {
            throw SettingsError.serverError(EOVERFLOW)
        }
        let cancel = ControlWakeup()
        let options = self.options
        let answerTime = timeout ?? options.requestTimeout
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[UInt8], Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    let result = Self.performRequest(path: path, packet: packet, expect: kind.responseType,
                                                     options: options, answerTime: answerTime, cancel: cancel)
                    continuation.resume(with: result)
                }
            }
        } onCancel: {
            cancel.signal()
        }
    }

    /// `request` with JSON on both sides (the payloads of lexicon_control.h, word_list_control.h,
    /// user_backup_control.h).
    func requestJSON(_ kind: ControlRequestKind, _ value: JSONValue, timeout: TimeInterval? = nil) async throws -> JSONValue {
        let answer = try await request(kind, payload: Array(value.serialized().utf8), timeout: timeout)
        do {
            return try JSONValue.parse(Data(answer))
        } catch {
            throw SettingsError.malformedReply("the answer is not JSON")
        }
    }

    /// A result object of a request: `succeeded` true, else its `error_code`.
    static func checkSucceeded(_ result: JSONValue) throws {
        guard let succeeded = result.value(at: ["succeeded"])?.boolValue else {
            throw SettingsError.malformedReply("no \"succeeded\" in the answer")
        }
        if succeeded { return }
        let code = result.value(at: ["error_code"])?.intValue ?? 0
        throw code == 0 ? SettingsError.rejected : SettingsError.serverError(Int32(truncatingIfNeeded: code))
    }

    private static func performRequest(path: String, packet: [UInt8], expect: ControlMessageType,
                                       options: SocketBackendOptions, answerTime: TimeInterval,
                                       cancel: ControlWakeup) -> Result<[UInt8], Error> {
        let connectDeadline = ControlDeadline.after(options.connectTimeout)
        let connected = ControlSocketIO.connect(path: path, directoryUID: options.directoryUID, peerUID: options.peerUID,
                                                deadline: connectDeadline, stopFD: cancel.readFD, retry: true)
        if connected.error != 0 { return .failure(requestError(connected.error)) }
        defer { close(connected.fd) }
        // The send has a time of its own: a connection made as the connect wait ended still carries it.
        let written = ControlSocketIO.writeAll(connected.fd, packet, stopFD: cancel.readFD, deadline: .after(options.ioTimeout))
        if written != 0 { return .failure(requestError(written)) }
        let answer = ControlSocketIO.readFrame(connected.fd, stopFD: cancel.readFD, deadline: .after(answerTime))
        guard let frame = answer.frame else { return .failure(requestError(answer.error)) }
        guard frame.rawType == expect.rawValue else {
            return .failure(SettingsError.malformedReply("answer of type \(frame.rawType), expected \(expect.rawValue)"))
        }
        return .success(frame.payload)
    }

    private static func requestError(_ code: Int32) -> Error {
        code == ECANCELED ? CancellationError() : connectionError(code)
    }

    /// What a failed connection (or a frame that could not be read) means to the window.
    static func connectionError(_ code: Int32) -> SettingsError {
        switch code {
        case ENOENT, ECONNREFUSED, EAGAIN:
            return .serverUnavailable
        case ETIMEDOUT:
            return .timedOut
        case EILSEQ, EOVERFLOW:
            return .malformedReply("not a control frame (errno \(code))")
        default:
            return .errno(code)
        }
    }

    // MARK: Timers

    @discardableResult
    private func schedule(after seconds: TimeInterval, _ action: @escaping @Sendable () -> Void) -> Task<Void, Never> {
        Task.detached {
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1e9))
            if !Task.isCancelled { action() }
        }
    }

    private func loadTimedOut(_ id: Int) {
        lock.lock()
        guard let waiter = loadWaiters.removeValue(forKey: id) else { lock.unlock(); return }
        let error: SettingsError
        switch statusValue {
        case .subscribed: error = .timedOut
        case let .unavailable(code): error = Self.connectionError(code)
        default: error = .serverUnavailable
        }
        lock.unlock()
        waiter.resume(throwing: error)
    }

    /// `connectTimeout` after a patch was queued: one that no connection carried while no connection
    /// is live fails now; any other (sent, answered and waiting for its snapshot, or queued behind
    /// another patch on a live connection) gets the rest of `patchTimeout`.
    private func patchConnectTimedOut(_ id: Int) {
        lock.lock()
        let rest = max(0, options.patchTimeout - options.connectTimeout)
        let timeout: @Sendable () -> Void = { [weak self] in
            self?.finish(patch: id, with: SettingsError.timedOut, onlyIfUnsent: false)
        }
        if let index = awaiting.firstIndex(where: { $0.id == id }) {
            awaiting[index].timer = schedule(after: rest, timeout)
            lock.unlock()
            return
        }
        guard let index = queue.firstIndex(where: { $0.id == id }) else { lock.unlock(); return }
        // Sent, or waiting behind another patch on a live connection: the input method is there.
        if queue[index].sent || statusValue == .live {
            queue[index].timer = schedule(after: rest, timeout)
            lock.unlock()
            return
        }
        let error: SettingsError
        if case let .unavailable(code) = statusValue { error = Self.connectionError(code) } else { error = .serverUnavailable }
        lock.unlock()
        finish(patch: id, with: error, onlyIfUnsent: true)
    }

    /// The task of a patch call was cancelled: before the patch was queued, the call throws when it
    /// gets there; after, the patch ends now (nothing happens when it has ended already).
    private func cancel(patch id: Int, ticket: PatchTicket) {
        lock.lock()
        if !ticket.queued {
            ticket.cancelled = true
            lock.unlock()
            return
        }
        lock.unlock()
        finish(patch: id, with: CancellationError(), onlyIfUnsent: false)
    }

    /// Ends a patch that is still waiting with `error`. A patch whose result the connection still
    /// awaits stays "in flight" (abandoned), so that its result is not taken for the next patch's.
    private func finish(patch id: Int, with error: Error, onlyIfUnsent: Bool) {
        lock.lock()
        var ended: Patch?
        if let index = queue.firstIndex(where: { $0.id == id }), !(onlyIfUnsent && queue[index].sent) {
            ended = queue.remove(at: index)
            if inFlight?.id == id { inFlight?.abandoned = true }
        } else if let index = awaiting.firstIndex(where: { $0.id == id }), !onlyIfUnsent {
            ended = awaiting.remove(at: index)
        }
        if ended != nil {
            _ = releaseSuppressedLocked()
            if !queue.isEmpty { patchSignal.signal() }
        }
        lock.unlock()
        if let ended {
            ended.timer?.cancel()
            ended.continuation.resume(throwing: error)
        }
    }

    /// When no patch is outstanding any more and a snapshot was held back for one, the streams get
    /// the latest snapshot. Called with the lock held.
    private func releaseSuppressedLocked() -> Bool {
        guard suppressed, queue.isEmpty, awaiting.isEmpty, let latest else { return false }
        suppressed = false
        for stream in streams.values { stream.yield(latest.config) }
        return true
    }

    // MARK: The connection thread

    private var isStopping: Bool { lock.withLock { stopping } }

    private func run() {
        var pause = options.reconnectMin
        while !isStopping {
            lock.withLock {
                if statusValue != .live { statusValue = .connecting }
                // A load that saw .unavailable signalled under the lock before this: the attempt
                // below is the one it waits for, so its signal must not cut the next pause short.
                retrySignal.drain()
            }
            let attempt = ControlSocketIO.connect(path: socketPath!, directoryUID: options.directoryUID,
                                                  peerUID: options.peerUID, deadline: .after(options.ioTimeout),
                                                  stopFD: stopSignal.readFD, retry: false)
            if attempt.error == ECANCELED { break }
            var healthy = false
            if attempt.error == 0 {
                let ended = serve(attempt.fd)
                close(attempt.fd)
                healthy = ended.healthy
                connectionEnded(healthy: healthy, error: ended.error)
            } else {
                attemptFailed(attempt.error)
            }
            let step = Self.backoff(current: pause, healthy: healthy, options: options)
            // Always a pause before the next attempt; the stop signal ends it, and so does a load
            // (the retry signal: "Try again" in the window).
            if ControlSocketIO.wait(retrySignal.readFD, events: Int16(POLLIN), stopFD: stopSignal.readFD,
                                    deadline: .after(step.wait)) == ECANCELED { break }
            pause = step.next
        }
    }

    /// The pause before the next attempt and the one after it (ControlClient's rule): a connection
    /// that brought a snapshot starts again at `reconnectMin`; every pause doubles the next one, up to
    /// `reconnectMax` (a maximum below the minimum counts as the minimum).
    static func backoff(current: TimeInterval, healthy: Bool, options: SocketBackendOptions) -> (wait: TimeInterval, next: TimeInterval) {
        let low = max(0.001, options.reconnectMin)
        let high = max(low, options.reconnectMax)
        let wait = healthy ? low : min(max(current, low), high)
        return (wait, min(wait * 2, high))
    }

    private func attemptFailed(_ code: Int32) {
        lock.lock()
        statusValue = .unavailable(code)
        let waiters = Array(loadWaiters.values)
        loadWaiters.removeAll()
        lock.unlock()
        for waiter in waiters { waiter.resume(throwing: Self.connectionError(code)) }
    }

    private func connectionEnded(healthy: Bool, error: Int32) {
        lock.lock()
        inFlight = nil   // its patch (if not abandoned) is still first in the queue: sent again
        if healthy || stopping {
            statusValue = stopping ? .stopped : .connecting
            lock.unlock()
            return
        }
        lock.unlock()
        attemptFailed(error)
    }

    /// Serves one connection until it ends: (healthy: a snapshot came over it, error: why it ended).
    private func serve(_ fd: Int32) -> (healthy: Bool, error: Int32) {
        lock.withLock {
            connections += 1
            statusValue = .subscribed
        }
        let subscribe = ControlFrame(.subscribe, payload: ControlPayload.subscribe(processID: UInt32(bitPattern: getpid()))).encoded()!
        var rc = ControlSocketIO.writeAll(fd, subscribe, stopFD: stopSignal.readFD, deadline: .after(options.ioTimeout))
        if rc != 0 { return (false, rc) }
        var gotSnapshot = false
        while true {
            var fds = [pollfd(fd: fd, events: Int16(POLLIN), revents: 0),
                       pollfd(fd: patchSignal.readFD, events: Int16(POLLIN), revents: 0),
                       pollfd(fd: stopSignal.readFD, events: Int16(POLLIN), revents: 0)]
            if poll(&fds, 3, -1) < 0 {
                if errno == EINTR { continue }
                return (gotSnapshot, errno)
            }
            if fds[2].revents != 0 { return (gotSnapshot, ECANCELED) }
            // The server's frame first: a result read here belongs to the patch in flight now.
            if fds[0].revents != 0 {
                let read = ControlSocketIO.readFrame(fd, stopFD: stopSignal.readFD, deadline: .after(options.ioTimeout))
                guard let frame = read.frame else { return (gotSnapshot, read.error) }
                rc = handle(frame, gotSnapshot: &gotSnapshot)
                if rc != 0 { return (gotSnapshot, rc) }
            }
            if fds[1].revents != 0 {
                patchSignal.drain()
                if gotSnapshot {
                    rc = sendNextPatch(fd)
                    if rc != 0 { return (gotSnapshot, rc) }
                }
            }
        }
    }

    /// 0, or the errno that ends the connection (EILSEQ: the server broke the protocol).
    private func handle(_ frame: ControlFrame, gotSnapshot: inout Bool) -> Int32 {
        switch frame.type {
        case .configSnapshot:
            guard frame.generation.epoch != 0, frame.generation.revision != 0, !frame.payload.isEmpty,
                  let config = try? JSONValue.parse(Data(frame.payload)), config.isObject else { return EILSEQ }
            let first = !gotSnapshot
            gotSnapshot = true
            receive(Snapshot(generation: frame.generation, config: config), first: first)
            return 0
        case .mutationResult:
            guard let result = ControlMutationResult.decode(frame.payload) else { return EILSEQ }
            return receive(result, generation: frame.generation) ? 0 : EILSEQ
        default:
            return 0  // pong, or a type of a newer server: ignored (as ControlClient does)
        }
    }

    private static func satisfies(_ generation: ControlGeneration, _ target: ControlGeneration) -> Bool {
        generation.epoch != target.epoch || generation.revision >= target.revision
    }

    private func receive(_ snapshot: Snapshot, first: Bool) {
        lock.lock()
        statusValue = .live
        if first, !queue.isEmpty { patchSignal.signal() }
        if let current = latest, current.generation.epoch == snapshot.generation.epoch,
           snapshot.generation.revision <= current.generation.revision {
            lock.unlock()   // not newer: ignored
            return
        }
        latest = snapshot
        var ready: [Patch] = []
        awaiting.removeAll { patch in
            guard let target = patch.target, Self.satisfies(snapshot.generation, target) else { return false }
            ready.append(patch)
            return true
        }
        if queue.isEmpty && awaiting.isEmpty && ready.isEmpty {
            for stream in streams.values { stream.yield(snapshot.config) }
            suppressed = false
        } else if !(queue.isEmpty && awaiting.isEmpty) {
            suppressed = true   // a patch is outstanding: its reply will carry this or a newer one
        } else {
            suppressed = false  // the reply carries this one
        }
        let waiters = Array(loadWaiters.values)
        loadWaiters.removeAll()
        lock.unlock()
        for patch in ready {
            patch.timer?.cancel()
            patch.continuation.resume(returning: snapshot.config)
        }
        for waiter in waiters { waiter.resume(returning: snapshot.config) }
    }

    /// False when the result answers no patch (a broken server: the connection ends).
    private func receive(_ result: ControlMutationResult, generation: ControlGeneration) -> Bool {
        lock.lock()
        guard let flight = inFlight else { lock.unlock(); return false }
        inFlight = nil
        if !queue.isEmpty { patchSignal.signal() }
        if flight.abandoned {
            lock.unlock()   // its caller gave up: the result is dropped
            return true
        }
        guard let index = queue.firstIndex(where: { $0.id == flight.id }) else { lock.unlock(); return false }
        var patch = queue.remove(at: index)
        if result.succeeded != 0 {
            if let latest, Self.satisfies(latest.generation, generation) {
                let config = latest.config
                if queue.isEmpty && awaiting.isEmpty { suppressed = false }
                lock.unlock()
                patch.timer?.cancel()
                patch.continuation.resume(returning: config)
                return true
            }
            patch.target = generation
            awaiting.append(patch)
            lock.unlock()
            return true
        }
        _ = releaseSuppressedLocked()
        lock.unlock()
        patch.timer?.cancel()
        let code = Int32(truncatingIfNeeded: result.errorCode)
        patch.continuation.resume(throwing: code == 0 ? SettingsError.rejected : SettingsError.serverError(code))
        return true
    }

    private func sendNextPatch(_ fd: Int32) -> Int32 {
        lock.lock()
        guard inFlight == nil, !queue.isEmpty else { lock.unlock(); return 0 }
        inFlight = (queue[0].id, false)
        queue[0].sent = true
        let packet = queue[0].packet
        lock.unlock()
        return ControlSocketIO.writeAll(fd, packet, stopFD: stopSignal.readFD, deadline: .after(options.ioTimeout))
    }
}

/// Where the settings program finds the input method's socket.
enum ControlChannelConfig {
    /// The Info.plist key with the channel ("dev", "release": CHANNEL of mac/package/product.env).
    static let infoKey = "ZhiyiControlChannel"

    /// `--control-socket <path>` (tests), else `--channel <name>`, else the Info.plist key. nil when
    /// none is given or the one given is not valid (the window then says the input method is not
    /// reachable; it never guesses a channel).
    static func socketPath(arguments: [String], infoDictionary: [String: Any]?,
                           temporaryDirectory: String? = ControlSocketPath.userTemporaryDirectory()) -> String? {
        if let flag = arguments.firstIndex(of: "--control-socket") {
            guard flag + 1 < arguments.count else { return nil }
            let path = arguments[flag + 1]
            return ControlSocketPath.split(path).error == 0 ? path : nil
        }
        let channel: String?
        if let flag = arguments.firstIndex(of: "--channel") {
            channel = flag + 1 < arguments.count ? arguments[flag + 1] : nil
        } else {
            channel = infoDictionary?[infoKey] as? String
        }
        guard let channel, let temporaryDirectory else { return nil }
        return ControlSocketPath.path(channel: channel, temporaryDirectory: temporaryDirectory)
    }
}
