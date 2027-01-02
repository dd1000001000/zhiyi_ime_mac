// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// "Only my own voice" (Core/OwnVoice.swift; Windows 1.9.5, issue #118): the speaker model's package, what
// the page says while something is missing, and the voice sample, which the input method records. The input
// method is the fake backend's; nothing here touches a microphone.

import Foundation

@MainActor
private final class OwnVoiceBench {
    let fixture: Fixture
    let release = TestRelease()
    let data = PackFolder()
    let packs: PackController
    let models: ModelsController
    let own: OwnVoiceController
    var backend: FakeBackend { fixture.backend }

    init(on: Bool = false, status: OwnVoiceStatus = OwnVoiceStatus(detector: true)) async {
        fixture = await Fixture.make(initial: ConfigSchema.defaultDocument().setting(["voice", "own_voice"], to: .bool(on)))
        packs = PackController(folder: data, application: PackApplication(), appVersion: "1.9.5", trust: release.trust)
        packs.downloader.retryDelay = .milliseconds(1)
        packs.downloader.idleTimeout = 5
        models = ModelsController(model: fixture.model, packs: packs,
                                  voice: VoiceController(model: fixture.model, packs: packs, available: true),
                                  hasTranslator: true, requester: fixture.backend, locator: data, pollInterval: .milliseconds(1))
        own = OwnVoiceController(model: fixture.model, packs: packs, requester: fixture.backend, pollInterval: .milliseconds(1))
        await fixture.backend.changeOwnVoice { $0.status = status }
        await packs.load()
        await own.refresh()
    }

    deinit { release.server.stop() }

    static let files = SpeakerModel.requiredFiles.enumerated().map { ($0.element, testBytes(900 + $0.offset, seed: UInt64($0.offset + 3))) }
        + [("LICENSE-test.txt", Data("license".utf8))]
    static func manifest(_ version: Int, files: [(String, Data)] = files) -> Data {
        voiceManifest(version: version, files: files.map { packFile($0.0, $0.1) }, minApp: "1.9.5")
    }
    func publish(_ version: Int) {
        release.publish(Self.manifest(version), at: "voice/" + SpeakerModel.manifestName)
        for (name, bytes) in Self.files { release.server.put("voice/" + name, bytes) }
    }

    /// Waits until the page shows a recording that runs.
    func recording() async {
        for _ in 0..<2000 {
            if own.phase == .recording { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
        TestKit.fail("no recording")
    }
    var asked: [String] { get async { await backend.ownVoiceStore.asked } }
}

@MainActor
func registerOwnVoiceTests() {
    func strings(_ language: String) -> UIStrings {
        UIStrings.load(language: language, from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
    }

    TestKit.test("own voice: the speaker model is a package like the voice models") {
        TestKit.expectEqual(SpeakerModel.requiredFiles.count, 2)
        TestKit.expect(PackManifests.speaker(OwnVoiceBench.manifest(1)) != nil)
        TestKit.expect(PackManifests.speaker(OwnVoiceBench.manifest(1, files: Array(OwnVoiceBench.files.dropFirst()))) == nil, "a file is missing")
        let b = await OwnVoiceBench()
        TestKit.expect(b.packs.ownVoice.installed == nil && b.packs.ownVoice.button == .download)
        b.publish(1)
        let before = await b.fixture.patches().count
        await b.packs.press(.ownVoice)?.value
        TestKit.expectEqual(b.packs.ownVoice.installed?.version, 1)
        let folder = b.data.current.appendingPathComponent("local/voice-own", isDirectory: true)
        TestKit.expect(readData(folder.appendingPathComponent("voice.json")) != nil)
        for (name, bytes) in OwnVoiceBench.files { TestKit.expect(readData(folder.appendingPathComponent("v1/" + name)) == bytes, name) }
        await b.models.reloading?.value
        await b.fixture.settle()
        let patches = await b.fixture.patches()
        TestKit.expect(patches.dropFirst(before).contains("{}"), "the input method is told: \(patches)")
        // A newer one from a file; the same file is not a voice model's nor a language pack's.
        let package = b.release.package(OwnVoiceBench.manifest(2), name: SpeakerModel.manifestName, files: OwnVoiceBench.files)
            .appendingPathComponent(SpeakerModel.manifestName)
        await b.packs.importPackage(package, from: .learning)?.value
        TestKit.expect(b.packs.ownVoice.installed?.version == 1 && b.packs.notice?.text == PackController.wrongKind(.ownVoice))
        b.packs.notice = nil
        await b.packs.importPackage(package, from: .ownVoice)?.value
        TestKit.expectEqual(b.packs.ownVoice.installed?.version, 2)
        // Removing asks, and leaves the sample.
        b.packs.askRemove(.ownVoice)
        TestKit.expect(b.packs.question?.text == .key("voice.own_remove_confirm"), "\(String(describing: b.packs.question))")
        await b.packs.answer(true)?.value
        TestKit.expect(b.packs.ownVoice.installed == nil && !PackFiles.isDirectory(folder.appendingPathComponent("v2")))
    }

    TestKit.test("own voice: what is missing is said only while the switch is on") {
        let off = await OwnVoiceBench()
        TestKit.expect(off.own.missing.isEmpty)
        let on = await OwnVoiceBench(on: true)
        TestKit.expectEqual(on.own.missing, [.key("voice.own_no_model"), .key("voice.own_no_sample")])
        await on.backend.changeOwnVoice { $0.status.sample = true }
        await on.own.refresh()
        TestKit.expectEqual(on.own.missing, [.key("voice.own_no_model")])
        TestKit.expectEqual(on.own.sampleState, .key("voice.own_sample_there"))
    }

    TestKit.test("own voice: a recording is followed, ended, and saved") {
        let b = await OwnVoiceBench()
        await b.backend.changeOwnVoice { $0.longest = 1_000_000 }
        TestKit.expect(b.own.canRecord && b.own.sampleState == .key("voice.own_sample_none") && !b.own.canDelete)
        b.own.record()
        b.own.record()  // a second press does nothing
        await b.recording()
        TestKit.expect(!b.own.canRecord && b.own.canEnd && !b.own.canDelete)
        b.own.finish()
        TestKit.expect(b.own.phase == .saving && !b.own.canEnd && b.own.sampleState == .key("voice.own_saving"))
        b.own.cancel()  // too late
        b.own.leave()
        await b.own.work?.value
        TestKit.expect(b.own.phase == .idle && b.own.hasSample && b.own.canDelete)
        TestKit.expectEqual(b.own.message, OwnVoiceController.Message(text: .key("voice.own_saved")))
        let asked = await b.asked
        TestKit.expect(asked.filter { $0 == "record" }.count == 1 && asked.last == "stop" && !asked.contains("cancel"), "\(asked)")
        // It also ends by itself when it is long enough.
        await b.backend.changeOwnVoice { $0.longest = 3 }
        b.own.record()
        await b.own.work?.value
        TestKit.expectEqual(b.own.message?.text, .key("voice.own_saved"))
    }

    TestKit.test("own voice: Cancel and leaving the page drop a recording; the old sample stays") {
        for leaves in [false, true] {
            let b = await OwnVoiceBench(status: OwnVoiceStatus(sample: true, detector: true))
            await b.backend.changeOwnVoice { $0.longest = 1_000_000 }
            b.own.record()
            await b.recording()
            if leaves { b.own.leave() } else { b.own.cancel() }
            await b.own.work?.value
            TestKit.expect(b.own.phase == .idle && b.own.message == nil && b.own.hasSample)
            let asked = await b.asked
            TestKit.expectEqual(asked.last, "cancel")
        }
        // Left before the first answer: dropped all the same.
        let b = await OwnVoiceBench()
        b.own.record()
        b.own.leave()
        await b.own.work?.value
        let asked = await b.asked
        TestKit.expectEqual(asked.last, "cancel")
        TestKit.expect(!b.own.hasSample)
    }

    TestKit.test("own voice: why a recording failed is said, and only a refused microphone offers its pane") {
        let b = await OwnVoiceBench()
        for code in ["too_short", "not_saved", "no_microphone", "microphone_denied", "microphone_ask", "microphone_failed",
                     "secure_input", "no_detector", "something new"] {
            await b.backend.changeOwnVoice { $0.refusesRecord = code }
            b.own.record()
            await b.own.work?.value
            TestKit.expect(b.own.phase == .idle && b.own.message == OwnVoiceController.failure(code), code)
            TestKit.expectEqual(b.own.message?.opensMicrophone, code == "microphone_denied", code)
            for language in ["zh-CN", "zh-TW", "en-US"] {
                let text = strings(language)
                guard case let .key(key, _, _)? = b.own.message?.text else { return TestKit.fail(code) }
                TestKit.expect(text.resolution(of: key).layer != nil, "\(language) \(key)")
            }
        }
        await b.backend.changeOwnVoice { $0.refusesRecord = ""; $0.failure = "too_short"; $0.longest = 2 }
        b.own.record()
        await b.own.work?.value
        TestKit.expectEqual(b.own.message?.text, .key("voice.own_too_short"))
        // The last result of an earlier recording is no news to a page that opens.
        let later = OwnVoiceController(model: b.fixture.model, packs: b.packs, requester: b.backend)
        await later.refresh()
        TestKit.expectEqual(later.message, nil)
    }

    TestKit.test("own voice: without the speech detector or an answer nothing can be recorded, and the page says why") {
        let b = await OwnVoiceBench(status: OwnVoiceStatus())
        TestKit.expect(!b.own.canRecord && b.own.obstacle == .key("mac.voice.own_no_detector"))
        let old = OwnVoiceController(model: b.fixture.model, packs: b.packs, requester: SilentInputMethod())
        TestKit.expect(old.obstacle == nil && !old.canRecord, "not asked yet")
        await old.refresh()
        TestKit.expect(!old.canRecord && old.obstacle == .key("mac.voice.own_unavailable") && old.sampleState == nil)
    }

    TestKit.test("own voice: deleting asks first; a file that stays is said") {
        let b = await OwnVoiceBench(status: OwnVoiceStatus(sample: true, detector: true))
        b.own.askDelete()
        TestKit.expect(b.own.asksDelete)
        b.own.answerDelete(false)
        TestKit.expect(!b.own.asksDelete && b.own.work == nil && b.own.hasSample)
        await b.backend.changeOwnVoice { $0.keepsFile = true }
        b.own.askDelete()
        b.own.answerDelete(true)
        await b.own.work?.value
        TestKit.expect(b.own.hasSample && b.own.message?.text == .key("voice.own_delete_failed"))
        await b.backend.changeOwnVoice { $0.keepsFile = false }
        b.own.askDelete()
        b.own.answerDelete(true)
        await b.own.work?.value
        TestKit.expect(!b.own.hasSample && !b.own.canDelete)
    }

    TestKit.test("own voice: an answer is read strictly") {
        func status(_ text: String) -> OwnVoiceStatus? { (try? JSONValue.parse(text)).flatMap(OwnVoiceStatus.init) }
        TestKit.expectEqual(status(#"{"ok":true,"model":true,"model_version":1,"sample":true,"detector":true,"permission":"granted","state":"recording","error":"","level":0.5,"seconds":4,"left":11}"#),
                            OwnVoiceStatus(model: true, sample: true, detector: true, state: .recording, level: 0.5, seconds: 4))
        TestKit.expectEqual(status(#"{"ok":true,"state":"none","level":7,"seconds":-3}"#), OwnVoiceStatus(level: 1))
        for bad in ["{}", #"{"ok":false,"error":"busy"}"#, #"{"ok":true}"#, #"{"ok":true,"state":"other"}"#] {
            TestKit.expectEqual(status(bad), nil, bad)
        }
    }

    TestKit.test("own voice views: the section is on the page, its buttons follow the controller, and leaving drops a recording") {
        let page = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/VoicePage.swift")
        let own = page.range(of: "OwnVoiceSection()"), recognize = page.range(of: "voice.card_recognize")
        let builtin = page.range(of: "VoiceModelRows()")
        TestKit.expect(own != nil && recognize != nil && builtin != nil && builtin!.lowerBound < own!.lowerBound && own!.lowerBound < recognize!.lowerBound,
                       "between the models and the recognition, as on Windows")
        let views = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/OwnVoiceViews.swift")
        for part in ["{ own.record() }", ".disabled(!own.canRecord)", "{ own.askDelete() }.disabled(!own.canDelete)", "{ own.cancel() }.disabled(!own.canEnd)",
                     "{ own.finish() }", ".onDisappear { own.leave() }", ".task { await own.refresh() }", "{ own.answerDelete(true) }",
                     "{ own.answerDelete(false) }", "chooseOfflinePackage(.ownVoice"] {
            TestKit.expect(views.contains(part), part)
        }
        TestKit.expect(readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/RootView.swift").contains(".environmentObject(files.ownVoice)"))
    }
}

/// An input method that does not know the request closes the connection.
private struct SilentInputMethod: ControlRequester {
    func requestJSON(_ kind: ControlRequestKind, _ value: JSONValue, timeout: TimeInterval?) async throws -> JSONValue {
        throw SettingsError.malformedReply("closed")
    }
}
