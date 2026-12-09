// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Offline packages (PackArchive.swift): zips made by /usr/bin/zip (stored, deflated, zip64), folders
// and chosen manifests; what is refused.

import Darwin
import Foundation

@MainActor
func registerPackArchiveTests() {
    func voicePackage(_ release: TestRelease, _ kind: VoiceModelKind = .senseVoice) -> (folder: URL, files: [(String, Data)]) {
        let files = voiceFiles(kind, size: 150_000)
        let manifest = voiceManifest(version: 2, files: files.map { packFile($0.0, $0.1) })
        return (release.package(manifest, name: kind.manifestName, files: files), files)
    }

    func extractAll(_ package: OfflinePackage, _ files: [(String, Data)], line: UInt = #line) {
        let out = makeTemporaryDirectory("out")
        for (name, data) in files {
            let error = packError { try package.extract(packFile(name, data), to: out.appendingPathComponent(name)) }
            TestKit.expectEqual(error, nil, name, line: line)
            TestKit.expect(readData(out.appendingPathComponent(name)) == data, name, line: line)
        }
        TestKit.expectEqual(packTree(out), files.map(\.0).sorted(), line: line)
    }

    TestKit.test("packs offline: a zip, stored, deflated or zip64, and the folder or manifest of the same files") {
        let release = TestRelease()
        defer { release.server.stop() }
        let (folder, files) = voicePackage(release)
        let names = packTree(folder)
        for (label, options) in [("stored", ["-0"]), ("deflated", ["-9"]), ("zip64", ["-0", "-fz"])] {
            let zip = makeTemporaryDirectory("zip").appendingPathComponent("zhiyi-offline-voice.zip")
            TestKit.expect(makeZip(zip, of: folder, names: names, options: options), label)
            do {
                let package = try OfflinePackage.open(zip, trust: release.trust)
                TestKit.expectEqual(package.kind, .voice(.senseVoice), label)
                TestKit.expect(package.isZip)
                TestKit.expectEqual(package.voice?.files.count, files.count)
                extractAll(package, files)
            } catch {
                TestKit.fail("\(label): \(error)")
            }
        }
        for chosen in [folder, folder.appendingPathComponent("voice.json")] {
            guard let package = try? OfflinePackage.open(chosen, trust: release.trust) else {
                TestKit.fail("\(chosen.lastPathComponent) did not open")
                continue
            }
            TestKit.expect(!package.isZip)
            TestKit.expectEqual(package.location.standardizedFileURL.path, folder.standardizedFileURL.path)
            extractAll(package, files)
        }
    }

    TestKit.test("packs offline: the translator needs its model, not the Windows runtime") {
        let release = TestRelease()
        defer { release.server.stop() }
        let model = testBytes(200_000)
        let folder = release.package(translatorManifest(version: 5, model: packFile("m.gguf", model)), name: "translator.json",
                                     files: [("m.gguf", model)])
        let package = try? OfflinePackage.open(folder, trust: release.trust)
        TestKit.expectEqual(package?.kind, .translator)
        TestKit.expectEqual(package?.translator?.model.file, "m.gguf")
        unlink(folder.appendingPathComponent("m.gguf").path)
        TestKit.expectEqual(packError { _ = try OfflinePackage.open(folder, trust: release.trust) }, .invalid)
    }

    TestKit.test("packs offline: a glossary package holds some of its packs") {
        let release = TestRelease()
        defer { release.server.stop() }
        let zhen = testGlossary("zh", "en", version: 2), enzh = testGlossary("en", "zh", version: 2)
        let manifest = glossaryManifest([glossaryItem("zh", "en", version: 2, data: zhen), glossaryItem("zh", "ja", version: 2, data: zhen),
                                         glossaryItem("en", "zh", version: 2, data: enzh)])
        let folder = release.package(manifest, name: "glossary.json", files: [("zh-en.v2.gloss", zhen), ("en-zh.v2.gloss", enzh)])
        TestKit.expectEqual((try? OfflinePackage.open(folder, trust: release.trust))?.glossaries.map(\.id), ["zh-en", "en-zh"])
        // One of another size is not "held"; none held is not a package.
        writeData(zhen + Data([0]), to: folder.appendingPathComponent("zh-en.v2.gloss"))
        TestKit.expectEqual((try? OfflinePackage.open(folder, trust: release.trust))?.glossaries.map(\.id), ["en-zh"])
        unlink(folder.appendingPathComponent("en-zh.v2.gloss").path)
        TestKit.expectEqual(packError { _ = try OfflinePackage.open(folder, trust: release.trust) }, .invalid)
    }

    TestKit.test("packs offline: what is not a package") {
        let release = TestRelease()
        defer { release.server.stop() }
        let (folder, files) = voicePackage(release)
        let names = packTree(folder)
        @MainActor
        func zip(_ names: [String], from source: URL, options: [String] = ["-0"]) -> URL {
            let url = makeTemporaryDirectory("zip").appendingPathComponent("p.zip")
            TestKit.expect(makeZip(url, of: source, names: names, options: options))
            return url
        }
        @MainActor
        func refused(_ url: URL, _ expected: PackError = .invalid, trust: PackTrust? = nil, line: UInt = #line) {
            TestKit.expectEqual(packError { _ = try OfflinePackage.open(url, trust: trust ?? release.trust) }, expected, line: line)
        }
        refused(folder, trust: PackTrust.product)                                   // another key
        refused(zip(names.filter { $0 != "voice.json.sig" }, from: folder))          // no signature
        refused(zip(names.filter { $0 != "tokens.txt" }, from: folder))              // a file missing
        refused(zip(names.filter { !$0.hasPrefix("voice.json") }, from: folder))     // no manifest
        refused(zip(names, from: folder, options: ["-0", "-P", "secret"]))           // encrypted
        refused(folder.appendingPathComponent("tokens.txt"))                         // not a manifest
        refused(makeTemporaryDirectory("empty"))
        refused(folder.appendingPathComponent("missing.zip"), .unreadable)
        let text = makeTemporaryDirectory("bad").appendingPathComponent("a.zip")
        writeData(Data("not a zip at all, but long enough to hold an end record".utf8), to: text)
        refused(text)
        let whole = readData(zip(names, from: folder))!
        for cut in [whole.prefix(whole.count / 2), whole.dropLast(5), whole.prefix(10), Data()] {
            writeData(Data(cut), to: text)
            refused(text)
        }
        // Inside a folder in the zip: the names are plain.
        let outer = makeTemporaryDirectory("outer")
        try? FileManager.default.copyItem(at: folder, to: outer.appendingPathComponent("inner"))
        refused(zip(["inner"], from: outer, options: ["-0", "-r"]))
        // Two manifests: a zip is refused, a folder asks which one.
        let both = makeTemporaryDirectory("both")
        for name in names { try? FileManager.default.copyItem(at: folder.appendingPathComponent(name), to: both.appendingPathComponent(name)) }
        writeData(Data("{}".utf8), to: both.appendingPathComponent("glossary.json"))
        refused(zip(packTree(both), from: both))
        refused(both, .ambiguous)
        TestKit.expect((try? OfflinePackage.open(both.appendingPathComponent("voice.json"), trust: release.trust)) != nil)
        // The manifest changed after signing.
        var manifest = readData(folder.appendingPathComponent("voice.json"))!
        manifest.append(contentsOf: Array(" ".utf8))
        writeData(manifest, to: folder.appendingPathComponent("voice.json"))
        refused(folder)
        refused(zip(names, from: folder))
        _ = files
    }

    TestKit.test("packs offline: a file that does not match its manifest is not written") {
        let release = TestRelease()
        defer { release.server.stop() }
        for options in [["-0"], ["-9"], []] {  // [] : the folder itself
            let (folder, files) = voicePackage(release)
            var changed = files[0].1
            changed[1000] ^= 1  // the same size
            writeData(changed, to: folder.appendingPathComponent(files[0].0))
            var url = folder
            if !options.isEmpty {
                url = makeTemporaryDirectory("zip").appendingPathComponent("p.zip")
                TestKit.expect(makeZip(url, of: folder, names: packTree(folder), options: options))
            }
            guard let package = try? OfflinePackage.open(url, trust: release.trust) else {
                TestKit.fail("the manifest and the sizes are right: it opens")
                continue
            }
            let out = makeTemporaryDirectory("out")
            let target = out.appendingPathComponent(files[0].0)
            writeData(Data("part of a download".utf8), to: URL(fileURLWithPath: target.path + ".part"))
            TestKit.expectEqual(packError { try package.extract(packFile(files[0].0, files[0].1), to: target) }, .invalid)
            TestKit.expectEqual(packTree(out), [files[0].0 + ".part"], "only the download's part stays")
            TestKit.expectEqual(packError { try package.extract(packFile(files[1].0, files[1].1), to: out.appendingPathComponent("x"),
                                                                freeBytes: { _ in 10 }) }, .disk(ENOSPC))
            TestKit.expectEqual(packError { try package.extract(PackFile(file: "../x", size: 1, sha256: ""), to: target) }, .invalid)
        }
    }

    TestKit.test("packs offline: a zip with two entries of one name, or sizes that lie, is refused") {
        // A stored zip written here, with what a normal tool does not write.
        func zip(_ entries: [(name: String, data: Data, claimed: Int?)]) -> URL {
            func le(_ value: Int, _ count: Int) -> [UInt8] { (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
            var out: [UInt8] = []
            var central: [UInt8] = []
            for entry in entries {
                let size = entry.claimed ?? entry.data.count
                let offset = out.count
                out += le(0x0403_4B50, 4) + le(20, 2) + le(0, 2) + le(0, 2) + le(0, 4) + le(0, 4)
                out += le(size, 4) + le(size, 4) + le(entry.name.utf8.count, 2) + le(0, 2)
                out += Array(entry.name.utf8) + entry.data
                central += le(0x0201_4B50, 4) + le(20, 2) + le(20, 2) + le(0, 2) + le(0, 2) + le(0, 4) + le(0, 4)
                central += le(size, 4) + le(size, 4) + le(entry.name.utf8.count, 2) + le(0, 2) + le(0, 2)
                central += le(0, 2) + le(0, 2) + le(0, 4) + le(offset, 4) + Array(entry.name.utf8)
            }
            let start = out.count
            out += central
            out += le(0x0605_4B50, 4) + le(0, 4) + le(entries.count, 2) + le(entries.count, 2) + le(central.count, 4) + le(start, 4) + le(0, 2)
            let url = makeTemporaryDirectory("hand").appendingPathComponent("h.zip")
            writeData(Data(out), to: url)
            return url
        }
        let data = Data("abc".utf8)
        TestKit.expectEqual((try? ZipReader(zip([("a", data, nil)])))?.entry("a")?.size, 3)
        TestKit.expectEqual(try? ZipReader(zip([("a", data, nil)])).readSmall("a", limit: 3), data)
        TestKit.expectEqual(packError { _ = try ZipReader(zip([("a", data, nil), ("a", data, nil)])) }, .invalid)
        TestKit.expectEqual(packError { _ = try ZipReader(zip([("a", data, 100_000)])).readSmall("a", limit: 1 << 20) }, .invalid)
        TestKit.expectEqual(packError { _ = try ZipReader(zip([("a", data, nil)])).readSmall("a", limit: 2) }, .invalid)
    }
}
