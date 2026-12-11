// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// SocketBackend against FakeControlServer: real sockets, the server's bytes written by the test.
// Waits have deadlines of seconds and check lower bounds of time only where a timeout is the
// point (a loaded machine makes waits longer, never shorter).

import Darwin
import Foundation

/// The values a stream handed over, collected on the main actor.
@MainActor
final class Collected {
    var values: [JSONValue] = []
    var finished = false
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<JSONValue>) {
        task = Task { @MainActor [weak self] in
            for await value in stream { self?.values.append(value) }
            self?.finished = true
        }
    }

    func cancel() { task?.cancel() }
}

@MainActor
final class OutcomeBox<T: Sendable> {
    var result: Result<T, Error>?
}

@MainActor
struct SocketSession {
    let directory: String
    let server: FakeControlServer
    let backend: SocketBackend
    let peer: FakePeer

    func end() {
        backend.stop()
        peer.close()
        server.shutdownListener()
        removeSocketDirectory(directory)
    }
}

@MainActor
enum SocketTest {
    static let configA = #"{"theme":"moon_light","engine":{"page_size":5}}"#

    static func options(_ edit: (inout SocketBackendOptions) -> Void = { _ in }) -> SocketBackendOptions {
        var options = SocketBackendOptions()
        options.loadTimeout = 5
        options.connectTimeout = 3
        options.patchTimeout = 6
        options.requestTimeout = 5
        options.ioTimeout = 3
        options.reconnectMin = 0.02
        options.reconnectMax = 0.1
        edit(&options)
        return options
    }

    /// A backend connected to a fake server that sent `config` as (epoch, revision).
    static func live(_ config: String = configA, epoch: UInt64 = 7, revision: UInt64 = 1,
                     options: SocketBackendOptions = options()) async -> SocketSession? {
        let directory = makeSocketDirectory()
        guard let server = FakeControlServer(directory: directory) else {
            TestKit.fail("no fake server in \(directory)")
            return nil
        }
        let backend = SocketBackend(socketPath: server.path, options: options)
        backend.start()
        guard let peer = await server.accept() else {
            TestKit.fail("the backend did not connect")
            backend.stop()
            return nil
        }
        let session = SocketSession(directory: directory, server: server, backend: backend, peer: peer)
        guard await peer.expectSubscribe() else {
            TestKit.fail("the first frame is not a subscription")
            session.end()
            return nil
        }
        await peer.write(TestFrame.snapshot(config, epoch: epoch, revision: revision))
        guard await eventually({ backend.latestGeneration == ControlGeneration(epoch: epoch, revision: revision) }) else {
            TestKit.fail("the first snapshot was not taken")
            session.end()
            return nil
        }
        return session
    }

    static func json(_ text: String) -> JSONValue { try! JSONValue.parse(text) }

    /// How `task` ended, or nil when it did not end within `seconds` (a call that never returns fails
    /// the test instead of hanging the run; the task is left waiting).
    static func outcome<T: Sendable>(of task: Task<T, Error>, within seconds: TimeInterval) async -> Result<T, Error>? {
        let box = OutcomeBox<T>()
        Task { @MainActor in box.result = await task.result }
        _ = await eventually(timeout: seconds) { box.result != nil }
        return box.result
    }

    /// A call that did not end within its deadline.
    struct StillWaiting: Error, CustomStringConvertible {
        let seconds: TimeInterval
        var description: String { "still waiting after \(seconds) s" }
    }

    /// The error `body` threw, nil when it returned, `StillWaiting` when it did not end within
    /// `seconds` (so a call that never returns fails its test instead of hanging the run).
    static func error<T: Sendable>(within seconds: TimeInterval = 20, _ body: @escaping @Sendable () async throws -> T) async -> Error? {
        let task = Task { try await body() }
        switch await outcome(of: task, within: seconds) {
        case .success?: return nil
        case .failure(let error)?: return error
        case nil:
            task.cancel()
            return StillWaiting(seconds: seconds)
        }
    }
}

@MainActor
func registerSocketBackendTests() {
    TestKit.test("socket: subscribes as ControlClient does and loads the first snapshot") {
        let directory = makeSocketDirectory()
        defer { removeSocketDirectory(directory) }
        guard let server = FakeControlServer(directory: directory) else { return TestKit.fail("no server") }
        let backend = SocketBackend(socketPath: server.path, options: SocketTest.options())
        defer { backend.stop() }
        let load = Task { try await backend.loadConfig() }
        guard let peer = await server.accept() else { return TestKit.fail("no connection") }
        defer { peer.close() }
        guard let subscribe = await peer.readFrame() else { return TestKit.fail("no subscription") }
        TestKit.expectEqual(subscribe.type, 1)
        TestKit.expectEqual(subscribe.epoch, 0)
        TestKit.expectEqual(subscribe.revision, 0)
        TestKit.expectEqual(subscribe.payload.count, 8, "the 0.4.0 baseline")
        TestKit.expectEqual(TestFrame.number(subscribe.payload[0..<4]), UInt64(getpid()), "process_id")
        TestKit.expectEqual(TestFrame.number(subscribe.payload[4..<6]), 8, "pointer_size")
        TestKit.expectEqual(TestFrame.number(subscribe.payload[6..<8]), 0, "reserved")
        TestKit.expectEqual(backend.status, .subscribed)
        await peer.write(TestFrame.snapshot(SocketTest.configA, epoch: 7, revision: 1))
        TestKit.expectEqual(try? await load.value, SocketTest.json(SocketTest.configA))
        TestKit.expectEqual(backend.status, .live)
        TestKit.expectEqual(try? await backend.loadConfig(), SocketTest.json(SocketTest.configA), "the kept snapshot")
        TestKit.expectEqual(backend.connectionCount, 1)
    }

    TestKit.test("socket: frames split over many writes, and several in one write, are read whole") {
        guard let s = await SocketTest.live() else { return }
        defer { s.end() }
        let collected = Collected(await s.backend.changes())
        defer { collected.cancel() }
        let config = #"{"theme":"moon_dark","split":"一个一个字节"}"#
        let frame = TestFrame.snapshot(config, epoch: 7, revision: 2)
        await s.peer.writeSlowly(frame, chunk: 1, pause: 0.002)
        TestKit.expect(await eventually { s.backend.latestGeneration?.revision == 2 }, "the byte-by-byte frame")
        TestKit.expectEqual(try? await s.backend.loadConfig(), SocketTest.json(config))
        // Header and payload in separate writes with a pause, then two frames in one write.
        await s.peer.writeSlowly(TestFrame.snapshot(#"{"n":3}"#, epoch: 7, revision: 3), chunk: 28, pause: 0.05)
        await s.peer.write(TestFrame.snapshot(#"{"n":4}"#, epoch: 7, revision: 4) + TestFrame.snapshot(#"{"n":5}"#, epoch: 7, revision: 5))
        TestKit.expect(await eventually { s.backend.latestGeneration?.revision == 5 })
        TestKit.expect(await eventually { collected.values.count == 5 })
        TestKit.expectEqual(collected.values, [SocketTest.configA, config, #"{"n":3}"#, #"{"n":4}"#, #"{"n":5}"#].map(SocketTest.json),
                            "a new stream starts with the latest snapshot, then each one in order")
        TestKit.expectEqual(s.backend.connectionCount, 1, "nothing broke the connection")
    }

    TestKit.test("socket: a frame with the wrong magic ends the connection; the backend connects again") {
        guard let s = await SocketTest.live() else { return }
        defer { s.end() }
        await s.peer.write(TestFrame.bytes(type: 2, epoch: 7, revision: 2, payload: Array("{}".utf8), magic: 0x4343_4646))
        TestKit.expect(await s.peer.closedByClient(within: 3) != nil, "the client hung up")
        guard let again = await s.server.accept() else { return TestKit.fail("no new connection") }
        defer { again.close() }
        TestKit.expect(await again.expectSubscribe())
        TestKit.expectEqual(s.backend.latestGeneration, ControlGeneration(epoch: 7, revision: 1), "the bad frame changed nothing")
        await again.write(TestFrame.snapshot(#"{"after":1}"#, epoch: 7, revision: 2))
        TestKit.expect(await eventually { s.backend.latestGeneration?.revision == 2 })
        TestKit.expectEqual(s.backend.status, .live)
    }

    TestKit.test("socket: garbage before the first snapshot fails the load as a protocol error") {
        let directory = makeSocketDirectory()
        defer { removeSocketDirectory(directory) }
        guard let server = FakeControlServer(directory: directory) else { return TestKit.fail("no server") }
        let backend = SocketBackend(socketPath: server.path, options: SocketTest.options { $0.reconnectMin = 1; $0.reconnectMax = 1 })
        defer { backend.stop() }
        let load = Task { try await backend.loadConfig() }
        guard let peer = await server.accept() else { return TestKit.fail("no connection") }
        defer { peer.close() }
        TestKit.expect(await peer.expectSubscribe())
        // The load must be waiting before the garbage ends the connection: a load that comes after
        // the failure asks for a new attempt ("Try again"), which this test does not answer.
        TestKit.expect(await eventually { backend.waitingLoadCount == 1 }, "the load waits")
        await peer.write([UInt8](repeating: 0x41, count: 28))
        let error = await SocketTest.error(within: 5) { try await load.value }
        if case .malformedReply = error as? SettingsError {} else { TestKit.fail("got \(String(describing: error))") }
        TestKit.expectEqual(backend.status, .unavailable(EILSEQ))
    }

    TestKit.test("socket: a header announcing more than 64 KiB is refused before any payload is awaited") {
        guard let s = await SocketTest.live(options: SocketTest.options { $0.ioTimeout = 30 }) else { return }
        defer { s.end() }
        await s.peer.write(TestFrame.bytes(type: 2, epoch: 7, revision: 2, size: 65537))
        let closed = await s.peer.closedByClient(within: 5)
        TestKit.expect(closed != nil, "the client hung up at once instead of waiting for 64 KiB + 1 (io timeout 30 s)")
        TestKit.expectEqual(s.backend.latestGeneration?.revision, 1)
        // Exactly 64 KiB is a frame.
        guard let again = await s.server.accept() else { return TestKit.fail("no new connection") }
        defer { again.close() }
        TestKit.expect(await again.expectSubscribe())
        let prefix = #"{"pad":""#, suffix = #""}"#
        let big = prefix + String(repeating: "x", count: 65536 - prefix.utf8.count - suffix.utf8.count) + suffix
        TestKit.expectEqual(big.utf8.count, 65536)
        await again.write(TestFrame.snapshot(big, epoch: 7, revision: 2))
        TestKit.expect(await eventually { s.backend.latestGeneration?.revision == 2 }, "a 64 KiB snapshot")
    }

    TestKit.test("socket: version 0 is refused, a newer version is read (as parse_control_packet does)") {
        guard let s = await SocketTest.live() else { return }
        defer { s.end() }
        await s.peer.write(TestFrame.bytes(type: 2, epoch: 7, revision: 2, payload: Array(#"{"v":2}"#.utf8), version: 2))
        TestKit.expect(await eventually { s.backend.latestGeneration?.revision == 2 }, "version 2")
        await s.peer.write(TestFrame.bytes(type: 2, epoch: 7, revision: 3, payload: Array(#"{"v":0}"#.utf8), version: 0))
        TestKit.expect(await s.peer.closedByClient(within: 3) != nil, "version 0 ends the connection")
        TestKit.expectEqual(s.backend.latestGeneration?.revision, 2)
    }

    TestKit.test("socket: a snapshot the server cuts off is dropped, and the backend connects again") {
        guard let s = await SocketTest.live() else { return }
        defer { s.end() }
        let frame = TestFrame.snapshot(#"{"cut":"off in the middle"}"#, epoch: 7, revision: 2)
        await s.peer.write(Array(frame.prefix(frame.count - 5)))
        s.peer.close()
        guard let again = await s.server.accept() else { return TestKit.fail("no new connection") }
        defer { again.close() }
        TestKit.expect(await again.expectSubscribe())
        TestKit.expectEqual(s.backend.latestGeneration?.revision, 1, "half a frame is nothing")
        TestKit.expectEqual(try? await s.backend.loadConfig(), SocketTest.json(SocketTest.configA))
    }

    TestKit.test("socket: a frame that does not complete within the io timeout ends the connection") {
        guard let s = await SocketTest.live(options: SocketTest.options { $0.ioTimeout = 0.3 }) else { return }
        defer { s.end() }
        let frame = TestFrame.snapshot(#"{"slow":1}"#, epoch: 7, revision: 2)
        await s.peer.write(Array(frame.prefix(30)))   // the header and 2 bytes; the rest never comes
        guard let closed = await s.peer.closedByClient(within: 5) else { return TestKit.fail("the client waited for ever") }
        TestKit.expect(closed >= 0.25, "not before the io timeout (\(closed) s)")
        TestKit.expectEqual(s.backend.latestGeneration?.revision, 1)
    }

    TestKit.test("socket: a patch goes out after the first snapshot, and returns the snapshot of its result") {
        let directory = makeSocketDirectory()
        defer { removeSocketDirectory(directory) }
        guard let server = FakeControlServer(directory: directory) else { return TestKit.fail("no server") }
        let backend = SocketBackend(socketPath: server.path, options: SocketTest.options())
        defer { backend.stop() }
        backend.start()
        guard let peer = await server.accept() else { return TestKit.fail("no connection") }
        defer { peer.close() }
        TestKit.expect(await peer.expectSubscribe())
        let patch = SocketTest.json(#"{"theme":"moon_dark"}"#)
        let save = Task { try await backend.applyPatch(patch) }
        TestKit.expect(await peer.readFrame(timeout: 0.3) == nil, "no patch before the connection's first snapshot")
        await peer.write(TestFrame.snapshot(SocketTest.configA, epoch: 7, revision: 1))
        guard let sent = await peer.readFrame() else { return TestKit.fail("the patch was not sent") }
        TestKit.expectEqual(sent.type, 4, "kPatchUserConfig")
        TestKit.expectEqual(sent.epoch, 0)
        TestKit.expectEqual(sent.revision, 0)
        TestKit.expectEqual(sent.text, patch.serialized())
        // The result first (as control_server_posix.cc writes it), the snapshot a moment later.
        await peer.write(TestFrame.result(succeeded: true, epoch: 7, revision: 2))
        try? await Task.sleep(nanoseconds: 200_000_000)
        let normalised = #"{"theme":"moon_dark","engine":{"page_size":5},"normalised":true}"#
        await peer.write(TestFrame.snapshot(normalised, epoch: 7, revision: 2))
        TestKit.expectEqual(try? await save.value, SocketTest.json(normalised), "the configuration after the patch, as the server has it")
    }

    TestKit.test("socket: a patch whose result says no throws the server's code") {
        guard let s = await SocketTest.live() else { return }
        defer { s.end() }
        for (code, expected) in [(UInt32(EADDRINUSE), SettingsError.serverError(EADDRINUSE)), (0, .rejected), (UInt32(EILSEQ), .serverError(EILSEQ))] {
            let save = Task { try await s.backend.applyPatch(SocketTest.json(#"{"a":1}"#)) }
            guard await s.peer.readFrame() != nil else { return TestKit.fail("no patch") }
            await s.peer.write(TestFrame.result(succeeded: false, code: code, epoch: 7, revision: 1))
            TestKit.expectEqual(await SocketTest.error { try await save.value } as? SettingsError, expected)
        }
        TestKit.expectEqual(ErrorMessages.message(for: .serverError(EADDRINUSE)).key, "error.hotkey_taken")
        TestKit.expectEqual(s.backend.connectionCount, 1)
    }

    TestKit.test("socket: a result when no patch is in flight ends the connection") {
        guard let s = await SocketTest.live() else { return }
        defer { s.end() }
        await s.peer.write(TestFrame.result(succeeded: true, epoch: 7, revision: 2))
        TestKit.expect(await s.peer.closedByClient(within: 3) != nil, "a server that answers what was not asked is broken")
        guard let again = await s.server.accept() else { return TestKit.fail("no new connection") }
        again.close()
    }

    TestKit.test("socket: within one server older snapshots are ignored; a new server's are taken") {
        guard let s = await SocketTest.live(#"{"n":1}"#, epoch: 7, revision: 5) else { return }
        defer { s.end() }
        let collected = Collected(await s.backend.changes())
        defer { collected.cancel() }
        await s.peer.write(TestFrame.snapshot(#"{"n":"older"}"#, epoch: 7, revision: 3))
        await s.peer.write(TestFrame.snapshot(#"{"n":"same revision"}"#, epoch: 7, revision: 5))
        await s.peer.write(TestFrame.snapshot(#"{"n":"newer"}"#, epoch: 7, revision: 6))
        TestKit.expect(await eventually { s.backend.latestGeneration?.revision == 6 })
        TestKit.expect(await eventually { collected.values.count >= 2 })
        try? await Task.sleep(nanoseconds: 50_000_000)   // a wrongly yielded older one would be here by now
        TestKit.expectEqual(collected.values, [#"{"n":1}"#, #"{"n":"newer"}"#].map(SocketTest.json))
        await s.peer.write(TestFrame.snapshot(#"{"n":"restarted"}"#, epoch: 9, revision: 1))
        TestKit.expect(await eventually { s.backend.latestGeneration == ControlGeneration(epoch: 9, revision: 1) },
                       "another epoch replaces the snapshot even with a lower revision")
        TestKit.expectEqual(try? await s.backend.loadConfig(), SocketTest.json(#"{"n":"restarted"}"#))
        TestKit.expect(await eventually { collected.values.count == 3 })
        // Invalid snapshots end the connection: generation 0, empty payload, not a JSON object.
        let invalid = [TestFrame.snapshot("{}", epoch: 0, revision: 2), TestFrame.snapshot("{}", epoch: 9, revision: 0),
                       TestFrame.bytes(type: 2, epoch: 9, revision: 2), TestFrame.snapshot("[1]", epoch: 9, revision: 2),
                       TestFrame.snapshot("{not json", epoch: 9, revision: 2)]
        for (index, bad) in invalid.enumerated() {
            var peer = s.peer
            if index > 0 {
                guard let next = await s.server.accept() else { return TestKit.fail("no connection") }
                TestKit.expect(await next.expectSubscribe())
                peer = next
            }
            await peer.write(bad)
            TestKit.expect(await peer.closedByClient(within: 3) != nil, "invalid snapshot \(index)")
            if index > 0 { peer.close() }
        }
        TestKit.expectEqual(s.backend.latestGeneration, ControlGeneration(epoch: 9, revision: 1))
    }

    TestKit.test("socket: a patch that gets no answer times out; its late result is not taken for the next patch") {
        let options = SocketTest.options { $0.connectTimeout = 0.2; $0.patchTimeout = 1.2 }
        guard let s = await SocketTest.live(options: options) else { return }
        defer { s.end() }
        let started = Date()
        let first = Task { try await s.backend.applyPatch(SocketTest.json(#"{"first":1}"#)) }
        guard let firstSent = await s.peer.readFrame() else { return TestKit.fail("no first patch") }
        TestKit.expectEqual(await SocketTest.error { try await first.value } as? SettingsError, .timedOut)
        TestKit.expect(Date().timeIntervalSince(started) >= 1.15, "not before patchTimeout")
        let second = Task { try await s.backend.applyPatch(SocketTest.json(#"{"second":2}"#)) }
        TestKit.expect(await s.peer.readFrame(timeout: 0.3) == nil, "the next patch waits for the result of the one on the wire")
        await s.peer.write(TestFrame.result(succeeded: true, epoch: 7, revision: 2) + TestFrame.snapshot(#"{"first":1}"#, epoch: 7, revision: 2))
        guard let secondSent = await s.peer.readFrame() else { return TestKit.fail("no second patch") }
        TestKit.expect(firstSent.text.contains("first") && secondSent.text.contains("second"))
        await s.peer.write(TestFrame.result(succeeded: false, code: UInt32(EBUSY), epoch: 7, revision: 2))
        TestKit.expectEqual(await SocketTest.error { try await second.value } as? SettingsError, .serverError(EBUSY),
                            "the second patch gets its own result")
        TestKit.expectEqual(s.backend.connectionCount, 1)
    }

    TestKit.test("socket: a cancelled patch ends at once; its late result is dropped") {
        guard let s = await SocketTest.live() else { return }
        defer { s.end() }
        let cancelled = Task { try await s.backend.applyPatch(SocketTest.json(#"{"cancelled":1}"#)) }
        guard await s.peer.readFrame() != nil else { return TestKit.fail("no patch") }
        cancelled.cancel()
        switch await SocketTest.outcome(of: cancelled, within: 3) {
        case .failure(let error)?: TestKit.expect(error is CancellationError, "\(error)")
        case .success?: TestKit.fail("a cancelled patch returned")
        case nil: TestKit.fail("a cancelled patch still waits")
        }
        let next = Task { try await s.backend.applyPatch(SocketTest.json(#"{"next":1}"#)) }
        await s.peer.write(TestFrame.result(succeeded: true, epoch: 7, revision: 2) + TestFrame.snapshot(#"{"cancelled":1}"#, epoch: 7, revision: 2))
        guard let sent = await s.peer.readFrame() else { return TestKit.fail("the next patch was not sent") }
        TestKit.expectEqual(sent.text, #"{"next":1}"#)
        await s.peer.write(TestFrame.result(succeeded: false, code: UInt32(EINVAL), epoch: 7, revision: 2))
        TestKit.expectEqual(await SocketTest.error { try await next.value } as? SettingsError, .serverError(EINVAL))
    }

    TestKit.test("socket: a result without its snapshot is not an answer: the patch waits, then times out") {
        let options = SocketTest.options { $0.connectTimeout = 0.2; $0.patchTimeout = 0.8 }
        guard let s = await SocketTest.live(options: options) else { return }
        defer { s.end() }
        let save = Task { try await s.backend.applyPatch(SocketTest.json(#"{"a":1}"#)) }
        guard await s.peer.readFrame() != nil else { return TestKit.fail("no patch") }
        await s.peer.write(TestFrame.result(succeeded: true, epoch: 7, revision: 2))
        TestKit.expectEqual(await SocketTest.error { try await save.value } as? SettingsError, .timedOut,
                            "revision 1 is not the configuration after the patch")
    }

    TestKit.test("socket: a patch whose connection ended before the result is sent again on the next one") {
        guard let s = await SocketTest.live() else { return }
        defer { s.end() }
        let patch = SocketTest.json(#"{"again":true}"#)
        let save = Task { try await s.backend.applyPatch(patch) }
        guard let sent = await s.peer.readFrame() else { return TestKit.fail("no patch") }
        s.peer.close()
        guard let again = await s.server.accept() else { return TestKit.fail("no new connection") }
        defer { again.close() }
        TestKit.expect(await again.expectSubscribe())
        await again.write(TestFrame.snapshot(SocketTest.configA, epoch: 7, revision: 1))
        guard let resent = await again.readFrame() else { return TestKit.fail("the patch was not sent again") }
        TestKit.expectEqual(resent, sent)
        await again.write(TestFrame.result(succeeded: true, epoch: 7, revision: 2) + TestFrame.snapshot(#"{"again":true}"#, epoch: 7, revision: 2))
        TestKit.expectEqual(try? await save.value, patch)
    }

    TestKit.test("socket: when the input method restarts the backend connects to the new one") {
        guard let s = await SocketTest.live() else { return }
        defer { s.end() }
        let collected = Collected(await s.backend.changes())
        defer { collected.cancel() }
        s.server.shutdownListener()   // the input method quits: its socket goes
        s.peer.close()
        TestKit.expect(await eventually { if case .unavailable = s.backend.status { true } else { false } },
                       "nobody listens now (\(s.backend.status))")
        let saveWhileDown = Task { try await s.backend.applyPatch(SocketTest.json(#"{"queued":1}"#)) }
        guard let restarted = FakeControlServer(directory: s.directory) else { return TestKit.fail("no second server") }
        defer { restarted.shutdownListener() }
        guard let peer = await restarted.accept() else { return TestKit.fail("the backend did not come back") }
        defer { peer.close() }
        TestKit.expect(await peer.expectSubscribe())
        await peer.write(TestFrame.snapshot(#"{"server":2}"#, epoch: 11, revision: 1))
        guard let queued = await peer.readFrame() else { return TestKit.fail("the patch made while it was down was not sent") }
        TestKit.expectEqual(queued.text, #"{"queued":1}"#)
        await peer.write(TestFrame.result(succeeded: true, epoch: 11, revision: 2) + TestFrame.snapshot(#"{"server":2,"queued":1}"#, epoch: 11, revision: 2))
        TestKit.expectEqual(try? await saveWhileDown.value, SocketTest.json(#"{"server":2,"queued":1}"#))
        TestKit.expectEqual(s.backend.latestGeneration, ControlGeneration(epoch: 11, revision: 2))
        TestKit.expect(await eventually { collected.values.first == SocketTest.json(SocketTest.configA) })
        TestKit.expect(!collected.values.contains(SocketTest.json(#"{"server":2}"#)), "held back while the patch was out; the reply carried the newer one")
    }

    TestKit.test("socket: a server that accepts and hangs up gets a pause before every attempt") {
        let directory = makeSocketDirectory()
        defer { removeSocketDirectory(directory) }
        guard let server = FakeControlServer(directory: directory) else { return TestKit.fail("no server") }
        defer { server.shutdownListener() }
        let backend = SocketBackend(socketPath: server.path, options: SocketTest.options { $0.reconnectMin = 0.05; $0.reconnectMax = 0.2 })
        defer { backend.stop() }
        let counting = Task { await server.acceptAndHangUp(for: 1.5) }
        try? await Task.sleep(nanoseconds: 50_000_000)
        backend.start()
        let count = await counting.value
        // Attempts at 0, then pauses of 0.05, 0.1, 0.2, 0.2, ...: at most 9 in 1.5 s (a busy machine
        // makes fewer); a loop without the pause makes thousands.
        TestKit.expect(count >= 2 && count <= 12, "\(count) connections in 1.5 s")
        // The backend still retries: stop it, then count what connected after the window.
        backend.stop()
        let late = await server.acceptAndHangUp(for: 0.2)
        TestKit.expectEqual(backend.connectionCount, count + late)
    }

    TestKit.test("socket: when nothing listens, the load fails at once and a patch after connectTimeout") {
        let directory = makeSocketDirectory()
        defer { removeSocketDirectory(directory) }
        let backend = SocketBackend(socketPath: directory + "/zhiyi-none.sock",
                                    options: SocketTest.options { $0.loadTimeout = 10; $0.connectTimeout = 0.3 })
        defer { backend.stop() }
        func s(_ status: SocketBackendStatus) -> Bool { status == .unavailable(ENOENT) || status == .connecting }
        let started = Date()
        TestKit.expectEqual(await SocketTest.error { try await backend.loadConfig() } as? SettingsError, .serverUnavailable)
        TestKit.expect(Date().timeIntervalSince(started) < 5, "did not wait for loadTimeout (10 s)")
        TestKit.expect(await eventually { s(backend.status) }, "status \(backend.status)")
        let patchStarted = Date()
        TestKit.expectEqual(await SocketTest.error { try await backend.applyPatch(SocketTest.json(#"{"a":1}"#)) } as? SettingsError,
                            .serverUnavailable)
        let waited = Date().timeIntervalSince(patchStarted)
        TestKit.expect(waited >= 0.25 && waited < 5, "a patch waits connectTimeout for the input method (\(waited) s)")

        // Between two attempts (a long pause here) a load fails at once too: it does not wait for
        // the next attempt.
        let paused = SocketBackend(socketPath: directory + "/zhiyi-none.sock",
                                   options: SocketTest.options { $0.loadTimeout = 10; $0.reconnectMin = 8; $0.reconnectMax = 8 })
        defer { paused.stop() }
        paused.start()
        TestKit.expect(await eventually { paused.status == .unavailable(ENOENT) }, "status \(paused.status)")
        let pausedAt = Date()
        TestKit.expectEqual(await SocketTest.error { try await paused.loadConfig() } as? SettingsError, .serverUnavailable)
        TestKit.expect(Date().timeIntervalSince(pausedAt) < 4, "failed at once, not at the next attempt 8 s later")
        TestKit.expectEqual(paused.connectionCount, 0)
    }

    TestKit.test("socket: a folder that is not the user's, a link, or a peer of another user is refused") {
        let base = makeSocketDirectory()
        defer { removeSocketDirectory(base) }
        // A server in a folder open to others: the client must not connect at all.
        let open = base + "/o"
        mkdir(open, 0o755)
        chmod(open, 0o755)
        guard let openServer = FakeControlServer(directory: open) else { return TestKit.fail("no server") }
        defer { openServer.shutdownListener() }
        let refused = SocketBackend(socketPath: openServer.path, options: SocketTest.options())
        TestKit.expectEqual(await SocketTest.error(within: 5) { try await refused.loadConfig() } as? SettingsError, .errno(EACCES))
        TestKit.expect(await openServer.noConnection(within: 0.3), "nothing connected through a folder others can write to")
        refused.stop()
        // A link to a good folder.
        let good = base + "/g"
        mkdir(good, 0o700)
        guard let goodServer = FakeControlServer(directory: good) else { return TestKit.fail("no server") }
        defer { goodServer.shutdownListener() }
        symlink(good, base + "/l")
        let linked = SocketBackend(socketPath: base + "/l/zhiyi-t.sock", options: SocketTest.options())
        TestKit.expectEqual(await SocketTest.error(within: 5) { try await linked.loadConfig() } as? SettingsError, .errno(ELOOP))
        linked.stop()
        // The folder of another user (simulated).
        let otherFolder = SocketBackend(socketPath: goodServer.path, options: SocketTest.options { $0.directoryUID = geteuid() + 1 })
        TestKit.expectEqual(await SocketTest.error(within: 5) { try await otherFolder.loadConfig() } as? SettingsError, .errno(EACCES))
        otherFolder.stop()
        TestKit.expect(await goodServer.noConnection(within: 0.3))
        // A request checks both too: the folder before connecting, the peer after.
        let folderRequest = await SocketTest.error {
            try await SocketBackend(socketPath: goodServer.path, options: SocketTest.options { $0.directoryUID = geteuid() + 1 })
                .request(.lexicon, payload: Array("{}".utf8))
        }
        TestKit.expectEqual(folderRequest as? SettingsError, .errno(EACCES), "a request checks the folder")
        TestKit.expect(await goodServer.noConnection(within: 0.3), "and does not connect through a folder of another user")
        let peerRequest = Task {
            try await SocketBackend(socketPath: goodServer.path, options: SocketTest.options { $0.peerUID = geteuid() + 1 })
                .request(.lexicon, payload: Array("{}".utf8))
        }
        guard let requestPeer = await goodServer.accept() else { return TestKit.fail("the request did not connect to check the peer") }
        defer { requestPeer.close() }
        TestKit.expect(await requestPeer.closedByClient(within: 3) != nil, "closed without a request")
        TestKit.expectEqual(await SocketTest.error { try await peerRequest.value } as? SettingsError, .errno(EACCES),
                            "a request checks the peer too")
        // The peer of another user (simulated): connected, then dropped without a word. Last: the
        // backend's thread may connect again before stop() (a connection nobody accepts).
        let otherPeer = SocketBackend(socketPath: goodServer.path, options: SocketTest.options { $0.peerUID = geteuid() + 1 })
        let load = Task { try await otherPeer.loadConfig() }
        guard let peer = await goodServer.accept() else { return TestKit.fail("no connection") }
        defer { peer.close() }
        TestKit.expect(await peer.closedByClient(within: 3) != nil, "closed without subscribing")
        TestKit.expectEqual(await SocketTest.error(within: 5) { try await load.value } as? SettingsError, .errno(EACCES))
        otherPeer.stop()
    }

    TestKit.test("socket: a request is one connection: its answer, a wrong answer, none, a hang-up, nobody, a cancel") {
        let directory = makeSocketDirectory()
        defer { removeSocketDirectory(directory) }
        guard let server = FakeControlServer(directory: directory) else { return TestKit.fail("no server") }
        defer { server.shutdownListener() }
        let backend = SocketBackend(socketPath: server.path, options: SocketTest.options { $0.connectTimeout = 0.3 })
        defer { backend.stop() }
        let request = Array(#"{"operation":"query"}"#.utf8)

        let answered = Task { try await backend.request(.wordList, payload: request) }
        guard let peer = await server.accept() else { return TestKit.fail("no connection") }
        let frame = await peer.readFrame()
        TestKit.expectEqual(frame?.type, 12, "kWordListRequest")
        TestKit.expectEqual(frame?.payload, request)
        TestKit.expectEqual(frame?.epoch, 0)
        await peer.write(TestFrame.bytes(type: 13, payload: Array(#"{"ok":1}"#.utf8)))
        TestKit.expectEqual(try? await answered.value, Array(#"{"ok":1}"#.utf8))
        TestKit.expect(await peer.closedByClient(within: 3) != nil, "one request, one connection")
        peer.close()
        TestKit.expectEqual(backend.connectionCount, 0, "a request does not start the subscription")

        let wrong = Task { try await backend.request(.lexicon, payload: request) }
        guard let peer2 = await server.accept() else { return TestKit.fail("no connection") }
        TestKit.expectEqual(await peer2.readFrame()?.type, 8)
        await peer2.write(TestFrame.bytes(type: 13, payload: Array("{}".utf8)))
        if case .malformedReply = await SocketTest.error({ try await wrong.value }) as? SettingsError {} else {
            TestKit.fail("an answer of another type")
        }
        peer2.close()

        let started = Date()
        let silent = Task { try await backend.request(.userBackup, payload: request, timeout: 0.3) }
        guard let peer3 = await server.accept() else { return TestKit.fail("no connection") }
        TestKit.expectEqual(await peer3.readFrame()?.type, 10)
        TestKit.expectEqual(await SocketTest.error { try await silent.value } as? SettingsError, .timedOut)
        TestKit.expect(Date().timeIntervalSince(started) >= 0.25, "not before its timeout")
        peer3.close()

        let hungUp = Task { try await backend.request(.lexicon, payload: request) }
        guard let peer4 = await server.accept() else { return TestKit.fail("no connection") }
        _ = await peer4.readFrame()
        peer4.close()
        TestKit.expectEqual(await SocketTest.error { try await hungUp.value } as? SettingsError, .errno(ECONNRESET))

        let cancelled = Task { try await backend.request(.lexicon, payload: request, timeout: 30) }
        guard let peer5 = await server.accept() else { return TestKit.fail("no connection") }
        _ = await peer5.readFrame()
        let cancelAt = Date()
        cancelled.cancel()
        TestKit.expect(await SocketTest.error { try await cancelled.value } is CancellationError)
        TestKit.expect(Date().timeIntervalSince(cancelAt) < 3, "a cancel ends the wait")
        peer5.close()

        TestKit.expectEqual(await SocketTest.error { try await backend.request(.lexicon, payload: [UInt8](repeating: 0x20, count: 65537)) }
                                as? SettingsError, .serverError(EOVERFLOW))
        TestKit.expect(await server.noConnection(within: 0.1), "too large: nothing sent")

        server.shutdownListener()
        let nobodyAt = Date()
        TestKit.expectEqual(await SocketTest.error { try await backend.request(.lexicon, payload: request) } as? SettingsError,
                            .serverUnavailable)
        TestKit.expect(Date().timeIntervalSince(nobodyAt) >= 0.25, "retried until connectTimeout")
    }

    TestKit.test("socket: clearing learning data asks the lexicon to clear both kinds; a failure says why") {
        let directory = makeSocketDirectory()
        defer { removeSocketDirectory(directory) }
        guard let server = FakeControlServer(directory: directory) else { return TestKit.fail("no server") }
        defer { server.shutdownListener() }
        let backend = SocketBackend(socketPath: server.path, options: SocketTest.options())
        defer { backend.stop() }
        let clear = Task { try await backend.perform(.clearLearningData) }
        var kinds: [String] = []
        for _ in 0..<2 {
            guard let peer = await server.accept(), let frame = await peer.readFrame() else { return TestKit.fail("no request") }
            TestKit.expectEqual(frame.type, 8)
            let request = try? JSONValue.parse(Data(frame.payload))
            TestKit.expectEqual(request?.value(at: ["operation"]), .string("clear"))
            TestKit.expectEqual(request?.value(at: ["resource"]), .string("candidate_preference"))
            kinds.append(request?.value(at: ["kind"])?.stringValue ?? "?")
            await peer.write(TestFrame.bytes(type: 9, payload: Array(#"{"operation":"clear","succeeded":true,"error_code":0}"#.utf8)))
            peer.close()
        }
        TestKit.expect(await SocketTest.error { try await clear.value } == nil)
        TestKit.expectEqual(kinds, ["pinyin", "wubi"])
        let failing = Task { try await backend.perform(.clearLearningData) }
        guard let peer = await server.accept(), await peer.readFrame() != nil else { return TestKit.fail("no request") }
        await peer.write(TestFrame.bytes(type: 9, payload: Array(#"{"operation":"clear","succeeded":false,"error_code":28}"#.utf8)))
        TestKit.expectEqual(await SocketTest.error { try await failing.value } as? SettingsError, .serverError(ENOSPC))
        TestKit.expect(await server.noConnection(within: 0.2), "the second kind is not asked after the first failed")
        peer.close()
    }

    TestKit.test("socket: snapshots during a patch are carried by its reply; a failed patch hands them over") {
        guard let s = await SocketTest.live() else { return }
        defer { s.end() }
        let collected = Collected(await s.backend.changes())
        defer { collected.cancel() }
        TestKit.expect(await eventually { collected.values.count == 1 }, "the stream starts with the latest snapshot")
        let failing = Task { try await s.backend.applyPatch(SocketTest.json(#"{"p":1}"#)) }
        guard await s.peer.readFrame() != nil else { return TestKit.fail("no patch") }
        await s.peer.write(TestFrame.snapshot(#"{"outside":1}"#, epoch: 7, revision: 2))
        TestKit.expect(await eventually { s.backend.latestGeneration?.revision == 2 })
        try? await Task.sleep(nanoseconds: 100_000_000)
        TestKit.expectEqual(collected.values.count, 1, "held back while the patch is out")
        await s.peer.write(TestFrame.result(succeeded: false, code: UInt32(EBUSY), epoch: 7, revision: 2))
        _ = await SocketTest.error { try await failing.value }
        TestKit.expect(await eventually { collected.values.count == 2 }, "handed over when the patch failed")
        TestKit.expectEqual(collected.values.last, SocketTest.json(#"{"outside":1}"#))

        let saving = Task { try await s.backend.applyPatch(SocketTest.json(#"{"q":1}"#)) }
        guard await s.peer.readFrame() != nil else { return TestKit.fail("no patch") }
        await s.peer.write(TestFrame.snapshot(#"{"outside":2}"#, epoch: 7, revision: 3))
        await s.peer.write(TestFrame.result(succeeded: true, epoch: 7, revision: 4))
        await s.peer.write(TestFrame.snapshot(#"{"outside":2,"q":1}"#, epoch: 7, revision: 4))
        TestKit.expectEqual(try? await saving.value, SocketTest.json(#"{"outside":2,"q":1}"#))
        try? await Task.sleep(nanoseconds: 100_000_000)
        TestKit.expectEqual(collected.values.count, 2, "the reply carried them")
        await s.peer.write(TestFrame.snapshot(#"{"outside":3}"#, epoch: 7, revision: 5))
        TestKit.expect(await eventually { collected.values.count == 3 }, "a later outside change is handed over")
    }

    TestKit.test("socket: a patch that times out or is cancelled hands over the snapshots held back for it") {
        let options = SocketTest.options { $0.connectTimeout = 0.2; $0.patchTimeout = 0.8 }
        guard let s = await SocketTest.live(options: options) else { return }
        defer { s.end() }
        let collected = Collected(await s.backend.changes())
        defer { collected.cancel() }
        TestKit.expect(await eventually { collected.values.count == 1 }, "the stream starts with the latest snapshot")

        // Timed out: the server never answers the patch, but changes the configuration meanwhile.
        let silent = Task { try await s.backend.applyPatch(SocketTest.json(#"{"t":1}"#)) }
        guard await s.peer.readFrame() != nil else { return TestKit.fail("no patch") }
        await s.peer.write(TestFrame.snapshot(#"{"outside":1}"#, epoch: 7, revision: 2))
        TestKit.expect(await eventually { s.backend.latestGeneration?.revision == 2 })
        TestKit.expectEqual(collected.values.count, 1, "held back while the patch is out")
        TestKit.expectEqual(await SocketTest.error { try await silent.value } as? SettingsError, .timedOut)
        TestKit.expect(await eventually { collected.values.count == 2 }, "handed over when the patch timed out")
        TestKit.expectEqual(collected.values.last, SocketTest.json(#"{"outside":1}"#))

        // Cancelled: the same, ended by the caller. The connection still awaits the timed-out
        // patch's result, so this one waits in the queue; the snapshot arrives while it does.
        let cancelled = Task { try await s.backend.applyPatch(SocketTest.json(#"{"c":1}"#)) }
        try? await Task.sleep(nanoseconds: 50_000_000)
        await s.peer.write(TestFrame.snapshot(#"{"outside":2}"#, epoch: 7, revision: 3))
        TestKit.expect(await eventually { s.backend.latestGeneration?.revision == 3 })
        try? await Task.sleep(nanoseconds: 100_000_000)
        TestKit.expectEqual(collected.values.count, 2, "held back while the second patch is out")
        cancelled.cancel()
        TestKit.expect(await SocketTest.error { try await cancelled.value } is CancellationError)
        TestKit.expect(await eventually { collected.values.count == 3 }, "handed over when the patch was cancelled")
        TestKit.expectEqual(collected.values.last, SocketTest.json(#"{"outside":2}"#))
    }

    TestKit.test("socket: stop() fails what waits, finishes the streams, hangs up and leaks no descriptor") {
        let directory = makeSocketDirectory()
        defer { removeSocketDirectory(directory) }
        guard let server = FakeControlServer(directory: directory) else { return TestKit.fail("no server") }
        defer { server.shutdownListener() }
        let before = openDescriptorCount()
        do {
            let backend = SocketBackend(socketPath: server.path, options: SocketTest.options())
            backend.start()
            guard let peer = await server.accept() else { return TestKit.fail("no connection") }
            TestKit.expect(await peer.expectSubscribe())
            await peer.write(TestFrame.snapshot(SocketTest.configA, epoch: 7, revision: 1))
            let collected = Collected(await backend.changes())
            let save = Task { try await backend.applyPatch(SocketTest.json(#"{"a":1}"#)) }
            guard await peer.readFrame() != nil else { return TestKit.fail("no patch") }
            let stopAt = Date()
            backend.stop()
            TestKit.expect(Date().timeIntervalSince(stopAt) < 2, "stop() does not wait for a timeout")
            switch await SocketTest.outcome(of: save, within: 3) {
            case .failure(let error)?: TestKit.expectEqual(error as? SettingsError, .serverUnavailable)
            case .success?: TestKit.fail("the patch succeeded after stop()")
            case nil: TestKit.fail("the patch still waits after stop()")
            }
            TestKit.expect(await eventually { collected.finished }, "the stream finished")
            TestKit.expect(await peer.closedByClient(within: 3) != nil, "hung up")
            TestKit.expectEqual(backend.status, .stopped)
            TestKit.expectEqual(await SocketTest.error { try await backend.loadConfig() } as? SettingsError, .serverUnavailable,
                                "nothing more after stop()")
            backend.start()
            TestKit.expect(await server.noConnection(within: 0.2), "a stopped backend does not start again")
            peer.close()
        }
        TestKit.expect(await eventually { openDescriptorCount() == before }, "descriptors: \(before) before, \(openDescriptorCount()) after")
    }

    TestKit.test("socket: the settings model on the socket: not running, then loaded when the input method comes, then saving") {
        let directory = makeSocketDirectory()
        defer { removeSocketDirectory(directory) }
        let backend = SocketBackend(socketPath: directory + "/zhiyi-t.sock", options: SocketTest.options())
        defer { backend.stop() }
        let clock = ManualScheduler()
        let model = ConfigModel(backend: backend, scheduler: clock)
        let loading = Task { @MainActor in await model.load() }
        guard await eventually(timeout: 10, { model.loadState == .failed(.serverUnavailable) }) else {
            loading.cancel()
            return TestKit.fail("not running: the load did not fail (\(model.loadState))")
        }
        let follower = Task { @MainActor in await model.observeBackend() }
        defer { follower.cancel() }
        guard let server = FakeControlServer(directory: directory) else { return TestKit.fail("no server") }
        defer { server.shutdownListener() }
        guard let peer = await server.accept() else { return TestKit.fail("the backend did not find the input method") }
        defer { peer.close() }
        TestKit.expect(await peer.expectSubscribe())
        let config = ConfigSchema.defaultDocument().serialized()
        await peer.write(TestFrame.snapshot(config, epoch: 3, revision: 1))
        TestKit.expect(await eventually { model.loadState == .ready }, "the window loaded by itself")
        TestKit.expectEqual(model.document, ConfigSchema.defaultDocument())
        TestKit.expect(model.set("theme", .string("moon_dark")))
        clock.advance(by: 2)
        guard let patch = await peer.readFrame() else { return TestKit.fail("the edit was not sent") }
        TestKit.expectEqual(patch.text, #"{"theme":"moon_dark"}"#)
        let saved = ConfigSchema.defaultDocument().setting(["theme"], to: .string("moon_dark"))
        await peer.write(TestFrame.result(succeeded: true, epoch: 3, revision: 2) + TestFrame.snapshot(saved.serialized(), epoch: 3, revision: 2))
        let flushing = Task { () async throws -> Void in await model.flush() }
        guard await SocketTest.outcome(of: flushing, within: 10) != nil else { return TestKit.fail("the save did not end") }
        TestKit.expect(!model.hasUnsavedChanges && !model.isSaving)
        TestKit.expectEqual(model.document, saved)
        TestKit.expect(model.failure == nil)
    }

    TestKit.test("socket: a pong and a message type of a newer server are ignored; the connection stays") {
        guard let s = await SocketTest.live() else { return }
        defer { s.end() }
        await s.peer.write(TestFrame.bytes(type: 7, epoch: 7, revision: 1))   // kPong
        await s.peer.write(TestFrame.bytes(type: 77, epoch: 7, revision: 9, payload: Array(#"{"newer":1}"#.utf8)))
        await s.peer.write(TestFrame.snapshot(#"{"after":1}"#, epoch: 7, revision: 2))
        TestKit.expect(await eventually { s.backend.latestGeneration?.revision == 2 }, "the snapshot after them was taken")
        TestKit.expectEqual(try? await s.backend.loadConfig(), SocketTest.json(#"{"after":1}"#))
        TestKit.expect(await s.peer.closedByClient(within: 0.3) == nil, "the connection stays open")
        TestKit.expectEqual(s.backend.connectionCount, 1)
        TestKit.expectEqual(s.backend.status, .live)
    }

    TestKit.test("socket: a mutation result shorter than 8 bytes ends the connection; the patch goes again") {
        guard let s = await SocketTest.live(options: SocketTest.options { $0.patchTimeout = 20 }) else { return }
        defer { s.end() }
        let save = Task { try await s.backend.applyPatch(SocketTest.json(#"{"short":1}"#)) }
        guard let sent = await s.peer.readFrame() else { return TestKit.fail("no patch") }
        await s.peer.write(TestFrame.bytes(type: 5, epoch: 7, revision: 2, payload: [1, 0, 0, 0, 0, 0, 0]))
        TestKit.expect(await s.peer.closedByClient(within: 3) != nil, "a 7-byte result is a broken server: hung up")
        guard let again = await s.server.accept() else { return TestKit.fail("no new connection") }
        defer { again.close() }
        TestKit.expect(await again.expectSubscribe())
        await again.write(TestFrame.snapshot(SocketTest.configA, epoch: 7, revision: 1))
        TestKit.expectEqual(await again.readFrame(), sent, "the patch whose result was not one is sent again")
        await again.write(TestFrame.result(succeeded: true, epoch: 7, revision: 2) + TestFrame.snapshot(#"{"short":1}"#, epoch: 7, revision: 2))
        switch await SocketTest.outcome(of: save, within: 5) {
        case .success(let value)?: TestKit.expectEqual(value, SocketTest.json(#"{"short":1}"#))
        case .failure(let error)?: TestKit.fail("the patch failed: \(error)")
        case nil: TestKit.fail("the patch still waits")
        }
    }

    TestKit.test("socket: a patch answered 'done' returns with the first snapshot of a restarted input method") {
        // Its own snapshot never came (the input method quit after the result); the new server
        // (another epoch, revision 1) has the configuration from the file the old one wrote.
        guard let s = await SocketTest.live(options: SocketTest.options { $0.patchTimeout = 30 }) else { return }
        defer { s.end() }
        let save = Task { try await s.backend.applyPatch(SocketTest.json(#"{"done":1}"#)) }
        guard await s.peer.readFrame() != nil else { return TestKit.fail("no patch") }
        await s.peer.write(TestFrame.result(succeeded: true, epoch: 7, revision: 5))
        TestKit.expect(await eventually { s.backend.patchesAwaitingSnapshot == 1 }, "the result was taken: waiting for revision 5")
        s.server.shutdownListener()
        s.peer.close()
        guard let restarted = FakeControlServer(directory: s.directory) else { return TestKit.fail("no second server") }
        defer { restarted.shutdownListener() }
        guard let peer = await restarted.accept() else { return TestKit.fail("the backend did not come back") }
        defer { peer.close() }
        TestKit.expect(await peer.expectSubscribe())
        await peer.write(TestFrame.snapshot(#"{"done":1,"server":2}"#, epoch: 9, revision: 1))
        switch await SocketTest.outcome(of: save, within: 5) {
        case .success(let value)?: TestKit.expectEqual(value, SocketTest.json(#"{"done":1,"server":2}"#))
        case .failure(let error)?: TestKit.fail("the patch failed: \(error)")
        case nil: TestKit.fail("revision 1 of another epoch did not answer the patch (it waits for revision 5)")
        }
        TestKit.expect(await peer.readFrame(timeout: 0.3) == nil, "a patch the old server applied is not sent again")
        TestKit.expectEqual(s.backend.patchesAwaitingSnapshot, 0)
    }

    TestKit.test("socket: stop() ends a load that waits for the first snapshot") {
        let directory = makeSocketDirectory()
        defer { removeSocketDirectory(directory) }
        guard let server = FakeControlServer(directory: directory) else { return TestKit.fail("no server") }
        defer { server.shutdownListener() }
        let backend = SocketBackend(socketPath: server.path, options: SocketTest.options { $0.loadTimeout = 30 })
        defer { backend.stop() }
        let load = Task { try await backend.loadConfig() }
        guard let peer = await server.accept() else { return TestKit.fail("no connection") }
        defer { peer.close() }
        TestKit.expect(await peer.expectSubscribe())
        guard await eventually({ backend.waitingLoadCount == 1 }) else { return TestKit.fail("the load is not waiting") }
        backend.stop()
        switch await SocketTest.outcome(of: load, within: 3) {
        case .failure(let error)?: TestKit.expectEqual(error as? SettingsError, .serverUnavailable)
        case .success?: TestKit.fail("the load returned without a snapshot")
        case nil: TestKit.fail("the load still waits after stop() (loadTimeout is 30 s)")
        }
        TestKit.expectEqual(backend.waitingLoadCount, 0)
    }

    TestKit.test("socket: a load on a connection that sends no snapshot times out as such") {
        let directory = makeSocketDirectory()
        defer { removeSocketDirectory(directory) }
        guard let server = FakeControlServer(directory: directory) else { return TestKit.fail("no server") }
        defer { server.shutdownListener() }
        let backend = SocketBackend(socketPath: server.path, options: SocketTest.options { $0.loadTimeout = 0.3 })
        defer { backend.stop() }
        backend.start()
        guard let peer = await server.accept() else { return TestKit.fail("no connection") }
        defer { peer.close() }
        TestKit.expect(await peer.expectSubscribe())
        TestKit.expect(await eventually { backend.status == .subscribed })
        let started = Date()
        TestKit.expectEqual(await SocketTest.error(within: 5) { try await backend.loadConfig() } as? SettingsError, .timedOut,
                            "the input method answered the connection: it is running, but said nothing")
        TestKit.expect(Date().timeIntervalSince(started) >= 0.25, "not before loadTimeout")
        TestKit.expectEqual(backend.connectionCount, 1)
    }

    TestKit.test("socket: when a connection that brought snapshots ends, the backend is connecting, not failed") {
        let options = SocketTest.options { $0.reconnectMin = 6; $0.reconnectMax = 6; $0.connectTimeout = 0.3 }
        guard let s = await SocketTest.live(options: options) else { return }
        defer { s.end() }
        s.server.shutdownListener()
        s.peer.close()
        TestKit.expect(await eventually { s.backend.status != .live }, "the end was seen")
        try? await Task.sleep(nanoseconds: 100_000_000)
        TestKit.expectEqual(s.backend.status, .connecting, "the pause (6 s) before the next attempt: nothing failed yet")
        TestKit.expectEqual(await SocketTest.error(within: 5) { try await s.backend.applyPatch(SocketTest.json(#"{"a":1}"#)) }
                                as? SettingsError, .serverUnavailable, "not the errno of the hang-up")
        TestKit.expectEqual(try? await s.backend.loadConfig(), SocketTest.json(SocketTest.configA), "the kept snapshot")
    }

    TestKit.test("socket: a load while the input method is unreachable attempts at once (Try again); the pause after it stands") {
        let directory = makeSocketDirectory()
        defer { removeSocketDirectory(directory) }
        // 1. A server that accepts and hangs up: the attempts can be counted.
        guard let hangUp = FakeControlServer(directory: directory, name: "zhiyi-h.sock") else { return TestKit.fail("no server") }
        defer { hangUp.shutdownListener() }
        let slow = SocketTest.options { $0.reconnectMin = 8; $0.reconnectMax = 8; $0.loadTimeout = 5 }
        let first = SocketBackend(socketPath: hangUp.path, options: slow)
        defer { first.stop() }
        let counting = Task { await hangUp.acceptAndHangUp(for: 3) }
        first.start()
        TestKit.expect(await eventually { if case .unavailable = first.status { true } else { false } }, "\(first.status)")
        let tryAgainAt = Date()
        let hungUpError = await SocketTest.error(within: 5) { try await first.loadConfig() } as? SettingsError
        // The hang-up is seen by the read (ECONNRESET) or, when it came first, by the subscription's
        // write (EPIPE).
        TestKit.expect(hungUpError == .errno(ECONNRESET) || hungUpError == .errno(EPIPE),
                       "the attempt made for the load ended it: \(String(describing: hungUpError))")
        TestKit.expect(Date().timeIntervalSince(tryAgainAt) < 3, "not at the next attempt 8 s later")
        TestKit.expectEqual(await counting.value, 2, "the first attempt, the one of the load, and no other (the 8 s pause stands)")
        first.stop()

        // 2. The input method was not running, and now it is: "Try again" finds it at once.
        let path = directory + "/zhiyi-t.sock"
        let backend = SocketBackend(socketPath: path, options: slow)
        defer { backend.stop() }
        backend.start()
        TestKit.expect(await eventually { backend.status == .unavailable(ENOENT) }, "\(backend.status)")
        guard let server = FakeControlServer(directory: directory) else { return TestKit.fail("no server") }
        defer { server.shutdownListener() }
        let load = Task { try await backend.loadConfig() }
        guard let peer = await server.accept(timeout: 3) else {
            load.cancel()
            return TestKit.fail("the load did not attempt now (the next attempt is 8 s later)")
        }
        defer { peer.close() }
        TestKit.expect(await peer.expectSubscribe())
        await peer.write(TestFrame.snapshot(SocketTest.configA, epoch: 7, revision: 1))
        switch await SocketTest.outcome(of: load, within: 5) {
        case .success(let value)?: TestKit.expectEqual(value, SocketTest.json(SocketTest.configA))
        case .failure(let error)?: TestKit.fail("the load failed: \(error)")
        case nil: TestKit.fail("the load still waits")
        }
        TestKit.expectEqual(backend.connectionCount, 1)
    }

    TestKit.test("socket: without a socket path a load fails at once") {
        let backend = SocketBackend(socketPath: nil, options: SocketTest.options { $0.loadTimeout = 10 })
        defer { backend.stop() }
        let started = Date()
        TestKit.expectEqual(await SocketTest.error(within: 15) { try await backend.loadConfig() } as? SettingsError, .errno(EINVAL))
        TestKit.expect(Date().timeIntervalSince(started) < 3, "not after loadTimeout (10 s)")
        TestKit.expectEqual(backend.status, .unavailable(EINVAL))
    }

    TestKit.test("socket: a patch whose task was cancelled before it was queued is never sent") {
        guard let s = await SocketTest.live() else { return }
        defer { s.end() }
        let cancelled = Task { () async throws -> JSONValue in
            // Cancelled before applyPatch is called: its cancel handler runs before the patch is queued.
            while !Task.isCancelled { await Task.yield() }
            return try await s.backend.applyPatch(SocketTest.json(#"{"never":1}"#))
        }
        cancelled.cancel()
        switch await SocketTest.outcome(of: cancelled, within: 3) {
        case .failure(let error)?: TestKit.expect(error is CancellationError, "\(error)")
        case .success?: TestKit.fail("a cancelled patch returned")
        case nil: TestKit.fail("a cancelled patch still waits")
        }
        let next = Task { try await s.backend.applyPatch(SocketTest.json(#"{"next":1}"#)) }
        guard let sent = await s.peer.readFrame() else { return TestKit.fail("no patch") }
        TestKit.expectEqual(sent.text, #"{"next":1}"#, "the cancelled patch was not sent")
        await s.peer.write(TestFrame.result(succeeded: true, epoch: 7, revision: 2) + TestFrame.snapshot(#"{"next":1}"#, epoch: 7, revision: 2))
        TestKit.expectEqual(try? await next.value, SocketTest.json(#"{"next":1}"#))
    }
}
