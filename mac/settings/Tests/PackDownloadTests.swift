// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The checks and the resumable download (PackDownloader.swift) against a server on 127.0.0.1.

import Darwin
import Foundation

private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var reports: [(UInt64, UInt64)] = []
    var handler: PackProgressHandler { { done, total in self.lock.withLock { self.reports.append((done, total)) } } }
    var all: [(UInt64, UInt64)] { lock.withLock { reports } }
}

@MainActor
func registerPackDownloadTests() {
    let body = testBytes(1 << 20)
    let file = packFile("model.bin", body)

    TestKit.test("packs download: a file arrives, checked, under its name") {
        let release = TestRelease()
        defer { release.server.stop() }
        release.server.put("x/model.bin", body)
        let destination = makeTemporaryDirectory("dl").appendingPathComponent("model.bin")
        let log = ProgressLog()
        let error = await packError { try await release.downloader().download("x/model.bin", file, to: destination, progress: log.handler) }
        TestKit.expectEqual(error, nil)
        TestKit.expectEqual(readData(destination), body)
        TestKit.expect(!PackFiles.exists(URL(fileURLWithPath: destination.path + ".part")))
        TestKit.expectEqual(log.all.last?.0, file.size)
        TestKit.expect(log.all.allSatisfy { $0.1 == file.size && $0.0 <= file.size })
        let requests = release.server.requests
        TestKit.expectEqual(requests.count, 1)
        TestKit.expectEqual(requests.first?.headers["range"], nil)
        TestKit.expectEqual(requests.first?.headers["accept-encoding"], "identity")
        TestKit.expectEqual(requests.first?.headers["user-agent"], "ZhiyiIME-Update/1.7.4")
        TestKit.expectEqual(requests.first?.headers["cookie"], nil)
        // There and right: not asked for again.
        release.server.forgetRequests()
        TestKit.expectEqual(await packError { try await release.downloader().download("x/model.bin", file, to: destination) }, nil)
        TestKit.expectEqual(release.server.requests.count, 0)
        // There and wrong: fetched again.
        writeData(testBytes(1 << 20, seed: 9), to: destination)
        TestKit.expectEqual(await packError { try await release.downloader().download("x/model.bin", file, to: destination) }, nil)
        TestKit.expectEqual(readData(destination), body)
        TestKit.expectEqual(release.server.requests.count, 1)
    }

    TestKit.test("packs download: dropped connections are resumed where they stopped") {
        for reset in [false, true] {
            let release = TestRelease()
            defer { release.server.stop() }
            release.server.put("m", ServedFile(body: body, drops: 2, reset: reset))
            let destination = makeTemporaryDirectory("dl").appendingPathComponent("model.bin")
            let error = await packError { try await release.downloader().download("m", file, to: destination) }
            TestKit.expectEqual(error, nil, "reset \(reset)")
            TestKit.expectEqual(readData(destination), body)
            let requests = release.server.requests
            TestKit.expectEqual(requests.count, 3, "reset \(reset): \(requests.map { $0.headers["range"] ?? "-" })")
            if !reset, requests.count == 3 {  // a reset may throw away what had not been read
                let offsets = requests.dropFirst().map { Int($0.headers["range"]?.dropFirst(6).dropLast() ?? "") ?? -1 }
                TestKit.expect(offsets[0] > 0 && offsets[1] > offsets[0], "\(offsets)")
            }
        }
    }

    TestKit.test("packs download: tries that bring nothing end after five more; the part stays") {
        let release = TestRelease()
        defer { release.server.stop() }
        release.server.put("m", ServedFile(body: body, drops: 100, dropAfter: 0))
        let destination = makeTemporaryDirectory("dl").appendingPathComponent("model.bin")
        let part = URL(fileURLWithPath: destination.path + ".part")
        writeData(body.prefix(1000), to: part)
        TestKit.expectEqual(await packError { try await release.downloader().download("m", file, to: destination) }, .network)
        TestKit.expectEqual(release.server.requests.count, 6)
        TestKit.expectEqual(readData(part), body.prefix(1000))
        TestKit.expect(!PackFiles.exists(destination))
    }

    TestKit.test("packs download: a server that restarts and cuts at changing lengths is given up") {
        let release = TestRelease()
        defer { release.server.stop() }
        release.server.put("m", ServedFile(body: body, ignoreRange: true, cuts: [1000, 10]))
        let destination = makeTemporaryDirectory("dl").appendingPathComponent("model.bin")
        let downloader = release.downloader()
        let task = Task { await packError { try await downloader.download("m", file, to: destination) } }
        let limit = Task {  // for ever, were every longer cut counted as progress
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled { task.cancel() }
        }
        TestKit.expectEqual(await task.value, .network)
        limit.cancel()
        TestKit.expectEqual(release.server.requests.count, 7)
        TestKit.expect(!PackFiles.exists(destination))
    }

    TestKit.test("packs download: a server never reached fails at once") {
        let release = TestRelease()
        defer { release.server.stop() }
        let destination = makeTemporaryDirectory("dl").appendingPathComponent("model.bin")
        for status in [404, 500, 403] {
            release.server.put("m", ServedFile(body: body, status: status))
            release.server.forgetRequests()
            TestKit.expectEqual(await packError { try await release.downloader().download("m", file, to: destination) }, .network)
            TestKit.expectEqual(release.server.requests.count, 1, "\(status)")
        }
        // Nothing listens on the port.
        let silent = TestServer()
        silent.stop()
        try? await Task.sleep(for: .milliseconds(100))
        var downloader = release.downloader()
        downloader.trust = PackTrust.testing(publicKey: release.signer.publicKey, port: silent.port)
        TestKit.expectEqual(await packError { try await downloader.download("m", file, to: destination) }, .network)
    }

    TestKit.test("packs download: a part is continued; no ranges, a wrong range or too long a part start over") {
        let release = TestRelease()
        defer { release.server.stop() }
        @MainActor
        func run(part: Data, _ served: ServedFile, ranges: [String?], line: UInt = #line) async {
            release.server.put("m", served)
            release.server.forgetRequests()
            let destination = makeTemporaryDirectory("dl").appendingPathComponent("model.bin")
            writeData(part, to: URL(fileURLWithPath: destination.path + ".part"))
            TestKit.expectEqual(await packError { try await release.downloader().download("m", file, to: destination) }, nil, line: line)
            TestKit.expectEqual(readData(destination), body, line: line)
            TestKit.expectEqual(release.server.requests.map { $0.headers["range"] }, ranges, line: line)
        }
        await run(part: body.prefix(5000), ServedFile(body: body), ranges: ["bytes=5000-"])
        await run(part: body.prefix(5000), ServedFile(body: body, ignoreRange: true), ranges: ["bytes=5000-"])
        await run(part: body + Data([1, 2, 3]), ServedFile(body: body), ranges: [nil])
        await run(part: body, ServedFile(body: body), ranges: [])  // complete already: only checked

        // 416: the server's file is shorter than the part. It starts again without a range, and
        // what is there then is not the file of the manifest: another length than the signed one,
        // refused at once as on Windows.
        release.server.put("m", body.prefix(100))
        release.server.forgetRequests()
        let destination = makeTemporaryDirectory("dl").appendingPathComponent("model.bin")
        writeData(body.prefix(5000), to: URL(fileURLWithPath: destination.path + ".part"))
        TestKit.expectEqual(await packError { try await release.downloader().download("m", file, to: destination) }, .invalid)
        TestKit.expectEqual(release.server.requests.map { $0.headers["range"] }, ["bytes=5000-", nil])
    }

    TestKit.test("packs download: wrong bytes or too many are refused and thrown away") {
        let release = TestRelease()
        defer { release.server.stop() }
        var wrong = body
        wrong[100] ^= 1
        for served in [ServedFile(body: wrong), ServedFile(body: body + Data(count: 10)), ServedFile(body: body, extra: Data(count: 10))] {
            release.server.put("m", served)
            release.server.forgetRequests()
            let destination = makeTemporaryDirectory("dl").appendingPathComponent("model.bin")
            TestKit.expectEqual(await packError { try await release.downloader().download("m", file, to: destination) }, .invalid)
            TestKit.expect(!PackFiles.exists(destination))
            let left = PackFiles.size(of: URL(fileURLWithPath: destination.path + ".part")) ?? 0
            TestKit.expectEqual(left, 0, "nothing of it is continued later")
        }
    }

    TestKit.test("packs download: cancelling keeps the part, and the next try goes on from it") {
        let release = TestRelease()
        defer { release.server.stop() }
        release.server.put("m", ServedFile(body: body, stallAfter: 300_000))
        let destination = makeTemporaryDirectory("dl").appendingPathComponent("model.bin")
        let part = URL(fileURLWithPath: destination.path + ".part")
        let downloader = release.downloader()
        let task = Task { await packError { try await downloader.download("m", file, to: destination) } }
        TestKit.expect(await eventually { (PackFiles.size(of: part) ?? 0) > 0 })
        // While one writes the part, another is told so.
        TestKit.expectEqual(await packError { try await downloader.download("m", file, to: destination) }, .busy)
        task.cancel()
        TestKit.expectEqual(await task.value, .cancelled)
        let kept = PackFiles.size(of: part) ?? 0
        TestKit.expect(kept > 0 && kept <= 300_000, "\(kept)")
        release.server.put("m", body)
        release.server.forgetRequests()
        TestKit.expectEqual(await packError { try await downloader.download("m", file, to: destination) }, nil)
        TestKit.expectEqual(release.server.requests.first?.headers["range"], "bytes=\(kept)-")
        TestKit.expectEqual(readData(destination), body)
    }

    TestKit.test("packs download: no room, a part that is a link, a folder that is not there") {
        let release = TestRelease()
        defer { release.server.stop() }
        release.server.put("m", body)
        let folder = makeTemporaryDirectory("dl")
        let destination = folder.appendingPathComponent("model.bin")
        var full = release.downloader()
        full.freeBytes = { _ in 1000 }
        TestKit.expectEqual(await packError { try await full.download("m", file, to: destination) }, .disk(ENOSPC))
        TestKit.expectEqual(release.server.requests.count, 0)
        // A part that has all but 1000 bytes fits in 1000 bytes.
        writeData(body.dropLast(1000), to: URL(fileURLWithPath: destination.path + ".part"))
        TestKit.expectEqual(await packError { try await full.download("m", file, to: destination) }, nil)

        let victim = folder.appendingPathComponent("victim")
        writeData(Data("keep".utf8), to: victim)
        let other = folder.appendingPathComponent("other.bin")
        try? FileManager.default.createSymbolicLink(atPath: other.path + ".part", withDestinationPath: victim.path)
        let linked = await packError { try await release.downloader().download("m", file, to: other) }
        TestKit.expectEqual(linked, .disk(ELOOP))
        TestKit.expectEqual(readData(victim), Data("keep".utf8))
        let nowhere = folder.appendingPathComponent("none/model.bin")
        TestKit.expectEqual(await packError { try await release.downloader().download("m", file, to: nowhere) }, .disk(ENOENT))
    }

    TestKit.test("packs download: a redirect is followed (with the range) only where the trust allows") {
        let release = TestRelease()
        let elsewhere = TestServer()
        defer { release.server.stop(); elsewhere.stop() }
        release.server.put("m", ServedFile(body: body, redirect: "http://127.0.0.1:\(release.server.port)/files/m"))
        release.server.put("files/m", body)
        let destination = makeTemporaryDirectory("dl").appendingPathComponent("model.bin")
        writeData(body.prefix(7000), to: URL(fileURLWithPath: destination.path + ".part"))
        TestKit.expectEqual(await packError { try await release.downloader().download("m", file, to: destination) }, nil)
        TestKit.expectEqual(release.server.requests("files/m").first?.headers["range"], "bytes=7000-")
        TestKit.expectEqual(readData(destination), body)

        elsewhere.put("m", body)
        release.server.put("m", ServedFile(body: body, redirect: "http://127.0.0.1:\(elsewhere.port)/m"))
        let other = makeTemporaryDirectory("dl").appendingPathComponent("model.bin")
        TestKit.expectEqual(await packError { try await release.downloader().download("m", file, to: other) }, .network)
        TestKit.expectEqual(elsewhere.requests.count, 0, "nothing is asked of another server")
        TestKit.expect(!PackFiles.exists(other))
    }

    TestKit.test("packs check: manifests are taken only with a good signature") {
        let release = TestRelease()
        defer { release.server.stop() }
        let downloader = release.downloader()
        TestKit.expectEqual(await packError { _ = try await downloader.checkGlossaries() }, .notFound)
        let pack = testGlossary("zh", "ja", version: 4)
        let manifest = glossaryManifest([glossaryItem("zh", "ja", version: 4, data: pack)])
        release.publish(manifest, at: "glossary/glossary.json")
        let packs = try? await downloader.checkGlossaries()
        TestKit.expectEqual(packs?.map(\.id), ["zh-ja"])
        // Changed after it was signed.
        release.server.put("glossary/glossary.json", glossaryManifest([glossaryItem("zh", "ja", version: 9, data: pack)]))
        TestKit.expectEqual(await packError { _ = try await downloader.checkGlossaries() }, .invalid)
        // Signed by another key.
        release.server.put("glossary/glossary.json", manifest)
        release.server.put("glossary/glossary.json.sig", TestSigner().signature(manifest))
        TestKit.expectEqual(await packError { _ = try await downloader.checkGlossaries() }, .invalid)
        // No signature at all.
        release.server.put("glossary/glossary.json.sig", ServedFile(body: Data(), status: 404))
        TestKit.expectEqual(await packError { _ = try await downloader.checkGlossaries() }, .notFound)
        release.server.put("glossary/glossary.json", ServedFile(body: Data(), status: 503))
        TestKit.expectEqual(await packError { _ = try await downloader.checkGlossaries() }, .network)
        // Signed, but not a manifest; too large.
        release.publish(Data("{}".utf8), at: "translator/translator.json")
        TestKit.expectEqual(await packError { _ = try await downloader.checkTranslator() }, .invalid)
        release.publish(Data(count: PackDownloader.manifestLimit + 1), at: "voice/voice.json")
        TestKit.expectEqual(await packError { _ = try await downloader.checkVoice(.senseVoice) }, .invalid)
        let files = voiceFiles(.qwen, size: 5).map { packFile($0.0, $0.1) }
        release.publish(voiceManifest(version: 3, files: files), at: "voice/voice-qwen3-asr.json")
        TestKit.expectEqual((try? await downloader.checkVoice(.qwen))?.version, 3)
        release.publish(translatorManifest(version: 6, model: packFile("m.gguf", pack)), at: "translator/translator.json")
        TestKit.expectEqual((try? await downloader.checkTranslator())?.version, 6)
        // The product's key does not accept what the test's key signed, from the same server.
        var product = downloader
        product.trust = PackTrust.product
        let fetched = try? await downloader.fetch("translator/translator.json", limit: 4096)
        let signature = try? await downloader.fetch("translator/translator.json.sig", limit: 4096)
        TestKit.expect(fetched != nil && signature != nil && !product.trust.verify(fetched ?? Data(), signature: signature ?? Data()))
    }
}
