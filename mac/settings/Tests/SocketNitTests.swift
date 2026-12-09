// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Further defences of SocketBackend and the transport: each test here fails when its defence is
// taken out.
//
//   SO_NOSIGPIPE      a write to a peer that has gone is EPIPE, not a SIGPIPE that ends the program
//                     (main.swift sets SIGPIPE to its default action, which ends the process, so the
//                     test run dies when the option is missing)
//   backoff healthy   after a connection that brought a snapshot the pause is back to reconnectMin
//   connect retry     the subscription's connect is one attempt (retry: false): a load fails at once
//                     when nobody listens, not after ioTimeout of retrying
//   suppressed        a snapshot that answered a patch is not handed to the streams again when a
//                     later patch fails

import Darwin
import Foundation

@MainActor
func registerSocketNitTests() {
    TestKit.test("socket nit: a write to a peer that has gone is EPIPE, not SIGPIPE (SO_NOSIGPIPE)") {
        TestKit.expect(signalIsDefault(SIGPIPE), "main.swift sets SIGPIPE to its default action (it ends the process)")
        let directory = makeSocketDirectory()
        defer { removeSocketDirectory(directory) }
        guard let server = FakeControlServer(directory: directory) else { return TestKit.fail("no server") }
        defer { server.shutdownListener() }
        let path = server.path
        let connecting = Task.detached {
            ControlSocketIO.connect(path: path, directoryUID: geteuid(), peerUID: geteuid(), deadline: .after(3), stopFD: -1, retry: true)
        }
        guard let peer = await server.accept() else { return TestKit.fail("no connection") }
        let connected = await connecting.value
        guard connected.error == 0 else { return TestKit.fail("connect: \(connected.error)") }
        defer { close(connected.fd) }
        peer.close()
        // Wait until the client's side has seen the hang-up (end of stream).
        let fd = connected.fd
        let sawEnd = await offMain { () -> Bool in
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&poller, 1, 3000) > 0 else { return false }
            var byte: UInt8 = 0
            return recv(fd, &byte, 1, 0) == 0
        }
        TestKit.expect(sawEnd, "the hang-up was seen")
        for attempt in 0..<3 {
            let rc = await offMain { ControlSocketIO.writeAll(fd, [UInt8](repeating: 7, count: 64), stopFD: -1, deadline: .after(1)) }
            TestKit.expect(rc == EPIPE || rc == ECONNRESET, "write \(attempt + 1) to a closed peer: \(rc)")
        }
    }

    TestKit.test("socket nit: a request whose server hangs up mid-write fails with the errno, the program goes on") {
        let directory = makeSocketDirectory()
        defer { removeSocketDirectory(directory) }
        guard let server = FakeControlServer(directory: directory) else { return TestKit.fail("no server") }
        defer { server.shutdownListener() }
        let backend = SocketBackend(socketPath: server.path, options: SocketTest.options())
        // More than the local socket buffers hold (8 KiB each way): the write must wait for the
        // server, which closes without reading.
        let request = Task { try await backend.request(.lexicon, payload: [UInt8](repeating: 0x20, count: 60_000)) }
        guard let peer = await server.accept() else { return TestKit.fail("no connection") }
        try? await Task.sleep(nanoseconds: 200_000_000)
        peer.close()
        let error = await SocketTest.error { try await request.value } as? SettingsError
        TestKit.expect(error == .errno(EPIPE) || error == .errno(ECONNRESET), "\(String(describing: error))")
    }

    TestKit.test("socket nit: after a connection that brought a snapshot, the pause is back to reconnectMin") {
        let directory = makeSocketDirectory()
        defer { removeSocketDirectory(directory) }
        guard let server = FakeControlServer(directory: directory) else { return TestKit.fail("no server") }
        defer { server.shutdownListener() }
        let backend = SocketBackend(socketPath: server.path, options: SocketTest.options {
            $0.reconnectMin = 0.02
            $0.reconnectMax = 8
        })
        defer { backend.stop() }
        backend.start()
        // Seven attempts accepted and hung up: the pause doubles to 1.28 s, the next would be 2.56 s.
        for attempt in 0..<7 {
            guard let peer = await server.accept(timeout: 10) else { return TestKit.fail("attempt \(attempt + 1) did not come") }
            peer.close()
        }
        guard let peer = await server.accept(timeout: 10) else { return TestKit.fail("the eighth attempt did not come") }
        TestKit.expect(await peer.expectSubscribe())
        await peer.write(TestFrame.snapshot(SocketTest.configA, epoch: 7, revision: 1))
        TestKit.expect(await eventually { backend.status == .live })
        peer.close()
        let closedAt = Date()
        guard let again = await server.accept(timeout: 10) else { return TestKit.fail("no attempt after the good connection") }
        defer { again.close() }
        let gap = Date().timeIntervalSince(closedAt)
        TestKit.expect(gap < 1.0, "the attempt after a connection that brought a snapshot waited \(gap) s (reconnectMin is 0.02 s, the grown pause 2.56 s)")
    }

    TestKit.test("socket nit: the subscription connects once per attempt; only requests retry until their deadline") {
        let directory = makeSocketDirectory()
        defer { removeSocketDirectory(directory) }
        let path = directory + "/zhiyi-nobody.sock"
        let once = Date()
        let single = await offMain {
            ControlSocketIO.connect(path: path, directoryUID: geteuid(), peerUID: geteuid(), deadline: .after(3), stopFD: -1, retry: false)
        }
        TestKit.expectEqual(single.error, ENOENT)
        TestKit.expect(Date().timeIntervalSince(once) < 1, "retry: false is one attempt, not 3 s of them")
        let retried = Date()
        let again = await offMain {
            ControlSocketIO.connect(path: path, directoryUID: geteuid(), peerUID: geteuid(), deadline: .after(0.3), stopFD: -1, retry: true)
        }
        TestKit.expectEqual(again.error, ENOENT)
        TestKit.expect(Date().timeIntervalSince(retried) >= 0.25, "retry: true goes on until the deadline")
        // The backend: nobody listens, the load fails with the first attempt, not after ioTimeout.
        let backend = SocketBackend(socketPath: path, options: SocketTest.options { $0.ioTimeout = 3; $0.loadTimeout = 10 })
        defer { backend.stop() }
        let started = Date()
        TestKit.expectEqual(await SocketTest.error { try await backend.loadConfig() } as? SettingsError, .serverUnavailable)
        TestKit.expect(Date().timeIntervalSince(started) < 1.5, "failed after \(Date().timeIntervalSince(started)) s (ioTimeout is 3 s)")
    }

    TestKit.test("socket nit: a snapshot that answered a patch is not handed over again when a later patch fails") {
        guard let s = await SocketTest.live() else { return }
        defer { s.end() }
        let collected = Collected(await s.backend.changes())
        defer { collected.cancel() }
        TestKit.expect(await eventually { collected.values.count == 1 }, "the stream starts with the latest snapshot")
        // A patch answered "done" before its snapshot came: the snapshot is its reply.
        let saving = Task { try await s.backend.applyPatch(SocketTest.json(#"{"a":1}"#)) }
        guard await s.peer.readFrame() != nil else { return TestKit.fail("no patch") }
        await s.peer.write(TestFrame.result(succeeded: true, epoch: 7, revision: 2))
        await s.peer.write(TestFrame.snapshot(#"{"a":1}"#, epoch: 7, revision: 2))
        TestKit.expectEqual(try? await saving.value, SocketTest.json(#"{"a":1}"#))
        // A later patch fails: nothing was held back for it.
        let failing = Task { try await s.backend.applyPatch(SocketTest.json(#"{"b":1}"#)) }
        guard await s.peer.readFrame() != nil else { return TestKit.fail("no second patch") }
        await s.peer.write(TestFrame.result(succeeded: false, code: UInt32(EBUSY), epoch: 7, revision: 2))
        TestKit.expectEqual(await SocketTest.error { try await failing.value } as? SettingsError, .serverError(EBUSY))
        // An outside change marks the end of what the stream got.
        await s.peer.write(TestFrame.snapshot(#"{"outside":1}"#, epoch: 7, revision: 3))
        TestKit.expect(await eventually { collected.values.last == SocketTest.json(#"{"outside":1}"#) })
        TestKit.expectEqual(collected.values, [SocketTest.json(SocketTest.configA), SocketTest.json(#"{"outside":1}"#)],
                            "the patch's reply was not handed to the stream as an outside change")
    }
}

/// Whether `signal`'s action is the default one.
func signalIsDefault(_ number: Int32) -> Bool {
    var action = sigaction()
    guard sigaction(number, nil, &action) == 0 else { return false }
    return unsafeBitCast(action.__sigaction_u.__sa_handler, to: Int.self) == unsafeBitCast(SIG_DFL, to: Int.self)
}
