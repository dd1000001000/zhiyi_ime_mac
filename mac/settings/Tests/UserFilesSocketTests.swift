// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The backup and word list requests over the real socket (SocketBackend against FakeControlServer):
// the bytes of every request (read here with JSONSerialization, not with the code under test), the
// answers decoded and refused, the 60 s of the backup requests, and the staging area seen from the
// input method's side: the staged copy is in place under its own name when the server reads it, an
// export is written by the server into the staging area and lands where the user chose, and the
// staging area is empty again after a success, a refusal and a cancel.

import Darwin
import Foundation

@MainActor
enum FilesSocket {
    /// Read once and only on the main actor ([String: Any] is not Sendable).
    struct Taken: @unchecked Sendable {
        let peer: FakePeer
        let type: UInt16
        let object: [String: Any]
        let text: String
        var path: String { object["path"] as? String ?? "" }
    }

    /// The next request connection's frame, nil when none came.
    static func take(_ server: FakeControlServer, timeout: TimeInterval = 5) async -> Taken? {
        guard let peer = await server.accept(timeout: timeout) else { return nil }
        guard let frame = await peer.readFrame(timeout: timeout) else { peer.close(); return nil }
        let object = (try? JSONSerialization.jsonObject(with: Data(frame.payload))) as? [String: Any] ?? [:]
        return Taken(peer: peer, type: frame.type, object: object, text: frame.text)
    }

    /// Answers with the result type of the request (request type + 1) and closes.
    static func answer(_ taken: Taken, _ json: String) async {
        await taken.peer.write(TestFrame.bytes(type: taken.type + 1, payload: Array(json.utf8)))
        taken.peer.close()
    }

    static func same(_ object: [String: Any], _ expected: [String: Any]) -> Bool {
        NSDictionary(dictionary: object).isEqual(to: expected)
    }

    static let summary = #"{"format_version":2,"components":4063,"app_version":"1.7.4","created_at_utc":"2026-10-07T06:30:00Z","entry_count":5,"total_size":3000000}"#
    static let summaryValue = BackupSummary(formatVersion: 2, components: 4063, appVersion: "1.7.4",
                                            createdAtUTC: "2026-10-07T06:30:00Z", entryCount: 5, totalSize: 3_000_000)

    static func session(_ edit: (inout SocketBackendOptions) -> Void = { _ in }) -> (String, FakeControlServer, SocketBackend)? {
        let directory = makeSocketDirectory()
        guard let server = FakeControlServer(directory: directory) else {
            removeSocketDirectory(directory)
            TestKit.fail("no fake server")
            return nil
        }
        return (directory, server, SocketBackend(socketPath: server.path, options: SocketTest.options(edit)))
    }
}

@MainActor
func registerUserFilesSocketTests() {
    TestKit.test("files socket: every backup and word list request is the JSON of the C++ encoders, and the answers decode") {
        guard let (directory, server, backend) = FilesSocket.session() else { return }
        defer { backend.stop(); server.shutdownListener(); removeSocketDirectory(directory) }
        let path = "/private/var/folders/x/T/zhiyi-dev-staging/U/词库 ①.txt"

        let inspect = Task { try await backend.inspectBackup(path: path) }
        guard let t1 = await FilesSocket.take(server) else { return TestKit.fail("no inspect") }
        TestKit.expectEqual(t1.type, 10)
        TestKit.expect(FilesSocket.same(t1.object, ["operation": "inspect", "path": path]), t1.text)
        await FilesSocket.answer(t1, #"{"operation":"inspect","succeeded":true,"error_code":0,"summary":\#(FilesSocket.summary)}"#)
        TestKit.expectEqual(try? await inspect.value, FilesSocket.summaryValue)

        let export = Task { try await backend.exportBackup(path: path) }
        guard let t2 = await FilesSocket.take(server) else { return TestKit.fail("no export") }
        TestKit.expect(FilesSocket.same(t2.object, ["operation": "export", "path": path, "components": 4063]), t2.text)
        await FilesSocket.answer(t2, #"{"operation":"export","succeeded":true,"error_code":0,"summary":\#(FilesSocket.summary),"problems":{"broken":["skins\\mine","…"]}}"#)
        TestKit.expectEqual(try? await export.value, BackupExportResult(summary: FilesSocket.summaryValue, problems: ["broken": ["skins\\mine", "…"]]))

        let importing = Task { try await backend.importBackup(path: path) }
        guard let t3 = await FilesSocket.take(server) else { return TestKit.fail("no import") }
        TestKit.expect(FilesSocket.same(t3.object, ["operation": "import", "path": path, "components": 4063]), t3.text)
        await FilesSocket.answer(t3, #"{"operation":"import","succeeded":true,"error_code":0,"summary":\#(FilesSocket.summary),"imported_count":12,"skipped_count":3,"problems":{"no_room":["a"],"bad_lines":["phrases.ini (2)"]}}"#)
        TestKit.expectEqual(try? await importing.value, BackupImportResult(summary: FilesSocket.summaryValue, importedCount: 12, skippedCount: 3,
                                                                           problems: ["no_room": ["a"], "bad_lines": ["phrases.ini (2)"]]))

        let list = #"{"id":"list-1","name":"地名","format":"scel","language":"zh","imported_at":"2026-12-01 10:00","enabled":false,"read":9,"added":7,"existing":1,"invalid":1,"pinyin":7,"wubi":2,"guessed":3}"#
        let listValue = WordListInfo(id: "list-1", name: "地名", format: "scel", language: "zh", importedAt: "2026-12-01 10:00", enabled: false,
                                     read: 9, added: 7, existing: 1, invalid: 1, pinyin: 7, wubi: 2, guessed: 3)
        let lists = Task { try await backend.wordLists() }
        guard let t4 = await FilesSocket.take(server) else { return TestKit.fail("no list") }
        TestKit.expectEqual(t4.type, 12)
        TestKit.expectEqual(t4.text, #"{"operation":"list"}"#)
        await FilesSocket.answer(t4, #"{"operation":"list","succeeded":true,"error_code":0,"lists":[\#(list)]}"#)
        TestKit.expectEqual(try? await lists.value, [listValue])

        let preview = Task { try await backend.previewWordList(path: path) }
        guard let t5 = await FilesSocket.take(server) else { return TestKit.fail("no preview") }
        TestKit.expect(FilesSocket.same(t5.object, ["operation": "preview", "path": path]), t5.text)
        var previewed = listValue
        previewed.fileName = "词库 ①.txt"
        previewed.skips = [WordListSkip(reason: "code", count: 2, example: "长安 chang"), WordListSkip(reason: "repeated", count: 1, example: "x")]
        previewed.missingTables = ["base", "…"]
        previewed.unusedPinyin = WordListSkip(count: 4, example: "嗯")
        await FilesSocket.answer(t5, #"{"operation":"preview","succeeded":true,"error_code":0,"lists":[],"list":\#(list.dropLast()),"file_name":"词库 ①.txt","skips":[["code",2,"长安 chang"],["repeated",1,"x"]],"missing_tables":["base","…"],"unused_pinyin":[4,"嗯"]}}"#)
        TestKit.expectEqual(try? await preview.value.list, previewed)

        let imported = Task { try await backend.importWordList(path: path) }
        guard let t6 = await FilesSocket.take(server) else { return TestKit.fail("no import") }
        TestKit.expect(FilesSocket.same(t6.object, ["operation": "import", "path": path]), t6.text)
        await FilesSocket.answer(t6, #"{"operation":"import","succeeded":true,"error_code":0,"lists":[\#(list)],"list":\#(list)}"#)
        TestKit.expectEqual(try? await imported.value, [listValue])

        let enable = Task { try await backend.setWordList(id: "list-1", enabled: true) }
        guard let t7 = await FilesSocket.take(server) else { return TestKit.fail("no set_enabled") }
        TestKit.expectEqual(t7.text, #"{"enabled":true,"id":"list-1","operation":"set_enabled"}"#, "a boolean, not 1")
        await FilesSocket.answer(t7, #"{"operation":"set_enabled","succeeded":true,"error_code":0,"lists":[]}"#)
        TestKit.expectEqual(try? await enable.value, [])

        let remove = Task { try await backend.removeWordList(id: "list-1") }
        guard let t8 = await FilesSocket.take(server) else { return TestKit.fail("no remove") }
        TestKit.expect(FilesSocket.same(t8.object, ["operation": "remove", "id": "list-1"]), t8.text)
        await FilesSocket.answer(t8, #"{"operation":"remove","succeeded":true,"error_code":0,"lists":[]}"#)
        TestKit.expectEqual(try? await remove.value, [])

        let guessed = Task { try await backend.guessedReadings(id: "list-1") }
        guard let t9 = await FilesSocket.take(server) else { return TestKit.fail("no guessed") }
        TestKit.expect(FilesSocket.same(t9.object, ["operation": "guessed", "id": "list-1"]), t9.text)
        await FilesSocket.answer(t9, #"{"operation":"guessed","succeeded":true,"error_code":0,"lists":[],"words":[["朝阳","zhao yang"],["长安","chang an"]]}"#)
        let words = (try? await guessed.value) ?? []
        TestKit.expectEqual(words.map(\.text), ["朝阳", "长安"])
        TestKit.expectEqual(words.map(\.pinyin), ["zhao yang", "chang an"])

        // Refused before anything is sent: an empty or too long path, an empty or too long id.
        TestKit.expectEqual(await SocketTest.error { try await backend.inspectBackup(path: "") } as? SettingsError, .errno(ENAMETOOLONG, path: ""))
        let long = "/" + String(repeating: "a", count: 32768)
        TestKit.expectEqual(await SocketTest.error { try await backend.previewWordList(path: long) } as? SettingsError, .errno(ENAMETOOLONG, path: long))
        TestKit.expectEqual(await SocketTest.error { try await backend.removeWordList(id: String(repeating: "i", count: 65)) } as? SettingsError, .errno(EINVAL))
        TestKit.expectEqual(await SocketTest.error { try await backend.setWordList(id: "", enabled: true) } as? SettingsError, .errno(EINVAL))
        TestKit.expect(await server.noConnection(within: 0.2), "nothing sent")
    }

    TestKit.test("files socket: refusals carry the input method's code; answers of the wrong shape are protocol errors") {
        guard let (directory, server, backend) = FilesSocket.session() else { return }
        defer { backend.stop(); server.shutdownListener(); removeSocketDirectory(directory) }
        func backupAnswer(_ json: String) async -> Error? {
            let call = Task { try await backend.importBackup(path: "/p") }
            guard let taken = await FilesSocket.take(server) else { return SocketTest.StillWaiting(seconds: 0) }
            await FilesSocket.answer(taken, json)
            return await SocketTest.error { try await call.value }
        }
        func listAnswer(_ json: String) async -> Error? {
            let call = Task { try await backend.importWordList(path: "/p.txt") }
            guard let taken = await FilesSocket.take(server) else { return SocketTest.StillWaiting(seconds: 0) }
            await FilesSocket.answer(taken, json)
            return await SocketTest.error { try await call.value }
        }
        TestKit.expectEqual(await backupAnswer(#"{"operation":"import","succeeded":false,"error_code":48}"#) as? SettingsError, .serverError(EADDRINUSE))
        TestKit.expectEqual(await backupAnswer(#"{"operation":"import","succeeded":false,"error_code":0}"#) as? SettingsError, .rejected)
        for bad in [#"{"operation":"export","succeeded":true,"error_code":0,"summary":\#(FilesSocket.summary)}"#,  // another operation
                    #"{"operation":"import","succeeded":1,"error_code":0}"#,
                    #"{"operation":"import","succeeded":true,"error_code":-1}"#,
                    #"{"operation":"import","succeeded":true,"error_code":0}"#,                                        // no summary
                    #"{"operation":"import","succeeded":true,"error_code":0,"summary":{"format_version":1}}"#,        // half a summary
                    // every member but one number (the C++ decoder reads each with .at())
                    #"{"operation":"import","succeeded":true,"error_code":0,"summary":{"format_version":2,"components":4063,"app_version":"1.7.4","created_at_utc":"2026-10-07T06:30:00Z","entry_count":5}}"#,
                    #"{"operation":"import","succeeded":true,"error_code":0,"summary":{"format_version":2,"components":4063,"app_version":"1.7.4","created_at_utc":"2026-10-07T06:30:00Z","entry_count":-5,"total_size":1}}"#,
                    #"{"operation":"import","succeeded":true,"error_code":0,"summary":\#(FilesSocket.summary),"imported_count":"x"}"#,
                    #"{"operation":"import","succeeded":true,"error_code":0,"summary":\#(FilesSocket.summary),"problems":{"broken":"a"}}"#,
                    #"{"operation":"import","succeeded":true,"error_code":0,"summary":\#(FilesSocket.summary),"problems":[]}"#,
                    #"[1]"#] {
            guard case SettingsError.malformedReply? = await backupAnswer(bad) as? SettingsError else {
                TestKit.fail("not a protocol error: \(bad)")
                continue
            }
        }
        TestKit.expectEqual(await listAnswer(#"{"operation":"import","succeeded":false,"error_code":536870919,"existing_name":"旧表","list":{"language":"zh"}}"#)
                                as? WordListRefusal, WordListRefusal(code: WordListOps.errorDuplicate, existingName: "旧表", language: "zh",
                                                                     list: WordListInfo(language: "zh")))
        let nothing = await listAnswer(#"{"operation":"import","succeeded":false,"error_code":\#(WordListOps.errorNoWords),"list":{"language":"zh","invalid":2,"skips":[["text",2,"a"]]}}"#)
        TestKit.expectEqual((nothing as? WordListRefusal)?.list.skips, [WordListSkip(reason: "text", count: 2, example: "a")])
        for bad in [#"{"operation":"import","succeeded":true,"error_code":0,"lists":{}}"#,
                    #"{"operation":"import","succeeded":true,"error_code":0,"lists":[{"enabled":"yes"}]}"#,
                    #"{"operation":"import","succeeded":true,"error_code":0,"lists":[{"added":-3}]}"#,
                    #"{"operation":"import","succeeded":true,"error_code":0,"lists":[{"name":5}]}"#,
                    #"{"operation":"import","succeeded":true,"error_code":0,"lists":[{"skips":[["code",-1,"a"]]}]}"#,
                    #"{"operation":"import","succeeded":true,"error_code":0,"lists":[{"skips":[["code"]]}]}"#,
                    #"{"operation":"import","succeeded":true,"error_code":0,"lists":[{"missing_tables":[1]}]}"#,
                    #"{"operation":"import","succeeded":true,"error_code":0,"lists":[{"unused_pinyin":["a"]}]}"#,
                    #"{"operation":"list","succeeded":true,"error_code":0,"lists":[]}"#] {
            guard case SettingsError.malformedReply? = await listAnswer(bad) as? SettingsError else {
                TestKit.fail("not a protocol error: \(bad)")
                continue
            }
        }
        // Nobody listens: not running (after connectTimeout, as every request).
        server.shutdownListener()
        let quick = SocketBackend(socketPath: server.path, options: SocketTest.options { $0.connectTimeout = 0.2 })
        TestKit.expectEqual(await SocketTest.error { try await quick.wordLists() } as? SettingsError, .serverUnavailable)
    }

    TestKit.test("files socket: backup requests wait 60 s, not the default answer time; word lists the default") {
        guard let (directory, server, backend) = FilesSocket.session({ $0.requestTimeout = 0.3 }) else { return }
        defer { backend.stop(); server.shutdownListener(); removeSocketDirectory(directory) }
        let inspect = Task { try await backend.inspectBackup(path: "/p") }
        guard let taken = await FilesSocket.take(server) else { return TestKit.fail("no request") }
        try? await Task.sleep(nanoseconds: 1_000_000_000)  // past the default answer time of 0.3 s
        await FilesSocket.answer(taken, #"{"operation":"inspect","succeeded":true,"error_code":0,"summary":\#(FilesSocket.summary)}"#)
        TestKit.expectEqual(try? await inspect.value, FilesSocket.summaryValue, "the answer after 1 s was waited for")
        // Its own timeout is honoured.
        let started = Date()
        let short = Task { try await backend.exportBackup(path: "/p", timeout: 0.3) }
        guard let silent = await FilesSocket.take(server) else { return TestKit.fail("no request") }
        TestKit.expectEqual(await SocketTest.error { try await short.value } as? SettingsError, .timedOut)
        TestKit.expect(Date().timeIntervalSince(started) >= 0.25)
        silent.peer.close()
        // A word list request has the backend's answer time.
        let lists = Task { try await backend.wordLists() }
        guard let quiet = await FilesSocket.take(server) else { return TestKit.fail("no request") }
        TestKit.expectEqual(await SocketTest.error(within: 5) { try await lists.value } as? SettingsError, .timedOut)
        quiet.peer.close()
    }

    TestKit.test("files socket: the staged copy is in place under its own name when the input method reads it, and gone after") {
        guard let (directory, server, backend) = FilesSocket.session() else { return }
        defer { backend.stop(); server.shutdownListener(); removeSocketDirectory(directory) }
        let fake = FakeBackend()
        let model = ConfigModel(backend: fake, scheduler: ManualScheduler())
        await model.load()
        let staging = StagingArea(root: StagingArea.root(forSocketPath: server.path))
        TestKit.expectEqual(staging.root?.path, directory + "/zhiyi-t-staging", "beside the socket")
        let documents = makeTemporaryDirectory("docs")
        let backup = BackupController(requester: backend, staging: staging, folders: InMemoryFolderMemory(), model: model,
                                      defaultFolder: documents)
        let picked = documents.appendingPathComponent("旧电脑 备份 ①.zhiyi-backup")
        writeFile("backup bytes", to: picked)

        // Success: the server (the input method) reads the copy at the path it was given.
        let begin = Task { await backup.beginImport(from: picked) }
        guard let inspect = await FilesSocket.take(server) else { return TestKit.fail("no inspect") }
        TestKit.expect(inspect.path.hasPrefix(directory + "/zhiyi-t-staging/"), inspect.path)
        TestKit.expectEqual((inspect.path as NSString).lastPathComponent, "旧电脑 备份 ①.zhiyi-backup")
        TestKit.expectEqual(FileManager.default.contents(atPath: inspect.path), "backup bytes".data(using: .utf8), "the copy is there")
        TestKit.expectEqual(FilesTest.mode((inspect.path as NSString).deletingLastPathComponent), 0o700)
        await FilesSocket.answer(inspect, #"{"operation":"inspect","succeeded":true,"error_code":0,"summary":\#(FilesSocket.summary)}"#)
        await begin.value
        TestKit.expectEqual(backup.prompt?.isConfirmImport, true)
        backup.confirmImport()
        let importing = Task { await backup.importWithoutBackup() }
        guard let imported = await FilesSocket.take(server) else { return TestKit.fail("no import") }
        TestKit.expectEqual(imported.path, inspect.path)
        TestKit.expect(FileManager.default.fileExists(atPath: imported.path), "still there for the import")
        await FilesSocket.answer(imported, #"{"operation":"import","succeeded":true,"error_code":0,"summary":\#(FilesSocket.summary),"imported_count":1,"skipped_count":0}"#)
        await importing.value
        TestKit.expectEqual(backup.prompt, .imported)
        TestKit.expectEqual(FilesTest.staged(staging), [], "gone after a success")

        // Refused: gone too.
        let refused = Task { await backup.beginImport(from: picked) }
        guard let no = await FilesSocket.take(server) else { return TestKit.fail("no inspect") }
        TestKit.expect(FileManager.default.fileExists(atPath: no.path))
        await FilesSocket.answer(no, #"{"operation":"inspect","succeeded":false,"error_code":84}"#)
        await refused.value
        TestKit.expectEqual(backup.prompt, .failed(.key("backup.import_invalid")))
        TestKit.expectEqual(FilesTest.staged(staging), [], "gone after a refusal")

        // Cancelled while the input method reads it: gone, and the connection is closed.
        let cancelled = Task { await backup.beginImport(from: picked) }
        guard let waiting = await FilesSocket.take(server) else { return TestKit.fail("no inspect") }
        TestKit.expect(FileManager.default.fileExists(atPath: waiting.path))
        cancelled.cancel()
        await cancelled.value
        TestKit.expect(await waiting.peer.closedByClient(within: 3) != nil, "the request's connection ends")
        waiting.peer.close()
        TestKit.expectEqual(backup.prompt, nil)
        TestKit.expectEqual(FilesTest.staged(staging), [], "gone after a cancel")
        TestKit.expect(FileManager.default.fileExists(atPath: picked.path), "the user's file is never touched")
    }

    TestKit.test("files socket: an export is written by the input method into the staging area and lands under a free name") {
        guard let (directory, server, backend) = FilesSocket.session() else { return }
        defer { backend.stop(); server.shutdownListener(); removeSocketDirectory(directory) }
        let model = ConfigModel(backend: FakeBackend(), scheduler: ManualScheduler())
        await model.load()
        let staging = StagingArea(root: StagingArea.root(forSocketPath: server.path))
        let documents = makeTemporaryDirectory("docs")
        let backup = BackupController(requester: backend, staging: staging, folders: InMemoryFolderMemory(), model: model,
                                      defaultFolder: documents)
        backup.now = { Date(timeIntervalSince1970: 1_791_441_000) }
        backup.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        writeFile("an older backup", to: documents.appendingPathComponent("知意输入法备份-20261008-1430.zhiyi-backup"))
        let name = backup.proposedName(prefix: "知意输入法备份-", in: backup.startFolder)
        TestKit.expectEqual(name, "知意输入法备份-20261008-1430 (2).zhiyi-backup")
        let destination = documents.appendingPathComponent(name)
        let export = Task { await backup.export(to: destination) }
        guard let taken = await FilesSocket.take(server) else { return TestKit.fail("no export") }
        TestKit.expect(taken.path.hasPrefix(directory + "/zhiyi-t-staging/") && taken.path.hasSuffix("/export.zhiyi-backup"), taken.path)
        TestKit.expect(!FileManager.default.fileExists(atPath: taken.path), "nothing there before the input method writes")
        TestKit.expect(FileManager.default.createFile(atPath: taken.path, contents: Data("exported".utf8)), "the input method can write there")
        await FilesSocket.answer(taken, #"{"operation":"export","succeeded":true,"error_code":0,"summary":\#(FilesSocket.summary)}"#)
        await export.value
        TestKit.expectEqual(backup.prompt, .exported(path: destination.path))
        TestKit.expectEqual(readText(destination.path), "exported")
        TestKit.expectEqual(readText(documents.appendingPathComponent("知意输入法备份-20261008-1430.zhiyi-backup").path), "an older backup",
                            "the older backup is kept")
        TestKit.expectEqual(FilesTest.staged(staging), [])

        // Refused: nothing lands, nothing stays.
        let refused = Task { await backup.export(to: documents.appendingPathComponent("r.zhiyi-backup")) }
        guard let no = await FilesSocket.take(server) else { return TestKit.fail("no export") }
        await FilesSocket.answer(no, #"{"operation":"export","succeeded":false,"error_code":13}"#)
        await refused.value
        TestKit.expectEqual(backup.prompt, .failed(.key("backup.export_failed")))
        TestKit.expect(!FileManager.default.fileExists(atPath: documents.appendingPathComponent("r.zhiyi-backup").path))
        TestKit.expectEqual(FilesTest.staged(staging), [])
    }

    TestKit.test("files socket: a word list with a non-ASCII name is previewed and imported from its staged copy") {
        guard let (directory, server, backend) = FilesSocket.session() else { return }
        defer { backend.stop(); server.shutdownListener(); removeSocketDirectory(directory) }
        let staging = StagingArea(root: StagingArea.root(forSocketPath: server.path))
        let lists = WordListsController(requester: backend, staging: staging)
        let file = makeTemporaryDirectory("lists").appendingPathComponent("网络流行语 ② 2026.scel")
        writeFile("scel bytes", to: file)
        let begin = Task { await lists.beginImport(from: file) }
        guard let preview = await FilesSocket.take(server) else { return TestKit.fail("no preview") }
        TestKit.expectEqual(preview.object["operation"] as? String, "preview")
        TestKit.expectEqual((preview.path as NSString).lastPathComponent, "网络流行语 ② 2026.scel", "the name is kept, byte for byte")
        TestKit.expectEqual(FileManager.default.contents(atPath: preview.path), "scel bytes".data(using: .utf8))
        await FilesSocket.answer(preview, #"{"operation":"preview","succeeded":true,"error_code":0,"lists":[],"list":{"name":"网络流行语","file_name":"网络流行语 ② 2026.scel","format":"scel","language":"zh","read":3,"added":2,"existing":1,"invalid":0,"pinyin":2,"wubi":1,"guessed":0}}"#)
        await begin.value
        guard case .confirmImport? = lists.prompt else { return TestKit.fail("no question: \(String(describing: lists.prompt))") }
        let confirm = Task { await lists.confirmImport() }
        guard let imported = await FilesSocket.take(server) else { return TestKit.fail("no import") }
        TestKit.expect(FilesSocket.same(imported.object, ["operation": "import", "path": preview.path]), imported.text)
        TestKit.expect(FileManager.default.fileExists(atPath: imported.path))
        await FilesSocket.answer(imported, #"{"operation":"import","succeeded":true,"error_code":0,"lists":[{"id":"list-9","name":"网络流行语","language":"zh","added":2}],"list":{"name":"网络流行语"}}"#)
        await confirm.value
        TestKit.expectEqual(lists.fileLists.map(\.id), ["list-9"])
        TestKit.expectEqual(FilesTest.staged(staging), [])
        // An unsupported kind never reaches the input method.
        let doc = file.deletingLastPathComponent().appendingPathComponent("词库.docx")
        writeFile("x", to: doc)
        await lists.beginImport(from: doc)
        TestKit.expectEqual(lists.prompt, .failed(.key("wordlists.error_extension")))
        TestKit.expect(await server.noConnection(within: 0.2))
    }
}

extension BackupController.Prompt {
    var isConfirmImport: Bool { if case .confirmImport = self { return true } else { return false } }
}
