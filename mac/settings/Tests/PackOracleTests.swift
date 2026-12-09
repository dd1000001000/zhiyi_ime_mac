// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What this program installs, as the input method's own code finds it: the engine's glossary
// reader, voice_files.cc and machine_translation.cc, compiled by build_settings.sh into
// Tests/interop/pack_oracle.cc's program (ZHIYI_PACK_ORACLE).
//
// And, when ZHIYI_PACK_DOWNLOADS names a folder with the published files (m6/manifests, m6/packs,
// m6/model, m7/manifests, m7/sensevoice, m7/qwen3): their signatures with the built-in key, and
// their import with the product's trust into a data folder of the test.

import Foundation

/// The oracle's lines. A run that does not end with status 0 fails the test: a program that aborts
/// prints nothing, which is also what "nothing installed" looks like.
@MainActor
private func run(_ program: String, _ arguments: [String], _ what: String = "",
                 file: StaticString = #filePath, line: UInt = #line) -> [String] {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: program)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    guard (try? process.run()) != nil else { return ["could not run"] }
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    if process.terminationReason != .exit || process.terminationStatus != 0 {
        let how = process.terminationReason == .exit ? "exit status" : "signal"
        TestKit.fail("the oracle ended with \(how) \(process.terminationStatus) \(what)", file: file, line: line)
    }
    return output.split(separator: "\n").map(String.init)
}

@MainActor
func registerPackOracleTests(oracle: String) {
    registerVoiceRecordTest(oracle: oracle)
    TestKit.test("packs oracle: the input method's code finds what was installed, and nothing after removal") {
        let data = makeTemporaryDirectory("oracle data 数据")
        let server = makeTemporaryDirectory("app").appendingPathComponent("llama-server")
        writeData(Data("#!/bin/sh\n".utf8), to: server)
        chmod(server.path, 0o755)
        let builtin = makeTemporaryDirectory("builtin")
        writeData(testGlossary("en", "zh", version: 2, key: "hello", translation: "你好"), to: builtin.appendingPathComponent("en-zh.gloss"))
        let release = TestRelease()
        defer { release.server.stop() }
        let controller = PackController(folder: PackFolder(data), application: PackApplication(builtinGlossaries: builtin, translatorServer: server),
                                        appVersion: "1.7.4", trust: release.trust)
        await controller.load()
        let model = testBytes(3000)
        await controller.importPackage(release.package(translatorManifest(version: 5, model: packFile("m.gguf", model), name: "5-a"),
                                                       name: "translator.json", files: [("m.gguf", model)]), from: .translator)?.value
        for kind in VoiceModelKind.allCases {
            let files = voiceFiles(kind, size: 100)
            await controller.importPackage(release.package(voiceManifest(version: 3, files: files.map { packFile($0.0, $0.1) }),
                                                           name: kind.manifestName, files: files), from: .voice)?.value
        }
        let arguments = [data.path, server.path, "en", "zh", "hello"]
        let path = data.path
        TestKit.expectEqual(run(oracle, arguments), [
            "glossary en-zh v2 entries 1",
            "translator v5 model \(path)/translator/v5/m.gguf prompt zhiyi-mt-1 name 5-a",
            "voice sensevoice v3 \(path)/local/voice/v3/",
            "voice qwen3-asr v3 \(path)/local/voice-qwen3-asr/v3/",
            "gloss en zh hello = 你好",
        ])
        for subject in [PackSubject.glossary("en-zh"), .translator, .voice(.senseVoice), .voice(.qwen)] {
            controller.askRemove(subject)
            await controller.answer(true)?.value
        }
        TestKit.expectEqual(run(oracle, arguments), ["gloss en zh hello = "])
    }
}

/// voice.json's "version" as written, and the version both sides read (nil: no model).
private let voiceVersions: [(String?, UInt32?)] = [
    (nil, 0), ("0", 0), ("1", 1), ("7", 7), ("-0", 0), ("4294967295", 4_294_967_295),
    (#""1""#, nil), (#""""#, nil), ("null", nil), ("true", nil), ("{}", nil), ("[1]", nil),
    ("-1", nil), ("1.5", nil), ("1.0", nil), ("1e2", nil), ("4294967296", nil), ("9223372036854775808", nil),
    ("18446744073709551615", nil), ("18446744073709551616", nil),
]

@MainActor
private func registerVoiceRecordTest(oracle: String) {
    TestKit.test("packs oracle: both sides read a voice model's record alike, and a bad version is no model") {
        let data = makeTemporaryDirectory("records")
        let stores = VoiceModelKind.allCases.map { ModelStore(dataFolder: data, subject: .voice($0)) }
        for (store, kind) in zip(stores, VoiceModelKind.allCases) {
            for (name, bytes) in voiceFiles(kind, size: 10) { writeData(bytes, to: store.root.appendingPathComponent("v1/" + name)) }
        }
        for (written, version) in voiceVersions {
            let member = written.map { #""version":\#($0),"# } ?? ""
            for store in stores { writeData(Data(#"{\#(member)"dir":"v1"}"#.utf8), to: store.recordFile) }
            let what = written ?? "(no version)"
            for store in stores { TestKit.expectEqual(store.installed()?.version, version, what) }
            let lines = run(oracle, [data.path, "/nonexistent"], "version \(what)")
            let expected = version.map { number in
                VoiceModelKind.allCases.map { "voice \($0.rawValue) v\(number) \(data.path)/local/\($0.folderName)/v1/" }
            } ?? []
            TestKit.expectEqual(lines, expected, "the engine, version \(what)")
        }
    }
}

@MainActor
func registerPackDownloadsTests(downloads: String, oracle: String?) {
    let root = URL(fileURLWithPath: downloads, isDirectory: true)
    let manifests = ["m6/manifests/glossary.json", "m6/manifests/translator.json", "m7/manifests/voice.json",
                     "m7/manifests/voice-qwen3-asr.json"]

    TestKit.test("packs published: the manifests are signed with the built-in key and read") {
        for path in manifests {
            guard let manifest = readData(root.appendingPathComponent(path)),
                  let signature = readData(root.appendingPathComponent(path + ".sig")) else {
                TestKit.fail("\(path) is missing")
                continue
            }
            TestKit.expect(PackTrust.product.verify(manifest, signature: signature), path)
            TestKit.expect(!PackTrust.product.verify(manifest + Data(" ".utf8), signature: signature), path)
            var changed = manifest
            changed[changed.count / 2] ^= 1
            TestKit.expect(!PackTrust.product.verify(changed, signature: signature), path)
            let parsed: Bool
            switch URL(fileURLWithPath: path).lastPathComponent {
            case "glossary.json":
                let packs = PackManifests.glossary(manifest)
                TestKit.expectEqual(packs?.map(\.id), GlossaryCatalog.pairs.map { "\($0.source)-\($0.target)" })
                TestKit.expect(packs?.allSatisfy { $0.isUsable(appVersion: "1.7.4") } == true)
                parsed = packs != nil
            case "translator.json":
                let model = PackManifests.translator(manifest)
                parsed = model != nil
                TestKit.expect(model?.prompt == ModelStore.knownPrompt || model?.prompt == "", model?.prompt ?? "")
            case "voice.json": parsed = PackManifests.voice(manifest, kind: .senseVoice) != nil
            default: parsed = PackManifests.voice(manifest, kind: .qwen) != nil
            }
            TestKit.expect(parsed, path)
        }
    }

    TestKit.test("packs published: the packs and models are imported, and found by the input method's code") {
        let data = makeTemporaryDirectory("published")
        let version = readText(TestKit.repositoryRoot + "/VERSION").trimmingCharacters(in: .whitespacesAndNewlines)
        let server = makeTemporaryDirectory("app").appendingPathComponent("llama-server")
        writeData(Data("#!/bin/sh\n".utf8), to: server)
        chmod(server.path, 0o755)
        let controller = PackController(folder: PackFolder(data), application: PackApplication(translatorServer: server), appVersion: version)
        await controller.load()
        /// The release's files side by side, as downloaded one by one (links to them).
        func folder(_ manifest: String, _ files: String) -> URL {
            let out = makeTemporaryDirectory("release")
            for name in [manifest, manifest + ".sig"] {
                let from = ["m6", "m7"].map { root.appendingPathComponent("\($0)/manifests/\(name)") }.first(where: PackFiles.exists)!
                try? FileManager.default.createSymbolicLink(at: out.appendingPathComponent(name), withDestinationURL: from)
            }
            let source = root.appendingPathComponent(files)
            for name in PackFiles.names(in: source) {
                try? FileManager.default.createSymbolicLink(at: out.appendingPathComponent(name), withDestinationURL: source.appendingPathComponent(name))
            }
            return out
        }
        await controller.importPackage(folder("glossary.json", "m6/packs"), from: .glossary)?.value
        TestKit.expectEqual(controller.notice?.text, .lines([.key("offline.packs_imported", args: ["2"])]))
        // A zip as the offline packages are made: stored, the manifest and its files.
        let translator = folder("translator.json", "m6/model")
        let zip = makeTemporaryDirectory("zip").appendingPathComponent("zhiyi-offline-translator.zip")
        TestKit.expect(makeZip(zip, of: translator, names: PackFiles.names(in: translator), options: ["-0"]))
        controller.notice = nil
        await controller.importPackage(zip, from: .translator)?.value
        TestKit.expectEqual(controller.notice?.text, nil)
        TestKit.expectEqual(controller.translator.note, nil)
        await controller.importPackage(folder("voice.json", "m7/sensevoice"), from: .voice)?.value
        await controller.importPackage(folder("voice-qwen3-asr.json", "m7/qwen3"), from: .voice)?.value
        TestKit.expectEqual(controller.notice?.text, nil)
        TestKit.expectEqual(controller.installedTargets(of: "zh"), ["en"])
        TestKit.expectEqual(controller.installedTargets(of: "en"), ["zh"])
        TestKit.expect(controller.translator.installed != nil)
        TestKit.expect(controller.voices[.senseVoice]?.installed != nil, "\(String(describing: controller.voices[.senseVoice]?.note))")
        TestKit.expect(controller.voices[.qwen]?.installed != nil, "\(String(describing: controller.voices[.qwen]?.note))")
        let files = packTree(data)
        print("published files installed:")
        for name in files where !name.hasSuffix("/") {
            print("  \(PackFiles.size(of: data.appendingPathComponent(name)) ?? 0)\t\(name)")
        }
        TestKit.expect(!files.contains { $0.contains("download") || $0.hasSuffix(".part") || $0.hasSuffix(".import") }, "\(files)")
        // Every installed file is the published one, byte for byte, and a copy (not a link to it).
        for (installed, source) in [("translator/\(controller.translator.installed?.folder.lastPathComponent ?? "")", "m6/model"),
                                    ("local/voice/\(controller.voices[.senseVoice]?.installed?.folder.lastPathComponent ?? "")", "m7/sensevoice"),
                                    ("local/voice-qwen3-asr/\(controller.voices[.qwen]?.installed?.folder.lastPathComponent ?? "")", "m7/qwen3")] {
            let names = PackFiles.names(in: data.appendingPathComponent(installed)).sorted()
            TestKit.expectEqual(names, PackFiles.names(in: root.appendingPathComponent(source)).filter { !$0.hasPrefix(".") }.sorted())
            for name in names {
                let copy = data.appendingPathComponent(installed + "/" + name), original = root.appendingPathComponent(source + "/" + name)
                TestKit.expectEqual(try? PackFiles.sha256(of: copy), try? PackFiles.sha256(of: original), name)
                TestKit.expect(!PhraseFile.sameFile(copy, original), name)
            }
        }
        if let oracle {
            let found = run(oracle, [data.path, server.path, "zh", "en", "现在", "en", "zh", "develop"])
            print(found.map { "  " + $0 }.joined(separator: "\n"))
            TestKit.expectEqual(found.filter { $0.hasPrefix("glossary ") }.count, 2)
            TestKit.expectEqual(found.filter { $0.hasPrefix("translator v") }.count, 1)
            TestKit.expectEqual(found.filter { $0.hasPrefix("voice ") }.count, 2)
            let glosses = found.filter { $0.hasPrefix("gloss ") }
            TestKit.expect(glosses.count == 2 && glosses.allSatisfy { !$0.hasSuffix("= ") }, "\(glosses)")
        }
    }
}
