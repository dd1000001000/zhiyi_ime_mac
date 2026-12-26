// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// 高级模型: its manifest (parse_uni_manifest), its files (install_uni, remove_uni), the page's rules
// (settings/web_api_uni.cc) over a server on 127.0.0.1, and the messages about its server
// (mac/bridge/ZYBUni.mm).

import Foundation

/// A made-up release of 高级模型.
struct UniRelease: Sendable {
    var version: UInt32
    var files: [(String, Data)]
    var loras: [String]

    init(version: UInt32 = 1, loras: [String] = UniManifest.knownLoras, seed: UInt64 = 5, baseSeed: UInt64 = 5, size: Int = 4000) {
        self.version = version
        self.loras = loras
        files = [("base-Q8_0.gguf", testBytes(size, seed: baseSeed))]
        files += loras.enumerated().map { ("lora-\($1)-q8_0.gguf", testBytes(500 + $0, seed: seed &+ UInt64($0) + 1)) }
        files += [("LICENSE-Qwen.txt", Data("Apache 2.0".utf8))]
    }

    func file(_ name: String) -> Data { files.first { $0.0 == name }!.1 }
    func lora(_ id: String) -> Data { file("lora-\(id)-q8_0.gguf") }

    func manifest(minApp: String = "1.7.0", base: String = "1") -> Data {
        func item(_ name: String, _ more: String = "") -> String {
            String(fileEntry(packFile(name, file(name))).dropLast()) + more + "}"
        }
        let parts = loras.map { item("lora-\($0)-q8_0.gguf", #","id":"\#($0)","base":"\#(base)","can":["wubi"]"#) }
        return Data((#"{"version":\#(version),"min_app":"\#(minApp)","#
            + #""base":\#(item("base-Q8_0.gguf", #","version":"1""#)),"loras":[\#(parts.joined(separator: ","))],"#
            + #""licenses":[\#(item("LICENSE-Qwen.txt"))]}"#).utf8)
    }
    var parsed: UniManifest { PackManifests.uni(manifest())! }
}

/// What the store asks of the input method, counted.
private final class ServerCalls: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var trials: [(String, Int)] = []
    private var result: Result<UniTrial, Error> = .success(UniTrial(works: true, deviceMs: 180, cpuMs: 620))
    var onEnd: (@Sendable () -> Void)?

    var ended: Int { lock.withLock { count } }
    var tested: [(String, Int)] { lock.withLock { trials } }
    func answer(_ next: Result<UniTrial, Error>) { lock.withLock { result = next } }
    func end() {
        lock.withLock { count += 1 }
        onEnd?()
    }
    var service: UniService {
        UniService(endServers: { self.end() }, test: { device, threads in
            try self.lock.withLock {
                self.trials.append((device, threads))
                return try self.result.get()
            }
        })
    }
}

@MainActor
private final class AdvancedFixture {
    let release = TestRelease()
    let data = PackFolder()
    let calls = ServerCalls()
    let settings: Fixture
    let packs: PackController
    let input: InputController
    let advanced: AdvancedController
    var model: ConfigModel { settings.model }

    init(_ published: UniRelease? = UniRelease(), config: [String: JSONValue] = [:], available: Bool = true) async {
        var document = ConfigSchema.defaultDocument()
        for (key, value) in config { document = document.setting(ConfigKey(key).path, to: value) }
        settings = await Fixture.make(initial: document)
        packs = PackController(folder: data, application: PackApplication(), appVersion: "1.7.4", trust: release.trust)
        packs.downloader = release.downloader()
        input = InputController(model: settings.model, availability: nil)
        advanced = AdvancedController(model: settings.model, packs: packs, input: input, service: calls.service,
                                      available: available, appVersion: "1.7.4", trust: release.trust, processors: 8)
        if let published { publish(published) }
        await advanced.refresh()
    }

    deinit { release.server.stop() }

    func publish(_ next: UniRelease, minApp: String = "1.7.0") {
        release.publish(next.manifest(minApp: minApp), at: "advanced/advanced-mac.json")
        for (name, data) in next.files { release.server.put("advanced/" + name, data) }
    }

    /// Puts `installed` in the data folder without the page.
    func install(_ installed: UniRelease = UniRelease(), loras: [String] = ["compose"]) async {
        try? await UniStore(dataFolder: data.current).install(installed.parsed, loras: loras, fetch: { file, place, _ in
            writeData(installed.file(file.file), to: place)
        }, endServers: {})
        await advanced.refresh()
    }

    /// Waits until nothing runs: a job may start the next one (the test after a download).
    func idle() async {
        for _ in 0..<20 {
            await advanced.job?.value
            if advanced.busy == .none && !advanced.opening { return }
        }
        TestKit.fail("still \(advanced.busy)")
    }

    func bool(_ key: ConfigKey) -> Bool { model.value(key).boolValue ?? false }
    var status: String { advanced.status.resolve(chineseStrings()) }
}

@MainActor
private func chineseStrings() -> UIStrings {
    UIStrings.load(language: "zh-CN", from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
}

@MainActor
func registerAdvancedTests() {
    let uni = UniRelease()

    // MARK: The manifest

    TestKit.test("advanced manifest: the base, the functions and the licenses") {
        let parsed = PackManifests.uni(uni.manifest())
        TestKit.expectEqual(parsed?.version, 1)
        TestKit.expectEqual(parsed?.minApp, "1.7.0")
        TestKit.expectEqual(parsed?.baseVersion, "1")
        TestKit.expectEqual(parsed?.base.file, "base-Q8_0.gguf")
        TestKit.expectEqual(parsed?.loras.map(\.id), UniManifest.knownLoras)
        TestKit.expectEqual(parsed?.loras.first?.can, ["wubi"])
        TestKit.expectEqual(parsed?.licenses.map(\.file), ["LICENSE-Qwen.txt"])
        TestKit.expectEqual(parsed?.refusal(appVersion: "1.6.9"), .needsApp("1.7.0"))
        TestKit.expectEqual(parsed?.refusal(appVersion: "1.7.0"), nil)
        let text = String(decoding: uni.manifest(), as: UTF8.self)
        // One of a later program is left out, not refused.
        let later = PackManifests.uni(Data(text.replacingOccurrences(of: #""id":"predict""#, with: #""id":"later""#).utf8))
        TestKit.expectEqual(later?.loras.map(\.id), ["choice", "compose", "correct", "memory"])
    }

    TestKit.test("advanced manifest: a wrong one is refused") {
        let text = String(decoding: uni.manifest(), as: UTF8.self)
        let changes = [(#""version":1,"min"#, #""version":0,"min"#), (#""version":1,"min"#, #""version":-1,"min"#),
                       (#""min_app":"1.7.0""#, #""min_app":"soon""#),
                       (#","version":"1""#, ""), ("base-Q8_0.gguf", "base-Q8_0.bin"), ("base-Q8_0.gguf", "../base.gguf"),
                       ("lora-choice-q8_0.gguf", "LORA-predict-q8_0.gguf"), (#""id":"choice""#, #""id":"predict""#),
                       (#""id":"choice","base":"1""#, #""id":"choice","base":"2""#), ("LICENSE-Qwen.txt", "NOTES.txt"),
                       (#""licenses""#, #""other""#), (#""loras""#, #""other""#)]
        for (from, to) in changes {
            let changed = text.replacingOccurrences(of: from, with: to)
            TestKit.expect(changed != text, "changes something: \(from)")
            TestKit.expect(PackManifests.uni(Data(changed.utf8)) == nil, "\(from) -> \(to)")
        }
        TestKit.expect(PackManifests.uni(Data("[]".utf8)) == nil && PackManifests.uni(Data()) == nil)
    }

    // MARK: The files

    func install(_ folder: URL, _ release: UniRelease, _ loras: [String], calls: ServerCalls = ServerCalls(),
                 fetched: Counter = Counter()) async throws {
        try await UniStore(dataFolder: folder).install(release.parsed, loras: loras, fetch: { file, place, progress in
            fetched.add(file.file)
            writeData(release.file(file.file), to: place)
            progress(file.size, file.size)
        }, endServers: { calls.end() })
    }

    TestKit.test("advanced store: a first install has the layout of uni_files.h without the runtime") {
        let folder = makeTemporaryDirectory("uni")
        try? await install(folder, uni, ["compose"])
        TestKit.expectEqual(packTree(folder), ["uni/", "uni/uni.json", "uni/v1/", "uni/v1/LICENSE-Qwen.txt", "uni/v1/base-Q8_0.gguf",
                                               "uni/v1/lora-compose-q8_0.gguf"])
        let record = readData(folder.appendingPathComponent("uni/uni.json")).flatMap { try? JSONValue.parse($0) }
        TestKit.expectEqual(record, SocketTest.json(#"""
            {"version":1,"dir":"v1","base":{"version":"1","file":"base-Q8_0.gguf"},
             "loras":[{"id":"compose","base":"1","file":"lora-compose-q8_0.gguf","can":["wubi"]}]}
            """#))
        let installed = UniStore(dataFolder: folder).installed()
        TestKit.expectEqual(installed?.version, 1)
        TestKit.expectEqual(installed?.loras.map(\.id), ["compose"])
        TestKit.expectEqual(installed?.licenses.map(\.lastPathComponent), ["LICENSE-Qwen.txt"])
        TestKit.expectEqual(installed?.bytes, UInt64(4000 + uni.lora("compose").count + 10))
        // Without the base nothing is installed; a LoRA whose file is gone is not there.
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("uni/v1/lora-compose-q8_0.gguf"))
        TestKit.expectEqual(UniStore(dataFolder: folder).installed()?.loras.count, 0)
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("uni/v1/base-Q8_0.gguf"))
        TestKit.expectEqual(UniStore(dataFolder: folder).installed(), nil)
    }

    TestKit.test("advanced store: one more function adds only its LoRA, and no server is ended") {
        let folder = makeTemporaryDirectory("uni")
        try? await install(folder, uni, ["compose"])
        let calls = ServerCalls(), fetched = Counter()
        try? await install(folder, uni, ["choice"], calls: calls, fetched: fetched)
        TestKit.expectEqual(fetched.names, ["lora-choice-q8_0.gguf"])
        TestKit.expectEqual(calls.ended, 0, "the server that runs keeps its files")
        TestKit.expectEqual(UniStore(dataFolder: folder).installed()?.loras.map(\.id), ["choice", "compose"])
        TestKit.expect(!packTree(folder).contains { $0.contains("download") || $0.contains(".new") })
        // A damaged one is fetched again, and what runs is ended.
        writeData(Data("x".utf8), to: folder.appendingPathComponent("uni/v1/lora-compose-q8_0.gguf"))
        let again = Counter()
        try? await install(folder, uni, [], calls: calls, fetched: again)
        TestKit.expectEqual(again.names, ["lora-compose-q8_0.gguf"])
        TestKit.expectEqual(calls.ended, 1)
        TestKit.expectEqual(readData(folder.appendingPathComponent("uni/v1/lora-compose-q8_0.gguf")), uni.lora("compose"))
        let unknown = await packError { try await install(folder, UniRelease(loras: ["compose"]), ["choice"]) }
        TestKit.expectEqual(unknown, .invalid)
    }

    TestKit.test("advanced store: an update keeps the functions, reuses equal files and ends the server first") {
        let folder = makeTemporaryDirectory("uni")
        try? await install(folder, uni, ["compose", "choice"])
        let next = UniRelease(version: 2, seed: 50)  // the same base, new LoRAs
        let calls = ServerCalls(), fetched = Counter(), early = Counter()
        calls.onEnd = {
            if !FileManager.default.fileExists(atPath: folder.appendingPathComponent("uni/v1/base-Q8_0.gguf").path) { early.add("v1") }
        }
        try? await install(folder, next, [], calls: calls, fetched: fetched)
        TestKit.expectEqual(early.names, [], "the old version is there while its server ends")
        TestKit.expectEqual(fetched.names, ["lora-choice-q8_0.gguf", "lora-compose-q8_0.gguf"], "the base did not change")
        TestKit.expect(calls.ended >= 1)
        TestKit.expectEqual(packTree(folder), ["uni/", "uni/uni.json", "uni/v2/", "uni/v2/LICENSE-Qwen.txt", "uni/v2/base-Q8_0.gguf",
                                               "uni/v2/lora-choice-q8_0.gguf", "uni/v2/lora-compose-q8_0.gguf"])
        TestKit.expectEqual(readData(folder.appendingPathComponent("uni/v2/lora-choice-q8_0.gguf")), next.lora("choice"))
    }

    TestKit.test("advanced store: a failure keeps the installed version and what was fetched") {
        let folder = makeTemporaryDirectory("uni")
        try? await install(folder, uni, ["compose"])
        let next = UniRelease(version: 2, seed: 50, baseSeed: 51)
        let store = UniStore(dataFolder: folder)
        let failed = await packError {
            try await store.install(next.parsed, loras: [], fetch: { file, place, _ in
                if file.file.hasPrefix("lora") { throw PackError.network }
                writeData(next.file(file.file), to: place)
            }, endServers: {})
        }
        TestKit.expectEqual(failed, .network)
        TestKit.expectEqual(store.installed()?.version, 1)
        TestKit.expect(!packTree(folder).contains("uni/v2.new/"))
        let fetched = Counter()
        try? await install(folder, next, [], fetched: fetched)
        TestKit.expectEqual(fetched.names, ["lora-compose-q8_0.gguf"], "the base was fetched before")
        TestKit.expectEqual(store.installed()?.version, 2)
        let moved = await packError {
            try await store.install(UniRelease(version: 3, baseSeed: 80).parsed, loras: [], fetch: { file, place, _ in
                writeData(UniRelease(version: 3, baseSeed: 80).file(file.file), to: place)
            }, beforeCommit: { throw PackError.moving }, endServers: {})
        }
        TestKit.expectEqual(moved, .moving)
        TestKit.expectEqual(store.installed()?.version, 2)
    }

    TestKit.test("advanced store: remove deletes the record first, ends the server and retries") {
        let folder = makeTemporaryDirectory("uni")
        try? await install(folder, uni, ["compose"])
        writeData(Data("mine".utf8), to: folder.appendingPathComponent("uni/note.txt"))
        let calls = ServerCalls()
        let early = Counter()
        calls.onEnd = {
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent("uni/uni.json").path) { early.add("uni.json") }
        }
        let store = UniStore(dataFolder: folder)
        let gone = try? await store.remove(endServers: { calls.end() }, pause: .milliseconds(1))
        TestKit.expectEqual(gone, true)
        TestKit.expectEqual(calls.ended, 1)
        TestKit.expectEqual(early.names, [], "nothing starts the model again")
        TestKit.expectEqual(packTree(folder), ["uni/", "uni/note.txt"], "only its own files")
        // A folder that cannot be deleted: five tries, and it is offered again.
        try? await install(folder, uni, ["compose"])
        let version = folder.appendingPathComponent("uni/v1").path
        chmod(version, 0o555)
        let left = try? await store.remove(endServers: { calls.end() }, pause: .milliseconds(1))
        chmod(version, 0o755)
        TestKit.expectEqual(left, false)
        TestKit.expectEqual(calls.ended, 6)
        TestKit.expect(store.installed() == nil && store.hasLeftovers)
        TestKit.expectEqual(try? await store.remove(endServers: {}, pause: .milliseconds(1)), true)
        TestKit.expect(!store.hasLeftovers)
    }

    // MARK: The page's rules

    TestKit.test("advanced: the switch downloads the model, chooses the graphics processor and tries it") {
        let f = await AdvancedFixture()
        TestKit.expect(!f.advanced.switchedOn && f.advanced.canSwitch && f.advanced.button == .download)
        TestKit.expectEqual(f.advanced.status, .joined([.key("learning.status_absent_size", args: ["681"])], separator: " · "))
        TestKit.expectEqual(f.advanced.absentNote?.key, "learning.status_absent_size")
        f.advanced.turn(true)
        TestKit.expect(f.advanced.switchedOn && f.advanced.busy.isDownloading && f.packs.isBusy, "on while it downloads")
        TestKit.expectEqual(f.advanced.button, .cancel)
        TestKit.expect(!f.advanced.canSwitch(.mixed), "no function before the model is there")
        await f.idle()
        TestKit.expect(f.advanced.usable && !f.packs.isBusy)
        TestKit.expectEqual(f.advanced.installed?.loras.map(\.id), ["compose"])
        TestKit.expectEqual(f.model.string("playground.uni.device"), "metal")
        TestKit.expectEqual(f.calls.tested.map(\.0), ["metal"])
        TestKit.expectEqual(f.calls.tested.map(\.1), [4])
        TestKit.expectEqual(f.advanced.deviceHint?.text, .key("playground.uni.speed", args: ["180", "620"]))
        TestKit.expectEqual(f.advanced.deviceHint?.warns, false)
        TestKit.expect(!f.release.server.requests.contains { $0.path.contains("runtime") })
        // Off keeps the files.
        f.advanced.turn(false)
        TestKit.expect(!f.advanced.switchedOn && f.advanced.installed != nil)
    }

    TestKit.test("advanced: downloading with the button turns nothing on") {
        let f = await AdvancedFixture(config: ["playground.uni.enable": .bool(true), "playground.uni.choice.enable": .bool(true)])
        TestKit.expect(!f.advanced.switchedOn, "without files it counts as off")
        f.advanced.press()
        await f.idle()
        TestKit.expect(f.advanced.installed != nil && !f.bool(AdvancedKeys.enable) && !f.bool(AdvancedKeys.choice))
        TestKit.expectEqual(f.calls.tested.count, 1, "it is tried all the same")
    }

    TestKit.test("advanced: a function without its LoRA fetches it; the others only switch") {
        let f = await AdvancedFixture()
        await f.install()
        f.advanced.turn(true)
        await f.idle()
        TestKit.expectEqual(f.advanced.hint(.correct)?.text, .key("learning.status_absent_size", args: ["37"]))
        TestKit.expect(!f.advanced.isOn(.correct) && f.advanced.canSwitch(.correct))
        f.advanced.turn(.correct, true)
        TestKit.expect(f.advanced.isOn(.correct) && f.advanced.busy.isDownloading)
        TestKit.expect(!f.advanced.canSwitch(.predict), "another function waits for the download")
        await f.idle()
        TestKit.expect(f.advanced.isOn(.correct) && f.advanced.installed?.has("correct") == true)
        TestKit.expectEqual(f.calls.tested.count, 1, "a LoRA alone is not timed")
        TestKit.expect(f.release.server.requests("advanced/base-Q8_0.gguf").isEmpty)
        // 混输 has its LoRA with the model.
        TestKit.expect(f.input.mixedReady)
        f.advanced.turn(.mixed, true)
        TestKit.expect(f.advanced.busy == .none && f.advanced.isOn(.mixed))
        TestKit.expect(f.model.stringList("languages.cycle").contains("mixed"))
        f.advanced.turn(.mixed, false)
        TestKit.expect(!f.model.stringList("languages.cycle").contains("mixed"))
        f.advanced.turn(false)
        TestKit.expect(!f.input.mixedReady && !f.advanced.isOn(.correct) && f.bool(AdvancedKeys.correct), "the choice is kept")
    }

    TestKit.test("advanced: a function that needs another switch says which") {
        let f = await AdvancedFixture(config: ["laya.rank": .bool(false), "laya.next_words": .bool(false), "playground.uni.enable": .bool(true)])
        await f.install(loras: UniManifest.knownLoras)
        for (function, other) in [(AdvancedFunction.choice, "laya.rank"), (.predict, "laya.next_words"), (.modelAccess, "playground.uni.memory.enable")] {
            TestKit.expect(!f.advanced.canSwitch(function), "\(function)")
            TestKit.expectEqual(f.advanced.hint(function)?.text.key, "playground.uni.needs_switch", "\(function)")
            f.model.set(other, .bool(true))
            TestKit.expect(f.advanced.canSwitch(function) && f.advanced.hint(function) == nil, "\(function)")
        }
        TestKit.expectEqual(f.advanced.modelAccess, "read")
        f.advanced.setModelAccess("edit")
        TestKit.expectEqual(f.advanced.modelAccess, "edit")
        f.model.set("playground.uni.memory.enable", .bool(false))
        TestKit.expect(!f.advanced.canSwitch(.modelAccess))
    }

    TestKit.test("advanced: slow answers advise against 改错 and 高级选词 by the numbers of the file") {
        // No control edits the two numbers, so the document of the tests has them from the package's file.
        let file = (try? JSONValue.parse(readText(TestKit.repositoryRoot + "/data/default.json"))) ?? .null
        var config: [String: JSONValue] = ["playground.uni.enable": .bool(true), "laya.rank": .bool(true)]
        for key in [AdvancedKeys.correctSlow, AdvancedKeys.choiceSlow] { config[key.description] = file.value(at: key.path) }
        let f = await AdvancedFixture(config: config)
        await f.install(loras: UniManifest.knownLoras)
        for (index, (ms, correct, choice)) in [(180, false, false), (400, false, false), (401, false, true), (1001, true, true)].enumerated() {
            f.calls.answer(.success(UniTrial(works: true, deviceMs: ms, cpuMs: 5000)))
            f.advanced.setThreads(index % 2 + 1)
            await f.idle()
            TestKit.expectEqual(f.advanced.hint(.correct)?.warns ?? false, correct, "\(ms)")
            TestKit.expectEqual(f.advanced.hint(.choice)?.warns ?? false, choice, "\(ms)")
        }
    }

    TestKit.test("advanced: a device that does not work turns the model off and says so; the processor is never chosen") {
        let f = await AdvancedFixture()
        await f.install()
        f.calls.answer(.success(UniTrial()))
        f.advanced.turn(true)
        TestKit.expectEqual(f.advanced.deviceHint?.text.key, "playground.uni.testing")
        await f.idle()
        TestKit.expect(!f.advanced.switchedOn && !f.bool(AdvancedKeys.enable))
        TestKit.expectEqual(f.advanced.deviceHint, .init(text: .key("playground.uni.device_failed"), warns: true))
        TestKit.expectEqual(f.advanced.device, "metal")
        f.calls.answer(.success(UniTrial(works: true, deviceMs: 0, cpuMs: 700)))
        f.advanced.setDevice("cpu")
        await f.idle()
        TestKit.expectEqual(f.advanced.deviceHint?.text, .key("playground.uni.speed_cpu", args: ["700"]))
        f.calls.answer(.success(UniTrial(works: true, deviceMs: 900, cpuMs: 700)))
        f.advanced.setDevice("metal")
        await f.idle()
        TestKit.expectEqual(f.advanced.deviceHint, .init(text: .key("playground.uni.speed_slower", args: ["900", "700"]), warns: true))
        // An input method that does not answer fails nothing.
        f.advanced.turn(true)
        await f.idle()
        f.calls.answer(.failure(SettingsError.serverUnavailable))
        f.advanced.setThreads(2)
        await f.idle()
        TestKit.expect(f.advanced.switchedOn)
        TestKit.expectEqual(f.advanced.deviceHint?.text.key, "mac.uni.not_tested")
        TestKit.expectEqual(f.calls.tested.last?.1, 2)
    }

    TestKit.test("advanced: Cancel turns off what asked for the download, and it goes on from there later") {
        let big = UniRelease(size: 400_000)
        let f = await AdvancedFixture(nil)
        f.publish(big)
        f.release.server.put("advanced/base-Q8_0.gguf", ServedFile(body: big.file("base-Q8_0.gguf"), trickle: 20_000))
        f.advanced.turn(true)
        let moving = await eventually { if case let .downloading(done, _) = f.advanced.busy { return done > 40_000 } else { return false } }
        TestKit.expect(moving, "progress is reported")
        f.advanced.press()
        TestKit.expect(!f.bool(AdvancedKeys.enable))
        await f.idle()
        TestKit.expect(f.advanced.installed == nil && !f.advanced.switchedOn)
        TestKit.expectEqual(f.advanced.note?.key, "learning.cancelled")
        TestKit.expectEqual(f.model.string("playground.uni.device"), "", "as before the switch")
        TestKit.expect(f.advanced.hasLeftovers && f.advanced.showsRemove, "what came can be removed")
        f.release.server.put("advanced/base-Q8_0.gguf", big.file("base-Q8_0.gguf"))
        f.release.server.forgetRequests()
        f.advanced.press()
        await f.idle()
        TestKit.expect(f.advanced.installed != nil)
        TestKit.expect(f.release.server.requests("advanced/base-Q8_0.gguf").contains { $0.headers["range"] != nil }, "resumed")
    }

    TestKit.test("advanced: off and on again during the download goes on with it") {
        let big = UniRelease(size: 300_000)
        let f = await AdvancedFixture(nil)
        f.publish(big)
        f.release.server.put("advanced/base-Q8_0.gguf", ServedFile(body: big.file("base-Q8_0.gguf"), trickle: 20_000))
        f.advanced.turn(true)
        _ = await eventually { if case let .downloading(done, _) = f.advanced.busy { return done > 40_000 } else { return false } }
        f.advanced.turn(false)
        TestKit.expect(!f.advanced.switchedOn && f.advanced.canSwitch)
        f.advanced.turn(true)
        await f.idle()
        TestKit.expect(f.advanced.usable, "\(String(describing: f.advanced.note))")
    }

    TestKit.test("advanced: a failed download says why and leaves everything off") {
        let f = await AdvancedFixture(nil)
        f.advanced.turn(true)
        await f.idle()
        TestKit.expect(!f.bool(AdvancedKeys.enable))
        TestKit.expectEqual(f.advanced.note?.key, "learning.failed_network")
        f.publish(uni, minApp: "9.0.0")
        f.advanced.turn(true)
        await f.idle()
        TestKit.expectEqual(f.advanced.note, .key("playground.uni.needs_app", args: ["9.0.0"]))
        // A function's failure turns only the function off.
        await f.install()
        f.advanced.turn(true)
        await f.idle()
        f.advanced.turn(.correct, true)
        await f.idle()
        TestKit.expect(!f.bool(AdvancedKeys.correct) && f.advanced.usable)
    }

    TestKit.test("advanced: check, update and remove") {
        let f = await AdvancedFixture()
        await f.install(loras: ["compose", "correct"])
        f.advanced.turn(true)
        await f.idle()
        TestKit.expectEqual(f.advanced.button, .check)
        f.advanced.press()
        TestKit.expect(!f.packs.isBusy, "a check changes no file")
        await f.idle()
        TestKit.expect(f.status.hasSuffix(chineseStrings()("learning.latest")), f.status)
        f.publish(UniRelease(version: 2, seed: 50))
        f.advanced.press()
        await f.idle()
        TestKit.expectEqual(f.advanced.button, .update(version: "2"))
        f.advanced.press()
        await f.idle()
        TestKit.expectEqual(f.advanced.installed?.version, 2)
        TestKit.expectEqual(f.advanced.installed?.loras.map(\.id), ["compose", "correct"])
        TestKit.expect(f.advanced.switchedOn && f.calls.ended > 0)
        f.advanced.turn(.mixed, true)
        f.advanced.askRemove()
        TestKit.expectEqual(f.advanced.question?.text.key, "playground.uni.remove_confirm")
        f.advanced.answer(false)
        TestKit.expect(f.advanced.installed != nil)
        f.advanced.askRemove()
        f.advanced.answer(true)
        TestKit.expect(f.advanced.busy == .removing && f.packs.isBusy)
        await f.idle()
        TestKit.expect(f.advanced.installed == nil && !f.bool(AdvancedKeys.enable) && !f.input.mixedReady)
        TestKit.expect(!f.model.stringList("languages.cycle").contains("mixed"), "混输 leaves the order")
        TestKit.expect(!packTree(f.data.current).contains("uni/"))
    }

    TestKit.test("advanced: an offline package brings every function; questions and refusals") {
        let f = await AdvancedFixture(nil)
        @MainActor func package(_ release: UniRelease, minApp: String = "1.7.0") -> URL {
            f.release.package(release.manifest(minApp: minApp), name: "advanced-mac.json", files: release.files)
                .appendingPathComponent("advanced-mac.json")
        }
        @MainActor func take(_ url: URL) async {
            await f.advanced.importPackage(url)?.value
            await f.idle()
        }
        await take(package(uni))
        TestKit.expectEqual(f.advanced.installed?.loras.map(\.id), UniManifest.knownLoras)
        TestKit.expect(!f.bool(AdvancedKeys.enable), "imported, not turned on")
        await take(package(uni))
        TestKit.expectEqual(f.advanced.notice?.text, .key("offline.same", args: ["1"]))
        // The same version brings a function that is missing.
        let part = await AdvancedFixture(nil)
        await part.install()
        await part.advanced.importPackage(part.release.package(uni.manifest(), name: "advanced-mac.json", files: uni.files)
            .appendingPathComponent("advanced-mac.json"))?.value
        await part.idle()
        TestKit.expectEqual(part.advanced.installed?.loras.count, 5)
        await take(package(UniRelease(version: 3, seed: 90)))
        TestKit.expectEqual(f.advanced.installed?.version, 3)
        await take(package(uni))
        TestKit.expectEqual(f.advanced.question?.text, .key("offline.older", args: ["1", "3"]))
        f.advanced.answer(false)
        TestKit.expectEqual(f.advanced.installed?.version, 3)
        await take(package(uni))
        f.advanced.answer(true)
        await f.idle()
        TestKit.expectEqual(f.advanced.installed?.version, 1)
        await take(package(UniRelease(version: 4), minApp: "9.0.0"))
        TestKit.expectEqual(f.advanced.notice?.text.key, "playground.uni.needs_app")
        // A package without one of its files, and one that is not signed.
        let short = package(UniRelease(version: 5))
        try? FileManager.default.removeItem(at: short.deletingLastPathComponent().appendingPathComponent("lora-memory-q8_0.gguf"))
        await take(short)
        TestKit.expectEqual(f.advanced.notice?.text.key, "offline.invalid")
        let forged = package(UniRelease(version: 6))
        writeData(UniRelease(version: 7).manifest(), to: forged)
        await take(forged)
        TestKit.expectEqual(f.advanced.notice?.text.key, "offline.invalid")
    }

    TestKit.test("advanced: the package for Windows is named as such, in both places that import") {
        let f = await AdvancedFixture()
        await f.packs.load()
        let folder = f.release.package(uni.manifest(), name: "advanced.json", files: uni.files)
        let text = LocalText.key("mac.packs.not_for_mac")
        let zip = makeTemporaryDirectory("zip").appendingPathComponent("zhiyi-offline-advanced-v1.zip")
        guard makeZip(zip, of: folder, names: ["advanced.json", "advanced.json.sig"], options: ["-0"]) else {
            return TestKit.expect(false, "no zip")
        }
        for chosen in [folder, folder.appendingPathComponent("advanced.json"), zip] {
            await f.advanced.importPackage(chosen)?.value
            TestKit.expectEqual(f.advanced.notice?.text, text)
            await f.packs.importPackage(chosen, from: .learning)?.value
            TestKit.expectEqual(f.packs.notice?.text, text)
        }
        TestKit.expect(f.advanced.installed == nil)
        TestKit.expect(chineseStrings()("mac.packs.not_for_mac").contains("Mac"))
    }

    TestKit.test("advanced: a package of another kind says where it belongs, and the other way round") {
        let f = await AdvancedFixture()
        let model = testBytes(3000)
        let other = f.release.package(translatorManifest(version: 1, model: packFile("mt.gguf", model)), name: "translator.json",
                                      files: [("mt.gguf", model)])
        await f.advanced.importPackage(other.appendingPathComponent("translator.json"))?.value
        let strings = chineseStrings()
        TestKit.expectEqual(f.advanced.notice?.text, PackController.wrongKind(.translator))
        await f.packs.load()
        let mine = f.release.package(uni.manifest(), name: "advanced-mac.json", files: uni.files)
        await f.packs.importPackage(mine.appendingPathComponent("advanced-mac.json"), from: .learning)?.value
        let said = f.packs.notice?.text.resolve(strings) ?? ""
        TestKit.expect(said.contains(strings("offline.kind_uni")) && said.contains(strings("nav.playground")) && !said.contains("{"), said)
    }

    TestKit.test("advanced: a backup from a computer with more switches off what has no files") {
        let f = await AdvancedFixture(config: ["playground.uni.enable": .bool(true), "playground.uni.correct.enable": .bool(true),
                                               "playground.uni.memory.enable": .bool(true), "playground.uni.memory.model_access": .string("add")])
        await f.install()
        await f.advanced.imported()
        TestKit.expect(f.bool(AdvancedKeys.enable) && f.bool(AdvancedKeys.memory), "what is there stays")
        TestKit.expect(!f.bool(AdvancedKeys.correct))
        TestKit.expectEqual(f.model.string("playground.uni.memory.model_access"), "read")
        try? FileManager.default.removeItem(at: f.data.current.appendingPathComponent("uni"))
        await f.advanced.imported()
        TestKit.expect(!f.bool(AdvancedKeys.enable) && f.bool(AdvancedKeys.memory))
    }

    TestKit.test("advanced: a graphics card of another computer becomes this one's in the file") {
        let f = await AdvancedFixture(config: ["playground.uni.enable": .bool(true), "playground.uni.device": .string("NVIDIA GeForce RTX 4060")])
        TestKit.expectEqual(f.model.string("playground.uni.device"), "NVIDIA GeForce RTX 4060", "nothing is installed")
        await f.install()
        TestKit.expectEqual(f.model.string("playground.uni.device"), "metal")
        TestKit.expect(f.advanced.switchedOn)
        f.advanced.setDevice("cpu")
        await f.idle()
        await f.advanced.imported()
        TestKit.expectEqual(f.model.string("playground.uni.device"), "cpu", "one of this Mac stays")
    }

    TestKit.test("advanced: one more function never brings an older version") {
        let f = await AdvancedFixture(UniRelease(version: 1), config: ["playground.uni.enable": .bool(true)])
        await f.install(UniRelease(version: 2, seed: 50))
        f.advanced.turn(.correct, true)
        await f.idle()
        TestKit.expectEqual(f.advanced.installed?.version, 2)
        TestKit.expect(!f.bool(AdvancedKeys.correct) && f.advanced.note != nil)
        f.publish(UniRelease(version: 2, seed: 50))
        f.advanced.turn(.correct, true)
        await f.idle()
        TestKit.expect(f.advanced.installed?.version == 2 && f.advanced.isOn(.correct))
    }

    TestKit.test("advanced: the package of the installed version replaces a file that was cut off") {
        let f = await AdvancedFixture(nil)
        for name in ["base-Q8_0.gguf", "lora-correct-q8_0.gguf"] {
            await f.install(loras: UniManifest.knownLoras)
            let place = f.data.current.appendingPathComponent("uni/v1/" + name)
            // A new file: the installed ones may be links.
            try? FileManager.default.removeItem(at: place)
            writeData(uni.file(name).prefix(100), to: place)
            let folder = f.release.package(uni.manifest(), name: "advanced-mac.json", files: uni.files)
            await f.advanced.importPackage(folder.appendingPathComponent("advanced-mac.json"))?.value
            await f.idle()
            TestKit.expect(f.advanced.notice == nil, name)
            TestKit.expectEqual(try? Data(contentsOf: place), uni.file(name), name)
        }
    }

    TestKit.test("advanced: turning 改错 on gives its key up when another switch has it") {
        let f = await AdvancedFixture(config: ["playground.uni.enable": .bool(true), "shortcuts.english_style": .string("Ctrl+Alt+G")])
        await f.install(loras: ["compose", "correct"])
        f.advanced.turn(.correct, true)
        TestKit.expectEqual(SwitchKeys(document: f.model.document).choice(.correct), KeyChoice.none)
        TestKit.expectEqual(f.model.string("shortcuts.english_style"), "Ctrl+Alt+G")
    }

    TestKit.test("advanced: without the program in the application nothing can be downloaded or turned on") {
        let f = await AdvancedFixture(available: false)
        TestKit.expect(!f.advanced.canSwitch && !f.advanced.canPress && !f.advanced.canImport)
        f.advanced.turn(true)
        TestKit.expect(f.advanced.busy == .none && !f.bool(AdvancedKeys.enable))
        await f.install()
        TestKit.expect(f.advanced.showsRemove && f.advanced.canRemove, "what is there can go")
    }

    TestKit.test("advanced: threads at most half of the processors, and an idle time of the file is offered") {
        let f = await AdvancedFixture(config: ["playground.uni.cpu_threads": .int(40), "playground.uni.idle_seconds": .int(90)])
        TestKit.expectEqual(f.advanced.threads, 4)
        TestKit.expectEqual(f.advanced.threadLimit, 4)
        TestKit.expectEqual(f.advanced.idleMenu, [60, 90, 300, 900, 1800, 3600])
        TestKit.expectEqual(AdvancedController.idleText(90), .key("mac.uni.idle_seconds", args: ["90"]))
        TestKit.expectEqual(AdvancedController.idleText(300), .key("mac.uni.idle_minutes", args: ["5"]))
        f.advanced.setIdleSeconds(600)
        TestKit.expectEqual(f.model.int("playground.uni.idle_seconds"), 600)
    }

    TestKit.test("advanced: the sub-pages, and a search result opens the one its row is on") {
        let f = await AdvancedFixture()
        for (anchor, place) in [("uni-enable", AdvancedPlace.model), ("uni-mixed", .model), ("uni-correct-key", .model),
                                ("uni-mixed-space", .mixed), ("uni-memory", .model), ("uni-memory-auto", .memory),
                                ("uni-memory-list", .memory)] {
            f.advanced.reveal(anchor)
            TestKit.expectEqual(f.advanced.place, place, anchor)
        }
        f.advanced.back()
        TestKit.expectEqual(f.advanced.place, .model)
        f.advanced.back()
        TestKit.expectEqual(f.advanced.place, nil)
        f.advanced.show(.mixed)
        f.advanced.reveal("mcp-changes")
        TestKit.expectEqual(f.advanced.place, nil)
    }

    TestKit.test("advanced: an AI app can change 混输's English, space and Down key, and no switch of the model") {
        let catalog = (try? JSONValue.parse(readText(TestKit.repositoryRoot + "/data/settings_catalog.json")))?.serialized() ?? ""
        for key in ["methods.mixed.en", "methods.mixed.space", "methods.mixed.expand_on_down"] {
            TestKit.expect(catalog.contains("\"\(key)\""), key)
        }
        for key in ConfigSchema.uniSpecs.map(\.key.description) {
            TestKit.expect(!catalog.contains("\"\(key)\""), "\(key) must not be in the catalog")
        }
    }

    // MARK: The input method's side

    TestKit.test("advanced service: the test is asked for, followed and read; the server is ended") {
        let fake = ScriptedUni([
            #"{"ok":true,"loaded":true,"test":"running","device":"metal","device_ms":0,"cpu_ms":0}"#,
            #"{"ok":true,"loaded":false,"test":"running","device":"metal","device_ms":0,"cpu_ms":0}"#,
            #"{"ok":true,"loaded":false,"test":"done","device":"metal","device_ms":150,"cpu_ms":640}"#,
        ])
        let service = UniService.control(fake, poll: .milliseconds(1))
        let trial = try? await service.test("metal", 6)
        TestKit.expectEqual(trial, UniTrial(works: true, deviceMs: 150, cpuMs: 640))
        TestKit.expectEqual(fake.asked, [#"{"device":"metal","op":"test","threads":6}"#, #"{"op":"status"}"#, #"{"op":"status"}"#])

        let failed = ScriptedUni([#"{"ok":true,"loaded":false,"test":"failed","device":"metal","device_ms":0,"cpu_ms":0}"#])
        TestKit.expectEqual(try? await UniService.control(failed).test("metal", 4), UniTrial())
        let none = ScriptedUni([#"{"ok":false,"error":"not_installed"}"#])
        TestKit.expectEqual(try? await UniService.control(none).test("metal", 4), UniTrial())
        let busy = ScriptedUni([#"{"ok":false,"error":"busy"}"#, #"{"ok":true,"loaded":false,"test":"done","device":"cpu","device_ms":0,"cpu_ms":7}"#])
        TestKit.expectEqual(try? await UniService.control(busy, poll: .milliseconds(1)).test("cpu", 4), UniTrial(works: true, cpuMs: 7))
        for answer in [#"{"ok":true,"loaded":false,"test":"cancelled"}"#, #"{}"#, #"{"ok":false,"error":"stopped"}"#] {
            var threw = false
            do { _ = try await UniService.control(ScriptedUni([answer])).test("cpu", 4) } catch { threw = true }
            TestKit.expect(threw, answer)
        }

        let end = ScriptedUni([#"{"ok":true,"loaded":true,"test":"running"}"#, #"{"ok":true,"loaded":true,"test":"cancelled"}"#,
                               #"{"ok":true,"loaded":false,"test":"cancelled"}"#])
        await UniService.control(end, poll: .milliseconds(1)).endServers()
        TestKit.expectEqual(end.asked, [#"{"op":"cancel"}"#, #"{"op":"unload"}"#, #"{"op":"status"}"#])
        await UniService.control(ScriptedUni([])).endServers()  // nobody answers: it returns
    }

    TestKit.test("advanced service: the fake backend and the message numbers") {
        TestKit.expectEqual(ControlRequestKind.uni.requestType, .uniRequest)
        TestKit.expectEqual(ControlRequestKind.uni.responseType, .uniResult)
        TestKit.expectEqual(ControlMessageType.uniRequest.rawValue, 104)
        TestKit.expectEqual(ControlMessageType.memoryRequest.rawValue, 16)
        TestKit.expectEqual(try? await UniService.control(FakeBackend()).test("metal", 4), UniTrial(works: true, deviceMs: 180, cpuMs: 620))
        TestKit.expectEqual(try? await UniService.control(FakeBackend()).test("cpu", 4), UniTrial(works: true, deviceMs: 0, cpuMs: 620))
    }

    // MARK: The views

    TestKit.test("advanced views: the parts are wired to the controller") {
        let views = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/AdvancedViews.swift")
        for part in ["advanced.turn(on)", "advanced.press()", "advanced.askRemove()", "advanced.importPackage($0)", "advanced.setDevice($0)",
                     "advanced.setThreads($0)", "advanced.setIdleSeconds($0)", "advanced.turn(function, $0)", "OfflinePackagesLink()",
                     "licenses", "SwitchKeysCard(page: .playground)", ".disabled(!advanced.canPress)", ".disabled(!advanced.canSwitch(function))",
                     "input.flag(\"methods.mixed.space\")", ".disabled(!input.enabled(\"methods.mixed.expand_on_down\"))"] {
            TestKit.expect(views.contains(part), part)
        }
        let page = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/PlaygroundPage.swift")
        for part in ["AdvancedModelCard()", "AdvancedPlaceView(place: place)", "AdvancedAlerts()", "MemoryDialogs()", "advanced.reveal(",
                     "advanced.refresh()"] {
            TestKit.expect(page.contains(part), part)
        }
        TestKit.expect(readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/InputPanels.swift").contains("MixedLanguageRow()"))
    }
}

/// The files a store fetched.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    func add(_ name: String) { lock.withLock { list.append(name) } }
    var names: [String] { lock.withLock { list } }
}

/// Answers kUniRequest from a list; then nobody answers.
private final class ScriptedUni: ControlRequester, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String]
    private var requests: [String] = []
    init(_ answers: [String]) { self.answers = answers }
    var asked: [String] { lock.withLock { requests } }

    func requestJSON(_ kind: ControlRequestKind, _ value: JSONValue, timeout: TimeInterval?) async throws -> JSONValue {
        try lock.withLock {
            guard kind == .uni, !answers.isEmpty else { throw SettingsError.serverUnavailable }
            requests.append(value.serialized())
            return try JSONValue.parse(Data(answers.removeFirst().utf8))
        }
    }
}
