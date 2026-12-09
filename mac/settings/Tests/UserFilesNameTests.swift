// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Long file names (the names the file system or the input method make out of a user's name), which
// path a failed copy names, and what stops an export (a failed save, nothing else). The same names
// against the input method's own file writer are in InteropTests.swift.
//
// A name's limit: APFS takes 255 UTF-16 code units (255 CJK characters are 765 bytes and fit),
// some other file systems 255 bytes (85 CJK characters).

import Darwin
import Foundation

@MainActor
enum NameTest {
    /// A name of exactly 255 bytes of UTF-8, mostly CJK, ending in `suffix`.
    static func bytes255(_ suffix: String) -> String {
        let room = 255 - suffix.utf8.count
        return String(repeating: "备", count: room / 3) + String(repeating: "a", count: room % 3) + suffix
    }

    /// A name of exactly 255 UTF-16 code units (APFS's limit), CJK, ending in `suffix`.
    static func units255(_ suffix: String) -> String {
        String(repeating: "备", count: 255 - suffix.utf16.count) + suffix
    }

    /// A file made with POSIX calls, so that the name on disk has exactly these bytes (a URL made
    /// from a name decomposes it), and its URL as a listing of the folder gives it, which is how a
    /// picked file arrives.
    static func make(_ name: String, in folder: URL, contents: String) -> URL? {
        let descriptor = open(folder.path + "/" + name, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { return nil }
        let written = contents.utf8CString.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count - 1) }
        close(descriptor)
        guard written == contents.utf8.count else { return nil }
        let listed = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return listed.first { Array($0.lastPathComponent.utf8) == Array(name.utf8) }
    }

    /// The bytes after the last "/" (String equality takes composed and decomposed for the same).
    static func nameBytes(_ path: String) -> [UInt8] {
        Array(Array(path.utf8).split(separator: UInt8(ascii: "/")).last ?? [])
    }

    static func read(_ path: String) -> String? {
        let descriptor = open(path, O_RDONLY)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = Darwin.read(descriptor, &buffer, buffer.count)
        return count < 0 ? nil : String(decoding: buffer[0..<count], as: UTF8.self)
    }
}

@MainActor
func registerUserFilesNameTests() {
    // MARK: Export

    TestKit.test("names: an export is staged as export.zhiyi-backup, whatever the chosen file is called") {
        TestKit.expectEqual(StagingArea.exportSlotName, "export.zhiyi-backup")
        // What the input method's writer adds: ".tmp.<pid>.<sequence>", two 32-bit numbers at most.
        TestKit.expect(StagingArea.exportSlotName.utf8.count + ".tmp.4294967295.4294967295".utf8.count <= 255)
        let s = await FilesTest.setup()
        let names = ["b.zhiyi-backup", "我的 备份 ①.zhiyi-backup", NameTest.bytes255(".zhiyi-backup"),
                     NameTest.units255(".zhiyi-backup"), "no extension"]
        TestKit.expectEqual(names[2].utf8.count, 255)
        TestKit.expectEqual(names[3].utf16.count, 255)
        for (index, name) in names.enumerated() {
            let out = makeTemporaryDirectory("export")
            let destination = out.appendingPathComponent(name)
            await s.backup.export(to: destination)
            let label = "\(name.utf16.count) units, \(name.utf8.count) bytes"
            TestKit.expectEqual(s.backup.prompt, .exported(path: destination.path), label)
            let requests = await s.fake.requests
            TestKit.expectEqual(requests.count, index + 1, label)
            let path = requests.last?.value.value(at: ["path"])?.stringValue ?? ""
            TestKit.expectEqual(NameTest.nameBytes(path), Array("export.zhiyi-backup".utf8), label)
            TestKit.expectEqual(((path as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent,
                                s.staging.root?.path, "in a folder of its own in the staging area")
            TestKit.expectEqual((try? FileManager.default.contentsOfDirectory(atPath: out.path)) ?? [], [name],
                                "delivered under the chosen name: \(label)")
            TestKit.expectEqual(FilesTest.staged(s.staging), [], label)
        }
        // Back Up First… is the same export.
        let picked = s.documents.appendingPathComponent("in.zhiyi-backup")
        FilesTest.writeBackup(SocketTest.json(#"{"theme":"moon_dark"}"#), to: picked)
        await s.backup.beginImport(from: picked)
        s.backup.confirmImport()
        await s.backup.backUpFirst(to: s.documents.appendingPathComponent(NameTest.units255(".zhiyi-backup")))
        TestKit.expectEqual(s.backup.prompt, .imported)
        let exports = await s.fake.requests.filter { $0.value.value(at: ["operation"]) == .string("export") }
        TestKit.expectEqual(exports.count, names.count + 1)
        TestKit.expectEqual(NameTest.nameBytes(exports.last?.value.value(at: ["path"])?.stringValue ?? ""),
                            Array("export.zhiyi-backup".utf8))
    }

    // MARK: Import staging

    TestKit.test("names: a staged copy's name is the picked one byte for byte, also one that would not fit decomposed") {
        let staging = StagingArea(root: FilesTest.stagingRoot())
        let hangul = String(repeating: "\u{d55c}", count: 100) + ".txt"          // NFD: 304 units
        let accented = String(repeating: "\u{e9}", count: 251) + ".txt"          // NFD: 506 units
        let decomposed = String(repeating: "\u{1112}\u{1161}\u{11ab}", count: 83) + ".txt"  // on disk so already
        let names = [hangul, accented, decomposed, NameTest.bytes255(".txt"), NameTest.units255(".txt")]
        // The names are what they are meant to be.
        TestKit.expect(URL(fileURLWithPath: "/x/" + hangul).lastPathComponent.utf16.count > 255,
                       "a URL made from the name would not fit")
        TestKit.expectEqual(accented.utf16.count, 255)
        for name in names {
            let label = "\(name.utf16.count) units, \(name.utf8.count) bytes"
            let folder = makeTemporaryDirectory("long")
            guard let picked = NameTest.make(name, in: folder, contents: "你好\n") else {
                TestKit.fail("the file could not be made and picked: \(label)")
                continue
            }
            let item: StagingArea.Item
            do { item = try staging.stage(copyOf: picked) } catch {
                TestKit.fail("not staged (\(label)): \(String(describing: error).prefix(40))")
                continue
            }
            TestKit.expectEqual(NameTest.nameBytes(item.path), Array(name.utf8), "the picked name's bytes: \(label)")
            TestKit.expectEqual(NameTest.read(item.path), "你好\n", label)
            staging.discard(item)
            TestKit.expectEqual(FilesTest.staged(staging), [], "discarded: \(label)")
            TestKit.expectEqual(staging.liveCount, 0, label)
            // One left by a run that did not end goes with the next start's sweep.
            let earlier = StagingArea(root: staging.root)
            TestKit.expect((try? earlier.stage(copyOf: picked)) != nil, label)
            TestKit.expectEqual(staging.removeStale(now: Date().addingTimeInterval(2 * StagingArea.maxAge)), 1, label)
            TestKit.expectEqual(FilesTest.staged(staging), [], "swept: \(label)")
        }
    }

    // MARK: Which path a failed copy names

    TestKit.test("names: a failed copy names the staged file when it is that one, else the picked file") {
        let folder = makeTemporaryDirectory("copy")
        let source = folder.appendingPathComponent("词库.txt").path
        TestKit.expect(FileManager.default.createFile(atPath: source, contents: Data(repeating: 65, count: 64 * 1024)))
        func failure(_ from: String, _ to: String) -> SettingsError? {
            SettingsErrorOf { try StagingArea.copyData(from: from, to: to) }
        }

        // The target cannot be made.
        let missing = folder.path + "/no-such-folder/copy.txt"
        TestKit.expectEqual(failure(source, missing), .errno(ENOENT, path: missing))
        let taken = folder.path + "/taken.txt"
        writeFile("keep", to: URL(fileURLWithPath: taken))
        TestKit.expectEqual(failure(source, taken), .errno(EEXIST, path: taken))
        TestKit.expectEqual(readText(taken), "keep", "a file already there is not touched")
        let closed = folder.path + "/closed"
        mkdir(closed, 0o500)
        defer { chmod(closed, 0o700) }
        TestKit.expectEqual(failure(source, closed + "/copy.txt"), .errno(EACCES, path: closed + "/copy.txt"))

        // The source cannot be opened.
        let target = folder.path + "/copy.txt"
        TestKit.expectEqual(failure(folder.path + "/nothing.txt", target), .errno(ENOENT, path: folder.path + "/nothing.txt"))
        chmod(source, 0)
        TestKit.expectEqual(failure(source, target), .errno(EACCES, path: source))
        chmod(source, 0o600)

        // The copy itself fails on the written side: the largest file this process may write is
        // made smaller than the source for the one call (SIGXFSZ ignored first, so the write
        // fails instead of ending the process). Nothing is printed in between.
        let previousHandler = signal(SIGXFSZ, SIG_IGN)
        var previous = rlimit()
        guard getrlimit(RLIMIT_FSIZE, &previous) == 0 else { return TestKit.fail("getrlimit") }
        var small = previous
        small.rlim_cur = 4096
        guard setrlimit(RLIMIT_FSIZE, &small) == 0 else { return TestKit.fail("setrlimit") }
        let full = failure(source, target)
        let restored = setrlimit(RLIMIT_FSIZE, &previous)
        signal(SIGXFSZ, previousHandler)
        TestKit.expectEqual(restored, 0)
        TestKit.expectEqual(full, .errno(EFBIG, path: target))
        TestKit.expect(!FileManager.default.fileExists(atPath: target), "the half-written copy is removed")
    }

    // MARK: What stops an export

    TestKit.test("names: an export is not stopped by a message dismissed, or another one reported, during its flush") {
        let s = await FilesTest.setup()
        // An older failed save whose message is still there.
        TestKit.expect(s.model.set("theme", .string("moon_dark")))
        await s.fake.failNextPatches([.rejected])
        await s.model.flush()
        TestKit.expect(s.model.failure != nil)
        TestKit.expectEqual(s.model.failedSaves, 1)

        for (index, during) in ["dismiss", "report"].enumerated() {
            TestKit.expect(s.model.set("engine.page_size", .int(6 + index)))
            await s.fake.hold()
            let destination = s.documents.appendingPathComponent("\(during).zhiyi-backup")
            let task = Task { await s.backup.export(to: destination) }
            await s.fake.waitForPatches(2 + index)
            if during == "dismiss" { s.model.dismissFailure() } else { s.model.report(SettingsError.timedOut) }
            await s.fake.release()
            await task.value
            TestKit.expectEqual(s.backup.prompt, .exported(path: destination.path), "\(during): nothing failed to save")
        }
        TestKit.expectEqual(s.model.failedSaves, 1, "a reported failure is not a save")
    }

    TestKit.test("names: an export is stopped by a save that failed during its flush, though its message was dismissed") {
        let s = await FilesTest.setup()
        TestKit.expect(s.model.set("theme", .string("moon_dark")))
        await s.fake.hold()
        await s.fake.failNextPatches([.rejected])
        let destination = s.documents.appendingPathComponent("b.zhiyi-backup")
        let task = Task { await s.backup.export(to: destination) }
        await s.fake.waitForPatches(1)
        // An edit made while the first save is out: a second save follows it.
        TestKit.expect(s.model.set("engine.page_size", .int(8)))
        await s.fake.releaseHeld()  // the first fails
        await s.fake.waitForPatches(2)
        TestKit.expect(await eventually { s.model.failure != nil }, "the first save's message")
        s.model.dismissFailure()
        await s.fake.release()
        await task.value
        TestKit.expectEqual(s.backup.prompt, .failed(.key("mac.backup.export_unsaved")))
        TestKit.expectEqual(await s.fake.requests.count, 0, "no export sent")

        // A save already on its way when Export… is chosen, which then fails.
        TestKit.expect(s.model.set("theme", .string("moon_dark")))
        await s.fake.hold()
        await s.fake.failNextPatches([.rejected])
        let saving = Task { await s.model.flush() }
        await s.fake.waitForPatches(3)
        let second = Task { await s.backup.export(to: destination) }
        TestKit.expect(await eventually { s.backup.busy }, "the export waits for the save")
        await s.fake.release()
        await saving.value
        await second.value
        TestKit.expectEqual(s.backup.prompt, .failed(.key("mac.backup.export_unsaved")))
        TestKit.expectEqual(await s.fake.requests.count, 0, "no export sent")
    }
}
