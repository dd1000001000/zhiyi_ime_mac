// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// SocketBackend against the real C++ code of the input method's side: Tests/interop/
// control_interop_server.cc, built by build_settings.sh from ipc/src/control_protocol.cc,
// control_socket_posix.cc and control_server_posix.cc as they are, and passed in
// ZHIYI_INTEROP_SERVER. The byte tests ask the C++ codec (build_control_packet,
// parse_control_packet, the payload decoders) and compare; the live tests run cxxime::ControlServer
// in a child process and talk to it. The word list and backup requests go through the real codecs
// (word_list_control.cc, user_backup_control.cc) to the server's small file services, which read
// and write the files in the staging area; the backup part runs when the server was built with
// shared/include on its include path ("features" says so) and is reported SKIPPED otherwise.

import Darwin
import Foundation

/// The interop server in a child process, driven over its stdin and stdout.
final class InteropServer: @unchecked Sendable {
    let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var buffer: [UInt8] = []
    private(set) var epoch: UInt64 = 0

    init?(binary: String, arguments: [String]) {
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = arguments
        process.standardInput = input
        process.standardOutput = output
        do { try process.run() } catch { return nil }
    }

    /// The next line of its output, nil after `timeout` seconds or at its end.
    func line(timeout: TimeInterval = 5) async -> String? {
        await offMain { self.readLine(timeout: timeout) }
    }

    private func readLine(timeout: TimeInterval) -> String? {
        let fd = output.fileHandleForReading.fileDescriptor
        let end = Date().addingTimeInterval(timeout)
        while true {
            if let newline = buffer.firstIndex(of: 0x0a) {
                let line = String(decoding: buffer[..<newline], as: UTF8.self)
                buffer.removeSubrange(...newline)
                return line
            }
            let left = end.timeIntervalSinceNow
            if left <= 0 { return nil }
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if poll(&poller, 1, Int32(max(1, left * 1000))) <= 0 { continue }
            var chunk = [UInt8](repeating: 0, count: 4096)
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { return nil }
            buffer += chunk[0..<n]
        }
    }

    func send(_ line: String) {
        try? input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
    }

    /// Sends a command and returns the answer line.
    func ask(_ line: String) async -> String? {
        send(line)
        return await self.line()
    }

    /// Waits for "ready <epoch> <revision>".
    func ready() async -> Bool {
        guard let line = await line(), line.hasPrefix("ready ") else { return false }
        epoch = UInt64(line.split(separator: " ")[1]) ?? 0
        return epoch != 0
    }

    /// SIGKILL to this child while it runs (a pid that was reaped may belong to another process by
    /// now, so an exited child is never signalled).
    func kill9() {
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        _ = waitForExit(timeout: 10)
    }

    /// Polls for the end of the child (Process.waitUntilExit on a thread without a run loop can
    /// miss the end and wait for ever: seen in this test).
    func waitForExit(timeout: TimeInterval) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < end { usleep(5_000) }
        return !process.isRunning
    }

    private var inputClosed = false

    /// Cleanup: closes its stdin (it stops and exits at the end of its input), waits up to 5 s,
    /// then kills it. Blocks the caller (it is called from `defer`).
    func finish() {
        if !inputClosed {
            inputClosed = true
            try? input.fileHandleForWriting.close()
        }
        if !waitForExit(timeout: 5) { kill9() }
    }

    /// Runs the binary once with `arguments` and returns its first output line.
    static func once(_ binary: String, _ arguments: [String]) async -> String {
        guard let server = InteropServer(binary: binary, arguments: arguments) else { return "<did not start>" }
        let line = await server.line() ?? "<no output>"
        server.finish()
        return line
    }
}

private func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
private func hexArgument(_ bytes: [UInt8]) -> String { bytes.isEmpty ? "-" : hex(bytes) }

@MainActor
func registerInteropTests(server binary: String) {
    TestKit.test("interop: a frame made here is the bytes build_control_packet makes") {
        let cases: [(ControlMessageType, UInt64, UInt64, [UInt8])] = [
            (.subscribe, 0, 0, ControlPayload.subscribe(processID: 4321)),
            (.configSnapshot, 1, 2, Array("{}".utf8)),
            (.mutationResult, .max, .max, ControlMutationResult(succeeded: 1, errorCode: 48).encoded()),
            (.wordListResult, 0x0102_0304_0506_0708, 9, []),
            (.patchUserConfig, 0, 0, Array(#"{"theme":"moon_dark","中文":"值"}"#.utf8)),
        ]
        for (type, epoch, revision, payload) in cases {
            let theirs = await InteropServer.once(binary, ["encode", String(type.rawValue), String(epoch), String(revision), hexArgument(payload)])
            let ours = ControlFrame(type, generation: ControlGeneration(epoch: epoch, revision: revision), payload: payload).encoded().map(hex)
            TestKit.expectEqual(ours, theirs, "type \(type)")
        }
        let limit = await InteropServer.once(binary, ["encode", "2", "1", "1", "big:65536"])
        TestKit.expectEqual(ControlFrame(.configSnapshot, generation: ControlGeneration(epoch: 1, revision: 1),
                                         payload: [UInt8](repeating: 0x78, count: 65536)).encoded().map(hex), limit, "64 KiB")
        TestKit.expectEqual(await InteropServer.once(binary, ["encode", "2", "1", "1", "big:65537"]), "refused")
        TestKit.expect(ControlFrame(.configSnapshot, payload: [UInt8](repeating: 0x78, count: 65537)).encoded() == nil, "refused here too")
    }

    TestKit.test("interop: the C++ reader and this one take and refuse the same packets") {
        let good = TestFrame.bytes(type: 2, epoch: 3, revision: 4, payload: Array("{}".utf8))
        let packets: [(String, [UInt8])] = [
            ("good", good),
            ("empty payload", TestFrame.bytes(type: 6)),
            ("unknown type", TestFrame.bytes(type: 77, epoch: 1, revision: 1, payload: [1])),
            ("wrong magic", TestFrame.bytes(type: 2, payload: [1], magic: 0x4743_4343)),
            ("version 0", TestFrame.bytes(type: 2, payload: [1], version: 0)),
            ("version 2", TestFrame.bytes(type: 2, payload: [1], version: 2)),
            ("version 65535", TestFrame.bytes(type: 2, payload: [1], version: 0xffff)),
            ("over 64 KiB", TestFrame.bytes(type: 2, size: 65537)),
            ("a byte more", good + [0]),
            ("a byte less", Array(good.dropLast())),
            ("27 bytes", Array(good.prefix(27))),
            ("nothing", []),
        ]
        for (name, packet) in packets {
            let theirs = await InteropServer.once(binary, ["parse", hexArgument(packet)])
            let ours: String
            switch ControlFrame.parse(packet) {
            case let .success(frame): ours = "ok \(frame.rawType) \(frame.generation.epoch) \(frame.generation.revision) \(hex(frame.payload))"
            case .failure: ours = "refused"
            }
            TestKit.expectEqual(ours, theirs, name)
        }
    }

    TestKit.test("interop: the socket path of a channel is control_socket_path's, refusals included") {
        let fits = "/" + String(repeating: "d", count: 103 - "/zhiyi-dev.sock".utf8.count - 1)   // a path of 103 bytes
        let cases: [(String, String)] = [
            ("dev", "/T"), ("dev", "/T/"), ("release", "/var/folders/x/T"), ("a-0", "/"),
            (String(repeating: "a", count: 32), "/T"), (String(repeating: "a", count: 33), "/T"),
            ("", "/T"), ("Dev", "/T"), ("de_v", "/T"), ("de v", "/T"), ("dév", "/T"), ("dev/x", "/T"),
            ("dev", "T"), ("dev", ""), ("dev", fits), ("dev", fits + "d"), ("dev", fits + "/"),
        ]
        for (channel, directory) in cases {
            let theirs = await InteropServer.once(binary, ["path", channel, directory])
            let ours = ControlSocketPath.path(channel: channel, temporaryDirectory: directory).map { "path " + $0 } ?? "refused"
            TestKit.expectEqual(ours, theirs, "\(channel.debugDescription) in \(directory.debugDescription)")
        }
        TestKit.expectEqual(await InteropServer.once(binary, ["path", "dev", fits]), "path " + fits + "/zhiyi-dev.sock", "103 bytes fit")
        TestKit.expectEqual(await InteropServer.once(binary, ["path", "dev", fits + "d"]), "refused", "104 bytes do not")
    }

    TestKit.test("interop: the payloads decode the same") {
        for payload in [[1, 0, 0, 0, 48, 0, 0, 0], [0, 0, 0, 0, 5, 0, 0, 0, 7, 7], [1, 0, 0, 0, 0, 0, 0], [UInt8]()] as [[UInt8]] {
            let theirs = await InteropServer.once(binary, ["decode-result", hexArgument(payload)])
            let ours = ControlMutationResult.decode(payload).map { "ok \($0.succeeded) \($0.errorCode)" } ?? "refused"
            TestKit.expectEqual(ours, theirs, hex(payload))
        }
        let subscribe = ControlPayload.subscribe(processID: UInt32(getpid()))
        TestKit.expectEqual(await InteropServer.once(binary, ["decode-subscribe", hex(subscribe)]), "ok \(getpid()) 8 0")
    }

    TestKit.test("interop: SocketBackend with the real ControlServer: load, patch, refusal, outside change, requests, restart") {
        let directory = makeSocketDirectory()
        defer { removeSocketDirectory(directory) }
        let path = directory + "/zhiyi-i.sock"
        let initial = #"{"engine":{"page_size":5},"theme":"moon_light"}"#
        guard let server = InteropServer(binary: binary, arguments: ["serve", path, initial]) else {
            return TestKit.fail("the C++ server did not start")
        }
        defer { server.finish() }
        guard await server.ready() else { return TestKit.fail("the C++ server is not ready") }
        var current = server
        defer { current.finish() }
        var options = SocketTest.options()
        options.reconnectMax = 0.2
        let backend = SocketBackend(socketPath: path, options: options)
        defer { backend.stop() }

        TestKit.expectEqual(try? await backend.loadConfig(), SocketTest.json(initial))
        TestKit.expectEqual(backend.latestGeneration, ControlGeneration(epoch: server.epoch, revision: 1), "the server's epoch, read back")
        let collected = Collected(await backend.changes())
        defer { collected.cancel() }

        // The engine normalises: 42 is clamped to 9, and the reply says so.
        let reply = try? await backend.applyPatch(SocketTest.json(#"{"engine":{"page_size":42}}"#))
        TestKit.expectEqual(reply, SocketTest.json(#"{"engine":{"page_size":9},"theme":"moon_light"}"#))
        TestKit.expectEqual(backend.latestGeneration, ControlGeneration(epoch: server.epoch, revision: 2))
        let dumped = await server.ask("dump")
        TestKit.expectEqual(dumped.map { SocketTest.json(String($0.dropFirst("config ".count))) }, reply, "what the server has")
        // A patch that changes nothing publishes no new revision: the reply is the current one.
        TestKit.expectEqual(try? await backend.applyPatch(SocketTest.json(#"{"theme":"moon_light"}"#)), reply)
        TestKit.expectEqual(backend.latestGeneration?.revision, 2)
        // A refusal with an errno of control_error_codes.h.
        TestKit.expectEqual(await SocketTest.error { try await backend.applyPatch(SocketTest.json(#"{"__fail":48}"#)) } as? SettingsError,
                            .serverError(EADDRINUSE))
        // Changed elsewhere (the menu): published to the subscriber.
        let outside = #"{"engine":{"page_size":7},"theme":"moon_dark"}"#
        TestKit.expect(await server.ask("publish " + outside)?.hasPrefix("published") == true)
        TestKit.expect(await eventually { collected.values.last == SocketTest.json(outside) }, "the outside change arrived")

        // Requests on connections of their own.
        let echo = try? await backend.requestJSON(.wordList, SocketTest.json(#"{"operation":"echo","x":1}"#))
        TestKit.expectEqual(echo?.value(at: ["echo", "x"]), .int(1))
        TestKit.expectEqual(await SocketTest.error { try await backend.requestJSON(.wordList, SocketTest.json(#"{"operation":"slow"}"#), timeout: 0.3) }
                                as? SettingsError, .timedOut)
        TestKit.expectEqual(await SocketTest.error { try await backend.request(.userBackup, payload: Array("{}".utf8)) } as? SettingsError,
                            .errno(ECONNRESET), "the server refuses by closing")
        TestKit.expect(await SocketTest.error { try await backend.perform(.clearLearningData) } == nil)
        TestKit.expectEqual(await server.ask("counts"), "counts lexicon=2 clear_pinyin=1 clear_wubi=1 clear_profile=0 patches=3 clear_apps=0")
        // The Privacy page's "Clear statistics" (Windows 1.9.0, kClearProfileStats).
        TestKit.expect(await SocketTest.error { try await backend.perform(.clearProfileStats) } == nil)
        TestKit.expectEqual(await server.ask("counts"), "counts lexicon=3 clear_pinyin=1 clear_wubi=1 clear_profile=1 patches=3 clear_apps=0")
        TestKit.expectEqual(await server.ask("lexicon-fail 5"), "ok")
        TestKit.expectEqual(await SocketTest.error { try await backend.perform(.clearLearningData) } as? SettingsError, .serverError(EIO))
        // ProfileStats::clear failed: the error code reaches the window, nothing is deleted here.
        TestKit.expectEqual(await SocketTest.error { try await backend.perform(.clearProfileStats) } as? SettingsError, .serverError(EIO))
        TestKit.expectEqual(await server.ask("counts"), "counts lexicon=5 clear_pinyin=1 clear_wubi=1 clear_profile=1 patches=3 clear_apps=0")

        // The input method dies (kill -9: its socket file stays) and starts again.
        let oldEpoch = server.epoch
        current.kill9()
        guard let restarted = InteropServer(binary: binary, arguments: ["serve", path, #"{"theme":"restarted"}"#]) else {
            return TestKit.fail("the second C++ server did not start")
        }
        current = restarted
        guard await restarted.ready() else { return TestKit.fail("the second C++ server did not start over the stale socket") }
        TestKit.expect(restarted.epoch != oldEpoch)
        TestKit.expect(await eventually(timeout: 10) { backend.latestGeneration?.epoch == restarted.epoch }, "reconnected to the new server")
        TestKit.expect(await eventually { collected.values.last == SocketTest.json(#"{"theme":"restarted"}"#) })
        TestKit.expectEqual(try? await backend.applyPatch(SocketTest.json(#"{"engine":{"page_size":1}}"#)),
                            SocketTest.json(#"{"engine":{"page_size":3},"theme":"restarted"}"#))
    }

    TestKit.test("interop: the settings model saves through the real ControlServer") {
        let directory = makeSocketDirectory()
        defer { removeSocketDirectory(directory) }
        let path = directory + "/zhiyi-i.sock"
        guard let server = InteropServer(binary: binary, arguments: ["serve", path, ConfigSchema.defaultDocument().serialized()]) else {
            return TestKit.fail("the C++ server did not start")
        }
        defer { server.finish() }
        guard await server.ready() else { return TestKit.fail("the C++ server is not ready") }
        let backend = SocketBackend(socketPath: path, options: SocketTest.options())
        defer { backend.stop() }
        let clock = ManualScheduler()
        let model = ConfigModel(backend: backend, scheduler: clock)
        await model.load()
        TestKit.expectEqual(model.loadState, .ready)
        TestKit.expect(model.set("theme", .string("moon_dark")))
        TestKit.expect(model.set("engine.page_size", .int(7)))
        clock.advance(by: 2)
        await model.flush()
        TestKit.expect(model.failure == nil, "\(String(describing: model.failure))")
        guard let dumped = await server.ask("dump"), dumped.hasPrefix("config ") else { return TestKit.fail("no dump") }
        let saved = SocketTest.json(String(dumped.dropFirst("config ".count)))
        TestKit.expectEqual(saved.value(at: ["theme"]), .string("moon_dark"))
        TestKit.expectEqual(saved.value(at: ["engine", "page_size"]), .int(7))
        TestKit.expectEqual(model.document, saved.strippingNulls(), "the window shows what the input method has")
        backend.stop()
    }

    TestKit.test("interop: word lists and backups through the real codecs, the files handed over in the staging area") {
        let directory = makeSocketDirectory()
        defer { removeSocketDirectory(directory) }
        let path = directory + "/zhiyi-i.sock"
        guard let server = InteropServer(binary: binary, arguments: ["serve", path, #"{"theme":"moon_light"}"#]) else {
            return TestKit.fail("the C++ server did not start")
        }
        defer { server.finish() }
        guard await server.ready() else { return TestKit.fail("the C++ server is not ready") }
        let backend = SocketBackend(socketPath: path, options: SocketTest.options())
        defer { backend.stop() }
        let staging = StagingArea(root: StagingArea.root(forSocketPath: path))
        TestKit.expectEqual(staging.root?.path, directory + "/zhiyi-i-staging", "beside the socket, named after its channel")
        defer { staging.discardAll() }
        /// What the C++ decoder read of the last request ("wordlist <json>" / "backup <json>").
        func last(_ command: String) async -> JSONValue? {
            guard let line = await server.ask("last-" + command), let space = line.firstIndex(of: " ") else { return nil }
            return try? JSONValue.parse(String(line[line.index(after: space)...]))
        }
        func stagedPath(_ value: JSONValue?, endsWith name: String) -> Bool {
            let path = value?.value(at: ["path"])?.stringValue ?? ""
            return path.hasPrefix(directory + "/zhiyi-i-staging/") && path.hasSuffix("/" + name)
        }

        // Word lists: a file with a name that is not ASCII, previewed and imported from its staged copy.
        let lists = WordListsController(requester: backend, staging: staging)
        await lists.load()
        TestKit.expect(lists.loaded && lists.fileLists.isEmpty && lists.prompt == nil, "\(String(describing: lists.prompt))")
        let source = makeTemporaryDirectory("interop-lists")
        let file = source.appendingPathComponent("常用 词库 ①.txt")
        writeFile("你好\n世界\n~朝阳\n", to: file)
        await lists.beginImport(from: file)
        guard case .confirmImport? = lists.prompt else { return TestKit.fail("no question: \(String(describing: lists.prompt))") }
        let preview = await last("wordlist")
        TestKit.expectEqual(preview?.value(at: ["operation"]), .string("preview"))
        TestKit.expect(stagedPath(preview, endsWith: "常用 词库 ①.txt"), "the C++ side read the staged copy: \(String(describing: preview))")
        TestKit.expectEqual(FilesTest.staged(staging).count, 1, "the copy waits for the answer")
        await lists.confirmImport()
        TestKit.expectEqual(lists.prompt, nil)
        TestKit.expectEqual(lists.fileLists.map(\.name), ["常用 词库 ①"])
        TestKit.expectEqual(lists.fileLists.first?.read, 3)
        TestKit.expectEqual(lists.fileLists.first?.guessed, 1)
        let imported = await last("wordlist")
        TestKit.expectEqual(imported?.value(at: ["operation"]), .string("import"))
        TestKit.expect(stagedPath(imported, endsWith: "常用 词库 ①.txt"))
        TestKit.expectEqual(FilesTest.staged(staging), [], "the copy is deleted")
        // The same file again: the C++ side names the list that has it.
        await lists.beginImport(from: file)
        TestKit.expectEqual(lists.prompt, .failed(.key("wordlists.error_duplicate", named: ["name": .literal("常用 词库 ①")])))
        TestKit.expectEqual(FilesTest.staged(staging), [])
        // The switch, the readings, Remove: the id and the flag as the C++ decoder read them.
        guard let id = lists.fileLists.first?.id else { return TestKit.fail("no list") }
        await lists.setEnabled(id, false)
        TestKit.expectEqual(await last("wordlist"), SocketTest.json(#"{"operation":"set_enabled","path":"","id":"\#(id)","enabled":false}"#))
        TestKit.expectEqual(lists.fileLists.first?.enabled, false)
        lists.openList(id)
        guard case let .edit(shown)? = lists.myWordsDialog else { return TestKit.fail("Manage opened nothing") }
        await shown.showReadings()
        guard case .readings? = shown.prompt else { return TestKit.fail("no readings: \(String(describing: shown.prompt))") }
        lists.myWordsDialog = nil
        TestKit.expectEqual(try? await backend.guessedReadings(id: id).map(\.text), ["朝阳"])
        lists.askRemove(id)
        await lists.remove(id)
        TestKit.expectEqual(await last("wordlist"), SocketTest.json(#"{"operation":"remove","path":"","id":"\#(id)","enabled":true}"#))
        TestKit.expect(lists.fileLists.isEmpty && lists.prompt == nil, "\(String(describing: lists.prompt))")
        // A mixed file, through the input method's own list tools (mac/core/list_tools.cc, Windows 1.9.6): the
        // lines it asks about, a place, the import, its groups, one changed, and the list replaced.
        let grouped = source.appendingPathComponent("表情.txt")
        writeFile("开心\t开心😄 😄\n难过\t难过\n", to: grouped)
        await lists.beginImport(from: grouped)
        guard case let .mixed(rows)? = lists.myWordsDialog, let place = rows.rows.first(where: { $0.word != nil }) else {
            return TestKit.fail("not a mixed file: \(String(describing: lists.prompt)) \(String(describing: lists.myWordsDialog?.id))")
        }
        TestKit.expectEqual(place.word, "难过")
        rows.place(place, at: 3)
        await rows.preview()
        TestKit.expect(rows.finished, "\(String(describing: rows.failure))")
        await lists.closeMyWordsDialog()
        lists.dialogIsGone()
        guard case .confirmImport? = lists.prompt else { return TestKit.fail("no question: \(String(describing: lists.prompt))") }
        await lists.confirmImport()
        TestKit.expect(lists.prompt == nil, "\(String(describing: lists.prompt))")
        guard let kept = lists.fileLists.first else { return TestKit.fail("no list") }
        TestKit.expectEqual([kept.groups, kept.followers, kept.positions], [2, 2, 1])
        lists.openList(kept.id)
        guard case let .groups(groups)? = lists.myWordsDialog else { return TestKit.fail("not the groups") }
        await groups.reload()
        TestKit.expect(groups.prompt == nil, "\(String(describing: groups.prompt))")
        TestKit.expectEqual(Set(groups.groups.map(\.word)), ["开心", "难过"])
        TestKit.expectEqual(groups.groups.first { $0.word == "开心" }?.items, ["开心😄", "😄"])
        groups.select(groups.groups.firstIndex { $0.word == "开心" })
        await lists.openGroup()
        guard case let .group(edit, _)? = lists.myWordsDialog else { return TestKit.fail("no group open") }
        edit.position = 5
        await edit.save()
        TestKit.expect(edit.finished, "\(String(describing: edit.prompt))")
        await lists.closeMyWordsDialog()
        await groups.reload()
        TestKit.expectEqual(groups.groups.first { $0.word == "开心" }?.position, 5)
        await lists.closeMyWordsDialog()
        await lists.beginImport(from: grouped, replacing: kept.id)
        guard case let .mixed(again)? = lists.myWordsDialog else { return TestKit.fail("not mixed: \(String(describing: lists.prompt))") }
        TestKit.expectEqual(again.rows.map { again.position(of: $0) }, [3], "the place it had")
        await again.preview()
        await lists.closeMyWordsDialog()
        lists.dialogIsGone()
        guard case .confirmReplace? = lists.prompt else { return TestKit.fail("no question: \(String(describing: lists.prompt))") }
        await lists.confirmImport()
        TestKit.expect(lists.prompt == nil && lists.fileLists.map(\.id) == [kept.id], "\(String(describing: lists.prompt))")
        let after = try? await backend.queryGroups(id: kept.id, query: "", offset: 0)
        TestKit.expectEqual(after?.groups.first { $0.word == "开心" }?.position, 5, "also of a line that was not asked about")
        await lists.remove(kept.id)
        // Templates: the forms the date editor writes are ones the engine reads.
        for text in ["${let d = weekday(1, 2)}", "${let d = addDays(today(), -30)}"] {
            let answer = try? await backend.evaluateTemplate(text: text, outputs: [#"${format(d, "YYYY-MM-DD")}"#, #"$$ ${format(d, "M月D日 dddd")}!"#],
                                                             date: "2026-12-31")
            TestKit.expectEqual(answer?.problem, nil, text)
            TestKit.expectEqual(answer?.texts, text.contains("weekday") ? ["2027-01-05", "$ 1月5日 星期二!"] : ["2026-12-01", "$ 12月1日 星期二!"])
        }
        for language in ["zh-CN", "zh-TW", "en-US"] {
            let strings = UIStrings.load(language: language, from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
            let outputs = TemplateSource.formats(strings).map { TemplateSource.output(.init(format: $0.format)) }
            let answer = try? await backend.evaluateTemplate(text: "${let d = weekday(0, 1)}", outputs: outputs)
            TestKit.expect(answer?.problem == nil && answer?.texts.count == outputs.count, "\(language): \(String(describing: answer))")
        }
        let wrong = try? await backend.evaluateTemplate(text: "", outputs: ["a", "${x}"])
        TestKit.expect(wrong?.problem?.output == 2 && wrong?.problem?.key.hasPrefix("phrases.template_error_") == true, "\(String(describing: wrong))")
        TestKit.expect(await SocketTest.error { try await backend.perform(.clearAppLanguages) } == nil)
        TestKit.expect(await server.ask("counts")?.hasSuffix("clear_apps=1") == true)
        // What a file left out and why, the tables it misses (Windows 1.9.3), through the C++ codec.
        let mixed = source.appendingPathComponent("mixed.txt")
        writeFile("你好\n!one\n!two\n?长安\n@地名\n", to: mixed)
        var leftOut = WordListInfo()
        leftOut.skips = [WordListSkip(reason: "format", count: 2, example: "one")]
        leftOut.missingTables = ["地名"]
        leftOut.unusedPinyin = WordListSkip(count: 1, example: "长安")
        let mixedAnswer = try? await backend.previewWordList(path: mixed.path)
        TestKit.expectEqual(mixedAnswer?.list.skips, leftOut.skips)
        TestKit.expectEqual(mixedAnswer?.list.missingTables, leftOut.missingTables)
        TestKit.expectEqual(mixedAnswer?.list.unusedPinyin, leftOut.unusedPinyin)
        TestKit.expectEqual(mixedAnswer?.list.invalid, 2)
        let tablesOnly = source.appendingPathComponent("tables.txt")
        writeFile("@地名\n", to: tablesOnly)
        let noWords = await SocketTest.error { try await backend.previewWordList(path: tablesOnly.path) } as? WordListRefusal
        TestKit.expectEqual(noWords?.code, WordListOps.errorNoWords)
        TestKit.expectEqual(noWords?.list.missingTables, ["地名"], "a refusal says what the file held")
        // A box of a file: `more` reaches the input method; a box typed in has none.
        _ = try? await backend.addWords("more one", more: true)
        TestKit.expectEqual(await last("wordlist")?.value(at: ["more"]), .bool(true))
        _ = try? await backend.addWords("more two")
        TestKit.expectEqual(await last("wordlist")?.value(at: ["more"]), nil)
        // Refusals with the C++ codes.
        let unknown = await SocketTest.error { try await backend.removeWordList(id: "list-99") } as? WordListRefusal
        TestKit.expectEqual(unknown?.code, Int(ENODATA))
        let missing = await SocketTest.error { try await backend.previewWordList(path: directory + "/nothing.txt") } as? WordListRefusal
        TestKit.expectEqual(missing?.code, Int(ENOENT))

        guard await server.ask("features") == "features wordlist backup" else {
            // build_settings.sh builds the server without shared/include: the backup codec is left out.
            print("interop: the backup requests SKIPPED (the C++ server was built without the backup codec)")
            return
        }
        // Backups: export written by the C++ side into the staging area, moved to the chosen file.
        let model = ConfigModel(backend: backend, scheduler: ManualScheduler())
        await model.load()
        let documents = makeTemporaryDirectory("interop-documents")
        let backup = BackupController(requester: backend, staging: staging, folders: InMemoryFolderMemory(), model: model,
                                      defaultFolder: documents)
        let target = documents.appendingPathComponent("备份 ①.zhiyi-backup")
        await backup.export(to: target)
        TestKit.expectEqual(backup.prompt, .exported(path: target.path))
        let written = (try? String(contentsOf: target, encoding: .utf8)) ?? ""
        TestKit.expect(written.hasPrefix("ZHIYI-INTEROP-BACKUP\n") && written.contains("moon_light"), written)
        let exported = await last("backup")
        TestKit.expectEqual(exported?.value(at: ["operation"]), .string("export"))
        TestKit.expectEqual(exported?.value(at: ["components"]), .int(4063), "the portable components")
        TestKit.expect(stagedPath(exported, endsWith: "export.zhiyi-backup"), "the fixed name: \(String(describing: exported))")
        TestKit.expectEqual(FilesTest.staged(staging), [])
        // The C++ side writes with the input method's writer, which makes a longer name beside the
        // one it is given: a name at the limit cannot be written at all...
        let tooLong = NameTest.units255(".zhiyi-backup")
        guard let slot = try? staging.slot(named: tooLong) else { return TestKit.fail("no slot") }
        TestKit.expectEqual(await SocketTest.error { _ = try await backend.exportBackup(path: slot.path) } as? SettingsError,
                            .serverError(ENAMETOOLONG), "the writer needs room beside the name")
        staging.discard(slot)
        // ...and a chosen file of such a name is exported all the same.
        for name in [tooLong, NameTest.bytes255(".zhiyi-backup")] {
            let long = documents.appendingPathComponent(name)
            await backup.export(to: long)
            TestKit.expectEqual(backup.prompt, .exported(path: long.path), "\(name.utf16.count) units")
            TestKit.expect(readText(long.path).hasPrefix("ZHIYI-INTEROP-BACKUP\n"), "\(name.utf16.count) units")
            TestKit.expectEqual(FilesTest.staged(staging), [])
        }
        // A word list whose name would not fit decomposed: the C++ side opens the staged copy.
        let korean = String(repeating: "\u{d55c}", count: 100) + ".txt"
        let koreanFolder = makeTemporaryDirectory("interop-korean")
        guard let pickedKorean = NameTest.make(korean, in: koreanFolder, contents: "朝阳\n") else {
            return TestKit.fail("the file could not be made")
        }
        await lists.beginImport(from: pickedKorean)
        guard case .confirmImport? = lists.prompt else {
            return TestKit.fail("a long Korean name: \(String(describing: lists.prompt).prefix(80))")
        }
        let previewed = await last("wordlist")?.value(at: ["path"])?.stringValue ?? ""
        TestKit.expectEqual(NameTest.nameBytes(previewed), Array(korean.utf8), "the name's bytes reach the input method")
        lists.cancelImport()
        TestKit.expectEqual(FilesTest.staged(staging), [])
        // Import: inspected, asked, imported, all from the staged copy.
        await backup.beginImport(from: target)
        guard case .confirmImport? = backup.prompt else { return TestKit.fail("no question: \(String(describing: backup.prompt))") }
        let inspected = await last("backup")
        TestKit.expectEqual(inspected?.value(at: ["operation"]), .string("inspect"))
        TestKit.expect(stagedPath(inspected, endsWith: "备份 ①.zhiyi-backup"))
        backup.confirmImport()
        TestKit.expectEqual(backup.prompt, .backupFirst)
        await backup.importWithoutBackup()
        TestKit.expectEqual(backup.prompt, .imported)
        let importedBackup = await last("backup")
        TestKit.expectEqual(importedBackup?.value(at: ["operation"]), .string("import"))
        TestKit.expectEqual(importedBackup?.value(at: ["components"]), .int(4063))
        TestKit.expectEqual(FilesTest.staged(staging), [])
        // What a backup and an import left out, by reason, through the C++ codec.
        let problems: BackupProblems = ["broken": ["tables\\坏"], "in_use": ["a", "b"]]
        _ = try? await backend.applyPatch(SocketTest.json(#"{"interop_problems":{"broken":["tables\\坏"],"in_use":["a","b"]}}"#))
        let partial = documents.appendingPathComponent("partial.zhiyi-backup")
        await backup.export(to: partial)
        TestKit.expectEqual(backup.prompt, .exported(path: partial.path, leftOut: problems))
        await backup.beginImport(from: partial)
        backup.confirmImport()
        await backup.backUpFirst(to: documents.appendingPathComponent("before.zhiyi-backup"))
        guard case .backupLeftOut? = backup.prompt else { return TestKit.fail("no question: \(String(describing: backup.prompt))") }
        TestKit.expectEqual(await last("backup")?.value(at: ["operation"]), .string("export"), "nothing imported yet")
        await backup.importWithoutBackup()
        TestKit.expectEqual(await last("backup")?.value(at: ["operation"]), .string("import"))
        TestKit.expectEqual(backup.prompt, .imported)
        let note = backup.importedMessage
        TestKit.expect("\(note)".contains("backup.import_left_out") && "\(note)".contains("tables/坏"), "\(note)")
        // A file that is not a backup: EILSEQ from the C++ side, the "not a backup" text here.
        let bad = documents.appendingPathComponent("bad.zhiyi-backup")
        writeFile("not a backup\n", to: bad)
        await backup.beginImport(from: bad)
        TestKit.expectEqual(backup.prompt, .failed(.key("backup.import_invalid")))
        TestKit.expectEqual(FilesTest.staged(staging), [])
        TestKit.expectEqual(await SocketTest.error { try await backend.inspectBackup(path: directory + "/nothing.zhiyi-backup") } as? SettingsError,
                            .serverError(ENOENT))
    }
}
