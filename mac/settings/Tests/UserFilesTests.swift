// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Backup and word lists (Core/UserFilesLogic.swift, StagingArea.swift, ControlRequests.swift) on
// the FakeBackend: the staging area, the names and texts, and every question of the two pages. The
// same logic over the real socket is Tests/UserFilesSocketTests.swift.

import Darwin
import Foundation

@MainActor
enum FilesTest {
    /// A staging root that does not exist yet, in a test folder.
    static func stagingRoot() -> URL {
        makeTemporaryDirectory("stage").appendingPathComponent("zhiyi-t-staging", isDirectory: true)
    }

    /// The entries of the staging root (none when it does not exist).
    static func staged(_ staging: StagingArea) -> [String] {
        guard let root = staging.root else { return [] }
        return (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
    }

    static func mode(_ path: String) -> mode_t {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_mode & 0o7777 : 0xffff
    }

    final class Count { var value = 0 }

    struct Setup {
        let fake: FakeBackend
        let model: ConfigModel
        let staging: StagingArea
        let folders: InMemoryFolderMemory
        let backup: BackupController
        let lists: WordListsController
        let documents: URL
    }

    static func setup(config: JSONValue = ConfigSchema.defaultDocument()) async -> Setup {
        let fake = FakeBackend(config: config)
        let model = ConfigModel(backend: fake, scheduler: ManualScheduler())
        await model.load()
        let staging = StagingArea(root: stagingRoot())
        let folders = InMemoryFolderMemory()
        let documents = makeTemporaryDirectory("documents")
        let backup = BackupController(requester: fake, staging: staging, folders: folders, model: model, defaultFolder: documents)
        backup.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return Setup(fake: fake, model: model, staging: staging, folders: folders, backup: backup,
                     lists: WordListsController(requester: fake, staging: staging), documents: documents)
    }

    /// A backup file made by the fake's export, at `url`.
    static func writeBackup(_ config: JSONValue, to url: URL) {
        let summary = #"{"format_version":1,"components":4063,"app_version":"1.7.4","created_at_utc":"2026-10-07T06:30:00Z","entry_count":3,"total_size":2048}"#
        let file = #"{"fake_backup":1,"summary":"# + summary + #","config":"# + config.serialized() + "}"
        writeFile(file, to: url)
    }
}

@MainActor
func registerUserFilesTests() {
    // MARK: Staging area

    TestKit.test("files: the staging root is beside the socket, named after it") {
        TestKit.expectEqual(StagingArea.root(forSocketPath: "/var/folders/x/T/zhiyi-dev.sock")?.path, "/var/folders/x/T/zhiyi-dev-staging")
        TestKit.expectEqual(StagingArea.root(forSocketPath: "/tmp/a/zhiyi-release.sock")?.path, "/tmp/a/zhiyi-release-staging")
        TestKit.expectEqual(StagingArea.root(forSocketPath: "/tmp/a/other")?.path, "/tmp/a/other-staging")
        TestKit.expect(StagingArea.root(forSocketPath: nil) == nil)
        TestKit.expect(StagingArea.root(forSocketPath: "relative/zhiyi-dev.sock") == nil)
        TestKit.expect(StagingArea.root(forSocketPath: "/tmp/.sock") == nil)
        // Without a root nothing is staged: EINVAL (no channel, no socket).
        TestKit.expectEqual(SettingsErrorOf { try StagingArea(root: nil).slot(named: "a") }, .errno(EINVAL))
    }

    TestKit.test("files: a staged copy keeps its name (also a non-ASCII one), in a 0700 folder of a 0700 root") {
        let staging = StagingArea(root: FilesTest.stagingRoot())
        let source = makeTemporaryDirectory("src").appendingPathComponent("搜狗 词库 (1).scel")
        writeFile("你好\n世界\n", to: source)
        guard let item = try? staging.stage(copyOf: source) else { return TestKit.fail("not staged") }
        TestKit.expectEqual(item.file.lastPathComponent, "搜狗 词库 (1).scel")
        TestKit.expectEqual(item.folder.deletingLastPathComponent().path, staging.root?.path)
        TestKit.expectEqual(FileManager.default.contents(atPath: item.path), "你好\n世界\n".data(using: .utf8))
        TestKit.expectEqual(FilesTest.mode(staging.root!.path), 0o700, "the root")
        TestKit.expectEqual(FilesTest.mode(item.folder.path), 0o700, "the folder of the copy")
        TestKit.expect(FileManager.default.fileExists(atPath: source.path), "the user's file stays")
        TestKit.expectEqual(staging.liveCount, 1)
        staging.discard(item)
        TestKit.expectEqual(FilesTest.staged(staging), [], "discarded")
        TestKit.expectEqual(staging.liveCount, 0)
        // A link is copied as the file it points to (the input method never follows it out).
        let link = makeTemporaryDirectory("link").appendingPathComponent("list.txt")
        try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        guard let linked = try? staging.stage(copyOf: link) else { return TestKit.fail("link not staged") }
        var info = stat()
        TestKit.expect(lstat(linked.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG, "a file, not a link")
        staging.discardAll()
        TestKit.expectEqual(FilesTest.staged(staging), [], "discardAll")
        // A file that is not there: its errno with its path, and no folder left.
        TestKit.expectEqual(SettingsErrorOf { try staging.stage(copyOf: URL(fileURLWithPath: "/nonexistent/x.txt")) },
                            .errno(ENOENT, path: "/nonexistent/x.txt"))
        TestKit.expectEqual(FilesTest.staged(staging), [])
        TestKit.expectEqual(SettingsErrorOf { try staging.slot(named: "a/b") }, .errno(EINVAL, path: "a/b"))
    }

    TestKit.test("files: a staging root that is a link, open to others or another user's is refused") {
        let base = makeTemporaryDirectory("roots")
        let target = base.appendingPathComponent("real", isDirectory: true)
        try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        chmod(target.path, 0o700)
        let link = base.appendingPathComponent("zhiyi-l-staging")
        try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        TestKit.expectEqual(SettingsErrorOf { try StagingArea(root: link).slot(named: "a") }, .errno(ELOOP, path: link.path))
        let open = base.appendingPathComponent("zhiyi-o-staging", isDirectory: true)
        try? FileManager.default.createDirectory(at: open, withIntermediateDirectories: true)
        chmod(open.path, 0o755)
        TestKit.expectEqual(SettingsErrorOf { try StagingArea(root: open).slot(named: "a") }, .errno(EACCES, path: open.path))
        for mode: mode_t in [0o750, 0o710, 0o701] {  // open to the group only, or to others only
            chmod(open.path, mode)
            TestKit.expectEqual(SettingsErrorOf { try StagingArea(root: open).slot(named: "a") }, .errno(EACCES, path: open.path),
                                "mode \(String(mode, radix: 8))")
        }
        chmod(open.path, 0o700)
        TestKit.expectEqual(SettingsErrorOf { try StagingArea(root: open, uid: geteuid() + 1).slot(named: "a") },
                            .errno(EACCES, path: open.path), "another user's")
        TestKit.expect((try? StagingArea(root: open).slot(named: "a")) != nil, "the user's own 0700 folder is taken")
        TestKit.expectEqual((try? FileManager.default.contentsOfDirectory(atPath: target.path)) ?? ["?"], [], "nothing made through the link")
        // removeStale never works on a refused root.
        TestKit.expectEqual(StagingArea(root: link).removeStale(now: Date().addingTimeInterval(1e6)), 0)
    }

    TestKit.test("files: deliver replaces the destination in one step and removes the staged folder") {
        let staging = StagingArea(root: FilesTest.stagingRoot())
        let destination = makeTemporaryDirectory("dest").appendingPathComponent("备份.zhiyi-backup")
        writeFile("old", to: destination)
        guard let slot = try? staging.slot(named: destination.lastPathComponent) else { return TestKit.fail("no slot") }
        TestKit.expect(!FileManager.default.fileExists(atPath: slot.path), "a slot is only a folder")
        writeFile("new", to: slot.file)
        TestKit.expect(SettingsErrorOf { try staging.deliver(slot, to: destination) } == nil)
        TestKit.expectEqual(readText(destination.path), "new")
        TestKit.expectEqual((try? FileManager.default.contentsOfDirectory(atPath: destination.deletingLastPathComponent().path)) ?? [],
                            ["备份.zhiyi-backup"], "no partial file left beside it")
        TestKit.expectEqual(FilesTest.staged(staging), [])
        // Nothing written by the input method: its failure, and the folder goes too.
        guard let empty = try? staging.slot(named: "x.zhiyi-backup") else { return TestKit.fail("no slot") }
        TestKit.expectEqual(SettingsErrorOf { try staging.deliver(empty, to: destination) }, .serverError(EIO))
        TestKit.expectEqual(readText(destination.path), "new", "the destination is left alone")
        TestKit.expectEqual(FilesTest.staged(staging), [])
        // A destination that cannot be written: its errno and path; the old file stays.
        guard let third = try? staging.slot(named: "y.zhiyi-backup") else { return TestKit.fail("no slot") }
        writeFile("third", to: third.file)
        let nowhere = URL(fileURLWithPath: "/nonexistent-folder/y.zhiyi-backup")
        TestKit.expectEqual(SettingsErrorOf { try staging.deliver(third, to: nowhere) }, .errno(ENOENT, path: nowhere.path))
        TestKit.expectEqual(FilesTest.staged(staging), [])
    }

    TestKit.test("files: stale staging folders (older than a day) are removed at start; young and live ones stay") {
        let staging = StagingArea(root: FilesTest.stagingRoot())
        guard let live = try? staging.slot(named: "a"), let old = try? StagingArea(root: staging.root).slot(named: "b"),
              let young = try? StagingArea(root: staging.root).slot(named: "c") else { return TestKit.fail("no slots") }
        let now = Date()
        var times = [timeval(tv_sec: Int(now.timeIntervalSince1970) - 90_000, tv_usec: 0),
                     timeval(tv_sec: Int(now.timeIntervalSince1970) - 90_000, tv_usec: 0)]
        TestKit.expect(utimes(old.folder.path, &times) == 0 && utimes(live.folder.path, &times) == 0)
        times = [timeval(tv_sec: Int(now.timeIntervalSince1970) - 80_000, tv_usec: 0),
                 timeval(tv_sec: Int(now.timeIntervalSince1970) - 80_000, tv_usec: 0)]
        TestKit.expect(utimes(young.folder.path, &times) == 0)
        TestKit.expectEqual(staging.removeStale(now: now), 1)
        TestKit.expectEqual(Set(FilesTest.staged(staging)), Set([live.folder.lastPathComponent, young.folder.lastPathComponent]))
        staging.discardAll()
        TestKit.expectEqual(FilesTest.staged(staging), [young.folder.lastPathComponent], "discardAll takes this program's own")
    }

    // MARK: Names and texts

    TestKit.test("files: the backup name is <prefix><YYYYMMDD-HHMM>.zhiyi-backup, (2), (3) when taken") {
        let date = Date(timeIntervalSince1970: 1_791_441_000)  // 2026-10-08 06:30 UTC
        let shanghai = TimeZone(identifier: "Asia/Shanghai")!
        TestKit.expectEqual(BackupNaming.stamp(date, timeZone: shanghai), "20261008-1430")
        TestKit.expectEqual(BackupNaming.stamp(date, timeZone: TimeZone(identifier: "UTC")!), "20261008-0630")
        TestKit.expectEqual(BackupNaming.name(prefix: "知意输入法备份-", date: date, timeZone: shanghai) { _ in false },
                            "知意输入法备份-20261008-1430.zhiyi-backup")
        var taken: Set<String> = ["p20261008-1430.zhiyi-backup", "p20261008-1430 (2).zhiyi-backup"]
        TestKit.expectEqual(BackupNaming.name(prefix: "p", date: date, timeZone: shanghai) { taken.contains($0) },
                            "p20261008-1430 (3).zhiyi-backup")
        taken = ["p20261008-1430.zhiyi-backup"]
        TestKit.expectEqual(BackupNaming.name(prefix: "p", date: date, timeZone: shanghai) { taken.contains($0) },
                            "p20261008-1430 (2).zhiyi-backup")
        // The controller looks in the folder the dialog opens.
        let s = await FilesTest.setup()
        s.backup.now = { date }
        writeFile("x", to: s.documents.appendingPathComponent("b-20261008-1430.zhiyi-backup"))
        TestKit.expectEqual(s.backup.proposedName(prefix: "b-", in: s.documents), "b-20261008-1430 (2).zhiyi-backup")
    }

    TestKit.test("files: backup time and size read as editor_backup.cc shows them") {
        let shanghai = TimeZone(identifier: "Asia/Shanghai")!
        TestKit.expectEqual(BackupText.localTime("2026-10-07T06:30:00Z", timeZone: shanghai), "2026-10-07 14:30")
        TestKit.expectEqual(BackupText.localTime("2026-12-31T20:05:59Z", timeZone: shanghai), "2027-01-01 04:05")
        TestKit.expectEqual(BackupText.localTime("yesterday", timeZone: shanghai), "yesterday")
        TestKit.expectEqual(BackupText.localTime("2026-10-07T06:30:00", timeZone: shanghai), "2026-10-07T06:30:00")
        TestKit.expectEqual(BackupText.size(0), "0 KB")
        TestKit.expectEqual(BackupText.size(1), "1 KB")
        TestKit.expectEqual(BackupText.size(1025), "2 KB")
        TestKit.expectEqual(BackupText.size(1024 * 1024 - 1), "1024 KB")
        TestKit.expectEqual(BackupText.size(1024 * 1024), "1.0 MB")
        TestKit.expectEqual(BackupText.size(3_670_016), "3.5 MB")
    }

    TestKit.test("files: the word list extensions are the input method's (word_list_extension_supported)") {
        for name in ["a.scel", "A.SCEL", "b.dict.yaml", "c.yml", "d.TXT", "e.csv", "f.tsv", "词库.Txt"] {
            TestKit.expect(WordListOps.extensionSupported(name), name)
        }
        for name in ["a.scel.zip", "b.doc", "txt", "c.tx", "d.yaml ", "e", "f.cs v", "g.txt\u{301}"] {
            TestKit.expect(!WordListOps.extensionSupported(name), name)
        }
    }

    // MARK: Backup

    TestKit.test("files: export saves the window's edits first, sends export of the portable parts with 60 s, and moves the file") {
        let s = await FilesTest.setup()
        TestKit.expectEqual(s.backup.timeout, 60, "editor_backup.cc kBackupTimeoutMs")
        TestKit.expect(s.model.set("theme", .string("moon_dark")))
        let destination = s.documents.appendingPathComponent("我的 备份.zhiyi-backup")
        await s.backup.export(to: destination)
        TestKit.expectEqual(s.backup.prompt, .exported(path: destination.path))
        let requests = await s.fake.requests
        TestKit.expectEqual(requests.count, 1)
        TestKit.expectEqual(requests.first?.kind, .userBackup)
        TestKit.expectEqual(requests.first?.value.value(at: ["operation"]), .string("export"))
        TestKit.expectEqual(requests.first?.value.value(at: ["components"]), .int(4063))
        TestKit.expectEqual(requests.first?.timeout, 60)
        let path = requests.first?.value.value(at: ["path"])?.stringValue ?? ""
        TestKit.expect(path.hasPrefix(s.staging.root!.path + "/"), "written into the staging area: \(path)")
        TestKit.expectEqual((path as NSString).lastPathComponent, "export.zhiyi-backup", "under the fixed name, not the chosen one")
        // The edit reached the input method before the export: the backup has it.
        let saved = try? JSONValue.parse(FileManager.default.contents(atPath: destination.path) ?? Data())
        TestKit.expectEqual(saved?.value(at: ["config", "theme"]), .string("moon_dark"), "the edit made before Export… is in the file")
        TestKit.expectEqual(await s.fake.receivedPatches.count, 1)
        TestKit.expectEqual(FilesTest.staged(s.staging), [], "nothing left in the staging area")
        TestKit.expectEqual(s.folders.lastBackupFolder?.path, s.documents.path, "the folder is remembered")
        TestKit.expect(!s.backup.busy)
    }

    TestKit.test("files: a refused or failed export says why, writes nothing, and leaves no staged file") {
        let s = await FilesTest.setup()
        let destination = s.documents.appendingPathComponent("b.zhiyi-backup")
        await s.fake.scriptAnswer(.userBackup, SocketTest.json(#"{"operation":"export","succeeded":false,"error_code":13}"#))
        await s.backup.export(to: destination)
        TestKit.expectEqual(s.backup.prompt, .failed(.key("backup.export_failed")))
        TestKit.expect(!FileManager.default.fileExists(atPath: destination.path))
        TestKit.expectEqual(FilesTest.staged(s.staging).count, 0)
        await s.fake.failNextRequests([.serverUnavailable])
        await s.backup.export(to: destination)
        TestKit.expectEqual(s.backup.prompt, .failed(.failure(.serverUnavailable)), "not running: the connection's message")
        TestKit.expectEqual(FilesTest.staged(s.staging).count, 0)
        // The input method says done but wrote nothing: export_failed.
        await s.fake.scriptAnswer(.userBackup, SocketTest.json(
            #"{"operation":"export","succeeded":true,"error_code":0,"summary":{"format_version":1,"components":4063,"app_version":"x","created_at_utc":"t","entry_count":0,"total_size":0}}"#))
        await s.backup.export(to: destination)
        TestKit.expectEqual(s.backup.prompt, .failed(.key("backup.export_failed")))
        TestKit.expectEqual(FilesTest.staged(s.staging).count, 0)
        // A destination that cannot be written: the system's reason with its path.
        let nowhere = URL(fileURLWithPath: "/nonexistent-folder/b.zhiyi-backup")
        await s.backup.export(to: nowhere)
        TestKit.expectEqual(s.backup.prompt, .failed(.failure(.errno(ENOENT, path: nowhere.path))))
        TestKit.expectEqual(FilesTest.staged(s.staging).count, 0)
        // One at a time: while an export runs, Export… and Import… do nothing.
        await s.fake.holdRequests()
        let before = await s.fake.requests.count
        let first = Task { await s.backup.export(to: destination) }
        // Until the export's request is with the input method (held there).
        var polls = 0
        while await s.fake.requests.count == before, polls < 500 {
            try? await Task.sleep(nanoseconds: 10_000_000)
            polls += 1
        }
        let sent = await s.fake.requests.count
        TestKit.expectEqual(sent, before + 1, "the export is sent")
        TestKit.expect(s.backup.busy && FilesTest.staged(s.staging).count == 1)
        let returned = FilesTest.Count()
        let second = Task { await s.backup.export(to: s.documents.appendingPathComponent("c.zhiyi-backup")); returned.value += 1 }
        let picked = s.documents.appendingPathComponent("d.zhiyi-backup")
        FilesTest.writeBackup(ConfigSchema.defaultDocument(), to: picked)
        let third = Task { await s.backup.beginImport(from: picked); returned.value += 1 }
        TestKit.expect(await eventually(timeout: 2) { returned.value == 2 }, "both returned at once, while the export is held")
        await s.fake.releaseRequests()
        await first.value
        await second.value
        await third.value
        TestKit.expectEqual(await s.fake.requests.count, sent, "nothing else was sent")
        TestKit.expectEqual(s.backup.prompt, .exported(path: destination.path))
        TestKit.expect(!FileManager.default.fileExists(atPath: s.documents.appendingPathComponent("c.zhiyi-backup").path))
        TestKit.expectEqual(FilesTest.staged(s.staging).count, 0)
        try? FileManager.default.removeItem(at: destination)
        // Cancelled while the input method works: no question, nothing left.
        await s.fake.holdRequests()
        let task = Task { await s.backup.export(to: destination) }
        TestKit.expect(await eventually { s.backup.busy && FilesTest.staged(s.staging).count == 1 })
        task.cancel()
        await task.value
        await s.fake.releaseRequests()
        TestKit.expectEqual(s.backup.prompt, nil)
        TestKit.expectEqual(FilesTest.staged(s.staging).count, 0, "cancelled: the staged folder is removed")
        TestKit.expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    TestKit.test("files: import copies the backup to the staging area, inspects it, asks, imports, reloads, cleans up") {
        let s = await FilesTest.setup()
        let picked = s.documents.appendingPathComponent("旧电脑 备份.zhiyi-backup")
        FilesTest.writeBackup(SocketTest.json(#"{"theme":"moon_dark","engine":{"page_size":7}}"#), to: picked)
        let original = FileManager.default.contents(atPath: picked.path)
        await s.backup.beginImport(from: picked)
        TestKit.expectEqual(s.backup.prompt, .confirmImport(.key("backup.import_confirm", named: [
            "version": .literal("1.7.4"), "time": .literal("2026-10-07 14:30"), "size": .literal("2 KB")])))
        var requests = await s.fake.requests
        TestKit.expectEqual(requests.count, 1)
        TestKit.expectEqual(requests.last?.value.value(at: ["operation"]), .string("inspect"))
        TestKit.expectEqual(requests.last?.value.value(at: ["components"]), nil, "inspect has no components")
        TestKit.expectEqual(requests.last?.timeout, 60)
        let path = requests.last?.value.value(at: ["path"])?.stringValue ?? ""
        TestKit.expect(path.hasPrefix(s.staging.root!.path + "/") && path.hasSuffix("/旧电脑 备份.zhiyi-backup"), path)
        TestKit.expectEqual(requests.last?.file, original, "the input method read the copy, not the user's file")
        TestKit.expectEqual(FilesTest.staged(s.staging).count, 1, "the copy waits for the answers")
        TestKit.expectEqual(s.folders.lastBackupFolder?.path, s.documents.path)

        s.backup.confirmImport()
        TestKit.expectEqual(s.backup.prompt, .backupFirst)
        await s.backup.importWithoutBackup()
        TestKit.expectEqual(s.backup.prompt, .imported)
        requests = await s.fake.requests
        TestKit.expectEqual(requests.map { $0.value.value(at: ["operation"])?.stringValue ?? "" }, ["inspect", "import"])
        TestKit.expectEqual(requests.last?.value.value(at: ["path"])?.stringValue, path, "the same staged copy")
        TestKit.expectEqual(requests.last?.value.value(at: ["components"]), .int(4063))
        TestKit.expectEqual(requests.last?.timeout, 60)
        TestKit.expectEqual(s.model.document.value(at: ["theme"]), .string("moon_dark"), "the window shows the imported settings")
        TestKit.expectEqual(s.model.document.value(at: ["engine", "page_size"]), .int(7))
        TestKit.expectEqual(FilesTest.staged(s.staging), [], "the copy is deleted")
        TestKit.expect(FileManager.default.fileExists(atPath: picked.path), "the user's file stays")
    }

    TestKit.test("files: Back Up First exports, then imports; a failed export cancels the import") {
        let s = await FilesTest.setup(config: SocketTest.json(#"{"theme":"moon_light"}"#))
        let picked = s.documents.appendingPathComponent("in.zhiyi-backup")
        FilesTest.writeBackup(SocketTest.json(#"{"theme":"moon_dark"}"#), to: picked)
        await s.backup.beginImport(from: picked)
        s.backup.confirmImport()
        let safety = s.documents.appendingPathComponent("before.zhiyi-backup")
        await s.backup.backUpFirst(to: safety)
        TestKit.expectEqual(s.backup.prompt, .imported)
        TestKit.expectEqual(await s.fake.requests.map { $0.value.value(at: ["operation"])?.stringValue ?? "" }, ["inspect", "export", "import"])
        let saved = try? JSONValue.parse(FileManager.default.contents(atPath: safety.path) ?? Data())
        TestKit.expectEqual(saved?.value(at: ["config", "theme"]), .string("moon_light"), "the backup holds what was there before")
        TestKit.expectEqual(s.model.document.value(at: ["theme"]), .string("moon_dark"))
        TestKit.expectEqual(FilesTest.staged(s.staging), [])

        let t = await FilesTest.setup()
        await t.backup.beginImport(from: picked)
        t.backup.confirmImport()
        await t.fake.scriptAnswer(.userBackup, SocketTest.json(#"{"operation":"export","succeeded":false,"error_code":28}"#))
        await t.backup.backUpFirst(to: t.documents.appendingPathComponent("x.zhiyi-backup"))
        TestKit.expectEqual(t.backup.prompt, .failed(.key("backup.export_failed")))
        TestKit.expectEqual(await t.fake.requests.map { $0.value.value(at: ["operation"])?.stringValue ?? "" }, ["inspect", "export"],
                            "no import after a failed backup")
        TestKit.expectEqual(FilesTest.staged(t.staging), [], "the waiting copy is deleted")
        TestKit.expect(t.backup.pending == nil)
        // The other answers do nothing once the import was dropped.
        await t.backup.importWithoutBackup()
        TestKit.expectEqual(await t.fake.requests.count, 2)
    }

    TestKit.test("files: what a backup left out is said, and Back Up First asks before importing (Windows 1.9.3)") {
        let strings = UIStrings.load(language: "en-US", from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
        // One line for each reason, in the order of dictionary.js; a reason this program does not know is left out.
        let all: BackupProblems = ["not_written": ["f"], "no_room": ["e"], "too_large": ["d"], "in_use": ["c"], "bad_lines": ["b (3)"],
                                   "broken": ["skins\\mine", "a\nb", "…"], "new_reason": ["x"], "empty": []]
        guard let lines = UserFileMessages.leftOut(all)?.resolve(strings) else { return TestKit.fail("no lines") }
        let expected = [("broken", "skins/mine, a b, …"), ("bad_lines", "b (3)"), ("in_use", "c"), ("too_large", "d"), ("no_room", "e"), ("not_written", "f")]
            .map { strings("backup.problem.\($0.0)").replacingOccurrences(of: "{names}", with: $0.1) }
        TestKit.expectEqual(lines, expected.joined(separator: "\n"))
        TestKit.expect(UserFileMessages.leftOut([:]) == nil && UserFileMessages.leftOut(["broken": []]) == nil)
        let s = await FilesTest.setup(config: SocketTest.json(#"{"theme":"moon_light"}"#))
        let picked = s.documents.appendingPathComponent("in.zhiyi-backup")
        FilesTest.writeBackup(SocketTest.json(#"{"theme":"moon_dark"}"#), to: picked)
        await s.backup.beginImport(from: picked)
        s.backup.confirmImport()
        // The backup taken first lacks something: the question, and nothing imported yet.
        let inUse: BackupProblems = ["in_use": ["user.db"]]
        await s.fake.setBackupProblems(inUse)
        let safety = s.documents.appendingPathComponent("before.zhiyi-backup")
        await s.backup.backUpFirst(to: safety)
        guard case let .backupLeftOut(question)? = s.backup.prompt else { return TestKit.fail("no question: \(String(describing: s.backup.prompt))") }
        TestKit.expectEqual(question.resolve(strings), strings("backup.backup_left_out") + "\n\n"
                            + strings("backup.problem.in_use").replacingOccurrences(of: "{names}", with: "user.db"))
        TestKit.expect(FileManager.default.fileExists(atPath: safety.path), "the backup is there")
        TestKit.expectEqual(await s.fake.requests.count, 2, "inspect and export")
        // No: nothing imported, the copy goes. Yes: imported, and what that left out.
        s.backup.cancelImport()
        TestKit.expect(s.backup.prompt == nil && s.backup.pending == nil)
        TestKit.expectEqual(FilesTest.staged(s.staging), [])
        await s.backup.beginImport(from: picked)
        s.backup.confirmImport()
        await s.backup.backUpFirst(to: safety)
        await s.backup.importWithoutBackup()
        TestKit.expectEqual(s.backup.prompt, .imported)
        TestKit.expect(s.backup.importedMessage.resolve(strings).hasSuffix("user.db"))
        TestKit.expectEqual(s.model.document.value(at: ["theme"]), .string("moon_dark"))
        // An export: said with where it went.
        await s.backup.export(to: safety)
        TestKit.expectEqual(s.backup.prompt, .exported(path: safety.path, leftOut: inUse))
        // An import: said after "imported".
        let summary = BackupSummary(formatVersion: 2, components: BackupOps.withoutPlugins, appVersion: "1.9.3", createdAtUTC: "t",
                                    entryCount: 1, totalSize: 1)
        var result = BackupImportResult(summary: summary, importedCount: 3, skippedCount: 0)
        result.problems = ["bad_lines": ["phrases.ini (2)"]]
        let text = BackupController.importedMessage(result, notForMac: []).resolve(strings)
        TestKit.expectEqual(text, strings("backup.imported") + "\n\n" + strings("backup.import_left_out") + "\n"
                            + strings("backup.problem.bad_lines").replacingOccurrences(of: "{names}", with: "phrases.ini (2)"))
        // Data that cannot be read, or too much of it: its own text.
        await s.fake.scriptAnswer(.userBackup, SocketTest.json(#"{"operation":"export","succeeded":false,"error_code":\#(EILSEQ)}"#))
        await s.backup.export(to: s.documents.appendingPathComponent("x.zhiyi-backup"))
        TestKit.expectEqual(s.backup.prompt, .failed(.key("backup.export_failed_data")))
    }

    TestKit.test("files: the dictionaries a Rime dictionary names go to the staging area with it (Windows 1.9.3)") {
        func names(_ text: String, dashesNeeded: Bool = false) -> [String] { RimeTables.names(in: Array(text.utf8), dashesNeeded: dashesNeeded) }
        TestKit.expectEqual(names("# c\n---\nname: a\nimport_tables:\n  - base # main\n# note\n  - \"cn/词 库\"\n\n- 'x'\nsort: by_weight\n  - no\n...\n  - no\n"),
                            ["base", "cn/词 库", "x"])
        TestKit.expectEqual(names("name: a\r\nimport_tables: [a, 'b', , c] # d\r\n...\r\n"), ["a", "b", "c"], "no ---, a flow list")
        TestKit.expectEqual(names("---\nimport_tables: # those\n  - a\n"), ["a"], "no end: all header")
        TestKit.expectEqual(names("import_tables:\n  - a\n你好\tni hao\n"), [], "no header at all")
        TestKit.expectEqual(names("name: a\nimport_tables: [a]\n...\n", dashesNeeded: true), [])
        TestKit.expect(names("").isEmpty && names("\n\n").isEmpty && names("---").isEmpty)
        for elsewhere in ["../a", "/a", "\\a", "c:a", "", "a/../../b"] { TestKit.expectEqual(RimeTables.path(elsewhere, in: "/f"), nil, elsewhere) }

        let s = await FilesTest.setup()
        let folder = makeTemporaryDirectory("rime tables")
        try? FileManager.default.createDirectory(at: folder.appendingPathComponent("cn/deep"), withIntermediateDirectories: true)
        func write(_ name: String, _ text: String) { writeFile(text, to: folder.appendingPathComponent(name)) }
        write("main.dict.yaml", "---\nname: main\nimport_tables:\n  - cn/base\n  - gone\n  - ../outside\n  - main\n...\n你好\tni hao\n")
        write("cn/base.dict.yaml", "---\nname: base\nimport_tables: [deep/more, base]\n...\n世界\tshi jie\n")
        write("cn/deep/more.dict.yaml", "---\nname: more\n...\n朝阳\tzhao yang\n")
        write("other.dict.yaml", "---\nname: other\n...\n")
        writeFile("no", to: folder.deletingLastPathComponent().appendingPathComponent("outside.dict.yaml"))
        let picked = folder.appendingPathComponent("main.dict.yaml")
        guard let item = try? s.staging.stage(copyOf: picked) else { return TestKit.fail("not staged") }
        do { try RimeTables.stage(namedBy: picked, beside: item) } catch { TestKit.fail("\(error)") }
        let copied = (FileManager.default.enumerator(atPath: item.folder.path)?.allObjects as? [String] ?? []).filter { $0.hasSuffix(".yaml") }
        TestKit.expectEqual(copied.sorted(), ["cn/base.dict.yaml", "cn/deep/more.dict.yaml", "main.dict.yaml"], "the named ones and no other")
        TestKit.expectEqual(readText(item.folder.path + "/cn/deep/more.dict.yaml"), readText(folder.path + "/cn/deep/more.dict.yaml"))
        s.staging.discard(item)
        TestKit.expectEqual(FilesTest.staged(s.staging), [], "the tables go with the copy")
        // The import does it, and more than 64 MB together is refused before anything is sent.
        let big = folder.appendingPathComponent("gone.dict.yaml")
        FileManager.default.createFile(atPath: big.path, contents: nil)
        let handle = try? FileHandle(forWritingTo: big)
        try? handle?.truncate(atOffset: UInt64(RimeTables.maxBytes))
        try? handle?.close()
        await s.lists.beginImport(from: picked)
        TestKit.expectEqual(s.lists.prompt, .failed(.key("wordlists.error_too_large")))
        TestKit.expectEqual(await s.fake.requests.count, 0)
        TestKit.expectEqual(FilesTest.staged(s.staging), [])
        try? FileManager.default.removeItem(at: big)
        await s.lists.beginImport(from: picked)
        let path = await s.fake.requests.last?.value.value(at: ["path"])?.stringValue ?? ""
        TestKit.expect(FileManager.default.fileExists(atPath: (path as NSString).deletingLastPathComponent + "/cn/base.dict.yaml"), path)
        s.lists.cancelImport()
        TestKit.expectEqual(FilesTest.staged(s.staging), [])
    }

    TestKit.test("files: why words of a file were left out, an example of each, and the tables it misses (Windows 1.9.3)") {
        let strings = UIStrings.load(language: "en-US", from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
        var list = WordListInfo(name: "N", format: "rime", language: "zh", read: 9, added: 2, existing: 3, invalid: 4, pinyin: 2)
        TestKit.expect(UserFileMessages.leftOut(list).isEmpty)
        let plain = WordListsController.previewText(list).resolve(strings)
        let reasons = ["format", "unreadable", "language", "no_pinyin", "code", "text", "repeated"]
        list.skips = reasons.enumerated().map { WordListSkip(reason: $1, count: $0 + 1, example: "行\nx\($0)") }
        list.unusedPinyin = WordListSkip(count: 12, example: "嗯")
        list.missingTables = ["base", "…"]
        let text = WordListsController.previewText(list).resolve(strings)
        TestKit.expect(text.hasPrefix(plain + "\n\n"), "the question first: \(text)")
        for (index, reason) in reasons.enumerated() {
            let name = strings("wordlists.skip_" + reason)
            TestKit.expect(name != "wordlists.skip_" + reason && text.contains(name + ": \(index + 1), for example 行 x\(index)"), reason)
        }
        TestKit.expect(text.contains("12 words cannot be typed") && text.contains(strings("wordlists.missing_tables")) && text.contains("base"), text)
        TestKit.expect(!text.contains("{"), text)
        // No new word: with a reason only when words were left out.
        TestKit.expectEqual(UserFileMessages.nothingNew(WordListInfo(read: 4, existing: 4)), .key("wordlists.error_nothing_new"))
        let none = UserFileMessages.wordListImportFailure(WordListRefusal(code: WordListOps.errorNothingNew, list: list)).resolve(strings)
        TestKit.expect(none.contains("Words in the file: 9; already in the dictionary: 3; skipped: 4.") && none.contains(strings("wordlists.skips")), none)
        let empty = UserFileMessages.wordListImportFailure(WordListRefusal(code: WordListOps.errorNoWords, list: list)).resolve(strings)
        TestKit.expect(empty.hasPrefix(strings("wordlists.error_no_words") + "\n\n") && empty.contains(strings("wordlists.skips")), empty)
        // In the window: a preview without a new word, a notice with the reasons.
        let s = await FilesTest.setup()
        let file = s.documents.appendingPathComponent("a.txt")
        writeFile("你好\n", to: file)
        await s.fake.scriptAnswer(.wordList, SocketTest.json(#"{"operation":"preview","succeeded":true,"error_code":0,"lists":[],"list":{"read":1,"added":0,"invalid":1,"skips":[["text",1,"a"]]}}"#))
        await s.lists.beginImport(from: file)
        guard case let .notice(notice)? = s.lists.prompt else { return TestKit.fail("no notice") }
        TestKit.expect(notice.resolve(strings).contains(strings("wordlists.skip_text") + ": 1, for example a"), notice.resolve(strings))
    }

    TestKit.test("files: Back Up First never takes the plugins (Windows 1.9.0)") {
        let s = await FilesTest.setup()
        let picked = s.documents.appendingPathComponent("in.zhiyi-backup")
        FilesTest.writeBackup(SocketTest.json(#"{"theme":"moon_dark"}"#), to: picked)
        await s.backup.beginImport(from: picked)
        s.backup.confirmImport()
        await s.backup.backUpFirst(to: s.documents.appendingPathComponent("before.zhiyi-backup"))
        let requests = await s.fake.requests
        TestKit.expectEqual(requests.map { $0.value.value(at: ["components"])?.intValue ?? -1 }, [-1, 0xFDF & ~0x800, 0xFDF],
                            "inspect has none; the backup before leaves the plugins out; the import takes all")
        TestKit.expectEqual(BackupOps.withoutPlugins, 0x7DF)
        TestKit.expectEqual(BackupOps.pluginsComponent, 1 << 11, "user_backup.h kPlugins")
    }

    TestKit.test("files: over 50 MB of plugins, Export… asks first: with them, without them, or not at all") {
        let s = await FilesTest.setup()
        let plugins = makeTemporaryDirectory("plugins")
        let folder = plugins.appendingPathComponent("big/model", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // A sparse file: its size counts, its blocks are not written.
        let model = folder.appendingPathComponent("weights.bin")
        FileManager.default.createFile(atPath: model.path, contents: nil)
        let handle = try? FileHandle(forWritingTo: model)
        try? handle?.truncate(atOffset: 50 * 1024 * 1024)
        try? handle?.close()
        s.backup.pluginsFolder = { plugins }
        // Exactly 50 MB: no question (Windows asks above it).
        TestKit.expectEqual(BackupPlugins.size(of: plugins), 50 * 1024 * 1024)
        TestKit.expect(await s.backup.beginExport(), "the save dialog comes at once")
        TestKit.expectEqual(s.backup.prompt, nil)
        writeFile(String(repeating: "x", count: 2048), to: plugins.appendingPathComponent("big/plugin.json"))
        TestKit.expect(!(await s.backup.beginExport()), "the question first")
        TestKit.expectEqual(s.backup.prompt, .askPlugins(size: "50.0 MB"))
        // Without: the export leaves them out, in the usual time.
        s.backup.choosePlugins(false)
        TestKit.expectEqual(s.backup.prompt, nil)
        let destination = s.documents.appendingPathComponent("a.zhiyi-backup")
        await s.backup.export(to: destination)
        var last = await s.fake.requests.last
        TestKit.expectEqual(last?.value.value(at: ["components"]), .int(BackupOps.withoutPlugins))
        TestKit.expectEqual(last?.timeout, 60)
        // With: all of it, and time for the copying.
        TestKit.expect(!(await s.backup.beginExport()))
        s.backup.choosePlugins(true)
        await s.backup.export(to: destination)
        last = await s.fake.requests.last
        TestKit.expectEqual(last?.value.value(at: ["components"]), .int(BackupOps.portableComponents))
        TestKit.expectEqual(last?.timeout, BackupOps.largeTimeout)
        // The next export asks again; a small folder or none (the fake backend) does not.
        try? FileManager.default.removeItem(at: plugins.appendingPathComponent("big"))
        TestKit.expect(await s.backup.beginExport())
        await s.backup.export(to: destination)
        last = await s.fake.requests.last
        TestKit.expectEqual(last?.value.value(at: ["components"]), .int(BackupOps.portableComponents), "small: taken without asking")
        TestKit.expectEqual(last?.timeout, 60)
        s.backup.pluginsFolder = nil
        TestKit.expect(await s.backup.beginExport())
        s.backup.pluginsFolder = { throw SettingsError.serverUnavailable }
        TestKit.expect(await s.backup.beginExport(), "the folder is not known: no question")
    }

    TestKit.test("files: what \"imported\" says: items kept, plugins to allow again, plugins that cannot run on a Mac") {
        let summary = BackupSummary(formatVersion: 2, components: BackupOps.withoutPlugins, appVersion: "1.9.0",
                                    createdAtUTC: "t", entryCount: 1, totalSize: 1)
        var result = BackupImportResult(summary: summary, importedCount: 3, skippedCount: 0)
        TestKit.expect(!result.plugins)
        TestKit.expectEqual(BackupController.importedMessage(result, notForMac: ["x"]), .key("backup.imported"),
                            "no plugins in the backup: nothing about them")
        result.skippedCount = 2
        TestKit.expectEqual(BackupController.importedMessage(result, notForMac: []),
                            .key("backup.imported_skipped", named: ["count": .literal("2")]))
        result.summary.components = BackupOps.portableComponents
        TestKit.expect(result.plugins)
        let english = UIStrings.load(language: "en-US", from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
        let text = BackupController.importedMessage(result, notForMac: ["Win Rank", "Other"]).resolve(english)
        TestKit.expect(text.contains("2") && text.contains(english("backup.plugins_reconsent")), text)
        TestKit.expect(text.contains("Win Rank、Other") || text.contains("Win Rank, Other") || text.contains("Win Rank"), text)
        TestKit.expect(text.contains("command_macos"), text)
        TestKit.expect(!BackupController.importedMessage(result, notForMac: []).resolve(english).contains("command_macos"))

        // The plugins of a folder: by their plugin.json, with or without a macOS command.
        let folder = makeTemporaryDirectory("plugin-list")
        func plugin(_ id: String, _ manifest: String?) {
            let dir = folder.appendingPathComponent(id, isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if let manifest { writeFile(manifest, to: dir.appendingPathComponent("plugin.json")) }
        }
        plugin("mac", #"{"name":"Mac Rank","command":["rank.exe"],"command_macos":["./rank"]}"#)
        plugin("win", #"{"name":"Win Rank","command":["rank.exe"]}"#)
        plugin("noname", #"{"command":["a.exe"]}"#)
        plugin("empty", nil)
        let before = ["mac": BackupPlugins.Plugin(name: "Mac Rank", runsOnMac: true)]
        let after = BackupPlugins.list(in: folder)
        TestKit.expectEqual(after.keys.sorted(), ["mac", "noname", "win"], "a folder without plugin.json is not a plugin")
        TestKit.expectEqual(after["mac"]?.runsOnMac, true)
        TestKit.expectEqual(after["win"], BackupPlugins.Plugin(name: "Win Rank", runsOnMac: false))
        TestKit.expectEqual(BackupPlugins.notForMac(before: before, after: after), ["Win Rank", "noname"], "new ones only, by name")
        TestKit.expectEqual(BackupPlugins.notForMac(before: after, after: after), [], "nothing new")
        TestKit.expectEqual(BackupPlugins.list(in: folder.appendingPathComponent("none")), [:])
    }

    TestKit.test("files: an import reads the other pages' lists again and says what it brought") {
        let s = await FilesTest.setup()
        let picked = s.documents.appendingPathComponent("in.zhiyi-backup")
        FilesTest.writeBackup(SocketTest.json(#"{"theme":"moon_dark"}"#), to: picked)
        let reloaded = FilesTest.Count()
        s.backup.afterImport = { reloaded.value += 1 }
        await s.backup.beginImport(from: picked)
        s.backup.confirmImport()
        await s.backup.importWithoutBackup()
        TestKit.expectEqual(s.backup.prompt, .imported)
        TestKit.expectEqual(reloaded.value, 1)
        TestKit.expectEqual(await s.fake.requests.last?.timeout, 60, "a small backup: the usual time")
        // The fake's backup has every portable part, the plugins too: they wait to be allowed.
        guard case let .joined(parts, _) = s.backup.importedMessage else {
            return TestKit.fail("\(s.backup.importedMessage)")
        }
        TestKit.expectEqual(parts.first, .key("backup.imported"))
    }

    TestKit.test("files: a cancelled import question sends nothing more and deletes the copy") {
        let s = await FilesTest.setup()
        let picked = s.documents.appendingPathComponent("in.zhiyi-backup")
        FilesTest.writeBackup(SocketTest.json(#"{"theme":"moon_dark"}"#), to: picked)
        for answerAt in 0..<2 {
            await s.backup.beginImport(from: picked)
            if answerAt == 1 { s.backup.confirmImport() }
            TestKit.expectEqual(FilesTest.staged(s.staging).count, 1)
            s.backup.cancelImport()
            TestKit.expectEqual(s.backup.prompt, nil)
            TestKit.expectEqual(FilesTest.staged(s.staging), [], "cancelled at question \(answerAt + 1)")
            s.backup.confirmImport()
            TestKit.expectEqual(s.backup.prompt, nil, "nothing to confirm any more")
        }
        TestKit.expectEqual(await s.fake.requests.map { $0.value.value(at: ["operation"])?.stringValue ?? "" }, ["inspect", "inspect"])
        // A second pick while one waits: the first copy goes.
        await s.backup.beginImport(from: picked)
        await s.backup.beginImport(from: picked)
        TestKit.expectEqual(FilesTest.staged(s.staging).count, 1)
        s.backup.cancelImport()
    }

    TestKit.test("files: import errors read as editor_backup.cc maps them; the copy is always deleted") {
        let s = await FilesTest.setup()
        let picked = s.documents.appendingPathComponent("in.zhiyi-backup")
        FilesTest.writeBackup(SocketTest.json(#"{"theme":"moon_dark"}"#), to: picked)
        let cases: [(Int, String)] = [(Int(ENOENT), "backup.import_missing"), (Int(EADDRINUSE), "backup.import_hotkey"),
                                      (Int(EILSEQ), "backup.import_invalid"), (Int(EIO), "backup.import_failed"),
                                      (0, "backup.import_failed")]
        for (code, key) in cases {
            await s.backup.beginImport(from: picked)
            s.backup.confirmImport()
            await s.fake.scriptAnswer(.userBackup, SocketTest.json(#"{"operation":"import","succeeded":false,"error_code":\#(code)}"#))
            await s.backup.importWithoutBackup()
            TestKit.expectEqual(s.backup.prompt, .failed(.key(key)), "code \(code)")
            TestKit.expectEqual(FilesTest.staged(s.staging), [])
        }
        // Not a backup: the inspect refuses it.
        let junk = s.documents.appendingPathComponent("junk.zhiyi-backup")
        writeFile("not a backup", to: junk)
        await s.backup.beginImport(from: junk)
        TestKit.expectEqual(s.backup.prompt, .failed(.key("backup.import_invalid")))
        TestKit.expectEqual(FilesTest.staged(s.staging), [])
        TestKit.expect(s.backup.pending == nil)
        // The input method is not running: the connection's message, not "damaged".
        await s.fake.failNextRequests([.serverUnavailable])
        await s.backup.beginImport(from: picked)
        TestKit.expectEqual(s.backup.prompt, .failed(.failure(.serverUnavailable)))
        TestKit.expectEqual(FilesTest.staged(s.staging), [])
        // A file that cannot be read: its reason and path, nothing sent.
        let before = await s.fake.requests.count
        let missing = s.documents.appendingPathComponent("gone.zhiyi-backup")
        await s.backup.beginImport(from: missing)
        TestKit.expectEqual(s.backup.prompt, .failed(.failure(.errno(ENOENT, path: missing.path))))
        TestKit.expectEqual(await s.fake.requests.count, before)
        // Cancelled during the import: no question, the copy goes.
        await s.backup.beginImport(from: picked)
        s.backup.confirmImport()
        await s.fake.holdRequests()
        let task = Task { await s.backup.importWithoutBackup() }
        TestKit.expect(await eventually { s.backup.busy })
        task.cancel()
        await task.value
        await s.fake.releaseRequests()
        TestKit.expectEqual(s.backup.prompt, nil)
        TestKit.expectEqual(FilesTest.staged(s.staging), [])
    }

    TestKit.test("files: the dialogs start in the last folder while it exists, else in Documents") {
        let s = await FilesTest.setup()
        TestKit.expectEqual(s.backup.startFolder, s.documents)
        let other = makeTemporaryDirectory("other")
        s.folders.lastBackupFolder = other
        TestKit.expectEqual(s.backup.startFolder, other)
        try? FileManager.default.removeItem(at: other)
        TestKit.expectEqual(s.backup.startFolder, s.documents, "a folder that is gone")
        let file = s.documents.appendingPathComponent("f.txt")
        writeFile("x", to: file)
        s.folders.lastBackupFolder = file
        TestKit.expectEqual(s.backup.startFolder, s.documents, "not a folder")
    }

    // MARK: Word lists

    TestKit.test("files: word lists load, split My words off, and switch on and off") {
        let s = await FilesTest.setup()
        var a = WordListInfo(id: "list-1", name: "地名", fileName: "地名.scel", format: "scel", language: "zh", importedAt: "2026-12-01 10:00")
        a.added = 5; a.existing = 2; a.wubi = 3; a.guessed = 1
        let mine = WordListInfo(id: "my-zh", name: "我的词表", language: "zh", importedAt: "2026-12-02 09:00", enabled: false, added: 4, wubi: 1)
        let mineEn = WordListInfo(id: "my-en", name: "My words", language: "en", importedAt: "2026-12-03 09:00", enabled: false, added: 2)
        await s.fake.setWordLists([mine, a, mineEn])
        TestKit.expect(!s.lists.loaded)
        await s.lists.load()
        TestKit.expect(s.lists.loaded)
        TestKit.expectEqual(s.lists.fileLists.map(\.id), ["list-1"])
        TestKit.expectEqual(s.lists.myWords.map(\.id), ["my-zh", "my-en"])
        TestKit.expect(!s.lists.myWordsEnabled)
        TestKit.expectEqual(WordListsController.detail(of: a), .joined([
            .key("wordlists.detail_zh", named: ["added": .literal("5"), "existing": .literal("2"), "wubi": .literal("3"),
                                                "time": .literal("2026-12-01 10:00")]),
            .key("wordlists.detail_guessed", named: ["guessed": .literal("1")])], separator: ""))
        TestKit.expectEqual(s.lists.myWordsDetail, .joined([
            .key("wordlists.mine_zh", named: ["count": .literal("4"), "wubi": .literal("1")]),
            .key("wordlists.mine_en", named: ["count": .literal("2")]),
            .key("wordlists.mine_time", named: ["time": .literal("2026-12-03 09:00")])], separator: " · "))

        await s.lists.setEnabled("list-1", false)
        TestKit.expectEqual(await s.fake.wordListsKept.first { $0.id == "list-1" }?.enabled, false)
        TestKit.expectEqual(s.lists.fileLists.first?.enabled, false)
        let last = await s.fake.requests.last?.value
        TestKit.expectEqual(last, SocketTest.json(#"{"operation":"set_enabled","id":"list-1","enabled":false}"#))
        // Refused: the switch goes back, and the reason (storage has its own).
        await s.fake.scriptAnswer(.wordList, SocketTest.json(#"{"operation":"set_enabled","succeeded":false,"error_code":\#(WordListOps.errorStorage),"lists":[]}"#))
        await s.lists.setEnabled("list-1", true)
        TestKit.expectEqual(s.lists.fileLists.first?.enabled, false, "put back")
        TestKit.expectEqual(s.lists.prompt, .failed(.key("wordlists.error_storage")))
        await s.fake.failNextRequests([.timedOut])
        await s.lists.setEnabled("list-1", true)
        TestKit.expectEqual(s.lists.fileLists.first?.enabled, false)
        TestKit.expectEqual(s.lists.prompt, .failed(.failure(.timedOut)))
        await s.fake.scriptAnswer(.wordList, SocketTest.json(#"{"operation":"set_enabled","succeeded":false,"error_code":61,"lists":[]}"#))
        await s.lists.setEnabled("list-1", true)
        TestKit.expectEqual(s.lists.prompt, .failed(.key("wordlists.error_change")))

        await s.lists.setMyWordsEnabled(true)
        TestKit.expect(s.lists.myWordsEnabled)
        TestKit.expectEqual(await s.fake.wordListsKept.filter(\.isMyWords).map(\.enabled), [true, true], "both of My words")
        // A failure reloads what the input method keeps.
        await s.fake.scriptAnswer(.wordList, SocketTest.json(#"{"operation":"set_enabled","succeeded":false,"error_code":5,"lists":[]}"#))
        await s.lists.setMyWordsEnabled(false)
        TestKit.expectEqual(s.lists.prompt, .failed(.key("wordlists.error_change")))
        TestKit.expect(s.lists.myWordsEnabled, "reloaded: still on")
        // Loading fails: error_load (storage: error_storage).
        await s.fake.failNextRequests([.serverUnavailable])
        await s.lists.load()
        TestKit.expectEqual(s.lists.prompt, .failed(.failure(.serverUnavailable)))
        await s.fake.scriptAnswer(.wordList, SocketTest.json(#"{"operation":"list","succeeded":false,"error_code":5}"#))
        await s.lists.load()
        TestKit.expectEqual(s.lists.prompt, .failed(.key("wordlists.error_load")))
    }

    TestKit.test("files: removing a list asks first; My words go together; readings list the first 40") {
        let s = await FilesTest.setup()
        var a = WordListInfo(id: "list-1", name: "地名", language: "zh")
        a.guessed = 45
        await s.fake.setWordLists([a, WordListInfo(id: "my-zh", language: "zh", added: 3), WordListInfo(id: "my-en", language: "en", added: 2)])
        await s.lists.load()
        s.lists.askRemove("list-1")
        TestKit.expectEqual(s.lists.prompt, .confirmRemove(id: "list-1", .key("wordlists.remove_confirm", named: ["name": .literal("地名")])))
        TestKit.expectEqual(await s.fake.requests.count, 1, "asking sends nothing")
        s.lists.askRemoveMyWords()
        TestKit.expectEqual(s.lists.prompt, .confirmRemoveMyWords(.key("wordlists.mine_remove_confirm", named: ["count": .literal("5")])))

        // Readings: the fake has none kept for a seeded list; script 45 of them.
        let words = (0..<45).map { #"["词\#($0)","ci \#($0)"]"# }.joined(separator: ",")
        await s.fake.scriptAnswer(.wordList, SocketTest.json(#"{"operation":"guessed","succeeded":true,"error_code":0,"words":[\#(words)]}"#))
        await s.lists.showReadings("list-1")
        guard case let .readings(text)? = s.lists.prompt, case let .joined(parts, separator) = text else {
            return TestKit.fail("no readings: \(String(describing: s.lists.prompt))")
        }
        TestKit.expectEqual(separator, "\n")
        TestKit.expectEqual(parts.first, .key("wordlists.guessed_intro", named: ["name": .literal("地名")]))
        TestKit.expectEqual(parts.filter { if case .literal(let t) = $0 { return t.hasPrefix("词") } else { return false } }.count, 40)
        TestKit.expectEqual(parts.last, .key("wordlists.guessed_more", named: ["count": .literal("45")]))
        TestKit.expectEqual(await s.fake.requests.last?.value, SocketTest.json(#"{"operation":"guessed","id":"list-1"}"#))

        await s.lists.remove("list-1")
        TestKit.expectEqual(s.lists.fileLists, [])
        TestKit.expectEqual(await s.fake.requests.last?.value, SocketTest.json(#"{"operation":"remove","id":"list-1"}"#))
        await s.lists.removeMyWords()
        TestKit.expectEqual(s.lists.lists, [])
        TestKit.expectEqual(s.lists.prompt, nil)
        let removed = await s.fake.requests.suffix(2).map { $0.value.value(at: ["id"])?.stringValue ?? "" }
        TestKit.expectEqual(Set(removed), ["my-zh", "my-en"])
        // A refused removal says why.
        await s.fake.setWordLists([a])
        await s.lists.load()
        await s.fake.scriptAnswer(.wordList, SocketTest.json(#"{"operation":"remove","succeeded":false,"error_code":\#(WordListOps.errorStorage)}"#))
        await s.lists.remove("list-1")
        TestKit.expectEqual(s.lists.prompt, .failed(.key("wordlists.error_storage")))
    }

    TestKit.test("files: a word list import is refused by its extension first, then previewed, asked and imported from the staging area") {
        let s = await FilesTest.setup()
        let folder = makeTemporaryDirectory("lists")
        let bad = folder.appendingPathComponent("词库.doc")
        writeFile("你好\n", to: bad)
        await s.lists.beginImport(from: bad)
        TestKit.expectEqual(s.lists.prompt, .failed(.key("wordlists.error_extension")))
        TestKit.expectEqual(await s.fake.requests.count, 0, "nothing sent")
        TestKit.expectEqual(FilesTest.staged(s.staging), [], "nothing copied")

        let file = folder.appendingPathComponent("常用 词库 ①.txt")
        writeFile("你好\n世界\n~朝阳\n", to: file)
        await s.lists.beginImport(from: file)
        TestKit.expectEqual(s.lists.prompt, .confirmImport(.key("wordlists.preview", named: [
            "name": .literal("常用 词库 ①"), "format": .key("wordlists.format_pinyin_text"), "read": .literal("3"),
            "added": .literal("3"), "existing": .literal("0"), "invalid": .literal("0"),
            "typing": .joined([.key("wordlists.preview_zh", named: ["pinyin": .literal("3"), "wubi": .literal("0")]),
                               .key("wordlists.preview_guessed", named: ["guessed": .literal("1")])], separator: "\n"),
        ])))
        let preview = await s.fake.requests.last
        let path = preview?.value.value(at: ["path"])?.stringValue ?? ""
        TestKit.expectEqual(preview?.value.value(at: ["operation"]), .string("preview"))
        TestKit.expect(path.hasPrefix(s.staging.root!.path + "/") && path.hasSuffix("/常用 词库 ①.txt"), "the copy keeps the name: \(path)")
        TestKit.expectEqual(preview?.file, "你好\n世界\n~朝阳\n".data(using: .utf8))
        TestKit.expectEqual(FilesTest.staged(s.staging).count, 1)
        await s.lists.confirmImport()
        TestKit.expectEqual(s.lists.prompt, nil)
        TestKit.expectEqual(s.lists.fileLists.map(\.name), ["常用 词库 ①"])
        TestKit.expectEqual(await s.fake.wordListsKept.map(\.fileName), ["常用 词库 ①.txt"], "the input method keeps the file's name")
        TestKit.expectEqual(await s.fake.requests.last?.value, SocketTest.json(#"{"operation":"import","path":"\#(path)"}"#))
        TestKit.expectEqual(FilesTest.staged(s.staging), [], "the copy is deleted")

        // The same file again: the input method says which list has it.
        await s.lists.beginImport(from: file)
        TestKit.expectEqual(s.lists.prompt, .failed(.key("wordlists.error_duplicate", named: ["name": .literal("常用 词库 ①")])))
        TestKit.expectEqual(FilesTest.staged(s.staging), [])
        // Nothing new: a notice, nothing kept.
        await s.fake.scriptAnswer(.wordList, SocketTest.json(#"{"operation":"preview","succeeded":true,"error_code":0,"lists":[],"list":{"read":4,"added":0}}"#))
        await s.lists.beginImport(from: file)
        TestKit.expectEqual(s.lists.prompt, .notice(.key("wordlists.error_nothing_new")))
        TestKit.expectEqual(FilesTest.staged(s.staging), [])
        // English: its own typing line.
        let english = folder.appendingPathComponent("words.csv")
        writeFile("hello\nworld\n", to: english)
        await s.lists.beginImport(from: english)
        guard case let .confirmImport(.key(_, _, named))? = s.lists.prompt else { return TestKit.fail("no question") }
        TestKit.expectEqual(named["typing"], .key("wordlists.preview_en"))
        TestKit.expectEqual(named["format"], .key("wordlists.format_english_text"))
        s.lists.cancelImport()
        TestKit.expectEqual(FilesTest.staged(s.staging), [], "cancelled: the copy goes")
        let operations = await s.fake.requests.map { $0.value.value(at: ["operation"])?.stringValue ?? "" }
        TestKit.expectEqual(operations, ["preview", "import", "preview", "preview", "preview"], "no import after the cancel")
        await s.lists.confirmImport()
        TestKit.expectEqual(await s.fake.requests.count, 5, "nothing to confirm any more")
        // The import itself refused (too many English lists) and cancelled while it waits.
        await s.lists.beginImport(from: english)
        await s.fake.scriptAnswer(.wordList, SocketTest.json(#"{"operation":"import","succeeded":false,"error_code":\#(WordListOps.errorTooMany),"list":{"language":"en"}}"#))
        await s.lists.confirmImport()
        TestKit.expectEqual(s.lists.prompt, .failed(.key("wordlists.error_too_many_en", named: ["count": .literal("64")])))
        TestKit.expectEqual(FilesTest.staged(s.staging), [])
        await s.lists.beginImport(from: english)
        await s.fake.holdRequests()
        let task = Task { await s.lists.confirmImport() }
        TestKit.expect(await eventually { s.lists.busy })
        task.cancel()
        await task.value
        await s.fake.releaseRequests()
        TestKit.expectEqual(s.lists.prompt, nil)
        TestKit.expectEqual(FilesTest.staged(s.staging), [], "cancelled import: the copy goes")
    }

    TestKit.test("files: word list refusals read as import_error_text maps them") {
        let cases: [(Int, String)] = [
            (WordListOps.errorStorage, "wordlists.error_storage"), (WordListOps.errorExtension, "wordlists.error_extension"),
            (WordListOps.errorFormat, "wordlists.error_format"), (WordListOps.errorNoWords, "wordlists.error_no_words"),
            (WordListOps.errorNoPinyin, "wordlists.error_no_pinyin"), (WordListOps.errorTooLarge, "wordlists.error_too_large"),
            (WordListOps.errorNothingNew, "wordlists.error_nothing_new"), (Int(ENOENT), "wordlists.error_open"),
            (Int(EIO), "wordlists.error_failed"), (0x2000_000A, "wordlists.error_failed"),
        ]
        for (code, key) in cases {
            TestKit.expectEqual(UserFileMessages.wordListImportFailure(WordListRefusal(code: code)), .key(key), "code \(code)")
        }
        TestKit.expectEqual(UserFileMessages.wordListImportFailure(WordListRefusal(code: WordListOps.errorTooMany, language: "zh")),
                            .key("wordlists.error_too_many_zh", named: ["count": .literal("64")]))
        TestKit.expectEqual(UserFileMessages.wordListImportFailure(WordListRefusal(code: WordListOps.errorDuplicate, existingName: "旧")),
                            .key("wordlists.error_duplicate", named: ["name": .literal("旧")]))
        TestKit.expectEqual(UserFileMessages.wordListImportFailure(SettingsError.timedOut), .failure(.timedOut))
        TestKit.expectEqual(UserFileMessages.wordListImportFailure(SettingsError.malformedReply("x")), .key("wordlists.error_failed"))
        // Every text resolves in both languages, with its values filled in.
        let directory = URL(fileURLWithPath: TestKit.stagedStringsDirectory)
        for language in ["zh-CN", "en-US"] {
            let strings = UIStrings.load(language: language, from: directory)
            let text = UserFileMessages.wordListImportFailure(WordListRefusal(code: WordListOps.errorDuplicate, existingName: "旧表")).resolve(strings)
            TestKit.expect(text.contains("旧表") && !text.contains("{name}"), text)
            let preview = WordListsController.previewText(WordListInfo(name: "N", format: "scel", language: "zh", read: 9, added: 7,
                                                                       existing: 1, invalid: 1, pinyin: 6, wubi: 2, guessed: 3)).resolve(strings)
            TestKit.expect(!preview.contains("{"), "\(language): every placeholder filled: \(preview)")
            TestKit.expect(preview.contains(strings("wordlists.format_scel")))
        }
    }
}

/// The SettingsError `body` threw (nil when it did not throw).
func SettingsErrorOf(_ body: () throws -> Any) -> SettingsError? {
    do {
        _ = try body()
        return nil
    } catch {
        return error as? SettingsError ?? .malformedReply("\(error)")
    }
}
