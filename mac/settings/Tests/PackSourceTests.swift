// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The two download sources (PackSources.swift, PackDownloader.swift): GitHub and the ModelScope
// mirror, here two servers on 127.0.0.1. Nothing outside this computer is asked.

import Foundation

/// A release on two servers: `main` stands in for GitHub, `mirror` for ModelScope.
private struct Mirrored: Sendable {
    let main = TestServer()
    let mirror = TestServer()
    let signer = TestSigner()
    var trust: PackTrust { PackTrust.testing(publicKey: signer.publicKey, port: main.port, mirrorPort: mirror.port) }

    func downloader() -> PackDownloader {
        var downloader = PackDownloader(trust: trust, appVersion: "1.8.0")
        downloader.retryDelay = .milliseconds(1)
        downloader.idleTimeout = 5
        return downloader
    }

    /// The manifest and its signature on GitHub, and on the mirror under releases/.
    func publish(_ manifest: Data, at path: String, github: Bool = true, mirrored: Bool = true) {
        if github {
            main.put(path, manifest)
            main.put(path + ".sig", signer.signature(manifest))
        }
        if mirrored {
            mirror.put("releases/" + path, manifest)
            mirror.put("releases/" + path + ".sig", signer.signature(manifest))
        }
    }

    func stop() {
        main.stop()
        mirror.stop()
    }
}

@MainActor
func registerPackSourceTests() {
    let body = testBytes(1 << 20, seed: 31)
    let file = packFile("model.bin", body)
    var wrong = body
    wrong[77] ^= 1
    let wrongBody = wrong
    let pack = testGlossary("zh", "ja", version: 4)
    let manifest = glossaryManifest([glossaryItem("zh", "ja", version: 4, data: pack)])

    TestKit.test("pack sources: the product's second source is the Windows mirror, and the app's updates have none") {
        let product = PackTrust.product
        TestKit.expectEqual(product.mirrorPrefix,
                            "https://www.modelscope.cn/models/dd1000001000/zhiyi_packages/resolve/master/releases/")
        TestKit.expect(product.mirrorPrefix!.hasPrefix(PackTrust.offlinePackagesPage.replacingOccurrences(of: "files", with: "")))
        TestKit.expect(product.mirrorLoopbackPort == nil)
        TestKit.expectEqual(product.mirrorURL("translator/v5/m.gguf")?.absoluteString, product.mirrorPrefix! + "translator/v5/m.gguf")
        TestKit.expect(product.allows(product.mirrorURL("glossary/glossary.json")!))
        let own = PackTrust.releases(at: "https://github.com/x/y/releases/download/", publicKey: TestSigner().publicKey)
        TestKit.expect(own != nil && own?.mirrorPrefix == nil && own?.mirrorURL("mac/latest-mac.json") == nil)
        let test = PackTrust.testing(publicKey: "k", port: 4000, mirrorPort: 4001)
        TestKit.expect(test.allows(URL(string: "http://127.0.0.1:4001/a")!))
        for url in ["http://127.0.0.1:4002/a", "http://localhost:4001/a", "https://www.modelscope.cn/a", "https://github.com/a"] {
            TestKit.expect(!test.allows(URL(string: url)!), url)
        }
        TestKit.expect(!PackTrust.testing(publicKey: "k", port: 4000).allows(URL(string: "http://127.0.0.1:4001/a")!))
    }

    TestKit.test("pack sources: what an answer means") {
        TestKit.expectEqual(PackContentRange.parse("bytes 5-9/10"), PackContentRange(first: 5, last: 9, total: 10))
        TestKit.expectEqual(PackContentRange.parse(" Bytes */10 "), PackContentRange(unsatisfied: true, total: 10))
        for bad in ["", "bytes", "bytes 5-9", "bytes 9-5/10", "bytes 5-10/10", "bytes -1/10", "items 0-1/2", "bytes a-b/c",
                    "bytes 0-1/99999999999999999999"] {
            TestKit.expectEqual(PackContentRange.parse(bad), nil, bad)
        }
        func what(_ status: Int, _ range: String? = nil, _ length: UInt64? = nil, html: Bool = false,
                  done: UInt64 = 0) -> PackReply {
            PackReply.classify(status: status, range: range.flatMap(PackContentRange.parse), length: length, html: html,
                               done: done, size: 100)
        }
        TestKit.expectEqual(what(200, nil, 100), .restart)
        TestKit.expectEqual(what(200), .restart)
        TestKit.expectEqual(what(200, nil, 99), .wrongFile)
        TestKit.expectEqual(what(200, nil, 100, html: true), .badSource)
        TestKit.expectEqual(what(206, "bytes 40-99/100", 60, done: 40), .resume)
        TestKit.expectEqual(what(200, "bytes 40-99/100", 60, done: 40), .resume)  // ModelScope
        TestKit.expectEqual(what(206, "bytes 0-99/100", 100, done: 40), .restart)
        TestKit.expectEqual(what(206, "bytes 41-99/100", 59, done: 40), .againFromZero)
        TestKit.expectEqual(what(206, "bytes 40-99/101", 60, done: 40), .wrongFile)
        TestKit.expectEqual(what(206, "bytes 40-99/100", 61, done: 40), .badSource)
        TestKit.expectEqual(what(206, nil, done: 40), .badSource)
        TestKit.expectEqual(what(404, html: true), .missing)
        for status in [429, 500, 503] { TestKit.expectEqual(what(status, html: true), .busy) }
        TestKit.expectEqual(what(416, "bytes */100", done: 100), .complete)
        TestKit.expectEqual(what(416, done: 40), .againFromZero)
        TestKit.expectEqual(what(416), .badSource)
        for status in [301, 302, 401, 403] { TestKit.expectEqual(what(status), .badSource) }
    }

    TestKit.test("pack sources: a source with an older advanced model does not answer for the other") {
        let r = Mirrored()
        defer { r.stop() }
        r.publish(UniRelease(version: 1).manifest(), at: "advanced/advanced-mac.json", github: false)
        TestKit.expectEqual(try? await r.downloader().checkUni().version, 1)
        TestKit.expectEqual(await packError { _ = try await r.downloader().checkUni(atLeast: 2) }, .network)
        r.publish(UniRelease(version: 2).manifest(), at: "advanced/advanced-mac.json", mirrored: false)
        for _ in 0..<5 {
            let found = try? await r.downloader().checkUni(atLeast: 2)
            TestKit.expect(found?.version == 2 && found?.checkedFrom == .gitHub)
        }
    }

    TestKit.test("pack sources: the order, and a source that is too slow") {
        let a = URL(string: "https://a.example/f")!, b = URL(string: "https://b.example/f")!
        func order(_ last: PackSource?, _ checked: PackSource?, mirror: URL? = b) -> [PackSource] {
            PackCandidate.order(gitHub: a, mirror: mirror, last: last, checkedFrom: checked).map(\.source)
        }
        TestKit.expectEqual(order(nil, nil), [.gitHub, .modelScope])
        TestKit.expectEqual(order(nil, .modelScope), [.modelScope, .gitHub])
        TestKit.expectEqual(order(.gitHub, .modelScope), [.gitHub, .modelScope])
        TestKit.expectEqual(order(.modelScope, nil), [.modelScope, .gitHub])
        TestKit.expectEqual(order(.modelScope, .modelScope, mirror: nil), [.gitHub])
        var tuning = PackTuning()
        TestKit.expectEqual(tuning.slowBytesPerSecond, 256 * 1024)
        tuning.warmup = .seconds(1)
        tuning.slowWindow = .seconds(2)
        let source = PackCandidate(source: .gitHub, url: a)
        source.sample(window: tuning.slowWindow)
        source.time = .seconds(2)
        source.bytes = 1000
        source.sample(window: tuning.slowWindow)
        TestKit.expect(!source.tooSlow(remaining: 1 << 30, tuning), "not before warmup and window")
        source.time = .seconds(4)
        source.bytes = 2000
        source.sample(window: tuning.slowWindow)
        TestKit.expect(source.tooSlow(remaining: 1 << 30, tuning))
        TestKit.expect(!source.tooSlow(remaining: 1000, tuning), "the rest is soon there")
    }

    TestKit.test("pack sources: a manifest from whichever answers with a good one") {
        let release = Mirrored()
        defer { release.stop() }
        let downloader = release.downloader()
        func ids() async -> [String] { (try? await downloader.checkGlossaries())?.map(\.id) ?? [] }
        func from() async -> PackSource? { (try? await downloader.checkGlossaries())?.first?.checkedFrom }
        // Neither has it.
        TestKit.expectEqual(await packError { _ = try await downloader.checkGlossaries() }, .notFound)
        // Only the mirror, then only GitHub.
        release.publish(manifest, at: "glossary/glossary.json", github: false)
        TestKit.expectEqual(await from(), .modelScope)
        TestKit.expectEqual(release.mirror.requests.map(\.path).suffix(2),
                            ["/releases/glossary/glossary.json", "/releases/glossary/glossary.json.sig"])
        release.mirror.put("releases/glossary/glossary.json", ServedFile(body: Data(), status: 404))
        release.publish(manifest, at: "glossary/glossary.json", mirrored: false)
        TestKit.expectEqual(await from(), .gitHub)
        // A bad signature, another key, a page instead of the file: the other source's answer counts.
        for bad in [ServedFile(body: manifest + Data(" ".utf8)),
                    ServedFile(body: Data("<html></html>".utf8), type: "text/html; charset=utf-8"),
                    ServedFile(body: Data(), status: 503)] {
            release.mirror.put("releases/glossary/glossary.json", bad)
            release.mirror.put("releases/glossary/glossary.json.sig", release.signer.signature(manifest))
            TestKit.expectEqual(await ids(), ["zh-ja"])
        }
        let other = TestSigner()
        release.mirror.put("releases/glossary/glossary.json", manifest)
        release.mirror.put("releases/glossary/glossary.json.sig", other.signature(manifest))
        TestKit.expectEqual(await from(), .gitHub)
        // Bad on both: refused. Bad on one and nothing from the other: the network.
        release.main.put("glossary/glossary.json.sig", other.signature(manifest))
        TestKit.expectEqual(await packError { _ = try await downloader.checkGlossaries() }, .invalid)
        release.main.put("glossary/glossary.json", ServedFile(body: Data(), status: 503))
        TestKit.expectEqual(await packError { _ = try await downloader.checkGlossaries() }, .network)
        // A signature does not carry over from one source to the other's manifest.
        let newer = glossaryManifest([glossaryItem("zh", "ja", version: 9, data: pack)])
        release.main.put("glossary/glossary.json", manifest)
        release.main.put("glossary/glossary.json.sig", release.signer.signature(newer))
        release.mirror.put("releases/glossary/glossary.json", newer)
        release.mirror.put("releases/glossary/glossary.json.sig", release.signer.signature(manifest))
        TestKit.expectEqual(await packError { _ = try await downloader.checkGlossaries() }, .invalid)
        // Signed but not a manifest on one, good on the other.
        release.publish(Data("{}".utf8), at: "translator/translator.json", mirrored: false)
        release.publish(translatorManifest(version: 6, model: packFile("m.gguf", pack)), at: "translator/translator.json",
                        github: false)
        let translator = try? await downloader.checkTranslator()
        TestKit.expectEqual(translator?.version, 6)
        TestKit.expectEqual(translator?.checkedFrom, .modelScope)
    }

    TestKit.test("pack sources: a silent source is not waited for, and two end at the limit") {
        let release = Mirrored()
        defer { release.stop() }
        var downloader = release.downloader()
        release.publish(manifest, at: "glossary/glossary.json")
        release.main.put("glossary/glossary.json", ServedFile(body: manifest, stallAfter: 1))
        var started = ContinuousClock.now
        TestKit.expectEqual((try? await downloader.checkGlossaries())?.first?.checkedFrom, .modelScope)
        TestKit.expect(ContinuousClock.now - started < .seconds(3), "waited for the silent one")
        release.mirror.put("releases/glossary/glossary.json", ServedFile(body: manifest, stallAfter: 1))
        downloader.tuning.probeDeadline = .milliseconds(300)
        started = ContinuousClock.now
        TestKit.expectEqual(await packError { _ = try await downloader.checkGlossaries() }, .network)
        TestKit.expect(ContinuousClock.now - started < .seconds(3))
        // Cancel ends the question.
        downloader.tuning.probeDeadline = .seconds(25)
        let asked = downloader
        let task = Task { await packError { _ = try await asked.checkGlossaries() } }
        try? await Task.sleep(for: .milliseconds(100))
        task.cancel()
        TestKit.expectEqual(await task.value, .cancelled)
    }

    TestKit.test("pack sources: the other source takes over from one that fails") {
        let cases: [(String, ServedFile?)] = [
            ("not there", nil),
            ("another size", ServedFile(body: body + Data(count: 9))),
            ("a page", ServedFile(body: Data("<html>challenge</html>".utf8), type: "text/html")),
            ("busy", ServedFile(body: body, status: 503)),
            ("refused", ServedFile(body: body, status: 403)),
            ("redirected elsewhere", ServedFile(body: body, redirect: "http://127.0.0.1:1/x")),
        ]
        for (what, served) in cases {
            for failing in [PackSource.gitHub, .modelScope] {
                let release = Mirrored()
                defer { release.stop() }
                let bad = failing == .gitHub ? release.main : release.mirror
                let good = failing == .gitHub ? release.mirror : release.main
                let badPath = failing == .gitHub ? "t/model.bin" : "releases/t/v2/model.bin"
                if let served { bad.put(badPath, served) }
                good.put(failing == .gitHub ? "releases/t/v2/model.bin" : "t/model.bin", body)
                let destination = makeTemporaryDirectory("src").appendingPathComponent("model.bin")
                let error = await packError {
                    try await release.downloader().download("t/model.bin", file, to: destination, mirror: "t/v2/model.bin",
                                                            checkedFrom: failing)
                }
                TestKit.expectEqual(error, nil, "\(what), \(failing)")
                TestKit.expectEqual(readData(destination), body, "\(what), \(failing)")
                TestKit.expectEqual(bad.requests.count, 1, "\(what), \(failing)")
            }
        }
    }

    TestKit.test("pack sources: a busy source is asked again when the other does not have the file") {
        for status in [429, 503] {
            let release = Mirrored()
            defer { release.stop() }
            release.main.put("f", ServedFile(body: body, status: status, statusTimes: 2))  // the mirror: 404
            let destination = makeTemporaryDirectory("src").appendingPathComponent("model.bin")
            TestKit.expectEqual(await packError {
                try await release.downloader().download("f", file, to: destination, mirror: "f")
            }, nil, "\(status)")
            TestKit.expectEqual(readData(destination), body)
            TestKit.expectEqual(release.main.requests.count, 3, "\(status)")
            TestKit.expectEqual(release.mirror.requests.count, 1, "\(status)")
            // Busy for good: given up after five more tries.
            release.main.forgetRequests()
            release.main.put("f", ServedFile(body: body, status: status))
            let next = makeTemporaryDirectory("src").appendingPathComponent("model.bin")
            TestKit.expectEqual(await packError {
                try await release.downloader().download("f", file, to: next, mirror: "f")
            }, .network, "\(status)")
            TestKit.expectEqual(release.main.requests.count, 6, "\(status)")
        }
    }

    TestKit.test("pack sources: nothing wrong is installed from either") {
        func run(_ github: ServedFile?, _ mirror: ServedFile?, part: Data? = nil,
                 line: UInt = #line) async -> (PackError?, Data?, Bool) {
            let release = Mirrored()
            defer { release.stop() }
            if let github { release.main.put("f", github) }
            if let mirror { release.mirror.put("releases/f", mirror) }
            let destination = makeTemporaryDirectory("src").appendingPathComponent("model.bin")
            let partURL = URL(fileURLWithPath: destination.path + ".part")
            if let part { writeData(part, to: partURL) }
            let error = await packError {
                try await release.downloader().download("f", file, to: destination, mirror: "f")
            }
            return (error, readData(destination), PackFiles.exists(partURL))
        }
        // Wrong bytes of the right size on one: fetched whole from the other.
        for (github, mirror) in [(wrongBody, body), (body, wrongBody)] {
            let result = await run(ServedFile(body: github), ServedFile(body: mirror))
            TestKit.expectEqual(result.0, nil)
            TestKit.expectEqual(result.1, body)
        }
        // On both: nothing, and nothing is left to be continued.
        var result = await run(ServedFile(body: wrongBody), ServedFile(body: wrongBody))
        TestKit.expect(result.0 == .invalid && result.1 == nil && !result.2, "\(result.0.debugDescription)")
        // Both another file: invalid; one another file and one gone: the network.
        result = await run(ServedFile(body: body + Data([1])), ServedFile(body: Data(body.dropLast())))
        TestKit.expect(result.0 == .invalid && result.1 == nil, "\(result.0.debugDescription)")
        result = await run(ServedFile(body: body + Data([1])), nil)
        TestKit.expect(result.0 == .network && result.1 == nil, "\(result.0.debugDescription)")
        // More than the size, with no length to tell it beforehand.
        result = await run(ServedFile(body: body, extra: Data(count: 10)), ServedFile(body: body, extra: Data(count: 10)))
        TestKit.expect(result.1 == nil || result.1 == body, "never a longer file")
        // A part from before with bytes that are not the file's.
        result = await run(ServedFile(body: body), ServedFile(body: body), part: Data(wrongBody.prefix(5000)))
        TestKit.expect(result.0 == nil && result.1 == body, "\(result.0.debugDescription)")
    }

    TestKit.test("pack sources: a download goes on from the other source where it stopped") {
        for okForRange in [false, true] {
            let release = Mirrored()
            defer { release.stop() }
            // GitHub drops every answer after 4000 bytes: it is asked again a few times, then left.
            release.main.put("f", ServedFile(body: body, drops: 100, dropAfter: 4000))
            release.mirror.put("releases/f", ServedFile(body: body, okForRange: okForRange))
            var downloader = release.downloader()
            downloader.tuning.maxReconnects = 2
            let destination = makeTemporaryDirectory("src").appendingPathComponent("model.bin")
            TestKit.expectEqual(await packError { try await downloader.download("f", file, to: destination, mirror: "f") }, nil)
            TestKit.expectEqual(readData(destination), body)
            TestKit.expectEqual(release.main.requests.count, 3)
            TestKit.expectEqual(release.mirror.requests.map { $0.headers["range"] }, ["bytes=12000-"], "\(okForRange)")
            // The source of the finished download is the first of the next.
            release.main.forgetRequests()
            let next = makeTemporaryDirectory("src").appendingPathComponent("model.bin")
            TestKit.expectEqual(await packError { try await downloader.download("f", file, to: next, mirror: "f") }, nil)
            TestKit.expectEqual(release.main.requests.count, 0)
        }
    }

    TestKit.test("pack sources: a source much too slow hands over once") {
        let release = Mirrored()
        defer { release.stop() }
        release.main.put("f", ServedFile(body: body, trickle: 2000))  // about 100 KB/s
        release.mirror.put("releases/f", body)
        var downloader = release.downloader()
        downloader.tuning.warmup = .milliseconds(100)
        downloader.tuning.slowWindow = .milliseconds(200)
        downloader.tuning.slowMinRemaining = .seconds(1)
        let destination = makeTemporaryDirectory("src").appendingPathComponent("model.bin")
        let started = ContinuousClock.now
        TestKit.expectEqual(await packError { try await downloader.download("f", file, to: destination, mirror: "f") }, nil)
        TestKit.expect(ContinuousClock.now - started < .seconds(5), "it stayed with the slow one")
        TestKit.expectEqual(readData(destination), body)
        TestKit.expectEqual(release.mirror.requests.count, 1)
        let range = release.mirror.requests.first?.headers["range"] ?? ""
        TestKit.expect(range.hasPrefix("bytes="), "it goes on where the slow one was: \(range)")
    }

    TestKit.test("pack sources: no key, token or cookie goes to either") {
        let release = Mirrored()
        defer { release.stop() }
        release.publish(manifest, at: "glossary/glossary.json")
        release.main.put("glossary/x", body)
        release.mirror.put("releases/glossary/x", body)
        let downloader = release.downloader()
        _ = try? await downloader.checkGlossaries()
        let destination = makeTemporaryDirectory("src").appendingPathComponent("model.bin")
        _ = await packError { try await downloader.download("glossary/x", file, to: destination, mirror: "glossary/x") }
        let requests = release.main.requests + release.mirror.requests
        TestKit.expect(requests.count >= 3)
        let allowed: Set<String> = ["host", "user-agent", "accept", "accept-encoding", "accept-language", "connection", "range",
                                    "cache-control", "pragma", "priority"]
        for request in requests {
            TestKit.expect(Set(request.headers.keys).subtracting(allowed).isEmpty, "\(request.path): \(request.headers.keys.sorted())")
        }
    }

    TestKit.test("pack sources: the models page installs from the mirror's folders, and Update installs what was offered") {
        let release = Mirrored()
        defer { release.stop() }
        let data = PackFolder()
        let controller = PackController(folder: data, application: PackApplication(builtinGlossaries: nil),
                                        appVersion: "1.8.0", trust: release.trust)
        controller.downloader.retryDelay = .milliseconds(1)
        controller.downloader.idleTimeout = 5
        // GitHub has nothing: the manifests and files are the mirror's.
        for kind in VoiceModelKind.allCases {
            let files = voiceFiles(kind, size: 300, seed: kind == .qwen ? 5 : 500)
            release.publish(voiceManifest(version: 3, files: files.map { packFile($0.0, $0.1) }),
                            at: "voice/" + kind.manifestName, github: false)
            let folder = kind == .qwen ? "voice-qwen3-asr" : "voice"
            for (name, bytes) in files { release.mirror.put("releases/\(folder)/v3/\(name)", bytes) }
            await controller.press(.voice(kind))?.value
            TestKit.expectEqual(controller.voices[kind]?.installed?.version, 3, "\(kind)")
        }
        func publishTranslator(_ version: Int, github: Bool, mirrored: Bool) {
            let model = testBytes(4000, seed: UInt64(version))
            release.publish(translatorManifest(version: version, model: packFile("m\(version).gguf", model)),
                            at: "translator/translator.json", github: github, mirrored: mirrored)
            release.mirror.put("releases/translator/v\(version)/m\(version).gguf", model)
        }
        publishTranslator(5, github: false, mirrored: true)
        await controller.press(.translator)?.value
        TestKit.expectEqual(controller.translator.installed?.version, 5)
        // The check offers 6 (GitHub); the mirror still has 5 and answers first at Update.
        publishTranslator(6, github: true, mirrored: false)
        release.mirror.put("releases/translator/translator.json", ServedFile(body: Data(), status: 404))
        await controller.press(.translator)?.value
        TestKit.expectEqual(controller.translator.remoteVersion, 6)
        publishTranslator(5, github: false, mirrored: true)
        release.main.put("translator/translator.json", ServedFile(body: Data(), status: 503))
        release.mirror.put("releases/translator/v6/m6.gguf", testBytes(4000, seed: 6))
        await controller.press(.translator)?.value
        TestKit.expectEqual(controller.translator.installed?.version, 6)
    }
}
