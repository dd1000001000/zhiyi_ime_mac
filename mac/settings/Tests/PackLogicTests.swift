// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the learning and voice pages do (PackLogic.swift), against a server on 127.0.0.1 and offline
// packages signed with the run's key.

import Darwin
import Foundation

/// Holds the copying of the built-in packs until opened.
private final class Gate: @unchecked Sendable {
    private let lock = NSCondition()
    private var isOpen = false
    private var count = 0

    var entered: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func wait() {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        // Never for ever: a test that does not open it must fail, not hang.
        let deadline = Date().addingTimeInterval(10)
        while !isOpen && lock.wait(until: deadline) {}
    }

    var opened: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isOpen
    }

    func open() { set(true) }
    func close() { set(false) }

    private func set(_ value: Bool) {
        lock.lock()
        defer { lock.unlock() }
        isOpen = value
        lock.broadcast()
    }
}

@MainActor
private final class Bench {
    let release = TestRelease()
    let data = PackFolder()
    let builtin = makeTemporaryDirectory("builtin")
    let controller: PackController
    var events: [PackEvent] = []

    init(builtins: Bool = false, appVersion: String = "1.7.4", locator: (any PhraseFolderLocator)? = nil) {
        if builtins {
            writeData(testGlossary("zh", "en", version: 2), to: builtin.appendingPathComponent("zh-en.gloss"))
            writeData(testGlossary("en", "zh", version: 2), to: builtin.appendingPathComponent("en-zh.gloss"))
        }
        controller = PackController(folder: locator ?? data, application: PackApplication(builtinGlossaries: builtin),
                                    appVersion: appVersion, trust: release.trust)
        controller.downloader.retryDelay = .milliseconds(1)
        controller.downloader.idleTimeout = 5
        controller.events = { [weak self] in self?.events.append($0) }
    }

    deinit { release.server.stop() }

    var glossary: GlossaryStore { GlossaryStore(dataFolder: data.current, builtinFolder: builtin) }
    func model(_ subject: ModelStore.Subject) -> ModelStore { ModelStore(dataFolder: data.current, subject: subject) }
    func row(_ id: String) -> PackRow { controller.row(id)! }
    func press(_ subject: PackSubject) async { await controller.press(subject)?.value }
    func answer(_ yes: Bool) async { await controller.answer(yes)?.value }

    func publishPacks(_ packs: [(String, String, UInt32, Data)], minApp: String = "1.1.0") {
        release.publish(glossaryManifest(packs.map { glossaryItem($0.0, $0.1, version: $0.2, data: $0.3, minApp: minApp) }),
                        at: "glossary/glossary.json")
        for (source, target, version, data) in packs { release.server.put("glossary/\(source)-\(target).v\(version).gloss", data) }
    }

    /// A package of language packs.
    func packPackage(_ packs: [(String, String, UInt32, Data)], minApp: String = "1.1.0") -> URL {
        release.package(glossaryManifest(packs.map { glossaryItem($0.0, $0.1, version: $0.2, data: $0.3, minApp: minApp) }),
                        name: "glossary.json", files: packs.map { ("\($0.0)-\($0.1).v\($0.2).gloss", $0.3) })
    }

    func translatorPackage(version: Int, name: String = "", minApp: String = "1.3.0", prompt: String = "zhiyi-mt-1") -> URL {
        let model = testBytes(4000, seed: UInt64(version))
        return release.package(translatorManifest(version: version, model: packFile("m\(version).gguf", model), prompt: prompt,
                                                  name: name, minApp: minApp),
                               name: "translator.json", files: [("m\(version).gguf", model)])
    }

    func voicePackage(_ kind: VoiceModelKind, version: Int) -> URL {
        let files = voiceFiles(kind, size: 300, seed: UInt64(version * 100))
        return release.package(voiceManifest(version: version, files: files.map { packFile($0.0, $0.1) }),
                               name: kind.manifestName, files: files)
    }

    var notice: LocalText? { controller.notice?.text }
}

private func keys(_ text: LocalText?) -> [String] {
    switch text {
    case let .key(key, _, named): return [key] + named.sorted { $0.key < $1.key }.flatMap { keys($0.value) }
    case let .joined(parts, _): return parts.flatMap { keys($0) }
    case let .failure(error): return [ErrorMessages.message(for: error).key]
    default: return []
    }
}

/// Answers every data folder query of the control socket with `folder`, until the listener is shut.
@MainActor
private func answerFolderQueries(_ server: FakeControlServer, with folder: URL) -> Task<Void, Never> {
    let answer = DataFolderSocket.query(path: folder.path)
    return Task.detached {
        while !Task.isCancelled {
            guard let peer = await server.accept(timeout: 0.05) else { continue }
            if await peer.readFrame() != nil { await peer.write(TestFrame.bytes(type: 101, payload: Array(answer.utf8))) }
            peer.close()
        }
    }
}

/// Everything the page reads from the controller is still there.
@MainActor
private func expectStillRead(_ bench: Bench, _ when: String) {
    TestKit.expect(bench.controller.ready, "ready \(when)")
    TestKit.expectEqual(bench.controller.dataFolder?.standardizedFileURL.path, bench.data.current.standardizedFileURL.path, when)
    TestKit.expectEqual(bench.controller.problem, nil, when)
    TestKit.expectEqual(bench.controller.installedTargets(of: "en"), ["zh"], when)
}

@MainActor
func registerPackLogicTests() {
    TestKit.test("packs page: Cancel keeps the list when the input method is asked over its socket") {
        let directory = makeSocketDirectory()
        defer { removeSocketDirectory(directory) }
        guard let server = FakeControlServer(directory: directory) else { return TestKit.fail("no fake server") }
        let socket = SocketBackend(socketPath: server.path, options: SocketTest.options())
        defer { socket.stop() }
        let locator = InputMethodPhraseFolder(client: DataFolderClient(transport: socket, timeout: 5))
        let bench = Bench(builtins: true, locator: locator)
        let answering = answerFolderQueries(server, with: bench.data.current)
        defer {
            answering.cancel()
            server.shutdownListener()
        }
        await bench.controller.load()
        expectStillRead(bench, "before")

        let pack = testGlossary("zh", "ja", version: 1), model = testBytes(300_000)
        bench.publishPacks([("zh", "ja", 1, pack)])
        bench.release.server.put("glossary/zh-ja.v1.gloss", ServedFile(body: pack, stallAfter: 50))
        bench.release.publish(translatorManifest(version: 4, model: packFile("m4.gguf", model)), at: "translator/translator.json")
        bench.release.server.put("translator/m4.gguf", ServedFile(body: model, stallAfter: 50))
        for (subject, file) in [(PackSubject.glossary("zh-ja"), "glossary/zh-ja.v1.gloss"), (.translator, "translator/m4.gguf")] {
            let task = bench.controller.press(subject)
            TestKit.expect(await eventually { bench.release.server.requests(file).count > 0 }, file)
            TestKit.expect(bench.controller.press(subject) == nil, "the button now cancels")
            await task?.value
            expectStillRead(bench, "after cancelling \(file)")
        }
        TestKit.expectEqual(keys(bench.row("zh-ja").note), ["learning.cancelled"])
        TestKit.expectEqual(keys(bench.controller.translator.status), ["learning.translator_missing", "mac.packs.partial", "learning.cancelled"])
        TestKit.expect(bench.controller.translator.hasLeftovers, "what was fetched can be removed")
        TestKit.expectEqual(bench.events, [])
    }

    TestKit.test("packs page: cancelling a model import keeps the list") {
        let bench = Bench(builtins: true)
        await bench.controller.load()
        let url = bench.translatorPackage(version: 4)
        let controller = bench.controller
        // The queries of an import: the list, the folder to use, and the same one before the model
        // is put in place. The last one is not answered until Cancel.
        let waiting = Gate()
        bench.data.during(query: 3) {
            waiting.open()
            try await Task.sleep(nanoseconds: 5_000_000_000)
        }
        let task = controller.importPackage(url, from: .translator)
        TestKit.expect(await eventually { waiting.opened })
        TestKit.expectEqual(controller.translator.button, .cancel)
        TestKit.expect(controller.press(.translator) == nil)
        await task?.value
        expectStillRead(bench, "after cancelling an import")
        TestKit.expectEqual(keys(controller.translator.status), ["learning.translator_missing", "mac.packs.partial", "offline.cancelled"])
        TestKit.expectEqual(bench.events, [])
    }

    TestKit.test("packs page: Cancel pressed as a pack is put in place keeps the list") {
        let bench = Bench(builtins: true)
        await bench.controller.load()
        let controller = bench.controller
        bench.publishPacks([("zh", "ja", 1, testGlossary("zh", "ja", version: 1))])
        // The second query is the one before the downloaded pack is put in place; it is answered.
        bench.data.during(query: 2) { await MainActor.run { controller.cancel(.glossary("zh-ja")) } }
        await bench.press(.glossary("zh-ja"))
        expectStillRead(bench, "after a late Cancel")
        TestKit.expectEqual(bench.row("zh-ja").installed?.version, 1, "too late to stop it")
        TestKit.expectEqual(bench.events, [.installed(.glossary("zh-ja"))])
    }

    TestKit.test("packs page: a page that goes away while it opens does not leave the list hidden") {
        let bench = Bench(builtins: true)
        let controller = bench.controller
        let first = Task { await controller.load() }
        first.cancel()  // before it has run, as SwiftUI does with .task
        await first.value
        expectStillRead(bench, "after opening was cancelled")
    }

    TestKit.test("packs page: fourteen rows; opening copies the built-in packs and reads what is there") {
        let bench = Bench(builtins: true)
        let pack = bench.controller
        TestKit.expectEqual(pack.rows.map(\.id), GlossaryCatalog.pairs.map { "\($0.source)-\($0.target)" })
        TestKit.expectEqual(pack.rows.count, 14)
        TestKit.expect(!pack.ready)
        await pack.load()
        TestKit.expect(pack.ready && pack.problem == nil)
        TestKit.expectEqual(pack.installedTargets(of: "zh"), ["en"])
        TestKit.expectEqual(pack.installedTargets(of: "en"), ["zh"])
        let row = bench.row("zh-en")
        TestKit.expectEqual(row.installed?.version, 2)
        TestKit.expectEqual(row.builtinVersion, 2)
        TestKit.expectEqual(row.button, .check)
        TestKit.expect(row.canRemove)
        TestKit.expectEqual(keys(row.status), ["learning.status_installed"])
        TestKit.expectEqual(keys(row.languageName), ["lang.en"])
        let absent = bench.row("zh-ja")
        TestKit.expectEqual(absent.button, .download)
        TestKit.expect(!absent.canRemove)
        TestKit.expectEqual(keys(absent.status), ["learning.status_absent"])
        TestKit.expectEqual(pack.translator.button, .download)
        TestKit.expectEqual(keys(pack.translator.status), ["learning.translator_missing"])
        TestKit.expectEqual(keys(pack.voices[.qwen]?.status), ["voice.missing_qwen"])
        TestKit.expectEqual(keys(pack.voices[.senseVoice]?.status), ["voice.missing"])
        TestKit.expect(!pack.translatorServerAvailable && !pack.isBusy)
        TestKit.expectEqual(bench.release.server.requests.count, 0, "opening asks the network nothing")
    }

    TestKit.test("packs page: download, check, update") {
        let bench = Bench()
        await bench.controller.load()
        let v1 = testGlossary("zh", "ja", version: 1), v2 = testGlossary("zh", "ja", version: 2, translation: "new")
        bench.publishPacks([("zh", "ja", 1, v1)])
        let task = bench.controller.press(.glossary("zh-ja"))
        TestKit.expectEqual(bench.row("zh-ja").button, .cancel)
        TestKit.expect(bench.controller.isBusy)
        await task?.value
        TestKit.expectEqual(bench.row("zh-ja").installed?.version, 1)
        TestKit.expectEqual(bench.row("zh-ja").activity, .idle)
        TestKit.expectEqual(bench.row("zh-ja").note, nil)
        TestKit.expectEqual(bench.events, [.installed(.glossary("zh-ja"))])
        TestKit.expectEqual(packTree(bench.glossary.directory), ["zh-ja.gloss"], "no download is left")
        TestKit.expect(!bench.controller.isBusy)
        await bench.press(.glossary("zh-ja"))  // check
        TestKit.expectEqual(keys(bench.row("zh-ja").note), ["learning.latest"])
        TestKit.expectEqual(bench.row("zh-ja").button, .check)
        bench.publishPacks([("zh", "ja", 2, v2)])
        await bench.controller.checkAllPacks()?.value
        TestKit.expectEqual(keys(bench.row("zh-ja").note), ["learning.has_update"])
        TestKit.expect(bench.row("zh-ja").noteIsGood)
        TestKit.expectEqual(bench.row("zh-ja").button, .update(version: "2"))
        TestKit.expectEqual(bench.row("en-zh").note, nil, "check all asks about the installed ones")
        await bench.press(.glossary("zh-ja"))
        TestKit.expectEqual(bench.row("zh-ja").installed?.version, 2)
        TestKit.expectEqual(readData(bench.glossary.path("zh", "ja")), v2)
        TestKit.expectEqual(bench.row("zh-ja").button, .check)
    }

    TestKit.test("packs page: what a check or a download says when it fails, and cancel") {
        let bench = Bench()
        await bench.controller.load()
        let data = testGlossary("zh", "ko", version: 1)
        await bench.press(.glossary("zh-ko"))
        TestKit.expectEqual(keys(bench.row("zh-ko").note), ["learning.not_found"], "no manifest on the server")
        bench.publishPacks([("zh", "ko", 1, data)], minApp: "9.0.0")
        await bench.press(.glossary("zh-ko"))
        TestKit.expectEqual(keys(bench.row("zh-ko").note), ["learning.not_found"], "only for a newer program")
        bench.publishPacks([("zh", "ko", 1, data)])
        bench.release.server.put("glossary/zh-ko.v1.gloss", testGlossary("zh", "ko", version: 1, translation: "not it"))
        await bench.press(.glossary("zh-ko"))
        TestKit.expect(bench.row("zh-ko").installed == nil)
        bench.release.server.put("glossary/zh-ko.v1.gloss", ServedFile(body: data, status: 500))
        await bench.press(.glossary("zh-ko"))
        TestKit.expectEqual(keys(bench.row("zh-ko").note), ["learning.failed_network"])
        bench.release.server.put("glossary/zh-ko.v1.gloss", ServedFile(body: data, stallAfter: 50))
        let task = bench.controller.press(.glossary("zh-ko"))
        TestKit.expect(await eventually { bench.release.server.requests("glossary/zh-ko.v1.gloss").count > 0 })
        TestKit.expect(await eventually { (PackFiles.size(of: bench.glossary.directory.appendingPathComponent("zh-ko.v1.gloss.download.part")) ?? 0) > 0 })
        TestKit.expect(bench.controller.press(.glossary("zh-ko")) == nil, "the button now cancels")
        await task?.value
        TestKit.expectEqual(keys(bench.row("zh-ko").note), ["learning.cancelled"])
        TestKit.expectEqual(bench.row("zh-ko").activity, .idle)
        TestKit.expectEqual(bench.events, [])
        bench.release.server.put("glossary/glossary.json.sig", bench.release.signer.signature(Data("x".utf8)))
        await bench.controller.checkAllPacks()?.value
        TestKit.expect(bench.controller.checkAllPacks() == nil, "nothing is installed")
    }

    TestKit.test("packs page: removing asks first; a built-in pack comes back without the network") {
        let bench = Bench(builtins: true)
        await bench.controller.load()
        bench.controller.askRemove(.glossary("zh-en"))
        TestKit.expectEqual(keys(bench.controller.question?.text), ["learning.remove_confirm", "lang.en"])
        await bench.answer(false)
        TestKit.expect(bench.controller.question == nil && bench.row("zh-en").installed != nil)
        bench.controller.askRemove(.glossary("zh-en"))
        await bench.answer(true)
        TestKit.expect(bench.row("zh-en").installed == nil)
        TestKit.expect(!PackFiles.exists(bench.glossary.path("zh", "en")))
        TestKit.expectEqual(bench.events, [.removed(.glossary("zh-en"))])
        await bench.controller.load()
        TestKit.expect(bench.row("zh-en").installed == nil, "not copied back by itself")
        await bench.press(.glossary("zh-en"))
        TestKit.expectEqual(bench.row("zh-en").installed?.version, 2)
        TestKit.expectEqual(bench.release.server.requests.count, 0)
        // The server is known to have a newer one: that is downloaded instead.
        let v3 = testGlossary("zh", "en", version: 3)
        bench.publishPacks([("zh", "en", 3, v3)])
        await bench.press(.glossary("zh-en"))  // check
        bench.controller.askRemove(.glossary("zh-en"))
        await bench.answer(true)
        await bench.press(.glossary("zh-en"))
        TestKit.expectEqual(bench.row("zh-en").installed?.version, 3)
        // Nothing to remove: no question.
        bench.controller.askRemove(.glossary("zh-fr"))
        bench.controller.askRemove(.translator)
        bench.controller.askRemove(.voice(.qwen))
        TestKit.expect(bench.controller.question == nil)
    }

    TestKit.test("packs page: the translator is downloaded (never its Windows runtime), checked, updated, removed") {
        let bench = Bench()
        await bench.controller.load()
        let model = testBytes(300_000)
        bench.release.publish(translatorManifest(version: 4, model: packFile("m4.gguf", model), name: "4-1"), at: "translator/translator.json")
        bench.release.server.put("translator/m4.gguf", model)
        await bench.press(.translator)
        TestKit.expectEqual(bench.controller.translator.note, nil)
        TestKit.expectEqual(bench.controller.translator.installed?.shownVersion, "4-1")
        TestKit.expectEqual(bench.events, [.installed(.translator)])
        TestKit.expectEqual(bench.release.server.requests.map(\.path),
                            ["/translator/translator.json", "/translator/translator.json.sig", "/translator/m4.gguf"])
        TestKit.expectEqual(packTree(bench.data.current), ["glossary/", "translator/", "translator/translator.json", "translator/v4/", "translator/v4/m4.gguf"])
        await bench.press(.translator)  // check
        TestKit.expectEqual(keys(bench.controller.translator.status), ["learning.translator_installed", "learning.latest"])
        bench.release.publish(translatorManifest(version: 5, model: packFile("m4.gguf", model)), at: "translator/translator.json")
        await bench.press(.translator)
        TestKit.expectEqual(bench.controller.translator.button, .update(version: "5"))
        TestKit.expectEqual(keys(bench.controller.translator.status), ["learning.translator_installed", "learning.has_update"])
        bench.release.server.forgetRequests()
        await bench.press(.translator)
        TestKit.expectEqual(bench.controller.translator.installed?.version, 5)
        TestKit.expectEqual(bench.release.server.requests("translator/m4.gguf").count, 0, "the same model: not again")
        bench.controller.askRemove(.translator)
        TestKit.expectEqual(keys(bench.controller.question?.text), ["learning.translator_remove_confirm"])
        await bench.answer(true)
        TestKit.expect(bench.controller.translator.installed == nil)
        TestKit.expectEqual(bench.events.last, .removed(.translator))
        TestKit.expectEqual(packTree(bench.data.current), ["glossary/"])
    }

    TestKit.test("packs page: a model for a newer program, or asked in an unknown way, is not downloaded") {
        let bench = Bench()
        await bench.controller.load()
        let model = testBytes(100)
        bench.release.server.put("translator/m.gguf", model)
        for (manifest, key) in [(translatorManifest(version: 9, model: packFile("m.gguf", model), minApp: "9.0.0"), "learning.translator_needs_app"),
                                (translatorManifest(version: 9, model: packFile("m.gguf", model), prompt: "zhiyi-mt-9"), "mac.packs.unsupported_model")] {
            bench.release.publish(manifest, at: "translator/translator.json")
            bench.release.server.forgetRequests()
            await bench.press(.translator)
            TestKit.expectEqual(keys(bench.controller.translator.note), [key])
            TestKit.expectEqual(bench.release.server.requests("translator/m.gguf").count, 0)
        }
        let files = voiceFiles(.senseVoice, size: 10)
        bench.release.publish(voiceManifest(version: 2, files: files.map { packFile($0.0, $0.1) }, minApp: "9.0.0"), at: "voice/voice.json")
        await bench.press(.voice(.senseVoice))
        TestKit.expectEqual(keys(bench.controller.voices[.senseVoice]?.note), ["voice.needs_app"])
        TestKit.expectEqual(packTree(bench.data.current), ["glossary/"])
        TestKit.expectEqual(bench.events, [])
    }

    TestKit.test("packs page: a voice model downloaded and removed; a failure keeps what came") {
        let bench = Bench()
        await bench.controller.load()
        let files = voiceFiles(.qwen, size: 2000)
        bench.release.publish(voiceManifest(version: 1, files: files.map { packFile($0.0, $0.1) }), at: "voice/voice-qwen3-asr.json")
        for (name, data) in files.dropLast() { bench.release.server.put("voice/" + name, data) }
        await bench.press(.voice(.qwen))
        TestKit.expectEqual(keys(bench.controller.voices[.qwen]?.note), ["learning.failed_network"])
        TestKit.expect(bench.controller.voices[.qwen]?.installed == nil)
        let last = files[files.count - 1]
        bench.release.server.put("voice/" + last.0, last.1)
        bench.release.server.forgetRequests()
        await bench.press(.voice(.qwen))
        TestKit.expectEqual(bench.controller.voices[.qwen]?.installed?.version, 1)
        TestKit.expectEqual(bench.release.server.requests.map(\.path).filter { !$0.contains(".json.sig") && $0 != "/voice/voice-qwen3-asr.json" },
                            ["/voice/" + last.0], "only the one that had failed")
        TestKit.expect(bench.controller.voices[.senseVoice]?.installed == nil)
        var full = bench.controller.downloader
        full.freeBytes = { _ in 10 }
        bench.controller.downloader = full
        let sense = voiceFiles(.senseVoice, size: 50)
        bench.release.publish(voiceManifest(version: 1, files: sense.map { packFile($0.0, $0.1) }), at: "voice/voice.json")
        await bench.press(.voice(.senseVoice))
        TestKit.expectEqual(keys(bench.controller.voices[.senseVoice]?.note), ["voice.failed_disk"])
        bench.controller.askRemove(.voice(.qwen))
        // Which model, and what happens when it is the chosen one (voice.remove_model_confirm, 1.8.2).
        TestKit.expectEqual(bench.controller.question?.text, .filled("voice.remove_model_confirm", [.shortName(.key("models.row_qwen"))]))
        await bench.answer(true)
        TestKit.expect(bench.controller.voices[.qwen]?.installed == nil)
        TestKit.expectEqual(bench.events, [.installed(.voice(.qwen)), .removed(.voice(.qwen))])
    }

    TestKit.test("packs page: importing language packs takes the new and newer ones") {
        let bench = Bench(builtins: true)
        await bench.controller.load()
        let new = testGlossary("zh", "ja", version: 2), newer = testGlossary("zh", "en", version: 3), same = testGlossary("en", "zh", version: 2)
        let package = bench.packPackage([("zh", "ja", 2, new), ("zh", "en", 3, newer), ("en", "zh", 2, same)])
        await bench.controller.importPackage(package, from: .glossary)?.value
        TestKit.expectEqual(bench.notice, .lines([.key("offline.packs_imported", args: ["2"])]))
        TestKit.expectEqual(bench.row("zh-ja").installed?.version, 2)
        TestKit.expectEqual(bench.row("zh-en").installed?.version, 3)
        TestKit.expectEqual(bench.events, [.installed(.glossary("zh-ja")), .installed(.glossary("zh-en"))], "in the manifest's order")
        await bench.controller.importPackage(package, from: .glossary)?.value
        TestKit.expectEqual(bench.notice, .lines([.key("offline.packs_none")]))
        // One file of the package is damaged: the others are imported.
        var damaged = testGlossary("zh", "fr", version: 1)
        let good = testGlossary("zh", "de", version: 1)
        let broken = bench.packPackage([("zh", "fr", 1, damaged), ("zh", "de", 1, good)])
        damaged[damaged.count - 2] ^= 1
        writeData(damaged, to: broken.appendingPathComponent("zh-fr.v1.gloss"))
        await bench.controller.importPackage(broken, from: .glossary)?.value
        TestKit.expectEqual(bench.notice, .lines([.key("offline.packs_imported", args: ["1"]), .key("offline.packs_failed", args: ["1"])]))
        TestKit.expect(bench.row("zh-fr").installed == nil)
        TestKit.expectEqual(keys(bench.row("zh-fr").note), ["offline.invalid_file"])
        TestKit.expectEqual(bench.row("zh-de").installed?.version, 1)
        // Only for a newer program: skipped.
        await bench.controller.importPackage(bench.packPackage([("zh", "es", 1, testGlossary("zh", "es", version: 1))], minApp: "9.0.0"),
                                             from: .glossary)?.value
        TestKit.expectEqual(bench.notice, .lines([.key("offline.packs_none")]))
        TestKit.expect(!bench.controller.isBusy)
        TestKit.expectEqual(bench.release.server.requests.count, 0)
    }

    TestKit.test("packs page: importing a model: install, the same version, an older one asks") {
        let bench = Bench()
        await bench.controller.load()
        await bench.controller.importPackage(bench.translatorPackage(version: 5, name: "5-a"), from: .translator)?.value
        TestKit.expectEqual(bench.controller.translator.installed?.version, 5)
        TestKit.expectEqual(bench.notice, nil)
        TestKit.expectEqual(bench.events, [.installed(.translator)])
        await bench.controller.importPackage(bench.translatorPackage(version: 5, name: "5-a"), from: .translator)?.value
        TestKit.expectEqual(bench.notice, .key("offline.same", args: ["5-a"]))
        bench.controller.notice = nil
        let older = bench.translatorPackage(version: 3)
        await bench.controller.importPackage(older, from: .translator)?.value
        TestKit.expectEqual(bench.controller.question?.text, .key("offline.older", args: ["3", "5-a"]))
        TestKit.expectEqual(bench.controller.translator.installed?.version, 5, "nothing before the answer")
        await bench.answer(false)
        TestKit.expectEqual(bench.controller.translator.installed?.version, 5)
        await bench.controller.importPackage(older, from: .translator)?.value
        await bench.answer(true)
        TestKit.expectEqual(bench.controller.translator.installed?.version, 3)
        TestKit.expect(!bench.controller.isBusy)
        // A voice package is installed; it chooses nothing (Windows 1.8.2, R5: no event before it).
        bench.events = []
        await bench.controller.importPackage(bench.voicePackage(.qwen, version: 2), from: .voice)?.value
        TestKit.expectEqual(bench.events, [.installed(.voice(.qwen))])
        TestKit.expectEqual(bench.controller.voices[.qwen]?.installed?.version, 2)
        TestKit.expectEqual(bench.release.server.requests.count, 0)
    }

    TestKit.test("packs page: importing what does not belong, or is not a package, says so and changes nothing") {
        let bench = Bench()
        await bench.controller.load()
        let voice = bench.voicePackage(.senseVoice, version: 1)
        await bench.controller.importPackage(voice, from: .translator)?.value
        // Where it belongs is the built-in model's card on its page (offline.place_*_web, Windows 1.8.2).
        TestKit.expectEqual(keys(bench.notice), ["offline.wrong_kind", "offline.kind_voice", "offline.place_voice_web", "nav.voice"])
        await bench.controller.importPackage(bench.translatorPackage(version: 2), from: .glossary)?.value
        TestKit.expectEqual(keys(bench.notice), ["offline.wrong_kind", "offline.kind_translator", "offline.place_translator_web", "nav.learning"])
        await bench.controller.importPackage(voice, from: .learning)?.value
        TestKit.expectEqual(keys(bench.notice), ["offline.wrong_kind", "offline.kind_voice", "offline.place_voice_web", "nav.voice"])
        await bench.controller.importPackage(bench.packPackage([("zh", "en", 1, testGlossary("zh", "en", version: 1))]), from: .voice)?.value
        TestKit.expectEqual(keys(bench.notice), ["offline.wrong_kind", "offline.kind_glossary", "offline.place_glossary"])
        writeData(Data("x".utf8), to: voice.appendingPathComponent("voice.json.sig"))
        await bench.controller.importPackage(voice, from: .voice)?.value
        TestKit.expectEqual(keys(bench.notice), ["offline.invalid"])
        await bench.controller.importPackage(voice.appendingPathComponent("gone.zip"), from: .voice)?.value
        TestKit.expectEqual(keys(bench.notice), ["offline.unreadable"])
        writeData(Data("{}".utf8), to: voice.appendingPathComponent("glossary.json"))
        await bench.controller.importPackage(voice, from: .voice)?.value
        TestKit.expectEqual(keys(bench.notice), ["mac.packs.pick_manifest"])
        await bench.controller.importPackage(bench.translatorPackage(version: 2, minApp: "8.0.0"), from: .translator)?.value
        TestKit.expectEqual(bench.notice, .key("learning.translator_needs_app", args: ["8.0.0"]))
        await bench.controller.importPackage(bench.translatorPackage(version: 2, prompt: "other"), from: .learning)?.value
        TestKit.expectEqual(keys(bench.notice), ["mac.packs.unsupported_model"], "the Learning page's import takes the model too")
        TestKit.expectEqual(packTree(bench.data.current), ["glossary/"])
        TestKit.expectEqual(bench.events, [])
    }

    TestKit.test("packs page: the data folder moving or gone stops what would be written into it") {
        let bench = Bench(builtins: true)
        bench.data.fail(PhraseError.moving)
        await bench.controller.load()
        TestKit.expect(!bench.controller.ready)
        TestKit.expectEqual(keys(bench.controller.problem), ["mac.packs.moving"])
        bench.data.fail(SettingsError.serverUnavailable)
        await bench.controller.refresh()
        TestKit.expectEqual(keys(bench.controller.problem), ["error.server_unavailable"])
        TestKit.expectEqual(packTree(bench.data.current), [])
        bench.data.fail(nil)
        await bench.controller.load()
        TestKit.expect(bench.controller.ready && bench.controller.problem == nil)

        // The folder moves while something is on its way: it is not put in place.
        let old = bench.data.current, new = makeTemporaryDirectory("moved")
        let model = testBytes(1000)
        bench.release.publish(translatorManifest(version: 1, model: packFile("m.gguf", model)), at: "translator/translator.json")
        bench.release.server.put("translator/m.gguf", model)
        bench.data.change(after: 1, to: new)
        await bench.press(.translator)
        TestKit.expectEqual(keys(bench.controller.translator.note), ["mac.packs.moving"])
        TestKit.expect(!PackFiles.exists(old.appendingPathComponent("translator/translator.json")))
        TestKit.expectEqual(packTree(new), [])
        TestKit.expectEqual(bench.events, [])
        let data = testGlossary("zh", "ru", version: 1)
        bench.publishPacks([("zh", "ru", 1, data)])
        bench.data.change(after: 1, failing: PhraseError.moving)
        bench.data.fail(nil)
        await bench.press(.glossary("zh-ru"))
        TestKit.expectEqual(keys(bench.row("zh-ru").note), ["mac.packs.moving"])
        TestKit.expect(!PackFiles.exists(new.appendingPathComponent("glossary/zh-ru.gloss")))
    }

    TestKit.test("packs page: an unreadable record of removed packs is said, and kept") {
        let bench = Bench(builtins: true)
        let state = bench.glossary.stateFile
        writeData(Data("{oops".utf8), to: state)
        await bench.controller.load()
        TestKit.expect(bench.controller.ready)
        TestKit.expectEqual(bench.controller.problem, .key("mac.packs.state_unreadable", args: [state.path]))
        writeData(testGlossary("zh", "en", version: 2), to: bench.glossary.path("zh", "en"))
        await bench.controller.refresh()
        TestKit.expectEqual(bench.controller.problem, .key("mac.packs.state_unreadable", args: [state.path]),
                            "reading again does not take the message away")
        bench.controller.askRemove(.glossary("zh-en"))
        await bench.answer(true)
        TestKit.expectEqual(keys(bench.notice), ["mac.packs.state_unreadable"])
        TestKit.expect(bench.row("zh-en").installed != nil)
        TestKit.expectEqual(readText(state.path), "{oops")
        TestKit.expectEqual(bench.controller.problem, .key("mac.packs.state_unreadable", args: [state.path]))
        writeData(Data("{}".utf8), to: state)
        await bench.controller.refresh()
        TestKit.expectEqual(bench.controller.problem, nil, "repaired")
    }

    TestKit.test("packs page: Import from file is disabled exactly while it would do nothing") {
        let bench = Bench()
        let pack = bench.controller
        await pack.load()
        for place in [PackImportPlace.glossary, .translator, .voice, .learning] { TestKit.expect(pack.canImport(place), place.rawValue) }
        TestKit.expect(!pack.canImport(.uni), "高级模型 has its own button (AdvancedController)")
        let files = voiceFiles(.qwen, size: 2000)
        bench.release.publish(voiceManifest(version: 1, files: files.map { packFile($0.0, $0.1) }), at: "voice/voice-qwen3-asr.json")
        for (name, data) in files { bench.release.server.put("voice/" + name, ServedFile(body: data, stallAfter: 50)) }
        let task = pack.press(.voice(.qwen))
        TestKit.expectEqual(pack.voices[.senseVoice]?.activity, .idle)
        TestKit.expect(!pack.canImport(.voice), "the other model's card is idle, the button is not")
        TestKit.expect(pack.canImport(.translator) && pack.canImport(.glossary))
        TestKit.expect(pack.importPackage(bench.voicePackage(.senseVoice, version: 1), from: .voice) == nil)
        pack.cancel(.voice(.qwen))
        await task?.value
        TestKit.expect(pack.canImport(.voice))
        let importing = pack.importPackage(bench.translatorPackage(version: 2), from: .translator)
        TestKit.expect(importing != nil && !pack.canImport(.translator), "while an import of the place runs")
        TestKit.expect(!pack.canImport(.learning), "the Learning page's import may bring the model")
        TestKit.expect(pack.canImport(.voice))
        await importing?.value
        TestKit.expect(pack.canImport(.translator))
        // The Learning page's one import may bring either: neither card imports meanwhile.
        let either = pack.importPackage(bench.translatorPackage(version: 3), from: .learning)
        TestKit.expect(either != nil && !pack.canImport(.translator) && !pack.canImport(.glossary) && !pack.canImport(.learning))
        TestKit.expect(pack.canImport(.voice))
        await either?.value
        TestKit.expectEqual(pack.translator.installed?.version, 3)
        TestKit.expect(pack.canImport(.learning) && pack.canImport(.glossary))
    }

    TestKit.test("packs page: what an unfinished install left can be removed, and only that") {
        let bench = Bench()
        let pack = bench.controller
        await pack.load()
        let files = voiceFiles(.qwen, size: 2000)
        bench.release.publish(voiceManifest(version: 1, files: files.map { packFile($0.0, $0.1) }), at: "voice/voice-qwen3-asr.json")
        for (name, data) in files.dropLast() { bench.release.server.put("voice/" + name, data) }
        TestKit.expect(pack.voices[.qwen]?.canRemove == false)
        await bench.press(.voice(.qwen))
        let root = bench.model(.voice(.qwen)).root
        TestKit.expect(!PackFiles.exists(root.appendingPathComponent("v1.new")), "the half-made version stayed")
        TestKit.expect(PackFiles.exists(root.appendingPathComponent("download")), "what came is kept for the next try")
        TestKit.expect(pack.voices[.qwen]?.canRemove == true && pack.voices[.senseVoice]?.canRemove == false)
        TestKit.expect(keys(pack.voices[.qwen]?.status).contains("mac.packs.partial"))
        pack.askRemove(.voice(.qwen))
        TestKit.expectEqual(pack.question?.kind, .removeLeftovers(.voice(.qwen)))
        TestKit.expectEqual(keys(pack.question?.text), ["mac.packs.remove_partial_confirm"])
        await bench.answer(false)
        TestKit.expect(PackFiles.exists(root.appendingPathComponent("download")))
        pack.askRemove(.voice(.qwen))
        await bench.answer(true)
        TestKit.expect(pack.notice == nil && !PackFiles.exists(root), "\(packTree(bench.data.current))")
        TestKit.expect(pack.voices[.qwen]?.canRemove == false)
        TestKit.expect(!keys(pack.voices[.qwen]?.status).contains("mac.packs.partial"))
        TestKit.expectEqual(bench.events, [], "there was no model to remove")

        // The store itself: the installed version, its record and what is not this program's stay.
        let store = bench.model(.translator)
        for name in ["download/abc/m.gguf", "v2.new/m.gguf", "v1/m.gguf", "v1.old/m.gguf", "mine.new", "notes.txt", "translator.json"] {
            writeData(Data("x".utf8), to: store.root.appendingPathComponent(name))
        }
        TestKit.expect(store.hasLeftovers)
        // Not while another window installs here.
        let lock = open(store.root.path, O_RDONLY)
        TestKit.expectEqual(flock(lock, LOCK_EX | LOCK_NB), 0)
        TestKit.expectEqual(packError { try store.removeLeftovers() }, .busy)
        TestKit.expect(PackFiles.exists(store.root.appendingPathComponent("v2.new")))
        close(lock)
        TestKit.expectEqual(packError { try store.removeLeftovers() }, nil)
        TestKit.expectEqual(packTree(store.root), ["mine.new", "notes.txt", "translator.json", "v1/", "v1/m.gguf", "v1.old/", "v1.old/m.gguf"])
        TestKit.expect(!store.hasLeftovers)
    }

    TestKit.test("packs page: a failed update leaves the installed model and no half-made version") {
        let bench = Bench()
        await bench.controller.load()
        await bench.controller.importPackage(bench.translatorPackage(version: 1), from: .translator)?.value
        bench.release.publish(translatorManifest(version: 2, model: packFile("m2.gguf", testBytes(500, seed: 2))), at: "translator/translator.json")
        await bench.press(.translator)  // check
        await bench.press(.translator)  // update: the model is not on the server
        TestKit.expectEqual(keys(bench.controller.translator.note), ["learning.failed_network"])
        TestKit.expectEqual(bench.controller.translator.installed?.version, 1)
        TestKit.expect(!PackFiles.exists(bench.model(.translator).root.appendingPathComponent("v2.new")))
        bench.controller.askRemove(.translator)
        TestKit.expectEqual(bench.controller.question?.kind, .remove(.translator), "an installed model: the model is asked about")
    }

    TestKit.test("packs page: opening the page leaves a pack that is being changed alone") {
        let bench = Bench(builtins: true)
        let pack = bench.controller
        await pack.load()
        let v3 = testGlossary("zh", "en", version: 3)
        bench.publishPacks([("zh", "en", 3, v3)])
        await bench.press(.glossary("zh-en"))  // check
        bench.release.server.put("glossary/zh-en.v3.gloss", ServedFile(body: v3, stallAfter: 50))
        let task = pack.press(.glossary("zh-en"))
        TestKit.expect(await eventually { bench.release.server.requests("glossary/zh-en.v3.gloss").count > 0 })
        unlink(bench.glossary.path("zh", "en").path)
        unlink(bench.glossary.path("en", "zh").path)
        await pack.load()
        TestKit.expect(!PackFiles.exists(bench.glossary.path("zh", "en")), "copied under a running download")
        TestKit.expect(PackFiles.exists(bench.glossary.path("en", "zh")), "the others are copied")
        pack.cancel(.glossary("zh-en"))
        await task?.value
    }

    TestKit.test("packs page: opening the page copies a pack that is only being checked") {
        let bench = Bench(builtins: true)
        let pack = bench.controller
        await pack.load()
        bench.publishPacks([("zh", "en", 3, testGlossary("zh", "en", version: 3))])
        bench.release.server.put("glossary/glossary.json", ServedFile(body: Data(count: 100), stallAfter: 10))
        let task = pack.press(.glossary("zh-en"))  // check
        TestKit.expect(await eventually { bench.release.server.requests("glossary/glossary.json").count > 0 })
        TestKit.expectEqual(bench.row("zh-en").activity, .checking)
        unlink(bench.glossary.path("zh", "en").path)
        await pack.load()
        TestKit.expect(PackFiles.exists(bench.glossary.path("zh", "en")), "a check changes no file")
        TestKit.expectEqual(bench.row("zh-en").activity, .checking, "still being checked")
        pack.cancel(.glossary("zh-en"))
        await task?.value
        // Removing and putting back say "checking" too, and are changes.
        let gate = Gate()
        unlink(bench.glossary.path("zh", "en").path)
        await pack.refresh()
        // The folder query of the restore: held while the page opens again.
        bench.data.during(query: 1) {
            while !gate.opened { try await Task.sleep(nanoseconds: 2_000_000) }
        }
        let restore = pack.press(.glossary("zh-en"))
        TestKit.expectEqual(bench.row("zh-en").activity, .checking)
        try? await Task.sleep(nanoseconds: 100_000_000)
        await pack.load()
        TestKit.expect(!PackFiles.exists(bench.glossary.path("zh", "en")), "copied under a running restore")
        gate.open()
        await restore?.value
        TestKit.expect(PackFiles.exists(bench.glossary.path("zh", "en")))
    }

    TestKit.test("packs page: Cancel stops the whole import of language packs, and counts no failure") {
        // The queries of an import: the list, then for each pack the folder to use and the same one
        // before it is put in place (the list is read again between two packs).
        for (query, imported) in [(3, 0), (6, 1)] {
            let bench = Bench()
            await bench.controller.load()
            let controller = bench.controller
            let packs = [("zh", "ja", UInt32(1), testGlossary("zh", "ja", version: 1)),
                         ("zh", "ko", UInt32(1), testGlossary("zh", "ko", version: 1)),
                         ("zh", "fr", UInt32(1), testGlossary("zh", "fr", version: 1))]
            let waiting = Gate()
            bench.data.during(query: query) {
                waiting.open()
                try await Task.sleep(nanoseconds: 5_000_000_000)
            }
            let task = controller.importPackage(bench.packPackage(packs), from: .glossary)
            TestKit.expect(await eventually { waiting.opened })
            let cancelled = packs[imported].0 + "-" + packs[imported].1
            TestKit.expectEqual(bench.row(cancelled).button, .cancel, cancelled)
            TestKit.expect(controller.press(.glossary(cancelled)) == nil)
            await task?.value
            TestKit.expectEqual(controller.installedTargets(of: "zh"), imported == 0 ? [] : ["ja"], "nothing after the cancelled one")
            TestKit.expectEqual(keys(bench.row(cancelled).note), ["offline.cancelled"])
            TestKit.expectEqual(bench.notice, .lines((imported == 0 ? [] : [.key("offline.packs_imported", args: ["1"])])
                                                     + [.key("offline.cancelled")]), "not a failure, and not 'nothing newer'")
            TestKit.expectEqual(bench.events, imported == 0 ? [] : [.installed(.glossary("zh-ja"))])
        }
        // Pressed too late for its own pack: that one stays, the rest do not come.
        let bench = Bench()
        await bench.controller.load()
        let controller = bench.controller
        bench.data.during(query: 3) { await MainActor.run { controller.cancel(.glossary("zh-ja")) } }
        await controller.importPackage(bench.packPackage([("zh", "ja", 1, testGlossary("zh", "ja", version: 1)),
                                                         ("zh", "ko", 1, testGlossary("zh", "ko", version: 1))]),
                                       from: .glossary)?.value
        TestKit.expectEqual(controller.installedTargets(of: "zh"), ["ja"])
        TestKit.expectEqual(bench.notice, .lines([.key("offline.packs_imported", args: ["1"]), .key("offline.cancelled")]))
    }

    TestKit.test("packs page: after Cancel the row is idle at once, also when the input method no longer answers") {
        let bench = Bench()
        await bench.controller.load()
        let controller = bench.controller
        let pack = testGlossary("zh", "ja", version: 1), model = testBytes(300_000)
        bench.publishPacks([("zh", "ja", 1, pack)])
        bench.release.server.put("glossary/zh-ja.v1.gloss", ServedFile(body: pack, stallAfter: 50))
        bench.release.publish(translatorManifest(version: 4, model: packFile("m4.gguf", model)), at: "translator/translator.json")
        bench.release.server.put("translator/m4.gguf", ServedFile(body: model, stallAfter: 50))
        for (subject, file) in [(PackSubject.glossary("zh-ja"), "glossary/zh-ja.v1.gloss"), (.translator, "translator/m4.gguf")] {
            @MainActor func activity() -> PackActivity? {
                subject == .translator ? controller.translator.activity : controller.row("zh-ja")?.activity
            }
            let task = controller.press(subject)
            TestKit.expect(await eventually { bench.release.server.requests(file).count > 0 }, file)
            // The next question is the one after Cancel: no answer until the gate opens.
            let answer = Gate(), asked = Gate()
            bench.data.during(query: 1) {
                asked.open()
                let end = Date().addingTimeInterval(10)
                while !answer.opened && Date() < end { try await Task.sleep(nanoseconds: 2_000_000) }
            }
            controller.cancel(subject)
            TestKit.expect(await eventually { asked.opened }, "the list is read again")
            TestKit.expect(await eventually(timeout: 2) { activity() == .idle }, "\(file): still \(String(describing: activity()))")
            TestKit.expect(!controller.isBusy, file)
            answer.open()
            await task?.value
        }
        TestKit.expectEqual(keys(bench.row("zh-ja").note), ["learning.cancelled"])
        TestKit.expectEqual(keys(controller.translator.note), ["learning.cancelled"])
    }

    TestKit.test("packs page: while the built-in packs are copied, changes of packs wait") {
        let bench = Bench(builtins: true)
        let pack = bench.controller
        await pack.load()
        let gate = Gate()
        pack.beforeSeeding = { gate.wait() }

        let first = Task { await pack.load() }
        TestKit.expect(await eventually { gate.entered == 1 })
        let second = Task { await pack.load() }
        pack.askRemove(.glossary("zh-en"))
        let removal = pack.answer(true)
        try? await Task.sleep(nanoseconds: 200_000_000)
        TestKit.expectEqual(gate.entered, 1, "two copyings at once")
        TestKit.expect(PackFiles.exists(bench.glossary.path("zh", "en")), "removed while the packs were being copied")
        gate.open()
        await first.value
        await second.value
        await removal?.value
        TestKit.expect(!PackFiles.exists(bench.glossary.path("zh", "en")))
        TestKit.expectEqual(gate.entered, 2)

        // An import decides what is newer only after the copying: v1 must not replace the built-in v2.
        gate.close()
        unlink(bench.glossary.path("en", "zh").path)
        await pack.refresh()
        let third = Task { await pack.load() }
        TestKit.expect(await eventually { gate.entered == 3 })
        let importing = pack.importPackage(bench.packPackage([("en", "zh", 1, testGlossary("en", "zh", version: 1))]), from: .glossary)
        try? await Task.sleep(nanoseconds: 200_000_000)
        gate.open()
        await third.value
        await importing?.value
        TestKit.expectEqual(bench.row("en-zh").installed?.version, 2)
        TestKit.expectEqual(bench.notice, .lines([.key("offline.packs_none")]))
    }

    TestKit.test("packs page: a failure of the copying of built-in packs stays said after a refresh") {
        let bench = Bench(builtins: true)
        // A folder where a pack belongs: it cannot be copied there.
        let blocked = bench.glossary.path("zh", "en")
        try? FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        await bench.controller.load()
        TestKit.expectEqual(keys(bench.controller.problem), ["learning.failed_disk"])
        await bench.controller.refresh()
        TestKit.expectEqual(keys(bench.controller.problem), ["learning.failed_disk"])
        try? FileManager.default.removeItem(at: blocked)
        await bench.controller.load()
        TestKit.expectEqual(bench.controller.problem, nil)
    }

    TestKit.test("packs page: every message has a text in both languages, with the values put in") {
        let directory = URL(fileURLWithPath: TestKit.stagedStringsDirectory)
        let source = readText(TestKit.repositoryRoot + "/mac/settings/Sources/Core/PackLogic.swift")
        let pattern = try! NSRegularExpression(pattern: #""((?:learning|offline|voice|lang|mac)\.[a-z0-9_.]*)""#)
        var used = Set(pattern.matches(in: source, range: NSRange(source.startIndex..., in: source)).map {
            String(source[Range($0.range(at: 1), in: source)!])
        })
        used.remove("lang.")  // completed by the language code
        used.formUnion(GlossaryCatalog.pairs.map { "lang." + $0.target })
        used.formUnion(["glossary", "translator", "voice"].map { "offline.kind_" + $0 })
        used.subtract(["offline.kind_"])
        TestKit.expect(used.count > 45, "\(used.count)")
        let errors: [PackError] = [.notFound, .network, .invalid, .disk(28), .unreadable, .ambiguous, .cancelled, .needsApp("9"),
                                   .unsupportedModel, .moving, .busy, .stateUnreadable(path: "/p")]
        for language in ["zh-CN", "en-US"] {
            let strings = UIStrings.load(language: language, from: directory)
            for key in used.sorted() { TestKit.expect(strings.resolution(of: key).layer != nil, "\(key) has no text in \(language)") }
            for error in errors {
                for subject in [PackSubject.glossary("zh-en"), .translator, .voice(.qwen)] {
                    for importing in [false, true] {
                        let text = PackController.text(for: error, subject: subject, importing: importing).resolve(strings)
                        TestKit.expect(!text.isEmpty && !text.contains("{") && !keys(.literal(text)).contains(text), "\(error) \(language): \(text)")
                        TestKit.expect(text.range(of: #"^[a-z]+\.[a-z_]+"#, options: .regularExpression) == nil, text)
                    }
                }
            }
            let row = PackRow(source: "zh", target: "ja", installed: InstalledGlossary(version: 2, entries: 40834, size: 1_753_279),
                              note: .key("learning.latest"))
            let status = row.status.resolve(strings)
            TestKit.expect(status.contains("v2") && status.contains("1.7") && status.contains("40834") && !status.contains("{"), status)
            let older = LocalText.key("offline.older", args: ["3", "5"]).resolve(strings)
            TestKit.expect(older.contains("v3") && older.contains("v5"), older)
            let wrong = LocalText.key("offline.wrong_kind", named: ["0": .key("offline.kind_voice"),
                                                                    "1": PackController.place(of: .voice)]).resolve(strings)
            TestKit.expect(!wrong.contains("{") && wrong.contains(strings("offline.kind_voice")) && wrong.contains(strings("nav.voice")), wrong)
        }
    }
}
