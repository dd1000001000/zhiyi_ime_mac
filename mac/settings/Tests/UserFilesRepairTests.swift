// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Edge cases of the backup and word list work: a file locked in the Finder must not give a staged
// copy that nothing can delete, the hidden name of an export must fit next to long chosen names, a
// link keeps the picked name, the partial file after a failed rename, a slot that is not a file, a
// negative error_code, the default of "enabled", the pending copy of a cancelled Back Up First and
// of a second word list pick, My words after a failed removal, the My words switch and time. Each
// test below fails when the defence it names is taken out.

import Darwin
import Foundation
import UniformTypeIdentifiers

@MainActor
enum RepairTest {
    /// Clears the user's flags of everything under `url` (links not followed), so that the test's
    /// folders can be removed even when the code under test left a locked file behind.
    static func unlockTree(_ url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return }
        if info.st_flags != 0 { lchflags(url.path, 0) }
        guard info.st_mode & S_IFMT == S_IFDIR else { return }
        chmod(url.path, 0o700)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? [] {
            unlockTree(url.appendingPathComponent(name))
        }
    }

    static func flags(_ path: String) -> UInt32 {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_flags : 0xffff_ffff
    }

    static func lock(_ url: URL) -> Bool { chflags(url.path, UInt32(UF_IMMUTABLE)) == 0 }

    /// Sets the times of `url` `age` seconds back.
    static func age(_ url: URL, by age: Int) -> Bool {
        let then = Int(Date().timeIntervalSince1970) - age
        var times = [timeval(tv_sec: then, tv_usec: 0), timeval(tv_sec: then, tv_usec: 0)]
        return utimes(url.path, &times) == 0
    }

    static func operations(_ fake: FakeBackend) async -> [String] {
        await fake.requests.map { $0.value.value(at: ["operation"])?.stringValue ?? "" }
    }

    static func isMalformed(_ error: SettingsError?) -> Bool {
        if case .malformedReply? = error { return true }
        return false
    }
}

@MainActor
func registerUserFilesRepairTests() {
    // MARK: A locked source

    TestKit.test("repair: a file locked in the Finder gives an unlocked 0600 copy of its bytes only, deleted after use") {
        let staging = StagingArea(root: FilesTest.stagingRoot())
        let folder = makeTemporaryDirectory("locked")
        defer { RepairTest.unlockTree(folder); RepairTest.unlockTree(staging.root!) }
        let source = folder.appendingPathComponent("锁定 词库.txt")
        writeFile("你好\n世界\n", to: source)
        chmod(source.path, 0o644)
        TestKit.expect(setxattr(source.path, "org.zhiyi.test", "x", 1, 0, 0) == 0, "an extended attribute on the source")
        TestKit.expect(RepairTest.lock(source), "the source is locked (uchg)")
        guard let item = try? staging.stage(copyOf: source) else { return TestKit.fail("not staged") }
        TestKit.expectEqual(RepairTest.flags(item.path), 0, "the copy is not locked")
        TestKit.expectEqual(FilesTest.mode(item.path), 0o600, "a new 0600 file")
        TestKit.expectEqual(getxattr(item.path, "org.zhiyi.test", nil, 0, 0, XATTR_NOFOLLOW), -1, "the extended attribute is not carried over")
        TestKit.expectEqual(FileManager.default.contents(atPath: item.path), "你好\n世界\n".data(using: .utf8))
        staging.discard(item)
        TestKit.expectEqual(FilesTest.staged(staging), [], "discarded")
        TestKit.expectEqual(staging.liveCount, 0)
        TestKit.expectEqual(RepairTest.flags(source.path) & UInt32(UF_IMMUTABLE), UInt32(UF_IMMUTABLE), "the user's file keeps its lock")
    }

    TestKit.test("repair: a locked word list or backup leaves nothing staged after import, cancel or refusal") {
        let s = await FilesTest.setup()
        let folder = makeTemporaryDirectory("locked")
        defer { RepairTest.unlockTree(folder); RepairTest.unlockTree(s.staging.root!) }
        let list = folder.appendingPathComponent("锁定.txt")
        writeFile("你好\n世界\n", to: list)
        TestKit.expect(RepairTest.lock(list))
        await s.lists.beginImport(from: list)
        guard case .confirmImport? = s.lists.prompt else { return TestKit.fail("no question: \(String(describing: s.lists.prompt))") }
        await s.lists.confirmImport()
        TestKit.expectEqual(await s.fake.wordListsKept.map(\.fileName), ["锁定.txt"])
        TestKit.expectEqual(FilesTest.staged(s.staging), [], "after the import")
        await s.fake.setWordLists([])
        await s.lists.beginImport(from: list)
        s.lists.cancelImport()
        TestKit.expectEqual(FilesTest.staged(s.staging), [], "after a cancel")
        await s.fake.scriptAnswer(.wordList, SocketTest.json(#"{"operation":"preview","succeeded":false,"error_code":\#(WordListOps.errorFormat)}"#))
        await s.lists.beginImport(from: list)
        TestKit.expectEqual(s.lists.prompt, .failed(.key("wordlists.error_format")))
        TestKit.expectEqual(FilesTest.staged(s.staging), [], "after a refused preview")

        let backup = folder.appendingPathComponent("锁定.zhiyi-backup")
        FilesTest.writeBackup(SocketTest.json(#"{"theme":"moon_dark"}"#), to: backup)
        TestKit.expect(RepairTest.lock(backup))
        await s.backup.beginImport(from: backup)
        s.backup.confirmImport()
        await s.backup.importWithoutBackup()
        TestKit.expectEqual(s.backup.prompt, .imported)
        TestKit.expectEqual(FilesTest.staged(s.staging), [], "after a backup import")
        await s.backup.beginImport(from: backup)
        s.backup.cancelImport()
        TestKit.expectEqual(FilesTest.staged(s.staging), [], "after a cancelled backup import")
        TestKit.expectEqual(s.staging.liveCount, 0)
    }

    TestKit.test("repair: locked files left by an older build or by the input method are removed (stale sweep, discard, discardAll)") {
        let staging = StagingArea(root: FilesTest.stagingRoot())
        guard let probe = try? staging.slot(named: "probe") else { return TestKit.fail("no root") }
        staging.discard(probe)
        let root = staging.root!
        defer { RepairTest.unlockTree(root) }
        // An older build's copy: a locked file in a folder of the root, two days old; one in a
        // nested folder that is not writable.
        let old = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        mkdir(old.path, 0o700)
        writeFile("lexicon", to: old.appendingPathComponent("备份.zhiyi-backup"))
        TestKit.expect(RepairTest.lock(old.appendingPathComponent("备份.zhiyi-backup")))
        let nested = old.appendingPathComponent("inner", isDirectory: true)
        mkdir(nested.path, 0o700)
        writeFile("x", to: nested.appendingPathComponent("y"))
        TestKit.expect(RepairTest.lock(nested.appendingPathComponent("y")))
        chmod(nested.path, 0o500)
        TestKit.expect(RepairTest.age(old, by: 2 * 86_400))
        TestKit.expectEqual(staging.removeStale(), 1, "the stale folder with locked files is removed")
        TestKit.expectEqual(FilesTest.staged(staging), [])

        // A file the input method left locked in a slot: discard and discardAll remove it.
        for viaDiscardAll in [false, true] {
            guard let slot = try? staging.slot(named: "out.zhiyi-backup") else { return TestKit.fail("no slot") }
            writeFile("written", to: slot.file)
            TestKit.expect(RepairTest.lock(slot.file))
            if viaDiscardAll { staging.discardAll() } else { staging.discard(slot) }
            TestKit.expectEqual(FilesTest.staged(staging), [], viaDiscardAll ? "discardAll" : "discard")
            TestKit.expectEqual(staging.liveCount, 0)
        }
        // A locked file in the slot cannot be moved: the export fails and nothing is left.
        guard let slot = try? staging.slot(named: "out.zhiyi-backup") else { return TestKit.fail("no slot") }
        writeFile("written", to: slot.file)
        TestKit.expect(RepairTest.lock(slot.file))
        let destination = makeTemporaryDirectory("dest").appendingPathComponent("out.zhiyi-backup")
        TestKit.expect(SettingsErrorOf { try staging.deliver(slot, to: destination) } != nil)
        TestKit.expectEqual(FilesTest.staged(staging), [])
        TestKit.expectEqual((try? FileManager.default.contentsOfDirectory(atPath: destination.deletingLastPathComponent().path)) ?? ["?"], [])
    }

    // MARK: The staged copy

    TestKit.test("repair: a staged link keeps the picked name; a folder or a pipe is refused and leaves nothing") {
        let staging = StagingArea(root: FilesTest.stagingRoot())
        let folder = makeTemporaryDirectory("picked")
        let target = folder.appendingPathComponent("target.scel")
        writeFile("你好\n", to: target)
        let link = folder.appendingPathComponent("链接 词库.txt")
        try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        guard let item = try? staging.stage(copyOf: link) else { return TestKit.fail("not staged") }
        TestKit.expectEqual(item.file.lastPathComponent, "链接 词库.txt", "the name the user picked (its extension was checked)")
        TestKit.expectEqual(FileManager.default.contents(atPath: item.path), "你好\n".data(using: .utf8))
        staging.discard(item)

        let directory = folder.appendingPathComponent("a.txt", isDirectory: true)
        mkdir(directory.path, 0o700)
        writeFile("inside", to: directory.appendingPathComponent("inner.txt"))
        TestKit.expectEqual(SettingsErrorOf { try staging.stage(copyOf: directory) }, .errno(EISDIR, path: directory.path))
        let pipe = folder.appendingPathComponent("p.txt")
        TestKit.expect(mkfifo(pipe.path, 0o600) == 0)
        TestKit.expectEqual(SettingsErrorOf { try staging.stage(copyOf: pipe) }, .errno(EINVAL, path: pipe.path))
        TestKit.expectEqual(FilesTest.staged(staging), [], "nothing left by the refusals")
        TestKit.expectEqual(staging.liveCount, 0)
    }

    // MARK: Deliver

    TestKit.test("repair: deliver of a link or a folder the input method left is refused; the destination is not touched") {
        let staging = StagingArea(root: FilesTest.stagingRoot())
        let out = makeTemporaryDirectory("dest")
        let secret = makeTemporaryDirectory("elsewhere").appendingPathComponent("secret")
        writeFile("secret", to: secret)
        let destination = out.appendingPathComponent("b.zhiyi-backup")
        guard let linkSlot = try? staging.slot(named: "b.zhiyi-backup") else { return TestKit.fail("no slot") }
        try? FileManager.default.createSymbolicLink(at: linkSlot.file, withDestinationURL: secret)
        TestKit.expectEqual(SettingsErrorOf { try staging.deliver(linkSlot, to: destination) }, .serverError(EIO))
        guard let folderSlot = try? staging.slot(named: "b.zhiyi-backup") else { return TestKit.fail("no slot") }
        mkdir(folderSlot.file.path, 0o700)
        TestKit.expectEqual(SettingsErrorOf { try staging.deliver(folderSlot, to: destination) }, .serverError(EIO))
        TestKit.expectEqual((try? FileManager.default.contentsOfDirectory(atPath: out.path)) ?? ["?"], [], "nothing in the user's folder")
        TestKit.expectEqual(FilesTest.staged(staging), [])
        TestKit.expectEqual(readText(secret.path), "secret")
    }

    TestKit.test("repair: a rename that fails after the move leaves no hidden partial file in the user's folder") {
        let staging = StagingArea(root: FilesTest.stagingRoot())
        let out = makeTemporaryDirectory("dest")
        // The destination is a folder that is not empty: the move beside it works, the rename does not.
        let destination = out.appendingPathComponent("备份.zhiyi-backup", isDirectory: true)
        mkdir(destination.path, 0o700)
        writeFile("keep", to: destination.appendingPathComponent("inside"))
        guard let slot = try? staging.slot(named: "备份.zhiyi-backup") else { return TestKit.fail("no slot") }
        writeFile("new", to: slot.file)
        let error = SettingsErrorOf { try staging.deliver(slot, to: destination) }
        guard case let .errno(code, path)? = error else { return TestKit.fail("no errno: \(String(describing: error))") }
        TestKit.expect(code == EISDIR || code == ENOTEMPTY || code == EEXIST, "errno \(code)")
        TestKit.expectEqual(path, destination.path)
        TestKit.expectEqual((try? FileManager.default.contentsOfDirectory(atPath: out.path)) ?? ["?"], ["备份.zhiyi-backup"],
                            "no .partial file left")
        TestKit.expectEqual(readText(destination.appendingPathComponent("inside").path), "keep")
        TestKit.expectEqual(FilesTest.staged(staging), [])
    }

    TestKit.test("repair: deliver to a chosen name at the limit (255 bytes; APFS: 255 UTF-16 units): the hidden name has its own length") {
        let staging = StagingArea(root: FilesTest.stagingRoot())
        // Only the move to the chosen file here; what the input method does with the staged name is
        // in UserFilesNameTests and InteropTests.
        for chosen in [NameTest.bytes255(".zhiyi-backup"), NameTest.units255(".zhiyi-backup")] {
            let out = makeTemporaryDirectory("dest")
            let destination = out.appendingPathComponent(chosen)
            guard let slot = try? staging.slot(named: StagingArea.exportSlotName) else { return TestKit.fail("no slot") }
            writeFile("data", to: slot.file)
            TestKit.expect(SettingsErrorOf { try staging.deliver(slot, to: destination) } == nil, "delivered")
            TestKit.expectEqual(readText(destination.path), "data")
            TestKit.expectEqual((try? FileManager.default.contentsOfDirectory(atPath: out.path)) ?? [], [chosen])
            TestKit.expectEqual(FilesTest.staged(staging), [])
        }
    }

    // MARK: Decoding

    TestKit.test("repair: a negative error_code is refused; a list without \"enabled\" is enabled") {
        let fake = FakeBackend()
        await fake.scriptAnswer(.wordList, SocketTest.json(#"{"operation":"list","succeeded":true,"error_code":-1,"lists":[]}"#))
        var caught: SettingsError?
        do { _ = try await fake.wordLists() } catch { caught = error as? SettingsError }
        TestKit.expect(RepairTest.isMalformed(caught), "list: \(String(describing: caught))")
        await fake.scriptAnswer(.userBackup, SocketTest.json(#"{"operation":"inspect","succeeded":false,"error_code":-5}"#))
        caught = nil
        do { _ = try await fake.inspectBackup(path: "/x") } catch { caught = error as? SettingsError }
        TestKit.expect(RepairTest.isMalformed(caught), "inspect: \(String(describing: caught))")

        let info = try? FakeBackend.info(SocketTest.json(#"{"id":"list-1","name":"地名"}"#))
        TestKit.expectEqual(info?.enabled, true, "word_list_control.cc parse_info: enabled defaults to true")
        await fake.scriptAnswer(.wordList, SocketTest.json(#"{"operation":"list","succeeded":true,"error_code":0,"lists":[{"id":"a"},{"id":"b","enabled":false}]}"#))
        let lists = try? await fake.wordLists()
        TestKit.expectEqual(lists?.map(\.enabled), [true, false])
    }

    // MARK: The controllers

    TestKit.test("repair: a Back Up First whose export is cancelled drops the waiting copy") {
        let s = await FilesTest.setup()
        let picked = s.documents.appendingPathComponent("in.zhiyi-backup")
        FilesTest.writeBackup(SocketTest.json(#"{"theme":"moon_dark"}"#), to: picked)
        await s.backup.beginImport(from: picked)
        s.backup.confirmImport()
        TestKit.expectEqual(FilesTest.staged(s.staging).count, 1)
        await s.fake.holdRequests()
        let task = Task { await s.backup.backUpFirst(to: s.documents.appendingPathComponent("before.zhiyi-backup")) }
        // Until the export's request is with the input method (held there).
        var polls = 0
        while await s.fake.requests.count < 2, polls < 1000 {
            try? await Task.sleep(nanoseconds: 10_000_000)
            polls += 1
        }
        TestKit.expectEqual(await RepairTest.operations(s.fake), ["inspect", "export"], "the export is sent")
        TestKit.expect(s.backup.busy)
        task.cancel()
        await task.value
        await s.fake.releaseRequests()
        TestKit.expectEqual(s.backup.prompt, nil)
        TestKit.expect(s.backup.pending == nil, "no copy waits")
        TestKit.expectEqual(FilesTest.staged(s.staging), [], "the waiting copy and the export's slot are deleted")
        TestKit.expectEqual(await RepairTest.operations(s.fake), ["inspect", "export"], "no import")
    }

    TestKit.test("repair: a second word list pick drops the copy of the first; a refused extension too") {
        let s = await FilesTest.setup()
        let folder = makeTemporaryDirectory("lists")
        let first = folder.appendingPathComponent("一.txt")
        let second = folder.appendingPathComponent("二.txt")
        writeFile("你好\n", to: first)
        writeFile("世界\n", to: second)
        await s.lists.beginImport(from: first)
        TestKit.expectEqual(FilesTest.staged(s.staging).count, 1)
        await s.lists.beginImport(from: second)
        TestKit.expectEqual(FilesTest.staged(s.staging).count, 1, "only the second copy")
        guard case let .file(second, _, _)? = s.lists.pending else { return TestKit.fail("nothing waits") }
        TestKit.expect(second.file.lastPathComponent == "二.txt")
        await s.lists.beginImport(from: folder.appendingPathComponent("三.doc"))
        TestKit.expectEqual(s.lists.prompt, .failed(.key("wordlists.error_extension")))
        TestKit.expectEqual(FilesTest.staged(s.staging), [], "the waiting copy goes")
        TestKit.expect(s.lists.pending == nil)
    }

    TestKit.test("repair: My words: a failed removal keeps both lists; the switch and the time take either list") {
        let s = await FilesTest.setup()
        let mineZh = WordListInfo(id: "my-zh", name: "我的词表", language: "zh", importedAt: "2026-12-05 09:00", enabled: true, added: 4)
        let mineEn = WordListInfo(id: "my-en", name: "My words", language: "en", importedAt: "2026-12-03 09:00", enabled: false, added: 2)
        await s.fake.setWordLists([mineZh, mineEn])
        await s.lists.load()
        TestKit.expect(s.lists.myWordsEnabled, "on while one of the two is on")
        TestKit.expectEqual(s.lists.myWordsDetail, .joined([
            .key("wordlists.mine_zh", named: ["count": .literal("4"), "wubi": .literal("0")]),
            .key("wordlists.mine_en", named: ["count": .literal("2")]),
            .key("wordlists.mine_time", named: ["time": .literal("2026-12-05 09:00")])], separator: " · "),
            "the later time, though it is not the last list's")
        await s.fake.scriptAnswer(.wordList, SocketTest.json(#"{"operation":"remove","succeeded":false,"error_code":\#(WordListOps.errorStorage)}"#))
        await s.lists.removeMyWords()
        TestKit.expectEqual(s.lists.prompt, .failed(.key("wordlists.error_storage")))
        // One request for both since Windows 1.9.6: they go together or not at all.
        let removes = await s.fake.requests.filter { $0.value.value(at: ["operation"]) == .string("source_remove") }
        TestKit.expectEqual(removes.map { $0.value.value(at: ["id"])?.stringValue ?? "" }, ["my-all"], "both were asked")
        TestKit.expectEqual(await s.fake.wordListsKept.map(\.id), ["my-zh", "my-en"], "nothing was removed")
        TestKit.expectEqual(s.lists.lists.map(\.id), ["my-zh", "my-en"], "reloaded")
    }

    TestKit.test("repair: an export stops when the page's edits could not be saved (editor_backup.cc save_config)") {
        let s = await FilesTest.setup()
        TestKit.expect(s.model.set("theme", .string("moon_dark")))
        await s.fake.failNextPatches([.rejected])
        let destination = s.documents.appendingPathComponent("b.zhiyi-backup")
        await s.backup.export(to: destination)
        TestKit.expectEqual(s.backup.prompt, .failed(.key("mac.backup.export_unsaved")))
        TestKit.expectEqual(await s.fake.requests.count, 0, "no export sent")
        TestKit.expect(!FileManager.default.fileExists(atPath: destination.path))
        TestKit.expectEqual(FilesTest.staged(s.staging), [])
        // Saved fine the next time: the export goes.
        TestKit.expect(s.model.set("theme", .string("moon_dark")))
        await s.backup.export(to: destination)
        TestKit.expectEqual(s.backup.prompt, .exported(path: destination.path))
        // Back Up First with a failed save: neither the export nor the import; the copy goes.
        let picked = s.documents.appendingPathComponent("in.zhiyi-backup")
        FilesTest.writeBackup(SocketTest.json(#"{"theme":"moon_light"}"#), to: picked)
        await s.backup.beginImport(from: picked)
        s.backup.confirmImport()
        TestKit.expect(s.model.set("engine.page_size", .int(8)))
        await s.fake.failNextPatches([.rejected])
        await s.backup.backUpFirst(to: s.documents.appendingPathComponent("before.zhiyi-backup"))
        TestKit.expectEqual(s.backup.prompt, .failed(.key("mac.backup.export_unsaved")))
        TestKit.expectEqual(await RepairTest.operations(s.fake), ["export", "inspect"])
        TestKit.expectEqual(FilesTest.staged(s.staging), [])
    }

    // MARK: The app's wiring

    TestKit.test("repair: the fake backend stages under $TMPDIR; the word list dialog filters the kinds the input method reads") {
        TestKit.expectEqual(StagingArea.fakeRoot(environment: ["TMPDIR": "/private/tmp/x/"]).path, "/private/tmp/x/zhiyi-fake-staging")
        TestKit.expectEqual(StagingArea.fakeRoot(environment: ["TMPDIR": "relative"]).deletingLastPathComponent().path,
                            URL(fileURLWithPath: NSTemporaryDirectory()).path)
        TestKit.expectEqual(StagingArea.fakeRoot(environment: [:]).lastPathComponent, "zhiyi-fake-staging")
        let app = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/SettingsApp.swift")
        TestKit.expect(app.contains("stagingRoot = StagingArea.fakeRoot()"), "SettingsApp takes the fake root")
        TestKit.expect(!app.contains("NSTemporaryDirectory()"), "SettingsApp does not use NSTemporaryDirectory()")

        TestKit.expectEqual(WordListOps.extensions, ["scel", "yaml", "yml", "txt", "csv", "tsv"])
        for ext in WordListOps.extensions {
            TestKit.expect(WordListOps.extensionSupported("a." + ext), ext)
            TestKit.expect(UTType(filenameExtension: ext) != nil, "a type for .\(ext)")
        }
        let view = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/WordListViews.swift")
        TestKit.expect(view.contains("panel.allowedContentTypes = WordListOps.extensions.compactMap { UTType(filenameExtension: $0) }"),
                       "the open dialog filters the word list kinds")
    }
}
