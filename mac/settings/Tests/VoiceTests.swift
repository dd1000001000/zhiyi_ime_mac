// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Voice input page (Windows 1.8.2): its keys (Core/SchemaVoice.swift), when voice input may be
// on, what the models' buttons, downloads and offline packages do (Core/VoiceLogic.swift: nothing to
// the choice or the switch, R5), and the way to the microphone's pane. The downloads themselves are PackLogicTests.swift, the voice
// key SwitchKeyTests.swift, what the engine reads VoiceOracleTests (SwitchKeyOracleTests.swift).
// Nothing here touches a microphone, and no pane is opened.

import Darwin
import Foundation

/// The page's objects, in the app's order, over a data folder and a release server of their own.
@MainActor
private final class VoicePageBench {
    let fixture: Fixture
    let release = TestRelease()
    let data = PackFolder()
    let packs: PackController
    let learning: LearningController
    let voice: VoiceController
    /// The addresses given to the opener, and what it answers.
    var opened: [URL] = []
    var opens = true

    var model: ConfigModel { fixture.model }

    private init(fixture: Fixture, available: Bool) {
        self.fixture = fixture
        packs = PackController(folder: data, application: PackApplication(), appVersion: "1.7.4", trust: release.trust)
        packs.downloader.retryDelay = .milliseconds(1)
        packs.downloader.idleTimeout = 5
        learning = LearningController(model: fixture.model, packs: packs, hasTranslator: true)
        var record: (@MainActor (URL) -> Bool)?
        voice = VoiceController(model: fixture.model, packs: packs, available: available, openPane: { record?($0) ?? false })
        record = { [unowned self] url in
            opened.append(url)
            return opens
        }
    }

    deinit { release.server.stop() }

    static func make(installed: [VoiceModelKind] = [], available: Bool = true, voice: [String: JSONValue] = [:],
                     load: Bool = true) async -> VoicePageBench {
        var document = ConfigSchema.defaultDocument()
        for (name, value) in voice { document = document.setting(["voice", name], to: value) }
        let bench = VoicePageBench(fixture: await Fixture.make(initial: document), available: available)
        for kind in installed { bench.install(kind, version: 1) }
        if load { await bench.packs.load() }
        return bench
    }

    /// An installed model, as ModelStore records it.
    func install(_ kind: VoiceModelKind, version: Int) {
        let folder = data.current.appendingPathComponent("local/\(kind.folderName)", isDirectory: true)
        for (name, bytes) in voiceFiles(kind, size: 20) { writeData(bytes, to: folder.appendingPathComponent("v\(version)/\(name)")) }
        writeData(Data(#"{"version":\#(version),"dir":"v\#(version)"}"#.utf8), to: folder.appendingPathComponent("voice.json"))
    }

    func publish(_ kind: VoiceModelKind, version: Int) {
        let files = voiceFiles(kind, size: 300, seed: UInt64(version * 100))
        release.publish(voiceManifest(version: version, files: files.map { packFile($0.0, $0.1) }), at: "voice/" + kind.manifestName)
        for (name, bytes) in files { release.server.put("voice/" + name, bytes) }
    }

    func package(_ kind: VoiceModelKind, version: Int, damaged: Bool = false) -> URL {
        let files = voiceFiles(kind, size: 300, seed: UInt64(version * 100))
        // Damaged: the same sizes, another content, so the manifest's hashes do not match.
        let written = damaged ? files.map { ($0.0, Data($0.1.map { $0 ^ 0xFF })) } : files
        return release.package(voiceManifest(version: version, files: files.map { packFile($0.0, $0.1) }),
                               name: kind.manifestName, files: written)
    }

    var on: Bool { model.bool("voice.enable") }
    var chosen: String { model.string("voice.model") }
    /// Whether the model takes voice input as it is wanted: "on" needs the chosen model and the
    /// program (there is no switch of its own any more, the Models page's voice row writes it).
    func canTurnOn() -> Bool {
        !VoiceRules.refuses(settingKey: VoiceKeys.enable, to: .bool(true), in: model.document, gate: model.voiceGate)
    }
    func choose(_ kind: VoiceModelKind) { model.set("voice.model", .string(kind.rawValue)) }

    /// The patches sent so far, together: what the input method's file got.
    func sent() async -> JSONValue {
        await fixture.settle()
        return await fixture.backend.receivedPatches.reduce(JSONValue.object([:])) { MergePatch.apply($1, to: $0) }
    }
}

private func noteKeys(_ notes: [LocalText]) -> [String] {
    notes.compactMap { if case let .key(key, _, _) = $0 { return key } else { return nil } }
}

@MainActor
func registerVoiceTests() {
    let sources = { TestKit.repositoryRoot + "/mac/settings/Sources/" }

    TestKit.test("voice: the page's menus are the Windows program's, each entry with its own value") {
        let windows = readText(TestKit.repositoryRoot + "/settings/editor_voice_panel.cc")
        func list(_ name: String) -> [String] {
            let body = firstMatch(#"\b\#(name)\[\] = \{([^}]*)\}"#, in: windows)?[1] ?? ""
            return allMatches(#""([^"]*)""#, in: body).map { $0[1] }
        }
        TestKit.expectEqual(ConfigSchema.voiceLanguages, list("kLanguages"))
        // The languages and how the key is pressed are menus of the Voice input page (Windows 1.8.2:
        // the key moved there from the Keys page).
        let page = readText(sources() + "App/VoicePage.swift")
        let entries = allMatches(#"Text\(text\.tr\("(voice\.lang_[a-z_]+)"\)\)\.tag\("([^"]+)"\)"#, in: page).map { [$0[1], $0[2]] }
        TestKit.expectEqual(entries, zip(list("kLanguageLabels"), list("kLanguages")).map { [$0, $1] })
        TestKit.expectEqual(ConfigSchema.voiceModels, ["sensevoice", "qwen3-asr"])
        TestKit.expectEqual(allMatches(#"Text\(text\.tr\("keys\.voice_(\w+)"\)\)\.tag\("(\w+)"\)"#, in: page).map { [$0[1], $0[2]] },
                            [["tap", "tap"], ["hold", "hold"]])
        TestKit.expect(!readText(sources() + "App/KeysPage.swift").contains("voice.key_mode"))
        TestKit.expectEqual(ConfigSchema.voiceKeyModes, ["tap", "hold"])
        TestKit.expectEqual(PageRegistry.info(for: .voice).configKeys, ConfigSchema.voicePageSpecs.map(\.key))
        TestKit.expect(PageRegistry.info(for: .voice).configKeys.contains(VoiceKeys.keyMode))
        // Off until the user turns it on.
        TestKit.expectEqual(ConfigSchema.spec(for: VoiceKeys.enable)?.defaultValue, .bool(false))
    }

    TestKit.test("voice: whether the input method around the program can recognize") {
        let root = makeTemporaryDirectory("voicehost").appendingPathComponent("Zhiyi.app", isDirectory: true)
        let contents = root.appendingPathComponent("Contents", isDirectory: true)
        let settings = contents.appendingPathComponent("Helpers/ZhiyiSettings.app", isDirectory: true)
        writeData(Data("x".utf8), to: settings.appendingPathComponent("Contents/x"))
        let host = InputMethodHost(url: root, bundleIdentifier: "test.ime", channel: "")
        let application = PackApplication(settingsBundle: settings)
        let worker = contents.appendingPathComponent("Helpers/zhiyi-asr-worker")
        let runtime = contents.appendingPathComponent("Frameworks/libonnxruntime.dylib")
        func can() -> Bool { VoiceController.hasRecognizer(host: host, application: application) }
        TestKit.expect(!can(), "neither")
        writeData(Data("lib".utf8), to: runtime)
        TestKit.expect(!can(), "the runtime alone (a build with the recommendation model and no voice)")
        writeData(Data("#!/bin/sh\n".utf8), to: worker)
        chmod(worker.path, 0o644)
        TestKit.expect(!can(), "the worker is not executable")
        chmod(worker.path, 0o755)
        TestKit.expect(can())
        try? FileManager.default.removeItem(at: runtime)
        TestKit.expect(!can(), "the worker without the runtime")
        // A runtime that is a link to the versioned library counts.
        writeData(Data("lib".utf8), to: runtime.deletingLastPathComponent().appendingPathComponent("libonnxruntime.1.dylib"))
        try? FileManager.default.createSymbolicLink(atPath: runtime.path, withDestinationPath: "libonnxruntime.1.dylib")
        TestKit.expect(can())
        // Not inside an input method: it cannot tell, and does not grey.
        TestKit.expect(VoiceController.hasRecognizer(host: nil, application: PackApplication()))
        // The input method starts the worker at this place and the runtime is put at that one.
        let recognizer = readText(TestKit.repositoryRoot + "/mac/voice/remote_recognizer.cc")
        TestKit.expect(recognizer.contains(#""../Helpers/zhiyi-asr-worker""#), "the input method's own path to the worker")
        let cmake = readText(TestKit.repositoryRoot + "/mac/voice/CMakeLists.txt")
        TestKit.expect(cmake.contains("Frameworks/libonnxruntime.dylib"))
    }

    TestKit.test("voice: it is not turned on without the chosen model, and can always be turned off") {
        let empty = await VoicePageBench.make()
        TestKit.expect(!empty.canTurnOn(), "no model")
        TestKit.expect(!empty.model.set("voice.enable", .bool(true)))
        TestKit.expectEqual(empty.model.request("voice.enable", .bool(true)), .refused, "what the switch does")
        TestKit.expect(!empty.on)
        let nothing = await empty.sent()
        TestKit.expectEqual(nothing, .object([:]))
        // The other model installed does not count.
        let other = await VoicePageBench.make(installed: [.qwen])
        TestKit.expect(!other.canTurnOn() && !other.model.set("voice.enable", .bool(true)))
        // On in the file with no model (copied settings): shown as it is, and nothing written until
        // the user changes it. "Now using" says the model is not downloaded (ModelsTests).
        let stored = await VoicePageBench.make(voice: ["enable": .bool(true)])
        TestKit.expect(stored.on)
        TestKit.expectEqual(stored.voice.notes, [])
        let untouched = await stored.sent()
        TestKit.expectEqual(untouched, .object([:]), "opening the page changes nothing")
        TestKit.expect(stored.canTurnOn(), "to turn it off")
        TestKit.expect(stored.model.set("voice.enable", .bool(false)))
        TestKit.expect(!stored.canTurnOn() && !stored.model.set("voice.enable", .bool(true)))
        // With the model.
        let ready = await VoicePageBench.make(installed: [.senseVoice])
        TestKit.expect(ready.canTurnOn())
        TestKit.expect(ready.model.set("voice.enable", .bool(true)))
        TestKit.expectEqual(ready.voice.notes, [])
        let written = await ready.sent()
        TestKit.expectEqual(written, .object(["voice": .object(["enable": .bool(true)])]))
        // Before the data folder is read nothing is known to be installed.
        let unread = await VoicePageBench.make(installed: [.senseVoice], load: false)
        TestKit.expect(!unread.canTurnOn() && !unread.model.set("voice.enable", .bool(true)))
        // ... and a choice of model then leaves the switch as it is.
        let unreadOn = await VoicePageBench.make(voice: ["enable": .bool(true)], load: false)
        unreadOn.choose(.qwen)
        TestKit.expect(unreadOn.on, "unknown is not missing")
        TestKit.expectEqual(unreadOn.voice.notes, [], "nothing is said about a model that was not looked for")
    }

    // Windows 1.8.2 (R7): the choice and the switch are independent; choosing a model that is not
    // downloaded no longer turns voice input off (the page says the model is missing instead).
    TestKit.test("voice: choosing a model leaves the switch as it is") {
        let bench = await VoicePageBench.make(installed: [.senseVoice], voice: ["enable": .bool(true)])
        bench.choose(.qwen)
        TestKit.expect(bench.on && bench.chosen == "qwen3-asr")
        let written = await bench.sent()
        TestKit.expectEqual(written.value(at: ["voice", "enable"]), nil)
        bench.choose(.senseVoice)
        TestKit.expect(bench.on)
        let off = await VoicePageBench.make(installed: [.senseVoice, .qwen])
        off.choose(.qwen)
        TestKit.expect(!off.on && off.chosen == "qwen3-asr")
    }

    // Windows 1.8.2 (R5): a download or an update turns nothing on and chooses nothing; a removed
    // model is the Models page's fallback (R6, ModelsTests), so nothing changes here.
    TestKit.test("voice: a downloaded, updated or removed model changes no setting of the page") {
        let bench = await VoicePageBench.make()
        bench.publish(.senseVoice, version: 3)
        TestKit.expectEqual(bench.voice.shownModels, [.senseVoice, .qwen])
        TestKit.expect(bench.voice.canPress(.senseVoice) && !bench.voice.canRemove(.senseVoice) && !bench.voice.canUse(.senseVoice))
        await bench.packs.press(.voice(.senseVoice))?.value
        TestKit.expectEqual(bench.packs.voices[.senseVoice]?.installed?.version, 3)
        TestKit.expect(!bench.on, "a download does not turn it on")
        TestKit.expect(bench.voice.inUse(.senseVoice), "SenseVoice is the choice, and is here now")
        var written = await bench.sent()
        TestKit.expectEqual(written, .object([:]))
        // Check, then an update, while it is on.
        TestKit.expect(bench.model.set("voice.enable", .bool(true)))
        await bench.packs.press(.voice(.senseVoice))?.value
        TestKit.expectEqual(bench.packs.voices[.senseVoice]?.button, .check)
        bench.publish(.senseVoice, version: 4)
        await bench.packs.press(.voice(.senseVoice))?.value
        TestKit.expectEqual(bench.packs.voices[.senseVoice]?.button, .update(version: "4"))
        await bench.packs.press(.voice(.senseVoice))?.value
        TestKit.expectEqual(bench.packs.voices[.senseVoice]?.installed?.version, 4)
        TestKit.expect(bench.on)
        // The other model coming and going changes nothing; it is offered with "Use this".
        bench.publish(.qwen, version: 3)
        await bench.packs.press(.voice(.qwen))?.value
        TestKit.expect(bench.on && bench.chosen == "sensevoice")
        TestKit.expect(bench.voice.canUse(.qwen) && !bench.voice.canUse(.senseVoice))
        bench.packs.askRemove(.voice(.qwen))
        await bench.packs.answer(true)?.value
        TestKit.expect(bench.packs.voices[.qwen]?.installed == nil && bench.on)
        // The chosen one removed: asked by name, and nothing changes here.
        TestKit.expect(bench.voice.canRemove(.senseVoice))
        bench.packs.askRemove(.voice(.senseVoice))
        TestKit.expectEqual(bench.packs.question?.text, .filled("voice.remove_model_confirm", [.shortName(.key("models.row_sensevoice"))]))
        await bench.packs.answer(true)?.value
        TestKit.expect(bench.packs.voices[.senseVoice]?.installed == nil)
        written = await bench.sent()
        TestKit.expectEqual(written.value(at: ["voice", "model"]), nil)
    }

    // Decision of the 1.8.3 sync: an imported package no longer makes its model the chosen one, as a
    // download does not (R5).
    TestKit.test("voice: an offline package brings its model and changes no setting") {
        for kind in VoiceModelKind.allCases {
            let bench = await VoicePageBench.make(installed: [.senseVoice], voice: ["enable": .bool(true)])
            await bench.packs.importPackage(bench.package(kind, version: 2), from: .voice)?.value
            TestKit.expectEqual(bench.packs.voices[kind]?.installed?.version, 2)
            TestKit.expect(bench.on && bench.chosen == "sensevoice", kind.rawValue)
            let written = await bench.sent()
            TestKit.expectEqual(written, .object([:]), kind.rawValue)
        }
        // The same version of an installed model: nothing to install.
        let same = await VoicePageBench.make(installed: [.senseVoice])
        await same.packs.importPackage(same.package(.qwen, version: 2), from: .voice)?.value
        await same.packs.importPackage(same.package(.qwen, version: 2), from: .voice)?.value
        TestKit.expectEqual(same.packs.notice?.text, .key("offline.same", args: ["2"]))
        // A package whose files do not match: nothing is installed, and nothing else touched.
        let failed = await VoicePageBench.make(installed: [.senseVoice], voice: ["enable": .bool(true)])
        await failed.packs.importPackage(failed.package(.qwen, version: 2, damaged: true), from: .voice)?.value
        TestKit.expect(failed.packs.voices[.qwen]?.installed == nil)
        TestKit.expect(failed.on && failed.chosen == "sensevoice")
        TestKit.expect(failed.packs.voices[.senseVoice]?.installed != nil, "the other model is not touched")
    }

    TestKit.test("voice: where nothing can recognize the controls are greyed, and what is there can be removed") {
        let bench = await VoicePageBench.make(installed: [.senseVoice], available: false)
        TestKit.expectEqual(noteKeys(bench.voice.notes), ["mac.voice.no_recognizer"])
        // The switch and the model are the Models page's voice row, which offers no built-in model
        // then (ModelsTests); the two settings under it are greyed.
        for key in ["voice.language", "voice.itn"] {
            TestKit.expect(!bench.model.isEnabled(key), key)
        }
        TestKit.expect(bench.model.isEnabled("voice.key_mode"), "the Keys page keeps what is set")
        TestKit.expect(!bench.model.set("voice.enable", .bool(true)))
        TestKit.expect(!bench.voice.canPress(.senseVoice) && !bench.voice.canPress(.qwen) && !bench.voice.canImport)
        TestKit.expect(bench.voice.canRemove(.senseVoice))
        bench.publish(.senseVoice, version: 3)
        // An install by other means (an event) does not turn it on either.
        bench.packs.events?(.installed(.voice(.senseVoice)))
        TestKit.expect(!bench.on)
        // On in the file: it can still be turned off, and only the recognizer is mentioned.
        let stored = await VoicePageBench.make(available: false, voice: ["enable": .bool(true)])
        TestKit.expectEqual(noteKeys(stored.voice.notes), ["mac.voice.no_recognizer"])
        TestKit.expect(stored.model.isEnabled("voice.enable"))
        TestKit.expect(stored.model.set("voice.enable", .bool(false)))
        let usable = await VoicePageBench.make(installed: [.senseVoice])
        for key in ["voice.language", "voice.itn"] {
            TestKit.expect(usable.model.isEnabled(key), key)
        }
        TestKit.expect(usable.voice.canImport && usable.voice.canPress(.senseVoice))
    }

    TestKit.test("voice: where nothing can recognize, a model that is not the chosen one can be removed too") {
        let bench = await VoicePageBench.make(installed: [.senseVoice, .qwen], available: false)
        TestKit.expect(!bench.model.isEnabled("voice.language"), "its settings wait")
        TestKit.expectEqual(bench.voice.shownModels, [.senseVoice, .qwen])
        TestKit.expect(!bench.voice.canPress(.qwen) && bench.voice.canRemove(.qwen) && !bench.voice.canUse(.qwen))
        bench.packs.askRemove(.voice(.qwen))
        await bench.packs.answer(true)?.value
        TestKit.expect(bench.packs.voices[.qwen]?.installed == nil)
        TestKit.expectEqual(bench.voice.shownModels, [.senseVoice, .qwen], "both rows always (voice.js)")
        // What an unfinished install left counts too.
        writeData(Data("x".utf8), to: bench.data.current.appendingPathComponent("local/voice-qwen3-asr/download/a/part"))
        await bench.packs.refresh()
        TestKit.expect(bench.voice.canRemove(.qwen))
    }

    // voice_model_view: the short name, "(recommended)" for SenseVoice, and "current choice" for the
    // downloaded choice; "Use this" for a downloaded model that is not the choice.
    TestKit.test("voice: the model rows say which is recommended and which is in use") {
        let bench = await VoicePageBench.make(installed: [.senseVoice, .qwen])
        let sense = LocalText.joined([.shortName(.key("models.row_sensevoice")), .key("voice.recommended")], separator: "")
        TestKit.expectEqual(bench.voice.rowName(.senseVoice), .joined([sense, .key("voice.in_use")], separator: " · "))
        TestKit.expectEqual(bench.voice.rowName(.qwen), .joined([.shortName(.key("models.row_qwen"))], separator: ""))
        TestKit.expect(bench.voice.canUse(.qwen) && !bench.voice.canUse(.senseVoice))
        let english = UIStrings.load(language: "en-US", from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
        let shown = bench.voice.rowName(.senseVoice).resolve(english)
        TestKit.expect(!shown.contains("(") || shown.contains(english("voice.recommended").trimmingCharacters(in: .whitespaces)), shown)
        bench.choose(.qwen)
        TestKit.expectEqual(bench.voice.rowName(.senseVoice), sense)
        TestKit.expect(bench.voice.inUse(.qwen) && bench.voice.canUse(.senseVoice))
        TestKit.expectEqual(bench.voice.hintKey(.senseVoice), "voice.model_hint")
        TestKit.expectEqual(bench.voice.hintKey(.qwen), "voice.model_hint_qwen")
        // One at a time: while one is fetched the other waits (voice.other_busy) and nothing is chosen.
        bench.publish(.qwen, version: 3)
        await bench.packs.press(.voice(.qwen))?.value  // Check
        let update = bench.packs.press(.voice(.qwen))
        TestKit.expect(bench.voice.otherBusy(.senseVoice) && !bench.voice.canPress(.senseVoice) && !bench.voice.canUse(.senseVoice))
        await update?.value
        TestKit.expect(!bench.voice.otherBusy(.senseVoice))
    }

    TestKit.test("voice: while a voice package is being opened, no model's button but Cancel") {
        let bench = await VoicePageBench.make(installed: [.senseVoice])
        TestKit.expect(bench.voice.canPress(.senseVoice) && bench.voice.canPress(.qwen))
        let task = bench.packs.importPackage(makeTemporaryDirectory("no package"), from: .voice)
        TestKit.expectEqual(bench.packs.voices[.qwen]?.button, .download)
        TestKit.expect(!bench.voice.canPress(.qwen), "Download")
        TestKit.expect(!bench.voice.canPress(.senseVoice), "Check")
        await task?.value
        TestKit.expect(bench.voice.canPress(.senseVoice) && bench.voice.canPress(.qwen))
        // The model being copied keeps its Cancel.
        bench.data.during(query: 3) {
            await MainActor.run {
                TestKit.expectEqual(bench.packs.voices[.qwen]?.button, .cancel)
                TestKit.expect(bench.voice.canPress(.qwen), "Cancel")
                TestKit.expect(!bench.voice.canPress(.senseVoice))
            }
        }
        await bench.packs.importPackage(bench.package(.qwen, version: 2), from: .voice)?.value
        TestKit.expectEqual(bench.packs.voices[.qwen]?.installed?.version, 2)
    }

    TestKit.test("voice: the numbers option is SenseVoice's") {
        let bench = await VoicePageBench.make()
        TestKit.expect(bench.model.isEnabled("voice.itn") && bench.model.isEnabled("voice.language"), "also with no model")
        bench.choose(.qwen)
        TestKit.expect(!bench.model.isEnabled("voice.itn"), "Qwen3-ASR writes numbers as it does")
        TestKit.expectEqual(bench.model.bool("voice.itn"), true, "the setting is kept")
        TestKit.expect(bench.model.isEnabled("voice.language"))
        TestKit.expectEqual(bench.voice.shownModels, [.senseVoice, .qwen])
    }

    TestKit.test("voice: while a model is fetched its Cancel stays, and the import waits") {
        let bench = await VoicePageBench.make(installed: [.senseVoice])
        bench.publish(.qwen, version: 3)
        bench.choose(.qwen)
        let task = bench.packs.press(.voice(.qwen))
        // The row stays usable while a model is fetched, as the Windows page's.
        TestKit.expect(bench.model.isEnabled("plugins.voice"))
        TestKit.expect(!bench.canTurnOn() && !bench.voice.canImport)
        TestKit.expect(bench.voice.canPress(.qwen), "Cancel")
        await task?.value
        TestKit.expect(bench.canTurnOn() && bench.voice.canImport)
        TestKit.expect(!bench.on, "a model that came turns nothing on")
    }

    TestKit.test("voice: the microphone pane is opened only when asked, by what the window gives") {
        let bench = await VoicePageBench.make()
        TestKit.expectEqual(bench.opened, [])
        bench.voice.openMicrophoneSettings()
        TestKit.expectEqual(bench.opened.map(\.absoluteString),
                            ["x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"])
        TestKit.expect(!bench.voice.paneFailed)
        bench.opens = false
        bench.voice.openMicrophoneSettings()
        TestKit.expect(bench.voice.paneFailed)
        // Without an opener (every test, the alert tests) nothing is opened.
        let model = ConfigModel(backend: FakeBackend(), scheduler: ManualScheduler())
        let silent = VoiceController(model: model, packs: PackController(folder: PackFolder(), application: PackApplication(),
                                                                        appVersion: "1.7.4"), available: true)
        silent.openMicrophoneSettings()
        TestKit.expect(silent.paneFailed)
        let app = readText(sources() + "App/SettingsApp.swift")
        TestKit.expect(app.contains("openPane: { NSWorkspace.shared.open($0) }"), "the window opens it")
        TestKit.expect(app.contains("VoiceController.hasRecognizer(host: host, application: application)"))
        TestKit.expectEqual(readText(sources() + "App/VoiceViews.swift").components(separatedBy: "voice.openMicrophoneSettings()").count, 2)
    }

    TestKit.test("voice: this program never asks for the microphone and never looks the permission up") {
        let forbidden = #"import AVF|import AVKit|import AVFoundation|AVCapture|AVAudio|requestRecordPermission|requestAccess\(for|authorizationStatus|AudioQueue|AudioUnit|CoreAudio|SFSpeech"#
        var files = 0
        for folder in ["Core", "App"] {
            for file in (try? FileManager.default.contentsOfDirectory(atPath: sources() + folder)) ?? [] where file.hasSuffix(".swift") {
                files += 1
                let source = readText(sources() + folder + "/" + file)
                TestKit.expect(firstMatch(forbidden, in: source) == nil, "\(file): \(firstMatch(forbidden, in: source)?[0] ?? "")")
            }
        }
        TestKit.expect(files > 40, "read \(files) sources")
        TestKit.expect(firstMatch(forbidden, in: "AVCaptureDevice.requestAccess(for: .audio)") != nil)
        let plist = readText(TestKit.repositoryRoot + "/mac/settings/Info.plist.template")
        TestKit.expect(plist.contains("CFBundleIdentifier") && !plist.contains("NSMicrophoneUsageDescription"))
    }

    TestKit.test("voice: the text in the input box needs no other setting, and a restore leaves it (Windows 1.9.4, #117)") {
        // No model, voice input off, nothing that recognizes: still a setting of its own.
        let bench = await VoicePageBench.make(available: false)
        TestKit.expectEqual(bench.model.bool("voice.text_in_box"), false)
        TestKit.expect(bench.model.isEnabled("voice.text_in_box"))
        TestKit.expect(bench.model.set("voice.text_in_box", .bool(true)))
        // Restore defaults is the voice key's and how it is pressed (voice.js).
        let editor = SwitchKeysEditor()
        TestKit.expect(editor.restoreDefaults(on: .voice, in: bench.model))
        await editor.checking?.value
        TestKit.expectEqual(bench.model.bool("voice.text_in_box"), true)
        // Its row is below the shortcut's.
        let page = readText(sources() + "App/VoicePage.swift")
        let places = ["SwitchKeysCard(page: .voice)", "text.tr(\"voice.text_in_box\")", "VoiceModelRows()"].map { page.range(of: $0)?.lowerBound }
        TestKit.expect(places.allSatisfy { $0 != nil } && places[0]! < places[1]! && places[1]! < places[2]!)
    }

    TestKit.test("voice: the key line shows the key of the Keys page") {
        let english = UIStrings.load(language: "en-US", from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
        let bench = await VoicePageBench.make()
        TestKit.expectEqual(bench.voice.keyName(english), "Not set")
        let editor = SwitchKeysEditor()
        TestKit.expect(editor.choose(.voice, .combo(KeyShortcut.parse("Ctrl+Alt+V")!), in: bench.model))
        TestKit.expectEqual(bench.voice.keyName(english), "Control + Option + V")
        TestKit.expect(editor.choose(.voice, .tap(.option, .right), in: bench.model))
        TestKit.expectEqual(bench.voice.keyName(english), "Right Option")
        await editor.checking?.value
    }

    TestKit.test("voice: in the app, the downloads' events reach the Models page's rules") {
        let fixture = await Fixture.make(initial: ConfigSchema.defaultDocument().setting(["learning", "translator"], to: .bool(true))
            .setting(["learning", "translator_device"], to: .string("metal")))
        let folder = makeTemporaryDirectory("voicefiles")
        let files = UserFiles(requester: fixture.backend, staging: StagingArea(root: folder.appendingPathComponent("staging")),
                              folders: InMemoryFolderMemory(), model: fixture.model, phraseFolder: PackFolder(folder),
                              hasRecognizer: false)
        files.packs.events?(.installed(.translator))
        TestKit.expect(fixture.model.bool("learning.translator"), "nothing turned on or off by a download")
        files.packs.events?(.removed(.translator))
        TestKit.expect(!fixture.model.bool("learning.translator"), "the chosen model removed: R6")
        TestKit.expect(!files.voice.available)
        TestKit.expect(!fixture.model.isEnabled("voice.language"), "the voice settings ask the voice page's rules")
        let root = readText(sources() + "App/RootView.swift")
        for object in [".environmentObject(files.voice)", ".environmentObject(router)", "case .models: ModelsPage()",
                       "case .voice: VoicePage()"] {
            TestKit.expect(root.contains(object), object)
        }
    }

    TestKit.test("voice views: the buttons are greyed by the controller's rules, and the page reads the packs") {
        // SwiftUI draws these buttons itself: no test can click them or ask whether they are greyed.
        let views = readText(sources() + "App/VoiceViews.swift")
        for rule in [".disabled(!voice.canPress(kind))", ".disabled(!voice.canRemove(kind))",
                     ".disabled(!packs.ready || !voice.canImport)", "packs.press(.voice(kind))", "packs.askRemove(.voice(kind))",
                     "chooseOfflinePackage(.voice,", "ForEach(voice.shownModels", "voice.rowName(kind)",
                     "if voice.canUse(kind)", "models.useVoiceModel(kind)", "voice.other_busy"] {
            TestKit.expectEqual(views.components(separatedBy: rule).count, 2, rule)
        }
        let page = readText(sources() + "App/VoicePage.swift")
        for part in ["VoiceNotes()", "SwitchKeysCard(page: .voice)", "VoiceModelRows()", "MicrophoneSection()",
                     "voice.key_empty", "voice.usage", ".modifier(LearningAlerts())", "await packs.load()"] {
            TestKit.expect(page.contains(part), part)
        }
        TestKit.expect(!readText(sources() + "App/ModelsPage.swift").contains("VoiceModelRows()"))
    }
}
