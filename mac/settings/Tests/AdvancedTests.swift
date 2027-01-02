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
    /// Before each file's name: the 1.7B's files are published beside the 0.5B's.
    var tag: String

    init(version: UInt32 = 1, loras: [String] = UniManifest.knownLoras, seed: UInt64 = 5, baseSeed: UInt64 = 5, size: Int = 4000,
         tag: String = "") {
        self.version = version
        self.loras = loras
        self.tag = tag
        files = [(tag + "base-Q8_0.gguf", testBytes(size, seed: baseSeed))]
        files += loras.enumerated().map { (tag + "lora-\($1)-q8_0.gguf", testBytes(500 + $0, seed: seed &+ UInt64($0) + 1)) }
        files += [("LICENSE-Qwen.txt", Data("Apache 2.0".utf8))]
    }

    func file(_ name: String) -> Data { files.first { $0.0 == name }!.1 }
    func lora(_ id: String) -> Data { file(tag + "lora-\(id)-q8_0.gguf") }

    func manifest(minApp: String = "1.7.0", base: String = "1") -> Data {
        func item(_ name: String, _ more: String = "") -> String {
            String(fileEntry(packFile(name, file(name))).dropLast()) + more + "}"
        }
        let parts = loras.map { item(tag + "lora-\($0)-q8_0.gguf", #","id":"\#($0)","base":"\#(base)","can":["wubi"]"#) }
        return Data((#"{"version":\#(version),"min_app":"\#(minApp)","#
            + #""base":\#(item(tag + "base-Q8_0.gguf", #","version":"1""#)),"loras":[\#(parts.joined(separator: ","))],"#
            + #""licenses":[\#(item("LICENSE-Qwen.txt"))]}"#).utf8)
    }
    var parsed: UniManifest { PackManifests.uni(manifest())! }
}

/// What the store asks of the input method, counted.
private final class ServerCalls: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var trials: [UniTestRequest] = []
    private var result: Result<UniTrial, Error> = .success(UniTrial(works: true, deviceMs: 180, cpuMs: 620))
    var onEnd: (@Sendable () -> Void)?

    var ended: Int { lock.withLock { count } }
    var tested: [(String, Int)] { lock.withLock { trials.map { ($0.device, $0.threads) } } }
    var requests: [UniTestRequest] { lock.withLock { trials } }
    func answer(_ next: Result<UniTrial, Error>) { lock.withLock { result = next } }
    func end() {
        lock.withLock { count += 1 }
        onEnd?()
    }
    var service: UniService {
        UniService(endServers: { self.end() }, test: { request in
            try self.lock.withLock {
                self.trials.append(request)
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
    let models: ModelsController
    let advanced: AdvancedController
    var model: ConfigModel { settings.model }

    init(_ published: UniRelease? = UniRelease(), config: [String: JSONValue] = [:], available: Bool = true,
         plugins: [FakePlugin] = [], load: Bool = true) async {
        var document = ConfigSchema.defaultDocument()
        for (key, value) in config { document = document.setting(ConfigKey(key).path, to: value) }
        settings = await Fixture.make(load: load, initial: document)
        await settings.backend.setPlugins(plugins)
        packs = PackController(folder: data, application: PackApplication(), appVersion: "1.7.4", trust: release.trust)
        packs.downloader = release.downloader()
        input = InputController(model: settings.model, availability: nil)
        advanced = AdvancedController(model: settings.model, packs: packs, input: input, service: calls.service,
                                      available: available, appVersion: "1.7.4", trust: release.trust, processors: 8)
        models = ModelsController(model: settings.model, packs: packs,
                                  voice: VoiceController(model: settings.model, packs: packs, available: true),
                                  hasTranslator: true, requester: settings.backend, locator: data, pollInterval: .milliseconds(1))
        advanced.follow(models)
        if let published { publish(published) }
        await advanced.refresh()
        await models.refresh()
    }

    /// Chooses the model of a function ("" the downloaded one) and waits for the consent.
    func choose(_ function: AdvancedFunction, _ value: String) async {
        advanced.chooseModel(function, value)
        await models.work?.value
        await settings.settle()
    }

    deinit { release.server.stop() }

    func publish(_ next: UniRelease, minApp: String = "1.7.0", kind: UniModelKind = .small) {
        release.publish(next.manifest(minApp: minApp), at: "advanced/" + kind.manifestName)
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
    let mine = FakePlugin(id: "mine", name: "Mine", version: "1.0", declares: ["rank", "next", "convert", "correct", "remember"])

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

    TestKit.test("advanced: the disk space in the model row is the files' and the guide's, as the Finder counts") {
        // The base, the five LoRAs and the license of the manifests of 1.9.5.
        let files: [UniModelKind: Int] = [.small: 676_580_704 + 5 * 37_415_456 + 11_544, .large: 1_472_675_168 + 5 * 74_115_360 + 11_343]
        for kind in UniModelKind.allCases {
            TestKit.expectEqual(kind.diskGB, String(format: "%.1f", Double(files[kind] ?? 0) / 1_000_000_000), kind.rawValue)
        }
        let guide = readText(TestKit.repositoryRoot + "/docs/settings-guide.md")
        TestKit.expect(guide.contains("0.5B 约占 \(UniModelKind.small.diskGB) GB 磁盘，1.7B 约 \(UniModelKind.large.diskGB) GB"), "the guide says another size")
        for language in ["zh-CN", "zh-TW", "en-US"] {
            let strings = UIStrings.load(language: language, from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
            let row = strings.format("playground.uni.model_desc", UniModelKind.allCases.map(\.diskGB))
            TestKit.expect(row.contains("0.9 GB") && row.contains("1.8 GB"), "\(language): \(row)")
        }
    }

    // MARK: The page's rules

    TestKit.test("advanced: the main switch only chooses the device; the first function brings the model and tries it") {
        let f = await AdvancedFixture()
        TestKit.expect(!f.advanced.switchedOn && f.advanced.canSwitch && f.advanced.button == .download)
        TestKit.expectEqual(f.advanced.status, .joined([.key("learning.status_absent_size", args: ["681"])], separator: " · "))
        TestKit.expect(!f.advanced.canSwitch(.mixed) && !f.advanced.canSwitch(.memory), "nothing while it is off")
        f.advanced.turn(true)
        TestKit.expect(f.advanced.switchedOn && f.advanced.busy == .none && !f.packs.isBusy, "nothing is downloaded")
        TestKit.expectEqual(f.model.string("playground.uni.device"), "metal")
        TestKit.expect(!f.input.mixedReady)
        // 记忆 needs no model.
        f.advanced.turn(.memory, true)
        TestKit.expect(f.advanced.isOn(.memory) && f.advanced.busy == .none)
        TestKit.expectEqual(f.advanced.hint(.memory), nil)
        TestKit.expectEqual(f.advanced.hint(.mixed)?.text, .key("learning.status_absent_size", args: ["681"]))
        f.advanced.turn(.mixed, true)
        TestKit.expect(f.advanced.isOn(.mixed) && f.advanced.busy.isDownloading && f.packs.isBusy, "on while it downloads")
        TestKit.expectEqual(f.advanced.button, .cancel)
        TestKit.expect(!f.advanced.canSwitch(.correct), "another function waits for the download")
        await f.idle()
        TestKit.expect(f.advanced.isOn(.mixed) && f.input.mixedReady && !f.packs.isBusy)
        TestKit.expectEqual(f.advanced.installed?.loras.map(\.id), ["compose"])
        TestKit.expectEqual(f.calls.tested.map(\.0), ["metal"])
        TestKit.expectEqual(f.calls.tested.map(\.1), [4])
        TestKit.expectEqual(f.advanced.deviceHint?.text, .key("playground.uni.speed", args: ["180", "620"]))
        TestKit.expectEqual(f.advanced.deviceHint?.warns, false)
        TestKit.expect(!f.release.server.requests.contains { $0.path.contains("runtime") })
        // Off keeps the files and the choices; on again tests nothing.
        f.advanced.turn(false)
        TestKit.expect(!f.advanced.switchedOn && !f.advanced.isOn(.mixed) && !f.input.mixedReady && f.advanced.installed != nil)
        f.advanced.turn(true)
        TestKit.expect(f.advanced.isOn(.mixed) && f.input.mixedReady)
        TestKit.expectEqual(f.calls.tested.count, 1)
    }

    TestKit.test("advanced: the first download is the base with the function's own LoRA; without 混输's no speed is said") {
        let f = await AdvancedFixture(config: ["playground.uni.enable": .bool(true)])
        f.calls.answer(.success(UniTrial(works: true, deviceMs: 1, cpuMs: 1)))  // it starts (ZYBUni.mm)
        f.advanced.turn(.correct, true)
        await f.idle()
        TestKit.expectEqual(f.advanced.installed?.loras.map(\.id), ["correct"])
        TestKit.expect(f.advanced.isOn(.correct) && !f.input.mixedReady)
        TestKit.expect(f.calls.tested.count == 1 && f.advanced.deviceHint == nil && f.advanced.speedMs == 0)
        TestKit.expectEqual(f.advanced.hint(.mixed)?.text, .key("learning.status_absent_size", args: ["37"]))
        f.calls.answer(.success(UniTrial(works: true, deviceMs: 180, cpuMs: 620)))
        f.advanced.turn(.mixed, true)
        await f.idle()
        TestKit.expect(f.calls.tested.count == 2 && f.advanced.speedMs == 180, "timed once its LoRA is there")
    }

    TestKit.test("advanced: downloading with the button turns nothing on, and brings what the switched functions need") {
        // Since Windows 1.9.5 a function keeps its switch without its files (web_api_uni.cc): the button
        // fetches the LoRAs of the ones that are on.
        let f = await AdvancedFixture(config: ["playground.uni.choice.enable": .bool(true)])
        f.advanced.press()
        await f.idle()
        TestKit.expect(f.advanced.installed != nil && !f.bool(AdvancedKeys.enable))
        TestKit.expect(f.bool(AdvancedKeys.choice) && f.advanced.installed?.has("choice") == true, "kept, with its LoRA")
        TestKit.expectEqual(f.calls.tested.count, 1, "it is tried all the same")
    }

    TestKit.test("advanced: two models, each with its own files, for all functions (Windows 1.9.5)") {
        let large = UniRelease(version: 3, seed: 50, baseSeed: 60, size: 6000, tag: "big-")
        let f = await AdvancedFixture(config: ["playground.uni.enable": .bool(true)])
        f.publish(large, kind: .large)
        TestKit.expectEqual(f.advanced.kind, .small)
        f.advanced.turn(.correct, true)
        await f.idle()
        TestKit.expect(f.advanced.isOn(.correct) && f.advanced.installed?.version == 1)
        // The other model: the switch stays, and says that its files are to come.
        f.advanced.choose(.large)
        await f.settings.settle()
        TestKit.expectEqual(f.model.string("playground.uni.model"), "1.7b")
        TestKit.expect(f.advanced.kind == .large && f.advanced.installed == nil && f.advanced.button == .download)
        TestKit.expect(f.advanced.isOn(.correct) && f.advanced.hint(.correct)?.warns == true)
        TestKit.expect(f.advanced.status.resolve(chineseStrings()).contains(String(UniModelKind.large.firstDownloadMB + UniModelKind.large.loraMB)),
                       "混输's LoRA and the missing one: \(f.status)")
        let patches = await f.settings.patches().count
        f.advanced.press()
        await f.idle()
        TestKit.expect(f.advanced.installed?.version == 3 && f.advanced.installed?.has("correct") == true, "\(String(describing: f.advanced.installed))")
        TestKit.expect(f.advanced.hint(.correct)?.warns != true)
        let data = f.data.current
        TestKit.expect(PackFiles.isDirectory(data.appendingPathComponent("uni")) && PackFiles.isDirectory(data.appendingPathComponent("uni-1.7b")))
        TestKit.expectEqual(f.calls.requests.last?.kind, .large)
        TestKit.expectEqual(f.calls.requests.last?.contextTokens, 6144)
        // The input method is told to look again (the empty patch).
        await f.settings.settle()
        let after = await f.settings.patches()
        TestKit.expect(after.dropFirst(patches).contains("{}"), "\(after)")
        // Removing one leaves the other, and the functions: the other can still do them.
        f.advanced.askRemove()
        TestKit.expect(f.advanced.question?.text.resolve(chineseStrings()).contains("1.7B") == true)
        f.advanced.answer(true)
        await f.idle()
        TestKit.expect(f.advanced.installed == nil && f.advanced.isOn(.correct))
        TestKit.expect(!PackFiles.isDirectory(data.appendingPathComponent("uni-1.7b")) && PackFiles.isDirectory(data.appendingPathComponent("uni")))
        f.advanced.choose(.small)
        await f.idle()
        TestKit.expect(f.advanced.installed?.version == 1 && f.advanced.hint(.correct)?.warns != true)
        // The last one takes the functions with it.
        f.advanced.askRemove()
        f.advanced.answer(true)
        await f.idle()
        TestKit.expect(!f.advanced.isOn(.correct))
        TestKit.expectEqual([UniModelKind.small, .large].map(\.manifestName), ["advanced-mac.json", "advanced-mac-1.7b.json"])
        TestKit.expectEqual([UniModelKind.small, .large].map(\.mirrorFolder), ["advanced-mac", "advanced-mac-1.7b"])
        for wrong in ["", "3b"] { TestKit.expectEqual(UniModelKind.named(wrong), .small, "as the engine reads it") }
    }

    TestKit.test("advanced: 混输 is on only while 高级模型 is, and has a row of its own key (Windows 1.9.6)") {
        let f = await AdvancedFixture(config: ["playground.uni.enable": .bool(true)])
        TestKit.expect(!f.input.mixedOn)
        f.advanced.turn(.mixed, true)
        await f.idle()
        TestKit.expect(f.input.mixedOn)
        f.advanced.turn(false)
        TestKit.expect(!f.input.mixedOn, "not while 高级模型 is off")
        for (language, badge) in [("zh-CN", "中"), ("zh-TW", "中"), ("en-US", "中")] {
            let strings = UIStrings.load(language: language, from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
            TestKit.expectEqual(strings(InputNames.badge(.mixed)), badge, language)
        }
        // A plugin serves it only while it is on this Mac.
        let gone = await AdvancedFixture(config: ["playground.uni.enable": .bool(true), "plugins.enable": .bool(true), "plugins.convert": .string("mine")], plugins: [mine])
        TestKit.expect(gone.input.mixedReady)
        await gone.settings.backend.setPlugins([])
        await gone.models.refresh()
        TestKit.expect(!gone.input.mixedReady, "the plugin is gone and there is no model")
        // No chip and no line of the list: the row under the language key, while it is ticked.
        let views = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/InputPanels.swift")
        TestKit.expect(views.contains("if input.mixedTicked { mixedKeyRow(") && !views.contains("MixedLanguageRow"))
    }

    TestKit.test("advanced: a function without its LoRA fetches it; the others only switch") {
        let f = await AdvancedFixture()
        await f.install()
        f.advanced.turn(true)
        TestKit.expectEqual(f.advanced.hint(.correct)?.text, .key("learning.status_absent_size", args: ["37"]))
        TestKit.expect(!f.advanced.isOn(.correct) && f.advanced.canSwitch(.correct))
        f.advanced.turn(.correct, true)
        TestKit.expect(f.advanced.isOn(.correct) && f.advanced.busy.isDownloading)
        TestKit.expect(!f.advanced.canSwitch(.predict), "another function waits for the download")
        await f.idle()
        TestKit.expect(f.advanced.isOn(.correct) && f.advanced.installed?.has("correct") == true)
        TestKit.expectEqual(f.calls.tested.count, 0, "one more LoRA alone is not timed")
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

    TestKit.test("advanced: a device that does not work turns its functions off and says so; the processor is never chosen") {
        let f = await AdvancedFixture(config: ["playground.uni.enable": .bool(true), "playground.uni.memory.enable": .bool(true)])
        await f.install(loras: ["compose", "correct"])
        f.advanced.turn(.correct, true)
        TestKit.expect(f.advanced.busy == .none && f.calls.tested.isEmpty)
        f.calls.answer(.success(UniTrial()))
        f.advanced.setThreads(2)
        TestKit.expectEqual(f.advanced.deviceHint?.text.key, "playground.uni.testing")
        await f.idle()
        TestKit.expect(f.advanced.switchedOn && f.bool(AdvancedKeys.memory), "what needs no model stays")
        TestKit.expect(!f.bool(AdvancedKeys.correct))
        TestKit.expectEqual(f.advanced.deviceHint, .init(text: .key("playground.uni.device_failed"), warns: true))
        TestKit.expectEqual(f.advanced.device, "metal")
        // The function again: another try.
        f.advanced.turn(.correct, true)
        TestKit.expect(f.advanced.busy == .testing)
        await f.idle()
        TestKit.expect(!f.bool(AdvancedKeys.correct) && f.calls.tested.count == 2)
        f.calls.answer(.success(UniTrial(works: true, deviceMs: 0, cpuMs: 700)))
        f.advanced.setDevice("cpu")
        await f.idle()
        TestKit.expectEqual(f.advanced.deviceHint?.text, .key("playground.uni.speed_cpu", args: ["700"]))
        f.advanced.turn(.correct, true)
        TestKit.expect(f.advanced.busy == .none && f.advanced.isOn(.correct), "it works there")
        f.calls.answer(.success(UniTrial(works: true, deviceMs: 900, cpuMs: 700)))
        f.advanced.setDevice("metal")
        await f.idle()
        TestKit.expectEqual(f.advanced.deviceHint, .init(text: .key("playground.uni.speed_slower", args: ["900", "700"]), warns: true))
        // An input method that does not answer fails nothing.
        f.calls.answer(.failure(SettingsError.serverUnavailable))
        f.advanced.setThreads(3)
        await f.idle()
        TestKit.expect(f.advanced.isOn(.correct))
        TestKit.expectEqual(f.advanced.deviceHint?.text.key, "mac.uni.not_tested")
        TestKit.expectEqual(f.calls.tested.last?.1, 3)
    }

    /// A release whose base comes slowly, and a wait until some of it is there.
    @MainActor func slow(_ f: AdvancedFixture, _ size: Int) async -> UniRelease {
        let big = UniRelease(size: size)
        f.publish(big)
        f.release.server.put("advanced/base-Q8_0.gguf", ServedFile(body: big.file("base-Q8_0.gguf"), trickle: 20_000))
        return big
    }
    @MainActor func moving(_ f: AdvancedFixture) async -> Bool {
        await eventually { if case let .downloading(done, _) = f.advanced.busy { return done > 40_000 } else { return false } }
    }

    TestKit.test("advanced: Cancel turns off the function that asked for the download, and it goes on from there later") {
        let f = await AdvancedFixture(nil, config: ["playground.uni.enable": .bool(true)])
        let big = await slow(f, 400_000)
        f.advanced.turn(.mixed, true)
        let started = await moving(f)
        TestKit.expect(started, "progress is reported")
        f.advanced.press()
        TestKit.expect(!f.model.stringList("languages.cycle").contains("mixed"))
        await f.idle()
        TestKit.expect(f.advanced.installed == nil && f.advanced.switchedOn, "the main switch stays")
        TestKit.expectEqual(f.advanced.note?.key, "learning.cancelled")
        TestKit.expect(f.advanced.hasLeftovers && f.advanced.showsRemove, "what came can be removed")
        f.release.server.put("advanced/base-Q8_0.gguf", big.file("base-Q8_0.gguf"))
        f.release.server.forgetRequests()
        f.advanced.press()
        await f.idle()
        TestKit.expect(f.advanced.installed != nil && !f.advanced.isOn(.mixed))
        TestKit.expect(f.release.server.requests("advanced/base-Q8_0.gguf").contains { $0.headers["range"] != nil }, "resumed")
    }

    TestKit.test("advanced: off and on again during the download goes on with it") {
        for main in [false, true] {
            let f = await AdvancedFixture(nil, config: ["playground.uni.enable": .bool(true)])
            _ = await slow(f, 300_000)
            f.advanced.turn(.correct, true)
            _ = await moving(f)
            if main { f.advanced.turn(false) } else { f.advanced.turn(.correct, false) }
            TestKit.expect(!f.advanced.isOn(.correct))
            if main { f.advanced.turn(true) } else { f.advanced.turn(.correct, true) }
            await f.idle()
            TestKit.expect(f.advanced.isOn(.correct) && f.advanced.installed != nil, "\(main) \(String(describing: f.advanced.note))")
        }
    }

    TestKit.test("advanced: switching off cancels the download of a function, not the button's") {
        let f = await AdvancedFixture(nil, config: ["playground.uni.enable": .bool(true)])
        _ = await slow(f, 200_000)
        f.advanced.turn(.correct, true)
        _ = await moving(f)
        f.advanced.turn(false)
        await f.idle()
        TestKit.expect(f.advanced.installed == nil && !f.bool(AdvancedKeys.correct))
        f.advanced.turn(true)
        f.advanced.press()
        f.advanced.turn(false)
        await f.idle()
        TestKit.expect(f.advanced.installed != nil && !f.advanced.switchedOn, "\(String(describing: f.advanced.note))")
    }

    TestKit.test("advanced: a failed download says why and turns off only the function that asked") {
        let f = await AdvancedFixture(nil, config: ["playground.uni.enable": .bool(true), "playground.uni.memory.enable": .bool(true)])
        f.advanced.turn(.mixed, true)
        await f.idle()
        TestKit.expect(!f.model.stringList("languages.cycle").contains("mixed"))
        TestKit.expect(f.advanced.switchedOn && f.bool(AdvancedKeys.memory))
        TestKit.expectEqual(f.advanced.note?.key, "learning.failed_network")
        f.publish(uni, minApp: "9.0.0")
        f.advanced.turn(.mixed, true)
        await f.idle()
        TestKit.expectEqual(f.advanced.note, .key("playground.uni.needs_app", args: ["9.0.0"]))
        await f.install()
        f.advanced.turn(.mixed, true)
        f.advanced.turn(.correct, true)
        await f.idle()
        TestKit.expect(!f.bool(AdvancedKeys.correct) && f.advanced.isOn(.mixed))
    }

    TestKit.test("advanced: check, update and remove") {
        let f = await AdvancedFixture()
        await f.install(loras: ["compose", "correct"])
        f.advanced.turn(true)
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
        TestKit.expect(f.advanced.installed == nil && f.advanced.switchedOn && !f.input.mixedReady)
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

    TestKit.test("advanced: a backup from a computer with more keeps the switches, and says what has no files") {
        // Windows 1.9.5 (web_api_uni.cc): the switches of the backup stay; the row says what to download.
        let f = await AdvancedFixture(config: ["playground.uni.enable": .bool(true), "playground.uni.correct.enable": .bool(true),
                                               "playground.uni.memory.enable": .bool(true), "playground.uni.memory.model_access": .string("add")])
        await f.install()
        await f.advanced.imported()
        TestKit.expect(f.bool(AdvancedKeys.enable) && f.bool(AdvancedKeys.memory), "what is there stays")
        TestKit.expect(f.bool(AdvancedKeys.correct) && f.advanced.isOn(.correct) && !f.advanced.hasLora(.correct))
        TestKit.expectEqual(f.advanced.hint(.correct)?.warns, true)
        TestKit.expectEqual(f.model.string("playground.uni.memory.model_access"), "add")
        try? FileManager.default.removeItem(at: f.data.current.appendingPathComponent("uni"))
        await f.advanced.imported()
        TestKit.expect(f.bool(AdvancedKeys.enable) && f.bool(AdvancedKeys.memory), "neither needs files")
    }

    TestKit.test("advanced: a graphics card of another computer becomes this one's in the file") {
        let f = await AdvancedFixture(config: ["playground.uni.enable": .bool(true), "playground.uni.device": .string("NVIDIA GeForce RTX 4060")])
        TestKit.expectEqual(f.model.string("playground.uni.device"), "metal")
        let off = await AdvancedFixture(config: ["playground.uni.device": .string("NVIDIA GeForce RTX 4060")])
        TestKit.expectEqual(off.model.string("playground.uni.device"), "NVIDIA GeForce RTX 4060", "nothing is written while it is off")
        await f.install()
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

    TestKit.test("advanced: without the program in the application nothing can be downloaded; plugins and 记忆 still work") {
        let f = await AdvancedFixture(available: false, plugins: [mine])
        TestKit.expect(!f.advanced.canPress && !f.advanced.canImport)
        f.advanced.turn(true)
        TestKit.expect(f.advanced.switchedOn && !f.advanced.canSwitch(.mixed) && f.advanced.canSwitch(.memory))
        f.advanced.turn(.mixed, true)
        TestKit.expect(f.advanced.busy == .none && !f.advanced.isOn(.mixed))
        await f.choose(.mixed, "mine")
        TestKit.expect(f.advanced.isOn(.mixed) && f.advanced.canSwitch(.mixed))
        await f.install()
        TestKit.expect(f.advanced.showsRemove && f.advanced.canRemove, "what is there can go")
    }

    // MARK: Functions with a plugin (Windows 1.9.4)

    TestKit.test("advanced: a plugin serves a function without any download, and the page no longer says all stays here") {
        let f = await AdvancedFixture(config: ["laya.rank": .bool(true)], plugins: [mine])
        TestKit.expect(!f.advanced.canChooseModel(.correct), "nothing while it is off")
        await f.choose(.correct, "mine")
        TestKit.expect(!f.advanced.isOwn(.correct))
        f.advanced.turn(true)
        TestKit.expectEqual(f.advanced.descriptionKey, "playground.uni.desc")
        for function in [AdvancedFunction.mixed, .correct, .choice] {
            await f.choose(function, "mine")
            TestKit.expect(f.advanced.isOwn(function) && f.advanced.isOn(function), "\(function): switched on with the choice")
            TestKit.expectEqual(f.advanced.hint(function), nil, "\(function): no size, no advice")
        }
        TestKit.expectEqual(f.advanced.descriptionKey, "playground.uni.desc_own")
        TestKit.expect(f.input.mixedReady && f.advanced.busy == .none && f.release.server.requests.isEmpty && f.calls.tested.isEmpty)
        f.advanced.turn(.correct, false)
        TestKit.expectEqual(f.advanced.descriptionKey, "playground.uni.desc_own", "said while it is chosen")
        f.advanced.turn(.correct, true)
        TestKit.expect(f.advanced.isOn(.correct) && f.advanced.busy == .none)
        // Back to the downloaded model: on only with its files.
        await f.install(loras: ["compose"])
        await f.choose(.mixed, "")
        await f.choose(.correct, "")
        TestKit.expect(f.advanced.isOn(.mixed) && f.input.mixedReady)
        TestKit.expect(!f.bool(AdvancedKeys.correct))
        TestKit.expect(!f.model.bool("plugins.enable") || f.advanced.isOwn(.choice))
    }

    // uni::mixed_ready is asked of the settings as they are when the page is drawn.
    TestKit.test("advanced: 混输's place follows settings that load or change after the files were read") {
        let served: [String: JSONValue] = ["playground.uni.enable": .bool(true), "plugins.enable": .bool(true),
                                           "plugins.convert": .string("mine")]
        // The window reads the settings and the files at the same time: here the files come first.
        let f = await AdvancedFixture(config: served, plugins: [mine], load: false)
        TestKit.expect(f.advanced.ready && !f.input.mixedReady, "no settings yet")
        await f.model.load()
        TestKit.expect(f.advanced.isOwn(.mixed) && f.input.mixedReady, "a plugin serves it")
        // Changed elsewhere, with the window open and nothing read again.
        let start = f.model.document
        @MainActor func change(_ key: ConfigKey, _ value: JSONValue) {
            f.model.receive(external: f.model.document.setting(key.path, to: value))
        }
        change(ConfigKey("plugins.convert"), .string(""))
        TestKit.expect(!f.input.mixedReady, "nothing serves it any more")
        f.model.receive(external: start.setting(AdvancedKeys.enable.path, to: .bool(false)))
        TestKit.expect(!f.input.mixedReady, "高级模型 is off")
        change(AdvancedKeys.enable, .bool(true))
        TestKit.expect(f.input.mixedReady, "and on again")

        // With the downloaded model.
        let own = await AdvancedFixture(config: ["playground.uni.enable": .bool(true)], load: false)
        await own.install()
        TestKit.expect(!own.input.mixedReady)
        await own.model.load()
        TestKit.expect(own.input.mixedReady)
        own.model.receive(external: own.model.document.setting(AdvancedKeys.enable.path, to: .bool(false)))
        TestKit.expect(!own.input.mixedReady)
    }

    TestKit.test("advanced: a no chooses nothing; a function behind another switch is not switched on") {
        let f = await AdvancedFixture(config: ["playground.uni.enable": .bool(true), "laya.rank": .bool(false),
                                               "laya.next_words": .bool(false)], plugins: [mine])
        await f.settings.backend.changePlugins { $0.refuses = true }
        await f.choose(.correct, "mine")
        TestKit.expect(!f.advanced.isOwn(.correct) && !f.bool(AdvancedKeys.correct))
        await f.settings.backend.changePlugins { $0.refuses = false }
        for function in [AdvancedFunction.choice, .predict, .modelAccess] {
            await f.choose(function, "mine")
            TestKit.expect(f.advanced.isOwn(function) && !f.advanced.isOn(function), "\(function)")
            TestKit.expectEqual(f.advanced.hint(function)?.text.key, "playground.uni.needs_switch", "\(function)")
        }
        TestKit.expect(!f.bool(AdvancedKeys.choice) && !f.bool(AdvancedKeys.predict))
        TestKit.expectEqual(f.advanced.modelAccess, "read")
        // 自动记忆: from read to add, and what it could do stays.
        f.advanced.turn(.memory, true)
        await f.choose(.modelAccess, "")
        await f.choose(.modelAccess, "mine")
        TestKit.expectEqual(f.advanced.modelAccess, "add")
        f.advanced.setModelAccess("edit")
        await f.choose(.modelAccess, "")
        TestKit.expectEqual(f.advanced.modelAccess, "read", "its LoRA is not there")
    }

    TestKit.test("advanced: removal, a failed device and a backup leave the functions with a plugin alone") {
        let f = await AdvancedFixture(config: ["playground.uni.enable": .bool(true)], plugins: [mine])
        await f.install(loras: ["compose", "correct"])
        await f.choose(.correct, "mine")
        f.advanced.turn(.mixed, true)
        f.calls.answer(.success(UniTrial()))
        f.advanced.setThreads(2)
        await f.idle()
        TestKit.expect(f.advanced.isOn(.correct) && !f.advanced.isOn(.mixed))
        f.advanced.askRemove()
        f.advanced.answer(true)
        await f.idle()
        await f.advanced.imported()
        TestKit.expect(f.advanced.installed == nil && f.advanced.isOn(.correct) && f.advanced.switchedOn)
        // The plugin is deleted on the Models page: without files the function is off.
        f.models.select("mine")
        f.models.askDelete()
        await f.models.answerDelete(true)?.value
        TestKit.expect(!f.advanced.isOwn(.correct) && !f.bool(AdvancedKeys.correct))
        TestKit.expectEqual(f.advanced.descriptionKey, "playground.uni.desc")
    }

    TestKit.test("advanced: what is wrong with a function's plugin stands beside it, unless another switch is needed") {
        let f = await AdvancedFixture(config: ["playground.uni.enable": .bool(true), "laya.rank": .bool(true)], plugins: [mine])
        await f.choose(.choice, "mine")
        await f.settings.backend.changePlugins {
            $0.states = ["mine": .object(["state": .string("running"), "trouble": .object(["advanced_rank": .string("quota")])])]
        }
        await f.models.refresh()
        TestKit.expectEqual(f.advanced.hint(.choice), .init(text: .key("plugins.error_quota"), warns: true))
        f.model.set("laya.rank", .bool(false))
        TestKit.expectEqual(f.advanced.hint(.choice)?.text.key, "playground.uni.needs_switch")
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
        let trial = try? await service.test(UniTestRequest(kind: .small, device: "metal", threads: 6))
        TestKit.expectEqual(trial, UniTrial(works: true, deviceMs: 150, cpuMs: 640))
        TestKit.expectEqual(fake.asked, [#"{"device":"metal","large":false,"op":"test","threads":6}"#, #"{"large":false,"op":"status"}"#,
                                         #"{"large":false,"op":"status"}"#])
        let large = ScriptedUni([#"{"ok":true,"loaded":false,"test":"running","device":"cpu","device_ms":0,"cpu_ms":0}"#,
                                 #"{"ok":true,"loaded":false,"test":"done","device":"cpu","device_ms":0,"cpu_ms":849}"#])
        _ = try? await UniService.control(large, poll: .milliseconds(1))
            .test(UniTestRequest(kind: .large, device: "cpu", threads: 4, contextTokens: 5000))
        TestKit.expectEqual(large.asked, [#"{"context_tokens":5000,"device":"cpu","large":true,"op":"test","threads":4}"#,
                                          #"{"large":true,"op":"status"}"#])

        let failed = ScriptedUni([#"{"ok":true,"loaded":false,"test":"failed","device":"metal","device_ms":0,"cpu_ms":0}"#])
        TestKit.expectEqual(try? await UniService.control(failed).test(UniTestRequest(kind: .small, device: "metal", threads: 4)), UniTrial())
        let none = ScriptedUni([#"{"ok":false,"error":"not_installed"}"#])
        TestKit.expectEqual(try? await UniService.control(none).test(UniTestRequest(kind: .small, device: "metal", threads: 4)), UniTrial())
        let busy = ScriptedUni([#"{"ok":false,"error":"busy"}"#, #"{"ok":true,"loaded":false,"test":"done","device":"cpu","device_ms":0,"cpu_ms":7}"#])
        TestKit.expectEqual(try? await UniService.control(busy, poll: .milliseconds(1)).test(UniTestRequest(kind: .small, device: "cpu", threads: 4)), UniTrial(works: true, cpuMs: 7))
        for answer in [#"{"ok":true,"loaded":false,"test":"cancelled"}"#, #"{}"#, #"{"ok":false,"error":"stopped"}"#] {
            var threw = false
            do { _ = try await UniService.control(ScriptedUni([answer])).test(UniTestRequest(kind: .small, device: "cpu", threads: 4)) } catch { threw = true }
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
        TestKit.expectEqual(try? await UniService.control(FakeBackend()).test(UniTestRequest(kind: .small, device: "metal", threads: 4)), UniTrial(works: true, deviceMs: 180, cpuMs: 620))
        TestKit.expectEqual(try? await UniService.control(FakeBackend()).test(UniTestRequest(kind: .small, device: "cpu", threads: 4)), UniTrial(works: true, deviceMs: 0, cpuMs: 620))
    }

    // MARK: The views

    TestKit.test("advanced views: the parts are wired to the controller") {
        let views = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/AdvancedViews.swift")
        for part in ["advanced.turn(on)", "advanced.press()", "advanced.askRemove()", "advanced.importPackage($0)", "advanced.setDevice($0)",
                     "advanced.setThreads($0)", "advanced.setIdleSeconds($0)", "advanced.turn(function, $0)", "OfflinePackagesLink()",
                     "licenses", "SwitchKeysCard(page: .playground)", ".disabled(!advanced.canPress)", ".disabled(!advanced.canSwitch(function))",
                     "OwnModelRow(function: .mixed)", "OwnModelRow(function: .correct)", "OwnModelRow(function: .choice)",
                     "OwnModelRow(function: .predict)", "advanced.chooseModel(function, $0)", ".disabled(!advanced.canChooseModel(function))",
                     "ContextMenu(role: role)", "text.tr(advanced.descriptionKey)",
                     "input.flag(\"methods.mixed.space\")", ".disabled(!input.enabled(\"methods.mixed.expand_on_down\"))"] {
            TestKit.expect(views.contains(part), part)
        }
        let page = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/PlaygroundPage.swift")
        for part in ["AdvancedModelCard()", "AdvancedPlaceView(place: place)", "AdvancedAlerts()", "MemoryDialogs()", "advanced.reveal(",
                     "advanced.refresh()", "models.refresh()", "ModelsDialogs()"] {
            TestKit.expect(page.contains(part), part)
        }
        TestKit.expect(!views.contains("text.tr(\"playground.uni.desc\")"), "it would be wrong with a plugin")
        TestKit.expect(readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/MemoryViews.swift").contains("OwnModelRow(function: .modelAccess)"))
        TestKit.expect(readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/InputPanels.swift").contains("mixedKeyRow("))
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
