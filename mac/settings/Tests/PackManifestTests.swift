// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Manifests, versions, signatures and the product's one trust (PackManifests.swift, PackTrust.swift).

import Foundation

private let sha = String(repeating: "a1", count: 32)

@MainActor
func registerPackManifestTests() {
    let good = PackFile(file: "m.gguf", size: 3, sha256: sha)

    TestKit.test("packs manifest: a glossary manifest, and what refuses it whole") {
        let data = testGlossary("zh", "en", version: 2)
        let item = glossaryItem("zh", "en", version: 2, data: data)
        let packs = PackManifests.glossary(glossaryManifest([item, glossaryItem("en", "zh", version: 3, data: data, minApp: "")]))
        TestKit.expectEqual(packs?.count, 2)
        TestKit.expectEqual(packs?.first, GlossaryPackInfo(id: "zh-en", source: "zh", target: "en", version: 2, format: 1,
                                                           minApp: "1.1.0", file: "zh-en.v2.gloss", size: UInt64(data.count),
                                                           sha256: sha256Hex(data), entries: 1))
        TestKit.expectEqual(PackManifests.glossary(Data(#"{"packs":[]}"#.utf8))?.count, 0)
        let bad: [(String, String)] = [
            (#""file":"zh-en.v2.gloss""#, #""file":"../zh-en.v2.gloss""#),
            (#""file":"zh-en.v2.gloss""#, #""file":"zh-en.v3.gloss""#),
            (#""id":"zh-en""#, #""id":"zh-ja""#),
            (#""source":"zh""#, #""source":"ZH""#),
            (#""version":2"#, #""version":0"#),
            (#""version":2"#, #""version":2.0"#),
            (#""version":2"#, #""version":-2"#),
            (#""version":2"#, #""version":4294967296"#),
            (#""version":2"#, #""version":"2""#),
            (#""format":1,"#, ""),
            (#""size":"#, #""size":0,"was":"#),
            (sha256Hex(data), sha256Hex(data).uppercased()),
            (sha256Hex(data), String(sha256Hex(data).dropLast())),
            (#""min_app":"1.1.0""#, #""min_app":"1.1""#),
        ]
        for (from, to) in bad {
            let broken = item.replacingOccurrences(of: from, with: to)
            TestKit.expect(broken != item, "the change \(from) did nothing")
            // One bad pack refuses the good one beside it too.
            TestKit.expect(PackManifests.glossary(glossaryManifest([glossaryItem("en", "zh", version: 1, data: data), broken])) == nil, to)
        }
        for text in ["not json", "[]", #"{"packs":{}}"#, #"{"packs":[1]}"#, "{}"] {
            TestKit.expect(PackManifests.glossary(Data(text.utf8)) == nil, text)
        }
    }

    TestKit.test("packs manifest: a translator manifest; the Windows runtime entry is not needed or read") {
        let full = PackManifests.translator(translatorManifest(version: 5, model: good, name: "4-1026"))
        TestKit.expectEqual(full, TranslatorManifest(version: 5, name: "4-1026", minApp: "1.3.0", prompt: "zhiyi-mt-1", model: good))
        TestKit.expectEqual(full?.shownVersion, "4-1026")
        let bare = PackManifests.translator(Data(#"{"version":1,"model":\#(fileEntry(good))}"#.utf8))
        TestKit.expectEqual(bare, TranslatorManifest(version: 1, name: "", minApp: "", prompt: "", model: good))
        TestKit.expectEqual(bare?.shownVersion, "1")
        let broken = #"{"version":2,"runtime":{"file":"..\\x","size":-1},"model":\#(fileEntry(good))}"#
        TestKit.expect(PackManifests.translator(Data(broken.utf8)) != nil, "a runtime entry of any shape is ignored")
        let long = PackManifests.translator(translatorManifest(version: 2, model: good, name: String(repeating: "x", count: 33)))
        TestKit.expectEqual(long?.name, "")
        for name in ["../m.gguf", "a/m.gguf", ".m.gguf", ".gguf", "m.zip", "m m.gguf", "m\u{e9}.gguf", String(repeating: "x", count: 124) + ".gguf"] {
            TestKit.expect(PackManifests.translator(translatorManifest(version: 2, model: PackFile(file: name, size: 3, sha256: sha))) == nil, name)
        }
        TestKit.expect(PackManifests.translator(translatorManifest(version: 0, model: good)) == nil)
        TestKit.expect(PackManifests.translator(translatorManifest(version: 2, model: good, minApp: "new")) == nil)
        TestKit.expect(PackManifests.translator(translatorManifest(version: 2, model: PackFile(file: "m.gguf", size: 0, sha256: sha))) == nil)
        TestKit.expect(PackManifests.translator(translatorManifest(version: 2, model: PackFile(file: "m.gguf", size: 3, sha256: "abc"))) == nil)
        TestKit.expect(PackManifests.translator(Data(#"{"version":2}"#.utf8)) == nil)
    }

    TestKit.test("packs manifest: a voice manifest names the model's files and licenses, nothing else") {
        for kind in VoiceModelKind.allCases {
            let files = voiceFiles(kind, size: 10).map { packFile($0.0, $0.1) }
            let parsed = PackManifests.voice(voiceManifest(version: 1, files: files), kind: kind)
            TestKit.expectEqual(parsed?.files, files)
            TestKit.expectEqual(parsed?.totalSize, files.reduce(0) { $0 + $1.size })
            let other: VoiceModelKind = kind == .qwen ? .senseVoice : .qwen
            TestKit.expect(PackManifests.voice(voiceManifest(version: 1, files: files), kind: other) == nil)
            TestKit.expect(PackManifests.voice(voiceManifest(version: 0, files: files), kind: kind) == nil)
            TestKit.expect(PackManifests.voice(voiceManifest(version: 1, files: Array(files.dropFirst())), kind: kind) == nil, "one missing")
            for extra in ["evil.sh", "LICENSE-a/b.txt", "..", "LICENSE-x.exe", "LICENSE-" + String(repeating: "y", count: 60) + ".txt", files[0].file] {
                let more = files + [PackFile(file: extra, size: 3, sha256: sha)]
                TestKit.expect(PackManifests.voice(voiceManifest(version: 1, files: more), kind: kind) == nil, extra)
            }
            let licenses = (0..<(17 - files.count)).map { PackFile(file: "LICENSE-\($0).txt", size: 3, sha256: sha) }
            TestKit.expect(PackManifests.voice(voiceManifest(version: 1, files: files + licenses.dropLast()), kind: kind) != nil, "16 files")
            TestKit.expect(PackManifests.voice(voiceManifest(version: 1, files: files + licenses), kind: kind) == nil, "17 files")
        }
    }

    TestKit.test("packs manifest: version order and which min_app asks for a newer program") {
        for (newer, older) in [("2.0.0", "1.9.9"), ("1.10.0", "1.9.0"), ("1.2.3", "1.2.3-rc.1"), ("1.0.0-rc.2", "1.0.0-rc.1"),
                               ("1.0.0-rc.10", "1.0.0-rc.9"), ("1.0.0-b", "1.0.0-1"), ("1.0.0-a.1", "1.0.0-a")] {
            TestKit.expectEqual(ReleaseVersion.compare(newer, older), 1, "\(newer) \(older)")
            TestKit.expectEqual(ReleaseVersion.compare(older, newer), -1, "\(older) \(newer)")
        }
        TestKit.expectEqual(ReleaseVersion.compare("3.4.5", "3.4.5"), 0)
        TestKit.expect(ReleaseVersion.isNewerRelease("1.8.0", than: "1.7.4"))
        TestKit.expect(!ReleaseVersion.isNewerRelease("1.7.4", than: "1.7.4"))
        TestKit.expect(!ReleaseVersion.isNewerRelease("1.7.3", than: "1.7.4"))
        TestKit.expect(!ReleaseVersion.isNewerRelease("2.0.0-rc.1", than: "1.7.4"), "pre-releases are not offered")
        for text in ["", "1", "1.2", "1.2.3.4", "1.2.x", "1.2.3+4", "1.2.3-", "1.2.3-a..b", "v1.2.3", "1.-2.3", "18446744073709551616.0.0"] {
            TestKit.expect(!ReleaseVersion.isRelease(text), text)
            TestKit.expect(!ReleaseVersion.isNewerRelease(text, than: "1.0.0"), text)
        }
        let pack = GlossaryPackInfo(id: "zh-en", source: "zh", target: "en", version: 1, format: 1, minApp: "1.7.4",
                                    file: "", size: 1, sha256: "", entries: 0)
        TestKit.expect(pack.isUsable(appVersion: "1.7.4"))
        TestKit.expect(!pack.isUsable(appVersion: "1.7.3"))
        var future = pack
        future.format = 2
        TestKit.expect(!future.isUsable(appVersion: "1.7.4"))
    }

    TestKit.test("packs manifest: min_app_mac is macOS's own limit, in place of min_app") {
        let model = PackFile(file: "m.gguf", size: 9, sha256: String(repeating: "a", count: 64))
        @MainActor func withMac(_ data: Data, _ value: String) -> Data {
            let text = String(decoding: data, as: UTF8.self)
            let changed = text.replacingOccurrences(of: #""min_app":"#, with: #""min_app_mac":\#(value),"min_app":"#)
            TestKit.expect(changed != text, "no min_app to put min_app_mac beside")
            return Data(changed.utf8)
        }
        // A part only Windows 1.9.0 can use: Windows reads min_app 1.9.0, macOS 1.9.0 must not take it.
        let windowsOnly = withMac(translatorManifest(version: 9, model: model, minApp: "1.9.0"), #""99.0.0""#)
        TestKit.expectEqual(PackManifests.translator(windowsOnly)?.minApp, "99.0.0")
        for kind in VoiceModelKind.allCases {
            let files = voiceFiles(kind, size: 10).map { packFile($0.0, $0.1) }
            let voice = PackManifests.voice(withMac(voiceManifest(version: 2, files: files, minApp: "1.9.0"), #""99.0.0""#), kind: kind)
            TestKit.expectEqual(voice?.minApp, "99.0.0", kind.rawValue)
        }
        let item = glossaryItem("zh", "en", version: 2, data: Data("pack".utf8), minApp: "1.9.0")
        let packs = PackManifests.glossary(withMac(glossaryManifest([item]), #""99.0.0""#))
        TestKit.expectEqual(packs?.first?.minApp, "99.0.0")
        TestKit.expect(packs?.first?.isUsable(appVersion: "1.9.0") == false, "a Windows-only pack is not usable on macOS 1.9.0")
        // Lower than min_app, and "": macOS may take it earlier.
        TestKit.expectEqual(PackManifests.translator(withMac(translatorManifest(version: 9, model: model, minApp: "1.9.0"), #""1.8.3""#))?.minApp, "1.8.3")
        TestKit.expectEqual(PackManifests.translator(withMac(translatorManifest(version: 9, model: model, minApp: "1.9.0"), #""""#))?.minApp, "")
        // Absent: min_app as before.
        TestKit.expectEqual(PackManifests.translator(translatorManifest(version: 9, model: model, minApp: "1.9.0"))?.minApp, "1.9.0")
        // A macOS limit that is not a version, or not a string, refuses the manifest: never read as "any".
        for bad in [#""1.9""#, #""v2.0.0""#, "2", "null", "true", #"["2.0.0"]"#] {
            TestKit.expect(PackManifests.translator(withMac(translatorManifest(version: 9, model: model), bad)) == nil, bad)
        }
    }

    TestKit.test("packs signature: only the key's signature of exactly these bytes") {
        let signer = TestSigner(), other = TestSigner()
        let trust = PackTrust.testing(publicKey: signer.publicKey, port: 1)
        let data = Data("{\"version\": 7}\n".utf8)
        let signature = signer.signature(data)
        TestKit.expect(trust.verify(data, signature: signature))
        TestKit.expect(trust.verify(data, signature: Data(" \r\n".utf8) + signature + Data("\r\n".utf8)), "space around it")
        TestKit.expect(!trust.verify(Data("{\"version\": 8}\n".utf8), signature: signature))
        TestKit.expect(!trust.verify(data.dropLast(), signature: signature))
        TestKit.expect(!trust.verify(data, signature: other.signature(data)))
        TestKit.expect(!PackTrust.testing(publicKey: other.publicKey, port: 1).verify(data, signature: signature))
        TestKit.expect(!PackTrust.product.verify(data, signature: signature), "the product takes no other key")
        for bad in ["", "not base64!", "AAAA", String(repeating: "A", count: 88)] {
            TestKit.expect(!trust.verify(data, signature: Data(bad.utf8)), bad)
        }
        var flipped = Data(base64Encoded: String(decoding: signature, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))!
        flipped[10] ^= 1
        TestKit.expect(!trust.verify(data, signature: Data(flipped.base64EncodedString().utf8)))
        TestKit.expect(!PackTrust.testing(publicKey: "short", port: 1).verify(data, signature: signature))
    }

    TestKit.test("packs trust: the product's key and addresses are the Windows program's, https only") {
        let root = TestKit.repositoryRoot
        let key = readText(root + "/update/src/update_public_key.inc")
        TestKit.expect(key.contains("\"\(PackTrust.builtinPublicKey)\""), "update_public_key.inc has another key")
        TestKit.expectEqual(Data(base64Encoded: PackTrust.builtinPublicKey)?.count, 64)
        let header = readText(root + "/update/include/cxxime/update.h")
        TestKit.expect(header.contains("\"\(PackTrust.releaseDownloads)\""), "kDownloadPrefix is another")
        TestKit.expect(header.contains("L\"\(PackTrust.offlinePackagesPage)\""), "kOfflinePackagesUrl is another")
        let product = PackTrust.product
        TestKit.expectEqual(product.publicKey, PackTrust.builtinPublicKey)
        TestKit.expectEqual(product.downloadPrefix, "https://github.com/dd1000001000/zhiyi_ime/releases/download/")
        TestKit.expect(product.loopbackPort == nil)
        TestKit.expectEqual(product.url("glossary/glossary.json")?.absoluteString, product.downloadPrefix + "glossary/glossary.json")
        for url in ["https://github.com/x", "https://objects.githubusercontent.com/x"] {
            TestKit.expect(product.allows(URL(string: url)!), url)
        }
        for url in ["http://github.com/x", "http://127.0.0.1:80/x", "http://localhost/x", "file:///tmp/x",
                    "ftp://github.com/x", "https://user@github.com/x"] {
            TestKit.expect(!product.allows(URL(string: url)!), url)
        }
        let test = PackTrust.testing(publicKey: "k", port: 4000)
        TestKit.expect(test.allows(URL(string: "http://127.0.0.1:4000/a")!))
        for url in ["http://127.0.0.1:4001/a", "http://localhost:4000/a", "https://github.com/a", "http://example.com:4000/a"] {
            TestKit.expect(!test.allows(URL(string: url)!), url)
        }
    }

    TestKit.test("packs trust: the product is built without the test initializer, and reads no environment") {
        let script = readText(TestKit.repositoryRoot + "/mac/settings/build_settings.sh")
        let flag = "ZHIYI_PACK_TEST_TRUST"
        let uses = script.components(separatedBy: "\n").filter { $0.contains(flag) && !$0.hasPrefix("#") }
        TestKit.expectEqual(uses.count, 1, "one build line has the flag")
        TestKit.expect(uses.first?.contains("settings-tests") == true, "and it is the test program's")
        // The release command, as mac/package/build_app.sh takes it.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [TestKit.repositoryRoot + "/mac/settings/build_settings.sh", "--build-only", "/nowhere/exe",
                             "--sdk", "/nowhere", "--target", "arm64-apple-macosx14.0", "--print-command"]
        let pipe = Pipe()
        process.standardOutput = pipe
        TestKit.expect((try? process.run()) != nil)
        let command = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        TestKit.expect(command.contains("PackTrust.swift"), "the command compiles the trust: \(command.count) bytes")
        TestKit.expect(!command.contains("\n-D\n") && !command.contains(flag))
        let core = TestKit.repositoryRoot + "/mac/settings/Sources/Core/"
        let files = PackFiles.names(in: URL(fileURLWithPath: core)).filter { $0.hasPrefix("Pack") }
        TestKit.expect(files.count >= 7, "\(files)")
        for file in files {
            let source = readText(core + file)
            TestKit.expect(!source.contains("ProcessInfo") && !source.contains("getenv") && !source.contains("UserDefaults"),
                           "\(file) reads something that could redirect it")
        }
        let trust = readText(core + "PackTrust.swift")
        let testingAt = trust.range(of: "static func testing"), flagAt = trust.range(of: "#if " + flag), end = trust.range(of: "#endif")
        TestKit.expect(testingAt != nil && flagAt != nil && end != nil
                       && flagAt!.lowerBound < testingAt!.lowerBound && testingAt!.lowerBound < end!.lowerBound)
        TestKit.expect(trust.contains("private init("))
    }
}
