// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the phrase list does (PhrasesLogic.swift) on real files in temporary data folders: add,
// edit, remove, clear, import, export; what happens when the file changed meanwhile, cannot be read
// or cannot be written; and where the data folder comes from.

import Foundation

/// A data folder that can be moved under the controller's feet.
private final class TestFolder: PhraseFolderLocator, @unchecked Sendable {
    private let lock = NSLock()
    private var url: URL
    private var failure: Error?
    init(_ url: URL) { self.url = url }
    func move(to new: URL) { lock.withLock { url = new } }
    func fail(_ error: Error?) { lock.withLock { failure = error } }
    func dataFolder() async throws -> URL {
        try lock.withLock {
            if let failure { throw failure }
            return url
        }
    }
}

/// Answers the data folder query with `answer`.
private struct QueryTransport: DataFolderTransport {
    let answer: String
    func dataFolderRequest(_ payload: [UInt8], timeout: TimeInterval) async throws -> [UInt8] { utf8(answer) }
}

@MainActor
private struct Setup {
    let folder: URL
    let locator: TestFolder
    let controller: PhrasesController

    init(_ content: String? = nil) async {
        folder = makeTemporaryDirectory("phrases")
        locator = TestFolder(folder)
        controller = PhrasesController(locator: locator)
        if let content { write(content) }
        await controller.load()
    }

    var file: URL { PhraseFile.url(inDataFolder: folder) }
    var bytes: [UInt8] { (try? Data(contentsOf: file)).map(Array.init) ?? [] }
    var onDisk: [CustomPhrase] { CustomPhrases.parse(bytes) }
    var names: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)) ?? []).sorted()
    }

    func write(_ content: String) { write(utf8(content)) }
    func write(_ content: [UInt8]) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(content).write(to: file)
    }

    func add(_ code: String, _ position: Int, _ text: String) async {
        controller.beginAdd()
        controller.editor?.code = code
        controller.editor?.position = position
        controller.editor?.text = text
        await controller.saveEditor()
    }
}

@MainActor
private func texts(_ value: LocalText?) -> [String] {
    switch value {
    case let .joined(parts, _)?: return parts.flatMap { texts($0) }
    case let value?: return [value.key ?? "?"]
    case nil: return []
    }
}

@MainActor
private func failedKeys(_ controller: PhrasesController) -> [String] {
    if case let .failed(reason)? = controller.prompt { return texts(reason) }
    return []
}

@MainActor
func registerPhraseControllerTests() {
    TestKit.test("phrase list: add, edit and remove write the file at once") {
        let s = await Setup()
        let c = s.controller
        TestKit.expect(c.loaded && c.phrases.isEmpty && c.blocked == nil)
        TestKit.expectEqual(c.emptyTextKey, "phrases.empty")
        TestKit.expect(c.canChange && !c.canExport)
        TestKit.expect(!FileManager.default.fileExists(atPath: s.file.path), "reading makes no file")
        await s.add("dh", 2, "13800000000")
        TestKit.expect(c.editor == nil, "the dialog closes")
        TestKit.expectEqual(s.bytes, [0xEF, 0xBB, 0xBF] + CustomPhrases.serialize([phrase("dh", 2, "13800000000")]))
        TestKit.expectEqual(c.phrases, s.onDisk)
        TestKit.expectEqual(c.emptyTextKey, nil, "the empty text only when there are none")
        TestKit.expect(c.canExport)
        TestKit.expectEqual(s.names, ["phrases.ini"], "no temporary file is left")
        await s.add("yx", 1, "me@example.com")
        c.beginEdit(0)
        TestKit.expectEqual(c.editor?.code, "dh")
        c.editor?.text = "139"
        c.editor?.position = 9
        await c.saveEditor()
        TestKit.expectEqual(s.onDisk, [phrase("dh", 9, "139"), phrase("yx", 1, "me@example.com")], "in its place")
        c.askRemove(0)
        guard case let .confirmRemove(target, question)? = c.prompt else { return TestKit.fail("remove asks first") }
        TestKit.expectEqual(question.key, "phrases.remove_confirm")
        TestKit.expectEqual(s.onDisk.count, 2, "nothing is removed before the answer")
        await c.remove(target)
        TestKit.expectEqual(s.onDisk, [phrase("yx", 1, "me@example.com")])
        TestKit.expect(c.prompt == nil)
    }

    TestKit.test("phrase list: clear asks, and removes only what was asked about") {
        let s = await Setup("; mine\na,1=x\nb,1=y\n")
        let c = s.controller
        c.askClear()
        guard case let .confirmClear(asked, question)? = c.prompt else { return TestKit.fail("clear asks first") }
        TestKit.expectEqual(asked.count, 2)
        TestKit.expectEqual(question, .key("phrases.clear_confirm", named: ["count": .literal("2")]))
        // A phrase added meanwhile (a backup import, an editor): not cleared unasked.
        s.write("; mine\na,1=x\nb,1=y\nc,1=z\n")
        await c.clear(asked)
        TestKit.expectEqual(s.onDisk.count, 3, "nothing was removed")
        TestKit.expectEqual(c.phrases.count, 3, "the list shows the file")
        TestKit.expectEqual(failedKeys(c), ["phrases.error_save", "mac.phrases.changed"])
        c.prompt = nil
        c.askClear()
        guard case let .confirmClear(again, _)? = c.prompt else { return TestKit.fail("no question") }
        await c.clear(again)
        TestKit.expectEqual(s.onDisk, [])
        TestKit.expectEqual(c.emptyTextKey, "phrases.empty")
        TestKit.expectEqual(String(decoding: s.bytes.dropFirst(3), as: UTF8.self), "; mine\n", "the comment stays")
    }

    TestKit.test("phrase list: an edit made by hand meanwhile is kept") {
        let s = await Setup("a,1=x\nb,1=y\n")
        let c = s.controller
        c.beginEdit(1)
        c.editor?.text = "Y"
        s.write("new,1=by hand\na,1=x\nb,1=y\n")
        await c.saveEditor()
        TestKit.expectEqual(s.onDisk.map(\.text), ["by hand", "x", "Y"], "found where it is now")
        // The phrase edited is gone: nothing is written, the dialog keeps what was typed.
        c.beginEdit(2)
        c.editor?.text = "typed"
        s.write("a,1=x\n")
        await c.saveEditor()
        TestKit.expectEqual(s.onDisk.map(\.text), ["x"])
        TestKit.expectEqual(c.editor?.text, "typed")
        TestKit.expectEqual(texts(c.editor?.failure), ["phrases.error_save", "mac.phrases.changed"])
        c.cancelEditor()
        TestKit.expect(c.editor == nil)
        // The same for a removal.
        c.askRemove(0)
        guard case let .confirmRemove(target, _)? = c.prompt else { return TestKit.fail("no question") }
        s.write("z,1=other\n")
        await c.remove(target)
        TestKit.expectEqual(s.onDisk.map(\.text), ["other"])
        TestKit.expectEqual(failedKeys(c), ["phrases.error_save", "mac.phrases.changed"])
    }

    TestKit.test("phrase list: a file that changes while it is being written is not overwritten") {
        let s = await Setup("a,1=x\n")
        let file = s.file
        s.controller.beforeReplace = { try? Data("a,1=x\nlate,1=arrival\n".utf8).write(to: file) }
        await s.add("b", 1, "y")
        TestKit.expectEqual(s.onDisk.map(\.code), ["a", "late"])
        TestKit.expectEqual(texts(s.controller.editor?.failure), ["phrases.error_save", "mac.phrases.changed"])
        TestKit.expectEqual(s.names, ["phrases.ini"], "the temporary file is removed")
        s.controller.beforeReplace = {}
        await s.controller.saveEditor()
        TestKit.expectEqual(s.onDisk.map(\.code), ["a", "late", "b"])
    }

    TestKit.test("phrase list: a file that cannot be read or written back is never replaced") {
        // Bytes that are no character in any of the encodings.
        let damaged: [UInt8] = utf8("a,1=x\n") + [0xFF] + utf8("\n")
        let s = await Setup()
        s.write(damaged)
        await s.controller.load()
        let c = s.controller
        TestKit.expectEqual(texts(c.blocked), ["mac.phrases.unreadable"])
        TestKit.expect(!c.canChange && c.canExport, "the list shows, nothing changes it")
        c.beginAdd()
        c.beginEdit(0)
        c.askRemove(0)
        c.askClear()
        TestKit.expect(c.editor == nil && c.prompt == nil)
        // Damaged after it was loaded.
        s.write("a,1=x\n")
        await c.load()
        c.beginAdd()
        c.editor?.code = "b"
        c.editor?.text = "y"
        s.write(damaged)
        await c.saveEditor()
        TestKit.expectEqual(s.bytes, damaged)
        TestKit.expectEqual(texts(c.editor?.failure), ["phrases.error_save", "mac.phrases.unreadable"])
        c.cancelEditor()

        // A folder where the file should be, a file without permission, a link to nowhere: an
        // error, not "no phrases".
        for kind in ["folder", "closed", "dangling", "dangling phrases folder"] {
            let t = await Setup()
            if kind != "dangling phrases folder" {
                try? FileManager.default.createDirectory(at: t.file.deletingLastPathComponent(), withIntermediateDirectories: true)
            }
            switch kind {
            case "dangling phrases folder": symlink("/nonexistent/zhiyi", t.file.deletingLastPathComponent().path)
            case "folder": mkdir(t.file.path, 0o700)
            case "closed":
                t.write("a,1=x\n")
                chmod(t.file.path, 0)
            default: symlink("/nonexistent/zhiyi", t.file.path)
            }
            await t.controller.load()
            TestKit.expect(!t.controller.loaded && !t.controller.canChange, kind)
            TestKit.expectEqual(texts(t.controller.blocked).first, "mac.phrases.error_read", kind)
            TestKit.expectEqual(t.controller.emptyTextKey, nil, "\(kind): not \"no phrases\"")
            chmod(t.file.path, 0o600)
        }
    }

    TestKit.test("phrase list: a read-only file stays, a link stays a link, the mode stays") {
        let s = await Setup("a,1=x\n")
        chmod(s.file.path, 0o400)
        await s.add("b", 1, "y")
        TestKit.expectEqual(s.onDisk.map(\.code), ["a"])
        TestKit.expectEqual(texts(s.controller.editor?.failure).first, "phrases.error_save")
        TestKit.expectEqual(s.names, ["phrases.ini"])
        chmod(s.file.path, 0o640)
        await s.controller.saveEditor()
        TestKit.expectEqual(s.onDisk.map(\.code), ["a", "b"])
        var info = stat()
        stat(s.file.path, &info)
        TestKit.expectEqual(info.st_mode & 0o777, 0o640)

        let elsewhere = makeTemporaryDirectory("linked").appendingPathComponent("my-phrases.ini")
        try? FileManager.default.moveItem(at: s.file, to: elsewhere)
        symlink(elsewhere.path, s.file.path)
        await s.add("c", 1, "z")
        TestKit.expectEqual(try? FileManager.default.destinationOfSymbolicLink(atPath: s.file.path), elsewhere.path)
        TestKit.expectEqual(CustomPhrases.parse((try? Data(contentsOf: elsewhere)).map(Array.init) ?? []).map(\.code),
                            ["a", "b", "c"])
    }

    TestKit.test("phrase list: a file with more than 100,000 phrases can still be edited, and keeps the others") {
        var text = ""
        for i in 0..<100_002 { text += "a,1=\(i)\n" }
        let s = await Setup(text)
        let c = s.controller
        TestKit.expectEqual(c.phrases.count, 100_000)
        TestKit.expectEqual(c.beyondLimit, 2)
        c.askRemove(0)
        guard case let .confirmRemove(target, _)? = c.prompt else { return TestKit.fail("remove asks first") }
        await c.remove(target)
        TestKit.expectEqual(failedKeys(c), [])
        TestKit.expectEqual(c.phrases.count, 100_000, "one of the others is read now")
        TestKit.expectEqual(c.phrases.first?.text, "1")
        TestKit.expectEqual(c.phrases.last?.text, "100000")
        TestKit.expectEqual(c.beyondLimit, 1)
        TestKit.expect(c.phrases == s.onDisk, "the list is what the file reads as")
        c.beginEdit(0)
        c.editor?.text = "changed"
        await c.saveEditor()
        TestKit.expect(c.editor == nil, "an edit: \(texts(c.editor?.failure))")
        c.askClear()
        guard case let .confirmClear(asked, question)? = c.prompt else { return TestKit.fail("clear asks first") }
        TestKit.expectEqual(texts(question), ["phrases.clear_confirm", "mac.phrases.clear_beyond"])
        let strings = UIStrings.load(language: "en-US", from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
        TestKit.expect(question.resolve(strings).contains("holds 1 more phrases beyond the 100000"), question.resolve(strings))
        await c.clear(asked)
        TestKit.expectEqual(failedKeys(c), [])
        TestKit.expectEqual(s.onDisk, [phrase("a", 1, "100001")], "what was not listed stays")
        TestKit.expect(c.phrases == s.onDisk && c.beyondLimit == 0)
        TestKit.expectEqual(s.bytes.split(separator: UInt8(ascii: "=")).count - 1, 1, "one entry in the file")
    }

    TestKit.test("phrase list: import takes texts that need escapes, and says what the file had that was left out") {
        let s = await Setup("k,1=;)\nthere already\n")
        let c = s.controller
        let source = makeTemporaryDirectory("import").appendingPathComponent("in.ini")
        try? Data("junk\nm,1=;x\nsecond\nab1,1=no\nn,2=fine\nempty,1=\no,1=ab,1=\nsecond\nk,1=;)\nthere already\n".utf8).write(to: source)
        await c.importFile(source)
        guard case let .notice(said)? = c.prompt else { return TestKit.fail("no notice: \(String(describing: c.prompt))") }
        TestKit.expectEqual(s.onDisk, [phrase("k", 1, ";)\nthere already"), phrase("m", 1, ";x\nsecond"), phrase("n", 2, "fine"),
                                       phrase("o", 1, "ab,1=\nsecond")])
        let english = UIStrings.load(language: "en-US", from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
        TestKit.expectEqual(said.resolve(english), "Phrases read: 4; added: 3 (those you had were skipped). "
                            + "Skipped: 3 (invalid code: 1, empty or too long: 1, wrong format: 1).")
        let chinese = UIStrings.load(language: "zh-CN", from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
        TestKit.expect(!said.resolve(chinese).contains("{") && !said.resolve(chinese).contains("phrases."), said.resolve(chinese))
        c.prompt = nil
        // The one that was there already stays as it was through another change.
        await s.add("y/", 1, ";x\nsecond")
        TestKit.expect(c.editor == nil, "\(texts(c.editor?.failure))")
        TestKit.expectEqual(s.onDisk.first, phrase("k", 1, ";)\nthere already"))
        TestKit.expectEqual(s.onDisk.last, phrase("y/", 1, ";x\nsecond"))
        // Nothing to import: the reasons only when the file is one of phrases.
        try? Data("ab1,1=x\njunk\n".utf8).write(to: source)
        await c.importFile(source)
        guard case let .failed(nothing)? = c.prompt else { return TestKit.fail("no failure") }
        TestKit.expectEqual(nothing.resolve(english), english("phrases.error_format") + " Skipped: 1 (invalid code: 1).")
        c.prompt = nil
    }

    TestKit.test("phrase list: an import past the 100,000 phrases counts what did not fit") {
        let s = await Setup((0..<99_999).map { "a,1=\($0)\n" }.joined())
        let source = makeTemporaryDirectory("import").appendingPathComponent("in.ini")
        try? Data("b,1=x\nb,2=y\nb,3=z\na,1=0\n".utf8).write(to: source)
        await s.controller.importFile(source)
        TestKit.expectEqual(s.controller.prompt, .notice(PhraseMessages.imported(added: 1, read: 4, PhraseSkips(overLimit: 2))))
        TestKit.expectEqual(s.controller.phrases.count, 100_000)
    }

    TestKit.test("phrase list: a GBK file becomes UTF-8 and its bytes are kept beside it") {
        let gbk = phraseFixture("phrases_gbk_crlf.ini")
        let s = await Setup()
        s.write(gbk)
        await s.controller.load()
        TestKit.expectEqual(s.controller.phrases.count, 8)
        TestKit.expectEqual(s.names, ["phrases.ini"], "reading changes nothing")
        TestKit.expectEqual(s.bytes, gbk)
        await s.add("new", 1, "新")
        TestKit.expectEqual(s.onDisk.count, 9)
        TestKit.expectEqual(ImportText.decode(s.bytes).encoding, .utf8BOM)
        TestKit.expectEqual(s.names, ["phrases.ini", "phrases.ini.gbk-backup"])
        let kept = s.file.path + ".gbk-backup"
        TestKit.expectEqual((try? Data(contentsOf: URL(fileURLWithPath: kept))).map(Array.init), gbk)
        // Another GBK file later does not replace the first copy.
        s.write([0xD6, 0xD0] + utf8("\na,1=") + [0xD6, 0xD0, 10])
        await s.add("b", 1, "y")
        TestKit.expectEqual((try? Data(contentsOf: URL(fileURLWithPath: kept))).map(Array.init), gbk)
        TestKit.expectEqual(s.names, ["phrases.ini", "phrases.ini.gbk-backup", "phrases.ini.gbk-backup-2"])
        // Big5 is a guess too.
        s.write(utf8("a,1=") + [0xA4, 0xA4, 0xA4, 0xE5, 10])
        await s.add("b", 1, "y")
        TestKit.expectEqual(s.onDisk, [phrase("a", 1, "中文"), phrase("b", 1, "y")])
        TestKit.expect(s.names.contains("phrases.ini.big5-backup"))
    }

    TestKit.test("phrase list: import adds what is not there yet, Sogou's or Rime's") {
        let s = await Setup("dh,3=13800000000\n")
        let c = s.controller
        let source = makeTemporaryDirectory("import").appendingPathComponent("in.ini")
        try? Data(phraseFixture("phrases_utf16le_crlf.ini")).write(to: source)
        await c.importFile(source)
        TestKit.expectEqual(c.prompt, .notice(.key("phrases.imported", named: ["read": .literal("8"), "added": .literal("7")])))
        TestKit.expectEqual(s.onDisk.count, 8)
        TestKit.expectEqual(s.onDisk[0], phrase("dh", 3, "13800000000"), "the one there keeps its place")
        c.prompt = nil
        let before = s.bytes
        await c.importFile(source)
        TestKit.expectEqual(c.prompt, .notice(.key("phrases.imported", named: ["read": .literal("8"), "added": .literal("0")])))
        TestKit.expectEqual(s.bytes, before)
        c.prompt = nil
        try? Data("甲\tjia\t2\n乙\tjia\t5\n甲\tjia\t1\n".utf8).write(to: source)
        await c.importFile(source)
        TestKit.expectEqual(Array(s.onDisk.suffix(2)), [phrase("jia", 1, "乙"), phrase("jia", 2, "甲")], "twice in a file: once")
        c.prompt = nil
        try? Data("nothing here\n".utf8).write(to: source)
        await c.importFile(source)
        TestKit.expectEqual(c.prompt, .failed(.key("phrases.error_format")))
        c.prompt = nil
        await c.importFile(source.deletingLastPathComponent().appendingPathComponent("missing"))
        TestKit.expectEqual(failedKeys(c).first, "wordlists.error_open")
    }

    TestKit.test("phrase list: export writes Sogou's UTF-16 or Rime's table, never over the file in use") {
        let s = await Setup("a,1=x\ndz,1=\none\ntwo\n")
        let c = s.controller
        let out = makeTemporaryDirectory("export")
        let sogou = out.appendingPathComponent(PhraseExportFormat.sogou.fileName)
        await c.export(to: sogou, format: .sogou)
        TestKit.expectEqual((try? Data(contentsOf: sogou)).map(Array.init), CustomPhrases.sogouExport(s.onDisk))
        TestKit.expectEqual(c.prompt, .notice(.key("phrases.exported", named: ["count": .literal("2"), "skipped": .literal("0")])))
        let rime = out.appendingPathComponent(PhraseExportFormat.rime.fileName)
        await c.export(to: rime, format: .rime)
        TestKit.expectEqual((try? Data(contentsOf: rime)).map(Array.init), CustomPhrases.serializeRime(s.onDisk).bytes)
        TestKit.expectEqual(c.prompt, .notice(.key("phrases.exported_skipped", named: ["count": .literal("1"), "skipped": .literal("1")])))
        TestKit.expectEqual(PhraseExportFormat.sogou.fileName, "phrases" + ".ini")
        TestKit.expectEqual(PhraseExportFormat.rime.fileName, "custom_phrase.txt")

        let before = s.bytes
        let link = out.appendingPathComponent("link.txt")
        symlink(s.file.path, link.path)
        for target in [s.file, link] {
            await c.export(to: target, format: .rime)
            TestKit.expectEqual(failedKeys(c), ["phrases.error_export", "mac.phrases.export_own"], target.lastPathComponent)
            TestKit.expectEqual(s.bytes, before)
        }
        await c.export(to: out.appendingPathComponent("no/such/folder.ini"), format: .sogou)
        TestKit.expectEqual(failedKeys(c).first, "phrases.error_export")
    }

    TestKit.test("phrase list: 150 rows, and the rest counted") {
        let many = (0..<151).map { "a,1=p\($0)\n" }.joined()
        let s = await Setup(many)
        TestKit.expectEqual(PhrasesController.rowLimit, 150)
        TestKit.expectEqual(s.controller.rows.count, 150)
        TestKit.expect(s.controller.hasMore && s.controller.phrases.count == 151)
        s.controller.askRemove(150)
        guard case let .confirmRemove(target, _)? = s.controller.prompt else { return TestKit.fail("no question") }
        await s.controller.remove(target)
        TestKit.expect(!s.controller.hasMore && s.controller.rows.count == 150)
        TestKit.expectEqual(s.onDisk.count, 150)
        let strings = UIStrings.load(language: "en-US", from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
        TestKit.expect(strings.format("phrases.more", named: ["count": "151"]).contains("151"))
    }

    TestKit.test("phrase list: the data folder is asked for each time, and a missing one is not made") {
        let s = await Setup("a,1=x\n")
        let moved = makeTemporaryDirectory("moved")
        s.write("a,1=x\n")
        try? FileManager.default.createDirectory(at: moved.appendingPathComponent("phrases"), withIntermediateDirectories: true)
        try? FileManager.default.copyItem(at: s.file, to: PhraseFile.url(inDataFolder: moved))
        s.locator.move(to: moved)
        let old = s.bytes
        await s.add("b", 1, "y")
        TestKit.expectEqual(s.bytes, old, "the old folder is left alone")
        TestKit.expectEqual(CustomPhrases.parse((try? Data(contentsOf: PhraseFile.url(inDataFolder: moved))).map(Array.init) ?? []).map(\.code), ["a", "b"])
        // A folder without a phrases subfolder gets one; a data folder that is not there does not.
        let fresh = makeTemporaryDirectory("fresh")
        s.locator.move(to: fresh)
        await s.add("c", 1, "z")
        TestKit.expect(FileManager.default.fileExists(atPath: PhraseFile.url(inDataFolder: fresh).path))
        let gone = fresh.appendingPathComponent("unplugged")
        s.locator.move(to: gone)
        await s.add("d", 1, "w")
        TestKit.expect(!FileManager.default.fileExists(atPath: gone.path))
        TestKit.expectEqual(texts(s.controller.editor?.failure).first, "phrases.error_save")
        s.controller.cancelEditor()
        await s.controller.load()
        TestKit.expect(!s.controller.loaded && s.controller.emptyTextKey == nil)
        s.locator.fail(SettingsError.serverUnavailable)
        await s.controller.load()
        TestKit.expectEqual(texts(s.controller.blocked), ["mac.phrases.error_read", "error.server_unavailable"])
    }

    TestKit.test("phrase list: the input method says where the data is; not while it is moving it") {
        func folder(_ move: String) async -> Result<String, Error> {
            let answer = #"{"succeeded":true,"path":"/data/elsewhere/ZhiyiIME/","movable":true,"last_move":{"id":3,"state":"\#(move)"}}"#
            let locator = InputMethodPhraseFolder(client: DataFolderClient(transport: QueryTransport(answer: answer)))
            do { return .success(try await locator.dataFolder().path) } catch { return .failure(error) }
        }
        for state in ["none", "done", "failed", "deleting_old"] {
            TestKit.expectEqual(try? await folder(state).get(), "/data/elsewhere/ZhiyiIME", state)
        }
        for state in ["scheduled", "stopping", "copying", "starting", "something new"] {
            if case let .failure(error) = await folder(state) {
                TestKit.expectEqual(error as? PhraseError, .moving, state)
            } else {
                TestKit.fail("\(state): written during a move")
            }
        }
        let empty = InputMethodPhraseFolder(client: DataFolderClient(transport: QueryTransport(answer: #"{"succeeded":true}"#)))
        do {
            _ = try await empty.dataFolder()
            TestKit.fail("an answer without a folder")
        } catch {}
        // The app asks the input method; the fake backend never gets the user's folder.
        let root = makeTemporaryDirectory("wiring")
        let socket = SocketBackend(socketPath: root.appendingPathComponent("none.sock").path, info: BackendInfo(version: "", build: ""))
        defer { socket.stop() }
        let staging = StagingArea(root: root.appendingPathComponent("staging", isDirectory: true))
        let real = UserFiles(requester: socket, staging: staging, folders: InMemoryFolderMemory(), model: ConfigModel(backend: FakeBackend()))
        TestKit.expect(real.phrases.locator is InputMethodPhraseFolder)
        let fake = UserFiles(requester: FakeBackend(), staging: staging, folders: InMemoryFolderMemory(), model: ConfigModel(backend: FakeBackend()))
        TestKit.expect((fake.phrases.locator as? FixedPhraseFolder)?.folder.path.hasPrefix(temporaryBase().path) == true)
    }
}
