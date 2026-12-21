// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What is installed, seeding of the built-in packs, installing and removing (PackStore.swift).

import Darwin
import Foundation

private final class Fetched: @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String] = []
    func add(_ name: String) { lock.withLock { names.append(name) } }
    var all: [String] { lock.withLock { names } }
}

@MainActor
func registerPackStoreTests() {
    /// A data folder and an application's built-in packs.
    func glossaryStore(builtins: [(String, String, UInt32)] = [("zh", "en", 2), ("en", "zh", 2)]) -> GlossaryStore {
        let builtin = makeTemporaryDirectory("builtin")
        for (source, target, version) in builtins {
            writeData(testGlossary(source, target, version: version), to: builtin.appendingPathComponent("\(source)-\(target).gloss"))
        }
        return GlossaryStore(dataFolder: makeTemporaryDirectory("data"), builtinFolder: builtin)
    }

    TestKit.test("packs store: the header of a pack, and what is not one") {
        let folder = makeTemporaryDirectory("header")
        let file = folder.appendingPathComponent("p.gloss")
        let data = testGlossary("zh", "ko", version: 9)
        writeData(data, to: file)
        TestKit.expectEqual(GlossaryHeader.read(file, wholeFile: true),
                            GlossaryHeader(format: 1, version: 9, source: "zh", target: "ko", entries: 1))
        writeData(testGlossary("zh", "ko", version: 9, format: 2), to: file)
        TestKit.expect(GlossaryHeader.read(file) == nil, "a newer format is not read")
        TestKit.expectEqual(GlossaryHeader.peek(file)?.format, 2)
        writeData(data.prefix(100), to: file)
        TestKit.expect(GlossaryHeader.read(file) != nil, "the header alone is there")
        TestKit.expect(GlossaryHeader.read(file, wholeFile: true) == nil, "but the index is not")
        for bad in [data.prefix(95), Data("ZYGLOSSX".utf8) + data.dropFirst(8), Data()] {
            writeData(Data(bad), to: file)
            TestKit.expect(GlossaryHeader.peek(file) == nil)
        }
        mkfifo(folder.appendingPathComponent("pipe").path, 0o600)
        TestKit.expect(GlossaryHeader.read(folder.appendingPathComponent("pipe")) == nil, "and a pipe does not hang")
    }

    TestKit.test("packs store: built-in packs are copied once, and again when the application's is newer") {
        let store = glossaryStore()
        TestKit.expectEqual(try? store.seedBuiltins(), ["zh-en", "en-zh"])
        TestKit.expectEqual(store.installed("zh", "en")?.version, 2)
        TestKit.expectEqual(packTree(store.directory), ["en-zh.gloss", "zh-en.gloss"])
        TestKit.expectEqual(try? store.seedBuiltins(), [])
        // The installed one is newer (downloaded): it stays.
        writeData(testGlossary("zh", "en", version: 3), to: store.path("zh", "en"))
        TestKit.expectEqual(try? store.seedBuiltins(), [])
        TestKit.expectEqual(store.installed("zh", "en")?.version, 3)
        // The application brings a newer one.
        writeData(testGlossary("zh", "en", version: 4), to: store.builtinFolder!.appendingPathComponent("zh-en.gloss"))
        TestKit.expectEqual(try? store.seedBuiltins(), ["zh-en"])
        TestKit.expectEqual(store.installed("zh", "en")?.version, 4)
        // A broken file is replaced; a pack of a newer format stays.
        writeData(Data("broken".utf8), to: store.path("zh", "en"))
        writeData(testGlossary("en", "zh", version: 1, format: 2), to: store.path("en", "zh"))
        TestKit.expectEqual(try? store.seedBuiltins(), ["zh-en"])
        TestKit.expectEqual(GlossaryHeader.peek(store.path("en", "zh"))?.format, 2)
        // Without built-ins (a build that has none) nothing happens; a data folder that is not
        // there is not made.
        var none = store
        none.builtinFolder = nil
        TestKit.expectEqual(try? none.seedBuiltins(), [])
        var gone = store
        gone.dataFolder = store.dataFolder.appendingPathComponent("gone")
        TestKit.expectEqual(packError { try gone.seedBuiltins() }, .disk(ENOENT))
        TestKit.expect(!PackFiles.exists(gone.dataFolder))
    }

    TestKit.test("packs store: a removed built-in pack stays removed until it is put back") {
        let store = glossaryStore()
        _ = try? store.seedBuiltins()
        // What else the record says stays.
        writeData(Data(#"{"removed":["xx-yy",7],"later":{"a":1}}"#.utf8), to: store.stateFile)
        TestKit.expectEqual(packError { try store.remove(source: "zh", target: "en") }, nil)
        TestKit.expect(!PackFiles.exists(store.path("zh", "en")))
        let state = (try? JSONValue.parse(readData(store.stateFile)!))?.objectValue
        TestKit.expectEqual(state?["removed"], .array([.string("xx-yy"), .int(7), .string("zh-en")]))
        TestKit.expectEqual(state?["later"], .object(["a": .int(1)]))
        TestKit.expectEqual(try? store.seedBuiltins(), [])
        TestKit.expect(!PackFiles.exists(store.path("zh", "en")))
        TestKit.expectEqual(packError { try store.restoreBuiltin(source: "zh", target: "en") }, nil)
        TestKit.expectEqual(store.installed("zh", "en")?.version, 2)
        TestKit.expectEqual(try? store.removedBuiltins(), ["xx-yy"])
        // Installing a downloaded one also takes it off the list.
        _ = try? store.remove(source: "zh", target: "en")
        let download = store.directory.appendingPathComponent("d")
        writeData(testGlossary("zh", "en", version: 5), to: download)
        TestKit.expectEqual(packError { try store.install(download, source: "zh", target: "en") }, nil)
        TestKit.expectEqual(store.installed("zh", "en")?.version, 5)
        TestKit.expectEqual(try? store.removedBuiltins(), ["xx-yy"])
        // A pack that is not built in needs no record.
        writeData(testGlossary("zh", "ja", version: 1), to: store.path("zh", "ja"))
        let before = readData(store.stateFile)
        TestKit.expectEqual(packError { try store.remove(source: "zh", target: "ja") }, nil)
        TestKit.expectEqual(readData(store.stateFile), before)
        TestKit.expectEqual(packError { try store.restoreBuiltin(source: "zh", target: "ja") }, .notFound)
    }

    TestKit.test("packs store: packs removed side by side are all recorded, and none comes back") {
        let pairs = GlossaryCatalog.pairs.map { ($0.source, $0.target, UInt32(1)) }
        let store = glossaryStore(builtins: pairs)
        for round in 0..<10 {
            unlink(store.stateFile.path)
            _ = try? store.seedBuiltins()
            DispatchQueue.concurrentPerform(iterations: pairs.count) { index in
                try? store.remove(source: pairs[index].0, target: pairs[index].1)
            }
            let recorded = (try? store.removedBuiltins())?.count
            TestKit.expectEqual(recorded, pairs.count, "round \(round)")
            TestKit.expectEqual(try? store.seedBuiltins(), [], "round \(round): removed packs came back")
            if recorded != pairs.count { break }
        }
        // And put back side by side: all taken off the list.
        DispatchQueue.concurrentPerform(iterations: pairs.count) { index in
            try? store.restoreBuiltin(source: pairs[index].0, target: pairs[index].1)
        }
        TestKit.expectEqual(try? store.removedBuiltins(), [])
    }

    TestKit.test("packs store: a state.json that cannot be read is left alone, and nothing is brought back") {
        for text in ["{broken", "[1]", #"{"removed":"zh-en"}"#] {
            let store = glossaryStore()
            _ = try? store.prepare()
            writeData(Data(text.utf8), to: store.stateFile)
            writeData(testGlossary("en", "zh", version: 1), to: store.path("en", "zh"))
            let unreadable = PackError.stateUnreadable(path: store.stateFile.path)
            TestKit.expectEqual(packError { try store.seedBuiltins() }, unreadable, text)
            TestKit.expect(!PackFiles.exists(store.path("zh", "en")), "a missing pack may have been removed")
            TestKit.expectEqual(store.installed("en", "zh")?.version, 2, "an installed one is still updated")
            TestKit.expectEqual(packError { try store.remove(source: "en", target: "zh") }, unreadable, text)
            TestKit.expect(PackFiles.exists(store.path("en", "zh")), "not removed: it would come back")
            TestKit.expectEqual(readText(store.stateFile.path), text)
            // An install the user asks for goes ahead and leaves the file.
            let download = store.directory.appendingPathComponent("d")
            writeData(testGlossary("zh", "en", version: 5), to: download)
            TestKit.expectEqual(packError { try store.install(download, source: "zh", target: "en") }, nil)
            TestKit.expectEqual(readText(store.stateFile.path), text)
        }
    }

    TestKit.test("packs store: only a whole pack of the right languages is installed, by a rename") {
        let store = glossaryStore()
        _ = try? store.seedBuiltins()
        let download = store.directory.appendingPathComponent("d")
        for bad in [testGlossary("zh", "ja", version: 5), testGlossary("zh", "en", version: 5).prefix(100), Data("x".utf8)] {
            writeData(Data(bad), to: download)
            TestKit.expectEqual(packError { try store.install(download, source: "zh", target: "en") }, .invalid)
            TestKit.expect(!PackFiles.exists(download))
            TestKit.expectEqual(store.installed("zh", "en")?.version, 2)
        }
        // The input method has the old file open: it keeps reading the old bytes.
        let open = Darwin.open(store.path("zh", "en").path, O_RDONLY)
        defer { close(open) }
        var before = stat()
        fstat(open, &before)
        writeData(testGlossary("zh", "en", version: 6), to: download)
        TestKit.expectEqual(packError { try store.install(download, source: "zh", target: "en") }, nil)
        var after = stat(), now = stat()
        fstat(open, &after)
        stat(store.path("zh", "en").path, &now)
        TestKit.expectEqual(after.st_size, before.st_size)
        TestKit.expect(now.st_ino != before.st_ino, "a new file, not the old one written over")
    }

    // MARK: Models

    func install(_ store: ModelStore, version: UInt32, _ files: [(String, Data)], extra: [String: JSONValue] = [:],
                 fetched: Fetched = Fetched(), failing: String? = nil,
                 beforeCommit: @escaping @Sendable () async throws -> Void = {}) async -> PackError? {
        let data = Dictionary(uniqueKeysWithValues: files)
        return await packError {
            try await store.install(version: version, files: files.map { packFile($0.0, $0.1) }, extra: extra,
                                    fetch: { file, destination, _ in
                if file.file == failing { throw PackError.network }
                fetched.add(file.file)
                writeData(data[file.file]!, to: destination)
            }, beforeCommit: beforeCommit)
        }
    }

    TestKit.test("packs store: the translator's layout, an update that keeps the model, and removal") {
        let store = ModelStore(dataFolder: makeTemporaryDirectory("data"), subject: .translator)
        TestKit.expect(store.installed() == nil)
        let model = testBytes(5000)
        let extra: [String: JSONValue] = ["model": .string("m.gguf"), "prompt": .string("zhiyi-mt-1"), "name": .string("4-1")]
        let fetched = Fetched()
        TestKit.expectEqual(await install(store, version: 1, [("m.gguf", model)], extra: extra, fetched: fetched), nil)
        TestKit.expectEqual(packTree(store.dataFolder), ["translator/", "translator/translator.json", "translator/v1/", "translator/v1/m.gguf"])
        let record = try? JSONValue.parse(readData(store.recordFile)!)
        TestKit.expectEqual(record, .object(["version": .int(1), "dir": .string("v1"), "model": .string("m.gguf"),
                                            "prompt": .string("zhiyi-mt-1"), "name": .string("4-1")]))
        TestKit.expectEqual(store.installed()?.version, 1)
        TestKit.expectEqual(store.installed()?.shownVersion, "4-1")
        // Version 2 with the same model: nothing to fetch.
        TestKit.expectEqual(await install(store, version: 2, [("m.gguf", model)], extra: extra, fetched: fetched), nil)
        TestKit.expectEqual(fetched.all, ["m.gguf"])
        TestKit.expectEqual(packTree(store.root), ["translator.json", "v2/", "v2/m.gguf"])
        TestKit.expectEqual(readData(store.installed()!.folder.appendingPathComponent("m.gguf")), model)
        // The same version again (a damaged one repaired).
        writeData(testBytes(5000, seed: 3), to: store.root.appendingPathComponent("v2/m.gguf"))
        TestKit.expectEqual(await install(store, version: 2, [("m.gguf", model)], extra: extra, fetched: fetched), nil)
        TestKit.expectEqual(fetched.all, ["m.gguf", "m.gguf"])
        TestKit.expectEqual(packTree(store.root), ["translator.json", "v2/", "v2/m.gguf"])
        TestKit.expectEqual(readData(store.root.appendingPathComponent("v2/m.gguf")), model)
        // Removal takes what this program made, and nothing else.
        writeData(Data("mine".utf8), to: store.root.appendingPathComponent("notes.txt"))
        writeData(Data("mine".utf8), to: store.root.appendingPathComponent("vault/key"))
        TestKit.expectEqual(packError { try store.remove() }, nil)
        TestKit.expect(store.installed() == nil)
        TestKit.expectEqual(packTree(store.root), ["notes.txt", "vault/", "vault/key"])
        let clean = ModelStore(dataFolder: makeTemporaryDirectory("data"), subject: .translator)
        _ = await install(clean, version: 1, [("m.gguf", model)], extra: extra)
        TestKit.expectEqual(packError { try clean.remove() }, nil)
        TestKit.expectEqual(packTree(clean.dataFolder), [])
        TestKit.expectEqual(packError { try clean.remove() }, nil)
    }

    TestKit.test("packs store: a voice model goes under local/, and a failed update leaves the installed one") {
        for kind in VoiceModelKind.allCases {
            let store = ModelStore(dataFolder: makeTemporaryDirectory("data"), subject: .voice(kind))
            let files = voiceFiles(kind, size: 100)
            TestKit.expectEqual(await install(store, version: 1, files), nil)
            let folder = "local/" + (kind == .qwen ? "voice-qwen3-asr" : "voice")
            TestKit.expectEqual(packTree(store.dataFolder),
                                (["local/", folder + "/", folder + "/v1/", folder + "/voice.json"]
                                 + files.map { folder + "/v1/" + $0.0 }).sorted())
            TestKit.expectEqual(readText(store.recordFile.path), "{\"dir\":\"v1\",\"version\":1}\n")
            // Version 2 changes two files; the second one fails.
            var next = files
            next[0].1 = testBytes(200, seed: 40)
            next[1].1 = testBytes(200, seed: 41)
            let fetched = Fetched()
            TestKit.expectEqual(await install(store, version: 2, next, fetched: fetched, failing: next[1].0), .network)
            TestKit.expectEqual(store.installed()?.version, 1)
            TestKit.expectEqual(readData(store.installed()!.folder.appendingPathComponent(files[0].0)), files[0].1)
            // The next try keeps what came the first time.
            let again = Fetched()
            TestKit.expectEqual(await install(store, version: 2, next, fetched: again), nil)
            TestKit.expectEqual(again.all, [next[1].0])
            TestKit.expectEqual(store.installed()?.version, 2)
            TestKit.expect(!PackFiles.exists(store.root.appendingPathComponent("v1")))
            TestKit.expect(!PackFiles.exists(store.downloads))
            // Refused just before it would take effect: nothing changes.
            next[0].1 = testBytes(200, seed: 42)
            TestKit.expectEqual(await install(store, version: 3, next, beforeCommit: { throw PackError.moving }), .moving)
            TestKit.expectEqual(store.installed()?.version, 2)
            TestKit.expect(!PackFiles.exists(store.root.appendingPathComponent("v3")))
        }
    }

    TestKit.test("packs store: one install of a model at a time; an unreadable record is kept") {
        let store = ModelStore(dataFolder: makeTemporaryDirectory("data"), subject: .translator)
        _ = try? FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
        let held = Darwin.open(store.root.path, O_RDONLY)
        TestKit.expectEqual(flock(held, LOCK_EX | LOCK_NB), 0)
        let model = testBytes(10)
        TestKit.expectEqual(await install(store, version: 1, [("m.gguf", model)], extra: ["model": .string("m.gguf")]), .busy)
        close(held)
        writeData(Data("{from a later program".utf8), to: store.recordFile)
        TestKit.expectEqual(await install(store, version: 1, [("m.gguf", model)], extra: ["model": .string("m.gguf")]), nil)
        TestKit.expectEqual(readText(store.recordFile.path + ".unreadable"), "{from a later program")
        TestKit.expectEqual(store.installed()?.version, 1)
        var gone = store
        gone.dataFolder = store.dataFolder.appendingPathComponent("gone")
        TestKit.expectEqual(await install(gone, version: 1, [("m.gguf", model)]), .disk(ENOENT))
        TestKit.expect(!PackFiles.exists(gone.dataFolder))
    }

    TestKit.test("packs store: what the input method would not find is not called installed") {
        let store = ModelStore(dataFolder: makeTemporaryDirectory("data"), subject: .translator)
        writeData(Data("m".utf8), to: store.root.appendingPathComponent("v1/m.gguf"))
        writeData(Data("m".utf8), to: store.dataFolder.appendingPathComponent("outside/m.gguf"))
        func found(_ record: String) -> Bool {
            writeData(Data(record.utf8), to: store.recordFile)
            return store.installed() != nil
        }
        TestKit.expect(found(#"{"version":1,"dir":"v1","model":"m.gguf"}"#))
        TestKit.expect(found(#"{"version":1,"dir":"v1","model":"m.gguf","prompt":"zhiyi-mt-1"}"#))
        for record in [#"{"dir":"v1","model":"m.gguf","prompt":"zhiyi-mt-9"}"#, #"{"dir":"v1","model":"x.gguf"}"#,
                       #"{"dir":"../outside","model":"m.gguf"}"#, #"{"dir":"v1","model":"../v1/m.gguf"}"#,
                       #"{"dir":"v1"}"#, #"{"model":"m.gguf"}"#, "nonsense"] {
            TestKit.expect(!found(record), record)
        }
        // A "version" that is no number leaves the translator's as 0, as the engine does.
        for record in [#"{"version":"1","dir":"v1","model":"m.gguf"}"#, #"{"version":1.0,"dir":"v1","model":"m.gguf"}"#] {
            TestKit.expect(found(record), record)
            TestKit.expectEqual(store.installed()?.version, 0, record)
        }
        for name in ["v1", "v12.new", "v3.old"] { TestKit.expect(ModelStore.isVersionFolder(name), name) }
        for name in ["v", "vault", "v1x", "download", "v1.bak", ".new", "1"] { TestKit.expect(!ModelStore.isVersionFolder(name), name) }
    }

    TestKit.test("packs store: the application's built-in packs and llama-server, from the settings program's bundle") {
        let app = makeTemporaryDirectory("app").appendingPathComponent("ZhiyiIME.app")
        let settings = app.appendingPathComponent("Contents/Helpers/ZhiyiSettings.app")
        let application = PackApplication(settingsBundle: settings)
        TestKit.expectEqual(application.builtinGlossaries?.standardizedFileURL.path,
                            app.appendingPathComponent("Contents/Resources/data/glossary").standardizedFileURL.path)
        TestKit.expectEqual(application.translatorServer?.lastPathComponent, "llama-server")
        TestKit.expect(!application.translatorServerAvailable)
        writeData(Data("#!/bin/sh\n".utf8), to: application.translatorServer!)
        TestKit.expect(!application.translatorServerAvailable, "not executable")
        chmod(application.translatorServer!.path, 0o755)
        TestKit.expect(application.translatorServerAvailable)
        let alone = PackApplication(settingsBundle: URL(fileURLWithPath: "/tmp/build/ZhiyiSettings.app"))
        TestKit.expect(alone.builtinGlossaries == nil && alone.translatorServer == nil)
    }

    TestKit.test("packs store: the data folder is the one the input method's Info.plist names (ZhiyiDataSubdir)") {
        let app = makeTemporaryDirectory("app-subdir").appendingPathComponent("ZhiyiIME.app")
        let contents = app.appendingPathComponent("Contents")
        try? FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        func plist(_ keys: [String: String]) {
            let data = try? PropertyListSerialization.data(fromPropertyList: keys, format: .xml, options: 0)
            writeData(data ?? Data(), to: contents.appendingPathComponent("Info.plist"))
        }
        func path(_ url: URL?) -> String? { url?.standardizedFileURL.path }
        plist(["CFBundleIdentifier": "io.test.ime", "ZhiyiDataSubdir": "dict"])
        let data = contents.appendingPathComponent("Resources/dict")
        TestKit.expectEqual(path(InputMethodHost.dataDirectory(ofInputMethodAt: app)), path(data))
        let application = PackApplication(settingsBundle: contents.appendingPathComponent("Helpers/ZhiyiSettings.app"))
        TestKit.expectEqual(path(application.builtinGlossaries), path(data.appendingPathComponent("glossary")))
        TestKit.expectEqual(path(application.builtinAuxCodes), path(data.appendingPathComponent("auxcode")))
        TestKit.expectEqual(path(application.characterReadings), path(data.appendingPathComponent("uv_chars.tsv")))
        // The dictionary manifest is read from there too.
        writeData(Data(#"{"files":[]}"#.utf8), to: data.appendingPathComponent("dictionary_manifest.json"))
        TestKit.expect(!InputDataAvailability.of(inputMethodAt: app).hantReady, "the manifest there was read")
        TestKit.expectEqual(InputDataAvailability.of(inputMethodAt: app).hantMissing.isEmpty, false)
        // Missing or empty: "data".
        plist(["CFBundleIdentifier": "io.test.ime", "ZhiyiDataSubdir": ""])
        TestKit.expectEqual(path(InputMethodHost.dataDirectory(ofInputMethodAt: app)), path(contents.appendingPathComponent("Resources/data")))
        plist(["CFBundleIdentifier": "io.test.ime"])
        TestKit.expectEqual(path(InputMethodHost.dataDirectory(ofInputMethodAt: app)), path(contents.appendingPathComponent("Resources/data")))
    }
}
