// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The data folder requests (Core/DataFolder.swift) over the real socket: SocketBackend against
// FakeControlServer, which plays the input method. The bytes of every request (read here with
// JSONSerialization, not with the code under test), the answers decoded, refused and malformed,
// and DataFolderFlow from the folder the user picks to the end of the move: the input method is
// gone while it moves (its socket is removed) and comes back on the same path, and the flow waits
// through that. The C++ side of the same requests is mac/bridge/tests/zhiyi_bridge_data_move_test.mm.

import Darwin
import Foundation

@MainActor
enum DataFolderSocket {
    /// Read once and only on the main actor ([String: Any] is not Sendable).
    struct Taken: @unchecked Sendable {
        let peer: FakePeer
        let type: UInt16
        let object: [String: Any]
        let text: String
    }

    static func take(_ server: FakeControlServer, timeout: TimeInterval = 5) async -> Taken? {
        guard let peer = await server.accept(timeout: timeout) else { return nil }
        guard let frame = await peer.readFrame(timeout: timeout) else { peer.close(); return nil }
        let object = (try? JSONSerialization.jsonObject(with: Data(frame.payload))) as? [String: Any] ?? [:]
        return Taken(peer: peer, type: frame.type, object: object, text: frame.text)
    }

    static func answer(_ taken: Taken, _ json: String, type: UInt16 = 101) async {
        await taken.peer.write(TestFrame.bytes(type: type, payload: Array(json.utf8)))
        taken.peer.close()
    }

    /// Takes the next request, checks it is a data folder request for `operation`, answers `json`.
    @discardableResult
    static func serve(_ server: FakeControlServer, _ operation: String, _ json: String) async -> Taken? {
        guard let taken = await take(server) else {
            TestKit.fail("no \(operation) request")
            return nil
        }
        TestKit.expectEqual(taken.type, 100, "a data folder request")
        TestKit.expectEqual(taken.object["operation"] as? String, operation, taken.text)
        await answer(taken, json)
        return taken
    }

    static func same(_ object: [String: Any], _ expected: [String: Any]) -> Bool {
        NSDictionary(dictionary: object).isEqual(to: expected)
    }

    struct Session {
        let directory: String
        var server: FakeControlServer
        let backend: SocketBackend
        var client: DataFolderClient { DataFolderClient(transport: backend, timeout: 3) }

        func close() {
            backend.stop()
            server.shutdownListener()
            removeSocketDirectory(directory)
        }
    }

    static func session(connectTimeout: TimeInterval = 3) -> Session? {
        let directory = makeSocketDirectory()
        guard let server = FakeControlServer(directory: directory) else {
            removeSocketDirectory(directory)
            TestKit.fail("no fake server")
            return nil
        }
        let backend = SocketBackend(socketPath: server.path, options: SocketTest.options { $0.connectTimeout = connectTimeout })
        return Session(directory: directory, server: server, backend: backend)
    }

    static func query(path: String = "/Users/u/Library/Application Support/ZhiyiDev/", movable: Bool = true,
                      isDefault: Bool = true, pointed: String = "", lastMove: String = #"{"id":0,"state":"none"}"#) -> String {
        #"{"operation":"query","succeeded":true,"path":"\#(path)","default_path":"/Users/u/Library/Application Support/ZhiyiDev/","is_default":\#(isDefault),"movable":\#(movable),"pointed_path":"\#(pointed)","pointer_unavailable":\#(!pointed.isEmpty && isDefault),"size_bytes":3145728,"last_move":\#(lastMove)}"#
    }

    static func check(ok: Bool, error: String = "", existing: Bool = false, same: Bool = false, toDefault: Bool = false,
                      target: String = "/Volumes/Data/Zhiyi/ZhiyiDev/") -> String {
        #"{"operation":"check","succeeded":true,"ok":\#(ok),"error":"\#(error)","target":"\#(target)","same":\#(same),"existing":\#(existing),"default":\#(toDefault),"size_bytes":3145729,"free_bytes":900000000,"needed_bytes":70254593}"#
    }

    static let pause: @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1e9)) }
}

/// A transport that answers from a list (no socket): for the waiting rules alone.
final class ScriptedDataFolderTransport: DataFolderTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var script: [Result<String, SettingsError>]
    private(set) var calls = 0

    init(_ script: [Result<String, SettingsError>]) { self.script = script }

    /// `calls`, readable while requests are still being made.
    var count: Int { lock.withLock { calls } }

    func dataFolderRequest(_ payload: [UInt8], timeout: TimeInterval) async throws -> [UInt8] {
        let next: Result<String, SettingsError> = lock.withLock {
            calls += 1
            return script.isEmpty ? .failure(.serverUnavailable) : script.removeFirst()
        }
        return Array(try next.get().utf8)
    }
}

/// A transport whose request is cancelled.
struct CancelledDataFolderTransport: DataFolderTransport {
    func dataFolderRequest(_ payload: [UInt8], timeout: TimeInterval) async throws -> [UInt8] { throw CancellationError() }
}

/// The pauses a flow made, in order.
final class PauseLog: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [TimeInterval] = []
    var pauses: [TimeInterval] { lock.withLock { all } }
    func add(_ pause: TimeInterval) { lock.withLock { all.append(pause) } }
}

@MainActor
func registerDataFolderTests() {
    TestKit.test("data folder flow: a confirmation answered yes is left at once, before anything is asked") {
        let transport = ScriptedDataFolderTransport([
            .success(DataFolderSocket.query()), .success(DataFolderSocket.check(ok: true)),
            .success(#"{"operation":"move","succeeded":true,"accepted":false,"error":"not_writable"}"#)])
        let flow = DataFolderFlow(client: DataFolderClient(transport: transport))
        TestKit.expect(flow.takeConfirmation() == nil, "nothing is asked yet")
        TestKit.expectEqual(flow.phase, .idle)
        await flow.refresh()
        await flow.choose(folder: "/Volumes/Data/Zhiyi")
        guard case .confirm = flow.phase else { return TestKit.fail("no confirmation: \(flow.phase)") }

        let confirmed = flow.takeConfirmation()
        TestKit.expectEqual(flow.phase, .checking, "the question is gone when the call returns")
        TestKit.expect(!flow.canChange, "nothing else until the input method answers")
        TestKit.expectEqual(transport.count, 2, "nothing sent yet")
        TestKit.expect(flow.takeConfirmation() == nil, "it can be answered once")
        guard let confirmed else { return TestKit.fail("no confirmation taken") }
        await flow.move(confirmed)
        TestKit.expectEqual(transport.count, 3, "one move request")
        TestKit.expectEqual(flow.phase, .idle)
        TestKit.expectEqual(flow.notice, ErrorMessage(key: "general.data_not_writable"))
    }

    TestKit.test("data folder flow: without an answer refresh asks again, then shows the folder and follows the move") {
        let away: [Result<String, SettingsError>] = [.failure(.serverUnavailable), .failure(.timedOut), .failure(.errno(ECONNRESET)),
                                                     .failure(.errno(EPIPE)), .failure(.serverUnavailable)]
        let transport = ScriptedDataFolderTransport(away + [
            .success(DataFolderSocket.query(lastMove: #"{"id":4,"state":"deleting_old"}"#)),
            .success(DataFolderSocket.query(isDefault: false, lastMove: #"{"id":4,"state":"done","left":2}"#))])
        let log = PauseLog()
        let flow = DataFolderFlow(client: DataFolderClient(transport: transport), pollInterval: 0.01, retryPause: 0.04,
                                  pause: { log.add($0) })
        await flow.refresh()
        TestKit.expectEqual(transport.count, 7)
        TestKit.expectEqual(flow.unavailable, nil)
        TestKit.expectEqual(flow.info?.isDefault, false)
        TestKit.expectEqual(flow.phase, .idle)
        TestKit.expectEqual(flow.notice, ErrorMessage(key: "general.data_left", args: ["2"]), "the move was followed")
        TestKit.expect(flow.canChange, "the card works again")
        // The pause grows from the poll interval and stops growing.
        TestKit.expectEqual(Array(log.pauses.prefix(5)), [0.01, 0.02, 0.04, 0.04, 0.04])
    }

    TestKit.test("data folder flow: refresh stops asking on another error, at its deadline and when cancelled") {
        for error in [SettingsError.errno(EACCES), .malformedReply("x")] {
            let transport = ScriptedDataFolderTransport([.failure(error), .success(DataFolderSocket.query())])
            let log = PauseLog()
            let flow = DataFolderFlow(client: DataFolderClient(transport: transport), pause: { log.add($0) })
            await flow.refresh()
            TestKit.expectEqual(transport.count, 1, "\(error): not asked again")
            TestKit.expectEqual(flow.unavailable, error)
            TestKit.expectEqual(log.pauses, [])
        }

        // The deadline: passed at once, one question; short, a few and then it ends.
        let once = ScriptedDataFolderTransport([])
        let spent = DataFolderFlow(client: DataFolderClient(transport: once), pollInterval: 0.01, retryPause: 0.01, retryDeadline: 0,
                                   pause: DataFolderSocket.pause)
        let first = FilesTest.Count()
        let single = Task { await spent.refresh(); first.value += 1 }
        TestKit.expect(await eventually(timeout: 2) { first.value == 1 }, "no time to ask again: it returns")
        single.cancel()
        await single.value
        TestKit.expectEqual(once.count, 1)
        let few = ScriptedDataFolderTransport([])
        let bounded = DataFolderFlow(client: DataFolderClient(transport: few), pollInterval: 0.01, retryPause: 0.01,
                                     retryDeadline: 0.2, pause: DataFolderSocket.pause)
        let ended = FilesTest.Count()
        let task = Task { await bounded.refresh(); ended.value += 1 }
        TestKit.expect(await eventually(timeout: 5) { ended.value == 1 }, "ends at its deadline")
        task.cancel()
        TestKit.expect(few.count >= 2 && few.count <= 21, "asked \(few.count) times in 0.2 s, 0.01 s apart")
        TestKit.expectEqual(bounded.unavailable, .serverUnavailable)

        // Cancelled (the card went away): no more questions.
        let endless = ScriptedDataFolderTransport([])
        let gone = DataFolderFlow(client: DataFolderClient(transport: endless), pollInterval: 0.01, retryPause: 0.01,
                                  retryDeadline: 3, pause: DataFolderSocket.pause)
        let returned = FilesTest.Count()
        let asking = Task { await gone.refresh(); returned.value += 1 }
        TestKit.expect(await eventually { endless.count >= 2 }, "asking")
        asking.cancel()
        TestKit.expect(await eventually(timeout: 1) { returned.value == 1 }, "returned long before the deadline")
        let atReturn = endless.count
        try? await Task.sleep(nanoseconds: 100_000_000)
        TestKit.expectEqual(endless.count, atReturn, "nothing asked after it")
        await asking.value

        // A request that was cancelled is not a broken answer.
        let cancelled = DataFolderFlow(client: DataFolderClient(transport: CancelledDataFolderTransport()))
        await cancelled.refresh()
        TestKit.expectEqual(cancelled.unavailable, nil)
    }

    TestKit.test("data folder flow: the card opened while the input method is down mid-copy comes back by itself") {
        guard var session = DataFolderSocket.session(connectTimeout: 0.05) else { return }
        defer { session.close() }
        session.server.shutdownListener()  // the input method is stopped, copying
        let flow = DataFolderFlow(client: session.client, pollInterval: 0.02, retryPause: 0.05, pause: DataFolderSocket.pause)
        let returned = FilesTest.Count()
        let refresh = Task { await flow.refresh(); returned.value += 1 }
        TestKit.expect(await eventually { flow.unavailable == .serverUnavailable }, "said to be unavailable meanwhile")
        TestKit.expect(!flow.canChange)
        try? await Task.sleep(nanoseconds: 300_000_000)
        TestKit.expectEqual(returned.value, 0, "the one refresh of the card still asks")
        guard let back = FakeControlServer(directory: session.directory) else {
            refresh.cancel()
            return TestKit.fail("no second server")
        }
        session.server = back
        await DataFolderSocket.serve(back, "query",
            DataFolderSocket.query(path: "/Volumes/Data/Zhiyi/ZhiyiDev/", isDefault: false, lastMove: #"{"id":0,"state":"none"}"#))
        TestKit.expect(await eventually { returned.value == 1 }, "answered")
        refresh.cancel()
        TestKit.expectEqual(flow.unavailable, nil)
        TestKit.expectEqual(flow.info?.path, "/Volumes/Data/Zhiyi/ZhiyiDev/")
        TestKit.expect(flow.canChange, "the card works without being opened again")
    }

    TestKit.test("data folder: a connection made as the connect wait ends still carries the request") {
        // No time to wait at all: the one attempt connects with the connect deadline already passed.
        guard let session = DataFolderSocket.session(connectTimeout: 0) else { return }
        defer { session.close() }
        let query = Task { try await session.client.query() }
        await DataFolderSocket.serve(session.server, "query", DataFolderSocket.query())
        do { _ = try await query.value } catch { TestKit.fail("the data folder request: \(error)") }

        let words = Task { try await session.backend.request(.wordList, payload: Array(#"{"operation":"query"}"#.utf8)) }
        guard let taken = await DataFolderSocket.take(session.server) else {
            words.cancel()
            return TestKit.fail("no word list request")
        }
        await DataFolderSocket.answer(taken, #"{"ok":1}"#, type: 13)
        TestKit.expectEqual(try? await words.value, Array(#"{"ok":1}"#.utf8))
    }

    TestKit.test("data folder: the folder dialog opens in the folder that holds the data folder") {
        TestKit.expectEqual(DataFolderFlow.panelStartFolder(current: "/Volumes/D/Stuff/ZhiyiIME/")?.path, "/Volumes/D/Stuff")
        TestKit.expectEqual(DataFolderFlow.panelStartFolder(current: "/Volumes/D/Stuff/ZhiyiIME")?.path, "/Volumes/D/Stuff")
        TestKit.expectEqual(DataFolderFlow.panelStartFolder(current: "/Users/u/Library/Application Support/ZhiyiDev/")?.path,
                            "/Users/u/Library/Application Support")
        TestKit.expectEqual(DataFolderFlow.panelStartFolder(current: ""), nil)
        TestKit.expectEqual(DataFolderFlow.panelStartFolder(current: nil), nil)
        // The card takes exactly that (the view is not built into the tests).
        let card = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/DataFolderCard.swift")
        TestKit.expect(firstMatch(#"if let start = DataFolderFlow\.panelStartFolder\(current: flow\.info\?\.path\) \{\s*panel\.directoryURL = start\s*\}"#,
                                  in: card) != nil, "the card's dialog starts there")
        TestKit.expectEqual(card.components(separatedBy: "directoryURL").count, 2, "and nowhere else")
    }

    TestKit.test("data folder: the requests are the JSON the input method reads, as message type 100") {
        guard let session = DataFolderSocket.session() else { return }
        defer { session.close() }
        let client = session.client

        let query = Task { try await client.query() }
        guard let q = await DataFolderSocket.take(session.server) else { return TestKit.fail("no query") }
        TestKit.expectEqual(q.type, 100)
        TestKit.expect(DataFolderSocket.same(q.object, ["operation": "query"]), q.text)
        await DataFolderSocket.answer(q, DataFolderSocket.query())
        _ = try? await query.value

        let folder = "/Volumes/外置 盘/Zhiyi \"data\""
        let check = Task { try await client.check(folder: folder) }
        guard let c = await DataFolderSocket.take(session.server) else { return TestKit.fail("no check") }
        TestKit.expect(DataFolderSocket.same(c.object, ["operation": "check", "target": folder]), c.text)
        await DataFolderSocket.answer(c, DataFolderSocket.check(ok: true))
        _ = try? await check.value

        let checkDefault = Task { try await client.check(folder: nil) }
        guard let d = await DataFolderSocket.take(session.server) else { return TestKit.fail("no check of the default") }
        TestKit.expect(DataFolderSocket.same(d.object, ["operation": "check", "default": true]), d.text)
        await DataFolderSocket.answer(d, DataFolderSocket.check(ok: true, toDefault: true))
        _ = try? await checkDefault.value

        for mode in DataFolderMode.allCases {
            let move = Task { try await client.move(folder: folder, mode: mode) }
            guard let m = await DataFolderSocket.take(session.server) else { return TestKit.fail("no move") }
            TestKit.expect(DataFolderSocket.same(m.object, ["operation": "move", "target": folder, "mode": mode.rawValue]), m.text)
            await DataFolderSocket.answer(m, #"{"operation":"move","succeeded":true,"accepted":true,"move_id":4,"target":"x"}"#)
            _ = try? await move.value
        }
        TestKit.expectEqual(DataFolderMode.useExisting.rawValue, "use_existing")

        let moveDefault = Task { try await client.move(folder: nil, mode: .copy) }
        guard let md = await DataFolderSocket.take(session.server) else { return TestKit.fail("no move to the default") }
        TestKit.expect(DataFolderSocket.same(md.object, ["operation": "move", "default": true, "mode": "copy"]), md.text)
        await DataFolderSocket.answer(md, #"{"operation":"move","succeeded":true,"accepted":true,"move_id":5,"target":"x"}"#)
        _ = try? await moveDefault.value
    }

    TestKit.test("data folder: the answers decode, with the last move") {
        guard let session = DataFolderSocket.session() else { return }
        defer { session.close() }
        let client = session.client

        let query = Task { try await client.query() }
        let last = #"{"id":3,"state":"done","mode":"replace","from":"/a/ZhiyiDev/","to":"/b/ZhiyiDev/","error":"","total_bytes":5000000000,"copied_bytes":4999999999,"left":2,"other":["/a/ZhiyiDev/","/a/ZhiyiDev/local/"]}"#
        await DataFolderSocket.serve(session.server, "query",
            #"{"operation":"query","succeeded":true,"path":"/b/ZhiyiDev/","default_path":"/d/ZhiyiDev/","is_default":false,"movable":true,"pointed_path":"/b/ZhiyiDev/","pointer_unavailable":true,"size_bytes":4294967296,"last_move":\#(last)}"#)
        var expected = DataFolderInfo()
        expected.path = "/b/ZhiyiDev/"
        expected.defaultPath = "/d/ZhiyiDev/"
        expected.isDefault = false
        expected.movable = true
        expected.pointedPath = "/b/ZhiyiDev/"
        expected.pointerUnavailable = true
        expected.sizeBytes = 4_294_967_296
        expected.lastMove = DataFolderMoveStatus(id: 3, state: .done, mode: "replace", from: "/a/ZhiyiDev/", to: "/b/ZhiyiDev/",
                                                 error: "", totalBytes: 5_000_000_000, copiedBytes: 4_999_999_999, left: 2,
                                                 other: ["/a/ZhiyiDev/", "/a/ZhiyiDev/local/"])
        TestKit.expectEqual(try? await query.value, expected)

        let check = Task { try await client.check(folder: "/Volumes/Data/Zhiyi") }
        await DataFolderSocket.serve(session.server, "check", DataFolderSocket.check(ok: true, existing: true))
        let checked = try? await check.value
        TestKit.expectEqual(checked, DataFolderCheck(ok: true, error: "", target: "/Volumes/Data/Zhiyi/ZhiyiDev/", same: false,
                                                     existing: true, toDefault: false, sizeBytes: 3_145_729,
                                                     freeBytes: 900_000_000, neededBytes: 70_254_593))

        let move = Task { try await client.move(folder: "/x", mode: .copy) }
        await DataFolderSocket.serve(session.server, "move",
            #"{"operation":"move","succeeded":true,"accepted":true,"move_id":9,"target":"/x/ZhiyiDev/","switched_only":false}"#)
        TestKit.expectEqual(try? await move.value, DataFolderMoveAnswer(accepted: true, error: "", moveID: 9, target: "/x/ZhiyiDev/", switchedOnly: false))

        // Every state the server writes (ZYBDataMove.h); a new one is not mistaken for the end.
        for (state, over) in [("none", true), ("scheduled", false), ("stopping", false), ("copying", false), ("starting", false),
                              ("deleting_old", false), ("done", true), ("failed", true), ("rebooting", false)] {
            let q = Task { try await client.query() }
            await DataFolderSocket.serve(session.server, "query", DataFolderSocket.query(lastMove: #"{"id":1,"state":"\#(state)"}"#))
            let info = try? await q.value
            TestKit.expectEqual(info?.lastMove.isOver, over, state)
        }
    }

    TestKit.test("data folder: a wrong, broken or refused answer is an error, never a silent default") {
        guard let session = DataFolderSocket.session() else { return }
        defer { session.close() }
        let client = session.client

        @MainActor func expectMalformed(_ task: Task<DataFolderInfo, Error>, _ label: String) async {
            do {
                _ = try await task.value
                TestKit.fail("\(label): no error")
            } catch let error as SettingsError {
                if case .malformedReply = error {} else { TestKit.fail("\(label): \(error)") }
            } catch {
                TestKit.fail("\(label): \(error)")
            }
        }

        // The answer of another request type (the word list result).
        let wrongType = Task { try await client.query() }
        guard let w = await DataFolderSocket.take(session.server) else { return TestKit.fail("no request") }
        await DataFolderSocket.answer(w, DataFolderSocket.query(), type: 13)
        await expectMalformed(wrongType, "wrong type")

        let notJSON = Task { try await client.query() }
        await DataFolderSocket.serve(session.server, "query", "{\"operation\":")
        await expectMalformed(notJSON, "not JSON")

        let noSucceeded = Task { try await client.query() }
        await DataFolderSocket.serve(session.server, "query", #"{"operation":"query","path":"/a/"}"#)
        await expectMalformed(noSucceeded, "no succeeded")

        let refused = Task { try await client.query() }
        await DataFolderSocket.serve(session.server, "query", #"{"operation":"query","succeeded":false,"error":"bad_request"}"#)
        await expectMalformed(refused, "refused")

        // A refusal without a reason, an accepted move without an id.
        let reasonless = Task { try await client.check(folder: "/x") }
        await DataFolderSocket.serve(session.server, "check", #"{"operation":"check","succeeded":true,"ok":false}"#)
        do { _ = try await reasonless.value; TestKit.fail("a refusal without a reason was taken") } catch {}
        let idless = Task { try await client.move(folder: "/x", mode: .copy) }
        await DataFolderSocket.serve(session.server, "move", #"{"operation":"move","succeeded":true,"accepted":true}"#)
        do { _ = try await idless.value; TestKit.fail("an accepted move without an id was taken") } catch {}

        // No input method at all.
        session.server.shutdownListener()
        let gone = DataFolderClient(transport: SocketBackend(socketPath: session.server.path,
                                                             options: SocketTest.options { $0.connectTimeout = 0.05 }), timeout: 1)
        do {
            _ = try await gone.query()
            TestKit.fail("no error without a server")
        } catch let error as SettingsError {
            TestKit.expectEqual(error, .serverUnavailable)
        } catch {
            TestKit.fail("\(error)")
        }
    }

    TestKit.test("data folder: every refusal has its own text, and the questions name the target") {
        let check = DataFolderCheck(ok: false, error: "", target: "/V/ZhiyiDev/", sizeBytes: 3 * 1024 * 1024 + 1)
        let expected: [(String, ErrorMessage)] = [
            ("inside_current", ErrorMessage(key: "general.data_bad_folder")),
            ("contains_current", ErrorMessage(key: "general.data_bad_folder")),
            ("inside_app", ErrorMessage(key: "general.data_bad_folder")),
            ("system_folder", ErrorMessage(key: "general.data_bad_folder")),
            ("caches_folder", ErrorMessage(key: "general.data_bad_folder")),
            ("inside_other_data", ErrorMessage(key: "mac.general.data_other_data")),
            ("protected_folder", ErrorMessage(key: "mac.general.data_protected")),
            ("removable_volume", ErrorMessage(key: "mac.general.data_removable")),
            ("network_volume", ErrorMessage(key: "mac.general.data_removable")),
            ("temporary_folder", ErrorMessage(key: "mac.general.data_temporary")),
            ("target_not_folder", ErrorMessage(key: "mac.general.data_not_folder", args: ["/V/ZhiyiDev/"])),
            ("target_not_empty", ErrorMessage(key: "mac.general.data_not_empty", args: ["/V/ZhiyiDev/"])),
            ("linked_data", ErrorMessage(key: "mac.general.data_linked", args: ["/V/ZhiyiDev/"])),
            ("not_writable", ErrorMessage(key: "general.data_not_writable")),
            ("no_space", ErrorMessage(key: "general.data_no_space", args: ["4"])),
            ("not_a_folder", ErrorMessage(key: "mac.error.no_such_file", args: ["/V/ZhiyiDev/"])),
            ("busy", ErrorMessage(key: "general.data_moving")),
            ("not_movable", ErrorMessage(key: "mac.general.data_not_movable")),
            ("needs_mode", ErrorMessage(key: "mac.error.unknown", args: ["needs_mode"])),
            ("something_new", ErrorMessage(key: "mac.error.unknown", args: ["something_new"])),
        ]
        for (error, message) in expected {
            TestKit.expectEqual(DataFolderText.refusal(error, check: check), message, error)
        }
        TestKit.expectEqual(DataFolderText.megabytes(0), "0")
        TestKit.expectEqual(DataFolderText.megabytes(1), "1")
        TestKit.expectEqual(DataFolderText.megabytes(1024 * 1024), "1")
        TestKit.expectEqual(DataFolderText.confirmation(check, current: "/C/", mode: .copy),
                            ErrorMessage(key: "general.data_confirm", args: ["/V/ZhiyiDev/", "4", "/C/"]))
        TestKit.expectEqual(DataFolderText.confirmation(check, current: "/C/", mode: .replace),
                            ErrorMessage(key: "general.data_confirm", args: ["/V/ZhiyiDev/", "4", "/C/"]))
        TestKit.expectEqual(DataFolderText.confirmation(check, current: "/C/", mode: .useExisting),
                            ErrorMessage(key: "general.data_confirm_existing", args: ["/V/ZhiyiDev/", "4", "/C/"]))
        for error in ["copy_failed", "cancelled", "switch_failed", "start_failed", "stopped"] {
            TestKit.expectEqual(DataFolderText.failure(error), ErrorMessage(key: "general.data_copy_failed"), error)
        }
    }

    TestKit.test("data folder flow: pick, confirm, the input method goes away while it moves, comes back, done") {
        guard var session = DataFolderSocket.session(connectTimeout: 0.1) else { return }
        defer { session.close() }
        let flow = DataFolderFlow(client: session.client, pollInterval: 0.02, pause: DataFolderSocket.pause)

        let refresh = Task { await flow.refresh() }
        await DataFolderSocket.serve(session.server, "query", DataFolderSocket.query())
        await refresh.value
        TestKit.expect(flow.canChange, "a movable folder can be changed")
        TestKit.expectEqual(flow.phase, .idle)

        let choose = Task { await flow.choose(folder: "/Volumes/Data/Zhiyi") }
        guard let c = await DataFolderSocket.serve(session.server, "check", DataFolderSocket.check(ok: true)) else { return }
        TestKit.expectEqual(c.object["target"] as? String, "/Volumes/Data/Zhiyi")
        await choose.value
        guard case let .confirm(check, mode) = flow.phase else { return TestKit.fail("no confirmation: \(flow.phase)") }
        TestKit.expectEqual(mode, .copy)
        TestKit.expect(!flow.canChange, "nothing else while the question is open")

        let confirm = Task { await flow.confirm() }
        guard let m = await DataFolderSocket.serve(session.server, "move",
            #"{"operation":"move","succeeded":true,"accepted":true,"move_id":7,"target":"\#(check.target)"}"#) else { return }
        // The move names the chosen folder (the target's parent), not <chosen>/<name>.
        TestKit.expect(DataFolderSocket.same(m.object, ["operation": "move", "target": "/Volumes/Data/Zhiyi", "mode": "copy"]), m.text)

        // The input method stops: its socket is gone. The flow keeps waiting.
        session.server.shutdownListener()
        TestKit.expect(await eventually { flow.isMoving }, "moving")
        try? await Task.sleep(nanoseconds: 400_000_000)
        TestKit.expectEqual(flow.phase, .moving(7), "an absent input method is waited through")
        TestKit.expectEqual(flow.notice, nil)

        // It comes back on the same path, still deleting the old folder, then done.
        guard let back = FakeControlServer(directory: session.directory) else { return TestKit.fail("no second server") }
        session.server = back
        await DataFolderSocket.serve(back, "query", DataFolderSocket.query(lastMove: #"{"id":7,"state":"deleting_old"}"#))
        try? await Task.sleep(nanoseconds: 50_000_000)
        TestKit.expectEqual(flow.phase, .moving(7), "not over while the old folder is deleted")
        await DataFolderSocket.serve(back, "query",
            DataFolderSocket.query(path: "/Volumes/Data/Zhiyi/ZhiyiDev/", isDefault: false, lastMove: #"{"id":7,"state":"done","left":0}"#))
        await confirm.value
        TestKit.expectEqual(flow.phase, .idle)
        TestKit.expectEqual(flow.notice, nil)
        TestKit.expectEqual(flow.info?.path, "/Volumes/Data/Zhiyi/ZhiyiDev/")
        TestKit.expect(flow.canChange, "can be changed again")
    }

    TestKit.test("data folder: what is said after a move (left, and files that are not Zhiyi's)") {
        func said(_ left: UInt64, _ other: [String]) -> [ErrorMessage] {
            DataFolderText.finished(DataFolderMoveStatus(id: 1, state: .done, left: left, other: other))
        }
        let left = ErrorMessage(key: "general.data_left", args: ["2"])
        let others = ErrorMessage(key: "general.data_other", args: ["/a/ZhiyiDev/\n/b/ZhiyiDev/"])
        TestKit.expectEqual(said(0, []), [])
        TestKit.expectEqual(said(2, []), [left])
        TestKit.expectEqual(said(0, ["/a/ZhiyiDev/", "/b/ZhiyiDev/"]), [ErrorMessage(key: "general.data_moved"), others])
        TestKit.expectEqual(said(2, ["/a/ZhiyiDev/", "/b/ZhiyiDev/"]), [left, others])
        // The card puts an empty line between them.
        let card = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/DataFolderCard.swift")
        TestKit.expect(card.contains(#"flow.notices.map { text.format($0.key, $0.args) }.joined(separator: "\n\n")"#))
    }

    TestKit.test("data folder flow: a move that left other files says where, and is no problem") {
        guard let session = DataFolderSocket.session() else { return }
        defer { session.close() }
        let flow = DataFolderFlow(client: session.client, pollInterval: 0.02, pause: DataFolderSocket.pause)
        let refresh = Task { await flow.refresh() }
        await DataFolderSocket.serve(session.server, "query", DataFolderSocket.query())
        await refresh.value
        let choose = Task { await flow.choose(folder: "/Volumes/Data/Zhiyi") }
        await DataFolderSocket.serve(session.server, "check", DataFolderSocket.check(ok: true))
        await choose.value
        let confirm = Task { await flow.confirm() }
        await DataFolderSocket.serve(session.server, "move", #"{"operation":"move","succeeded":true,"accepted":true,"move_id":21,"target":"x"}"#)
        await DataFolderSocket.serve(session.server, "query",
                                     DataFolderSocket.query(lastMove: #"{"id":21,"state":"done","left":0,"other":["/a/ZhiyiDev/"]}"#))
        await confirm.value
        TestKit.expectEqual(flow.notices, [ErrorMessage(key: "general.data_moved"),
                                           ErrorMessage(key: "general.data_other", args: ["/a/ZhiyiDev/"])])
        TestKit.expect(!flow.noticeIsProblem)
    }

    TestKit.test("data folder flow: data already there asks use or replace; old files left and failures are said") {
        guard let session = DataFolderSocket.session() else { return }
        defer { session.close() }
        let flow = DataFolderFlow(client: session.client, pollInterval: 0.02, pause: DataFolderSocket.pause)
        let refresh = Task { await flow.refresh() }
        await DataFolderSocket.serve(session.server, "query", DataFolderSocket.query())
        await refresh.value

        for (mode, last, notice) in [
            (DataFolderMode.useExisting, #"{"id":11,"state":"done","left":3}"#, Optional(ErrorMessage(key: "general.data_left", args: ["3"]))),
            (DataFolderMode.replace, #"{"id":12,"state":"failed","error":"copy_failed"}"#, Optional(ErrorMessage(key: "general.data_copy_failed"))),
        ] {
            let id = mode == .useExisting ? 11 : 12
            let choose = Task { await flow.choose(folder: "/Volumes/Data/Zhiyi") }
            await DataFolderSocket.serve(session.server, "check", DataFolderSocket.check(ok: true, existing: true))
            await choose.value
            guard case .chooseMode = flow.phase else { return TestKit.fail("no mode question: \(flow.phase)") }
            flow.chooseMode(mode)
            guard case .confirm(_, mode) = flow.phase else { return TestKit.fail("no confirmation for \(mode): \(flow.phase)") }

            let confirm = Task { await flow.confirm() }
            guard let m = await DataFolderSocket.serve(session.server, "move",
                #"{"operation":"move","succeeded":true,"accepted":true,"move_id":\#(id),"target":"x"}"#) else { return }
            TestKit.expectEqual(m.object["mode"] as? String, mode.rawValue)
            await DataFolderSocket.serve(session.server, "query", DataFolderSocket.query(lastMove: last))
            await confirm.value
            TestKit.expectEqual(flow.phase, .idle)
            TestKit.expectEqual(flow.notice, notice, mode.rawValue)
            TestKit.expectEqual(flow.notices.count, 1, "no \"other\" in the answer: nothing more is said")
            TestKit.expect(flow.noticeIsProblem)
        }

        // Cancel at the mode question and at the confirmation: nothing is sent.
        let choose = Task { await flow.choose(folder: "/Volumes/Data/Zhiyi") }
        await DataFolderSocket.serve(session.server, "check", DataFolderSocket.check(ok: true, existing: true))
        await choose.value
        flow.cancel()
        TestKit.expectEqual(flow.phase, .idle)
        TestKit.expectEqual(flow.notice, nil, "a new choice clears the last notice")
        let again = Task { await flow.choose(folder: nil) }
        await DataFolderSocket.serve(session.server, "check", DataFolderSocket.check(ok: true, toDefault: true))
        await again.value
        guard case .confirm = flow.phase else { return TestKit.fail("no confirmation") }
        flow.cancel()
        TestKit.expectEqual(flow.phase, .idle)
        TestKit.expect(await session.server.noConnection(within: 0.2), "cancel sends nothing")
    }

    TestKit.test("data folder flow: a refusal, a refused move and the folder in use") {
        guard let session = DataFolderSocket.session() else { return }
        defer { session.close() }
        let flow = DataFolderFlow(client: session.client, pollInterval: 0.02, pause: DataFolderSocket.pause)
        let refresh = Task { await flow.refresh() }
        await DataFolderSocket.serve(session.server, "query", DataFolderSocket.query())
        await refresh.value

        let refused = Task { await flow.choose(folder: "/Users/u/Desktop") }
        await DataFolderSocket.serve(session.server, "check", DataFolderSocket.check(ok: false, error: "protected_folder"))
        await refused.value
        TestKit.expectEqual(flow.phase, .idle)
        TestKit.expectEqual(flow.notice, ErrorMessage(key: "mac.general.data_protected"))

        // Checked fine, but another window started a move meanwhile: busy.
        let choose = Task { await flow.choose(folder: "/Volumes/Data/Zhiyi") }
        await DataFolderSocket.serve(session.server, "check", DataFolderSocket.check(ok: true))
        await choose.value
        TestKit.expectEqual(flow.notice, nil)
        let confirm = Task { await flow.confirm() }
        await DataFolderSocket.serve(session.server, "move", #"{"operation":"move","succeeded":true,"accepted":false,"error":"busy"}"#)
        await confirm.value
        TestKit.expectEqual(flow.phase, .idle)
        TestKit.expectEqual(flow.notice, ErrorMessage(key: "general.data_moving"))

        // The folder in use chosen again, here the default (a pointer that could not be used is
        // dropped; nothing stops). The move asks for the default, not for a folder.
        let same = Task { await flow.choose(folder: nil) }
        await DataFolderSocket.serve(session.server, "check",
                                     DataFolderSocket.check(ok: true, existing: true, same: true, toDefault: true,
                                                            target: "/Users/u/Library/Application Support/ZhiyiDev/"))
        await same.value
        guard case .confirm(_, .copy) = flow.phase else { return TestKit.fail("the folder in use asks no mode: \(flow.phase)") }
        let switched = Task { await flow.confirm() }
        guard let sm = await DataFolderSocket.serve(session.server, "move",
            #"{"operation":"move","succeeded":true,"accepted":true,"move_id":0,"target":"x","switched_only":true}"#) else { return }
        TestKit.expect(DataFolderSocket.same(sm.object, ["operation": "move", "default": true, "mode": "copy"]), sm.text)
        // An earlier move of another window left files behind: not this one's to report.
        await DataFolderSocket.serve(session.server, "query",
                                     DataFolderSocket.query(isDefault: false, lastMove: #"{"id":3,"state":"done","left":2}"#))
        await switched.value
        TestKit.expectEqual(flow.phase, .idle)
        TestKit.expectEqual(flow.info?.isDefault, false, "asked again after the switch")
        TestKit.expectEqual(flow.notice, nil, "a switch only is not a move: no move result is reported")
    }

    TestKit.test("data folder flow: no input method, a folder that cannot move, a move under way when opened") {
        // The fake backend cannot be asked.
        let offline = DataFolderFlow()
        offline.attach(FakeBackend())
        await offline.refresh()
        TestKit.expectEqual(offline.unavailable, .serverUnavailable)
        TestKit.expect(!offline.canChange, "nothing to change without the input method")
        await offline.choose(folder: "/x")
        TestKit.expectEqual(offline.phase, .idle)

        guard let session = DataFolderSocket.session() else { return }
        defer { session.close() }
        let flow = DataFolderFlow()
        flow.attach(session.backend)
        let notMovable = Task { await flow.refresh() }
        await DataFolderSocket.serve(session.server, "query", DataFolderSocket.query(movable: false))
        await notMovable.value
        TestKit.expect(!flow.canChange, "a folder the input method was not started on cannot be moved")
        await flow.choose(folder: "/x")
        TestKit.expect(await session.server.noConnection(within: 0.2), "no check for a folder that cannot move")

        // Opened while a move runs: the one refresh of the card follows it to its end by itself
        // (the input method goes away and comes back meanwhile), then says how it ended.
        let underWay = Task { await flow.refresh() }
        await DataFolderSocket.serve(session.server, "query", DataFolderSocket.query(lastMove: #"{"id":5,"state":"copying"}"#))
        TestKit.expect(await eventually { flow.phase == .moving(5) }, "a move started elsewhere is followed")
        TestKit.expect(!flow.canChange && !flow.canChooseDefault, "nothing to change while it moves")
        await DataFolderSocket.serve(session.server, "query", DataFolderSocket.query(lastMove: #"{"id":5,"state":"deleting_old"}"#))
        TestKit.expectEqual(flow.phase, .moving(5), "not over while the old folder is deleted")
        await DataFolderSocket.serve(session.server, "query",
                                     DataFolderSocket.query(isDefault: false, lastMove: #"{"id":5,"state":"done","left":4}"#))
        await underWay.value
        TestKit.expectEqual(flow.phase, .idle)
        TestKit.expectEqual(flow.info?.isDefault, false)
        TestKit.expectEqual(flow.notice, ErrorMessage(key: "general.data_left", args: ["4"]))

        // Followed, and the input method comes back as a new process (it quit in the middle): its
        // moves count from 0 again. The wait ends; this move's end is not known, nothing is said.
        let restarted = Task { await flow.refresh() }
        await DataFolderSocket.serve(session.server, "query", DataFolderSocket.query(lastMove: #"{"id":6,"state":"copying"}"#))
        TestKit.expect(await eventually { flow.phase == .moving(6) }, "followed")
        await DataFolderSocket.serve(session.server, "query", DataFolderSocket.query(lastMove: #"{"id":0,"state":"none"}"#))
        await restarted.value
        TestKit.expectEqual(flow.phase, .idle)
        TestKit.expectEqual(flow.notice, nil)
        TestKit.expect(flow.canChange, "can be changed again")

        // Followed, and the next answer is about a newer move (another window), which failed: not
        // this one's result to report.
        let newer = Task { await flow.refresh() }
        await DataFolderSocket.serve(session.server, "query", DataFolderSocket.query(lastMove: #"{"id":8,"state":"copying"}"#))
        TestKit.expect(await eventually { flow.phase == .moving(8) }, "followed")
        await DataFolderSocket.serve(session.server, "query",
                                     DataFolderSocket.query(lastMove: #"{"id":9,"state":"failed","error":"copy_failed"}"#))
        await newer.value
        TestKit.expectEqual(flow.phase, .idle)
        TestKit.expectEqual(flow.notice, nil, "another move's failure is not reported as this one's")
    }

    TestKit.test("data folder flow: Default is offered whenever a folder was chosen, also one that is not there now") {
        guard let session = DataFolderSocket.session() else { return }
        defer { session.close() }
        let flow = DataFolderFlow(client: session.client, pollInterval: 0.02, pause: DataFolderSocket.pause)
        for (isDefault, pointed, offered) in [(true, "", false),
                                              (true, "/Volumes/Gone/Zhiyi/ZhiyiDev/", true),
                                              (false, "/Volumes/Data/Zhiyi/ZhiyiDev/", true)] {
            let refresh = Task { await flow.refresh() }
            await DataFolderSocket.serve(session.server, "query", DataFolderSocket.query(isDefault: isDefault, pointed: pointed))
            await refresh.value
            TestKit.expectEqual(flow.info?.pointerUnavailable, isDefault && !pointed.isEmpty)
            TestKit.expectEqual(flow.canChooseDefault, offered, "default \(isDefault), chosen \(pointed)")
        }
        // Not while something else is asked.
        let choose = Task { await flow.choose(folder: "/Volumes/Data/Zhiyi") }
        await DataFolderSocket.serve(session.server, "check", DataFolderSocket.check(ok: true))
        await choose.value
        TestKit.expect(!flow.canChooseDefault, "not while a question is open")
        flow.cancel()
        TestKit.expect(flow.canChooseDefault, "again after it")
    }

    TestKit.test("data folder: waiting for a move ends at its deadline, on a newer move, and on other errors") {
        let copying = DataFolderSocket.query(lastMove: #"{"id":2,"state":"copying"}"#)
        let late = DataFolderClient(transport: ScriptedDataFolderTransport(Array(repeating: .success(copying), count: 1000)))
        do {
            _ = try await late.waitForMove(id: 2, interval: 0.001, deadline: 0.05, sleep: DataFolderSocket.pause)
            TestKit.fail("no end")
        } catch let error as SettingsError {
            TestKit.expectEqual(error, .timedOut)
        } catch {
            TestKit.fail("\(error)")
        }

        let through = ScriptedDataFolderTransport([.failure(.serverUnavailable), .failure(.timedOut), .failure(.errno(ECONNRESET)),
                                                   .failure(.errno(EPIPE)), .success(copying),
                                                   .success(DataFolderSocket.query(lastMove: #"{"id":2,"state":"failed","error":"start_failed"}"#))])
        let info = try? await DataFolderClient(transport: through).waitForMove(id: 2, interval: 0.001, sleep: DataFolderSocket.pause)
        TestKit.expectEqual(info?.lastMove.state, .failed)
        TestKit.expectEqual(through.calls, 6)

        let newer = try? await DataFolderClient(transport: ScriptedDataFolderTransport([.success(DataFolderSocket.query(lastMove: #"{"id":3,"state":"copying"}"#))]))
            .waitForMove(id: 2, interval: 0.001, sleep: DataFolderSocket.pause)
        TestKit.expectEqual(newer?.lastMove.id, 3)

        // An older id: a new process of the input method (it quit in the middle of the move).
        // Not waited for until the deadline.
        let fresh = ScriptedDataFolderTransport([.failure(.serverUnavailable),
                                                 .success(DataFolderSocket.query(lastMove: #"{"id":0,"state":"none"}"#))])
        do {
            let info = try await DataFolderClient(transport: fresh).waitForMove(id: 2, interval: 0.001, deadline: 2, sleep: DataFolderSocket.pause)
            TestKit.expectEqual(info.lastMove.id, 0)
            TestKit.expectEqual(fresh.calls, 2)
        } catch {
            TestKit.fail("a new process of the input method was waited for: \(error)")
        }
        let older = ScriptedDataFolderTransport([.success(DataFolderSocket.query(lastMove: #"{"id":1,"state":"copying"}"#))])
        let olderInfo = try? await DataFolderClient(transport: older).waitForMove(id: 2, interval: 0.001, deadline: 2, sleep: DataFolderSocket.pause)
        TestKit.expectEqual(olderInfo?.lastMove.id, 1)

        let denied = DataFolderClient(transport: ScriptedDataFolderTransport([.failure(.errno(EACCES))]))
        do {
            _ = try await denied.waitForMove(id: 2, interval: 0.001, sleep: DataFolderSocket.pause)
            TestKit.fail("a refused connection was waited through")
        } catch let error as SettingsError {
            TestKit.expectEqual(error, .errno(EACCES))
        } catch {
            TestKit.fail("\(error)")
        }
    }
}
